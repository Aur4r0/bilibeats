//! End-to-end playback coordinator tying track resolution, `symphonia` decoder workers,
//! lock-free audio output, orthogonal state machines, and monotonic clock anchors together.

use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use async_trait::async_trait;
use bilibeats_core::bili::api::{BiliApi, ResolvedStream};
use bilibeats_core::bili::client::redact_sensitive;
use bilibeats_core::error::{BiliError, Result};
use bilibeats_core::models::{Artist, AudioQuality, Track, TrackId};
use tokio::runtime::Handle;
use tokio::sync::{broadcast, mpsc, watch};
use tokio_util::sync::CancellationToken;

use crate::decoder::{DecoderConfig, DecoderEvent, DecoderHandle, spawn_decoder_worker};
use crate::output::AudioOutput;
use crate::state::{EngineStates, NetworkState, OutputDeviceState, PlaybackState};

const CLOCK_TICK_INTERVAL: Duration = Duration::from_millis(250);
const EVENT_BROADCAST_CAPACITY: usize = 64;
const PUSH_RETRY_INTERVAL: Duration = Duration::from_millis(5);
const DRAIN_POLL_INTERVAL: Duration = Duration::from_millis(20);

/// Monotonic playback position anchor broadcast to UI/lyrics consumers.
///
/// The UI interpolates smoothly between anchors using its own monotonic clock:
/// `position_ms + max(0, now_monotonic_ms - monotonic_anchor_ms) * playback_rate`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PlaybackClockAnchor {
    pub position_ms: u64,
    pub duration_ms: Option<u64>,
    pub monotonic_anchor_ms: u64,
    pub is_playing: bool,
    pub playback_rate: f32,
}

/// Resolved track metadata and playable audio stream descriptor.
#[derive(Clone, Debug)]
pub struct ResolvedTrackSource {
    pub track: Track,
    pub stream: ResolvedStream,
}

/// Completion or failure notification for a specific playback generation.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TrackOutcome {
    Ended { generation: u64 },
    Failed { generation: u64, error: String },
}

/// Resolves a Bilibili `bvid` (and optional `cid`) into track metadata and a playable audio stream.
#[async_trait]
pub trait TrackResolver: Send + Sync {
    async fn resolve(&self, bvid: &str, quality: AudioQuality) -> Result<ResolvedTrackSource>;

    async fn resolve_with_cid(
        &self,
        bvid: &str,
        cid: Option<&str>,
        quality: AudioQuality,
    ) -> Result<ResolvedTrackSource> {
        let _ = cid;
        self.resolve(bvid, quality).await
    }
}

/// Default [`TrackResolver`] backed by [`BiliApi`].
pub struct BiliTrackResolver {
    api: Arc<BiliApi>,
}

impl BiliTrackResolver {
    pub fn new(api: Arc<BiliApi>) -> Self {
        Self { api }
    }
}

#[async_trait]
impl TrackResolver for BiliTrackResolver {
    async fn resolve(&self, bvid: &str, quality: AudioQuality) -> Result<ResolvedTrackSource> {
        let (track, pages) = self.api.video_details(bvid).await?;
        let cid = pages
            .first()
            .map(|p| p.cid.trim())
            .filter(|s| !s.is_empty())
            .unwrap_or(track.id.cid.trim())
            .to_string();
        let duration_secs = pages
            .iter()
            .find(|p| p.cid.trim() == cid)
            .or_else(|| pages.first())
            .map(|p| p.duration_secs)
            .filter(|&d| d > 0)
            .unwrap_or(track.duration_secs);
        let mut resolved_track = track;
        resolved_track.duration_secs = duration_secs;
        let stream = self.api.resolve_audio_stream(bvid, &cid, quality).await?;
        Ok(ResolvedTrackSource {
            track: resolved_track,
            stream,
        })
    }

    async fn resolve_with_cid(
        &self,
        bvid: &str,
        cid: Option<&str>,
        quality: AudioQuality,
    ) -> Result<ResolvedTrackSource> {
        let Some(trimmed_cid) = cid.map(str::trim).filter(|s| !s.is_empty()) else {
            // Missing CID: delegate to `resolve`, which fetches `video_details` and populates
            // `track.duration_secs` from the matched page so `run_track_generation` can use
            // `duration_secs * 1000` as the fallback `duration_hint_ms`.
            return self.resolve(bvid, quality).await;
        };
        let stream = self
            .api
            .resolve_audio_stream(bvid, trimmed_cid, quality)
            .await?;
        Ok(ResolvedTrackSource {
            track: Track {
                id: TrackId::new(bvid, trimmed_cid),
                title: bvid.to_string(),
                artist: Artist {
                    id: None,
                    name: String::new(),
                },
                duration_secs: 0,
                cover_url: String::new(),
                page_count: 1,
                part_title: None,
            },
            stream,
        })
    }
}

/// Result of launching a decoder stream.
pub struct DecoderLaunchResult {
    pub handle: Option<DecoderHandle>,
    pub events: mpsc::Receiver<DecoderEvent>,
}

/// Launches a decoder worker for a resolved stream (injectable for burst/stress tests).
pub trait DecoderLauncher: Send + Sync {
    fn launch(&self, config: DecoderConfig) -> DecoderLaunchResult;
}

/// Default [`DecoderLauncher`] using `symphonia` 0.6 + `rubato` 5.2 via [`spawn_decoder_worker`].
pub struct SymphoniaDecoderLauncher;

impl DecoderLauncher for SymphoniaDecoderLauncher {
    fn launch(&self, config: DecoderConfig) -> DecoderLaunchResult {
        let (handle, events) = spawn_decoder_worker(config);
        DecoderLaunchResult {
            handle: Some(handle),
            events,
        }
    }
}

