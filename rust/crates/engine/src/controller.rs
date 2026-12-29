//! End-to-end playback coordinator tying track resolution, `symphonia` decoder workers,
//! lock-free audio output, orthogonal state machines, and monotonic clock anchors together.

use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use async_trait::async_trait;
use bilibeats_core::bili::api::{BiliApi, ResolvedStream};
use bilibeats_core::error::{BiliError, Result};
use bilibeats_core::models::{AudioQuality, Track};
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

/// Resolves a Bilibili `bvid` into track metadata and a playable audio stream.
#[async_trait]
pub trait TrackResolver: Send + Sync {
    async fn resolve(&self, bvid: &str, quality: AudioQuality) -> Result<ResolvedTrackSource>;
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
            .first()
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
    preferred_quality: AudioQuality,
    epoch: Instant,
    inner: Mutex<ControllerInner>,
    states_tx: broadcast::Sender<EngineStates>,
    clock_tx: broadcast::Sender<PlaybackClockAnchor>,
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

    fn emit_states(&self, states: EngineStates) {
        let _ = self.states_tx.send(states);
    }

    fn emit_clock(&self, anchor: PlaybackClockAnchor) {
        let _ = self.clock_tx.send(anchor);
    }

    /// Push PCM samples strictly if `generation` is still active and not cancelled.
    ///
    /// Checking `inner.generation == generation` while pushing under the non-RT control mutex
    /// guarantees that a superseded generation can never write stale samples after
    /// `play_bvid`/`stop_playback`/`seek_ms` clears the ring buffer.
    fn try_push_for_generation(
        &self,
        generation: u64,
        cancel: &CancellationToken,
        samples: &[f32],
        chunk_pos_ms: u64,
    ) -> PushResult {
        let mut inner = self.inner.lock().unwrap();
        if inner.generation != generation || cancel.is_cancelled() {
            return PushResult::Cancelled;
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
            let states = inner.states;
            let anchor = self.clock_anchor_locked(&inner);
            drop(inner);
            self.emit_states(states);
            self.emit_clock(anchor);
        }
        PushResult::Pushed(pushed)
    }
}

enum PushResult {
    Pushed(usize),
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
        let shutdown = CancellationToken::new();

