//! High-level application service coordinating playback controller, queue, catalog search,
//! QR authentication, lyrics auto-fetch, SQLite library store, config persistence, and toasts.

use std::collections::HashSet;
use std::sync::{Arc, Mutex};
use std::time::Instant;

use async_trait::async_trait;
use bilibeats_core::auth::credential_store::default_credential_store;
use bilibeats_core::auth::qr::QrAuthService;
use bilibeats_core::auth::sms::{
    DEFAULT_GEETEST_TIMEOUT, GeetestChallenge, GeetestResult, SmsAuthService, SmsSendResult,
};
use bilibeats_core::bili::api::BiliApi;
use bilibeats_core::bili::client::{BiliClient, redact_sensitive};
use bilibeats_core::config::{AppConfig, AppPaths};
use bilibeats_core::error::{BiliError, Result};
use bilibeats_core::lyrics::LyricsService;
use bilibeats_core::models::{
    AudioQuality, AuthStatus, BiliCollection, FavFolder, ListeningStats, LyricsDocument, PageInfo,
    PlayMode, Playlist, QrLoginInfo, QrPollStatus, QueueSnapshot, Track, TrackId,
};
use bilibeats_core::storage::{LIKED_PLAYLIST_ID, LibraryStore};
use serde::{Deserialize, Serialize};
use tokio::runtime::Handle;
use tokio::sync::{broadcast, mpsc, watch};
use tokio_util::sync::CancellationToken;

use crate::controller::{
    BiliTrackResolver, DecoderLauncher, M0PlaybackController, PlaybackClockAnchor,
    SymphoniaDecoderLauncher, TrackOutcome, TrackResolver,
};
use crate::output::{AudioOutput, CpalOutput};
use crate::queue::PlaybackQueue;
use crate::state::EngineStates;

const MAX_CONSECUTIVE_ERRORS: u32 = 5;
const STREAM_CHANNEL_CAPACITY: usize = 64;
const MIN_LYRIC_OFFSET_MS: i64 = -10_000;
const MAX_LYRIC_OFFSET_MS: i64 = 10_000;
const VALID_THEME_MODES: &[&str] = &["system", "light", "dark"];
const VALID_LOCALES: &[&str] = &["system", "zh", "en"];
const VALID_MOTION_MODES: &[&str] = &["immersive", "standard", "reduced"];

/// Paginated favorite folder or collected season track listing.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct FavItemsPage {
    pub items: Vec<Track>,
    pub has_more: bool,
}

/// Severity level for non-blocking UI toast notifications.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ToastLevel {
    Info,
    Warning,
    Error,
}

/// Stable machine-readable identifier for user-facing toast notifications.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ToastCode {
    QueueEnd,
    LoginProfileFetchFailed,
    CredentialStoreUnavailable,
    SessionRestoreFailed,
    AutoAdvanceFailed,
    ConsecutiveErrorsStopped,
    TrackSkippedOnError,
    SkipFailed,
    PlaybackFailed,
    Custom,
}

/// Redacted user-facing notification emitted by [`AppService`].
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ToastEvent {
    pub level: ToastLevel,
    pub code: ToastCode,
    pub message: String,
    pub detail: Option<String>,
    pub count: Option<u32>,
}

/// Persistent user preferences exposed across the bridge boundary.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct AppPreferences {
    pub theme_mode: String,
    pub locale: String,
    pub motion_mode: String,
    pub audio_quality: AudioQuality,
    pub volume: f32,
    pub play_mode: PlayMode,
}

impl AppPreferences {
    fn from_config(config: &AppConfig) -> Self {
        Self {
            theme_mode: config.theme_mode.clone(),
            locale: config.locale.clone(),
            motion_mode: config.motion_mode.clone(),
            audio_quality: config.preferred_quality,
            volume: config.volume,
            play_mode: config.default_play_mode,
        }
    }

    fn validate_and_normalize(mut self) -> Result<Self> {
        self.theme_mode = normalize_enum_choice("theme_mode", &self.theme_mode, VALID_THEME_MODES)?;
        self.locale = normalize_enum_choice("locale", &self.locale, VALID_LOCALES)?;
        self.motion_mode =
            normalize_enum_choice("motion_mode", &self.motion_mode, VALID_MOTION_MODES)?;
        if !self.volume.is_finite() {
            return Err(BiliError::InvalidArgument("volume must be finite".into()));
        }
        self.volume = self.volume.clamp(0.0, 1.0);
        Ok(self)
    }
}

fn normalize_enum_choice(field: &str, value: &str, allowed: &[&str]) -> Result<String> {
    let normalized = value.trim().to_ascii_lowercase();
    if allowed.contains(&normalized.as_str()) {
        Ok(normalized)
    } else {
        Err(BiliError::InvalidArgument(format!(
            "invalid {field} '{normalized}'; expected one of {}",
            allowed.join(", ")
        )))
    }
}

/// Catalog search, discovery, favorites, and BV lookup seam (backed by [`BiliApi`] in production).
#[async_trait]
pub trait CatalogProvider: Send + Sync {
    async fn search_tracks(&self, keyword: &str, page: u32) -> Result<Vec<Track>>;
    async fn lookup_bvid(&self, bvid: &str) -> Result<(Track, Vec<PageInfo>)>;
    async fn fetch_toplist(&self) -> Result<Vec<Track>>;
    async fn fetch_region_rcmd(&self, page: u32, count: u32) -> Result<Vec<Track>>;
    async fn fetch_related_tracks(&self, bvid: &str) -> Result<Vec<Track>>;
    async fn search_collections(&self, keyword: &str, page: u32) -> Result<Vec<BiliCollection>>;
    async fn fetch_fav_folders(&self, uid: i64) -> Result<Vec<FavFolder>>;
    async fn fetch_fav_items(
        &self,
        folder: &FavFolder,
        page: u32,
        page_size: u32,
    ) -> Result<(Vec<Track>, bool)>;
}

struct BiliCatalogProvider {
    api: Arc<BiliApi>,
}

#[async_trait]
impl CatalogProvider for BiliCatalogProvider {
    async fn search_tracks(&self, keyword: &str, page: u32) -> Result<Vec<Track>> {
        self.api.search(keyword, page).await
    }