struct ControllerInner {
    generation: u64,
    active_cancel: Option<CancellationToken>,
    active_seek_tx: Option<watch::Sender<Option<(u64, u64)>>>,
    seek_seq: u64,
    seeking_pending: bool,
    states: EngineStates,
    duration_ms: Option<u64>,
    base_position_ms: u64,
    base_frames_played: u64,
    volume: f32,
    paused_by_user: bool,
    has_active_track: bool,
    awaiting_first_chunk: bool,
    last_error: Option<String>,
}

struct ControllerCore {
    resolver: Arc<dyn TrackResolver>,
    output: Arc<dyn AudioOutput>,
    launcher: Arc<dyn DecoderLauncher>,
    preferred_quality: Mutex<AudioQuality>,
    epoch: Instant,
    inner: Mutex<ControllerInner>,
    states_tx: broadcast::Sender<EngineStates>,
    clock_tx: broadcast::Sender<PlaybackClockAnchor>,
    outcomes_tx: broadcast::Sender<TrackOutcome>,
    shutdown: CancellationToken,
}

impl ControllerCore {
    fn monotonic_now_ms(&self) -> u64 {
        self.epoch.elapsed().as_millis() as u64
    }

    fn current_position_locked(&self, inner: &ControllerInner) -> u64 {
        let pos = if inner.states.playback == PlaybackState::Playing {
            let sr = self.output.format().sample_rate.max(1) as u64;
            let delta_frames = self
                .output
                .frames_played()
                .saturating_sub(inner.base_frames_played);
            let delta_ms = delta_frames.saturating_mul(1000) / sr;
            inner.base_position_ms.saturating_add(delta_ms)
        } else {
            inner.base_position_ms
        };
        inner.duration_ms.map_or(pos, |d| pos.min(d))
    }

    fn clock_anchor_locked(&self, inner: &ControllerInner) -> PlaybackClockAnchor {
        PlaybackClockAnchor {
            position_ms: self.current_position_locked(inner),
            duration_ms: inner.duration_ms,
            monotonic_anchor_ms: self.monotonic_now_ms(),
            is_playing: inner.states.playback == PlaybackState::Playing,
            playback_rate: 1.0,
        }
    }

    fn emit_states_locked(&self, inner: &ControllerInner) {
        // `broadcast::Sender::send` is non-blocking; emitting under `inner` preserves
        // strict transition order across concurrent tasks.
        let _ = self.states_tx.send(inner.states);
    }

    fn emit_clock_locked(&self, inner: &ControllerInner) {
        let _ = self.clock_tx.send(self.clock_anchor_locked(inner));
    }

    fn is_seek_pending(&self, generation: u64, expected_seek_seq: u64) -> bool {
        let inner = self.inner.lock().unwrap();
        inner.generation == generation
            && (inner.seeking_pending || inner.seek_seq != expected_seek_seq)
    }

    fn drain_status(&self, generation: u64, expected_seek_seq: u64) -> (bool, bool, bool) {
        let inner = self.inner.lock().unwrap();
        let stale_or_seek = inner.generation != generation
            || inner.seeking_pending
            || inner.seek_seq != expected_seek_seq;
        let device_unavailable = inner.states.output_device == OutputDeviceState::Unavailable;
        let is_paused = inner.paused_by_user || inner.states.playback == PlaybackState::Paused;
        (device_unavailable, is_paused, stale_or_seek)
    }

    /// Push PCM samples strictly if `generation` and `expected_seek_seq` match active state
    /// and no seek is pending.
    ///
    /// Checking `inner.generation == generation`, `!inner.seeking_pending`, and
    /// `inner.seek_seq == expected_seek_seq` while pushing under the non-RT control mutex
    /// guarantees that stale pre-seek or superseded-generation chunks never reach output
    /// after `play_bvid`/`stop_playback`/`seek_ms` clears the ring buffer.
    fn try_push_for_generation(
        &self,
        generation: u64,
        expected_seek_seq: u64,
        cancel: &CancellationToken,
        samples: &[f32],
        chunk_pos_ms: u64,
    ) -> PushResult {
        let mut inner = self.inner.lock().unwrap();
        if inner.generation != generation || cancel.is_cancelled() {
            return PushResult::Cancelled;
        }
        if inner.seeking_pending || inner.seek_seq != expected_seek_seq {
            return PushResult::Discarded;
        }
        let pushed = self.output.push_samples(samples);
        if inner.awaiting_first_chunk && pushed > 0 {
            inner.awaiting_first_chunk = false;
            inner.base_position_ms = chunk_pos_ms;
            inner.base_frames_played = self.output.frames_played();
            let target_state = if inner.paused_by_user {
                self.output.set_playing(false);
                PlaybackState::Paused
            } else {
                self.output.set_playing(true);
                PlaybackState::Playing
            };
            let _ = inner.states.transition_playback(target_state);
            self.emit_states_locked(&inner);
            self.emit_clock_locked(&inner);
        }
        PushResult::Pushed(pushed)
    }
}

enum PushResult {
    Pushed(usize),
    Discarded,
    Cancelled,
}

/// Coordinates M0 end-to-end playback with generation-scoped cancellation,
/// orthogonal state broadcasts, and monotonic clock anchors.
pub struct M0PlaybackController {
    core: Arc<ControllerCore>,
    runtime: Handle,
}

impl M0PlaybackController {
    /// Construct a controller backed by [`BiliApi`] and [`SymphoniaDecoderLauncher`].
    ///
    /// Must be called from inside a Tokio runtime context.
    pub fn new(
        api: Arc<BiliApi>,
        output: Arc<dyn AudioOutput>,
        preferred_quality: AudioQuality,
    ) -> Self {
        Self::with_components(
            Arc::new(BiliTrackResolver::new(api)),
            output,
            Arc::new(SymphoniaDecoderLauncher),
            preferred_quality,
        )
    }

