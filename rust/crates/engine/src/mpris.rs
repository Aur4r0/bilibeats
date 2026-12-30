//! Linux MPRIS 2.2 service (`org.mpris.MediaPlayer2` & `org.mpris.MediaPlayer2.Player`)
//! over Session D-Bus via `zbus` (pure Rust, no OpenSSL).

use std::collections::HashMap;
use std::sync::{Arc, RwLock, Weak};
use std::time::Instant;

use bilibeats_core::error::{BiliError, Result};
use bilibeats_core::models::{PlayMode, QueueSnapshot, Track};
use tokio::sync::{mpsc, watch};
use tokio_util::sync::CancellationToken;
use zbus::fdo::{RequestNameFlags, RequestNameReply};
use zbus::object_server::SignalEmitter;
use zbus::zvariant::{ObjectPath, OwnedValue, Value};

use crate::app_service::ServiceCore;
use crate::controller::PlaybackClockAnchor;
use crate::state::{EngineStates, PlaybackState};

pub const MPRIS_OBJECT_PATH: &str = "/org/mpris/MediaPlayer2";
pub const MPRIS_BUS_NAME: &str = "org.mpris.MediaPlayer2.BiliBeats";
pub const MPRIS_IDENTITY: &str = "BiliBeats";
pub const MPRIS_DESKTOP_ENTRY: &str = "io.github.sh1j13.BiliBeats";
pub const MPRIS_NO_TRACK_PATH: &str = "/org/mpris/MediaPlayer2/TrackList/NoTrack";

/// Threshold above which a position jump relative to interpolated expectation emits `Seeked`.
const SEEK_SIGNAL_JUMP_THRESHOLD_US: i64 = 1_500_000;

/// Maps internal [`PlaybackState`] to an MPRIS 2.2 `PlaybackStatus` string.
pub fn playback_status_str(state: PlaybackState) -> &'static str {
    match state {
        PlaybackState::Playing
        | PlaybackState::Loading
        | PlaybackState::Buffering
        | PlaybackState::Seeking
        | PlaybackState::Recovering => "Playing",
        PlaybackState::Paused => "Paused",
        PlaybackState::Idle | PlaybackState::Failed => "Stopped",
    }
}

/// Returns `true` when MPRIS `Play` should call `toggle_pause` to resume playback.
pub fn should_toggle_for_play(state: PlaybackState) -> bool {
    matches!(state, PlaybackState::Paused)
}

/// Returns `true` when MPRIS `Play` should start the active/first queue item from idle/failed.
pub fn should_start_idle_track(state: PlaybackState) -> bool {
    matches!(state, PlaybackState::Idle | PlaybackState::Failed)
}

/// Returns `true` when MPRIS `Pause` should request pausing playback (matches every
/// state exposed as `PlaybackStatus = "Playing"`).
pub fn should_toggle_for_pause(state: PlaybackState) -> bool {
    matches!(
        state,
        PlaybackState::Playing
            | PlaybackState::Loading
            | PlaybackState::Buffering
            | PlaybackState::Seeking
            | PlaybackState::Recovering
    )
}

/// Maps [`PlayMode`] to an MPRIS 2.2 `LoopStatus` string.
pub fn loop_status_str(mode: PlayMode) -> &'static str {
    match mode {
        PlayMode::Sequential | PlayMode::Shuffle => "None",
        PlayMode::LoopOne => "Track",
        PlayMode::LoopAll => "Playlist",
    }
}

/// Parses an MPRIS 2.2 `LoopStatus` string into a [`PlayMode`].
pub fn play_mode_from_loop_status(status: &str) -> Result<PlayMode> {
    match status {
        "None" => Ok(PlayMode::Sequential),
        "Track" => Ok(PlayMode::LoopOne),
        "Playlist" => Ok(PlayMode::LoopAll),
        other => Err(BiliError::InvalidArgument(format!(
            "invalid MPRIS LoopStatus '{other}'; expected None, Track, or Playlist"
        ))),
    }
}

/// Returns whether [`PlayMode`] represents shuffled playback.
pub fn is_shuffle(mode: PlayMode) -> bool {
    matches!(mode, PlayMode::Shuffle)
}

/// Computes the next [`PlayMode`] when MPRIS `Shuffle` is set.
pub fn play_mode_from_shuffle(current: PlayMode, shuffle: bool) -> PlayMode {
    if shuffle {
        PlayMode::Shuffle
    } else if current == PlayMode::Shuffle {
        PlayMode::Sequential
    } else {
        current
    }
}

fn sanitize_object_path_segment(raw: &str) -> String {
    let sanitized: String = raw
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect();
    if sanitized.is_empty() {
        "none".to_string()
    } else {
        sanitized
    }
}

/// Builds a valid D-Bus `ObjectPath` for `mpris:trackid`.
pub fn track_object_path(track: Option<&Track>) -> ObjectPath<'static> {
    let Some(track) = track else {
        return ObjectPath::try_from(MPRIS_NO_TRACK_PATH).expect("valid static NoTrack path");
    };
    let bvid = sanitize_object_path_segment(track.id.bvid.trim());
    let cid = sanitize_object_path_segment(track.id.cid.trim());
    let raw = format!("/io/github/sh1j13/BiliBeats/track/{bvid}/{cid}");
    ObjectPath::try_from(raw)
        .unwrap_or_else(|_| ObjectPath::try_from(MPRIS_NO_TRACK_PATH).expect("valid NoTrack path"))
}