        let core = Arc::new(ControllerCore {
            resolver,
            output: output.clone(),
            launcher,
            preferred_quality,
            epoch: Instant::now(),
            inner: Mutex::new(ControllerInner {
                generation: 0,
                active_cancel: None,
                active_seek_tx: None,
                seek_seq: 0,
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
        let trimmed = bvid.trim().to_string();
        if trimmed.is_empty() {
            return Err(BiliError::InvalidArgument("bvid must not be empty".into()));
        }

        let cancel = CancellationToken::new();
        let (seek_tx, seek_rx) = watch::channel(None);

        let (generation, states, anchor) = {
            let mut inner = self.core.inner.lock().unwrap();
            inner.generation = inner.generation.wrapping_add(1);
            if let Some(prev) = inner.active_cancel.take() {
                prev.cancel();
            }
            inner.active_cancel = Some(cancel.clone());
            inner.active_seek_tx = Some(seek_tx);
            inner.duration_ms = None;
            inner.base_position_ms = 0;
            inner.base_frames_played = self.core.output.frames_played();
            inner.paused_by_user = false;
            inner.has_active_track = true;
            inner.awaiting_first_chunk = true;
            inner.last_error = None;

            self.core.output.set_playing(false);
            self.core.output.clear();

            let _ = inner.states.transition_playback(PlaybackState::Loading);
            let _ = inner.states.transition_network(NetworkState::Connecting);
            (
                inner.generation,
                inner.states,
                self.core.clock_anchor_locked(&inner),
            )
        };

        self.core.emit_states(states);
        self.core.emit_clock(anchor);

        let core = self.core.clone();
        self.runtime.spawn(run_track_generation(
            core, generation, trimmed, cancel, seek_rx,
        ));
        Ok(())
    }

    /// Toggle between playing and paused states with smooth 15ms gain ramping.
    pub fn toggle_pause(&self) -> Result<()> {
        let (states, anchor) = {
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
            (inner.states, self.core.clock_anchor_locked(&inner))
        };
        self.core.emit_states(states);
        self.core.emit_clock(anchor);
        Ok(())
    }

    /// Seek the active track to `position_ms` (clamped to track duration when known).
    pub fn seek_ms(&self, position_ms: u64) -> Result<()> {
        let (states, anchor) = {
            let mut inner = self.core.inner.lock().unwrap();
            if !inner.has_active_track || inner.states.playback == PlaybackState::Idle {
                return Ok(());
            }
            let target = inner
                .duration_ms
                .map_or(position_ms, |d| position_ms.min(d));
            inner.seek_seq = inner.seek_seq.wrapping_add(1);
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
            (inner.states, self.core.clock_anchor_locked(&inner))
        };
        self.core.emit_states(states);
        self.core.emit_clock(anchor);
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
        let (states, anchor) = {
            let mut inner = self.core.inner.lock().unwrap();
            inner.generation = inner.generation.wrapping_add(1);
            if let Some(prev) = inner.active_cancel.take() {
                prev.cancel();
            }
            inner.active_seek_tx = None;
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
            (inner.states, self.core.clock_anchor_locked(&inner))
        };
        self.core.emit_states(states);
        self.core.emit_clock(anchor);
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
                let maybe_anchor = {
                    let inner = core.inner.lock().unwrap();
                    (inner.states.playback == PlaybackState::Playing)
                        .then(|| core.clock_anchor_locked(&inner))
                };
                if let Some(anchor) = maybe_anchor {
                    core.emit_clock(anchor);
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
                let maybe_states = {
                    let mut inner = core.inner.lock().unwrap();
                    if inner.states.output_device == next_device {
                        None
                    } else if inner.states.transition_output_device(next_device).is_ok() {
                        Some(inner.states)
                    } else {
                        None
                    }
                };
                if let Some(states) = maybe_states {
                    core.emit_states(states);
                }
            }
        }
    }
}

async fn run_track_generation(
    core: Arc<ControllerCore>,
    generation: u64,
    bvid: String,
    cancel: CancellationToken,
    mut seek_rx: watch::Receiver<Option<(u64, u64)>>,
) {
    let resolved = tokio::select! {
        biased;
        _ = cancel.cancelled() => return,
        res = core.resolver.resolve(&bvid, core.preferred_quality) => res,
    };

    let resolved = match resolved {
        Ok(src) => src,
        Err(err) => {
            fail_generation(&core, generation, &cancel, err, true);
            return;
        }
    };

    if cancel.is_cancelled() {
        return;
    }

    let duration_hint_ms = (resolved.track.duration_secs > 0)
        .then_some(resolved.track.duration_secs.saturating_mul(1000));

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
        let _ = inner.states.transition_playback(PlaybackState::Buffering);
        let states = inner.states;
        let anchor = core.clock_anchor_locked(&inner);
        drop(inner);
        core.emit_states(states);
        core.emit_clock(anchor);
    }

    let net_relay = tokio::spawn(run_network_state_relay(
        core.clone(),
        generation,
        net_rx,
        cancel.clone(),
    ));

    let mut applied_seek_seq = 0_u64;
    let initial_seek = *seek_rx.borrow_and_update();
    if let Some((seq, target_ms)) = initial_seek
        && seq != applied_seek_seq
    {
        applied_seek_seq = seq;
        if let Some(h) = decoder_handle.as_ref() {
            let _ = h.seek(target_ms).await;
        }
    }

    let mut remix_buf = Vec::<f32>::new();

    loop {
        tokio::select! {
            biased;
            _ = cancel.cancelled() => break,
            changed = seek_rx.changed() => {
                if changed.is_ok() {
                    let pending_seek = *seek_rx.borrow_and_update();
                    if let Some((seq, target_ms)) = pending_seek
                        && seq != applied_seek_seq
                    {
                        applied_seek_seq = seq;
                        if let Some(h) = decoder_handle.as_ref()
                            && let Err(err) = h.seek(target_ms).await
                        {
                            fail_generation(&core, generation, &cancel, err, false);
                            break;
                        }
                    }
                }
            }
            maybe_ev = event_rx.recv() => {
                let Some(ev) = maybe_ev else {
                    break;
                };
                match ev {
                    DecoderEvent::Metadata { duration_ms, .. } => {
                        let maybe_anchor = {
                            let mut inner = core.inner.lock().unwrap();
                            if inner.generation != generation || cancel.is_cancelled() {
                                None
                            } else {
                                if inner.duration_ms.is_none() {
                                    inner.duration_ms = duration_ms;
                                }
                                Some(core.clock_anchor_locked(&inner))
                            }
                        };
                        if let Some(anchor) = maybe_anchor {
                            core.emit_clock(anchor);
                        }
                    }
                    DecoderEvent::Chunk(chunk) => {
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
                            if cancel.is_cancelled() {
                                break;
                            }
                            match core.try_push_for_generation(
                                generation,
                                &cancel,
                                &samples[offset..],
                                chunk.position_ms,
                            ) {
                                PushResult::Cancelled => break,
                                PushResult::Pushed(n) => {
                                    offset += n;
                                    if offset < samples.len() {
                                        tokio::select! {
                                            biased;
                                            _ = cancel.cancelled() => break,
                                            _ = tokio::time::sleep(PUSH_RETRY_INTERVAL) => {}
                                        }
                                    }
                                }
                            }
                        }
                    }
                    DecoderEvent::Seeked { position_ms } => {
                        let maybe_anchor = {
                            let mut inner = core.inner.lock().unwrap();
                            if inner.generation != generation || cancel.is_cancelled() {
                                None
                            } else {
                                inner.base_position_ms = position_ms;
                                inner.base_frames_played = core.output.frames_played();
                                inner.awaiting_first_chunk = true;
                                Some(core.clock_anchor_locked(&inner))
                            }
                        };
                        if let Some(anchor) = maybe_anchor {
                            core.emit_clock(anchor);
                        }
                    }
                    DecoderEvent::EndOfStream => {
                        while !cancel.is_cancelled() && core.output.buffered_samples() > 0 {
                            tokio::select! {
                                biased;
                                _ = cancel.cancelled() => break,
                                _ = tokio::time::sleep(DRAIN_POLL_INTERVAL) => {}
                            }
                        }
                        if cancel.is_cancelled() {
                            break;
                        }
                        let maybe_update = {
                            let mut inner = core.inner.lock().unwrap();
                            if inner.generation != generation || cancel.is_cancelled() {
                                None
                            } else {
                                inner.has_active_track = false;
                                inner.awaiting_first_chunk = false;
                                inner.paused_by_user = false;
                                inner.base_position_ms = inner.duration_ms.unwrap_or(0);
                                inner.base_frames_played = core.output.frames_played();
                                core.output.set_playing(false);
                                let _ = inner.states.transition_playback(PlaybackState::Idle);
                                let _ = inner.states.transition_network(NetworkState::Disconnected);
                                Some((inner.states, core.clock_anchor_locked(&inner)))
                            }
                        };
                        if let Some((states, anchor)) = maybe_update {
                            core.emit_states(states);
                            core.emit_clock(anchor);
                        }
                        break;
                    }
                    DecoderEvent::Error(err) => {
                        fail_generation(&core, generation, &cancel, err, false);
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
                let maybe_states = {
                    let mut inner = core.inner.lock().unwrap();
                    if inner.generation != generation
                        || cancel.is_cancelled()
                        || inner.states.network == next_net
                    {
                        None
                    } else if inner.states.transition_network(next_net).is_ok() {
                        Some(inner.states)
                    } else {
                        None
                    }
                };
                if let Some(states) = maybe_states {
                    core.emit_states(states);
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
    mark_network_exhausted: bool,
) {
    let maybe_update = {
        let mut inner = core.inner.lock().unwrap();
        if inner.generation != generation || cancel.is_cancelled() {
            None
        } else {
            inner.has_active_track = false;
            inner.awaiting_first_chunk = false;
            inner.last_error = Some(err.to_string());
            core.output.set_playing(false);
            core.output.clear();
            let _ = inner.states.transition_playback(PlaybackState::Failed);
            if mark_network_exhausted {
                let _ = inner.states.transition_network(NetworkState::Exhausted);
            }
            Some((inner.states, core.clock_anchor_locked(&inner)))
        }
    };
    if let Some((states, anchor)) = maybe_update {
        core.emit_states(states);
        core.emit_clock(anchor);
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