    /// Construct a controller with injectable resolver, output, and decoder launcher.
    ///
    /// Must be called from inside a Tokio runtime context.
    pub fn with_components(
        resolver: Arc<dyn TrackResolver>,
        output: Arc<dyn AudioOutput>,
        launcher: Arc<dyn DecoderLauncher>,
        preferred_quality: AudioQuality,
    ) -> Self {
        let runtime = Handle::current();
        Self::with_components_and_handle(resolver, output, launcher, preferred_quality, runtime)
    }

    /// Construct a controller using an explicit Tokio runtime handle.
    pub fn with_components_and_handle(
        resolver: Arc<dyn TrackResolver>,
        output: Arc<dyn AudioOutput>,
        launcher: Arc<dyn DecoderLauncher>,
        preferred_quality: AudioQuality,
        runtime: Handle,
    ) -> Self {
        let initial_device = *output.subscribe_device_state().borrow();
        let mut initial_states = EngineStates::new();
        let _ = initial_states.transition_output_device(initial_device);
        let initial_volume = output.volume();
        let initial_frames = output.frames_played();

        let (states_tx, _) = broadcast::channel(EVENT_BROADCAST_CAPACITY);
        let (clock_tx, _) = broadcast::channel(EVENT_BROADCAST_CAPACITY);
        let (outcomes_tx, _) = broadcast::channel(EVENT_BROADCAST_CAPACITY);
        let shutdown = CancellationToken::new();

        let core = Arc::new(ControllerCore {
            resolver,
            output: output.clone(),
            launcher,
            preferred_quality: Mutex::new(preferred_quality),
            epoch: Instant::now(),
            inner: Mutex::new(ControllerInner {
                generation: 0,
                active_cancel: None,
                active_seek_tx: None,
                seek_seq: 0,
                seeking_pending: false,
                states: initial_states,
                duration_ms: None,
                base_position_ms: 0,
                base_frames_played: initial_frames,
                volume: initial_volume,
                paused_by_user: false,
                has_active_track: false,
                awaiting_first_chunk: false,
                last_error: None,
            }),
            states_tx,
            clock_tx,
            outcomes_tx,
            shutdown: shutdown.clone(),
        });

        runtime.spawn(run_clock_ticker(core.clone(), shutdown.clone()));
        runtime.spawn(run_device_state_relay(
            core.clone(),
            output.subscribe_device_state(),
            shutdown,
        ));

        Self { core, runtime }
    }

    /// Start resolving and playing `bvid`, immediately cancelling any prior generation
    /// and clearing buffered stale audio.
    pub fn play_bvid(&self, bvid: String) -> Result<()> {
        let _ = self.play_track_id(bvid, None, None)?;
        Ok(())
    }

    /// Start resolving and playing a specific `(bvid, cid)` with an optional duration hint,
    /// returning the new monotonic generation ID. Automatically triggers audio output recovery
    /// when initiated while [`OutputDeviceState::Unavailable`].
    pub fn play_track_id(
        &self,
        bvid: String,
        cid: Option<String>,
        duration_hint_ms: Option<u64>,
    ) -> Result<u64> {
        let trimmed = bvid.trim().to_string();
        if trimmed.is_empty() {
            return Err(BiliError::InvalidArgument("bvid must not be empty".into()));
        }
        let cleaned_cid = cid
            .map(|c| c.trim().to_string())
            .filter(|c| !c.is_empty());
        let normalized_hint = duration_hint_ms.filter(|&d| d > 0);

        let cancel = CancellationToken::new();
        let (seek_tx, seek_rx) = watch::channel(None);

        let (generation, should_recover_output) = {
            let mut inner = self.core.inner.lock().unwrap();
            inner.generation = inner.generation.wrapping_add(1);
            if let Some(prev) = inner.active_cancel.take() {
                prev.cancel();
            }
            inner.active_cancel = Some(cancel.clone());
            inner.active_seek_tx = Some(seek_tx);
            inner.seek_seq = 0;
            inner.seeking_pending = false;
            inner.duration_ms = normalized_hint;
            inner.base_position_ms = 0;
            inner.base_frames_played = self.core.output.frames_played();
            inner.paused_by_user = false;
            inner.has_active_track = true;
            inner.awaiting_first_chunk = true;
            inner.last_error = None;

            let unavailable = inner.states.output_device == OutputDeviceState::Unavailable;
            self.core.output.set_playing(false);
            self.core.output.clear();

            let _ = inner.states.transition_playback(PlaybackState::Loading);
            let _ = inner.states.transition_network(NetworkState::Connecting);
            self.core.emit_states_locked(&inner);
            self.core.emit_clock_locked(&inner);
            (inner.generation, unavailable)
        };

        if should_recover_output {
            self.core
                .output
                .trigger_recovery("playback requested while output device unavailable".into());
        }

        let core = self.core.clone();
        self.runtime.spawn(run_track_generation(
            core,
            generation,
            trimmed,
            cleaned_cid,
            normalized_hint,
            cancel,
            seek_rx,
        ));
        Ok(generation)
    }

    /// Update preferred audio quality for subsequent track resolutions.
    pub fn set_preferred_quality(&self, quality: AudioQuality) {
        *self.core.preferred_quality.lock().unwrap() = quality;
    }

    /// Current preferred audio quality.
    pub fn preferred_quality(&self) -> AudioQuality {
        *self.core.preferred_quality.lock().unwrap()
    }

    /// Toggle between playing and paused states with smooth 15ms gain ramping.
    pub fn toggle_pause(&self) -> Result<()> {
        let mut inner = self.core.inner.lock().unwrap();
        match inner.states.playback {
            PlaybackState::Playing => {
                inner.base_position_ms = self.core.current_position_locked(&inner);
                inner.base_frames_played = self.core.output.frames_played();
                inner.paused_by_user = true;
                self.core.output.set_playing(false);
                let _ = inner.states.transition_playback(PlaybackState::Paused);
            }
            PlaybackState::Paused => {
                inner.base_frames_played = self.core.output.frames_played();
                inner.paused_by_user = false;
                self.core.output.set_playing(true);
                let _ = inner.states.transition_playback(PlaybackState::Playing);
            }
            PlaybackState::Loading | PlaybackState::Buffering | PlaybackState::Seeking => {
                inner.paused_by_user = !inner.paused_by_user;
            }
            PlaybackState::Idle | PlaybackState::Failed | PlaybackState::Recovering => {
                return Ok(());
            }
        }
        self.core.emit_states_locked(&inner);
        self.core.emit_clock_locked(&inner);
        Ok(())
    }

