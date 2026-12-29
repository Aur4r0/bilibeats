use std::io::{Read, Seek, SeekFrom};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use bilibeats_core::bili::api::BiliApi;
use bilibeats_core::bili::client::{BiliClient, BiliHeaders, redact_sensitive};
use bilibeats_core::error::BiliError;
use bilibeats_core::models::AudioQuality;
use bilibeats_engine::decoder::{DecoderConfig, DecoderEvent, spawn_decoder_worker};
use bilibeats_engine::http_source::{HttpRangeSource, HttpRangeSourceConfig};
use bilibeats_engine::state::{EngineStates, NetworkState, OutputDeviceState, PlaybackState};
use symphonia::core::io::MediaSource;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::Mutex;
use tokio_util::sync::CancellationToken;

const AAC_FRAG_M4S: &[u8] = include_bytes!("fixtures/aac_frag.m4s");
const FLAC_FRAG_M4S: &[u8] = include_bytes!("fixtures/flac_frag.m4s");
// Minimal valid FLV header: "FLV", version 1, audio+video flags (0x05), data offset 9, prev tag size 0.
const FAKE_FLV_PAYLOAD: &[u8] = b"FLV\x01\x05\x00\x00\x00\x09\x00\x00\x00\x00\x08\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\xaf\x00\x00\x00\x0c";

fn test_headers() -> BiliHeaders {
    BiliHeaders {
        user_agent: "BiliBeats-Test/0.1".to_string(),
        referer: "https://www.bilibili.com/".to_string(),
        accept_language: "zh-CN,zh;q=0.9,en;q=0.8".to_string(),
        cookie: Some("SESSDATA=secret-cookie-value".to_string()),
    }
}

#[derive(Clone)]
struct MockServerState {
    payload: Arc<Vec<u8>>,
    content_type: &'static str,
    fail_503_count: Arc<AtomicUsize>,
    request_count: Arc<AtomicUsize>,
    recorded_ranges: Arc<Mutex<Vec<String>>>,
    recorded_headers: Arc<Mutex<Vec<String>>>,
    delay_ms: u64,
    hold_forever: Arc<AtomicBool>,
    ignore_range: bool,
    oversized_206: bool,
    fail_range_start_ge: Option<(u64, u16)>,
    hold_range_start_ge: Option<u64>,
    stream_chunk_size: Option<usize>,
}

impl MockServerState {
    fn new(payload: &'static [u8], content_type: &'static str) -> Self {
        Self::from_vec(payload.to_vec(), content_type)
    }

    fn from_vec(payload: Vec<u8>, content_type: &'static str) -> Self {
        Self {
            payload: Arc::new(payload),
            content_type,
            fail_503_count: Arc::new(AtomicUsize::new(0)),
            request_count: Arc::new(AtomicUsize::new(0)),
            recorded_ranges: Arc::new(Mutex::new(Vec::new())),
            recorded_headers: Arc::new(Mutex::new(Vec::new())),
            delay_ms: 0,
            hold_forever: Arc::new(AtomicBool::new(false)),
            ignore_range: false,
            oversized_206: false,
            fail_range_start_ge: None,
            hold_range_start_ge: None,
            stream_chunk_size: None,
        }
    }
}

async fn spawn_mock_range_server(state: MockServerState) -> (String, tokio::task::JoinHandle<()>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let handle = tokio::spawn(async move {
        loop {
            let Ok((stream, _)) = listener.accept().await else {
                break;
            };
            let st = state.clone();
            tokio::spawn(async move {
                let _ = handle_mock_conn(stream, st).await;
            });
        }
    });
    (format!("http://{addr}/audio.m4s"), handle)
}

