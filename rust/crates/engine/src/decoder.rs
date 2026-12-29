//! Pure-Rust DASH/fMP4 audio decoder worker built on `symphonia` 0.6 and `rubato` 5.2.

use std::io::ErrorKind;
use std::thread::{self, JoinHandle};
use std::time::Duration;

use bilibeats_core::bili::api::validate_supported_stream;
use bilibeats_core::bili::client::{BiliHeaders, redact_sensitive};
use bilibeats_core::error::{BiliError, Result};
use rubato::audioadapter_buffers::direct::InterleavedSlice;
use rubato::{Async, FixedAsync, Indexing, PolynomialDegree, Resampler};
use symphonia::core::codecs::CodecParameters;
use symphonia::core::codecs::audio::{AudioDecoder, AudioDecoderOptions};
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::probe::Hint;
use symphonia::core::formats::{FormatOptions, FormatReader, SeekMode, SeekTo, TrackType};
use symphonia::core::io::{MediaSourceStream, MediaSourceStreamOptions};
use symphonia::core::meta::MetadataOptions;
use symphonia::core::units::{Time, TimeBase};
use tokio::runtime::Handle;
use tokio::sync::{mpsc, watch};
use tokio_util::sync::CancellationToken;

use crate::http_source::{
    DEFAULT_BLOCK_SIZE, DEFAULT_MAX_CACHE_BYTES, HttpRangeSource, HttpRangeSourceConfig,
    default_retry_delays,
};
use crate::state::NetworkState;

const COMMAND_CHANNEL_CAPACITY: usize = 16;
const EVENT_CHANNEL_CAPACITY: usize = 16;
const RESAMPLER_CHUNK_FRAMES: usize = 1024;
const MAX_CONSECUTIVE_DECODE_ERRORS: usize = 16;
const TERMINAL_ERROR_SEND_TIMEOUT: Duration = Duration::from_secs(2);

/// Interleaved `f32` PCM audio chunk emitted by the decoder worker.
#[derive(Clone, Debug, PartialEq)]
pub struct DecodedChunk {
    pub samples_f32_interleaved: Vec<f32>,
    pub channels: u16,
    pub sample_rate: u32,
    pub position_ms: u64,
}

/// Control commands sent to the decoder worker.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DecoderCommand {
    Seek { target_ms: u64, seq: u64 },
    Stop,
}

/// Events emitted by the decoder worker.
#[derive(Debug)]
pub enum DecoderEvent {
    Metadata {
        codec_name: String,
        source_sample_rate: u32,
        output_sample_rate: u32,
        channels: u16,
        duration_ms: Option<u64>,
    },
    Chunk(DecodedChunk),
    Seeked {
        position_ms: u64,
        seq: u64,
    },
    EndOfStream,
    Error(BiliError),
}

/// Configuration for [`spawn_decoder_worker`].
#[derive(Clone)]
pub struct DecoderConfig {
    pub url: String,
    pub backup_urls: Vec<String>,
    pub headers: BiliHeaders,
    pub target_sample_rate: Option<u32>,
    pub is_dash: bool,
    pub mime_type: Option<String>,
    pub duration_hint_ms: Option<u64>,
    pub cancel: CancellationToken,
    pub retry_delays: Vec<Duration>,
    pub block_size: usize,
    pub max_cache_bytes: usize,
    pub network_state_tx: Option<watch::Sender<NetworkState>>,
}

impl DecoderConfig {
    pub fn new(url: String, headers: BiliHeaders) -> Self {
        Self {
            url,
            backup_urls: Vec::new(),
            headers,
            target_sample_rate: None,
            is_dash: true,
            mime_type: None,
            duration_hint_ms: None,
            cancel: CancellationToken::new(),
            retry_delays: default_retry_delays(),
            block_size: DEFAULT_BLOCK_SIZE,
            max_cache_bytes: DEFAULT_MAX_CACHE_BYTES,
            network_state_tx: None,
        }
    }
}

/// Handle controlling a running decoder worker thread.
///
/// Cancels the worker automatically on drop so threads never leak.
pub struct DecoderHandle {
    cmd_tx: mpsc::Sender<DecoderCommand>,
    cancel: CancellationToken,
    join_handle: Option<JoinHandle<()>>,
}

impl DecoderHandle {
    /// Construct a handle backed by an externally driven command channel (for tests).
    #[doc(hidden)]
    pub fn from_channel(cmd_tx: mpsc::Sender<DecoderCommand>, cancel: CancellationToken) -> Self {
        Self {
            cmd_tx,
            cancel,
            join_handle: None,
        }
    }

    /// Request a seek to `target_ms` (clamped against known track duration).
    pub async fn seek(&self, target_ms: u64) -> Result<()> {
        self.seek_with_seq(target_ms, 0).await
    }

    /// Request a seek to `target_ms` tagged with a monotonic sequence number echoed on
    /// [`DecoderEvent::Seeked`] so superseded seeks dropped during coalescing never wedge callers.
    pub async fn seek_with_seq(&self, target_ms: u64, seq: u64) -> Result<()> {
        self.cmd_tx
            .send(DecoderCommand::Seek { target_ms, seq })
            .await
            .map_err(|_| BiliError::Playback("decoder worker is no longer running".into()))
    }