    /// Pause playback explicitly without ever toggling back to playing.
    ///
    /// When called during `Loading`, `Buffering`, `Seeking`, or `Recovering`, sets
    /// `paused_by_user = true` so playback enters `Paused` once audio resumes.
    /// Calling `pause` while already `Paused`, `Idle`, or `Failed` is a no-op.
    pub fn pause(&self) -> Result<()> {
        let mut inner = self.core.inner.lock().unwrap();
        match inner.states.playback {
            PlaybackState::Playing => {
                inner.base_position_ms = self.core.current_position_locked(&inner);
                inner.base_frames_played = self.core.output.frames_played();
                inner.paused_by_user = true;
                self.core.output.set_playing(false);
                let _ = inner.states.transition_playback(PlaybackState::Paused);
            }
            PlaybackState::Loading
            | PlaybackState::Buffering
            | PlaybackState::Seeking
            | PlaybackState::Recovering => {
                if inner.paused_by_user {
                    return Ok(());
                }
                inner.paused_by_user = true;
            }
            PlaybackState::Paused | PlaybackState::Idle | PlaybackState::Failed => {
                return Ok(());
            }
        }
        self.core.emit_states_locked(&inner);
        self.core.emit_clock_locked(&inner);
        Ok(())
    }

    /// Seek the active track to `position_ms` (clamped to track duration when known).
    pub fn seek_ms(&self, position_ms: u64) -> Result<()> {
        let mut inner = self.core.inner.lock().unwrap();
        if !inner.has_active_track || inner.states.playback == PlaybackState::Idle {
            return Ok(());
        }
        let target = inner
            .duration_ms
            .map_or(position_ms, |d| position_ms.min(d));
        inner.seek_seq = inner.seek_seq.wrapping_add(1);
        inner.seeking_pending = true;
        let seq = inner.seek_seq;
        if let Some(seek_tx) = inner.active_seek_tx.as_ref() {
            let _ = seek_tx.send(Some((seq, target)));
        }
        self.core.output.set_playing(false);
        self.core.output.clear();
        inner.base_position_ms = target;
        inner.base_frames_played = self.core.output.frames_played();
        inner.awaiting_first_chunk = true;
        let _ = inner.states.transition_playback(PlaybackState::Seeking);
        self.core.emit_states_locked(&inner);
        self.core.emit_clock_locked(&inner);
        Ok(())
    }

    /// Set output volume in `[0.0, 1.0]` with smooth 15ms linear ramping.
    pub fn set_volume(&self, volume: f32) -> Result<()> {
        if !volume.is_finite() {
            return Err(BiliError::InvalidArgument("volume must be finite".into()));
        }
        let clamped = volume.clamp(0.0, 1.0);
        {
            let mut inner = self.core.inner.lock().unwrap();
            inner.volume = clamped;
        }
        self.core.output.set_volume(clamped);
        Ok(())
    }

    /// Stop playback immediately, cancel active network/decoder tasks, and clear buffered audio.
    pub fn stop_playback(&self) -> Result<()> {
        let mut inner = self.core.inner.lock().unwrap();
        inner.generation = inner.generation.wrapping_add(1);
        if let Some(prev) = inner.active_cancel.take() {
            prev.cancel();
        }
        inner.active_seek_tx = None;
        inner.seek_seq = 0;
        inner.seeking_pending = false;
        inner.has_active_track = false;
        inner.awaiting_first_chunk = false;
        inner.paused_by_user = false;
        inner.duration_ms = None;
        inner.base_position_ms = 0;
        inner.base_frames_played = self.core.output.frames_played();

        self.core.output.set_playing(false);
        self.core.output.clear();

        let _ = inner.states.transition_playback(PlaybackState::Idle);
        let _ = inner.states.transition_network(NetworkState::Disconnected);
        self.core.emit_states_locked(&inner);
        self.core.emit_clock_locked(&inner);
        Ok(())
    }

    /// Current snapshot of orthogonal engine states.
    pub fn states(&self) -> EngineStates {
        self.core.inner.lock().unwrap().states
    }

    /// Current snapshot of the monotonic playback clock anchor.
    pub fn clock_anchor(&self) -> PlaybackClockAnchor {
        let inner = self.core.inner.lock().unwrap();
        self.core.clock_anchor_locked(&inner)
    }

    /// Last playback error message for diagnostics, if any.
    pub fn last_error(&self) -> Option<String> {
        self.core.inner.lock().unwrap().last_error.clone()
    }

    /// Subscribe to engine state transitions; the first received item is the current snapshot.
    pub fn subscribe_states(&self) -> mpsc::Receiver<EngineStates> {
        let (tx, rx) = mpsc::channel(EVENT_BROADCAST_CAPACITY);
        let (snapshot, bcast_rx) = {
            let inner = self.core.inner.lock().unwrap();
            (inner.states, self.core.states_tx.subscribe())
        };
        let _ = tx.try_send(snapshot);
        self.runtime.spawn(forward_broadcast(bcast_rx, tx));
        rx
    }

    /// Subscribe to clock anchors; emits immediately on subscribe and every 250ms while playing.
    pub fn subscribe_clock(&self) -> mpsc::Receiver<PlaybackClockAnchor> {
        let (tx, rx) = mpsc::channel(EVENT_BROADCAST_CAPACITY);
        let (snapshot, bcast_rx) = {
            let inner = self.core.inner.lock().unwrap();
            (
                self.core.clock_anchor_locked(&inner),
                self.core.clock_tx.subscribe(),
            )
        };
        let _ = tx.try_send(snapshot);
        self.runtime.spawn(forward_broadcast(bcast_rx, tx));
        rx
    }