async fn handle_mock_conn(mut stream: TcpStream, state: MockServerState) -> std::io::Result<()> {
    let mut buf = Vec::with_capacity(2048);
    let mut tmp = [0u8; 1024];
    loop {
        let n = stream.read(&mut tmp).await?;
        if n == 0 {
            return Ok(());
        }
        buf.extend_from_slice(&tmp[..n]);
        if buf.windows(4).any(|w| w == b"\r\n\r\n") {
            break;
        }
    }

    let req = String::from_utf8_lossy(&buf).into_owned();
    let req_idx = state.request_count.fetch_add(1, Ordering::SeqCst);
    state.recorded_headers.lock().await.push(req.clone());

    let range_hdr = req.lines().find_map(|line| {
        let (k, v) = line.split_once(':')?;
        k.eq_ignore_ascii_case("range")
            .then(|| v.trim().to_string())
    });
    if let Some(ref r) = range_hdr {
        state.recorded_ranges.lock().await.push(r.clone());
    }

    if state.hold_forever.load(Ordering::SeqCst) {
        tokio::time::sleep(Duration::from_secs(30)).await;
        return Ok(());
    }

    if state.delay_ms > 0 {
        tokio::time::sleep(Duration::from_millis(state.delay_ms)).await;
    }

    let failures_to_inject = state.fail_503_count.load(Ordering::SeqCst);
    if req_idx < failures_to_inject {
        let resp = "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 11\r\nConnection: close\r\n\r\nunavailable";
        stream.write_all(resp.as_bytes()).await?;
        return stream.flush().await;
    }

    let total = state.payload.len();
    if !state.ignore_range
        && let Some(range) = range_hdr.as_deref().and_then(|r| r.strip_prefix("bytes="))
    {
        let (start_s, end_s) = range.split_once('-').unwrap_or(("0", ""));
        let start = start_s.parse::<usize>().unwrap_or(0);
        if let Some(hold_start) = state.hold_range_start_ge
            && (start as u64) >= hold_start
        {
            tokio::time::sleep(Duration::from_secs(30)).await;
            return Ok(());
        }
        if let Some((fail_start, status)) = state.fail_range_start_ge
            && (start as u64) >= fail_start
        {
            let resp = format!(
                "HTTP/1.1 {status} Error\r\nContent-Length: 5\r\nConnection: close\r\n\r\nerror"
            );
            stream.write_all(resp.as_bytes()).await?;
            return stream.flush().await;
        }
        if start >= total {
            let resp = format!(
                "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */{total}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            );
            stream.write_all(resp.as_bytes()).await?;
            return stream.flush().await;
        }
        let end = if state.oversized_206 || end_s.is_empty() {
            total - 1
        } else {
            end_s.parse::<usize>().unwrap_or(total - 1).min(total - 1)
        };
        let slice = &state.payload[start..=end];
        let header = format!(
            "HTTP/1.1 206 Partial Content\r\nContent-Type: {}\r\nAccept-Ranges: bytes\r\nContent-Range: bytes {start}-{end}/{total}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            state.content_type,
            slice.len()
        );
        stream.write_all(header.as_bytes()).await?;
        stream.write_all(slice).await?;
        stream.flush().await
    } else {
        let header = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: {}\r\nAccept-Ranges: none\r\nContent-Length: {total}\r\nConnection: close\r\n\r\n",
            state.content_type
        );
        stream.write_all(header.as_bytes()).await?;
        if let Some(chunk_sz) = state.stream_chunk_size {
            for chunk in state.payload.chunks(chunk_sz.max(1)) {
                stream.write_all(chunk).await?;
            }
        } else {
            stream.write_all(&state.payload).await?;
        }
        stream.flush().await
    }
}

#[test]
fn state_machines_are_orthogonal_and_reject_invalid_transitions() {
    let mut states = EngineStates::default();
    assert_eq!(states.playback, PlaybackState::Idle);
    assert_eq!(states.network, NetworkState::Disconnected);
    assert_eq!(states.output_device, OutputDeviceState::Uninitialized);

    // Invalid transitions fail and leave state unchanged.
    assert!(states.transition_playback(PlaybackState::Playing).is_err());
    assert_eq!(states.playback, PlaybackState::Idle);
    assert!(states.transition_network(NetworkState::Streaming).is_err());
    assert_eq!(states.network, NetworkState::Disconnected);
    assert!(
        states
            .transition_output_device(OutputDeviceState::Switching)
            .is_err()
    );
    assert_eq!(states.output_device, OutputDeviceState::Uninitialized);

    // Orthogonal transitions succeed independently.
    states.transition_network(NetworkState::Connecting).unwrap();
    assert_eq!(states.playback, PlaybackState::Idle);
    assert_eq!(states.output_device, OutputDeviceState::Uninitialized);

    states
        .transition_output_device(OutputDeviceState::Ready)
        .unwrap();
    assert_eq!(states.network, NetworkState::Connecting);

    states.transition_playback(PlaybackState::Loading).unwrap();
    states.transition_network(NetworkState::Streaming).unwrap();
    states
        .transition_playback(PlaybackState::Buffering)
        .unwrap();
    states.transition_playback(PlaybackState::Playing).unwrap();
    states.transition_playback(PlaybackState::Seeking).unwrap();
    states.transition_playback(PlaybackState::Paused).unwrap();
    states.transition_playback(PlaybackState::Failed).unwrap();

    // Failed cannot jump straight back to Playing.
    assert!(states.transition_playback(PlaybackState::Playing).is_err());
    assert_eq!(states.playback, PlaybackState::Failed);
    states
        .transition_playback(PlaybackState::Recovering)
        .unwrap();
    states.transition_playback(PlaybackState::Idle).unwrap();

    // Network Retrying -> Exhausted cannot jump straight to Streaming.
    states.transition_network(NetworkState::Retrying).unwrap();
    states.transition_network(NetworkState::Exhausted).unwrap();
    assert!(states.transition_network(NetworkState::Streaming).is_err());
    states.transition_network(NetworkState::Connecting).unwrap();

    // OutputDevice Unavailable cannot jump straight to Switching.
    states
        .transition_output_device(OutputDeviceState::Unavailable)
        .unwrap();
    assert!(
        states
            .transition_output_device(OutputDeviceState::Switching)
            .is_err()
    );
    states
        .transition_output_device(OutputDeviceState::Recovering)
        .unwrap();
    states
        .transition_output_device(OutputDeviceState::Ready)
        .unwrap();
}

