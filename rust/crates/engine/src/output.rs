//! Lock-free SPSC `cpal` audio output with 15ms linear gain ramping and
//! automatic device recovery.

use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use bilibeats_core::error::{BiliError, Result};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{ErrorKind as CpalErrorKind, SampleFormat, Stream, StreamConfig};
use ringbuf::traits::{Consumer, Observer, Producer, Split};
use ringbuf::{HeapCons, HeapProd, HeapRb};
use tokio::runtime::Handle;
use tokio::sync::{Notify, watch};
use tokio_util::sync::CancellationToken;

use crate::state::OutputDeviceState;

/// Target lock-free ring buffer duration (~250ms stereo).
pub const RING_BUFFER_DURATION_MS: u32 = 250;
/// Duration of smooth linear gain ramp for pause/resume/volume transitions.
pub const GAIN_RAMP_DURATION_MS: u32 = 15;

const RECOVERY_RETRY_DELAYS: &[Duration] = &[
    Duration::from_millis(200),
    Duration::from_millis(500),
    Duration::from_millis(1000),
    Duration::from_millis(2000),
];
const FALLBACK_SAMPLE_RATE: u32 = 48_000;
const FALLBACK_CHANNELS: u16 = 2;

/// Compute ring buffer capacity in interleaved `f32` samples for ~250ms of audio.
pub fn ring_buffer_capacity_samples(sample_rate: u32, channels: u16) -> usize {
    let frames = ((sample_rate as u64 * RING_BUFFER_DURATION_MS as u64) / 1000).max(1) as usize;
    frames.saturating_mul(channels.max(1) as usize)
}

/// Output PCM format accepted by an [`AudioOutput`].
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct AudioFormat {
    pub sample_rate: u32,
    pub channels: u16,
}

/// Abstraction over real-time audio output sinks so controllers and tests can
/// share the same interface.
pub trait AudioOutput: Send + Sync {
    fn format(&self) -> AudioFormat;
    /// Push interleaved `f32` PCM samples matching `self.format()`.
    /// Returns the number of samples accepted without blocking.
    fn push_samples(&self, samples: &[f32]) -> usize;
    /// Number of samples currently buffered awaiting playback.
    fn buffered_samples(&self) -> usize;
    /// Total capacity of the buffer in interleaved `f32` samples.
    fn capacity_samples(&self) -> usize;
    /// Discard all buffered stale samples without dropping samples pushed after this call.
    fn clear(&self);
    /// Set target linear gain in `[0.0, 1.0]` (smoothed with a 15ms linear ramp).
    fn set_volume(&self, volume: f32);
    fn volume(&self) -> f32;
    /// Toggle playback (fading smoothly to/from silence over 15ms).
    fn set_playing(&self, playing: bool);
    fn is_playing(&self) -> bool;
    /// Total audio frames actually rendered (non-paused, non-skipped).
    fn frames_played(&self) -> u64;
    /// Subscribe to output device state changes.
    fn subscribe_device_state(&self) -> watch::Receiver<OutputDeviceState>;
    /// Trigger an asynchronous stream rebuild / device recovery attempt.
    fn trigger_recovery(&self, reason: String);
}

/// Deterministic per-frame linear gain ramp used inside the real-time audio callback.
#[derive(Clone, Debug)]
pub struct GainRamp {
    current: f32,
    target: f32,
    ramp_frames: usize,
    step_per_frame: f32,
}

impl GainRamp {
    pub fn new(sample_rate: u32, initial_gain: f32) -> Self {
        let clamped = clamp_gain(initial_gain);
        let ramp_frames =
            ((sample_rate as u64 * GAIN_RAMP_DURATION_MS as u64) / 1000).max(1) as usize;
        Self {
            current: clamped,
            target: clamped,
            ramp_frames,
            step_per_frame: 0.0,
        }
    }

    pub fn current(&self) -> f32 {
        self.current
    }

    pub fn target(&self) -> f32 {
        self.target
    }

    pub fn set_target(&mut self, target: f32) {
        let clamped = clamp_gain(target);
        if (clamped - self.target).abs() <= f32::EPSILON {
            return;
        }
        self.target = clamped;
        self.step_per_frame = (clamped - self.current) / self.ramp_frames.max(1) as f32;
    }

