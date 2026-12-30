use std::fmt;
use std::future::Future;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use bilibeats_core::bili::client::redact_sensitive;
use bilibeats_core::config::AppPaths;
use bilibeats_core::error::BiliError;
use flutter_rust_bridge::for_generated::BaseAsyncRuntime;
use flutter_rust_bridge::frb;

pub use bilibeats_core::auth::sms::{GeetestChallenge, GeetestResult, SmsSendResult};
pub use bilibeats_core::models::{
    AnnualTag, Artist, AudioQuality, AuthStatus, BiliCollection, CollectionKind, FavFolder,
    ListeningRankEntry, ListeningStats, LyricLine, LyricWord, LyricsDocument, PageInfo, PlayMode,
    Playlist, QrLoginInfo, QrPollStatus, QueueSnapshot, Track, TrackId,
};
pub use bilibeats_engine::app_service::{
    AppPreferences, AppService, FavItemsPage, ToastCode, ToastEvent, ToastLevel,
};
pub use bilibeats_engine::controller::PlaybackClockAnchor;
pub use bilibeats_engine::state::{EngineStates, NetworkState, OutputDeviceState, PlaybackState};

use crate::frb_generated::{FLUTTER_RUST_BRIDGE_HANDLER, StreamSink};

#[frb(mirror(PlaybackState))]
pub enum _PlaybackState {
    Idle,
    Loading,
    Buffering,
    Playing,
    Paused,
    Seeking,
    Recovering,
    Failed,
}

#[frb(mirror(NetworkState))]
pub enum _NetworkState {
    Disconnected,
    Connecting,
    Streaming,
    Retrying,
    Exhausted,
}

#[frb(mirror(OutputDeviceState))]
pub enum _OutputDeviceState {
    Uninitialized,
    Ready,
    Switching,
    Unavailable,
    Recovering,
}

#[frb(mirror(EngineStates))]
pub struct _EngineStates {
    pub playback: PlaybackState,
    pub network: NetworkState,
    pub output_device: OutputDeviceState,
}

#[frb(mirror(PlaybackClockAnchor))]
pub struct _PlaybackClockAnchor {
    pub position_ms: u64,
    pub duration_ms: Option<u64>,
    pub monotonic_anchor_ms: u64,
    pub is_playing: bool,
    pub playback_rate: f32,
}

#[frb(mirror(TrackId))]
pub struct _TrackId {
    pub bvid: String,
    pub cid: String,
}

#[frb(mirror(Artist))]
pub struct _Artist {
    pub id: Option<String>,
    pub name: String,
}

#[frb(mirror(PageInfo))]
pub struct _PageInfo {
    pub page: u32,
    pub cid: String,
    pub part: String,
    pub duration_secs: u64,
}

#[frb(mirror(Track))]
pub struct _Track {
    pub id: TrackId,
    pub title: String,
    pub artist: Artist,
    pub duration_secs: u64,
    pub cover_url: String,
    pub page_count: u32,
    pub part_title: Option<String>,
}

#[frb(mirror(CollectionKind))]
pub enum _CollectionKind {
    UgcSeason,
    MultiP,
}

#[frb(mirror(BiliCollection))]
pub struct _BiliCollection {
    pub id: String,
    pub kind: CollectionKind,
    pub title: String,
    pub owner: Artist,
    pub cover_url: String,
    pub tracks: Vec<Track>,
}

#[frb(mirror(Playlist))]
pub struct _Playlist {
    pub id: i64,
    pub name: String,
    pub is_builtin_liked: bool,
    pub track_count: usize,
}

#[frb(mirror(FavFolder))]
pub struct _FavFolder {
    pub id: i64,
    pub mid: i64,
    pub title: String,
    pub media_count: u32,
    pub is_season: bool,
}

#[frb(mirror(FavItemsPage))]
pub struct _FavItemsPage {
    pub items: Vec<Track>,
    pub has_more: bool,
}

#[frb(mirror(ListeningRankEntry))]
pub struct _ListeningRankEntry {
    pub track: Track,
    pub play_count: u64,
    pub total_listened_ms: u64,
}

#[frb(mirror(AnnualTag))]
pub struct _AnnualTag {
    pub label: String,
    pub category: String,
}