    async fn lookup_bvid(&self, bvid: &str) -> Result<(Track, Vec<PageInfo>)> {
        self.api.video_details(bvid).await
    }

    async fn fetch_toplist(&self) -> Result<Vec<Track>> {
        self.api.fetch_toplist().await
    }

    async fn fetch_region_rcmd(&self, page: u32, count: u32) -> Result<Vec<Track>> {
        self.api.fetch_region_rcmd(page, count).await
    }

    async fn fetch_related_tracks(&self, bvid: &str) -> Result<Vec<Track>> {
        self.api.fetch_related_tracks(bvid).await
    }

    async fn search_collections(&self, keyword: &str, page: u32) -> Result<Vec<BiliCollection>> {
        self.api.search_collections(keyword, page).await
    }

    async fn fetch_fav_folders(&self, uid: i64) -> Result<Vec<FavFolder>> {
        self.api.fetch_fav_folders(uid).await
    }

    async fn fetch_fav_items(
        &self,
        folder: &FavFolder,
        page: u32,
        page_size: u32,
    ) -> Result<(Vec<Track>, bool)> {
        self.api.fetch_fav_items(folder, page, page_size).await
    }
}

/// Lyrics fetching seam (backed by [`LyricsService`] in production).
#[async_trait]
pub trait LyricsProvider: Send + Sync {
    async fn fetch_lyrics(&self, track: &Track, offset_ms: i64) -> Result<Option<LyricsDocument>>;
}

struct DefaultLyricsProvider {
    service: Arc<LyricsService>,
}

#[async_trait]
impl LyricsProvider for DefaultLyricsProvider {
    async fn fetch_lyrics(&self, track: &Track, offset_ms: i64) -> Result<Option<LyricsDocument>> {
        self.service.get_lyrics(track, offset_ms).await
    }
}

/// Authentication seam (backed by [`QrAuthService`] and [`SmsAuthService`] in production).
#[async_trait]
pub trait AuthProvider: Send + Sync {
    async fn start_qr_login(&self) -> Result<QrLoginInfo>;
    async fn poll_qr_login(&self, qrcode_key: &str) -> Result<QrPollStatus>;
    async fn restore_session(&self) -> Result<AuthStatus>;
    async fn logout(&self) -> Result<()>;
    async fn start_sms_captcha(&self) -> Result<GeetestChallenge>;
    async fn run_sms_geetest(&self, challenge: &GeetestChallenge) -> Result<GeetestResult>;
    async fn send_sms_code(
        &self,
        country_cid: &str,
        phone: &str,
        challenge: &GeetestChallenge,
        result: &GeetestResult,
    ) -> Result<SmsSendResult>;
    async fn submit_sms_login(
        &self,
        country_cid: &str,
        phone: &str,
        code: &str,
        captcha_key: &str,
    ) -> Result<AuthStatus>;
}

struct DefaultAuthProvider {
    qr: Arc<QrAuthService>,
    sms: Arc<SmsAuthService>,
}

#[async_trait]
impl AuthProvider for DefaultAuthProvider {
    async fn start_qr_login(&self) -> Result<QrLoginInfo> {
        self.qr.generate().await
    }

    async fn poll_qr_login(&self, qrcode_key: &str) -> Result<QrPollStatus> {
        self.qr.poll(qrcode_key).await
    }

    async fn restore_session(&self) -> Result<AuthStatus> {
        self.qr.restore_session().await
    }

    async fn logout(&self) -> Result<()> {
        self.qr.logout().await
    }

    async fn start_sms_captcha(&self) -> Result<GeetestChallenge> {
        self.sms.start_captcha().await
    }

    async fn run_sms_geetest(&self, challenge: &GeetestChallenge) -> Result<GeetestResult> {
        self.sms
            .run_browser_geetest(challenge, DEFAULT_GEETEST_TIMEOUT)
            .await
    }

    async fn send_sms_code(
        &self,
        country_cid: &str,
        phone: &str,
        challenge: &GeetestChallenge,
        result: &GeetestResult,
    ) -> Result<SmsSendResult> {
        self.sms
            .send_sms(country_cid, phone, challenge, result)
            .await
    }

    async fn submit_sms_login(
        &self,
        country_cid: &str,
        phone: &str,
        code: &str,
        captcha_key: &str,
    ) -> Result<AuthStatus> {
        self.sms
            .submit_sms(country_cid, phone, code, captcha_key)
            .await
    }
}

/// Injectable dependencies for [`AppService::new_for_test`].
pub struct AppServiceComponents {
    pub paths: AppPaths,
    pub config: AppConfig,
    pub store: LibraryStore,
    pub resolver: Arc<dyn TrackResolver>,
    pub output: Arc<dyn AudioOutput>,
    pub launcher: Arc<dyn DecoderLauncher>,
    pub catalog: Arc<dyn CatalogProvider>,
    pub lyrics: Arc<dyn LyricsProvider>,
    pub auth: Arc<dyn AuthProvider>,
    pub rt_handle: Handle,
}

struct ServiceInner {
    queue: PlaybackQueue,
    config: AppConfig,
    auth_status: AuthStatus,
    current_lyrics: Option<LyricsDocument>,
    active_generation: Option<u64>,
    active_track: Option<Track>,
    active_started_at: Option<Instant>,
    restored_position_ms: u64,
    consecutive_errors: u32,
    lyrics_seq: u64,
}

pub(crate) struct ServiceCore {
    paths: AppPaths,
    controller: Arc<M0PlaybackController>,
    store: Arc<Mutex<LibraryStore>>,
    catalog: Arc<dyn CatalogProvider>,
    lyrics: Arc<dyn LyricsProvider>,
    auth: Arc<dyn AuthProvider>,
    rt_handle: Handle,
    inner: Mutex<ServiceInner>,
    queue_tx: broadcast::Sender<QueueSnapshot>,
    lyrics_tx: broadcast::Sender<Option<LyricsDocument>>,
    auth_tx: broadcast::Sender<AuthStatus>,
    toast_tx: broadcast::Sender<ToastEvent>,
    volume_tx: watch::Sender<f32>,
}