#[tokio::test]
async fn http_range_source_recovers_after_transient_error_and_respects_cancel() {
    let state = MockServerState::new(AAC_FRAG_M4S, "audio/mp4");
    state.fail_503_count.store(1, Ordering::SeqCst);
    let (url, server) = spawn_mock_range_server(state.clone()).await;

    let cancel = CancellationToken::new();
    let cfg = HttpRangeSourceConfig::new(url.clone(), test_headers(), cancel.clone())
        .with_retry_delays(vec![Duration::from_millis(50), Duration::from_millis(100)])
        .with_cache_limits(4096, 12_288);

    let mut src = tokio::task::spawn_blocking(move || HttpRangeSource::connect(cfg))
        .await
        .unwrap()
        .expect("HttpRangeSource should recover after transient 503");

    assert!(src.is_seekable());
    assert_eq!(src.byte_len(), Some(AAC_FRAG_M4S.len() as u64));
    assert!(state.request_count.load(Ordering::SeqCst) >= 2);

    // Verify initial probe requested Range: bytes=0-65535 and forwarded auth/origin headers.
    {
        let ranges = state.recorded_ranges.lock().await;
        assert_eq!(ranges[0], "bytes=0-65535");
        let headers = state.recorded_headers.lock().await;
        let first_hdr = headers[0].to_ascii_lowercase();
        assert!(first_hdr.contains("referer: https://www.bilibili.com/"));
        assert!(first_hdr.contains("user-agent: bilibeats-test/0.1"));
        assert!(first_hdr.contains("origin: https://www.bilibili.com"));
        assert!(first_hdr.contains("cookie: sessdata=secret-cookie-value"));
    }

    // Read across cache block boundaries and seek back/forward.
    let (read_back, tail_bytes, max_cached) = tokio::task::spawn_blocking(move || {
        let mut head = vec![0u8; 5000];
        src.read_exact(&mut head).unwrap();
        let tail_start = (AAC_FRAG_M4S.len() - 256) as u64;
        src.seek(SeekFrom::Start(tail_start)).unwrap();
        let mut tail = vec![0u8; 256];
        src.read_exact(&mut tail).unwrap();
        // Force more block reads to ensure bounded cache eviction works.
        src.seek(SeekFrom::Start(8192)).unwrap();
        let mut mid = vec![0u8; 4096];
        src.read_exact(&mut mid).unwrap();
        (head, tail, src.cached_bytes())
    })
    .await
    .unwrap();

    assert_eq!(&read_back[..], &AAC_FRAG_M4S[..5000]);
    assert_eq!(&tail_bytes[..], &AAC_FRAG_M4S[AAC_FRAG_M4S.len() - 256..]);
    assert!(max_cached <= 12_288, "cache exceeded limit: {max_cached}");
    server.abort();

    // Verify immediate abort when CancellationToken fires on a hung request.
    let stalled_state = MockServerState::new(AAC_FRAG_M4S, "audio/mp4");
    stalled_state.hold_forever.store(true, Ordering::SeqCst);
    let (stalled_url, stalled_server) = spawn_mock_range_server(stalled_state).await;

    let cancel2 = CancellationToken::new();
    let cancel_trigger = cancel2.clone();
    let started = Instant::now();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(120)).await;
        cancel_trigger.cancel();
    });
    let cfg2 = HttpRangeSourceConfig::new(stalled_url, test_headers(), cancel2)
        .with_retry_delays(vec![Duration::from_secs(1), Duration::from_secs(3)]);
    let err = tokio::task::spawn_blocking(move || HttpRangeSource::connect(cfg2))
        .await
        .unwrap()
        .expect_err("cancelled connect must return error");
    assert!(
        started.elapsed() < Duration::from_secs(2),
        "cancellation took too long: {:?}",
        started.elapsed()
    );
    assert!(
        err.to_string().to_ascii_lowercase().contains("cancel"),
        "expected cancellation error, got: {err}"
    );
    stalled_server.abort();
}