#[frb(mirror(ListeningStats))]
pub struct _ListeningStats {
    pub total_listened_ms: u64,
    pub total_plays: u64,
    pub unique_tracks: u64,
    pub weekly_top: Vec<ListeningRankEntry>,
    pub all_time_top: Vec<ListeningRankEntry>,
    pub annual_tags: Vec<AnnualTag>,
    pub weekly_daily_counts: [u64; 7],
    pub time_distribution_pct: [u8; 4],
}

#[frb(mirror(GeetestChallenge))]
pub struct _GeetestChallenge {
    pub token: String,
    pub gt: String,
    pub challenge: String,
}

#[frb(mirror(GeetestResult))]
pub struct _GeetestResult {
    pub challenge: String,
    pub validate: String,
    pub seccode: String,
}

#[frb(mirror(SmsSendResult))]
pub struct _SmsSendResult {
    pub captcha_key: String,
}

#[frb(mirror(AudioQuality))]
pub enum _AudioQuality {
    Standard,
    High,
    HiRes,
}

#[frb(mirror(PlayMode))]
pub enum _PlayMode {
    Sequential,
    LoopAll,
    LoopOne,
    Shuffle,
}

#[frb(mirror(AuthStatus))]
pub struct _AuthStatus {
    pub logged_in: bool,
    pub uid: Option<String>,
    pub username: Option<String>,
    pub avatar_url: Option<String>,
    pub degraded_reason: Option<String>,
}

#[frb(mirror(QrLoginInfo))]
pub struct _QrLoginInfo {
    pub url: String,
    pub qrcode_key: String,
}

#[frb(mirror(QrPollStatus))]
pub enum _QrPollStatus {
    Waiting,
    Scanned,
    Success,
    Expired,
    Unknown,
}

#[frb(mirror(QueueSnapshot))]
pub struct _QueueSnapshot {
    pub items: Vec<Track>,
    pub current_index: Option<usize>,
    pub position_ms: u64,
    pub play_mode: PlayMode,
}

#[frb(mirror(LyricWord))]
pub struct _LyricWord {
    pub start_ms: u64,
    pub duration_ms: u64,
    pub text: String,
}

#[frb(mirror(LyricLine))]
pub struct _LyricLine {
    pub time_ms: u64,
    pub text: String,
    pub translation: Option<String>,
    pub words: Vec<LyricWord>,
}

#[frb(mirror(LyricsDocument))]
pub struct _LyricsDocument {
    pub source: String,
    pub lines: Vec<LyricLine>,
    pub offset_ms: i64,
}

#[frb(mirror(ToastLevel))]
pub enum _ToastLevel {
    Info,
    Warning,
    Error,
}

#[frb(mirror(ToastCode))]
pub enum _ToastCode {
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

#[frb(mirror(ToastEvent))]
pub struct _ToastEvent {
    pub level: ToastLevel,
    pub code: ToastCode,
    pub message: String,
    pub detail: Option<String>,
    pub count: Option<u32>,
}

#[frb(mirror(AppPreferences))]
pub struct _AppPreferences {
    pub theme_mode: String,
    pub locale: String,
    pub motion_mode: String,
    pub audio_quality: AudioQuality,
    pub volume: f32,
    pub play_mode: PlayMode,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BridgeError {
    pub code: String,
    pub message: String,
}

impl fmt::Display for BridgeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "[{}] {}", self.code, self.message)
    }
}

