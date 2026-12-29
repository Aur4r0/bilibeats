use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use bilibeats_core::bili::api::ResolvedStream;
use bilibeats_core::bili::client::BiliHeaders;
use bilibeats_core::error::{BiliError, Result};
use bilibeats_core::models::{Artist, AudioQuality, Track, TrackId};
use bilibeats_engine::controller::{
    DecoderLaunchResult, DecoderLauncher, M0PlaybackController, PlaybackClockAnchor,
    ResolvedTrackSource, SymphoniaDecoderLauncher, TrackResolver,
};
use bilibeats_engine::decoder::{
    DecodedChunk, DecoderCommand, DecoderConfig, DecoderEvent, DecoderHandle,
};
use bilibeats_engine::output::{
    AudioFormat, AudioOutput, CpalOutput, GAIN_RAMP_DURATION_MS, GainRamp, RING_BUFFER_DURATION_MS,
    RecoveryCoordinator, SharedAudioState, is_fatal_stream_error, render_from_ringbuf,
    ring_buffer_capacity_samples,
};
use bilibeats_engine::state::{EngineStates, NetworkState, OutputDeviceState, PlaybackState};
use cpal::ErrorKind as CpalErrorKind;
use ringbuf::HeapRb;
use ringbuf::traits::{Observer, Producer, Split};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{mpsc, watch};
use tokio_util::sync::CancellationToken;

const AAC_FRAG_M4S: &[u8] = include_bytes!("fixtures/aac_frag.m4s");

struct MockOutput {
    format: AudioFormat,
    capacity: usize,
    samples: Mutex<Vec<f32>>,
    volume: AtomicUsize,
    playing: AtomicBool,
    frames_played: AtomicU64,
    device_tx: watch::Sender<OutputDeviceState>,
    recovery_delay: Duration,
}

impl MockOutput {
    fn new(sample_rate: u32, channels: u16, recovery_delay: Duration) -> Self {
        let capacity = ring_buffer_capacity_samples(sample_rate, channels);
        let (device_tx, _) = watch::channel(OutputDeviceState::Ready);
        Self {
            format: AudioFormat {
                sample_rate,
                channels,
            },
            capacity,
            samples: Mutex::new(Vec::new()),
            volume: AtomicUsize::new(1.0_f32.to_bits() as usize),
            playing: AtomicBool::new(false),
            frames_played: AtomicU64::new(0),
            device_tx,
            recovery_delay,
        }
    }

    fn snapshot_samples(&self) -> Vec<f32> {
        self.samples.lock().unwrap().clone()
    }
}

impl AudioOutput for MockOutput {
    fn format(&self) -> AudioFormat {
        self.format
    }

    fn push_samples(&self, samples: &[f32]) -> usize {
        let mut buf = self.samples.lock().unwrap();
        let avail = self.capacity.saturating_sub(buf.len());
        let n = avail.min(samples.len());
        buf.extend_from_slice(&samples[..n]);
        n
    }

    fn buffered_samples(&self) -> usize {
        self.samples.lock().unwrap().len()
    }

    fn capacity_samples(&self) -> usize {
        self.capacity
    }

    fn clear(&self) {
        self.samples.lock().unwrap().clear();
    }

    fn set_volume(&self, volume: f32) {
        let clamped = if volume.is_nan() {
            0.0
        } else {
            volume.clamp(0.0, 1.0)
        };
        self.volume
            .store(clamped.to_bits() as usize, Ordering::Release);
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
        self.frames_played.load(Ordering::Acquire)
    }

    fn subscribe_device_state(&self) -> watch::Receiver<OutputDeviceState> {
        self.device_tx.subscribe()
    }

    fn trigger_recovery(&self, _reason: String) {
        let tx = self.device_tx.clone();
        let delay = self.recovery_delay;
        tx.send_replace(OutputDeviceState::Recovering);
        tokio::spawn(async move {
            tokio::time::sleep(delay).await;
            tx.send_replace(OutputDeviceState::Ready);
        });
    }
}

struct MockResolver;

#[async_trait]
impl TrackResolver for MockResolver {
    async fn resolve(&self, bvid: &str, quality: AudioQuality) -> Result<ResolvedTrackSource> {
        if bvid.is_empty() {
            return Err(BiliError::InvalidArgument("empty bvid".into()));
        }
        Ok(ResolvedTrackSource {
            track: Track {
                id: TrackId::new(bvid, "12345"),
                title: format!("Track {bvid}"),
                artist: Artist {
                    id: None,
                    name: "Tester".into(),
                },
                duration_secs: 180,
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
                size_bytes: Some(1_000_000),
                headers: BiliHeaders {
                    user_agent: "test-agent".to_string(),
                    referer: "https://www.bilibili.com/".to_string(),
                    accept_language: "zh-CN".to_string(),
                    cookie: None,
                },
            },
        })
    }
}