impl ServiceCore {
    fn current_queue_snapshot_locked(&self, inner: &ServiceInner) -> QueueSnapshot {
        let pos = if inner.active_generation.is_some() {
            self.controller.clock_anchor().position_ms
        } else {
            inner.restored_position_ms
        };
        inner.queue.snapshot(pos)
    }

    fn persist_queue_snapshot_locked(&self, inner: &ServiceInner) {
        let snapshot = self.current_queue_snapshot_locked(inner);
        if let Ok(store) = self.store.lock()
            && let Err(err) = store.save_queue_snapshot(&snapshot)
        {
            tracing::debug!(err = %err, "failed to save queue snapshot");
        }
    }

    fn emit_queue_locked(&self, inner: &ServiceInner) {
        let _ = self.queue_tx.send(self.current_queue_snapshot_locked(inner));
    }

    fn emit_toast(
        &self,
        level: ToastLevel,
        code: ToastCode,
        detail: Option<String>,
        count: Option<u32>,
    ) {
        let redacted_detail = detail.map(|value| redact_sensitive(&value));
        let _ = self.toast_tx.send(ToastEvent {
            level,
            code,
            message: String::new(),
            detail: redacted_detail,
            count,
        });
    }

    fn record_valid_play_if_elapsed(&self, track: &Track, started_at: Option<Instant>, ended: bool) {
        let listened_ms = if ended && track.duration_secs > 0 {
            track.duration_secs.saturating_mul(1000)
        } else if let Some(started) = started_at {
            started.elapsed().as_millis() as u64
        } else {
            0
        };
        if !ended && listened_ms < 3_000 {
            return;
        }
        if let Ok(store) = self.store.lock() {
            let _ = store.record_play_event_now(track, listened_ms);
        }
    }

    fn start_track_locked(
        self: &Arc<Self>,
        inner: &mut ServiceInner,
        track: Track,
        index: usize,
        reset_errors: bool,
    ) -> Result<()> {
        let duration_hint_ms =
            (track.duration_secs > 0).then_some(track.duration_secs.saturating_mul(1000));
        let generation = self.controller.play_track_id(
            track.id.bvid.clone(),
            (!track.id.cid.trim().is_empty()).then(|| track.id.cid.clone()),
            duration_hint_ms,
        )?;

        if let Some(prev_track) = inner.active_track.take() {
            let prev_started = inner.active_started_at.take();
            self.record_valid_play_if_elapsed(&prev_track, prev_started, false);
        }

        if reset_errors {
            inner.consecutive_errors = 0;
        }
        inner.queue.set_current_index(Some(index));

        inner.active_generation = Some(generation);
        inner.active_track = Some(track.clone());
        inner.active_started_at = Some(Instant::now());
        inner.restored_position_ms = 0;

        // Clear stale lyrics immediately and kick off a generation-keyed fetch.
        inner.lyrics_seq = inner.lyrics_seq.wrapping_add(1);
        let lyrics_seq = inner.lyrics_seq;
        inner.current_lyrics = None;
        let _ = self.lyrics_tx.send(None);
        self.persist_queue_snapshot_locked(inner);
        self.emit_queue_locked(inner);

        let store = self.store.clone();
        let lyric_offset = if let Ok(guard) = store.lock() {
            let _ = guard.record_history(&track);
            guard
                .get_lyric_offset(&track.id.bvid, &track.id.cid)
                .unwrap_or(0)
        } else {
            0
        };

        let core = self.clone();
        self.rt_handle.spawn(async move {
            let mut doc = match core.lyrics.fetch_lyrics(&track, lyric_offset).await {
                Ok(found) => found,
                Err(err) => {
                    tracing::debug!(err = %redact_sensitive(&err.to_string()), "lyrics fetch failed");
                    None
                }
            };
            let latest_offset = core
                .store
                .lock()
                .ok()
                .and_then(|guard| guard.get_lyric_offset(&track.id.bvid, &track.id.cid).ok())
                .unwrap_or(lyric_offset);
            if let Some(d) = doc.as_mut() {
                d.offset_ms = latest_offset;
            }
            let mut inner = core.inner.lock().unwrap();
            if inner.lyrics_seq == lyrics_seq {
                inner.current_lyrics = doc.clone();
                let _ = core.lyrics_tx.send(doc);
            }
        });

        Ok(())
    }

    fn clear_lyrics_locked(&self, inner: &mut ServiceInner) {
        inner.lyrics_seq = inner.lyrics_seq.wrapping_add(1);
        inner.current_lyrics = None;
        let _ = self.lyrics_tx.send(None);
    }

    #[cfg(target_os = "linux")]
    pub(crate) fn states(&self) -> EngineStates {
        self.controller.states()
    }

    #[cfg(target_os = "linux")]
    pub(crate) fn clock_anchor(&self) -> PlaybackClockAnchor {
        self.controller.clock_anchor()
    }

    #[cfg(target_os = "linux")]
    pub(crate) fn queue_snapshot(&self) -> QueueSnapshot {
        let inner = self.inner.lock().unwrap();
        self.current_queue_snapshot_locked(&inner)
    }

    pub(crate) fn play_queue_index(self: &Arc<Self>, index: usize) -> Result<()> {
        let mut inner = self.inner.lock().unwrap();
        let track = inner
            .queue
            .items()
            .get(index)
            .cloned()
            .ok_or_else(|| BiliError::InvalidArgument(format!("queue index {index} out of bounds")))?;
        self.start_track_locked(&mut inner, track, index, true)
    }

    pub(crate) fn next_track(self: &Arc<Self>) -> Result<()> {
        let mut inner = self.inner.lock().unwrap();
        let Some(next_idx) = inner.queue.manual_next_index() else {
            if let Some(prev_track) = inner.active_track.take() {
                let prev_started = inner.active_started_at.take();
                self.record_valid_play_if_elapsed(&prev_track, prev_started, false);
            }
            inner.active_generation = None;
            inner.restored_position_ms = 0;
            self.controller.stop_playback()?;
            self.persist_queue_snapshot_locked(&inner);
            self.emit_queue_locked(&inner);
            self.emit_toast(ToastLevel::Info, ToastCode::QueueEnd, None, None);
            return Ok(());
        };
        let track = inner.queue.items()[next_idx].clone();
        self.start_track_locked(&mut inner, track, next_idx, true)
    }