    /// Subscribe to track completion/failure notifications (no initial replay).
    pub fn subscribe_outcomes(&self) -> mpsc::Receiver<TrackOutcome> {
        let (tx, rx) = mpsc::channel(EVENT_BROADCAST_CAPACITY);
        let bcast_rx = self.core.outcomes_tx.subscribe();
        self.runtime.spawn(forward_broadcast(bcast_rx, tx));
        rx
    }
}

impl Drop for M0PlaybackController {
    fn drop(&mut self) {
        self.core.shutdown.cancel();
        if let Ok(mut inner) = self.core.inner.lock() {
            if let Some(prev) = inner.active_cancel.take() {
                prev.cancel();
            }
            inner.active_seek_tx = None;
        }
    }
}

async fn forward_broadcast<T: Clone + Send + 'static>(
    mut bcast_rx: broadcast::Receiver<T>,
    tx: mpsc::Sender<T>,
) {
    loop {
        tokio::select! {
            biased;
            _ = tx.closed() => return,
            res = bcast_rx.recv() => match res {
                Ok(item) => {
                    if tx.send(item).await.is_err() {
                        return;
                    }
                }
                Err(broadcast::error::RecvError::Lagged(_)) => continue,
                Err(broadcast::error::RecvError::Closed) => return,
            }
        }
    }
}

async fn run_clock_ticker(core: Arc<ControllerCore>, shutdown: CancellationToken) {
    let mut ticker = tokio::time::interval(CLOCK_TICK_INTERVAL);
    ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    loop {
        tokio::select! {
            biased;
            _ = shutdown.cancelled() => return,
            _ = ticker.tick() => {
                let inner = core.inner.lock().unwrap();
                if inner.states.playback == PlaybackState::Playing {
                    core.emit_clock_locked(&inner);
                }
            }
        }
    }
}

async fn run_device_state_relay(
    core: Arc<ControllerCore>,
    mut device_rx: watch::Receiver<OutputDeviceState>,
    shutdown: CancellationToken,
) {
    loop {
        tokio::select! {
            biased;
            _ = shutdown.cancelled() => return,
            changed = device_rx.changed() => {
                if changed.is_err() {
                    return;
                }
                let next_device = *device_rx.borrow_and_update();
                let mut inner = core.inner.lock().unwrap();
                if inner.states.output_device != next_device
                    && inner.states.transition_output_device(next_device).is_ok()
                {
                    core.emit_states_locked(&inner);
                }
            }
        }
    }
}

