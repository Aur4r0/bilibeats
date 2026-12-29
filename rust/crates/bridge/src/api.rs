use std::fmt;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use bilibeats_core::bili::api::BiliApi;
use bilibeats_core::bili::client::{BiliClient, redact_sensitive};
use bilibeats_core::error::BiliError;
use bilibeats_core::models::AudioQuality;
use bilibeats_engine::controller::M0PlaybackController;
use bilibeats_engine::output::CpalOutput;
use flutter_rust_bridge::for_generated::BaseAsyncRuntime;
use flutter_rust_bridge::frb;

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

static CONTROLLER: OnceLock<Mutex<Option<Arc<M0PlaybackController>>>> = OnceLock::new();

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

fn get_or_init_controller() -> Result<Arc<M0PlaybackController>, BridgeError> {
    let slot = CONTROLLER.get_or_init(|| Mutex::new(None));
    let mut guard = slot.lock().map_err(|_| BridgeError {
        code: "INTERNAL_ERROR".to_string(),
        message: "playback controller lock poisoned".to_string(),
    })?;
    if let Some(existing) = guard.as_ref() {
        return Ok(existing.clone());
    }

    let handle = FLUTTER_RUST_BRIDGE_HANDLER
        .async_runtime()
        .0
        .handle()
        .clone();
    let client = Arc::new(BiliClient::new().map_err(map_bili_error)?);
    let api = Arc::new(BiliApi::new(client));
    let output = Arc::new(CpalOutput::open_with_handle(handle.clone()).map_err(map_bili_error)?);
    let controller = Arc::new(M0PlaybackController::with_components_and_handle(
        Arc::new(bilibeats_engine::controller::BiliTrackResolver::new(api)),
        output,
        Arc::new(bilibeats_engine::controller::SymphoniaDecoderLauncher),
        AudioQuality::High,
        handle,
    ));
    *guard = Some(controller.clone());
    Ok(controller)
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
    catch_unwind(AssertUnwindSafe(f)).map_err(|payload| {
        let message = if let Some(s) = payload.downcast_ref::<&str>() {
            (*s).to_string()
        } else if let Some(s) = payload.downcast_ref::<String>() {
            s.clone()
        } else {
            "unexpected panic inside bridge call".to_string()
        };
        BridgeError {
            code: "INTERNAL_PANIC".to_string(),
            message,
        }
    })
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

pub fn play_bvid(bvid: String) -> Result<(), BridgeError> {
    guarded_call(|| {
        let controller = get_or_init_controller()?;
        controller.play_bvid(bvid).map_err(map_bili_error)
    })?
}

pub fn toggle_pause() -> Result<(), BridgeError> {
    guarded_call(|| {
        let controller = get_or_init_controller()?;
        controller.toggle_pause().map_err(map_bili_error)
    })?
}

pub fn seek_ms(position_ms: u64) -> Result<(), BridgeError> {
    guarded_call(|| {
        let controller = get_or_init_controller()?;
        controller.seek_ms(position_ms).map_err(map_bili_error)
    })?
}

pub fn set_volume(volume: f32) -> Result<(), BridgeError> {
    guarded_call(|| {
        let controller = get_or_init_controller()?;
        controller.set_volume(volume).map_err(map_bili_error)
    })?
}

pub fn stop_playback() -> Result<(), BridgeError> {
    guarded_call(|| {
        let controller = get_or_init_controller()?;
        controller.stop_playback().map_err(map_bili_error)
    })?
}

pub fn subscribe_clock(sink: StreamSink<PlaybackClockAnchor>) -> Result<(), BridgeError> {
    guarded_call(|| {
        let controller = get_or_init_controller()?;
        let mut rx = controller.subscribe_clock();
        FLUTTER_RUST_BRIDGE_HANDLER
            .async_runtime()
            .spawn(async move {
                while let Some(anchor) = rx.recv().await {
                    if sink.add(anchor).is_err() {
                        break;
                    }
                }
            });
        Ok(())
    })?
}

pub fn subscribe_states(sink: StreamSink<EngineStates>) -> Result<(), BridgeError> {
    guarded_call(|| {
        let controller = get_or_init_controller()?;
        let mut rx = controller.subscribe_states();
        FLUTTER_RUST_BRIDGE_HANDLER
            .async_runtime()
            .spawn(async move {
                while let Some(state) = rx.recv().await {
                    if sink.add(state).is_err() {
                        break;
                    }
                }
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
}
