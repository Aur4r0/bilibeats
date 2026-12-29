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
    ResolvedTrackSource, TrackResolver,
};
use bilibeats_engine::decoder::{DecodedChunk, DecoderConfig, DecoderEvent};
use bilibeats_engine::output::{
    AudioFormat, AudioOutput, CpalOutput, GAIN_RAMP_DURATION_MS, GainRamp, RING_BUFFER_DURATION_MS,
    SharedAudioState, render_from_ringbuf, ring_buffer_capacity_samples,
};
use bilibeats_engine::state::{EngineStates, OutputDeviceState, PlaybackState};
use ringbuf::HeapRb;
use ringbuf::traits::{Observer, Producer, Split};
use tokio::sync::{mpsc, watch};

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