    #[inline]
    pub fn next_frame_gain(&mut self) -> f32 {
        if self.step_per_frame == 0.0 {
            return self.current;
        }
        let remaining = self.target - self.current;
        if remaining.abs() <= self.step_per_frame.abs() + 1e-6 {
            self.current = self.target;
            self.step_per_frame = 0.0;
        } else {
            self.current += self.step_per_frame;
        }
        self.current
    }

    /// Estimate the maximum frames needed to finish the current ramp to `0.0`.
    pub fn frames_until_zero(&self) -> usize {
        if self.current <= 0.0 {
            return 0;
        }
        if self.step_per_frame >= 0.0 {
            return self.ramp_frames;
        }
        ((self.current / (-self.step_per_frame)).ceil() as usize).max(1)
    }

    /// Apply smooth per-frame linear gain across interleaved PCM samples.
    pub fn apply_interleaved(&mut self, samples: &mut [f32], channels: usize) {
        let ch = channels.max(1);
        for frame in samples.chunks_mut(ch) {
            let g = self.next_frame_gain();
            for sample in frame {
                *sample *= g;
            }
        }
    }
}

/// Strictly atomic state shared between the control side and the real-time audio callback.
///
/// Contains zero mutexes and is never allocated inside the audio callback.
pub struct SharedAudioState {
    modulus: usize,
    target_volume_bits: AtomicU32,
    playing: AtomicBool,
    /// Encoded as `write_index + 1` (0 means no pending clear).
    skip_until_write_idx: AtomicUsize,
    frames_played: AtomicU64,
}

impl SharedAudioState {
    pub fn new(capacity: usize, initial_volume: f32) -> Self {
        let cap = capacity.max(1);
        Self {
            modulus: cap.saturating_mul(2),
            target_volume_bits: AtomicU32::new(clamp_gain(initial_volume).to_bits()),
            playing: AtomicBool::new(false),
            skip_until_write_idx: AtomicUsize::new(0),
            frames_played: AtomicU64::new(0),
        }
    }

    pub fn set_volume(&self, volume: f32) {
        self.target_volume_bits
            .store(clamp_gain(volume).to_bits(), Ordering::Release);
    }

    pub fn volume(&self) -> f32 {
        f32::from_bits(self.target_volume_bits.load(Ordering::Acquire))
    }

    pub fn set_playing(&self, playing: bool) {
        self.playing.store(playing, Ordering::Release);
    }

    pub fn is_playing(&self) -> bool {
        self.playing.load(Ordering::Acquire)
    }

    /// Record the producer's current write index so the consumer callback skips
    /// all samples written before this point while preserving newer samples.
    pub fn mark_clear(&self, write_index: usize) {
        self.skip_until_write_idx
            .store(write_index.saturating_add(1), Ordering::Release);
    }

    #[inline]
    pub fn take_skip_target(&self) -> Option<usize> {
        let encoded = self.skip_until_write_idx.swap(0, Ordering::AcqRel);
        encoded.checked_sub(1)
    }

    #[inline]
    pub fn add_frames_played(&self, frames: u64) {
        if frames > 0 {
            self.frames_played.fetch_add(frames, Ordering::Release);
        }
    }

    pub fn frames_played(&self) -> u64 {
        self.frames_played.load(Ordering::Acquire)
    }
}

/// Real-time-safe audio callback body.
///
/// Guarantees: zero network I/O, zero disk I/O, zero blocking locks, zero heap allocations.
pub fn render_from_ringbuf(
    out: &mut [f32],
    channels: usize,
    cons: &mut HeapCons<f32>,
    shared: &SharedAudioState,
    ramp: &mut GainRamp,
) {
    let ch = channels.max(1);

    // 1. Wait-free skip of any stale samples marked by clear().
    if let Some(target_write) = shared.take_skip_target() {
        let read = cons.read_index();
        let occupied = cons.occupied_len();
        let to_skip = (target_write + shared.modulus - read) % shared.modulus;
        if to_skip <= occupied {
            cons.skip(to_skip);
        }
    }

    let playing = shared.is_playing();
    let target_gain = if playing { shared.volume() } else { 0.0 };
    ramp.set_target(target_gain);

    // 2. When paused and already silent, leave buffered samples untouched.
    if !playing && ramp.current() <= 0.0 {
        out.fill(0.0);
        return;
    }

    // 3. When fading out to pause, only pop up to the frame where gain reaches 0.
    let max_samples = if !playing {
        let max_fade_samples = ramp.frames_until_zero().saturating_mul(ch);
        let aligned = (max_fade_samples / ch).saturating_mul(ch);
        out.len().min(aligned)
    } else {
        (out.len() / ch).saturating_mul(ch)
    };

    if max_samples == 0 {
        out.fill(0.0);
        return;
    }

    let popped = cons.pop_slice(&mut out[..max_samples]);
    let aligned_popped = (popped / ch) * ch;
    if popped > aligned_popped {
        // Zero any trailing partial frame rather than emitting unbalanced channels.
        out[aligned_popped..popped].fill(0.0);
    }
    if popped < out.len() {
        out[popped..].fill(0.0);
    }
    if aligned_popped > 0 {
        ramp.apply_interleaved(&mut out[..aligned_popped], ch);
        shared.add_frames_played((aligned_popped / ch) as u64);
    }
}