    pub(crate) fn prev_track(self: &Arc<Self>) -> Result<()> {
        let mut inner = self.inner.lock().unwrap();
        let Some(prev_idx) = inner.queue.manual_prev_index() else {
            return Ok(());
        };
        let track = inner.queue.items()[prev_idx].clone();
        self.start_track_locked(&mut inner, track, prev_idx, true)
    }

    pub(crate) fn toggle_pause(&self) -> Result<()> {
        self.controller.toggle_pause()
    }

    #[cfg(target_os = "linux")]
    pub(crate) fn pause(&self) -> Result<()> {
        self.controller.pause()
    }

    pub(crate) fn seek_ms(&self, ms: u64) -> Result<()> {
        self.controller.seek_ms(ms)
    }

    pub(crate) fn set_volume(&self, vol: f32) -> Result<()> {
        if !vol.is_finite() {
            return Err(BiliError::InvalidArgument("volume must be finite".into()));
        }
        let clamped = vol.clamp(0.0, 1.0);
        {
            let mut inner = self.inner.lock().unwrap();
            let mut candidate = inner.config.clone();
            candidate.volume = clamped;
            candidate.save(&self.paths)?;
            inner.config = candidate;
        }
        self.controller.set_volume(clamped)?;
        let _ = self.volume_tx.send(clamped);
        Ok(())
    }

    pub(crate) fn set_play_mode(&self, mode: PlayMode) -> Result<()> {
        let mut inner = self.inner.lock().unwrap();
        let mut candidate = inner.config.clone();
        candidate.default_play_mode = mode;
        candidate.save(&self.paths)?;
        inner.config = candidate;
        inner.queue.set_play_mode(mode);
        self.persist_queue_snapshot_locked(&inner);
        self.emit_queue_locked(&inner);
        Ok(())
    }

    pub(crate) fn stop_playback(&self) -> Result<()> {
        let mut inner = self.inner.lock().unwrap();
        if inner.active_generation.is_some() {
            inner.restored_position_ms = self.controller.clock_anchor().position_ms;
        }
        if let Some(prev_track) = inner.active_track.take() {
            let prev_started = inner.active_started_at.take();
            self.record_valid_play_if_elapsed(&prev_track, prev_started, false);
        }
        inner.active_generation = None;
        inner.consecutive_errors = 0;
        self.controller.stop_playback()?;
        self.persist_queue_snapshot_locked(&inner);
        self.emit_queue_locked(&inner);
        Ok(())
    }
}

/// Unified backend facade backing the BiliBeats desktop UI.
pub struct AppService {
    core: Arc<ServiceCore>,
    shutdown: CancellationToken,
}

impl AppService {
    /// Construct a production [`AppService`] rooted at `paths` without blocking on network I/O.
    pub fn new_with_paths(paths: AppPaths, rt_handle: Handle) -> Result<Self> {
        let config = AppConfig::load_or_default(&paths)?;
        let store = LibraryStore::open_with_backup(&paths.db_file())?;
        let client = Arc::new(BiliClient::new()?);
        let api = Arc::new(BiliApi::new(client.clone()));
        let cred_store = default_credential_store(&paths)?;
        let qr_service = Arc::new(QrAuthService::new(client.clone(), cred_store.clone()));
        let (auth_epoch, mutation_lock) = qr_service.shared_sync();
        let sms_service = Arc::new(SmsAuthService::with_shared_sync(
            client.clone(),
            cred_store,
            auth_epoch,
            mutation_lock,
        ));
        let lyrics_service = Arc::new(LyricsService::new(client, paths.lyrics_dir())?);
        let output: Arc<dyn AudioOutput> = Arc::new(CpalOutput::open_with_handle(rt_handle.clone())?);

        Self::from_components(
            AppServiceComponents {
                paths,
                config,
                store,
                resolver: Arc::new(BiliTrackResolver::new(api.clone())),
                output,
                launcher: Arc::new(SymphoniaDecoderLauncher),
                catalog: Arc::new(BiliCatalogProvider { api }),
                lyrics: Arc::new(DefaultLyricsProvider {
                    service: lyrics_service,
                }),
                auth: Arc::new(DefaultAuthProvider {
                    qr: qr_service,
                    sms: sms_service,
                }),
                rt_handle,
            },
            true,
        )
    }

    /// Construct an [`AppService`] with injected offline dependencies for deterministic tests.
    pub fn new_for_test(components: AppServiceComponents) -> Result<Self> {
        Self::from_components(components, false)
    }

    fn from_components(components: AppServiceComponents, enable_mpris: bool) -> Result<Self> {
        let mut config = components.config;
        if !config.volume.is_finite() {
            config.volume = 1.0;
        }
        config.volume = config.volume.clamp(0.0, 1.0);
        let initial_volume = config.volume;

        let controller = Arc::new(M0PlaybackController::with_components_and_handle(
            components.resolver,
            components.output,
            components.launcher,
            config.preferred_quality,
            components.rt_handle.clone(),
        ));
        controller.set_volume(config.volume)?;

        let mut queue = PlaybackQueue::new();
        queue.set_play_mode(config.default_play_mode);

        let (queue_tx, _) = broadcast::channel(STREAM_CHANNEL_CAPACITY);
        let (lyrics_tx, _) = broadcast::channel(STREAM_CHANNEL_CAPACITY);
        let (auth_tx, _) = broadcast::channel(STREAM_CHANNEL_CAPACITY);
        let (toast_tx, _) = broadcast::channel(STREAM_CHANNEL_CAPACITY);
        let (volume_tx, volume_rx) = watch::channel(initial_volume);
        let shutdown = CancellationToken::new();

        let core = Arc::new(ServiceCore {
            paths: components.paths,
            controller: controller.clone(),
            store: Arc::new(Mutex::new(components.store)),
            catalog: components.catalog,
            lyrics: components.lyrics,
            auth: components.auth,
            rt_handle: components.rt_handle.clone(),
            inner: Mutex::new(ServiceInner {
                queue,
                config,
                auth_status: AuthStatus::default(),
                current_lyrics: None,
                active_generation: None,
                active_track: None,
                active_started_at: None,
                restored_position_ms: 0,
                consecutive_errors: 0,
                lyrics_seq: 0,
            }),
            queue_tx,
            lyrics_tx,
            auth_tx,
            toast_tx,
            volume_tx,
        });

        components.rt_handle.spawn(run_outcome_watcher(
            core.clone(),
            controller.subscribe_outcomes(),
            shutdown.clone(),
        ));

        let service = Self { core, shutdown };

        #[cfg(target_os = "linux")]
        if enable_mpris {
            let states_rx = service.subscribe_states();
            let clock_rx = service.subscribe_clock();
            let queue_rx = service.subscribe_queue();
            let weak_core = Arc::downgrade(&service.core);
            let mpris_shutdown = service.shutdown.clone();
            components.rt_handle.spawn(crate::mpris::run_mpris_bridge(
                weak_core,
                states_rx,
                clock_rx,
                queue_rx,
                volume_rx,
                mpris_shutdown,
            ));
        }
        #[cfg(not(target_os = "linux"))]
        {
            let _ = (enable_mpris, volume_rx);
        }

        Ok(service)
    }