fn normalize_art_url(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    if trimmed.starts_with("//") {
        Some(format!("https:{trimmed}"))
    } else {
        Some(trimmed.to_string())
    }
}

/// Builds the MPRIS 2.2 `Metadata` dictionary (`a{sv}`) for the active track.
pub fn build_metadata(
    track: Option<&Track>,
    duration_ms_override: Option<u64>,
) -> HashMap<String, OwnedValue> {
    let mut map = HashMap::new();
    let track_path = track_object_path(track);
    if let Ok(val) = OwnedValue::try_from(Value::from(track_path)) {
        map.insert("mpris:trackid".to_string(), val);
    }
    let Some(track) = track else {
        return map;
    };

    if let Ok(val) = OwnedValue::try_from(Value::from(track.title.clone())) {
        map.insert("xesam:title".to_string(), val);
    }
    if let Ok(val) = OwnedValue::try_from(Value::from(vec![track.artist.name.clone()])) {
        map.insert("xesam:artist".to_string(), val);
    }
    if let Some(art_url) = normalize_art_url(&track.cover_url)
        && let Ok(val) = OwnedValue::try_from(Value::from(art_url))
    {
        map.insert("mpris:artUrl".to_string(), val);
    }
    let duration_ms = duration_ms_override
        .filter(|&d| d > 0)
        .unwrap_or_else(|| track.duration_secs.saturating_mul(1000));
    if duration_ms > 0 {
        let length_us = duration_ms.saturating_mul(1000).min(i64::MAX as u64) as i64;
        if let Ok(val) = OwnedValue::try_from(Value::from(length_us)) {
            map.insert("mpris:length".to_string(), val);
        }
    }
    map
}

/// Computes the interpolated MPRIS `Position` in microseconds from a clock anchor.
pub fn compute_position_us(anchor: &PlaybackClockAnchor, elapsed_since_anchor_ms: u64) -> i64 {
    let rate = if anchor.playback_rate.is_finite() && anchor.playback_rate >= 0.0 {
        anchor.playback_rate as f64
    } else {
        1.0
    };
    let delta_ms = if anchor.is_playing {
        (elapsed_since_anchor_ms as f64 * rate) as u64
    } else {
        0
    };
    let raw_ms = anchor.position_ms.saturating_add(delta_ms);
    let clamped_ms = anchor.duration_ms.map_or(raw_ms, |d| raw_ms.min(d));
    clamped_ms.saturating_mul(1000).min(i64::MAX as u64) as i64
}

/// Applies a signed relative MPRIS `Seek(offset_us)` and clamps the target in milliseconds.
pub fn clamp_seek_offset_ms(
    current_pos_ms: u64,
    offset_us: i64,
    duration_ms: Option<u64>,
) -> u64 {
    let current_us = (current_pos_ms as i128).saturating_mul(1000);
    let target_us = current_us.saturating_add(offset_us as i128).max(0);
    let target_ms = (target_us / 1000) as u64;
    duration_ms.map_or(target_ms, |d| target_ms.min(d))
}

/// Validates and clamps an absolute MPRIS `SetPosition(position_us)` target in milliseconds.
/// Returns `None` for negative targets per MPRIS 2.2.
pub fn clamp_set_position_ms(position_us: i64, duration_ms: Option<u64>) -> Option<u64> {
    if position_us < 0 {
        return None;
    }
    let target_ms = (position_us as u64) / 1000;
    Some(duration_ms.map_or(target_ms, |d| target_ms.min(d)))
}

/// Returns whether MPRIS `CanGoNext` should be `true`.
pub fn can_go_next(queue: &QueueSnapshot) -> bool {
    if queue.items.is_empty() {
        return false;
    }
    if matches!(queue.play_mode, PlayMode::LoopAll | PlayMode::Shuffle) {
        return true;
    }
    match queue.current_index {
        Some(idx) => idx + 1 < queue.items.len(),
        None => false,
    }
}

/// Returns whether MPRIS `CanGoPrevious` should be `true`.
pub fn can_go_previous(queue: &QueueSnapshot) -> bool {
    !queue.items.is_empty()
}

/// Returns whether MPRIS `CanSeek` should be `true`.
pub fn can_seek(state: PlaybackState, has_track: bool) -> bool {
    has_track && !matches!(state, PlaybackState::Idle | PlaybackState::Failed)
}

/// Formats the fallback D-Bus bus name when `org.mpris.MediaPlayer2.BiliBeats` is already owned.
pub fn fallback_bus_name(pid: u32) -> String {
    format!("{MPRIS_BUS_NAME}.instance{pid}")
}

#[derive(Clone, Debug)]
struct MprisSnapshot {
    states: EngineStates,
    clock: PlaybackClockAnchor,
    clock_received_at: Instant,
    queue: QueueSnapshot,
    volume: f32,
}