#[tokio::test]
async fn decoder_handles_fragmented_m4s_play_and_past_eos_seek_without_stall() {
    let state = MockServerState::new(AAC_FRAG_M4S, "audio/mp4");
    let (url, server) = spawn_mock_range_server(state).await;

    let mut cfg = DecoderConfig::new(url, test_headers());
    cfg.retry_delays = vec![Duration::from_millis(20)];
    let (mut handle, mut rx) = spawn_decoder_worker(cfg);

    let mut saw_metadata = None;
    let mut total_frames = 0usize;
    let mut first_sample_rate = 0u32;
    let mut first_channels = 0u16;

    while let Some(ev) = tokio::time::timeout(Duration::from_secs(5), rx.recv())
        .await
        .expect("timed out waiting for decoder event")
    {
        match ev {
            DecoderEvent::Metadata {
                codec_name,
                source_sample_rate,
                output_sample_rate,
                channels,
                duration_ms,
            } => {
                saw_metadata = Some((
                    codec_name,
                    source_sample_rate,
                    output_sample_rate,
                    channels,
                    duration_ms,
                ));
            }
            DecoderEvent::Chunk(chunk) => {
                assert!(!chunk.samples_f32_interleaved.is_empty());
                assert_eq!(
                    chunk.samples_f32_interleaved.len() % chunk.channels as usize,
                    0
                );
                first_sample_rate = chunk.sample_rate;
                first_channels = chunk.channels;
                total_frames += chunk.samples_f32_interleaved.len() / chunk.channels as usize;
                if total_frames >= 8192 {
                    break;
                }
            }
            DecoderEvent::Error(err) => panic!("unexpected decoder error: {err}"),
            DecoderEvent::EndOfStream => break,
            DecoderEvent::Seeked { .. } => {}
        }
    }

    let (_, src_sr, out_sr, ch, duration_ms) = saw_metadata.expect("expected Metadata event");
    assert_eq!(src_sr, 44_100);
    assert_eq!(out_sr, 44_100);
    assert_eq!(ch, 2);
    assert_eq!(first_sample_rate, 44_100);
    assert_eq!(first_channels, 2);
    assert!(
        total_frames >= 8192,
        "decoded too few frames: {total_frames}"
    );

    // Seek far past EOS; must clamp or emit EndOfStream within 1s and never deadlock.
    let seek_target = duration_ms.unwrap_or(2_000) + 60_000;
    let seek_started = Instant::now();
    handle.seek(seek_target).await.unwrap();

    let mut saw_seeked_or_eos = false;
    while let Ok(Some(ev)) = tokio::time::timeout(Duration::from_secs(1), rx.recv()).await {
        match ev {
            DecoderEvent::Seeked { position_ms, .. } => {
                assert!(
                    position_ms <= duration_ms.unwrap_or(2_500),
                    "expected clamped seek position, got {position_ms}"
                );
                saw_seeked_or_eos = true;
            }
            DecoderEvent::EndOfStream => {
                saw_seeked_or_eos = true;
                break;
            }
            DecoderEvent::Chunk(_) => {}
            DecoderEvent::Metadata { .. } => {}
            DecoderEvent::Error(err) => panic!("unexpected error on past-EOS seek: {err}"),
        }
    }
    assert!(
        saw_seeked_or_eos,
        "expected Seeked or EndOfStream after past-EOS seek"
    );
    assert!(seek_started.elapsed() < Duration::from_secs(2));

    handle.stop().await.ok();
    handle.join().await;
    server.abort();
}

#[tokio::test]
async fn decoder_handles_flac_m4s_and_resamples_with_rubato() {
    let state = MockServerState::new(FLAC_FRAG_M4S, "audio/mp4");
    let (url, server) = spawn_mock_range_server(state).await;

    let mut cfg = DecoderConfig::new(url, test_headers());
    cfg.target_sample_rate = Some(44_100);
    cfg.retry_delays = vec![Duration::from_millis(20)];
    let (mut handle, mut rx) = spawn_decoder_worker(cfg);

    let mut metadata = None;
    let mut total_frames = 0usize;
    let mut saw_eos = false;
    let mut saw_mid_seek = false;
    let mut post_seek_pos_ms = None;

    while let Some(ev) = tokio::time::timeout(Duration::from_secs(5), rx.recv())
        .await
        .expect("timed out waiting for FLAC decoder event")
    {
        match ev {
            DecoderEvent::Metadata {
                source_sample_rate,
                output_sample_rate,
                channels,
                ..
            } => {
                metadata = Some((source_sample_rate, output_sample_rate, channels));
            }
            DecoderEvent::Chunk(chunk) => {
                assert_eq!(chunk.sample_rate, 44_100);
                assert_eq!(chunk.channels, 2);
                total_frames += chunk.samples_f32_interleaved.len() / chunk.channels as usize;
                if !saw_mid_seek && total_frames >= 8_000 {
                    saw_mid_seek = true;
                    handle.seek(1_000).await.unwrap();
                } else if saw_mid_seek && post_seek_pos_ms.is_none() && chunk.position_ms >= 500 {
                    post_seek_pos_ms = Some(chunk.position_ms);
                }
            }
            DecoderEvent::Seeked { .. } => {}
            DecoderEvent::EndOfStream => {
                saw_eos = true;
                break;
            }
            DecoderEvent::Error(err) => panic!("unexpected FLAC decoder error: {err}"),
        }
    }

    assert_eq!(metadata, Some((48_000, 44_100, 2)));
    assert!(saw_eos, "expected EndOfStream on FLAC fixture");
    assert!(
        post_seek_pos_ms.is_some_and(|p| (500..=2_100).contains(&p)),
        "expected mid-seek chunk near 1000ms, got {post_seek_pos_ms:?}"
    );
    assert!(
        total_frames > 16_000,
        "too few resampled frames: {total_frames}"
    );

    handle.join().await;
    server.abort();
}

