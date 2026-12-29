use std::fmt;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::time::Duration;

use flutter_rust_bridge::for_generated::BaseAsyncRuntime;
use flutter_rust_bridge::frb;

use crate::frb_generated::{FLUTTER_RUST_BRIDGE_HANDLER, StreamSink};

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
        FLUTTER_RUST_BRIDGE_HANDLER.async_runtime().spawn(async move {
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