impl MprisSnapshot {
    fn current_track(&self) -> Option<&Track> {
        self.queue
            .current_index
            .and_then(|idx| self.queue.items.get(idx))
    }

    fn interpolated_position_us(&self) -> i64 {
        if self.states.playback == PlaybackState::Idle && self.current_track().is_some() {
            return self
                .queue
                .position_ms
                .saturating_mul(1000)
                .min(i64::MAX as u64) as i64;
        }
        let elapsed_ms = self.clock_received_at.elapsed().as_millis() as u64;
        compute_position_us(&self.clock, elapsed_ms)
    }

    fn current_duration_ms(&self) -> Option<u64> {
        self.clock.duration_ms.filter(|&d| d > 0).or_else(|| {
            self.current_track()
                .map(|t| t.duration_secs.saturating_mul(1000))
                .filter(|&d| d > 0)
        })
    }

    fn metadata(&self) -> HashMap<String, OwnedValue> {
        build_metadata(self.current_track(), self.clock.duration_ms)
    }

    fn playback_status(&self) -> &'static str {
        playback_status_str(self.states.playback)
    }

    fn loop_status(&self) -> &'static str {
        loop_status_str(self.queue.play_mode)
    }

    fn shuffle(&self) -> bool {
        is_shuffle(self.queue.play_mode)
    }

    fn can_go_next(&self) -> bool {
        can_go_next(&self.queue)
    }

    fn can_go_previous(&self) -> bool {
        can_go_previous(&self.queue)
    }

    fn can_play(&self) -> bool {
        !self.queue.items.is_empty()
    }

    fn can_pause(&self) -> bool {
        !self.queue.items.is_empty()
    }

    fn can_seek(&self) -> bool {
        can_seek(self.states.playback, self.current_track().is_some())
    }
}

struct MprisRoot;

#[zbus::interface(name = "org.mpris.MediaPlayer2")]
impl MprisRoot {
    fn raise(&self) {}

    fn quit(&self) {}

    #[zbus(property)]
    fn can_quit(&self) -> bool {
        false
    }

    #[zbus(property)]
    fn can_raise(&self) -> bool {
        false
    }

    #[zbus(property)]
    fn has_track_list(&self) -> bool {
        false
    }

    #[zbus(property)]
    fn identity(&self) -> String {
        MPRIS_IDENTITY.to_string()
    }

    #[zbus(property)]
    fn desktop_entry(&self) -> String {
        MPRIS_DESKTOP_ENTRY.to_string()
    }

    #[zbus(property)]
    fn supported_uri_schemes(&self) -> Vec<String> {
        Vec::new()
    }

    #[zbus(property)]
    fn supported_mime_types(&self) -> Vec<String> {
        Vec::new()
    }
}

struct MprisPlayer {
    core: Weak<ServiceCore>,
    snapshot: Arc<RwLock<MprisSnapshot>>,
}

#[zbus::interface(name = "org.mpris.MediaPlayer2.Player")]
impl MprisPlayer {
    fn next(&self) -> zbus::fdo::Result<()> {
        if let Some(core) = self.core.upgrade()
            && let Err(err) = core.next_track()
        {
            tracing::debug!(err = %err, "MPRIS Next failed");
        }
        Ok(())
    }

    fn previous(&self) -> zbus::fdo::Result<()> {
        if let Some(core) = self.core.upgrade()
            && let Err(err) = core.prev_track()
        {
            tracing::debug!(err = %err, "MPRIS Previous failed");
        }
        Ok(())
    }

    fn pause(&self) -> zbus::fdo::Result<()> {
        if let Some(core) = self.core.upgrade()
            && let Err(err) = core.pause()
        {
            tracing::debug!(err = %err, "MPRIS Pause failed");
        }
        Ok(())
    }

    fn play_pause(&self) -> zbus::fdo::Result<()> {
        if let Some(core) = self.core.upgrade() {
            let state = core.states().playback;
            if should_start_idle_track(state) {
                let queue = core.queue_snapshot();
                if let Some(idx) = queue
                    .current_index
                    .or_else(|| (!queue.items.is_empty()).then_some(0))
                    && let Err(err) = core.play_queue_index(idx)
                {
                    tracing::debug!(err = %err, "MPRIS PlayPause start failed");
                }
            } else if let Err(err) = core.toggle_pause() {
                tracing::debug!(err = %err, "MPRIS PlayPause failed");
            }
        }
        Ok(())
    }

    fn stop(&self) -> zbus::fdo::Result<()> {
        if let Some(core) = self.core.upgrade()
            && let Err(err) = core.stop_playback()
        {
            tracing::debug!(err = %err, "MPRIS Stop failed");
        }
        Ok(())
    }