struct BurstDecoderLauncher {
    launch_count: AtomicU64,
}

impl BurstDecoderLauncher {
    fn new() -> Self {
        Self {
            launch_count: AtomicU64::new(0),
        }
    }
}

impl DecoderLauncher for BurstDecoderLauncher {
    fn launch(&self, config: DecoderConfig) -> DecoderLaunchResult {
        let generation = self.launch_count.fetch_add(1, Ordering::Relaxed) + 1;
        let (tx, rx) = mpsc::channel(16);
        let cancel = config.cancel.clone();
        let marker = 100.0 + generation as f32;
        tokio::spawn(async move {
            let _ = tx
                .send(DecoderEvent::Metadata {
                    codec_name: "aac".into(),
                    source_sample_rate: 48_000,
                    output_sample_rate: 48_000,
                    channels: 2,
                    duration_ms: config.duration_hint_ms,
                })
                .await;
            for idx in 0..8_u64 {
                if cancel.is_cancelled() {
                    // Intentionally try emitting a stale chunk after cancellation to verify
                    // controller generation gating blocks it.
                    let _ = tx.try_send(DecoderEvent::Chunk(DecodedChunk {
                        samples_f32_interleaved: vec![marker; 96],
                        channels: 2,
                        sample_rate: 48_000,
                        position_ms: idx * 20,
                    }));
                    return;
                }
                let _ = tx
                    .send(DecoderEvent::Chunk(DecodedChunk {
                        samples_f32_interleaved: vec![marker; 96],
                        channels: 2,
                        sample_rate: 48_000,
                        position_ms: idx * 20,
                    }))
                    .await;
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        });
        DecoderLaunchResult {
            handle: None,
            events: rx,
        }
    }
}

#[test]
fn gain_ramp_transitions_smoothly_without_step_discontinuity() {
    assert_eq!(GAIN_RAMP_DURATION_MS, 15);
    assert_eq!(RING_BUFFER_DURATION_MS, 250);
    assert_eq!(ring_buffer_capacity_samples(48_000, 2), 24_000);

    let sample_rate = 48_000;
    let ramp_frames = (sample_rate * GAIN_RAMP_DURATION_MS / 1000) as usize; // 720
    let mut ramp = GainRamp::new(sample_rate, 0.0);
    ramp.set_target(0.8);

    let mut samples = vec![1.0_f32; ramp_frames * 2 * 2]; // 30ms stereo
    ramp.apply_interleaved(&mut samples, 2);

    // Every L/R pair must match exactly, and frame-to-frame delta must be bounded.
    let expected_step = 0.8 / ramp_frames as f32;
    let mut prev = 0.0_f32;
    for (frame_idx, frame) in samples.as_chunks::<2>().0.iter().enumerate() {
        assert!(
            (frame[0] - frame[1]).abs() < 1e-6,
            "L/R mismatch at frame {frame_idx}"
        );
        let delta = (frame[0] - prev).abs();
        assert!(
            delta <= expected_step + 1e-5,
            "step discontinuity at frame {frame_idx}: delta={delta} > {expected_step}"
        );
        prev = frame[0];
    }
    assert!(
        (prev - 0.8).abs() < 1e-5,
        "ramp did not converge to 0.8: {prev}"
    );

    // Mid-ramp retargeting to 0.0 should fade out smoothly without a step jump.
    ramp.set_target(0.0);
    let mut fade = vec![1.0_f32; ramp_frames * 2];
    ramp.apply_interleaved(&mut fade, 2);
    prev = 0.8;
    for frame in fade.as_chunks::<2>().0 {
        let delta = (frame[0] - prev).abs();
        assert!(
            delta <= expected_step + 1e-5,
            "fade-out step discontinuity: {delta}"
        );
        prev = frame[0];
    }
    assert!(prev.abs() < 1e-5, "fade-out did not reach 0.0: {prev}");

    // Verify render_from_ringbuf skips stale samples pushed before clear() while preserving new ones.
    let rb = HeapRb::<f32>::new(32);
    let (mut prod, mut cons) = rb.split();
    let shared = Arc::new(SharedAudioState::new(32, 1.0));
    shared.set_playing(true);
    let mut cb_ramp = GainRamp::new(sample_rate, 1.0);

    prod.push_slice(&[9.0; 8]);
    shared.mark_clear(prod.write_index());
    prod.push_slice(&[0.5; 4]);

    let mut out = vec![0.0_f32; 8];
    render_from_ringbuf(&mut out, 2, &mut cons, &shared, &mut cb_ramp);
    assert_eq!(&out[..4], &[0.5, 0.5, 0.5, 0.5]);
    assert_eq!(
        &out[4..],
        &[0.0, 0.0, 0.0, 0.0],
        "underrun must fill silence"
    );
    assert_eq!(shared.frames_played(), 2);

    // Pausing after ramp hits zero must leave remaining samples unconsumed.
    prod.push_slice(&[0.25; 8]);
    assert_eq!(cons.occupied_len(), 8);
    shared.set_playing(false);
    let mut paused_ramp = GainRamp::new(sample_rate, 0.0);
    let mut paused_out = vec![1.0_f32; 8];
    render_from_ringbuf(&mut paused_out, 2, &mut cons, &shared, &mut paused_ramp);
    assert!(paused_out.iter().all(|&s| s == 0.0));
    assert_eq!(
        cons.occupied_len(),
        8,
        "paused callback at zero gain must not pop samples"
    );
}

#[tokio::test]
async fn rapid_play_seek_stop_burst_leaves_no_stale_audio_or_deadlock() {
    let output = Arc::new(MockOutput::new(48_000, 2, Duration::from_millis(10)));
    let resolver = Arc::new(MockResolver);
    let launcher = Arc::new(BurstDecoderLauncher::new());
    let controller = M0PlaybackController::with_components(
        resolver,
        output.clone(),
        launcher,
        AudioQuality::High,
    );

    let mut state_rx = controller.subscribe_states();
    let mut clock_rx = controller.subscribe_clock();

    tokio::time::timeout(Duration::from_secs(5), async {
        for i in 0..20_u64 {
            match i % 3 {
                0 => controller.play_bvid(format!("BV1TEST{i:04}")).unwrap(),
                1 => controller.seek_ms(i * 1000).unwrap(),
                _ => controller.stop_playback().unwrap(),
            }
            tokio::time::sleep(Duration::from_millis(2)).await;
        }
        controller.stop_playback().unwrap();
    })
    .await
    .expect("rapid burst must never deadlock");

    // Verify final state == Idle and buffer drained within 500ms.
    let deadline = tokio::time::Instant::now() + Duration::from_millis(500);
    loop {
        let states: EngineStates = controller.states();
        if states.playback == PlaybackState::Idle && output.buffered_samples() == 0 {
            break;
        }
        assert!(
            tokio::time::Instant::now() < deadline,
            "timed out waiting for Idle & drained buffer: state={states:?}, buffered={}",
            output.buffered_samples()
        );
        tokio::time::sleep(Duration::from_millis(10)).await;
    }

    // Confirm no stale chunks sneak in after stop.
    tokio::time::sleep(Duration::from_millis(60)).await;
    assert_eq!(controller.states().playback, PlaybackState::Idle);
    assert_eq!(output.buffered_samples(), 0);
    assert!(output.snapshot_samples().is_empty());

    // Confirm clock emits non-playing anchor at Idle.
    let anchor: PlaybackClockAnchor = controller.clock_anchor();
    assert!(!anchor.is_playing);
    assert!(state_rx.try_recv().is_ok());
    assert!(clock_rx.try_recv().is_ok());
}

#[tokio::test]
async fn output_device_error_transitions_through_recovering_to_ready() {
    let output = Arc::new(MockOutput::new(48_000, 2, Duration::from_millis(20)));
    let resolver = Arc::new(MockResolver);
    let launcher = Arc::new(BurstDecoderLauncher::new());
    let controller = M0PlaybackController::with_components(
        resolver,
        output.clone(),
        launcher,
        AudioQuality::High,
    );

    let mut state_rx = controller.subscribe_states();
    // Initial snapshot should show Ready.
    let initial = tokio::time::timeout(Duration::from_millis(200), state_rx.recv())
        .await
        .expect("initial state")
        .unwrap();
    assert_eq!(initial.output_device, OutputDeviceState::Ready);

    output.trigger_recovery("simulated device disconnect".into());

    let mut saw_recovering = false;
    let mut saw_ready_after_recovering = false;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
    while tokio::time::Instant::now() < deadline {
        match tokio::time::timeout(Duration::from_millis(200), state_rx.recv()).await {
            Ok(Some(s)) => {
                if s.output_device == OutputDeviceState::Recovering {
                    saw_recovering = true;
                } else if saw_recovering && s.output_device == OutputDeviceState::Ready {
                    saw_ready_after_recovering = true;
                    break;
                }
            }
            _ => continue,
        }
    }

    assert!(saw_recovering, "must observe OutputDeviceState::Recovering");
    assert!(
        saw_ready_after_recovering,
        "must recover back to OutputDeviceState::Ready"
    );
}

#[tokio::test]
#[ignore = "requires live PipeWire/ALSA audio output device"]
async fn cpal_output_pipewire_smoke() {
    let output = CpalOutput::open().expect("open default PipeWire/ALSA output");
    let state = *output.subscribe_device_state().borrow();
    assert_eq!(state, OutputDeviceState::Ready);
    let fmt = output.format();
    let silence = vec![0.0_f32; (fmt.sample_rate as usize / 10) * fmt.channels as usize];
    output.set_volume(0.0);
    output.set_playing(true);
    let pushed = output.push_samples(&silence);
    assert!(pushed > 0);
    let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
    while tokio::time::Instant::now() < deadline && output.frames_played() == 0 {
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    let state_after = *output.subscribe_device_state().borrow();
    assert!(
        output.frames_played() > 0,
        "expected audio callback to advance frames_played (fmt={fmt:?}, pushed={pushed}, buffered={}, state={state_after:?})",
        output.buffered_samples()
    );
}

struct ControlledDecoder {
    cmd_rx: mpsc::Receiver<DecoderCommand>,
    event_tx: mpsc::Sender<DecoderEvent>,
}

struct ControlledLauncher {
    tx: Mutex<Option<mpsc::Sender<ControlledDecoder>>>,
}

impl ControlledLauncher {
    fn new() -> (Self, mpsc::Receiver<ControlledDecoder>) {
        let (tx, rx) = mpsc::channel(4);
        (
            Self {
                tx: Mutex::new(Some(tx)),
            },
            rx,
        )
    }
}

impl DecoderLauncher for ControlledLauncher {
    fn launch(&self, config: DecoderConfig) -> DecoderLaunchResult {
        let (cmd_tx, cmd_rx) = mpsc::channel(16);
        let (event_tx, event_rx) = mpsc::channel(16);
        if let Some(sender) = self.tx.lock().unwrap().as_ref() {
            let _ = sender.try_send(ControlledDecoder { cmd_rx, event_tx });
        }
        DecoderLaunchResult {
            handle: Some(DecoderHandle::from_channel(cmd_tx, config.cancel)),
            events: event_rx,
        }
    }
}

#[tokio::test]
async fn pre_seek_stale_chunks_are_discarded_and_clock_does_not_regress() {
    let output = Arc::new(MockOutput::new(48_000, 2, Duration::from_millis(10)));
    let resolver = Arc::new(MockResolver);
    let (launcher, mut dec_rx) = ControlledLauncher::new();
    let controller = M0PlaybackController::with_components(
        resolver,
        output.clone(),
        Arc::new(launcher),
        AudioQuality::High,
    );

    let mut state_rx = controller.subscribe_states();
    controller.play_bvid("BV1SEEKTEST".into()).unwrap();
    let mut dec = tokio::time::timeout(Duration::from_secs(1), dec_rx.recv())
        .await
        .expect("decoder launched")
        .unwrap();

    // Send initial chunk at 0ms so playback transitions to Playing.
    dec.event_tx
        .send(DecoderEvent::Chunk(DecodedChunk {
            samples_f32_interleaved: vec![1.0; 16],
            channels: 2,
            sample_rate: 48_000,
            position_ms: 0,
        }))
        .await
        .unwrap();

    let deadline = tokio::time::Instant::now() + Duration::from_secs(1);
    while controller.states().playback != PlaybackState::Playing {
        assert!(
            tokio::time::Instant::now() < deadline,
            "did not reach Playing"
        );
        tokio::time::sleep(Duration::from_millis(5)).await;
    }

    // Request seek to 60_000ms and inject stale pre-seek chunks BEFORE Seeked arrives.
    controller.seek_ms(60_000).unwrap();
    assert_eq!(controller.states().playback, PlaybackState::Seeking);

    dec.event_tx
        .send(DecoderEvent::Chunk(DecodedChunk {
            samples_f32_interleaved: vec![-9.0; 16],
            channels: 2,
            sample_rate: 48_000,
            position_ms: 100,
        }))
        .await
        .unwrap();
    dec.event_tx
        .send(DecoderEvent::Chunk(DecodedChunk {
            samples_f32_interleaved: vec![-8.0; 16],
            channels: 2,
            sample_rate: 48_000,
            position_ms: 200,
        }))
        .await
        .unwrap();

    let cmd = tokio::time::timeout(Duration::from_secs(1), dec.cmd_rx.recv())
        .await
        .expect("decoder receives seek command")
        .unwrap();
    let DecoderCommand::Seek { target_ms, seq } = cmd else {
        panic!("expected DecoderCommand::Seek, got {cmd:?}");
    };
    assert_eq!(target_ms, 60_000);

    // Confirm stale chunks did not bleed into output or flip state away from Seeking.
    tokio::time::sleep(Duration::from_millis(30)).await;
    assert_eq!(controller.states().playback, PlaybackState::Seeking);
    assert!(output.snapshot_samples().is_empty());
    assert_eq!(controller.clock_anchor().position_ms, 60_000);

    // Emit matching Seeked and a fresh post-seek chunk.
    dec.event_tx
        .send(DecoderEvent::Seeked {
            position_ms: 60_000,
            seq,
        })
        .await
        .unwrap();
    dec.event_tx
        .send(DecoderEvent::Chunk(DecodedChunk {
            samples_f32_interleaved: vec![0.25; 16],
            channels: 2,
            sample_rate: 48_000,
            position_ms: 60_000,
        }))
        .await
        .unwrap();

    let deadline = tokio::time::Instant::now() + Duration::from_secs(1);
    while controller.states().playback != PlaybackState::Playing {
        assert!(
            tokio::time::Instant::now() < deadline,
            "did not resume Playing after seek"
        );
        tokio::time::sleep(Duration::from_millis(5)).await;
    }

    assert_eq!(output.snapshot_samples(), vec![0.25; 16]);
    assert_eq!(controller.clock_anchor().position_ms, 60_000);

    // Verify observed state ordering contains Seeking immediately before Playing.
    let mut observed = Vec::new();
    while let Ok(s) = state_rx.try_recv() {
        observed.push(s.playback);
    }
    let seek_idx = observed
        .iter()
        .position(|&s| s == PlaybackState::Seeking)
        .expect("Seeking state emitted");
    assert_eq!(observed.get(seek_idx + 1), Some(&PlaybackState::Playing));
}

#[tokio::test]
async fn seek_during_eos_drain_aborts_eos_and_resumes_playback() {
    let output = Arc::new(MockOutput::new(48_000, 2, Duration::from_millis(10)));
    let resolver = Arc::new(MockResolver);
    let (launcher, mut dec_rx) = ControlledLauncher::new();
    let controller = M0PlaybackController::with_components(
        resolver,
        output.clone(),
        Arc::new(launcher),
        AudioQuality::High,
    );

    controller.play_bvid("BV1EOSTEST".into()).unwrap();
    let mut dec = tokio::time::timeout(Duration::from_secs(1), dec_rx.recv())
        .await
        .expect("decoder launched")
        .unwrap();

    // Push audio that MockOutput never auto-drains, then emit EndOfStream.
    dec.event_tx
        .send(DecoderEvent::Chunk(DecodedChunk {
            samples_f32_interleaved: vec![0.5; 32],
            channels: 2,
            sample_rate: 48_000,
            position_ms: 1000,
        }))
        .await
        .unwrap();

    let deadline = tokio::time::Instant::now() + Duration::from_secs(1);
    while controller.states().playback != PlaybackState::Playing {
        assert!(tokio::time::Instant::now() < deadline);
        tokio::time::sleep(Duration::from_millis(5)).await;
    }

    dec.event_tx.send(DecoderEvent::EndOfStream).await.unwrap();
    tokio::time::sleep(Duration::from_millis(40)).await;
    assert_eq!(controller.states().playback, PlaybackState::Playing);
    assert!(output.buffered_samples() > 0);

    // Seek backward during EOS drain; decoder must receive Seek and track must NOT become Idle.
    controller.seek_ms(15_000).unwrap();
    let cmd = tokio::time::timeout(Duration::from_secs(1), dec.cmd_rx.recv())
        .await
        .expect("EOS drain must abort and forward seek")
        .unwrap();
    let DecoderCommand::Seek { target_ms, seq } = cmd else {
        panic!("expected DecoderCommand::Seek, got {cmd:?}");
    };
    assert_eq!(target_ms, 15_000);

    dec.event_tx
        .send(DecoderEvent::Seeked {
            position_ms: 15_000,
            seq,
        })
        .await
        .unwrap();
    dec.event_tx
        .send(DecoderEvent::Chunk(DecodedChunk {
            samples_f32_interleaved: vec![0.75; 16],
            channels: 2,
            sample_rate: 48_000,
            position_ms: 15_000,
        }))
        .await
        .unwrap();

    let deadline = tokio::time::Instant::now() + Duration::from_secs(1);
    while controller.states().playback != PlaybackState::Playing {
        assert!(tokio::time::Instant::now() < deadline);
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    assert_eq!(output.snapshot_samples(), vec![0.75; 16]);
    assert_eq!(controller.clock_anchor().position_ms, 15_000);
}

#[tokio::test]
async fn realtime_denied_is_non_fatal_and_stale_stream_error_does_not_rebuild_newer_stream() {
    assert!(!is_fatal_stream_error(CpalErrorKind::RealtimeDenied));
    assert!(!is_fatal_stream_error(CpalErrorKind::DeviceChanged));
    assert!(!is_fatal_stream_error(CpalErrorKind::Xrun));
    assert!(is_fatal_stream_error(CpalErrorKind::DeviceNotAvailable));
    assert!(is_fatal_stream_error(CpalErrorKind::StreamInvalidated));

    let coord = Arc::new(RecoveryCoordinator::new());
    let gen1 = coord.begin_stream();
    assert!(coord.report_stream_error(gen1));

    // Rebuilding stream gen2 clears gen1's failure; stale gen1 callbacks or dangling
    // Notify permits must never tear down healthy gen2.
    let gen2 = coord.begin_stream();
    assert!(!coord.report_stream_error(gen1));
    assert_eq!(coord.take_pending_failure(), None);

    // Waiter must ignore the dangling permit left by gen1 and only wake on gen2.
    let cancel = CancellationToken::new();
    let coord_wait = coord.clone();
    let cancel_wait = cancel.clone();
    let waiter = tokio::spawn(async move { coord_wait.wait_for_failure(&cancel_wait).await });

    tokio::time::sleep(Duration::from_millis(30)).await;
    assert!(
        !waiter.is_finished(),
        "dangling gen1 permit must not wake gen2 waiter"
    );

    assert!(coord.report_stream_error(gen2));
    let woke = tokio::time::timeout(Duration::from_millis(500), waiter)
        .await
        .expect("gen2 failure must wake waiter")
        .unwrap();
    assert_eq!(woke, Some(gen2));
}

#[test]
fn pause_and_clear_on_empty_buffer_settles_gain_ramp_to_zero() {
    let sample_rate = 48_000;
    let ramp_frames = (sample_rate * GAIN_RAMP_DURATION_MS / 1000) as usize; // 720
    let rb = HeapRb::<f32>::new(4096);
    let (mut prod, mut cons) = rb.split();
    let shared = Arc::new(SharedAudioState::new(4096, 0.8));
    let mut ramp = GainRamp::new(sample_rate, 1.0);

    // Pause on an empty buffer (simulating underrun or immediately after clear()).
    shared.set_playing(false);
    let mut out = vec![1.0_f32; (ramp_frames + 240) * 2];
    render_from_ringbuf(&mut out, 2, &mut cons, &shared, &mut ramp);
    assert!(out.iter().all(|&s| s == 0.0));
    assert!(
        ramp.current().abs() < 1e-6,
        "gain ramp stalled at {} instead of settling to 0.0",
        ramp.current()
    );

    // Resume with new samples: gain must smoothly fade in from 0.0 rather than clicking at 1.0.
    prod.push_slice(&[1.0_f32; 16]);
    shared.set_playing(true);
    let mut resumed = vec![0.0_f32; 16];
    render_from_ringbuf(&mut resumed, 2, &mut cons, &shared, &mut ramp);
    let first_step = 0.8 / ramp_frames as f32;
    assert!(
        resumed[0] > 0.0 && resumed[0] <= first_step + 1e-5,
        "expected smooth fade-in from 0.0, got first sample {}",
        resumed[0]
    );
}

struct LocalRangeResolver {
    url: String,
    duration_secs: u64,
}

#[async_trait]
impl TrackResolver for LocalRangeResolver {
    async fn resolve(&self, bvid: &str, quality: AudioQuality) -> Result<ResolvedTrackSource> {
        Ok(ResolvedTrackSource {
            track: Track {
                id: TrackId::new(bvid, "12345"),
                title: format!("Local {bvid}"),
                artist: Artist {
                    id: None,
                    name: "Tester".into(),
                },
                duration_secs: self.duration_secs,
                cover_url: String::new(),
                page_count: 1,
                part_title: None,
            },
            stream: ResolvedStream {
                url: self.url.clone(),
                backup_urls: Vec::new(),
                mime_type: "audio/mp4".into(),
                is_dash: true,
                quality,
                quality_code: 30280,
                size_bytes: Some(AAC_FRAG_M4S.len() as u64),
                headers: BiliHeaders {
                    user_agent: "BiliBeats-Test/0.1".to_string(),
                    referer: "https://www.bilibili.com/".to_string(),
                    accept_language: "zh-CN".to_string(),
                    cookie: None,
                },
            },
        })
    }
}

async fn spawn_local_range_server(payload: &'static [u8]) -> (String, tokio::task::JoinHandle<()>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let handle = tokio::spawn(async move {
        loop {
            let Ok((stream, _)) = listener.accept().await else {
                break;
            };
            tokio::spawn(async move {
                let _ = serve_range_conn(stream, payload).await;
            });
        }
    });
    (format!("http://{addr}/audio.m4s"), handle)
}

async fn serve_range_conn(mut stream: TcpStream, payload: &[u8]) -> std::io::Result<()> {
    let mut buf = Vec::with_capacity(1024);
    let mut tmp = [0u8; 512];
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
    let req = String::from_utf8_lossy(&buf);
    let total = payload.len();
    let range = req.lines().find_map(|line| {
        let (k, v) = line.split_once(':')?;
        k.eq_ignore_ascii_case("range").then(|| v.trim())
    });

    if let Some(spec) = range.and_then(|r| r.strip_prefix("bytes=")) {
        let (start_s, end_s) = spec.split_once('-').unwrap_or(("0", ""));
        let start = start_s.parse::<usize>().unwrap_or(0).min(total);
        let end = if end_s.is_empty() {
            total.saturating_sub(1)
        } else {
            end_s
                .parse::<usize>()
                .unwrap_or(total.saturating_sub(1))
                .min(total.saturating_sub(1))
        };
        if start >= total || start > end {
            let resp = format!(
                "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */{total}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            );
            stream.write_all(resp.as_bytes()).await?;
            return Ok(());
        }
        let body = &payload[start..=end];
        let hdr = format!(
            "HTTP/1.1 206 Partial Content\r\nContent-Type: audio/mp4\r\nAccept-Ranges: bytes\r\nContent-Range: bytes {start}-{end}/{total}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            body.len()
        );
        stream.write_all(hdr.as_bytes()).await?;
        stream.write_all(body).await?;
    } else {
        let hdr = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: audio/mp4\r\nAccept-Ranges: bytes\r\nContent-Length: {total}\r\nConnection: close\r\n\r\n"
        );
        stream.write_all(hdr.as_bytes()).await?;
        stream.write_all(payload).await?;
    }
    Ok(())
}

#[tokio::test]
async fn real_decoder_rapid_back_to_back_seeks_converge_to_playing() {
    let (url, server) = spawn_local_range_server(AAC_FRAG_M4S).await;
    let output = Arc::new(MockOutput::new(48_000, 2, Duration::from_millis(10)));
    let resolver = Arc::new(LocalRangeResolver {
        url,
        duration_secs: 0,
    });
    let controller = M0PlaybackController::with_components(
        resolver,
        output.clone(),
        Arc::new(SymphoniaDecoderLauncher),
        AudioQuality::High,
    );

    controller.play_bvid("BV1REALRAPID".into()).unwrap();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while controller.states().playback != PlaybackState::Playing {
        assert!(
            tokio::time::Instant::now() < deadline,
            "real decoder did not reach initial Playing (state={:?})",
            controller.states()
        );
        tokio::time::sleep(Duration::from_millis(10)).await;
    }

    // Issue rapid back-to-back seeks so earlier `Seeked` events can be coalesced/dropped
    // by `send_or_abort`; sequence-matched `Seeked { seq }` must still unblock Playing.
    for target in [400_u64, 900, 200, 700, 100, 800, 300, 250] {
        controller.seek_ms(target).unwrap();
    }

    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while controller.states().playback != PlaybackState::Playing {
        assert!(
            tokio::time::Instant::now() < deadline,
            "real decoder wedged after rapid seeks (state={:?}, err={:?})",
            controller.states(),
            controller.last_error()
        );
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    assert!(
        output.buffered_samples() > 0,
        "expected post-seek decoded audio in output buffer"
    );

    controller.stop_playback().unwrap();
    server.abort();
}

#[tokio::test]
async fn real_decoder_past_eos_seek_with_overestimated_duration_transitions_to_idle() {
    let (url, server) = spawn_local_range_server(AAC_FRAG_M4S).await;
    let output = Arc::new(MockOutput::new(48_000, 2, Duration::from_millis(10)));
    // Deliberately overestimate duration_secs so seek_ms(60_000) bypasses target >= dur
    // clamping and forces symphonia format.seek() to return SeekError/UnexpectedEof.
    let resolver = Arc::new(LocalRangeResolver {
        url,
        duration_secs: 120,
    });
    let controller = M0PlaybackController::with_components(
        resolver,
        output.clone(),
        Arc::new(SymphoniaDecoderLauncher),
        AudioQuality::High,
    );

    controller.play_bvid("BV1REALPASTEOF".into()).unwrap();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while controller.states().playback != PlaybackState::Playing {
        assert!(
            tokio::time::Instant::now() < deadline,
            "real decoder did not reach Playing (state={:?})",
            controller.states()
        );
        tokio::time::sleep(Duration::from_millis(10)).await;
    }

    controller.seek_ms(60_000).unwrap();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while controller.states().playback != PlaybackState::Idle {
        assert!(
            tokio::time::Instant::now() < deadline,
            "past-EOS seek wedged instead of transitioning to Idle (state={:?}, err={:?}, buffered={})",
            controller.states(),
            controller.last_error(),
            output.buffered_samples()
        );
        tokio::time::sleep(Duration::from_millis(10)).await;
    }

    server.abort();
}

struct FailingResolver {
    error_kind: u8,
}

#[async_trait]
impl TrackResolver for FailingResolver {
    async fn resolve(&self, _bvid: &str, _quality: AudioQuality) -> Result<ResolvedTrackSource> {
        match self.error_kind {
            0 => Err(BiliError::UnsupportedLegacyFormat("legacy flv".into())),
            _ => Err(BiliError::Network("connection refused".into())),
        }
    }
}

#[tokio::test]
async fn non_network_resolve_error_does_not_mark_network_exhausted() {
    let output = Arc::new(MockOutput::new(48_000, 2, Duration::from_millis(10)));
    let controller = M0PlaybackController::with_components(
        Arc::new(FailingResolver { error_kind: 0 }),
        output.clone(),
        Arc::new(BurstDecoderLauncher::new()),
        AudioQuality::High,
    );
    controller.play_bvid("BV1NONNET".into()).unwrap();

    let deadline = tokio::time::Instant::now() + Duration::from_secs(1);
    while controller.states().playback != PlaybackState::Failed {
        assert!(tokio::time::Instant::now() < deadline);
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    assert_eq!(controller.states().network, NetworkState::Disconnected);

    let net_controller = M0PlaybackController::with_components(
        Arc::new(FailingResolver { error_kind: 1 }),
        output,
        Arc::new(BurstDecoderLauncher::new()),
        AudioQuality::High,
    );
    net_controller.play_bvid("BV1NETERR".into()).unwrap();

    let deadline = tokio::time::Instant::now() + Duration::from_secs(1);
    while net_controller.states().playback != PlaybackState::Failed {
        assert!(tokio::time::Instant::now() < deadline);
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    assert_eq!(net_controller.states().network, NetworkState::Exhausted);
}

#[test]
fn recovery_coordinator_atomically_handles_initial_trigger_and_generation_swap() {
    let coord = RecoveryCoordinator::new();
    assert!(coord.trigger_active_recovery());
    assert_eq!(coord.active_gen(), 1);
    assert_eq!(coord.take_pending_failure(), Some(1));
    assert_eq!(coord.take_pending_failure(), None);

    // Concurrent begin_stream + trigger_active_recovery must never lose the active failure
    // or corrupt packed generation bits.
    let shared = Arc::new(RecoveryCoordinator::new());
    let g1 = shared.begin_stream();
    assert_eq!(g1, 1);
    assert!(shared.trigger_active_recovery());
    assert!(!shared.trigger_active_recovery());
    let g2 = shared.begin_stream();
    assert_eq!(g2, 2);
    assert_eq!(shared.take_pending_failure(), None);
    assert!(!shared.report_stream_error(g1));
    assert!(shared.report_stream_error(g2));
    assert_eq!(shared.take_pending_failure(), Some(g2));
}

#[tokio::test]
async fn play_while_device_unavailable_triggers_recovery_and_emits_outcome() {
    use bilibeats_engine::controller::TrackOutcome;

    let output = Arc::new(MockOutput::new(48_000, 2, Duration::from_millis(15)));
    output
        .device_tx
        .send_replace(OutputDeviceState::Unavailable);

    let controller = M0PlaybackController::with_components(
        Arc::new(FailingResolver { error_kind: 0 }),
        output.clone(),
        Arc::new(BurstDecoderLauncher::new()),
        AudioQuality::High,
    );

    let mut outcomes = controller.subscribe_outcomes();
    let started_gen = controller
        .play_track_id("BV1RECOVER".into(), Some("999".into()), Some(120_000))
        .unwrap();

    let deadline = tokio::time::Instant::now() + Duration::from_secs(1);
    while *output.device_tx.borrow() != OutputDeviceState::Ready {
        assert!(
            tokio::time::Instant::now() < deadline,
            "expected play_track_id while Unavailable to trigger output recovery, got {:?}",
            *output.device_tx.borrow()
        );
        tokio::time::sleep(Duration::from_millis(5)).await;
    }

    let outcome = tokio::time::timeout(Duration::from_secs(1), outcomes.recv())
        .await
        .expect("outcome event")
        .unwrap();
    assert!(matches!(
        outcome,
        TrackOutcome::Failed { generation, .. } if generation == started_gen
    ));
}