impl std::error::Error for BridgeError {}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BvidLookupResult {
    pub track: Track,
    pub pages: Vec<PageInfo>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct QrPollResult {
    pub status: QrPollStatus,
    pub auth: AuthStatus,
}

static SERVICE: OnceLock<Mutex<Option<Arc<AppService>>>> = OnceLock::new();

fn map_bili_error(err: BiliError) -> BridgeError {
    let code = match &err {
        BiliError::InvalidArgument(_) => "INVALID_ARGUMENT",
        BiliError::NotFound(_) => "NOT_FOUND",
        BiliError::NotAuthenticated(_) => "NOT_AUTHENTICATED",
        BiliError::PermissionDenied(_) => "PERMISSION_DENIED",
        BiliError::Busy(_) => "BUSY",
        BiliError::Network(_) => "NETWORK_ERROR",
        BiliError::Upstream(_) => "UPSTREAM_ERROR",
        BiliError::RiskControl(_) => "RISK_CONTROL",
        BiliError::ChargeOnlyPreview(_) => "CHARGE_ONLY_PREVIEW",
        BiliError::UnsupportedLegacyFormat(_) => "UNSUPPORTED_LEGACY_FORMAT",
        BiliError::CredentialStoreUnavailable(_) => "CREDENTIAL_STORE_UNAVAILABLE",
        BiliError::Playback(_) => "PLAYBACK_ERROR",
        BiliError::Keyring(_) => "KEYRING_ERROR",
        BiliError::Config(_) => "CONFIG_ERROR",
        BiliError::Io(_) => "IO_ERROR",
        BiliError::Internal(_) => "INTERNAL_ERROR",
    };
    BridgeError {
        code: code.to_string(),
        message: redact_sensitive(&err.to_string()),
    }
}

fn redact_auth_status(mut status: AuthStatus) -> AuthStatus {
    status.degraded_reason = status
        .degraded_reason
        .map(|reason| redact_sensitive(&reason));
    status
}

fn redact_toast(mut event: ToastEvent) -> ToastEvent {
    event.message = redact_sensitive(&event.message);
    event.detail = event.detail.map(|detail| redact_sensitive(&detail));
    event
}

fn existing_service() -> Result<Option<Arc<AppService>>, BridgeError> {
    let Some(slot) = SERVICE.get() else {
        return Ok(None);
    };
    let guard = slot.lock().map_err(|_| BridgeError {
        code: "INTERNAL_ERROR".to_string(),
        message: "app service lock poisoned".to_string(),
    })?;
    Ok(guard.as_ref().cloned())
}

fn get_or_init_service() -> Result<Arc<AppService>, BridgeError> {
    let slot = SERVICE.get_or_init(|| Mutex::new(None));
    let mut guard = slot.lock().map_err(|_| BridgeError {
        code: "INTERNAL_ERROR".to_string(),
        message: "app service lock poisoned".to_string(),
    })?;
    if let Some(existing) = guard.as_ref() {
        return Ok(existing.clone());
    }

    let handle = FLUTTER_RUST_BRIDGE_HANDLER
        .async_runtime()
        .0
        .handle()
        .clone();
    let paths = AppPaths::resolve().map_err(map_bili_error)?;
    let service = Arc::new(AppService::new_with_paths(paths, handle).map_err(map_bili_error)?);
    *guard = Some(service.clone());
    Ok(service)
}

fn panic_payload_message(payload: Box<dyn std::any::Any + Send>) -> String {
    let raw = if let Some(s) = payload.downcast_ref::<&str>() {
        (*s).to_string()
    } else if let Some(s) = payload.downcast_ref::<String>() {
        s.clone()
    } else {
        "unexpected panic inside bridge call".to_string()
    };
    redact_sensitive(&raw)
}

#[frb(init)]
pub fn init_app() {
    // On Linux, setup_log_to_console is a no-op and we avoid mutating
    // RUST_BACKTRACE=1 process-wide via setup_default_user_utils().
    // Unwinder isolation against libflutter_linux_gtk.so's unversioned
    // `_Unwind_*` exports is enforced in build.rs via hidden libgcc_eh.a.
    #[cfg(not(target_os = "linux"))]
    flutter_rust_bridge::setup_default_user_utils();
}

#[frb(ignore)]
pub fn guarded_call<T, F>(f: F) -> Result<T, BridgeError>
where
    F: FnOnce() -> T,
{
    catch_unwind(AssertUnwindSafe(f)).map_err(|payload| BridgeError {
        code: "INTERNAL_PANIC".to_string(),
        message: panic_payload_message(payload),
    })
}

#[frb(ignore)]
pub async fn guarded_async_on<T, F>(
    rt: &tokio::runtime::Handle,
    fut: F,
) -> Result<T, BridgeError>
where
    F: Future<Output = Result<T, BridgeError>> + Send + 'static,
    T: Send + 'static,
{
    match rt.spawn(fut).await {
        Ok(res) => res,
        Err(join_err) => {
            let message = if join_err.is_panic() {
                panic_payload_message(join_err.into_panic())
            } else {
                redact_sensitive(&format!("async bridge task failed: {join_err}"))
            };
            Err(BridgeError {
                code: "INTERNAL_PANIC".to_string(),
                message,
            })
        }
    }
}

async fn guarded_async_call<T, F>(fut: F) -> Result<T, BridgeError>
where
    F: Future<Output = Result<T, BridgeError>> + Send + 'static,
    T: Send + 'static,
{
    let handle = FLUTTER_RUST_BRIDGE_HANDLER
        .async_runtime()
        .0
        .handle()
        .clone();
    guarded_async_on(&handle, fut).await
}

fn spawn_stream_forward<T, F>(mut rx: tokio::sync::mpsc::Receiver<T>, mut send: F)
where
    T: Send + 'static,
    F: FnMut(T) -> bool + Send + 'static,
{
    FLUTTER_RUST_BRIDGE_HANDLER
        .async_runtime()
        .spawn(async move {
            while let Some(item) = rx.recv().await {
                if !send(item) {
                    break;
                }
            }
        });
}

pub fn ping(input: String) -> Result<String, BridgeError> {
    guarded_call(|| format!("pong: {input}"))
}

#[frb(ignore)]
pub async fn run_heartbeat_loop(tx: tokio::sync::mpsc::Sender<u64>, interval: Duration) {
    let mut ticker = tokio::time::interval(interval);
    let mut seq: u64 = 0;
    loop {
        tokio::select! {
            _ = tx.closed() => break,
            _ = ticker.tick() => {
                seq = seq.wrapping_add(1);
                if tx.send(seq).await.is_err() {
                    break;
                }
            }
        }
    }
}

pub fn subscribe_heartbeat(sink: StreamSink<u64>) -> Result<(), BridgeError> {
    guarded_call(|| {
        let (tx, mut rx) = tokio::sync::mpsc::channel::<u64>(16);
        FLUTTER_RUST_BRIDGE_HANDLER
            .async_runtime()
            .spawn(async move {
                let producer = tokio::spawn(run_heartbeat_loop(tx, Duration::from_secs(1)));
                while let Some(seq) = rx.recv().await {
                    if sink.add(seq).is_err() {
                        break;
                    }
                }
                drop(rx);
                let _ = producer.await;
            });
    })
}

pub async fn play_bvid(bvid: String) -> Result<(), BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        let (track, _pages) = service.lookup_bvid(bvid).await.map_err(map_bili_error)?;
        service.play_track(track).map_err(map_bili_error)
    })
    .await
}