    fn play(&self) -> zbus::fdo::Result<()> {
        if let Some(core) = self.core.upgrade() {
            let state = core.states().playback;
            if should_toggle_for_play(state) {
                if let Err(err) = core.toggle_pause() {
                    tracing::debug!(err = %err, "MPRIS Play resume failed");
                }
            } else if should_start_idle_track(state) {
                let queue = core.queue_snapshot();
                if let Some(idx) = queue
                    .current_index
                    .or_else(|| (!queue.items.is_empty()).then_some(0))
                    && let Err(err) = core.play_queue_index(idx)
                {
                    tracing::debug!(err = %err, "MPRIS Play start failed");
                }
            }
        }
        Ok(())
    }

    async fn seek(
        &self,
        offset: i64,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> zbus::fdo::Result<()> {
        let Some(core) = self.core.upgrade() else {
            return Ok(());
        };
        let (current_pos_ms, duration_ms, can_do_seek) = {
            let snap = self.snapshot.read().unwrap();
            let cur_ms = (snap.interpolated_position_us().max(0) as u64) / 1000;
            (cur_ms, snap.current_duration_ms(), snap.can_seek())
        };
        if !can_do_seek {
            return Ok(());
        }
        let target_ms = clamp_seek_offset_ms(current_pos_ms, offset, duration_ms);
        if let Err(err) = core.seek_ms(target_ms) {
            tracing::debug!(err = %err, "MPRIS Seek failed");
            return Ok(());
        }
        let target_us = target_ms.saturating_mul(1000).min(i64::MAX as u64) as i64;
        let _ = Self::seeked(&emitter, target_us).await;
        Ok(())
    }

    async fn set_position(
        &self,
        track_id: ObjectPath<'_>,
        position: i64,
        #[zbus(signal_emitter)] emitter: SignalEmitter<'_>,
    ) -> zbus::fdo::Result<()> {
        let Some(core) = self.core.upgrade() else {
            return Ok(());
        };
        let (expected_path, duration_ms, can_do_seek) = {
            let snap = self.snapshot.read().unwrap();
            (
                track_object_path(snap.current_track()),
                snap.current_duration_ms(),
                snap.can_seek(),
            )
        };
        if !can_do_seek || track_id.as_str() != expected_path.as_str() {
            return Ok(());
        }
        let Some(target_ms) = clamp_set_position_ms(position, duration_ms) else {
            return Ok(());
        };
        if let Err(err) = core.seek_ms(target_ms) {
            tracing::debug!(err = %err, "MPRIS SetPosition failed");
            return Ok(());
        }
        let target_us = target_ms.saturating_mul(1000).min(i64::MAX as u64) as i64;
        let _ = Self::seeked(&emitter, target_us).await;
        Ok(())
    }

    fn open_uri(&self, _uri: &str) -> zbus::fdo::Result<()> {
        Ok(())
    }

    #[zbus(signal)]
    async fn seeked(emitter: &SignalEmitter<'_>, position: i64) -> zbus::Result<()>;

    #[zbus(property)]
    fn playback_status(&self) -> String {
        self.snapshot.read().unwrap().playback_status().to_string()
    }

    #[zbus(property)]
    fn loop_status(&self) -> String {
        self.snapshot.read().unwrap().loop_status().to_string()
    }

    #[zbus(property)]
    fn set_loop_status(&self, status: &str) -> zbus::fdo::Result<()> {
        let mode = play_mode_from_loop_status(status)
            .map_err(|err| zbus::fdo::Error::InvalidArgs(err.to_string()))?;
        if let Some(core) = self.core.upgrade()
            && let Err(err) = core.set_play_mode(mode)
        {
            return Err(zbus::fdo::Error::Failed(err.to_string()));
        }
        Ok(())
    }

    #[zbus(property)]
    fn rate(&self) -> f64 {
        1.0
    }

    #[zbus(property)]
    fn set_rate(&self, _rate: f64) {}

    #[zbus(property)]
    fn shuffle(&self) -> bool {
        self.snapshot.read().unwrap().shuffle()
    }

    #[zbus(property)]
    fn set_shuffle(&self, shuffle: bool) -> zbus::fdo::Result<()> {
        if let Some(core) = self.core.upgrade() {
            let current = core.queue_snapshot().play_mode;
            let next = play_mode_from_shuffle(current, shuffle);
            if next != current
                && let Err(err) = core.set_play_mode(next)
            {
                return Err(zbus::fdo::Error::Failed(err.to_string()));
            }
        }
        Ok(())
    }

    #[zbus(property)]
    fn metadata(&self) -> HashMap<String, OwnedValue> {
        self.snapshot.read().unwrap().metadata()
    }

    #[zbus(property)]
    fn volume(&self) -> f64 {
        self.snapshot.read().unwrap().volume as f64
    }

    #[zbus(property)]
    fn set_volume(&self, volume: f64) -> zbus::fdo::Result<()> {
        if !volume.is_finite() {
            return Err(zbus::fdo::Error::InvalidArgs(
                "volume must be finite".into(),
            ));
        }
        let clamped = volume.clamp(0.0, 1.0) as f32;
        if let Some(core) = self.core.upgrade()
            && let Err(err) = core.set_volume(clamped)
        {
            return Err(zbus::fdo::Error::Failed(err.to_string()));
        }
        Ok(())
    }

    #[zbus(property(emits_changed_signal = "false"))]
    fn position(&self) -> i64 {
        self.snapshot.read().unwrap().interpolated_position_us()
    }

    #[zbus(property)]
    fn minimum_rate(&self) -> f64 {
        1.0
    }

    #[zbus(property)]
    fn maximum_rate(&self) -> f64 {
        1.0
    }

    #[zbus(property)]
    fn can_go_next(&self) -> bool {
        self.snapshot.read().unwrap().can_go_next()
    }

    #[zbus(property)]
    fn can_go_previous(&self) -> bool {
        self.snapshot.read().unwrap().can_go_previous()
    }

    #[zbus(property)]
    fn can_play(&self) -> bool {
        self.snapshot.read().unwrap().can_play()
    }

    #[zbus(property)]
    fn can_pause(&self) -> bool {
        self.snapshot.read().unwrap().can_pause()
    }

    #[zbus(property)]
    fn can_seek(&self) -> bool {
        self.snapshot.read().unwrap().can_seek()
    }

    #[zbus(property)]
    fn can_control(&self) -> bool {
        true
    }
}

async fn acquire_mpris_bus_name(connection: &zbus::Connection) -> Option<String> {
    let flags = RequestNameFlags::DoNotQueue.into();
    match connection
        .request_name_with_flags(MPRIS_BUS_NAME, flags)
        .await
    {
        Ok(RequestNameReply::PrimaryOwner | RequestNameReply::AlreadyOwner) => {
            Some(MPRIS_BUS_NAME.to_string())
        }
        Ok(other) => {
            tracing::warn!(
                bus_name = MPRIS_BUS_NAME,
                reply = ?other,
                "primary MPRIS bus name unavailable; trying per-instance fallback"
            );
            let fallback = fallback_bus_name(std::process::id());
            match connection
                .request_name_with_flags(fallback.as_str(), flags)
                .await
            {
                Ok(RequestNameReply::PrimaryOwner | RequestNameReply::AlreadyOwner) => {
                    Some(fallback)
                }
                Ok(reply) => {
                    tracing::warn!(bus_name = %fallback, reply = ?reply, "fallback MPRIS bus name unavailable; MPRIS disabled");
                    None
                }
                Err(err) => {
                    tracing::warn!(bus_name = %fallback, err = %err, "failed to acquire fallback MPRIS bus name; MPRIS disabled");
                    None
                }
            }
        }
        Err(err) => {
            tracing::warn!(bus_name = MPRIS_BUS_NAME, err = %err, "failed to acquire MPRIS bus name; MPRIS disabled");
            None
        }
    }
}

/// Runs the Linux MPRIS 2.2 D-Bus bridge until `shutdown` is cancelled or `ServiceCore` drops.
///
/// Holds only a [`Weak`] reference to `ServiceCore` so it never creates a reference cycle
/// preventing [`crate::app_service::AppService`] shutdown.
pub(crate) async fn run_mpris_bridge(
    core: Weak<ServiceCore>,
    mut states_rx: mpsc::Receiver<EngineStates>,
    mut clock_rx: mpsc::Receiver<PlaybackClockAnchor>,
    mut queue_rx: mpsc::Receiver<QueueSnapshot>,
    mut volume_rx: watch::Receiver<f32>,
    shutdown: CancellationToken,
) {
    let connection = tokio::select! {
        biased;
        _ = shutdown.cancelled() => return,
        res = zbus::Connection::session() => match res {
            Ok(conn) => conn,
            Err(err) => {
                tracing::warn!(err = %err, "Session D-Bus unavailable; MPRIS disabled");
                return;
            }
        }
    };

    let Some(initial_core) = core.upgrade() else {
        return;
    };
    let initial_snapshot = MprisSnapshot {
        states: initial_core.states(),
        clock: initial_core.clock_anchor(),
        clock_received_at: Instant::now(),
        queue: initial_core.queue_snapshot(),
        volume: *volume_rx.borrow_and_update(),
    };
    drop(initial_core);

    let snapshot = Arc::new(RwLock::new(initial_snapshot));
    let player = MprisPlayer {
        core: core.clone(),
        snapshot: snapshot.clone(),
    };

    let object_server = connection.object_server();
    if let Err(err) = object_server.at(MPRIS_OBJECT_PATH, MprisRoot).await {
        tracing::warn!(err = %err, "failed to register org.mpris.MediaPlayer2; MPRIS disabled");
        return;
    }
    if let Err(err) = object_server.at(MPRIS_OBJECT_PATH, player).await {
        tracing::warn!(err = %err, "failed to register org.mpris.MediaPlayer2.Player; MPRIS disabled");
        return;
    }

    let Some(owned_name) = acquire_mpris_bus_name(&connection).await else {
        return;
    };
    tracing::info!(bus_name = %owned_name, "MPRIS 2.2 service registered on Session D-Bus");

    let Ok(player_iface) = object_server
        .interface::<_, MprisPlayer>(MPRIS_OBJECT_PATH)
        .await
    else {
        return;
    };

    let mut prev_status = snapshot.read().unwrap().playback_status();
    let mut prev_loop = snapshot.read().unwrap().loop_status();
    let mut prev_shuffle = snapshot.read().unwrap().shuffle();
    let mut prev_can_next = snapshot.read().unwrap().can_go_next();
    let mut prev_can_prev = snapshot.read().unwrap().can_go_previous();
    let mut prev_can_play = snapshot.read().unwrap().can_play();
    let mut prev_can_pause = snapshot.read().unwrap().can_pause();
    let mut prev_can_seek = snapshot.read().unwrap().can_seek();
    let mut prev_volume = snapshot.read().unwrap().volume;
    let mut prev_track_path = track_object_path(snapshot.read().unwrap().current_track());
    let mut prev_duration_ms = snapshot.read().unwrap().clock.duration_ms;

    loop {
        tokio::select! {
            biased;
            _ = shutdown.cancelled() => break,
            maybe_states = states_rx.recv() => {
                let Some(next_states) = maybe_states else {
                    break;
                };
                snapshot.write().unwrap().states = next_states;
            }
            maybe_clock = clock_rx.recv() => {
                let Some(next_clock) = maybe_clock else {
                    break;
                };
                let (expected_us, actual_us, was_playing) = {
                    let mut snap = snapshot.write().unwrap();
                    let expected = snap.interpolated_position_us();
                    let was_playing = snap.clock.is_playing;
                    snap.clock = next_clock;
                    snap.clock_received_at = Instant::now();
                    let actual = snap.interpolated_position_us();
                    (expected, actual, was_playing)
                };
                if was_playing && (actual_us - expected_us).abs() > SEEK_SIGNAL_JUMP_THRESHOLD_US {
                    let emitter = player_iface.signal_emitter();
                    let _ = MprisPlayer::seeked(emitter, actual_us).await;
                }
            }
            maybe_queue = queue_rx.recv() => {
                let Some(next_queue) = maybe_queue else {
                    break;
                };
                snapshot.write().unwrap().queue = next_queue;
            }
            changed = volume_rx.changed() => {
                if changed.is_err() {
                    break;
                }
                let next_vol = *volume_rx.borrow_and_update();
                snapshot.write().unwrap().volume = next_vol;
            }
        }

        if core.strong_count() == 0 {
            break;
        }

        let (
            cur_status,
            cur_loop,
            cur_shuffle,
            cur_can_next,
            cur_can_prev,
            cur_can_play,
            cur_can_pause,
            cur_can_seek,
            cur_volume,
            cur_track_path,
            cur_duration_ms,
        ) = {
            let snap = snapshot.read().unwrap();
            (
                snap.playback_status(),
                snap.loop_status(),
                snap.shuffle(),
                snap.can_go_next(),
                snap.can_go_previous(),
                snap.can_play(),
                snap.can_pause(),
                snap.can_seek(),
                snap.volume,
                track_object_path(snap.current_track()),
                snap.clock.duration_ms,
            )
        };

        let iface_ref = player_iface.get().await;
        let emitter = player_iface.signal_emitter();

        if cur_status != prev_status {
            prev_status = cur_status;
            let _ = iface_ref.playback_status_changed(emitter).await;
        }
        if cur_loop != prev_loop {
            prev_loop = cur_loop;
            let _ = iface_ref.loop_status_changed(emitter).await;
        }
        if cur_shuffle != prev_shuffle {
            prev_shuffle = cur_shuffle;
            let _ = iface_ref.shuffle_changed(emitter).await;
        }
        if cur_can_next != prev_can_next {
            prev_can_next = cur_can_next;
            let _ = iface_ref.can_go_next_changed(emitter).await;
        }
        if cur_can_prev != prev_can_prev {
            prev_can_prev = cur_can_prev;
            let _ = iface_ref.can_go_previous_changed(emitter).await;
        }
        if cur_can_play != prev_can_play {
            prev_can_play = cur_can_play;
            let _ = iface_ref.can_play_changed(emitter).await;
        }
        if cur_can_pause != prev_can_pause {
            prev_can_pause = cur_can_pause;
            let _ = iface_ref.can_pause_changed(emitter).await;
        }
        if cur_can_seek != prev_can_seek {
            prev_can_seek = cur_can_seek;
            let _ = iface_ref.can_seek_changed(emitter).await;
        }
        if (cur_volume - prev_volume).abs() > f32::EPSILON {
            prev_volume = cur_volume;
            let _ = iface_ref.volume_changed(emitter).await;
        }
        if cur_track_path != prev_track_path || cur_duration_ms != prev_duration_ms {
            prev_track_path = cur_track_path;
            prev_duration_ms = cur_duration_ms;
            let _ = iface_ref.metadata_changed(emitter).await;
        }
    }

    tracing::debug!(bus_name = %owned_name, "shutting down MPRIS 2.2 service");
    drop(player_iface);
    drop(connection);
}

#[cfg(test)]
mod tests {
    use super::*;
    use bilibeats_core::models::{Artist, TrackId};

    fn sample_track(bvid: &str, cid: &str, cover_url: &str, duration_secs: u64) -> Track {
        Track {
            id: TrackId::new(bvid, cid),
            title: "Midnight City".into(),
            artist: Artist {
                id: Some("42".into()),
                name: "Synth Artist".into(),
            },
            duration_secs,
            cover_url: cover_url.into(),
            page_count: 1,
            part_title: None,
        }
    }

    fn empty_queue() -> QueueSnapshot {
        QueueSnapshot {
            items: Vec::new(),
            current_index: None,
            position_ms: 0,
            play_mode: PlayMode::Sequential,
        }
    }

    #[test]
    fn playback_status_maps_all_states() {
        assert_eq!(playback_status_str(PlaybackState::Playing), "Playing");
        assert_eq!(playback_status_str(PlaybackState::Loading), "Playing");
        assert_eq!(playback_status_str(PlaybackState::Buffering), "Playing");
        assert_eq!(playback_status_str(PlaybackState::Seeking), "Playing");
        assert_eq!(playback_status_str(PlaybackState::Recovering), "Playing");
        assert_eq!(playback_status_str(PlaybackState::Paused), "Paused");
        assert_eq!(playback_status_str(PlaybackState::Idle), "Stopped");
        assert_eq!(playback_status_str(PlaybackState::Failed), "Stopped");
    }

    #[test]
    fn play_and_pause_guards_never_blindly_toggle() {
        assert!(should_toggle_for_play(PlaybackState::Paused));
        assert!(!should_toggle_for_play(PlaybackState::Playing));
        assert!(!should_toggle_for_play(PlaybackState::Buffering));
        assert!(!should_toggle_for_play(PlaybackState::Idle));

        assert!(should_start_idle_track(PlaybackState::Idle));
        assert!(should_start_idle_track(PlaybackState::Failed));
        assert!(!should_start_idle_track(PlaybackState::Paused));
        assert!(!should_start_idle_track(PlaybackState::Playing));

        assert!(should_toggle_for_pause(PlaybackState::Playing));
        assert!(should_toggle_for_pause(PlaybackState::Loading));
        assert!(should_toggle_for_pause(PlaybackState::Buffering));
        assert!(should_toggle_for_pause(PlaybackState::Seeking));
        assert!(should_toggle_for_pause(PlaybackState::Recovering));
        assert!(!should_toggle_for_pause(PlaybackState::Paused));
        assert!(!should_toggle_for_pause(PlaybackState::Idle));
        assert!(!should_toggle_for_pause(PlaybackState::Failed));
        for state in [
            PlaybackState::Idle,
            PlaybackState::Loading,
            PlaybackState::Buffering,
            PlaybackState::Playing,
            PlaybackState::Paused,
            PlaybackState::Seeking,
            PlaybackState::Recovering,
            PlaybackState::Failed,
        ] {
            assert_eq!(
                should_toggle_for_pause(state),
                playback_status_str(state) == "Playing"
            );
        }
    }

    #[test]
    fn loop_status_and_shuffle_round_trip() {
        assert_eq!(loop_status_str(PlayMode::Sequential), "None");
        assert_eq!(loop_status_str(PlayMode::LoopOne), "Track");
        assert_eq!(loop_status_str(PlayMode::LoopAll), "Playlist");
        assert_eq!(loop_status_str(PlayMode::Shuffle), "None");

        assert_eq!(
            play_mode_from_loop_status("None").unwrap(),
            PlayMode::Sequential
        );
        assert_eq!(
            play_mode_from_loop_status("Track").unwrap(),
            PlayMode::LoopOne
        );
        assert_eq!(
            play_mode_from_loop_status("Playlist").unwrap(),
            PlayMode::LoopAll
        );
        assert!(play_mode_from_loop_status("Invalid").is_err());

        assert!(is_shuffle(PlayMode::Shuffle));
        assert!(!is_shuffle(PlayMode::Sequential));
        assert!(!is_shuffle(PlayMode::LoopAll));
        assert!(!is_shuffle(PlayMode::LoopOne));

        assert_eq!(
            play_mode_from_shuffle(PlayMode::Sequential, true),
            PlayMode::Shuffle
        );
        assert_eq!(
            play_mode_from_shuffle(PlayMode::Shuffle, false),
            PlayMode::Sequential
        );
        assert_eq!(
            play_mode_from_shuffle(PlayMode::LoopAll, false),
            PlayMode::LoopAll
        );
    }

    #[test]
    fn track_object_path_sanitizes_invalid_chars_and_handles_none() {
        assert_eq!(track_object_path(None).as_str(), MPRIS_NO_TRACK_PATH);

        let track = sample_track("BV1xx-41.1c 7mD", "", "", 120);
        let path = track_object_path(Some(&track));
        assert_eq!(
            path.as_str(),
            "/io/github/sh1j13/BiliBeats/track/BV1xx_41_1c_7mD/none"
        );
        assert!(ObjectPath::try_from(path.as_str()).is_ok());
    }

    #[test]
    fn build_metadata_populates_and_normalizes_fields() {
        let empty = build_metadata(None, None);
        assert_eq!(empty.len(), 1);
        let no_track_val: ObjectPath<'_> =
            empty["mpris:trackid"].try_clone().unwrap().try_into().unwrap();
        assert_eq!(no_track_val.as_str(), MPRIS_NO_TRACK_PATH);

        let track = sample_track("BV1abc", "999", "//i0.hdslb.com/cover.jpg", 180);
        let meta = build_metadata(Some(&track), Some(185_500));

        let tid: ObjectPath<'_> =
            meta["mpris:trackid"].try_clone().unwrap().try_into().unwrap();
        assert_eq!(tid.as_str(), "/io/github/sh1j13/BiliBeats/track/BV1abc/999");

        let title: String = meta["xesam:title"].try_clone().unwrap().try_into().unwrap();
        assert_eq!(title, "Midnight City");

        let artists: Vec<String> =
            meta["xesam:artist"].try_clone().unwrap().try_into().unwrap();
        assert_eq!(artists, vec!["Synth Artist".to_string()]);

        let art: String = meta["mpris:artUrl"].try_clone().unwrap().try_into().unwrap();
        assert_eq!(art, "https://i0.hdslb.com/cover.jpg");

        let len_us: i64 = meta["mpris:length"].try_clone().unwrap().try_into().unwrap();
        assert_eq!(len_us, 185_500_000);

        let bare = sample_track("BV2def", "1", "   ", 0);
        let bare_meta = build_metadata(Some(&bare), None);
        assert!(!bare_meta.contains_key("mpris:artUrl"));
        assert!(!bare_meta.contains_key("mpris:length"));
        assert!(matches!(
            Value::from(bare_meta["xesam:title"].try_clone().unwrap()),
            Value::Str(_)
        ));
    }

    #[test]
    fn compute_position_us_interpolates_and_clamps() {
        let playing = PlaybackClockAnchor {
            position_ms: 10_000,
            duration_ms: Some(15_000),
            monotonic_anchor_ms: 500,
            is_playing: true,
            playback_rate: 1.0,
        };
        assert_eq!(compute_position_us(&playing, 2_500), 12_500_000);
        assert_eq!(compute_position_us(&playing, 9_000), 15_000_000);

        let paused = PlaybackClockAnchor {
            is_playing: false,
            ..playing
        };
        assert_eq!(compute_position_us(&paused, 5_000), 10_000_000);

        let bad_rate = PlaybackClockAnchor {
            playback_rate: f32::NAN,
            ..playing
        };
        assert_eq!(compute_position_us(&bad_rate, 1_000), 11_000_000);
    }

    #[test]
    fn seek_and_set_position_clamp_properly() {
        assert_eq!(clamp_seek_offset_ms(10_000, 5_000_000, Some(60_000)), 15_000);
        assert_eq!(clamp_seek_offset_ms(10_000, -25_000_000, Some(60_000)), 0);
        assert_eq!(
            clamp_seek_offset_ms(55_000, 20_000_000, Some(60_000)),
            60_000
        );
        assert_eq!(clamp_seek_offset_ms(55_000, 20_000_000, None), 75_000);

        assert_eq!(clamp_set_position_ms(-1, Some(60_000)), None);
        assert_eq!(clamp_set_position_ms(12_345_000, Some(60_000)), Some(12_345));
        assert_eq!(clamp_set_position_ms(99_000_000, Some(60_000)), Some(60_000));
        assert_eq!(clamp_set_position_ms(99_000_000, None), Some(99_000));
    }

    #[test]
    fn capability_flags_and_fallback_bus_name() {
        let mut queue = empty_queue();
        assert!(!can_go_next(&queue));
        assert!(!can_go_previous(&queue));
        assert!(!can_seek(PlaybackState::Idle, false));
        assert!(!can_seek(PlaybackState::Idle, true));
        assert!(!can_seek(PlaybackState::Failed, true));
        assert!(can_seek(PlaybackState::Playing, true));
        assert!(can_seek(PlaybackState::Paused, true));

        queue.items = vec![sample_track("BV1", "1", "", 100)];
        queue.current_index = Some(0);
        assert!(!can_go_next(&queue));
        assert!(can_go_previous(&queue));

        queue.play_mode = PlayMode::LoopAll;
        assert!(can_go_next(&queue));

        queue.play_mode = PlayMode::Sequential;
        queue.items.push(sample_track("BV2", "2", "", 100));
        assert!(can_go_next(&queue));

        assert_eq!(
            fallback_bus_name(4242),
            "org.mpris.MediaPlayer2.BiliBeats.instance4242"
        );
    }

    #[tokio::test]
    async fn mpris_bridge_exits_cleanly_on_shutdown_without_holding_strong_core_ref() {
        let (_states_tx, states_rx) = mpsc::channel(4);
        let (_clock_tx, clock_rx) = mpsc::channel(4);
        let (_queue_tx, queue_rx) = mpsc::channel(4);
        let (_vol_tx, vol_rx) = watch::channel(0.5);
        let shutdown = CancellationToken::new();
        let dead_weak: Weak<ServiceCore> = Weak::new();
        shutdown.cancel();

        run_mpris_bridge(dead_weak, states_rx, clock_rx, queue_rx, vol_rx, shutdown).await;
    }
}