struct ProducerSlot {
    prod: HeapProd<f32>,
    shared: Arc<SharedAudioState>,
    format: AudioFormat,
}

/// Lock-free `cpal` audio output backed by `ringbuf::HeapRb<f32>` with automatic
/// device recovery on stream errors.
pub struct CpalOutput {
    /// Control-side only; never locked by the real-time audio callback.
    producer: Arc<Mutex<ProducerSlot>>,
    /// Control-side only; keeps the active `cpal::Stream` alive.
    active_stream: Arc<Mutex<Option<Stream>>>,
    /// Mirrors the latest control-side volume/playing/frames across stream rebuilds.
    volume_bits: Arc<AtomicU32>,
    playing: Arc<AtomicBool>,
    frames_offset: Arc<AtomicU64>,
    device_tx: watch::Sender<OutputDeviceState>,
    recovery_pending: Arc<AtomicBool>,
    recovery_notify: Arc<Notify>,
    cancel: CancellationToken,
}

impl CpalOutput {
    /// Open the default host output device using the current Tokio runtime handle.
    pub fn open() -> Result<Self> {
        let handle = Handle::try_current().map_err(|_| {
            BiliError::Internal("CpalOutput::open requires an active Tokio runtime".into())
        })?;
        Self::open_with_handle(handle)
    }

    /// Open the default host output device and spawn its recovery watcher on `runtime`.
    ///
    /// If no output device is currently available, the output still constructs cleanly
    /// in [`OutputDeviceState::Unavailable`] so callers can degrade gracefully or retry.
    pub fn open_with_handle(runtime: Handle) -> Result<Self> {
        let cancel = CancellationToken::new();
        let volume_bits = Arc::new(AtomicU32::new(1.0_f32.to_bits()));
        let playing = Arc::new(AtomicBool::new(false));
        let frames_offset = Arc::new(AtomicU64::new(0));
        let recovery_pending = Arc::new(AtomicBool::new(false));
        let recovery_notify = Arc::new(Notify::new());
        let (device_tx, _) = watch::channel(OutputDeviceState::Uninitialized);

        let initial_fmt = AudioFormat {
            sample_rate: FALLBACK_SAMPLE_RATE,
            channels: FALLBACK_CHANNELS,
        };
        let initial_cap =
            ring_buffer_capacity_samples(initial_fmt.sample_rate, initial_fmt.channels);
        let initial_rb = HeapRb::<f32>::new(initial_cap);
        let (initial_prod, _unused_cons) = initial_rb.split();
        let initial_shared = Arc::new(SharedAudioState::new(initial_cap, 1.0));

        let producer = Arc::new(Mutex::new(ProducerSlot {
            prod: initial_prod,
            shared: initial_shared,
            format: initial_fmt,
        }));
        let active_stream = Arc::new(Mutex::new(None));

        let output = Self {
            producer: producer.clone(),
            active_stream: active_stream.clone(),
            volume_bits: volume_bits.clone(),
            playing: playing.clone(),
            frames_offset: frames_offset.clone(),
            device_tx: device_tx.clone(),
            recovery_pending: recovery_pending.clone(),
            recovery_notify: recovery_notify.clone(),
            cancel: cancel.clone(),
        };

        match try_build_default_stream(
            f32::from_bits(volume_bits.load(Ordering::Acquire)),
            playing.load(Ordering::Acquire),
            recovery_pending.clone(),
            recovery_notify.clone(),
        ) {
            Ok((stream, prod, shared, fmt)) => {
                *producer.lock().unwrap() = ProducerSlot {
                    prod,
                    shared,
                    format: fmt,
                };
                *active_stream.lock().unwrap() = Some(stream);
                device_tx.send_replace(OutputDeviceState::Ready);
            }
            Err(err) => {
                tracing::warn!(err = %err, "failed to open default audio output device");
                device_tx.send_replace(OutputDeviceState::Unavailable);
            }
        }

        runtime.spawn(run_recovery_loop(RecoveryContext {
            producer,
            active_stream,
            volume_bits,
            playing,
            frames_offset,
            device_tx,
            recovery_pending,
            recovery_notify,
            cancel,
        }));

        Ok(output)
    }
}