pub fn play_track(track: Track) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.play_track(track).map_err(map_bili_error)
    })?
}

pub fn play_queue(tracks: Vec<Track>, start_index: usize) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service
            .play_queue(tracks, start_index)
            .map_err(map_bili_error)
    })?
}

pub fn enqueue_track(track: Track) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.enqueue_track(track).map_err(map_bili_error)
    })?
}

pub fn play_queue_index(index: usize) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.play_queue_index(index).map_err(map_bili_error)
    })?
}

pub fn remove_queue_index(index: usize) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.remove_queue_index(index).map_err(map_bili_error)
    })?
}

pub fn clear_queue() -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.clear_queue().map_err(map_bili_error)
    })?
}

pub fn next_track() -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.next_track().map_err(map_bili_error)
    })?
}

pub fn prev_track() -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.prev_track().map_err(map_bili_error)
    })?
}

pub fn toggle_pause() -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.toggle_pause().map_err(map_bili_error)
    })?
}

pub fn seek_ms(position_ms: u64) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.seek_ms(position_ms).map_err(map_bili_error)
    })?
}

pub fn set_volume(volume: f32) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.set_volume(volume).map_err(map_bili_error)
    })?
}

pub fn set_play_mode(mode: PlayMode) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.set_play_mode(mode).map_err(map_bili_error)
    })?
}

pub fn stop_playback() -> Result<(), BridgeError> {
    guarded_call(|| {
        let Some(service) = existing_service()? else {
            return Ok(());
        };
        service.stop_playback().map_err(map_bili_error)
    })?
}

pub fn restore_queue_snapshot() -> Result<QueueSnapshot, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.restore_queue_snapshot().map_err(map_bili_error)
    })?
}

pub async fn fetch_toplist() -> Result<Vec<Track>, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        service.fetch_toplist().await.map_err(map_bili_error)
    })
    .await
}