    pub fn play_track(&self, track: Track) -> Result<()> {
        if track.id.bvid.trim().is_empty() {
            return Err(BiliError::InvalidArgument("bvid must not be empty".into()));
        }
        let mut inner = self.core.inner.lock().unwrap();
        let idx = inner
            .queue
            .items()
            .iter()
            .position(|existing| existing.id == track.id)
            .unwrap_or_else(|| inner.queue.enqueue(track.clone()));
        self.core.start_track_locked(&mut inner, track, idx, true)
    }

    pub fn play_queue(&self, tracks: Vec<Track>, start_index: usize) -> Result<()> {
        if tracks.is_empty() {
            return self.clear_queue();
        }
        let clamped_start = start_index.min(tracks.len() - 1);
        if tracks[clamped_start].id.bvid.trim().is_empty() {
            return Err(BiliError::InvalidArgument("bvid must not be empty".into()));
        }
        let mut inner = self.core.inner.lock().unwrap();
        let idx = inner
            .queue
            .replace(tracks, clamped_start)
            .ok_or_else(|| BiliError::InvalidArgument("queue must not be empty".into()))?;
        let track = inner.queue.items()[idx].clone();
        self.core.start_track_locked(&mut inner, track, idx, true)
    }

    pub fn enqueue_track(&self, track: Track) -> Result<()> {
        let mut inner = self.core.inner.lock().unwrap();
        inner.queue.enqueue(track);
        self.core.persist_queue_snapshot_locked(&inner);
        self.core.emit_queue_locked(&inner);
        Ok(())
    }

    pub fn play_queue_index(&self, index: usize) -> Result<()> {
        self.core.play_queue_index(index)
    }

    pub fn remove_queue_index(&self, index: usize) -> Result<()> {
        let mut inner = self.core.inner.lock().unwrap();
        if index >= inner.queue.len() {
            return Err(BiliError::InvalidArgument(format!(
                "queue index {index} out of bounds"
            )));
        }
        let was_current = inner.queue.current_index() == Some(index);
        inner.queue.remove_at(index);
        if inner.queue.is_empty() || was_current {
            if let Some(prev_track) = inner.active_track.take() {
                let prev_started = inner.active_started_at.take();
                self.core
                    .record_valid_play_if_elapsed(&prev_track, prev_started, false);
            }
            inner.queue.set_current_index(None);
            inner.active_generation = None;
            inner.restored_position_ms = 0;
            inner.consecutive_errors = 0;
            self.core.clear_lyrics_locked(&mut inner);
            let _ = self.core.controller.stop_playback();
        }
        self.core.persist_queue_snapshot_locked(&inner);
        self.core.emit_queue_locked(&inner);
        Ok(())
    }

    pub fn clear_queue(&self) -> Result<()> {
        let mut inner = self.core.inner.lock().unwrap();
        if let Some(prev_track) = inner.active_track.take() {
            let prev_started = inner.active_started_at.take();
            self.core
                .record_valid_play_if_elapsed(&prev_track, prev_started, false);
        }
        inner.queue.clear();
        inner.active_generation = None;
        inner.restored_position_ms = 0;
        inner.consecutive_errors = 0;
        self.core.clear_lyrics_locked(&mut inner);
        self.core.controller.stop_playback()?;
        self.core.persist_queue_snapshot_locked(&inner);
        self.core.emit_queue_locked(&inner);
        Ok(())
    }

    pub fn next_track(&self) -> Result<()> {
        self.core.next_track()
    }

    pub fn prev_track(&self) -> Result<()> {
        self.core.prev_track()
    }

    pub fn toggle_pause(&self) -> Result<()> {
        self.core.toggle_pause()
    }

    pub fn seek_ms(&self, ms: u64) -> Result<()> {
        self.core.seek_ms(ms)
    }

    pub fn set_volume(&self, vol: f32) -> Result<()> {
        self.core.set_volume(vol)
    }

    pub fn set_play_mode(&self, mode: PlayMode) -> Result<()> {
        self.core.set_play_mode(mode)
    }

    pub fn stop_playback(&self) -> Result<()> {
        self.core.stop_playback()
    }

    pub fn restore_queue_snapshot(&self) -> Result<QueueSnapshot> {
        let mut inner = self.core.inner.lock().unwrap();
        if !inner.queue.is_empty() {
            return Ok(self.core.current_queue_snapshot_locked(&inner));
        }
        let saved = self
            .core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .load_queue_snapshot()?;
        let Some(saved_snapshot) = saved else {
            return Ok(self.core.current_queue_snapshot_locked(&inner));
        };
        if saved_snapshot.items.is_empty() {
            return Ok(self.core.current_queue_snapshot_locked(&inner));
        }
        let start_index = saved_snapshot
            .current_index
            .map(|idx| idx.min(saved_snapshot.items.len() - 1))
            .unwrap_or(0);
        inner.queue.replace(saved_snapshot.items, start_index);
        if saved_snapshot.current_index.is_none() {
            inner.queue.set_current_index(None);
        }
        inner.queue.set_play_mode(saved_snapshot.play_mode);
        inner.restored_position_ms = saved_snapshot.position_ms;
        let snapshot = self.core.current_queue_snapshot_locked(&inner);
        let _ = self.core.queue_tx.send(snapshot.clone());
        Ok(snapshot)
    }