#[tokio::test]
async fn decoder_rejects_flv_payload_with_unsupported_legacy_format() {
    // Case 1: URL ending in .flv with is_dash == false rejected before even decoding.
    let state = MockServerState::new(FAKE_FLV_PAYLOAD, "video/x-flv");
    let (base_url, server) = spawn_mock_range_server(state).await;
    let flv_url = base_url.replace("/audio.m4s", "/legacy.flv");

    let mut cfg = DecoderConfig::new(flv_url, test_headers());
    cfg.is_dash = false;
    cfg.mime_type = Some("video/x-flv".to_string());
    let (mut handle, mut rx) = spawn_decoder_worker(cfg);

    let ev = tokio::time::timeout(Duration::from_secs(3), rx.recv())
        .await
        .expect("timed out waiting for FLV error")
        .expect("channel closed without error event");
    match ev {
        DecoderEvent::Error(BiliError::UnsupportedLegacyFormat(_)) => {}
        other => panic!("expected UnsupportedLegacyFormat, got: {other:?}"),
    }
    handle.join().await;

    // Case 2: Non-.flv URL serving raw FLV magic bytes ("FLV\x01...") also rejected.
    let mut cfg2 = DecoderConfig::new(base_url, test_headers());
    cfg2.is_dash = false;
    cfg2.retry_delays = vec![Duration::from_millis(20)];
    let (mut handle2, mut rx2) = spawn_decoder_worker(cfg2);
    let ev2 = tokio::time::timeout(Duration::from_secs(3), rx2.recv())
        .await
        .expect("timed out waiting for FLV magic error")
        .expect("channel closed without error event");
    match ev2 {
        DecoderEvent::Error(BiliError::UnsupportedLegacyFormat(_)) => {}
        other => panic!("expected UnsupportedLegacyFormat for FLV magic bytes, got: {other:?}"),
    }
    handle2.join().await;
    server.abort();

    // Case 3: Non-seekable 200 OK extensionless URL serving FLV magic bytes also rejected.
    let mut non_range_state = MockServerState::new(FAKE_FLV_PAYLOAD, "application/octet-stream");
    non_range_state.ignore_range = true;
    let (nr_url, nr_server) = spawn_mock_range_server(non_range_state.clone()).await;
    let mut cfg3 = DecoderConfig::new(nr_url, test_headers());
    cfg3.is_dash = false;
    cfg3.retry_delays = vec![Duration::from_millis(20)];
    let (mut handle3, mut rx3) = spawn_decoder_worker(cfg3);
    let ev3 = tokio::time::timeout(Duration::from_secs(3), rx3.recv())
        .await
        .expect("timed out waiting for non-Range FLV magic error")
        .expect("channel closed without error event");
    match ev3 {
        DecoderEvent::Error(BiliError::UnsupportedLegacyFormat(_)) => {}
        other => {
            panic!("expected UnsupportedLegacyFormat for 200 OK FLV magic bytes, got: {other:?}")
        }
    }
    assert_eq!(
        non_range_state.request_count.load(Ordering::SeqCst),
        1,
        "FLV magic rejection on 200 OK must not re-download"
    );
    handle3.join().await;
    nr_server.abort();
}