pub async fn fetch_region_rcmd(page: u32, count: u32) -> Result<Vec<Track>, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        service
            .fetch_region_rcmd(page, count)
            .await
            .map_err(map_bili_error)
    })
    .await
}

pub async fn fetch_related_tracks(bvid: String) -> Result<Vec<Track>, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        service
            .fetch_related_tracks(bvid)
            .await
            .map_err(map_bili_error)
    })
    .await
}

pub async fn start_roaming(seed_bvid: Option<String>) -> Result<Vec<Track>, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        service
            .start_roaming(seed_bvid)
            .await
            .map_err(map_bili_error)
    })
    .await
}

pub async fn search_collections(
    keyword: String,
    page: u32,
) -> Result<Vec<BiliCollection>, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        service
            .search_collections(keyword, page)
            .await
            .map_err(map_bili_error)
    })
    .await
}

pub async fn fetch_fav_folders(uid: i64) -> Result<Vec<FavFolder>, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        service.fetch_fav_folders(uid).await.map_err(map_bili_error)
    })
    .await
}

pub async fn fetch_fav_items(
    folder: FavFolder,
    page: u32,
    page_size: u32,
) -> Result<FavItemsPage, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        service
            .fetch_fav_items(folder, page, page_size)
            .await
            .map_err(map_bili_error)
    })
    .await
}

pub async fn start_sms_captcha() -> Result<GeetestChallenge, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        service.start_sms_captcha().await.map_err(map_bili_error)
    })
    .await
}

pub async fn run_sms_geetest(challenge: GeetestChallenge) -> Result<GeetestResult, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        service
            .run_sms_geetest(challenge)
            .await
            .map_err(map_bili_error)
    })
    .await
}

pub async fn send_sms_code(
    country_cid: String,
    phone: String,
    challenge: GeetestChallenge,
    result: GeetestResult,
) -> Result<SmsSendResult, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        service
            .send_sms_code(country_cid, phone, challenge, result)
            .await
            .map_err(map_bili_error)
    })
    .await
}

pub async fn submit_sms_login(
    country_cid: String,
    phone: String,
    code: String,
    captcha_key: String,
) -> Result<AuthStatus, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        let auth = service
            .submit_sms_login(country_cid, phone, code, captcha_key)
            .await
            .map_err(map_bili_error)?;
        Ok(redact_auth_status(auth))
    })
    .await
}

pub async fn search_tracks(keyword: String, page: u32) -> Result<Vec<Track>, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        service
            .search_tracks(keyword, page)
            .await
            .map_err(map_bili_error)
    })
    .await
}

pub async fn lookup_bvid(bvid: String) -> Result<BvidLookupResult, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        let (track, pages) = service.lookup_bvid(bvid).await.map_err(map_bili_error)?;
        Ok(BvidLookupResult { track, pages })
    })
    .await
}

pub async fn start_qr_login() -> Result<QrLoginInfo, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        service.start_qr_login().await.map_err(map_bili_error)
    })
    .await
}

pub async fn poll_qr_login(qrcode_key: String) -> Result<QrPollResult, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        let (status, auth) = service
            .poll_qr_login(qrcode_key)
            .await
            .map_err(map_bili_error)?;
        Ok(QrPollResult {
            status,
            auth: redact_auth_status(auth),
        })
    })
    .await
}

pub async fn restore_session() -> Result<AuthStatus, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        let auth = service.restore_session().await.map_err(map_bili_error)?;
        Ok(redact_auth_status(auth))
    })
    .await
}

pub async fn logout() -> Result<AuthStatus, BridgeError> {
    guarded_async_call(async move {
        let service = get_or_init_service()?;
        let auth = service.logout().await.map_err(map_bili_error)?;
        Ok(redact_auth_status(auth))
    })
    .await
}

pub fn auth_status() -> Result<AuthStatus, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        Ok(redact_auth_status(service.auth_status()))
    })?
}

pub fn list_liked() -> Result<Vec<Track>, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.list_liked().map_err(map_bili_error)
    })?
}

pub fn toggle_like(track: Track) -> Result<bool, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.toggle_like(track).map_err(map_bili_error)
    })?
}

pub fn list_recent(limit: usize) -> Result<Vec<Track>, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.list_recent(limit).map_err(map_bili_error)
    })?
}