    pub async fn search_tracks(&self, keyword: String, page: u32) -> Result<Vec<Track>> {
        self.core.catalog.search_tracks(&keyword, page).await
    }

    pub async fn lookup_bvid(&self, bvid: String) -> Result<(Track, Vec<PageInfo>)> {
        self.core.catalog.lookup_bvid(&bvid).await
    }

    pub async fn fetch_toplist(&self) -> Result<Vec<Track>> {
        self.core.catalog.fetch_toplist().await
    }

    pub async fn fetch_region_rcmd(&self, page: u32, count: u32) -> Result<Vec<Track>> {
        self.core.catalog.fetch_region_rcmd(page, count).await
    }

    pub async fn fetch_related_tracks(&self, bvid: String) -> Result<Vec<Track>> {
        self.core.catalog.fetch_related_tracks(&bvid).await
    }

    pub async fn start_roaming(&self, seed_bvid: Option<String>) -> Result<Vec<Track>> {
        let explicit_seed = seed_bvid
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let effective_seed = explicit_seed.or_else(|| {
            let inner = self.core.inner.lock().unwrap();
            inner
                .queue
                .current_track()
                .map(|t| t.id.bvid.trim().to_string())
                .filter(|s| !s.is_empty())
        });

        let candidates = match effective_seed {
            Some(seed) => {
                let related = self.core.catalog.fetch_related_tracks(&seed).await?;
                if !related.is_empty() {
                    related
                } else {
                    self.fetch_roaming_fallback_tracks().await?
                }
            }
            None => self.fetch_roaming_fallback_tracks().await?,
        };

        let mut inner = self.core.inner.lock().unwrap();
        let mut seen: HashSet<TrackId> = inner.queue.items().iter().map(|t| t.id.clone()).collect();
        let mut added = Vec::new();
        for track in candidates {
            if track.id.bvid.trim().is_empty() {
                continue;
            }
            if seen.insert(track.id.clone()) {
                added.push(track);
            }
        }
        if added.is_empty() {
            return Ok(Vec::new());
        }

        if inner.queue.is_empty() {
            inner.queue.replace(added.clone(), 0);
            self.core
                .start_track_locked(&mut inner, added[0].clone(), 0, true)?;
        } else {
            let first_new_idx = inner.queue.len();
            for track in &added {
                inner.queue.enqueue(track.clone());
            }
            if inner.active_generation.is_none() {
                self.core
                    .start_track_locked(&mut inner, added[0].clone(), first_new_idx, true)?;
            } else {
                self.core.persist_queue_snapshot_locked(&inner);
                self.core.emit_queue_locked(&inner);
            }
        }
        Ok(added)
    }

    async fn fetch_roaming_fallback_tracks(&self) -> Result<Vec<Track>> {
        if let Ok(top) = self.core.catalog.fetch_toplist().await
            && !top.is_empty()
        {
            return Ok(top);
        }
        self.core.catalog.fetch_region_rcmd(1, 20).await
    }

    pub async fn search_collections(
        &self,
        keyword: String,
        page: u32,
    ) -> Result<Vec<BiliCollection>> {
        self.core.catalog.search_collections(&keyword, page).await
    }

    pub async fn fetch_fav_folders(&self, uid: i64) -> Result<Vec<FavFolder>> {
        self.core.catalog.fetch_fav_folders(uid).await
    }

    pub async fn fetch_fav_items(
        &self,
        folder: FavFolder,
        page: u32,
        page_size: u32,
    ) -> Result<FavItemsPage> {
        let (items, has_more) = self
            .core
            .catalog
            .fetch_fav_items(&folder, page, page_size)
            .await?;
        Ok(FavItemsPage { items, has_more })
    }

    pub async fn start_sms_captcha(&self) -> Result<GeetestChallenge> {
        self.core.auth.start_sms_captcha().await
    }

    pub async fn run_sms_geetest(&self, challenge: GeetestChallenge) -> Result<GeetestResult> {
        self.core.auth.run_sms_geetest(&challenge).await
    }

    pub async fn send_sms_code(
        &self,
        country_cid: String,
        phone: String,
        challenge: GeetestChallenge,
        result: GeetestResult,
    ) -> Result<SmsSendResult> {
        self.core
            .auth
            .send_sms_code(&country_cid, &phone, &challenge, &result)
            .await
    }

    pub async fn submit_sms_login(
        &self,
        country_cid: String,
        phone: String,
        code: String,
        captcha_key: String,
    ) -> Result<AuthStatus> {
        let status = self
            .core
            .auth
            .submit_sms_login(&country_cid, &phone, &code, &captcha_key)
            .await?;
        let mut resolved = if status.username.is_none() || status.avatar_url.is_none() {
            match self.core.auth.restore_session().await {
                Ok(full) if full.logged_in => full,
                Ok(_) => status,
                Err(err) => {
                    let redacted = redact_sensitive(&err.to_string());
                    self.core.emit_toast(
                        ToastLevel::Warning,
                        ToastCode::LoginProfileFetchFailed,
                        Some(redacted),
                        None,
                    );
                    status
                }
            }
        } else {
            status
        };
        resolved.degraded_reason = None;
        let mut inner = self.core.inner.lock().unwrap();
        inner.auth_status = resolved.clone();
        let _ = self.core.auth_tx.send(resolved.clone());
        Ok(resolved)
    }

    pub async fn start_qr_login(&self) -> Result<QrLoginInfo> {
        self.core.auth.start_qr_login().await
    }