async fn run_track_generation(
    core: Arc<ControllerCore>,
    generation: u64,
    bvid: String,
    cid: Option<String>,
    duration_hint_ms_override: Option<u64>,
    cancel: CancellationToken,
    mut seek_rx: watch::Receiver<Option<(u64, u64)>>,
) {
    let quality = *core.preferred_quality.lock().unwrap();
    let resolved = tokio::select! {
        biased;
        _ = cancel.cancelled() => return,
        res = core.resolver.resolve_with_cid(&bvid, cid.as_deref(), quality) => res,
    };

    let resolved = match resolved {
        Ok(src) => src,
        Err(err) => {
            let next_network = if matches!(err, BiliError::Network(_)) {
                NetworkState::Exhausted
            } else {
                NetworkState::Disconnected
            };
            fail_generation(&core, generation, &cancel, err, Some(next_network));
            return;
        }
    };

    if cancel.is_cancelled() {
        return;
    }

    let duration_hint_ms = (resolved.track.duration_secs > 0)
        .then_some(resolved.track.duration_secs.saturating_mul(1000))
        .or(duration_hint_ms_override);

    let (net_tx, net_rx) = watch::channel(NetworkState::Connecting);
    let mut cfg = DecoderConfig::new(resolved.stream.url, resolved.stream.headers);
    cfg.backup_urls = resolved.stream.backup_urls;
    cfg.target_sample_rate = Some(core.output.format().sample_rate);
    cfg.is_dash = resolved.stream.is_dash;
    cfg.mime_type = Some(resolved.stream.mime_type);
    // Always supply Bilibili video_details duration because symphonia-format-isomp4 0.6.1
    // only reads the first sidx box when streams use per-fragment sidx boxes.
    cfg.duration_hint_ms = duration_hint_ms;
    cfg.cancel = cancel.clone();
    cfg.network_state_tx = Some(net_tx);

    let DecoderLaunchResult {
        handle: decoder_handle,
        events: mut event_rx,
    } = core.launcher.launch(cfg);

    {
        let mut inner = core.inner.lock().unwrap();
        if inner.generation != generation || cancel.is_cancelled() {
            drop(inner);
            if let Some(h) = decoder_handle.as_ref() {
                h.cancel();
            }
            return;
        }
        inner.duration_ms = duration_hint_ms;
        // Preserve `Seeking` if a seek was already requested during `Loading`.
        if !inner.seeking_pending {
            let _ = inner.states.transition_playback(PlaybackState::Buffering);
        }
        core.emit_states_locked(&inner);
        core.emit_clock_locked(&inner);
    }

    let net_relay = tokio::spawn(run_network_state_relay(
        core.clone(),
        generation,
        net_rx,
        cancel.clone(),
    ));

    let mut applied_seek_seq = 0_u64;
    let mut decoder_seek_pending = false;
    if let Some((seq, target_ms)) = next_pending_seek(&seek_rx, applied_seek_seq) {
        let _ = seek_rx.borrow_and_update();
        if !dispatch_seek(
            &core,
            generation,
            &cancel,
            decoder_handle.as_ref(),
            seq,
            target_ms,
            &mut applied_seek_seq,
            &mut decoder_seek_pending,
        )
        .await
        {
            net_relay.abort();
            return;
        }
    }

    let mut remix_buf = Vec::<f32>::new();

    loop {
        if cancel.is_cancelled() {
            break;
        }

        // Dispatch any unapplied seek before touching queued events or chunks.
        // Compares `seq != applied_seek_seq` directly instead of `has_changed()` because
        // `watch::Receiver::changed()` already marks the version seen inside inner selects.
        if let Some((seq, target_ms)) = next_pending_seek(&seek_rx, applied_seek_seq) {
            let _ = seek_rx.borrow_and_update();
            if !dispatch_seek(
                &core,
                generation,
                &cancel,
                decoder_handle.as_ref(),
                seq,
                target_ms,
                &mut applied_seek_seq,
                &mut decoder_seek_pending,
            )
            .await
            {
                break;
            }
            continue;
        }

        tokio::select! {
            biased;
            _ = cancel.cancelled() => break,
            changed = seek_rx.changed() => {
                if changed.is_ok()
                    && let Some((seq, target_ms)) = next_pending_seek(&seek_rx, applied_seek_seq)
                {
                    let _ = seek_rx.borrow_and_update();
                    if !dispatch_seek(
                        &core,
                        generation,
                        &cancel,
                        decoder_handle.as_ref(),
                        seq,
                        target_ms,
                        &mut applied_seek_seq,
                        &mut decoder_seek_pending,
                    )
                    .await
                    {
                        break;
                    }
                }
            }
            maybe_ev = event_rx.recv() => {
                let Some(ev) = maybe_ev else {
                    break;
                };
                match ev {
                    DecoderEvent::Metadata { duration_ms, .. } => {
                        let mut inner = core.inner.lock().unwrap();
                        if inner.generation == generation && !cancel.is_cancelled() {
                            if inner.duration_ms.is_none() {
                                inner.duration_ms = duration_ms;
                            }
                            core.emit_clock_locked(&inner);
                        }
                    }
                    DecoderEvent::Chunk(chunk) => {
                        if decoder_seek_pending
                            || next_pending_seek(&seek_rx, applied_seek_seq).is_some()
                            || core.is_seek_pending(generation, applied_seek_seq)
                        {
                            continue;
                        }
                        let out_ch = core.output.format().channels.max(1) as usize;
                        let src_ch = chunk.channels.max(1) as usize;
                        let samples: &[f32] = if src_ch == out_ch {
                            &chunk.samples_f32_interleaved
                        } else {
                            remix_channels(
                                &chunk.samples_f32_interleaved,
                                src_ch,
                                out_ch,
                                &mut remix_buf,
                            );
                            &remix_buf
                        };

                        let mut offset = 0usize;
                        while offset < samples.len() {
                            if cancel.is_cancelled()
                                || next_pending_seek(&seek_rx, applied_seek_seq).is_some()
                            {
                                break;
                            }
                            match core.try_push_for_generation(
                                generation,
                                applied_seek_seq,
                                &cancel,
                                &samples[offset..],
                                chunk.position_ms,
                            ) {
                                PushResult::Cancelled | PushResult::Discarded => break,
                                PushResult::Pushed(n) => {
                                    offset += n;
                                    if offset < samples.len() {
                                        tokio::select! {
                                            biased;
                                            _ = cancel.cancelled() => break,
                                            _ = seek_rx.changed() => break,
                                            _ = tokio::time::sleep(PUSH_RETRY_INTERVAL) => {}
                                        }
                                    }
                                }
                            }
                        }
                    }
                    DecoderEvent::Seeked { position_ms, seq } => {
                        // Match explicit sequence rather than counting responses so superseded
                        // `Seeked` events dropped by `send_or_abort` never wedge playback.
                        if seq != applied_seek_seq
                            || next_pending_seek(&seek_rx, applied_seek_seq).is_some()
                        {
                            continue;
                        }
                        decoder_seek_pending = false;
                        let mut inner = core.inner.lock().unwrap();
                        if inner.generation == generation
                            && !cancel.is_cancelled()
                            && inner.seek_seq == applied_seek_seq
                        {
                            core.output.clear();
                            inner.seeking_pending = false;
                            inner.base_position_ms = position_ms;
                            inner.base_frames_played = core.output.frames_played();
                            inner.awaiting_first_chunk = true;
                            core.emit_clock_locked(&inner);
                        }
                    }
                    DecoderEvent::EndOfStream => {
                        if decoder_seek_pending
                            || next_pending_seek(&seek_rx, applied_seek_seq).is_some()
                            || core.is_seek_pending(generation, applied_seek_seq)
                        {
                            continue;
                        }
                        let mut seek_interrupted = false;
                        while !cancel.is_cancelled() && core.output.buffered_samples() > 0 {
                            if next_pending_seek(&seek_rx, applied_seek_seq).is_some() {
                                seek_interrupted = true;
                                break;
                            }
                            let (device_unavailable, is_paused, stale_or_seek) =
                                core.drain_status(generation, applied_seek_seq);
                            if stale_or_seek {
                                seek_interrupted = true;
                                break;
                            }
                            if device_unavailable {
                                break;
                            }
                            let poll = if is_paused {
                                Duration::from_millis(50)
                            } else {
                                DRAIN_POLL_INTERVAL
                            };
                            tokio::select! {
                                biased;
                                _ = cancel.cancelled() => break,
                                _ = seek_rx.changed() => {
                                    seek_interrupted = true;
                                    break;
                                }
                                _ = tokio::time::sleep(poll) => {}
                            }
                        }
                        if cancel.is_cancelled() {
                            break;
                        }
                        if seek_interrupted
                            || next_pending_seek(&seek_rx, applied_seek_seq).is_some()
                            || core.is_seek_pending(generation, applied_seek_seq)
                        {
                            continue;
                        }
                        let mut finalized = false;
                        {
                            let mut inner = core.inner.lock().unwrap();
                            if inner.generation == generation
                                && !cancel.is_cancelled()
                                && !inner.seeking_pending
                                && inner.seek_seq == applied_seek_seq
                            {
                                inner.has_active_track = false;
                                inner.awaiting_first_chunk = false;
                                inner.paused_by_user = false;
                                inner.base_position_ms = inner.duration_ms.unwrap_or(0);
                                inner.base_frames_played = core.output.frames_played();
                                core.output.set_playing(false);
                                let _ = inner.states.transition_playback(PlaybackState::Idle);
                                let _ = inner.states.transition_network(NetworkState::Disconnected);
                                core.emit_states_locked(&inner);
                                core.emit_clock_locked(&inner);
                                finalized = true;
                            }
                        }
                        if finalized {
                            let _ = core.outcomes_tx.send(TrackOutcome::Ended { generation });
                            break;
                        }
                    }
                    DecoderEvent::Error(err) => {
                        fail_generation(&core, generation, &cancel, err, None);
                        break;
                    }
                }
            }
        }
    }

    net_relay.abort();
    if let Some(mut h) = decoder_handle {
        h.join().await;
    }
}