impl Drop for CpalOutput {
    fn drop(&mut self) {
        self.cancel.cancel();
        // Drop the stream outside the recovery loop to release the device cleanly.
        if let Ok(mut guard) = self.active_stream.lock() {
            guard.take();
        }
    }
}

impl AudioOutput for CpalOutput {
    fn format(&self) -> AudioFormat {
        self.producer.lock().unwrap().format
    }

    fn push_samples(&self, samples: &[f32]) -> usize {
        self.producer.lock().unwrap().prod.push_slice(samples)
    }

    fn buffered_samples(&self) -> usize {
        self.producer.lock().unwrap().prod.occupied_len()
    }

    fn capacity_samples(&self) -> usize {
        self.producer.lock().unwrap().prod.capacity().get()
    }

    fn clear(&self) {
        let slot = self.producer.lock().unwrap();
        let write_index = slot.prod.write_index();
        slot.shared.mark_clear(write_index);
    }

    fn set_volume(&self, volume: f32) {
        let clamped = clamp_gain(volume);
        self.volume_bits.store(clamped.to_bits(), Ordering::Release);
        self.producer.lock().unwrap().shared.set_volume(clamped);
    }

    fn volume(&self) -> f32 {
        f32::from_bits(self.volume_bits.load(Ordering::Acquire))
    }

    fn set_playing(&self, playing: bool) {
        self.playing.store(playing, Ordering::Release);
        self.producer.lock().unwrap().shared.set_playing(playing);
    }

    fn is_playing(&self) -> bool {
        self.playing.load(Ordering::Acquire)
    }

    fn frames_played(&self) -> u64 {
        let base = self.frames_offset.load(Ordering::Acquire);
        let current = self.producer.lock().unwrap().shared.frames_played();
        base.saturating_add(current)
    }

    fn subscribe_device_state(&self) -> watch::Receiver<OutputDeviceState> {
        self.device_tx.subscribe()
    }

    fn trigger_recovery(&self, reason: String) {
        tracing::warn!(reason = %reason, "audio output recovery requested");
        self.recovery_pending.store(true, Ordering::Release);
        self.recovery_notify.notify_one();
    }
}

struct RecoveryContext {
    producer: Arc<Mutex<ProducerSlot>>,
    active_stream: Arc<Mutex<Option<Stream>>>,
    volume_bits: Arc<AtomicU32>,
    playing: Arc<AtomicBool>,
    frames_offset: Arc<AtomicU64>,
    device_tx: watch::Sender<OutputDeviceState>,
    recovery_pending: Arc<AtomicBool>,
    recovery_notify: Arc<Notify>,
    cancel: CancellationToken,
}