    pub async fn poll_qr_login(&self, qrcode_key: String) -> Result<(QrPollStatus, AuthStatus)> {
        let poll_status = self.core.auth.poll_qr_login(&qrcode_key).await?;
        let auth_status = if poll_status == QrPollStatus::Success {
            match self.core.auth.restore_session().await {
                Ok(status) => {
                    let mut inner = self.core.inner.lock().unwrap();
                    inner.auth_status = status.clone();
                    let _ = self.core.auth_tx.send(status.clone());
                    status
                }
                Err(err) => {
                    let redacted = redact_sensitive(&err.to_string());
                    self.core.emit_toast(
                        ToastLevel::Warning,
                        ToastCode::LoginProfileFetchFailed,
                        Some(redacted),
                        None,
                    );
                    let mut inner = self.core.inner.lock().unwrap();
                    inner.auth_status.logged_in = true;
                    inner.auth_status.degraded_reason = None;
                    let status = inner.auth_status.clone();
                    let _ = self.core.auth_tx.send(status.clone());
                    status
                }
            }
        } else {
            self.auth_status()
        };
        Ok((poll_status, auth_status))
    }

    pub async fn restore_session(&self) -> Result<AuthStatus> {
        match self.core.auth.restore_session().await {
            Ok(status) => {
                let mut inner = self.core.inner.lock().unwrap();
                inner.auth_status = status.clone();
                let _ = self.core.auth_tx.send(status.clone());
                Ok(status)
            }
            Err(BiliError::CredentialStoreUnavailable(reason)) => {
                let redacted = redact_sensitive(&reason);
                let degraded = AuthStatus {
                    logged_in: false,
                    uid: None,
                    username: None,
                    avatar_url: None,
                    degraded_reason: Some(redacted.clone()),
                };
                {
                    let mut inner = self.core.inner.lock().unwrap();
                    inner.auth_status = degraded.clone();
                    let _ = self.core.auth_tx.send(degraded.clone());
                }
                self.core.emit_toast(
                    ToastLevel::Warning,
                    ToastCode::CredentialStoreUnavailable,
                    Some(redacted),
                    None,
                );
                Ok(degraded)
            }
            Err(err) => {
                let redacted = redact_sensitive(&err.to_string());
                self.core.emit_toast(
                    ToastLevel::Error,
                    ToastCode::SessionRestoreFailed,
                    Some(redacted),
                    None,
                );
                Err(err)
            }
        }
    }

    pub async fn logout(&self) -> Result<AuthStatus> {
        self.core.auth.logout().await?;
        let status = AuthStatus::default();
        let mut inner = self.core.inner.lock().unwrap();
        inner.auth_status = status.clone();
        let _ = self.core.auth_tx.send(status.clone());
        Ok(status)
    }

    pub fn auth_status(&self) -> AuthStatus {
        self.core.inner.lock().unwrap().auth_status.clone()
    }

    pub fn list_liked(&self) -> Result<Vec<Track>> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .playlist_tracks(LIKED_PLAYLIST_ID)
    }

    pub fn toggle_like(&self, track: Track) -> Result<bool> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .toggle_like(&track)
    }

    pub fn list_recent(&self, limit: usize) -> Result<Vec<Track>> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .get_history(limit)
    }

    pub fn list_saved_collections(&self) -> Result<Vec<BiliCollection>> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .list_saved_collections()
    }

    pub fn toggle_saved_collection(&self, collection: BiliCollection) -> Result<bool> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .toggle_saved_collection(&collection)
    }

    pub fn remove_saved_collection(&self, collection_id: String) -> Result<bool> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .remove_saved_collection(&collection_id)
    }

    pub fn list_playlists(&self) -> Result<Vec<Playlist>> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .list_playlists()
    }

    pub fn create_playlist(&self, name: String) -> Result<Playlist> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .create_playlist(&name)
    }

    pub fn rename_playlist(&self, playlist_id: i64, new_name: String) -> Result<Playlist> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .rename_playlist(playlist_id, &new_name)
    }

    pub fn delete_playlist(&self, playlist_id: i64) -> Result<()> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .delete_playlist(playlist_id)
    }

    pub fn playlist_tracks(&self, playlist_id: i64) -> Result<Vec<Track>> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .playlist_tracks(playlist_id)
    }

    pub fn add_to_playlist(&self, playlist_id: i64, track: Track) -> Result<bool> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .add_to_playlist(playlist_id, &track)
    }

    pub fn remove_from_playlist(
        &self,
        playlist_id: i64,
        bvid: String,
        cid: String,
    ) -> Result<bool> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .remove_from_playlist(playlist_id, &bvid, &cid)
    }

    pub fn move_track_between_playlists(
        &self,
        from_id: i64,
        to_id: i64,
        track: Track,
    ) -> Result<bool> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .move_track_between_playlists(from_id, to_id, &track)
    }

    pub fn set_lyric_offset(&self, bvid: String, cid: String, offset_ms: i64) -> Result<i64> {
        let bvid_trimmed = bvid.trim();
        if bvid_trimmed.is_empty() {
            return Err(BiliError::InvalidArgument("bvid must not be empty".into()));
        }
        let cid_trimmed = cid.trim();
        let clamped = offset_ms.clamp(MIN_LYRIC_OFFSET_MS, MAX_LYRIC_OFFSET_MS);
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .set_lyric_offset(bvid_trimmed, cid_trimmed, clamped)?;

        let mut inner = self.core.inner.lock().unwrap();
        let target_track = inner
            .active_track
            .as_ref()
            .or_else(|| inner.queue.current_track());
        if let Some(active) = target_track
            && active.id.bvid == bvid_trimmed
            && active.id.cid == cid_trimmed
            && let Some(doc) = inner.current_lyrics.as_mut()
        {
            doc.offset_ms = clamped;
            let _ = self.core.lyrics_tx.send(Some(doc.clone()));
        }
        Ok(clamped)
    }

    pub fn get_listening_stats(&self) -> Result<ListeningStats> {
        self.core
            .store
            .lock()
            .map_err(|_| BiliError::Internal("library store lock poisoned".into()))?
            .get_listening_stats_now()
    }

    pub fn current_lyrics(&self) -> Option<LyricsDocument> {
        self.core.inner.lock().unwrap().current_lyrics.clone()
    }

    pub fn preferences(&self) -> AppPreferences {
        let inner = self.core.inner.lock().unwrap();
        AppPreferences::from_config(&inner.config)
    }

    pub fn update_preferences(&self, prefs: AppPreferences) -> Result<AppPreferences> {
        let normalized = prefs.validate_and_normalize()?;
        {
            let mut inner = self.core.inner.lock().unwrap();
            let mut candidate = inner.config.clone();
            candidate.theme_mode = normalized.theme_mode.clone();
            candidate.locale = normalized.locale.clone();
            candidate.motion_mode = normalized.motion_mode.clone();
            candidate.preferred_quality = normalized.audio_quality;
            candidate.volume = normalized.volume;
            candidate.default_play_mode = normalized.play_mode;
            candidate.save(&self.core.paths)?;
            inner.config = candidate;
            inner.queue.set_play_mode(normalized.play_mode);
            self.core.persist_queue_snapshot_locked(&inner);
            self.core.emit_queue_locked(&inner);
        }
        self.core
            .controller
            .set_preferred_quality(normalized.audio_quality);
        self.core.controller.set_volume(normalized.volume)?;
        let _ = self.core.volume_tx.send(normalized.volume);
        Ok(normalized)
    }

    pub fn subscribe_states(&self) -> mpsc::Receiver<EngineStates> {
        self.core.controller.subscribe_states()
    }

    pub fn subscribe_clock(&self) -> mpsc::Receiver<PlaybackClockAnchor> {
        self.core.controller.subscribe_clock()
    }

    pub fn subscribe_queue(&self) -> mpsc::Receiver<QueueSnapshot> {
        let (tx, rx) = mpsc::channel(STREAM_CHANNEL_CAPACITY);
        let (snapshot, bcast_rx) = {
            let inner = self.core.inner.lock().unwrap();
            (
                self.core.current_queue_snapshot_locked(&inner),
                self.core.queue_tx.subscribe(),
            )
        };
        let _ = tx.try_send(snapshot);
        self.core.rt_handle.spawn(forward_broadcast(bcast_rx, tx));
        rx
    }

    pub fn subscribe_lyrics(&self) -> mpsc::Receiver<Option<LyricsDocument>> {
        let (tx, rx) = mpsc::channel(STREAM_CHANNEL_CAPACITY);
        let (snapshot, bcast_rx) = {
            let inner = self.core.inner.lock().unwrap();
            (inner.current_lyrics.clone(), self.core.lyrics_tx.subscribe())
        };
        let _ = tx.try_send(snapshot);
        self.core.rt_handle.spawn(forward_broadcast(bcast_rx, tx));
        rx
    }

    pub fn subscribe_auth(&self) -> mpsc::Receiver<AuthStatus> {
        let (tx, rx) = mpsc::channel(STREAM_CHANNEL_CAPACITY);
        let (snapshot, bcast_rx) = {
            let inner = self.core.inner.lock().unwrap();
            (inner.auth_status.clone(), self.core.auth_tx.subscribe())
        };
        let _ = tx.try_send(snapshot);
        self.core.rt_handle.spawn(forward_broadcast(bcast_rx, tx));
        rx
    }

    pub fn subscribe_toasts(&self) -> mpsc::Receiver<ToastEvent> {
        let (tx, rx) = mpsc::channel(STREAM_CHANNEL_CAPACITY);
        let bcast_rx = self.core.toast_tx.subscribe();
        self.core.rt_handle.spawn(forward_broadcast(bcast_rx, tx));
        rx
    }
}