fn next_pending_seek(
    seek_rx: &watch::Receiver<Option<(u64, u64)>>,
    applied_seek_seq: u64,
) -> Option<(u64, u64)> {
    (*seek_rx.borrow()).filter(|&(seq, _)| seq != applied_seek_seq)
}

#[allow(clippy::too_many_arguments)]
async fn dispatch_seek(
    core: &ControllerCore,
    generation: u64,
    cancel: &CancellationToken,
    decoder_handle: Option<&DecoderHandle>,
    seq: u64,
    target_ms: u64,
    applied_seek_seq: &mut u64,
    decoder_seek_pending: &mut bool,
) -> bool {
    *applied_seek_seq = seq;
    if let Some(h) = decoder_handle {
        if let Err(err) = h.seek_with_seq(target_ms, seq).await {
            fail_generation(core, generation, cancel, err, None);
            return false;
        }
        *decoder_seek_pending = true;
    } else {
        *decoder_seek_pending = false;
        let mut inner = core.inner.lock().unwrap();
        if inner.generation == generation
            && !cancel.is_cancelled()
            && inner.seek_seq == *applied_seek_seq
        {
            inner.seeking_pending = false;
        }
    }
    true
}

async fn run_network_state_relay(
    core: Arc<ControllerCore>,
    generation: u64,
    mut net_rx: watch::Receiver<NetworkState>,
    cancel: CancellationToken,
) {
    loop {
        tokio::select! {
            biased;
            _ = cancel.cancelled() => return,
            changed = net_rx.changed() => {
                if changed.is_err() {
                    return;
                }
                let next_net = *net_rx.borrow_and_update();
                let mut inner = core.inner.lock().unwrap();
                if inner.generation == generation
                    && !cancel.is_cancelled()
                    && inner.states.network != next_net
                    && inner.states.transition_network(next_net).is_ok()
                {
                    core.emit_states_locked(&inner);
                }
            }
        }
    }
}

fn fail_generation(
    core: &ControllerCore,
    generation: u64,
    cancel: &CancellationToken,
    err: BiliError,
    next_network: Option<NetworkState>,
) {
    let redacted = redact_sensitive(&err.to_string());
    let mut emit_failed = false;
    {
        let mut inner = core.inner.lock().unwrap();
        if inner.generation == generation && !cancel.is_cancelled() {
            inner.has_active_track = false;
            inner.awaiting_first_chunk = false;
            inner.seeking_pending = false;
            inner.last_error = Some(redacted.clone());
            core.output.set_playing(false);
            core.output.clear();
            let _ = inner.states.transition_playback(PlaybackState::Failed);
            if let Some(net) = next_network {
                let _ = inner.states.transition_network(net);
            }
            core.emit_states_locked(&inner);
            core.emit_clock_locked(&inner);
            emit_failed = true;
        }
    }
    if emit_failed {
        let _ = core.outcomes_tx.send(TrackOutcome::Failed {
            generation,
            error: redacted,
        });
    }
}