async fn run_recovery_loop(ctx: RecoveryContext) {
    loop {
        if !ctx.recovery_pending.swap(false, Ordering::AcqRel) {
            tokio::select! {
                biased;
                _ = ctx.cancel.cancelled() => return,
                _ = ctx.recovery_notify.notified() => {
                    ctx.recovery_pending.store(false, Ordering::Release);
                }
            }
        }
        if ctx.cancel.is_cancelled() {
            return;
        }

        ctx.device_tx.send_replace(OutputDeviceState::Recovering);

        // Release the broken stream handle before reopening the default device.
        {
            let mut stream_guard = ctx.active_stream.lock().unwrap();
            stream_guard.take();
        }

        let mut recovered = false;
        for attempt in 0..=RECOVERY_RETRY_DELAYS.len() {
            if ctx.cancel.is_cancelled() {
                return;
            }
            let vol = f32::from_bits(ctx.volume_bits.load(Ordering::Acquire));
            let is_playing = ctx.playing.load(Ordering::Acquire);
            let pending_flag = ctx.recovery_pending.clone();
            let notify = ctx.recovery_notify.clone();

            let build_res = tokio::task::spawn_blocking(move || {
                try_build_default_stream(vol, is_playing, pending_flag, notify)
            })
            .await;

            match build_res {
                Ok(Ok((stream, prod, shared, fmt))) => {
                    {
                        let mut slot = ctx.producer.lock().unwrap();
                        let carried = slot.shared.frames_played();
                        ctx.frames_offset.fetch_add(carried, Ordering::AcqRel);
                        // Re-apply latest volume/playing in case they changed during rebuild.
                        shared.set_volume(f32::from_bits(ctx.volume_bits.load(Ordering::Acquire)));
                        shared.set_playing(ctx.playing.load(Ordering::Acquire));
                        *slot = ProducerSlot {
                            prod,
                            shared,
                            format: fmt,
                        };
                    }
                    *ctx.active_stream.lock().unwrap() = Some(stream);
                    ctx.device_tx.send_replace(OutputDeviceState::Ready);
                    recovered = true;
                    break;
                }
                Ok(Err(err)) => {
                    tracing::warn!(attempt, err = %err, "audio device recovery attempt failed");
                }
                Err(join_err) => {
                    tracing::warn!(attempt, err = %join_err, "audio device recovery task panicked");
                }
            }

            if let Some(&delay) = RECOVERY_RETRY_DELAYS.get(attempt) {
                tokio::select! {
                    biased;
                    _ = ctx.cancel.cancelled() => return,
                    _ = tokio::time::sleep(delay) => {}
                }
            }
        }

        if !recovered {
            ctx.device_tx.send_replace(OutputDeviceState::Unavailable);
        }
        // Clear any error triggered by the stream we just replaced.
        let _ = ctx.recovery_pending.swap(false, Ordering::AcqRel);
    }
}

fn try_build_default_stream(
    initial_volume: f32,
    initial_playing: bool,
    outer_recovery_pending: Arc<AtomicBool>,
    outer_recovery_notify: Arc<Notify>,
) -> Result<(Stream, HeapProd<f32>, Arc<SharedAudioState>, AudioFormat)> {
    let host = cpal::default_host();
    let device = host
        .default_output_device()
        .ok_or_else(|| BiliError::Playback("no default audio output device found".into()))?;

    let supported = device
        .default_output_config()
        .map_err(|err| BiliError::Playback(format!("failed to query output config: {err}")))?;

    let sample_rate = supported.sample_rate();
    let channels = supported.channels();
    if supported.sample_format() != SampleFormat::F32 {
        tracing::debug!(
            default_format = ?supported.sample_format(),
            "requesting f32 output stream conversion via backend"
        );
    }

    let config: StreamConfig = supported.into();
    let fmt = AudioFormat {
        sample_rate,
        channels,
    };
    let capacity = ring_buffer_capacity_samples(sample_rate, channels);
    let rb = HeapRb::<f32>::new(capacity);
    let (prod, mut cons) = rb.split();

    let shared = Arc::new(SharedAudioState::new(capacity, initial_volume));
    shared.set_playing(initial_playing);
    let shared_for_cb = shared.clone();
    let mut ramp = GainRamp::new(
        sample_rate,
        if initial_playing { initial_volume } else { 0.0 },
    );
    let ch_usize = channels.max(1) as usize;

    let err_flag = outer_recovery_pending;
    let err_notify = outer_recovery_notify;

    let stream = device
        .build_output_stream(
            config,
            move |data: &mut [f32], _: &cpal::OutputCallbackInfo| {
                render_from_ringbuf(data, ch_usize, &mut cons, &shared_for_cb, &mut ramp);
            },
            move |err| match err.kind() {
                CpalErrorKind::DeviceChanged => {
                    tracing::info!(err = %err, "audio output route changed automatically");
                }
                CpalErrorKind::Xrun => {
                    tracing::debug!(err = %err, "audio output xrun");
                }
                _ => {
                    tracing::warn!(err = %err, "audio output stream error; scheduling recovery");
                    err_flag.store(true, Ordering::Release);
                    err_notify.notify_one();
                }
            },
            None,
        )
        .map_err(|err| BiliError::Playback(format!("failed to build f32 output stream: {err}")))?;

    stream.play().map_err(|err| {
        BiliError::Playback(format!("failed to start audio output stream: {err}"))
    })?;

    Ok((stream, prod, shared, fmt))
}

#[inline]
fn clamp_gain(value: f32) -> f32 {
    if value.is_nan() {
        0.0
    } else {
        value.clamp(0.0, 1.0)
    }
}