    /// Ask the decoder worker to stop cleanly.
    pub async fn stop(&self) -> Result<()> {
        self.cancel.cancel();
        let _ = self.cmd_tx.send(DecoderCommand::Stop).await;
        Ok(())
    }

    /// Cancel the worker immediately without awaiting.
    pub fn cancel(&self) {
        self.cancel.cancel();
    }

    /// Cancel and wait for the worker thread to exit without blocking the Tokio runtime.
    pub async fn join(&mut self) {
        self.cancel.cancel();
        let _ = self.cmd_tx.try_send(DecoderCommand::Stop);
        if let Some(handle) = self.join_handle.take() {
            let _ = tokio::task::spawn_blocking(move || {
                let _ = handle.join();
            })
            .await;
        }
    }
}

impl Drop for DecoderHandle {
    fn drop(&mut self) {
        self.cancel.cancel();
    }
}

/// Spawn a dedicated off-RT decoder worker thread backed by [`HttpRangeSource`],
/// `symphonia` 0.6, and optional `rubato` 5.2 sample-rate conversion.
///
/// Must be called from inside a Tokio runtime context.
pub fn spawn_decoder_worker(
    config: DecoderConfig,
) -> (DecoderHandle, mpsc::Receiver<DecoderEvent>) {
    let runtime = Handle::current();
    let cancel = config.cancel.clone();
    let (cmd_tx, cmd_rx) = mpsc::channel(COMMAND_CHANNEL_CAPACITY);
    let (event_tx, event_rx) = mpsc::channel(EVENT_CHANNEL_CAPACITY);

    let join_handle = thread::Builder::new()
        .name("bilibeats-decoder".into())
        .spawn(move || {
            run_decoder_worker(config, runtime, cmd_rx, event_tx);
        })
        .expect("failed to spawn bilibeats-decoder thread");

    let handle = DecoderHandle {
        cmd_tx,
        cancel,
        join_handle: Some(join_handle),
    };
    (handle, event_rx)
}