fn remix_channels(src: &[f32], src_ch: usize, dst_ch: usize, out: &mut Vec<f32>) {
    out.clear();
    let frames = src.len() / src_ch;
    out.reserve(frames * dst_ch);
    for frame in src.chunks_exact(src_ch) {
        if src_ch == 1 && dst_ch >= 2 {
            out.push(frame[0]);
            out.push(frame[0]);
            for _ in 2..dst_ch {
                out.push(0.0);
            }
        } else if src_ch >= 2 && dst_ch == 1 {
            out.push((frame[0] + frame[1]) * 0.5);
        } else {
            let copy = src_ch.min(dst_ch);
            out.extend_from_slice(&frame[..copy]);
            for _ in copy..dst_ch {
                out.push(0.0);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::output::AudioFormat;
    use bilibeats_core::bili::client::BiliHeaders;
    use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};

    struct TestOutput {
        playing: AtomicBool,
        volume: AtomicUsize,
        frames: AtomicU64,
        buffered: Mutex<Vec<f32>>,
        device_tx: watch::Sender<OutputDeviceState>,
    }

    impl TestOutput {
        fn new() -> Self {
            let (device_tx, _) = watch::channel(OutputDeviceState::Ready);
            Self {
                playing: AtomicBool::new(false),
                volume: AtomicUsize::new(1.0_f32.to_bits() as usize),
                frames: AtomicU64::new(0),
                buffered: Mutex::new(Vec::new()),
                device_tx,
            }
        }
    }

    impl AudioOutput for TestOutput {
        fn format(&self) -> AudioFormat {
            AudioFormat {
                sample_rate: 48_000,
                channels: 2,
            }
        }

        fn push_samples(&self, samples: &[f32]) -> usize {
            self.buffered.lock().unwrap().extend_from_slice(samples);
            samples.len()
        }

        fn buffered_samples(&self) -> usize {
            self.buffered.lock().unwrap().len()
        }

        fn capacity_samples(&self) -> usize {
            48_000 * 2 * 4
        }

        fn clear(&self) {
            self.buffered.lock().unwrap().clear();
        }

        fn set_volume(&self, volume: f32) {
            self.volume
                .store(volume.clamp(0.0, 1.0).to_bits() as usize, Ordering::Release);
        }

        fn volume(&self) -> f32 {
            f32::from_bits(self.volume.load(Ordering::Acquire) as u32)
        }

        fn set_playing(&self, playing: bool) {
            self.playing.store(playing, Ordering::Release);
        }

        fn is_playing(&self) -> bool {
            self.playing.load(Ordering::Acquire)
        }

        fn frames_played(&self) -> u64 {
            self.frames.load(Ordering::Acquire)
        }

        fn subscribe_device_state(&self) -> watch::Receiver<OutputDeviceState> {
            self.device_tx.subscribe()
        }

        fn trigger_recovery(&self, _reason: String) {}
    }

    struct StubResolver;

    #[async_trait]
    impl TrackResolver for StubResolver {
        async fn resolve(&self, bvid: &str, quality: AudioQuality) -> Result<ResolvedTrackSource> {
            Ok(ResolvedTrackSource {
                track: Track {
                    id: TrackId::new(bvid, "1"),
                    title: bvid.into(),
                    artist: Artist {
                        id: None,
                        name: "Test".into(),
                    },
                    duration_secs: 60,
                    cover_url: String::new(),
                    page_count: 1,
                    part_title: None,
                },
                stream: ResolvedStream {
                    url: format!("https://example.invalid/{bvid}.m4s"),
                    backup_urls: Vec::new(),
                    mime_type: "audio/mp4".into(),
                    is_dash: true,
                    quality,
                    quality_code: 30280,
                    size_bytes: None,
                    headers: BiliHeaders {
                        user_agent: "test".into(),
                        referer: "https://www.bilibili.com/".into(),
                        accept_language: "en-US".into(),
                        cookie: None,
                    },
                },
            })
        }
    }

    struct StubLauncher;

    impl DecoderLauncher for StubLauncher {
        fn launch(&self, _config: DecoderConfig) -> DecoderLaunchResult {
            let (_tx, rx) = mpsc::channel(4);
            DecoderLaunchResult {
                handle: None,
                events: rx,
            }
        }
    }

    fn test_controller() -> (M0PlaybackController, Arc<TestOutput>) {
        let output = Arc::new(TestOutput::new());
        let controller = M0PlaybackController::with_components(
            Arc::new(StubResolver),
            output.clone(),
            Arc::new(StubLauncher),
            AudioQuality::High,
        );
        (controller, output)
    }

    #[tokio::test]
    async fn pause_transitions_playing_to_paused_and_is_idempotent() {
        let (controller, output) = test_controller();
        {
            let mut inner = controller.core.inner.lock().unwrap();
            inner.has_active_track = true;
            inner
                .states
                .transition_playback(PlaybackState::Loading)
                .unwrap();
            inner
                .states
                .transition_playback(PlaybackState::Playing)
                .unwrap();
            output.set_playing(true);
        }

        controller.pause().unwrap();
        assert_eq!(controller.states().playback, PlaybackState::Paused);
        assert!(!output.is_playing());
        assert!(controller.core.inner.lock().unwrap().paused_by_user);

        // Calling pause again while already Paused must remain Paused (never toggle).
        controller.pause().unwrap();
        assert_eq!(controller.states().playback, PlaybackState::Paused);
        assert!(!output.is_playing());
        assert!(controller.core.inner.lock().unwrap().paused_by_user);
    }

    #[tokio::test]
    async fn pause_is_noop_in_idle_and_failed() {
        let (controller, output) = test_controller();
        controller.pause().unwrap();
        assert_eq!(controller.states().playback, PlaybackState::Idle);
        assert!(!controller.core.inner.lock().unwrap().paused_by_user);
        assert!(!output.is_playing());

        {
            let mut inner = controller.core.inner.lock().unwrap();
            inner
                .states
                .transition_playback(PlaybackState::Failed)
                .unwrap();
        }
        controller.pause().unwrap();
        assert_eq!(controller.states().playback, PlaybackState::Failed);
        assert!(!controller.core.inner.lock().unwrap().paused_by_user);
    }

    #[tokio::test]
    async fn pause_during_transient_states_sets_paused_by_user_without_toggling() {
        for transient in [
            PlaybackState::Loading,
            PlaybackState::Buffering,
            PlaybackState::Seeking,
            PlaybackState::Recovering,
        ] {
            let (controller, output) = test_controller();
            let cancel = CancellationToken::new();
            let (generation, seek_seq) = {
                let mut inner = controller.core.inner.lock().unwrap();
                inner.generation = 1;
                inner.has_active_track = true;
                inner.awaiting_first_chunk = true;
                inner.paused_by_user = false;
                inner
                    .states
                    .transition_playback(PlaybackState::Loading)
                    .unwrap();
                if transient != PlaybackState::Loading {
                    inner.states.transition_playback(transient).unwrap();
                }
                (inner.generation, inner.seek_seq)
            };

            controller.pause().unwrap();
            assert!(
                controller.core.inner.lock().unwrap().paused_by_user,
                "expected paused_by_user=true after pause in {transient:?}"
            );

            // Second pause must be idempotent rather than unpausing.
            controller.pause().unwrap();
            assert!(
                controller.core.inner.lock().unwrap().paused_by_user,
                "expected paused_by_user to remain true on repeated pause in {transient:?}"
            );

            let res = controller
                .core
                .try_push_for_generation(generation, seek_seq, &cancel, &[0.1, -0.1], 1_000);
            assert!(matches!(res, PushResult::Pushed(2)));
            assert_eq!(
                controller.states().playback,
                PlaybackState::Paused,
                "expected first chunk after pause in {transient:?} to settle into Paused"
            );
            assert!(!output.is_playing());
        }
    }
}