pub fn list_saved_collections() -> Result<Vec<BiliCollection>, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.list_saved_collections().map_err(map_bili_error)
    })?
}

pub fn toggle_saved_collection(collection: BiliCollection) -> Result<bool, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service
            .toggle_saved_collection(collection)
            .map_err(map_bili_error)
    })?
}

pub fn remove_saved_collection(collection_id: String) -> Result<bool, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service
            .remove_saved_collection(collection_id)
            .map_err(map_bili_error)
    })?
}

pub fn list_playlists() -> Result<Vec<Playlist>, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.list_playlists().map_err(map_bili_error)
    })?
}

pub fn create_playlist(name: String) -> Result<Playlist, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.create_playlist(name).map_err(map_bili_error)
    })?
}

pub fn rename_playlist(playlist_id: i64, new_name: String) -> Result<Playlist, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service
            .rename_playlist(playlist_id, new_name)
            .map_err(map_bili_error)
    })?
}

pub fn delete_playlist(playlist_id: i64) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.delete_playlist(playlist_id).map_err(map_bili_error)
    })?
}

pub fn playlist_tracks(playlist_id: i64) -> Result<Vec<Track>, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.playlist_tracks(playlist_id).map_err(map_bili_error)
    })?
}

pub fn add_to_playlist(playlist_id: i64, track: Track) -> Result<bool, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service
            .add_to_playlist(playlist_id, track)
            .map_err(map_bili_error)
    })?
}

pub fn remove_from_playlist(
    playlist_id: i64,
    bvid: String,
    cid: String,
) -> Result<bool, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service
            .remove_from_playlist(playlist_id, bvid, cid)
            .map_err(map_bili_error)
    })?
}

pub fn move_track_between_playlists(
    from_id: i64,
    to_id: i64,
    track: Track,
) -> Result<bool, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service
            .move_track_between_playlists(from_id, to_id, track)
            .map_err(map_bili_error)
    })?
}

pub fn set_lyric_offset(bvid: String, cid: String, offset_ms: i64) -> Result<i64, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service
            .set_lyric_offset(bvid, cid, offset_ms)
            .map_err(map_bili_error)
    })?
}

pub fn get_listening_stats() -> Result<ListeningStats, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.get_listening_stats().map_err(map_bili_error)
    })?
}

pub fn current_lyrics() -> Result<Option<LyricsDocument>, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        Ok(service.current_lyrics())
    })?
}

pub fn preferences() -> Result<AppPreferences, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        Ok(service.preferences())
    })?
}

pub fn update_preferences(prefs: AppPreferences) -> Result<AppPreferences, BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        service.update_preferences(prefs).map_err(map_bili_error)
    })?
}

pub fn subscribe_states(sink: StreamSink<EngineStates>) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        spawn_stream_forward(service.subscribe_states(), move |state| {
            sink.add(state).is_ok()
        });
        Ok(())
    })?
}

pub fn subscribe_clock(sink: StreamSink<PlaybackClockAnchor>) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        spawn_stream_forward(service.subscribe_clock(), move |anchor| {
            sink.add(anchor).is_ok()
        });
        Ok(())
    })?
}

pub fn subscribe_queue(sink: StreamSink<QueueSnapshot>) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        spawn_stream_forward(service.subscribe_queue(), move |snapshot| {
            sink.add(snapshot).is_ok()
        });
        Ok(())
    })?
}

pub fn subscribe_lyrics(sink: StreamSink<Option<LyricsDocument>>) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        spawn_stream_forward(service.subscribe_lyrics(), move |doc| {
            sink.add(doc).is_ok()
        });
        Ok(())
    })?
}

pub fn subscribe_auth(sink: StreamSink<AuthStatus>) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        spawn_stream_forward(service.subscribe_auth(), move |status| {
            sink.add(redact_auth_status(status)).is_ok()
        });
        Ok(())
    })?
}