fn run_decoder_worker(
    config: DecoderConfig,
    runtime: Handle,
    mut cmd_rx: mpsc::Receiver<DecoderCommand>,
    event_tx: mpsc::Sender<DecoderEvent>,
) {
    let cancel = config.cancel.clone();

    // 1. Validate format policy upfront before hitting the network.
    if let Err(err) = validate_supported_stream(&config.url, config.is_dash) {
        send_terminal_error(&runtime, &event_tx, &cancel, err);
        return;
    }
    if !config.is_dash
        && config
            .mime_type
            .as_deref()
            .is_some_and(|m| m.to_ascii_lowercase().contains("flv"))
    {
        send_terminal_error(
            &runtime,
            &event_tx,
            &cancel,
            BiliError::UnsupportedLegacyFormat("legacy non-DASH FLV mime type is not supported".into()),
        );
        return;
    }

    // 2. Connect seekable HTTP Range source.
    let mut http_cfg =
        HttpRangeSourceConfig::new(config.url.clone(), config.headers.clone(), cancel.clone())
            .with_backup_urls(config.backup_urls.clone())
            .with_retry_delays(config.retry_delays.clone())
            .with_cache_limits(config.block_size, config.max_cache_bytes);
    if let Some(tx) = config.network_state_tx.clone() {
        http_cfg = http_cfg.with_network_state_tx(tx);
    }

    let mut source = match HttpRangeSource::connect_with_handle(http_cfg, runtime.clone()) {
        Ok(src) => src,
        Err(err) => {
            send_terminal_error(&runtime, &event_tx, &cancel, err);
            return;
        }
    };

    // 3. Reject payloads that sniff as FLV even when served without a `.flv` extension
    //    (including non-seekable HTTP 200 OK fallbacks).
    if !config.is_dash && looks_like_flv(&mut source) {
        send_terminal_error(
            &runtime,
            &event_tx,
            &cancel,
            BiliError::UnsupportedLegacyFormat(format!(
                "stream payload uses unsupported legacy FLV container: {}",
                redact_sensitive(url_without_query(&config.url))
            )),
        );
        return;
    }

    // 4. Probe container with symphonia.
    let mut hint = Hint::new();
    if let Some(mime) = config.mime_type.as_deref() {
        let lower = mime.to_ascii_lowercase();
        if lower.contains("mp4") || lower.contains("m4a") || lower.contains("m4s") {
            hint.mime_type("audio/mp4");
        } else if lower.contains("mpeg") || lower.contains("mp3") {
            hint.mime_type("audio/mpeg");
        } else if lower.contains("flac") && !config.is_dash {
            hint.mime_type("audio/flac");
        }
    } else if config.is_dash {
        hint.mime_type("audio/mp4");
    }

    let mss = MediaSourceStream::new(Box::new(source), MediaSourceStreamOptions::default());
    let fmt_opts = FormatOptions::default().seek_index_fill_period_ms(500);
    let mut format = match symphonia::default::get_probe().probe(
        &hint,
        mss,
        fmt_opts,
        MetadataOptions::default(),
    ) {
        Ok(reader) => reader,
        Err(err) => {
            send_terminal_error(
                &runtime,
                &event_tx,
                &cancel,
                BiliError::Playback(format!("failed to probe audio stream: {err}")),
            );
            return;
        }
    };

    let (track_id, audio_params, time_base, mut duration_ms) =
        match extract_audio_track(format.as_ref(), config.duration_hint_ms) {
            Ok(info) => info,
            Err(err) => {
                send_terminal_error(&runtime, &event_tx, &cancel, err);
                return;
            }
        };
    let trusted_duration_ms = config.duration_hint_ms.filter(|&d| d > 0);

    let codec_name = symphonia::default::get_codecs()
        .get_audio_decoder(audio_params.codec)
        .map(|entry| entry.codec.info.short_name.to_string())
        .unwrap_or_else(|| format!("{}", audio_params.codec));

    let mut decoder = match symphonia::default::get_codecs()
        .make_audio_decoder(&audio_params, &AudioDecoderOptions::default())
    {
        Ok(dec) => dec,
        Err(err) => {
            send_terminal_error(
                &runtime,
                &event_tx,
                &cancel,
                BiliError::Playback(format!("unsupported audio codec '{codec_name}': {err}")),
            );
            return;
        }
    };

    let mut source_sr = audio_params.sample_rate.unwrap_or(0);
    let mut channels = audio_params
        .channels
        .as_ref()
        .map(|c| c.count() as u16)
        .unwrap_or(0);
    let mut output_sr = config.target_sample_rate.unwrap_or(source_sr);

    let mut pending_cmd: Option<DecoderCommand> = None;
    let mut at_eos = false;

    if source_sr > 0 && channels > 0 {
        let meta = DecoderEvent::Metadata {
            codec_name: codec_name.clone(),
            source_sample_rate: source_sr,
            output_sample_rate: output_sr,
            channels,
            duration_ms,
        };
        match send_or_abort(&runtime, &event_tx, &mut cmd_rx, &cancel, meta) {
            SendOutcome::Sent => {}
            SendOutcome::Interrupted(cmd) => pending_cmd = Some(cmd),
            SendOutcome::Closed => return,
        }
    }

    let mut resampler = match build_resampler(source_sr, output_sr, channels) {
        Ok(rs) => rs,
        Err(err) => {
            send_terminal_error(&runtime, &event_tx, &cancel, err);
            return;
        }
    };
    let mut metadata_sent = source_sr > 0 && channels > 0;
    let mut current_pos_ms = 0u64;
    let mut consecutive_decode_errors = 0usize;

    loop {
        if cancel.is_cancelled() {
            return;
        }

        let cmd = pending_cmd.take().or_else(|| cmd_rx.try_recv().ok());
        if let Some(cmd) = cmd {
            match cmd {
                DecoderCommand::Stop => return,
                DecoderCommand::Seek { target_ms, seq } => {
                    at_eos = false;
                    consecutive_decode_errors = 0;
                    if let Err(err) = handle_seek(
                        target_ms,
                        seq,
                        trusted_duration_ms,
                        track_id,
                        time_base,
                        format.as_mut(),
                        decoder.as_mut(),
                        resampler.as_mut(),
                        &mut current_pos_ms,
                        &mut at_eos,
                        &runtime,
                        &event_tx,
                        &mut cmd_rx,
                        &cancel,
                        &mut pending_cmd,
                    ) {
                        send_terminal_error(&runtime, &event_tx, &cancel, err);
                        return;
                    }
                    continue;
                }
            }
        }

        if at_eos {
            let next_cmd = runtime.block_on(async {
                tokio::select! {
                    biased;
                    _ = cancel.cancelled() => None,
                    cmd = cmd_rx.recv() => cmd,
                }
            });
            match next_cmd {
                Some(cmd) => pending_cmd = Some(cmd),
                None => return,
            }
            continue;
        }

        let packet = match format.next_packet() {
            Ok(Some(pkt)) => pkt,
            Ok(None) => {
                // Flush any buffered samples in the resampler before signaling EOS.
                if let Some(rs) = resampler.as_mut()
                    && let Some(flushed) = rs.flush_to_chunk(current_pos_ms)
                {
                    match send_or_abort(
                        &runtime,
                        &event_tx,
                        &mut cmd_rx,
                        &cancel,
                        DecoderEvent::Chunk(flushed),
                    ) {
                        SendOutcome::Sent => {}
                        SendOutcome::Interrupted(cmd) => {
                            pending_cmd = Some(cmd);
                            continue;
                        }
                        SendOutcome::Closed => return,
                    }
                }
                at_eos = true;
                match send_or_abort(
                    &runtime,
                    &event_tx,
                    &mut cmd_rx,
                    &cancel,
                    DecoderEvent::EndOfStream,
                ) {
                    SendOutcome::Sent => {}
                    SendOutcome::Interrupted(cmd) => pending_cmd = Some(cmd),
                    SendOutcome::Closed => return,
                }
                continue;
            }
            Err(SymphoniaError::ResetRequired) => {
                match extract_audio_track(format.as_ref(), duration_ms) {
                    Ok((_new_id, new_params, _new_tb, new_dur)) => {
                        duration_ms = new_dur.or(duration_ms);
                        match symphonia::default::get_codecs()
                            .make_audio_decoder(&new_params, &AudioDecoderOptions::default())
                        {
                            Ok(new_dec) => {
                                decoder = new_dec;
                                resampler = match build_resampler(source_sr, output_sr, channels) {
                                    Ok(rs) => rs,
                                    Err(err) => {
                                        send_terminal_error(&runtime, &event_tx, &cancel, err);
                                        return;
                                    }
                                };
                                continue;
                            }
                            Err(err) => {
                                send_terminal_error(
                                    &runtime,
                                    &event_tx,
                                    &cancel,
                                    BiliError::Playback(format!("decoder reset failed: {err}")),
                                );
                                return;
                            }
                        }
                    }
                    Err(err) => {
                        send_terminal_error(&runtime, &event_tx, &cancel, err);
                        return;
                    }
                }
            }
            Err(SymphoniaError::IoError(err)) if err.kind() == ErrorKind::Interrupted => {
                return;
            }
            Err(SymphoniaError::IoError(err)) if err.kind() == ErrorKind::UnexpectedEof => {
                at_eos = true;
                match send_or_abort(
                    &runtime,
                    &event_tx,
                    &mut cmd_rx,
                    &cancel,
                    DecoderEvent::EndOfStream,
                ) {
                    SendOutcome::Sent => {}
                    SendOutcome::Interrupted(cmd) => pending_cmd = Some(cmd),
                    SendOutcome::Closed => return,
                }
                continue;
            }
            Err(err) => {
                send_terminal_error(
                    &runtime,
                    &event_tx,
                    &cancel,
                    BiliError::Playback(format!("demux error: {err}")),
                );
                return;
            }
        };

        if packet.track_id != track_id {
            continue;
        }

        if let Some(tb) = time_base {
            let t = tb.calc_time_saturating(packet.pts);
            let ms = t.as_millis();
            if ms >= 0 {
                current_pos_ms = ms as u64;
            }
        }

        let decoded = match decoder.decode(&packet) {
            Ok(buf) => {
                consecutive_decode_errors = 0;
                buf
            }
            Err(SymphoniaError::DecodeError(err)) => {
                consecutive_decode_errors += 1;
                tracing::debug!(
                    count = consecutive_decode_errors,
                    err = %err,
                    "skipping corrupt audio packet"
                );
                if consecutive_decode_errors >= MAX_CONSECUTIVE_DECODE_ERRORS {
                    send_terminal_error(
                        &runtime,
                        &event_tx,
                        &cancel,
                        BiliError::Playback(format!("too many consecutive decode errors: {err}")),
                    );
                    return;
                }
                continue;
            }
            Err(SymphoniaError::IoError(err)) if err.kind() == ErrorKind::Interrupted => return,
            Err(err) => {
                send_terminal_error(
                    &runtime,
                    &event_tx,
                    &cancel,
                    BiliError::Playback(format!("decode error: {err}")),
                );
                return;
            }
        };

        if decoded.is_empty() {
            continue;
        }

        let spec = decoded.spec();
        let pkt_sr = spec.rate();
        let pkt_ch = spec.channels().count() as u16;
        if pkt_sr == 0 || pkt_ch == 0 {
            continue;
        }

        if !metadata_sent || pkt_sr != source_sr || pkt_ch != channels {
            source_sr = pkt_sr;
            channels = pkt_ch;
            output_sr = config.target_sample_rate.unwrap_or(source_sr);
            resampler = match build_resampler(source_sr, output_sr, channels) {
                Ok(rs) => rs,
                Err(err) => {
                    send_terminal_error(&runtime, &event_tx, &cancel, err);
                    return;
                }
            };
            if !metadata_sent {
                metadata_sent = true;
                let meta = DecoderEvent::Metadata {
                    codec_name: codec_name.clone(),
                    source_sample_rate: source_sr,
                    output_sample_rate: output_sr,
                    channels,
                    duration_ms,
                };
                match send_or_abort(&runtime, &event_tx, &mut cmd_rx, &cancel, meta) {
                    SendOutcome::Sent => {}
                    SendOutcome::Interrupted(cmd) => {
                        pending_cmd = Some(cmd);
                        continue;
                    }
                    SendOutcome::Closed => return,
                }
            }
        }

        let mut raw_samples = Vec::with_capacity(decoded.samples_interleaved());
        decoded.copy_to_vec_interleaved::<f32>(&mut raw_samples);

        let chunks = if let Some(rs) = resampler.as_mut() {
            match rs.push_and_process(&raw_samples, current_pos_ms) {
                Ok(out) => out,
                Err(err) => {
                    send_terminal_error(
                        &runtime,
                        &event_tx,
                        &cancel,
                        BiliError::Playback(format!("resampler error: {err}")),
                    );
                    return;
                }
            }
        } else {
            vec![DecodedChunk {
                samples_f32_interleaved: raw_samples,
                channels,
                sample_rate: source_sr,
                position_ms: current_pos_ms,
            }]
        };

        for chunk in chunks {
            match send_or_abort(
                &runtime,
                &event_tx,
                &mut cmd_rx,
                &cancel,
                DecoderEvent::Chunk(chunk),
            ) {
                SendOutcome::Sent => {}
                SendOutcome::Interrupted(cmd) => {
                    pending_cmd = Some(cmd);
                    break;
                }
                SendOutcome::Closed => return,
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn handle_seek(
    target_ms: u64,
    seq: u64,
    duration_ms: Option<u64>,
    track_id: u32,
    time_base: Option<TimeBase>,
    format: &mut dyn FormatReader,
    decoder: &mut dyn AudioDecoder,
    resampler: Option<&mut PcmResampler>,
    current_pos_ms: &mut u64,
    at_eos: &mut bool,
    runtime: &Handle,
    event_tx: &mpsc::Sender<DecoderEvent>,
    cmd_rx: &mut mpsc::Receiver<DecoderCommand>,
    cancel: &CancellationToken,
    pending_cmd: &mut Option<DecoderCommand>,
) -> Result<()> {
    if let Some(dur) = duration_ms
        && dur > 0
        && target_ms >= dur
    {
        decoder.reset();
        if let Some(rs) = resampler {
            rs.reset();
        }
        *current_pos_ms = dur;
        *at_eos = true;
        if let SendOutcome::Interrupted(cmd) = send_or_abort(
            runtime,
            event_tx,
            cmd_rx,
            cancel,
            DecoderEvent::Seeked {
                position_ms: dur,
                seq,
            },
        ) {
            *pending_cmd = Some(cmd);
            return Ok(());
        }
        if let SendOutcome::Interrupted(cmd) =
            send_or_abort(runtime, event_tx, cmd_rx, cancel, DecoderEvent::EndOfStream)
        {
            *pending_cmd = Some(cmd);
        }
        return Ok(());
    }

    let clamped_ms = duration_ms.map_or(target_ms, |dur| target_ms.min(dur));
    let time = Time::from_nanos_u64(clamped_ms.saturating_mul(1_000_000));

    match format.seek(
        SeekMode::Accurate,
        SeekTo::Time {
            time,
            track_id: Some(track_id),
        },
    ) {
        Ok(seeked) => {
            decoder.reset();
            if let Some(rs) = resampler {
                rs.reset();
            }
            let actual_ms = time_base
                .map(|tb| {
                    let ms = tb.calc_time_saturating(seeked.actual_ts).as_millis();
                    ms.max(0) as u64
                })
                .unwrap_or(clamped_ms);
            *current_pos_ms = actual_ms;
            if let SendOutcome::Interrupted(cmd) = send_or_abort(
                runtime,
                event_tx,
                cmd_rx,
                cancel,
                DecoderEvent::Seeked {
                    position_ms: actual_ms,
                    seq,
                },
            ) {
                *pending_cmd = Some(cmd);
            }
            Ok(())
        }
        Err(SymphoniaError::IoError(err)) if err.kind() == ErrorKind::Interrupted => Ok(()),
        Err(SymphoniaError::SeekError(_)) => {
            // Seeking past the actual end when duration was missing or overestimated:
            // emit Seeked with `seq` first so callers clear pending-seek state before EOS,
            // without falsely reporting an out-of-bounds target position.
            decoder.reset();
            if let Some(rs) = resampler {
                rs.reset();
            }
            let eos_pos_ms = *current_pos_ms;
            *at_eos = true;
            if let SendOutcome::Interrupted(cmd) = send_or_abort(
                runtime,
                event_tx,
                cmd_rx,
                cancel,
                DecoderEvent::Seeked {
                    position_ms: eos_pos_ms,
                    seq,
                },
            ) {
                *pending_cmd = Some(cmd);
                return Ok(());
            }
            if let SendOutcome::Interrupted(cmd) =
                send_or_abort(runtime, event_tx, cmd_rx, cancel, DecoderEvent::EndOfStream)
            {
                *pending_cmd = Some(cmd);
            }
            Ok(())
        }
        Err(SymphoniaError::IoError(err)) if err.kind() == ErrorKind::UnexpectedEof => {
            decoder.reset();
            if let Some(rs) = resampler {
                rs.reset();
            }
            let eos_pos_ms = *current_pos_ms;
            *at_eos = true;
            if let SendOutcome::Interrupted(cmd) = send_or_abort(
                runtime,
                event_tx,
                cmd_rx,
                cancel,
                DecoderEvent::Seeked {
                    position_ms: eos_pos_ms,
                    seq,
                },
            ) {
                *pending_cmd = Some(cmd);
                return Ok(());
            }
            if let SendOutcome::Interrupted(cmd) =
                send_or_abort(runtime, event_tx, cmd_rx, cancel, DecoderEvent::EndOfStream)
            {
                *pending_cmd = Some(cmd);
            }
            Ok(())
        }
        Err(SymphoniaError::IoError(err)) => {
            Err(BiliError::Network(format!("seek I/O failed: {err}")))
        }
        Err(err) => Err(BiliError::Playback(format!("seek failed: {err}"))),
    }
}

fn extract_audio_track(
    format: &dyn FormatReader,
    duration_hint_ms: Option<u64>,
) -> Result<(
    u32,
    symphonia::core::codecs::audio::AudioCodecParameters,
    Option<TimeBase>,
    Option<u64>,
)> {
    let track = format
        .default_track(TrackType::Audio)
        .ok_or_else(|| BiliError::Playback("no playable audio track found in stream".into()))?;
    let Some(CodecParameters::Audio(audio_params)) = track.codec_params.clone() else {
        return Err(BiliError::Playback(
            "selected track has no audio codec parameters".into(),
        ));
    };
    let time_base = track.time_base;
    let container_duration_ms = track
        .duration
        .zip(time_base)
        .map(|(dur, tb)| tb.calc_duration_saturating(dur).as_millis().max(0) as u64)
        .filter(|&d| d > 0)
        .or_else(|| {
            let info = format.media_info();
            info.duration
                .zip(info.time_base)
                .map(|(dur, tb)| tb.calc_duration_saturating(dur).as_millis().max(0) as u64)
                .filter(|&d| d > 0)
        });
    let hint_ms = duration_hint_ms.filter(|&d| d > 0);
    // In fragmented MP4 with per-fragment `sidx` boxes, symphonia's initial track duration
    // only reflects the first segment; prefer the caller's track duration hint when much larger.
    let duration_ms = match (container_duration_ms, hint_ms) {
        (Some(c), Some(h)) if h > c.saturating_add(1_500) => Some(h),
        (Some(c), _) => Some(c),
        (None, h) => h,
    };
    Ok((track.id, audio_params, time_base, duration_ms))
}

fn looks_like_flv(source: &mut HttpRangeSource) -> bool {
    let mut magic = [0u8; 4];
    matches!(source.peek_initial_bytes(&mut magic), Ok(n) if n >= 3 && &magic[..3] == b"FLV")
}

fn send_terminal_error(
    runtime: &Handle,
    event_tx: &mpsc::Sender<DecoderEvent>,
    cancel: &CancellationToken,
    err: BiliError,
) {
    if cancel.is_cancelled() {
        return;
    }
    let event = match event_tx.try_send(DecoderEvent::Error(err)) {
        Ok(()) => return,
        Err(mpsc::error::TrySendError::Closed(_)) => return,
        Err(mpsc::error::TrySendError::Full(ev)) => ev,
    };
    let _ = runtime.block_on(async {
        tokio::select! {
            biased;
            _ = cancel.cancelled() => Err(()),
            res = tokio::time::timeout(TERMINAL_ERROR_SEND_TIMEOUT, event_tx.send(event)) => {
                res.map_err(|_| ()).and_then(|r| r.map_err(|_| ()))
            }
        }
    });
}

fn url_without_query(url: &str) -> &str {
    url.split('?')
        .next()
        .unwrap_or(url)
        .split('#')
        .next()
        .unwrap_or(url)
}

enum SendOutcome {
    Sent,
    Interrupted(DecoderCommand),
    Closed,
}

fn send_or_abort(
    runtime: &Handle,
    event_tx: &mpsc::Sender<DecoderEvent>,
    cmd_rx: &mut mpsc::Receiver<DecoderCommand>,
    cancel: &CancellationToken,
    event: DecoderEvent,
) -> SendOutcome {
    if cancel.is_cancelled() {
        return SendOutcome::Closed;
    }
    if let Ok(cmd) = cmd_rx.try_recv() {
        return SendOutcome::Interrupted(cmd);
    }
    runtime.block_on(async {
        tokio::select! {
            biased;
            _ = cancel.cancelled() => SendOutcome::Closed,
            cmd = cmd_rx.recv() => match cmd {
                Some(c) => SendOutcome::Interrupted(c),
                None => SendOutcome::Closed,
            },
            res = event_tx.send(event) => match res {
                Ok(()) => SendOutcome::Sent,
                Err(_) => SendOutcome::Closed,
            }
        }
    })
}

struct PcmResampler {
    resampler: Async<f32>,
    channels: usize,
    output_sample_rate: u32,
    input_buf: Vec<f32>,
    output_buf: Vec<f32>,
}

fn build_resampler(
    source_sr: u32,
    target_sr: u32,
    channels: u16,
) -> Result<Option<PcmResampler>> {
    if source_sr == 0 || target_sr == 0 || channels == 0 || source_sr == target_sr {
        return Ok(None);
    }
    let ch = channels as usize;
    let ratio = f64::from(target_sr) / f64::from(source_sr);
    let resampler = Async::<f32>::new_poly(
        ratio,
        1.1,
        PolynomialDegree::Cubic,
        RESAMPLER_CHUNK_FRAMES,
        ch,
        FixedAsync::Input,
    )
    .map_err(|err| {
        BiliError::Playback(format!(
            "failed to initialize resampler ({source_sr}Hz -> {target_sr}Hz, {ch}ch): {err}"
        ))
    })?;
    let max_out_frames = resampler.output_frames_max();
    Ok(Some(PcmResampler {
        resampler,
        channels: ch,
        output_sample_rate: target_sr,
        input_buf: Vec::with_capacity(RESAMPLER_CHUNK_FRAMES * ch * 2),
        output_buf: vec![0.0f32; max_out_frames * ch],
    }))
}

impl PcmResampler {
    fn reset(&mut self) {
        self.resampler.reset();
        self.input_buf.clear();
    }

    fn push_and_process(
        &mut self,
        interleaved: &[f32],
        position_ms: u64,
    ) -> std::result::Result<Vec<DecodedChunk>, String> {
        self.input_buf.extend_from_slice(interleaved);
        let mut out_chunks = Vec::new();

        loop {
            let need_frames = self.resampler.input_frames_next();
            let avail_frames = self.input_buf.len() / self.channels;
            if avail_frames < need_frames {
                break;
            }
            let consumed_samples = need_frames * self.channels;
            let in_adapter = InterleavedSlice::new(
                &self.input_buf[..consumed_samples],
                self.channels,
                need_frames,
            )
            .map_err(|e| e.to_string())?;
            let out_cap_frames = self.output_buf.len() / self.channels;
            let mut out_adapter =
                InterleavedSlice::new_mut(&mut self.output_buf, self.channels, out_cap_frames)
                    .map_err(|e| e.to_string())?;
            let (nbr_in, nbr_out) = self
                .resampler
                .process_into_buffer(&in_adapter, &mut out_adapter, None)
                .map_err(|e| e.to_string())?;
            self.input_buf.drain(..nbr_in * self.channels);
            if nbr_out > 0 {
                out_chunks.push(DecodedChunk {
                    samples_f32_interleaved: self.output_buf[..nbr_out * self.channels].to_vec(),
                    channels: self.channels as u16,
                    sample_rate: self.output_sample_rate,
                    position_ms,
                });
            }
        }

        Ok(out_chunks)
    }

    fn flush_to_chunk(&mut self, position_ms: u64) -> Option<DecodedChunk> {
        let frames_left = self.input_buf.len() / self.channels;
        if frames_left == 0 {
            return None;
        }
        let need_frames = self.resampler.input_frames_next();
        if frames_left < need_frames {
            self.input_buf.resize(need_frames * self.channels, 0.0);
        }
        let in_adapter = InterleavedSlice::new(
            &self.input_buf[..need_frames * self.channels],
            self.channels,
            need_frames,
        )
        .ok()?;
        let out_cap_frames = self.output_buf.len() / self.channels;
        let mut out_adapter =
            InterleavedSlice::new_mut(&mut self.output_buf, self.channels, out_cap_frames).ok()?;
        let indexing = Indexing::new().partial_len(frames_left);
        let (_nbr_in, nbr_out) = self
            .resampler
            .process_into_buffer(&in_adapter, &mut out_adapter, Some(&indexing))
            .ok()?;
        self.input_buf.clear();
        if nbr_out == 0 {
            return None;
        }
        Some(DecodedChunk {
            samples_f32_interleaved: self.output_buf[..nbr_out * self.channels].to_vec(),
            channels: self.channels as u16,
            sample_rate: self.output_sample_rate,
            position_ms,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use symphonia::core::audio::{
        AudioBuffer, AudioSpec, Channels, GenericAudioBufferRef, Position,
    };
    use symphonia::core::codecs::audio::{AudioCodecParameters, FinalizeResult};
    use symphonia::core::errors::SeekErrorKind;
    use symphonia::core::formats::{FORMAT_ID_NULL, FormatInfo, MediaInfo, SeekedTo, Track};
    use symphonia::core::meta::Metadata;
    use symphonia::core::packet::{Packet, PacketRef};

    struct StubFormatReader {
        seek_error: fn() -> SymphoniaError,
        format_info: FormatInfo,
        media_info: MediaInfo,
        tracks: Vec<Track>,
    }

    impl StubFormatReader {
        fn new(seek_error: fn() -> SymphoniaError) -> Self {
            Self {
                seek_error,
                format_info: FormatInfo {
                    format: FORMAT_ID_NULL,
                    short_name: "stub",
                    long_name: "stub",
                },
                media_info: MediaInfo::default(),
                tracks: Vec::new(),
            }
        }
    }

    impl FormatReader for StubFormatReader {
        fn format_info(&self) -> &FormatInfo {
            &self.format_info
        }

        fn media_info(&self) -> &MediaInfo {
            &self.media_info
        }

        fn metadata(&mut self) -> Metadata<'_> {
            unimplemented!("not used in handle_seek tests")
        }

        fn seek(
            &mut self,
            _mode: SeekMode,
            _to: SeekTo,
        ) -> symphonia::core::errors::Result<SeekedTo> {
            Err((self.seek_error)())
        }

        fn tracks(&self) -> &[Track] {
            &self.tracks
        }

        fn next_packet(&mut self) -> symphonia::core::errors::Result<Option<Packet>> {
            Ok(None)
        }

        fn into_inner<'s>(self: Box<Self>) -> MediaSourceStream<'s>
        where
            Self: 's,
        {
            unimplemented!("not used in handle_seek tests")
        }
    }

    struct StubAudioDecoder {
        params: AudioCodecParameters,
        empty_buf: AudioBuffer<f32>,
    }

    impl StubAudioDecoder {
        fn new() -> Self {
            let spec = AudioSpec::new(
                44_100,
                Channels::Positioned(Position::FRONT_LEFT | Position::FRONT_RIGHT),
            );
            Self {
                params: AudioCodecParameters::new(),
                empty_buf: AudioBuffer::new(spec, 0),
            }
        }
    }

    impl AudioDecoder for StubAudioDecoder {
        fn reset(&mut self) {}

        fn codec_info(&self) -> &symphonia::core::codecs::CodecInfo {
            unimplemented!("not used in handle_seek tests")
        }

        fn codec_params(&self) -> &AudioCodecParameters {
            &self.params
        }

        fn decode_ref(
            &mut self,
            _packet: &PacketRef<'_>,
        ) -> symphonia::core::errors::Result<GenericAudioBufferRef<'_>> {
            Ok(GenericAudioBufferRef::F32(&self.empty_buf))
        }

        fn finalize(&mut self) -> FinalizeResult {
            FinalizeResult::default()
        }

        fn last_decoded(&self) -> GenericAudioBufferRef<'_> {
            GenericAudioBufferRef::F32(&self.empty_buf)
        }
    }

    #[test]
    fn handle_seek_surfaces_network_io_error_instead_of_eos() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let (_cmd_tx, mut cmd_rx) = mpsc::channel(4);
        let (event_tx, mut event_rx) = mpsc::channel(4);
        let cancel = CancellationToken::new();
        let mut format = StubFormatReader::new(|| {
            SymphoniaError::IoError(std::io::Error::other("HTTP 500 for Range bytes=0-4095"))
        });
        let mut decoder = StubAudioDecoder::new();
        let mut pos = 0;
        let mut at_eos = false;
        let mut pending = None;

        let err = handle_seek(
            1_000,
            1,
            None,
            0,
            None,
            &mut format,
            &mut decoder,
            None,
            &mut pos,
            &mut at_eos,
            rt.handle(),
            &event_tx,
            &mut cmd_rx,
            &cancel,
            &mut pending,
        )
        .expect_err("non-EOF seek IO error must return Err");

        assert!(matches!(err, BiliError::Network(_)), "got {err:?}");
        assert!(!at_eos);
        assert!(event_rx.try_recv().is_err());
    }

    #[test]
    fn handle_seek_maps_out_of_range_and_unexpected_eof_to_eos() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        for seek_err in [
            (|| SymphoniaError::SeekError(SeekErrorKind::OutOfRange)) as fn() -> SymphoniaError,
            || SymphoniaError::IoError(std::io::Error::from(ErrorKind::UnexpectedEof)),
        ] {
            let (_cmd_tx, mut cmd_rx) = mpsc::channel(4);
            let (event_tx, mut event_rx) = mpsc::channel(4);
            let cancel = CancellationToken::new();
            let mut format = StubFormatReader::new(seek_err);
            let mut decoder = StubAudioDecoder::new();
            let mut pos = 0;
            let mut at_eos = false;
            let mut pending = None;

            handle_seek(
                5_000,
                7,
                None,
                0,
                Some(TimeBase::try_from_recip(44_100).unwrap()),
                &mut format,
                &mut decoder,
                None,
                &mut pos,
                &mut at_eos,
                rt.handle(),
                &event_tx,
                &mut cmd_rx,
                &cancel,
                &mut pending,
            )
            .expect("EOF/OutOfRange seek should transition cleanly to EOS");

            assert!(at_eos);
            assert!(matches!(
                event_rx.try_recv(),
                Ok(DecoderEvent::Seeked {
                    position_ms: 0,
                    seq: 7
                })
            ));
            assert!(matches!(event_rx.try_recv(), Ok(DecoderEvent::EndOfStream)));
        }
    }

    #[test]
    fn send_terminal_error_delivers_reliably_when_channel_is_full() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let (event_tx, mut event_rx) = mpsc::channel(1);
        let cancel = CancellationToken::new();
        event_tx.try_send(DecoderEvent::EndOfStream).unwrap();

        let handle = rt.handle().clone();
        let sender = std::thread::spawn(move || {
            send_terminal_error(
                &handle,
                &event_tx,
                &cancel,
                BiliError::Playback("fatal test error".into()),
            );
        });

        std::thread::sleep(Duration::from_millis(30));
        assert!(matches!(event_rx.try_recv(), Ok(DecoderEvent::EndOfStream)));
        sender.join().unwrap();
        assert!(matches!(
            event_rx.try_recv(),
            Ok(DecoderEvent::Error(BiliError::Playback(msg))) if msg == "fatal test error"
        ));
    }
}