#[tokio::test]
async fn http_range_source_streams_large_200_ok_without_redownload_or_unbounded_cache() {
    let payload: Vec<u8> = (0..2_097_152usize).map(|i| (i % 251) as u8).collect();
    let mut state = MockServerState::from_vec(payload.clone(), "audio/mp4");
    state.ignore_range = true;
    state.stream_chunk_size = Some(4096);
    let (url, server) = spawn_mock_range_server(state.clone()).await;

    let cancel = CancellationToken::new();
    let cfg = HttpRangeSourceConfig::new(url, test_headers(), cancel)
        .with_cache_limits(4096, 512 * 1024)
        .with_retry_delays(vec![Duration::from_millis(20)]);

    let mut src = tokio::task::spawn_blocking(move || HttpRangeSource::connect(cfg))
        .await
        .unwrap()
        .expect("200 OK fallback should connect");

    assert!(!src.is_seekable());
    assert_eq!(src.byte_len(), Some(payload.len() as u64));

    let expected_len = payload.len();
    let (received, max_cached, backward_err) = tokio::task::spawn_blocking(move || {
        let mut received = Vec::with_capacity(expected_len);
        let mut buf = [0u8; 4096];
        let mut max_cached = src.cached_bytes();
        loop {
            let n = src.read(&mut buf).unwrap();
            if n == 0 {
                break;
            }
            received.extend_from_slice(&buf[..n]);
            max_cached = max_cached.max(src.cached_bytes());
        }
        src.seek(SeekFrom::Start(0)).unwrap();
        let backward_err = src.read(&mut buf);
        (received, max_cached, backward_err)
    })
    .await
    .unwrap();

    assert_eq!(received.len(), payload.len());
    assert_eq!(received, payload);
    assert!(
        max_cached <= 512 * 1024,
        "200 OK stream cache exceeded cap: {max_cached}"
    );
    assert_eq!(
        state.request_count.load(Ordering::SeqCst),
        1,
        "200 OK stream must not re-download"
    );
    assert!(backward_err.is_err(), "backward seek on 200 OK must error");
    server.abort();

    // Also verify oversized 206 Partial Content is sliced cleanly rather than dropped to EOF.
    let mut oversized = MockServerState::new(AAC_FRAG_M4S, "audio/mp4");
    oversized.oversized_206 = true;
    let (ov_url, ov_server) = spawn_mock_range_server(oversized).await;
    let cfg_ov = HttpRangeSourceConfig::new(ov_url, test_headers(), CancellationToken::new())
        .with_cache_limits(4096, 8192)
        .with_retry_delays(vec![Duration::from_millis(20)]);
    let mut ov_src = tokio::task::spawn_blocking(move || HttpRangeSource::connect(cfg_ov))
        .await
        .unwrap()
        .expect("oversized 206 probe should succeed");
    let (ov_bytes, ov_cached) = tokio::task::spawn_blocking(move || {
        let mut out = vec![0u8; AAC_FRAG_M4S.len()];
        ov_src.read_exact(&mut out).unwrap();
        (out, ov_src.cached_bytes())
    })
    .await
    .unwrap();
    assert_eq!(&ov_bytes[..], AAC_FRAG_M4S);
    assert!(
        ov_cached <= 8192,
        "oversized 206 cache exceeded cap: {ov_cached}"
    );
    ov_server.abort();
}

#[tokio::test]
async fn http_range_source_updates_network_state_on_mid_stream_error_and_cancel() {
    // Part A: mid-stream fatal 403 transitions network_state_tx to Exhausted.
    let mut state_403 = MockServerState::new(AAC_FRAG_M4S, "audio/mp4");
    state_403.fail_range_start_ge = Some((8192, 403));
    let (url_403, srv_403) = spawn_mock_range_server(state_403).await;
    let (tx_403, rx_403) = tokio::sync::watch::channel(NetworkState::Disconnected);
    let cfg_403 = HttpRangeSourceConfig::new(url_403, test_headers(), CancellationToken::new())
        .with_cache_limits(4096, 8192)
        .with_retry_delays(vec![Duration::from_millis(20)])
        .with_network_state_tx(tx_403);
    let mut src_403 = tokio::task::spawn_blocking(move || HttpRangeSource::connect(cfg_403))
        .await
        .unwrap()
        .expect("initial probe should succeed");
    assert_eq!(*rx_403.borrow(), NetworkState::Streaming);
    let err_403 = tokio::task::spawn_blocking(move || {
        src_403.seek(SeekFrom::Start(8192)).unwrap();
        let mut buf = [0u8; 1024];
        src_403.read(&mut buf)
    })
    .await
    .unwrap();
    assert!(err_403.is_err(), "mid-stream 403 must fail");
    assert_eq!(*rx_403.borrow(), NetworkState::Exhausted);
    srv_403.abort();

    // Part B: mid-stream cancel transitions network_state_tx to Disconnected.
    let mut state_hold = MockServerState::new(AAC_FRAG_M4S, "audio/mp4");
    state_hold.hold_range_start_ge = Some(8192);
    let (url_hold, srv_hold) = spawn_mock_range_server(state_hold).await;
    let (tx_hold, rx_hold) = tokio::sync::watch::channel(NetworkState::Disconnected);
    let cancel = CancellationToken::new();
    let cfg_hold = HttpRangeSourceConfig::new(url_hold, test_headers(), cancel.clone())
        .with_cache_limits(4096, 8192)
        .with_retry_delays(vec![Duration::from_secs(1), Duration::from_secs(3)])
        .with_network_state_tx(tx_hold);
    let mut src_hold = tokio::task::spawn_blocking(move || HttpRangeSource::connect(cfg_hold))
        .await
        .unwrap()
        .expect("initial probe should succeed");
    assert_eq!(*rx_hold.borrow(), NetworkState::Streaming);

    let trigger = cancel.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(80)).await;
        trigger.cancel();
    });
    let started = Instant::now();
    let err_cancel = tokio::task::spawn_blocking(move || {
        src_hold.seek(SeekFrom::Start(8192)).unwrap();
        let mut buf = [0u8; 1024];
        src_hold.read(&mut buf)
    })
    .await
    .unwrap();
    assert!(err_cancel.is_err(), "mid-stream cancel must fail");
    assert!(
        started.elapsed() < Duration::from_secs(2),
        "mid-stream cancel took too long: {:?}",
        started.elapsed()
    );
    assert_eq!(*rx_hold.borrow(), NetworkState::Disconnected);
    srv_hold.abort();
}