impl Drop for AppService {
    fn drop(&mut self) {
        self.shutdown.cancel();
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

async fn run_outcome_watcher(
    core: Arc<ServiceCore>,
    mut outcome_rx: mpsc::Receiver<TrackOutcome>,
    shutdown: CancellationToken,
) {
    loop {
        tokio::select! {
            biased;
            _ = shutdown.cancelled() => return,
            maybe_outcome = outcome_rx.recv() => {
                let Some(outcome) = maybe_outcome else {
                    return;
                };
                match outcome {
                    TrackOutcome::Ended { generation } => {
                        let mut inner = core.inner.lock().unwrap();
                        if inner.active_generation != Some(generation) {
                            continue;
                        }
                        if let Some(finished_track) = inner.active_track.take() {
                            let started = inner.active_started_at.take();
                            core.record_valid_play_if_elapsed(&finished_track, started, true);
                        }
                        inner.consecutive_errors = 0;
                        if let Some(next_idx) = inner.queue.next_index() {
                            let next_track = inner.queue.items()[next_idx].clone();
                            if let Err(err) = core.start_track_locked(&mut inner, next_track, next_idx, false) {
                                inner.active_generation = None;
                                core.emit_toast(
                                    ToastLevel::Error,
                                    ToastCode::AutoAdvanceFailed,
                                    Some(err.to_string()),
                                    None,
                                );
                            }
                        } else {
                            inner.active_generation = None;
                            inner.restored_position_ms = 0;
                            core.persist_queue_snapshot_locked(&inner);
                            core.emit_queue_locked(&inner);
                        }
                    }
                    TrackOutcome::Failed { generation, error } => {
                        let redacted = redact_sensitive(&error);
                        let mut inner = core.inner.lock().unwrap();
                        if inner.active_generation != Some(generation) {
                            continue;
                        }
                        inner.active_track = None;
                        inner.active_started_at = None;
                        inner.consecutive_errors = inner.consecutive_errors.saturating_add(1);

                        if inner.consecutive_errors >= MAX_CONSECUTIVE_ERRORS {
                            inner.active_generation = None;
                            core.emit_toast(
                                ToastLevel::Error,
                                ToastCode::ConsecutiveErrorsStopped,
                                Some(redacted),
                                Some(MAX_CONSECUTIVE_ERRORS),
                            );
                            continue;
                        }

                        if let Some(next_idx) = inner.queue.manual_next_index() {
                            core.emit_toast(
                                ToastLevel::Error,
                                ToastCode::TrackSkippedOnError,
                                Some(redacted),
                                None,
                            );
                            let next_track = inner.queue.items()[next_idx].clone();
                            if let Err(err) = core.start_track_locked(&mut inner, next_track, next_idx, false) {
                                inner.active_generation = None;
                                core.emit_toast(
                                    ToastLevel::Error,
                                    ToastCode::SkipFailed,
                                    Some(err.to_string()),
                                    None,
                                );
                            }
                        } else {
                            inner.active_generation = None;
                            core.emit_toast(
                                ToastLevel::Error,
                                ToastCode::PlaybackFailed,
                                Some(redacted),
                                None,
                            );
                        }
                    }
                }
            }
        }
    }
}