pub fn subscribe_toasts(sink: StreamSink<ToastEvent>) -> Result<(), BridgeError> {
    guarded_call(|| {
        let service = get_or_init_service()?;
        spawn_stream_forward(service.subscribe_toasts(), move |event| {
            sink.add(redact_toast(event)).is_ok()
        });
        Ok(())
    })?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn guarded_call_catches_panic_as_structured_error() {
        let err = guarded_call::<(), _>(|| panic!("boom")).unwrap_err();
        assert_eq!(err.code, "INTERNAL_PANIC");
        assert!(!err.message.is_empty());
        assert!(err.message.contains("boom"));
    }

    #[test]
    fn guarded_call_catches_non_string_panic_payload() {
        let err = guarded_call::<(), _>(|| std::panic::panic_any(42_i32)).unwrap_err();
        assert_eq!(err.code, "INTERNAL_PANIC");
        assert!(!err.message.is_empty());
    }

    #[test]
    fn guarded_call_returns_ok_value() {
        let value = guarded_call(|| 42).expect("non-panicking call should succeed");
        assert_eq!(value, 42);
    }

    #[test]
    fn ping_echoes_with_pong_prefix() {
        assert_eq!(ping("hello".to_string()).unwrap(), "pong: hello");
    }

    #[tokio::test]
    async fn heartbeat_stops_when_receiver_drops() {
        let (tx, rx) = tokio::sync::mpsc::channel::<u64>(4);
        let handle = tokio::spawn(run_heartbeat_loop(tx, std::time::Duration::from_millis(10)));
        drop(rx);
        tokio::time::timeout(std::time::Duration::from_millis(200), handle)
            .await
            .expect("heartbeat task must exit after receiver drops")
            .unwrap();
    }

    #[tokio::test]
    async fn heartbeat_emits_monotonic_sequence() {
        let (tx, mut rx) = tokio::sync::mpsc::channel::<u64>(4);
        let handle = tokio::spawn(run_heartbeat_loop(tx, std::time::Duration::from_millis(10)));
        let first = rx.recv().await.expect("first tick");
        let second = rx.recv().await.expect("second tick");
        assert_eq!(first, 1);
        assert_eq!(second, 2);
        drop(rx);
        tokio::time::timeout(std::time::Duration::from_millis(200), handle)
            .await
            .expect("heartbeat task must exit after receiver drops")
            .unwrap();
    }

    #[test]
    fn map_bili_error_maps_codes_and_redacts_secrets() {
        let cases = [
            (BiliError::InvalidArgument("bad".into()), "INVALID_ARGUMENT"),
            (BiliError::NotFound("missing".into()), "NOT_FOUND"),
            (
                BiliError::NotAuthenticated("login".into()),
                "NOT_AUTHENTICATED",
            ),
            (
                BiliError::PermissionDenied("denied".into()),
                "PERMISSION_DENIED",
            ),
            (BiliError::Busy("busy".into()), "BUSY"),
            (BiliError::RiskControl("risk".into()), "RISK_CONTROL"),
            (
                BiliError::ChargeOnlyPreview("vip".into()),
                "CHARGE_ONLY_PREVIEW",
            ),
            (
                BiliError::UnsupportedLegacyFormat("flv".into()),
                "UNSUPPORTED_LEGACY_FORMAT",
            ),
            (
                BiliError::CredentialStoreUnavailable("keyring".into()),
                "CREDENTIAL_STORE_UNAVAILABLE",
            ),
        ];
        for (err, expected_code) in cases {
            assert_eq!(map_bili_error(err).code, expected_code);
        }

        let leaked = map_bili_error(BiliError::Network(
            "failed SESSDATA=secret123; bili_jct=csrf456&qrcode_key=qr789".into(),
        ));
        assert_eq!(leaked.code, "NETWORK_ERROR");
        assert!(!leaked.message.contains("secret123"));
        assert!(!leaked.message.contains("csrf456"));
        assert!(!leaked.message.contains("qr789"));
        assert!(leaked.message.contains("<redacted>"));
    }

    #[test]
    fn guarded_call_redacts_panic_payload() {
        let err = guarded_call::<(), _>(|| {
            panic!("boom SESSDATA=supersecretcookie");
        })
        .unwrap_err();
        assert_eq!(err.code, "INTERNAL_PANIC");
        assert!(!err.message.contains("supersecretcookie"));
        assert!(err.message.contains("<redacted>"));
    }

    #[test]
    fn redact_auth_and_toast_scrub_sensitive_tokens() {
        let auth = AuthStatus {
            logged_in: false,
            uid: None,
            username: None,
            avatar_url: None,
            degraded_reason: Some("error SESSDATA=abc123; \"refresh_token\":\"rt999\"".into()),
        };
        let redacted_auth = redact_auth_status(auth);
        let reason = redacted_auth.degraded_reason.unwrap();
        assert!(!reason.contains("abc123"));
        assert!(!reason.contains("rt999"));
        assert!(reason.contains("<redacted>"));

        let toast = ToastEvent {
            level: ToastLevel::Warning,
            code: ToastCode::CredentialStoreUnavailable,
            message: "failed with qrcode_key=qr_secret".into(),
            detail: Some("token SESSDATA=detail_secret&bili_jct=csrf_secret".into()),
            count: Some(5),
        };
        let redacted_toast = redact_toast(toast);
        assert_eq!(redacted_toast.level, ToastLevel::Warning);
        assert_eq!(redacted_toast.code, ToastCode::CredentialStoreUnavailable);
        assert_eq!(redacted_toast.count, Some(5));
        assert!(!redacted_toast.message.contains("qr_secret"));
        assert!(redacted_toast.message.contains("<redacted>"));
        let redacted_detail = redacted_toast.detail.unwrap();
        assert!(!redacted_detail.contains("detail_secret"));
        assert!(!redacted_detail.contains("csrf_secret"));
        assert!(redacted_detail.contains("<redacted>"));
    }

    #[test]
    fn bvid_lookup_and_qr_poll_results_preserve_fields() {
        let track = Track {
            id: TrackId::new("BV1test", "123"),
            title: "Song".into(),
            artist: Artist {
                id: Some("42".into()),
                name: "Artist".into(),
            },
            duration_secs: 200,
            cover_url: "https://example.com/c.jpg".into(),
            page_count: 1,
            part_title: Some("P1".into()),
        };
        let page = PageInfo {
            page: 1,
            cid: "123".into(),
            part: "P1".into(),
            duration_secs: 200,
        };
        let lookup = BvidLookupResult {
            track: track.clone(),
            pages: vec![page.clone()],
        };
        assert_eq!(lookup.track, track);
        assert_eq!(lookup.pages, vec![page]);

        let poll = QrPollResult {
            status: QrPollStatus::Success,
            auth: AuthStatus {
                logged_in: true,
                uid: Some("100".into()),
                username: Some("User".into()),
                avatar_url: None,
                degraded_reason: None,
            },
        };
        assert_eq!(poll.status, QrPollStatus::Success);
        assert!(poll.auth.logged_in);
    }

    #[tokio::test]
    async fn guarded_async_on_catches_panic_and_redacts() {
        let rt = tokio::runtime::Handle::current();
        let err = guarded_async_on::<(), _>(&rt, async {
            panic!("async boom bili_jct=secret_jct");
        })
        .await
        .unwrap_err();
        assert_eq!(err.code, "INTERNAL_PANIC");
        assert!(!err.message.contains("secret_jct"));
        assert!(err.message.contains("<redacted>"));
    }

    #[test]
    fn stop_playback_is_noop_before_service_initialized() {
        assert!(SERVICE.get().is_none());
        stop_playback().expect("stop_playback before init must be a no-op");
        assert!(SERVICE.get().is_none());
    }

    #[test]
    fn sms_secrets_are_redacted_in_bridge_errors_and_toasts() {
        let err = map_bili_error(BiliError::Upstream(
            "sms failed tel=13800138000&code=123456&captcha_key=ck_live&validate=val_live&seccode=sec_live"
                .into(),
        ));
        for secret in ["13800138000", "123456", "ck_live", "val_live", "sec_live"] {
            assert!(
                !err.message.contains(secret),
                "secret {secret} leaked in bridge error: {}",
                err.message
            );
        }
        assert!(err.message.contains("<redacted>"));

        let toast = redact_toast(ToastEvent {
            level: ToastLevel::Error,
            code: ToastCode::Custom,
            message: r#"{"tel":"13800138000","captcha_key":"ck_toast"}"#.into(),
            detail: Some(r#"validate=v_t&seccode=s_t&code=777888"#.into()),
            count: None,
        });
        assert!(!toast.message.contains("13800138000"));
        assert!(!toast.message.contains("ck_toast"));
        let detail = toast.detail.unwrap();
        assert!(!detail.contains("v_t"));
        assert!(!detail.contains("s_t"));
        assert!(!detail.contains("777888"));
    }
}