#[tokio::test]
#[ignore = "live network M0 verification against public Bilibili DASH stream"]
async fn m0_live_bilibili_dash_aac_and_flac_decode_and_seek() {
    let client = Arc::new(BiliClient::new().expect("failed to init BiliClient"));
    let api = BiliApi::new(client);

    let tracks = match api.fetch_toplist().await {
        Ok(list) if !list.is_empty() => list,
        other => {
            println!("fetch_toplist fallback (reason={:?})", other.as_ref().err());
            api.search("音乐", 1)
                .await
                .expect("failed to fetch public tracks for M0 test")
        }
    };
    assert!(!tracks.is_empty(), "no public Bilibili tracks returned");

    let mut tested_aac = false;
    let mut tested_flac = false;

    for track in tracks.iter().take(5) {
        let bvid = track.id.bvid.clone();
        let cid = track.id.cid.clone();
        let stream = match api
            .resolve_audio_stream(&bvid, &cid, AudioQuality::HiRes)
            .await
        {
            Ok(s) => s,
            Err(err) => {
                println!(
                    "Skipping {bvid} (cid={cid}): {}",
                    redact_sensitive(&err.to_string())
                );
                continue;
            }
        };
        println!(
            "Resolved {bvid} (cid={cid}) title={:?}: quality={:?} ({}) is_dash={} mime={} size={:?} backups={}",
            track.title,
            stream.quality,
            stream.quality_code,
            stream.is_dash,
            stream.mime_type,
            stream.size_bytes,
            stream.backup_urls.len()
        );
        if !stream.is_dash {
            continue;
        }

        let mut cfg = DecoderConfig::new(stream.url.clone(), stream.headers.clone());
        cfg.backup_urls = stream.backup_urls.clone();
        cfg.is_dash = stream.is_dash;
        cfg.mime_type = Some(stream.mime_type.clone());
        cfg.duration_hint_ms = Some(track.duration_secs.saturating_mul(1000));
        let (mut handle, mut rx) = spawn_decoder_worker(cfg);

        let mut duration_ms = track.duration_secs.saturating_mul(1000);
        let mut decoded_frames = 0usize;
        let mut codec_info = String::new();
        let mut last_pos_ms = 0u64;

        // 1. Decode initial segment (~1.5s of audio).
        while let Some(ev) = tokio::time::timeout(Duration::from_secs(15), rx.recv())
            .await
            .expect("timed out decoding initial live DASH frames")
        {
            match ev {
                DecoderEvent::Metadata {
                    codec_name,
                    source_sample_rate,
                    output_sample_rate,
                    channels,
                    duration_ms: meta_dur,
                } => {
                    if let Some(d) = meta_dur.filter(|&d| d > 0) {
                        duration_ms = d;
                    }
                    codec_info = format!(
                        "codec={codec_name} src_sr={source_sample_rate} out_sr={output_sample_rate} ch={channels} dur_ms={duration_ms}"
                    );
                }
                DecoderEvent::Chunk(chunk) => {
                    decoded_frames += chunk.samples_f32_interleaved.len() / chunk.channels as usize;
                    last_pos_ms = chunk.position_ms;
                    if decoded_frames >= 65_536 {
                        break;
                    }
                }
                DecoderEvent::EndOfStream => break,
                DecoderEvent::Error(err) => {
                    panic!(
                        "live DASH decode failed for {bvid}: {}",
                        redact_sensitive(&err.to_string())
                    );
                }
                DecoderEvent::Seeked { .. } => {}
            }
        }
        assert!(decoded_frames > 0, "decoded 0 frames for {bvid}");

        // 2. Mid-track seek (~45%).
        let mid_target_ms = duration_ms.saturating_mul(45) / 100;
        let mid_seek_t0 = Instant::now();
        handle.seek(mid_target_ms).await.unwrap();
        let mut mid_seeked_ms = None;
        let mut mid_chunk_ms = None;
        while let Some(ev) = tokio::time::timeout(Duration::from_secs(15), rx.recv())
            .await
            .expect("timed out on mid-track seek")
        {
            match ev {
                DecoderEvent::Seeked { position_ms, .. } => mid_seeked_ms = Some(position_ms),
                DecoderEvent::Chunk(chunk) => {
                    if mid_seeked_ms.is_some() {
                        mid_chunk_ms = Some(chunk.position_ms);
                        decoded_frames +=
                            chunk.samples_f32_interleaved.len() / chunk.channels as usize;
                        break;
                    }
                }
                DecoderEvent::Error(err) => panic!(
                    "live mid-seek error: {}",
                    redact_sensitive(&err.to_string())
                ),
                DecoderEvent::EndOfStream => break,
                DecoderEvent::Metadata { .. } => {}
            }
        }
        let mid_elapsed = mid_seek_t0.elapsed();

        // 3. Near-end seek (duration - 5s, if duration > 10s).
        let near_end_target = duration_ms.saturating_sub(5_000);
        let end_seek_t0 = Instant::now();
        handle.seek(near_end_target).await.unwrap();
        let mut end_seeked_ms = None;
        let mut end_chunk_ms = None;
        while let Some(ev) = tokio::time::timeout(Duration::from_secs(15), rx.recv())
            .await
            .expect("timed out on near-end seek")
        {
            match ev {
                DecoderEvent::Seeked { position_ms, .. } => end_seeked_ms = Some(position_ms),
                DecoderEvent::Chunk(chunk) => {
                    if end_seeked_ms.is_some() {
                        end_chunk_ms = Some(chunk.position_ms);
                        decoded_frames +=
                            chunk.samples_f32_interleaved.len() / chunk.channels as usize;
                        break;
                    }
                }
                DecoderEvent::Error(err) => panic!(
                    "live near-end seek error: {}",
                    redact_sensitive(&err.to_string())
                ),
                DecoderEvent::EndOfStream => break,
                DecoderEvent::Metadata { .. } => {}
            }
        }
        let end_elapsed = end_seek_t0.elapsed();

        println!(
            "PASS {bvid}: {codec_info} initial_pos_ms={last_pos_ms} decoded_frames={decoded_frames} \
             mid_seek(target={mid_target_ms}ms, seeked={mid_seeked_ms:?}, first_chunk={mid_chunk_ms:?}, elapsed={mid_elapsed:?}) \
             end_seek(target={near_end_target}ms, seeked={end_seeked_ms:?}, first_chunk={end_chunk_ms:?}, elapsed={end_elapsed:?})"
        );

        handle.stop().await.ok();
        handle.join().await;

        if stream.quality == AudioQuality::HiRes {
            tested_flac = true;
        } else {
            tested_aac = true;
        }
        if tested_aac && tested_flac {
            break;
        }
    }

    println!("M0 live summary: tested_aac={tested_aac}, tested_flac={tested_flac}");
    assert!(
        tested_aac || tested_flac,
        "failed to test any live DASH stream"
    );
}

#[tokio::test]
async fn http_range_source_rejects_mismatched_content_range_start_offset() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server = tokio::spawn(async move {
        loop {
            let Ok((mut stream, _)) = listener.accept().await else {
                break;
            };
            tokio::spawn(async move {
                let mut buf = [0u8; 1024];
                let _ = stream.read(&mut buf).await;
                let body = vec![42u8; 100];
                let resp = format!(
                    "HTTP/1.1 206 Partial Content\r\nContent-Type: audio/mp4\r\nContent-Range: bytes 128-227/1000\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = stream.write_all(resp.as_bytes()).await;
                let _ = stream.write_all(&body).await;
                let _ = stream.flush().await;
            });
        }
    });

    let cfg = HttpRangeSourceConfig::new(
        format!("http://{addr}/audio.m4s"),
        test_headers(),
        CancellationToken::new(),
    )
    .with_retry_delays(vec![]);

    let err = tokio::task::spawn_blocking(move || HttpRangeSource::connect(cfg))
        .await
        .unwrap()
        .expect_err("must reject 206 response with mismatched Content-Range start byte");
    assert!(
        err.to_string().to_ascii_lowercase().contains("content-range"),
        "expected Content-Range mismatch error, got: {err}"
    );
    server.abort();
}

#[tokio::test]
async fn http_range_source_rejects_206_without_content_range_header() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server = tokio::spawn(async move {
        loop {
            let Ok((mut stream, _)) = listener.accept().await else {
                break;
            };
            tokio::spawn(async move {
                let mut buf = [0u8; 1024];
                let _ = stream.read(&mut buf).await;
                let body = vec![42u8; 100];
                let resp = format!(
                    "HTTP/1.1 206 Partial Content\r\nContent-Type: audio/mp4\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = stream.write_all(resp.as_bytes()).await;
                let _ = stream.write_all(&body).await;
                let _ = stream.flush().await;
            });
        }
    });

    let cfg = HttpRangeSourceConfig::new(
        format!("http://{addr}/audio.m4s"),
        test_headers(),
        CancellationToken::new(),
    )
    .with_retry_delays(vec![]);

    let err = tokio::task::spawn_blocking(move || HttpRangeSource::connect(cfg))
        .await
        .unwrap()
        .expect_err("must reject 206 response missing Content-Range header");
    assert!(
        err.to_string().to_ascii_lowercase().contains("content-range"),
        "expected missing Content-Range error, got: {err}"
    );
    server.abort();
}
