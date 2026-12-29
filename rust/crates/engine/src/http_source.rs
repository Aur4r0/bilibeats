//! Seekable HTTP Range `MediaSource` with bounded sliding block cache, retry backoff,
//! backup CDN rotation, and immediate `CancellationToken` abort.

use std::collections::{HashMap, VecDeque};
use std::fmt;
use std::io::{self, Read, Seek, SeekFrom};
use std::time::Duration;

use bilibeats_core::bili::client::{BiliHeaders, redact_sensitive};
use bilibeats_core::error::{BiliError, Result};
use reqwest::header::{
    ACCEPT, ACCEPT_LANGUAGE, CONTENT_LENGTH, CONTENT_RANGE, COOKIE, ORIGIN, RANGE, REFERER,
    USER_AGENT,
};
use reqwest::{StatusCode, Url};
use symphonia::core::io::MediaSource;
use tokio::runtime::Handle;
use tokio::sync::watch;
use tokio_util::sync::CancellationToken;

use crate::state::NetworkState;

/// Initial probe end byte offset (`Range: bytes=0-65535`).
pub const PROBE_END_BYTE: u64 = 65_535;
/// Default sliding cache block size (256 KiB).
pub const DEFAULT_BLOCK_SIZE: usize = 256 * 1024;
/// Default maximum cached bytes held in RAM (4 MiB).
pub const DEFAULT_MAX_CACHE_BYTES: usize = 4 * 1024 * 1024;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const REQUEST_TIMEOUT: Duration = Duration::from_secs(20);

/// Default exponential retry delays (`[1s, 3s]`) for transient HTTP/IO errors.
pub fn default_retry_delays() -> Vec<Duration> {
    vec![Duration::from_secs(1), Duration::from_secs(3)]
}

/// Configuration for [`HttpRangeSource`].
#[derive(Clone)]
pub struct HttpRangeSourceConfig {
    pub url: String,
    pub backup_urls: Vec<String>,
    pub headers: BiliHeaders,
    pub cancel: CancellationToken,
    pub block_size: usize,
    pub max_cache_bytes: usize,
    pub retry_delays: Vec<Duration>,
    pub network_state_tx: Option<watch::Sender<NetworkState>>,
}

impl HttpRangeSourceConfig {
    pub fn new(url: String, headers: BiliHeaders, cancel: CancellationToken) -> Self {
        Self {
            url,
            backup_urls: Vec::new(),
            headers,
            cancel,
            block_size: DEFAULT_BLOCK_SIZE,
            max_cache_bytes: DEFAULT_MAX_CACHE_BYTES,
            retry_delays: default_retry_delays(),
            network_state_tx: None,
        }
    }

    pub fn with_backup_urls(mut self, backup_urls: Vec<String>) -> Self {
        self.backup_urls = backup_urls;
        self
    }

    pub fn with_retry_delays(mut self, retry_delays: Vec<Duration>) -> Self {
        self.retry_delays = retry_delays;
        self
    }

    pub fn with_cache_limits(mut self, block_size: usize, max_cache_bytes: usize) -> Self {
        self.block_size = block_size.max(1);
        self.max_cache_bytes = max_cache_bytes.max(self.block_size);
        self
    }

    pub fn with_network_state_tx(mut self, tx: watch::Sender<NetworkState>) -> Self {
        self.network_state_tx = Some(tx);
        self
    }
}

/// Seekable HTTP Range reader implementing `symphonia::core::io::MediaSource`.
///
/// Must be constructed and read strictly off the real-time audio thread and off Tokio
/// async worker threads (e.g. inside `std::thread::spawn` or `tokio::task::spawn_blocking`),
/// because `Read` executes `Handle::block_on`.
pub struct HttpRangeSource {
    urls: Vec<String>,
    active_url_idx: usize,
    headers: BiliHeaders,
    client: reqwest::Client,
    runtime: Handle,
    cancel: CancellationToken,
    total_len: Option<u64>,
    seekable: bool,
    position: u64,
    block_size: usize,
    max_cache_bytes: usize,
    retry_delays: Vec<Duration>,
    probe_prefix: Vec<u8>,
    blocks: HashMap<u64, Vec<u8>>,
    block_order: VecDeque<u64>,
    cached_block_bytes: usize,
    network_state_tx: Option<watch::Sender<NetworkState>>,
}

impl HttpRangeSource {
    /// Open an `HttpRangeSource` using the current Tokio runtime handle, performing an
    /// initial `Range: bytes=0-65535` probe to determine total length and seekability.
    pub fn connect(config: HttpRangeSourceConfig) -> Result<Self> {
        let runtime = Handle::try_current().map_err(|_| {
            BiliError::Internal("HttpRangeSource::connect requires a Tokio runtime handle".into())
        })?;
        Self::connect_with_handle(config, runtime)
    }

    /// Open an `HttpRangeSource` using an explicit Tokio runtime handle (ideal for
    /// dedicated decoder OS threads).
    pub fn connect_with_handle(config: HttpRangeSourceConfig, runtime: Handle) -> Result<Self> {
        let mut urls = Vec::with_capacity(1 + config.backup_urls.len());
        if !config.url.trim().is_empty() {
            urls.push(config.url.trim().to_string());
        }
        for backup in config.backup_urls {
            let trimmed = backup.trim();
            if !trimmed.is_empty() && !urls.iter().any(|existing| existing == trimmed) {
                urls.push(trimmed.to_string());
            }
        }
        if urls.is_empty() {
            return Err(BiliError::InvalidArgument(
                "stream URL must not be empty".into(),
            ));
        }

        let client = reqwest::Client::builder()
            .connect_timeout(CONNECT_TIMEOUT)
            .timeout(REQUEST_TIMEOUT)
            .build()
            .map_err(|err| {
                BiliError::Network(format!(
                    "failed to build HTTP Range client: {}",
                    redact_sensitive(&err.without_url().to_string())
                ))
            })?;

        let block_size = config.block_size.max(1);
        let max_cache_bytes = config.max_cache_bytes.max(block_size);

        let mut source = Self {
            urls,
            active_url_idx: 0,
            headers: config.headers,
            client,
            runtime,
            cancel: config.cancel,
            total_len: None,
            seekable: false,
            position: 0,
            block_size,
            max_cache_bytes,
            retry_delays: config.retry_delays,
            probe_prefix: Vec::new(),
            blocks: HashMap::new(),
            block_order: VecDeque::new(),
            cached_block_bytes: 0,
            network_state_tx: config.network_state_tx,
        };

        source.probe_initial()?;
        Ok(source)
    }

    /// Total bytes currently held in the probe prefix plus sliding block cache.
    pub fn cached_bytes(&self) -> usize {
        self.probe_prefix.len() + self.cached_block_bytes
    }

    fn set_network_state(&self, state: NetworkState) {
        if let Some(tx) = &self.network_state_tx {
            let _ = tx.send(state);
        }
    }

    fn probe_initial(&mut self) -> Result<()> {
        self.set_network_state(NetworkState::Connecting);
        let fetch = match self.fetch_range_with_retry(0, PROBE_END_BYTE) {
            Ok(data) => data,
            Err(err) => {
                self.set_network_state(if is_cancelled_error(&err) {
                    NetworkState::Disconnected
                } else {
                    NetworkState::Exhausted
                });
                return Err(err);
            }
        };

        match fetch {
            RangeFetch::Partial { bytes, total_len } => {
                self.total_len = total_len;
                self.seekable = true;
                self.store_probe_bytes(bytes);
                self.set_network_state(NetworkState::Streaming);
                Ok(())
            }
            RangeFetch::Full { bytes, total_len } => {
                self.total_len = total_len.or(Some(bytes.len() as u64));
                self.seekable = false;
                self.store_probe_bytes(bytes);
                self.set_network_state(NetworkState::Streaming);
                Ok(())
            }
            RangeFetch::OutOfRange { total_len } => {
                self.total_len = total_len;
                self.seekable = total_len.is_some();
                self.set_network_state(NetworkState::Streaming);
                Ok(())
            }
        }
    }

    fn store_probe_bytes(&mut self, mut bytes: Vec<u8>) {
        // Enforce hard memory cap immediately even if the file/probe exceeds `max_cache_bytes`.
        if bytes.len() > self.max_cache_bytes {
            bytes.truncate(self.max_cache_bytes);
        }
        self.probe_prefix = bytes;
    }

    fn touch_block(&mut self, block_idx: u64) {
        if let Some(pos) = self.block_order.iter().position(|&idx| idx == block_idx) {
            self.block_order.remove(pos);
        }
        self.block_order.push_back(block_idx);
    }

    fn evict_to_fit(&mut self, incoming_len: usize) {
        while self.cached_bytes() + incoming_len > self.max_cache_bytes {
            if !self.probe_prefix.is_empty() && self.block_order.len() <= 1 {
                self.probe_prefix.clear();
                self.probe_prefix.shrink_to_fit();
                continue;
            }
            if let Some(oldest) = self.block_order.pop_front() {
                if let Some(removed) = self.blocks.remove(&oldest) {
                    self.cached_block_bytes = self.cached_block_bytes.saturating_sub(removed.len());
                }
            } else if !self.probe_prefix.is_empty() {
                self.probe_prefix.clear();
                self.probe_prefix.shrink_to_fit();
            } else {
                break;
            }
        }
    }

    fn insert_block(&mut self, block_idx: u64, data: Vec<u8>) {
        if let Some(old) = self.blocks.remove(&block_idx) {
            self.cached_block_bytes = self.cached_block_bytes.saturating_sub(old.len());
        }
        if data.len() > self.max_cache_bytes {
            return;
        }
        self.evict_to_fit(data.len());
        self.cached_block_bytes += data.len();
        self.blocks.insert(block_idx, data);
        self.touch_block(block_idx);
    }

    fn fetch_block(&mut self, block_idx: u64) -> io::Result<()> {
        let start = block_idx.saturating_mul(self.block_size as u64);
        let mut end = start
            .saturating_add(self.block_size as u64)
            .saturating_sub(1);
        if let Some(total) = self.total_len {
            if start >= total {
                return Ok(());
            }
            end = end.min(total - 1);
        }

        let res = self
            .fetch_range_with_retry(start, end)
            .map_err(bili_err_to_io)?;
        match res {
            RangeFetch::Partial { bytes, total_len } => {
                if self.total_len.is_none() {
                    self.total_len = total_len;
                }
                self.set_network_state(NetworkState::Streaming);
                self.insert_block(block_idx, bytes);
                Ok(())
            }
            RangeFetch::Full { bytes, total_len } => {
                if self.total_len.is_none() {
                    self.total_len = total_len;
                }
                let start_usize = usize::try_from(start).unwrap_or(bytes.len());
                if start_usize < bytes.len() {
                    let end_usize = usize::try_from(end.saturating_add(1))
                        .unwrap_or(bytes.len())
                        .min(bytes.len());
                    self.insert_block(block_idx, bytes[start_usize..end_usize].to_vec());
                }
                self.set_network_state(NetworkState::Streaming);
                Ok(())
            }
            RangeFetch::OutOfRange { total_len } => {
                if let Some(total) = total_len {
                    self.total_len = Some(total);
                }
                Ok(())
            }
        }
    }

    fn fetch_range_with_retry(&mut self, start: u64, end: u64) -> Result<RangeFetch> {
        let max_retries = self.retry_delays.len();
        let mut last_err: Option<BiliError> = None;

        for attempt in 0..=max_retries {
            if self.cancel.is_cancelled() {
                return Err(cancelled_bili_error());
            }

            let url = self.urls[self.active_url_idx].clone();
            let attempt_res = self
                .runtime
                .block_on(self.fetch_range_once(&url, start, end));

            match attempt_res {
                Ok(fetch) => return Ok(fetch),
                Err(FetchAttemptError::Cancelled) => return Err(cancelled_bili_error()),
                Err(FetchAttemptError::Fatal(err)) => {
                    // Rotate to a backup CDN once per attempt budget on non-transient node failures.
                    if self.urls.len() > 1 && attempt < max_retries {
                        self.active_url_idx = (self.active_url_idx + 1) % self.urls.len();
                        tracing::warn!(
                            attempt = attempt + 1,
                            err = %redact_sensitive(&err.to_string()),
                            "rotating CDN node after HTTP Range failure"
                        );
                        last_err = Some(err);
                        continue;
                    }
                    return Err(err);
                }
                Err(FetchAttemptError::Transient(err)) => {
                    last_err = Some(err);
                    if attempt == max_retries {
                        break;
                    }
                    self.set_network_state(NetworkState::Retrying);
                    if self.urls.len() > 1 {
                        self.active_url_idx = (self.active_url_idx + 1) % self.urls.len();
                    }
                    let delay = self.retry_delays[attempt];
                    tracing::warn!(
                        attempt = attempt + 1,
                        delay_ms = delay.as_millis() as u64,
                        err = %redact_sensitive(&last_err.as_ref().unwrap().to_string()),
                        "transient HTTP Range error, backing off before retry"
                    );
                    let cancelled = self.runtime.block_on(async {
                        tokio::select! {
                            biased;
                            _ = self.cancel.cancelled() => true,
                            _ = tokio::time::sleep(delay) => false,
                        }
                    });
                    if cancelled {
                        return Err(cancelled_bili_error());
                    }
                }
            }
        }

        self.set_network_state(NetworkState::Exhausted);
        Err(last_err
            .unwrap_or_else(|| BiliError::Network("HTTP Range request exhausted retries".into())))
    }

    async fn fetch_range_once(
        &self,
        url: &str,
        start: u64,
        end: u64,
    ) -> std::result::Result<RangeFetch, FetchAttemptError> {
        let mut req = self
            .client
            .get(url)
            .header(RANGE, format!("bytes={start}-{end}"))
            .header(ACCEPT, "*/*")
            .header(USER_AGENT, &self.headers.user_agent)
            .header(REFERER, &self.headers.referer)
            .header(ACCEPT_LANGUAGE, &self.headers.accept_language);

        if let Some(origin) = origin_from_referer(&self.headers.referer) {
            req = req.header(ORIGIN, origin);
        }
        if let Some(cookie) = self.headers.cookie.as_deref()
            && !cookie.is_empty()
        {
            req = req.header(COOKIE, cookie);
        }

        let response = tokio::select! {
            biased;
            _ = self.cancel.cancelled() => return Err(FetchAttemptError::Cancelled),
            res = req.send() => res.map_err(|err| {
                FetchAttemptError::Transient(BiliError::Network(format!(
                    "HTTP Range request failed: {}",
                    redact_sensitive(&err.without_url().to_string())
                )))
            })?,
        };

        let status = response.status();
        if status == StatusCode::RANGE_NOT_SATISFIABLE {
            let total_len = response
                .headers()
                .get(CONTENT_RANGE)
                .and_then(|v| v.to_str().ok())
                .and_then(parse_content_range)
                .and_then(|r| r.total_len);
            return Ok(RangeFetch::OutOfRange { total_len });
        }

        if !status.is_success() {
            let msg = format!(
                "HTTP {} for Range bytes={start}-{end} ({})",
                status.as_u16(),
                redact_sensitive(url_without_query(url))
            );
            return if is_retryable_status(status) {
                Err(FetchAttemptError::Transient(BiliError::Network(msg)))
            } else {
                Err(FetchAttemptError::Fatal(BiliError::Network(msg)))
            };
        }

        let content_range = response
            .headers()
            .get(CONTENT_RANGE)
            .and_then(|v| v.to_str().ok())
            .and_then(parse_content_range);
        let content_length = response
            .headers()
            .get(CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.trim().parse::<u64>().ok());

        let bytes = tokio::select! {
            biased;
            _ = self.cancel.cancelled() => return Err(FetchAttemptError::Cancelled),
            res = response.bytes() => res.map_err(|err| {
                FetchAttemptError::Transient(BiliError::Network(format!(
                    "HTTP Range body read failed: {}",
                    redact_sensitive(&err.without_url().to_string())
                )))
            })?,
        };

        if status == StatusCode::PARTIAL_CONTENT {
            let total_len = content_range.and_then(|r| r.total_len);
            Ok(RangeFetch::Partial {
                bytes: bytes.to_vec(),
                total_len,
            })
        } else {
            Ok(RangeFetch::Full {
                bytes: bytes.to_vec(),
                total_len: content_length,
            })
        }
    }
}

impl Read for HttpRangeSource {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if buf.is_empty() {
            return Ok(0);
        }
        if self.cancel.is_cancelled() {
            return Err(cancelled_io_error());
        }
        if let Some(total) = self.total_len
            && self.position >= total
        {
            return Ok(0);
        }

        // Fast path: serve from cached initial probe prefix (zero network round-trip).
        let pos_usize = usize::try_from(self.position).ok();
        if let Some(offset) = pos_usize
            && offset < self.probe_prefix.len()
        {
            let avail = self.probe_prefix.len() - offset;
            let to_copy = avail.min(buf.len());
            buf[..to_copy].copy_from_slice(&self.probe_prefix[offset..offset + to_copy]);
            self.position += to_copy as u64;
            return Ok(to_copy);
        }

        let block_idx = self.position / self.block_size as u64;
        if !self.blocks.contains_key(&block_idx) {
            self.fetch_block(block_idx)?;
        }

        let Some(block) = self.blocks.get(&block_idx) else {
            return Ok(0);
        };
        let in_block = (self.position % self.block_size as u64) as usize;
        if in_block >= block.len() {
            return Ok(0);
        }
        let to_copy = (block.len() - in_block).min(buf.len());
        buf[..to_copy].copy_from_slice(&block[in_block..in_block + to_copy]);
        self.position += to_copy as u64;
        self.touch_block(block_idx);
        Ok(to_copy)
    }
}

impl Seek for HttpRangeSource {
    fn seek(&mut self, pos: SeekFrom) -> io::Result<u64> {
        if self.cancel.is_cancelled() {
            return Err(cancelled_io_error());
        }
        let next: i128 = match pos {
            SeekFrom::Start(offset) => i128::from(offset),
            SeekFrom::Current(delta) => i128::from(self.position) + i128::from(delta),
            SeekFrom::End(delta) => {
                let Some(total) = self.total_len else {
                    return Err(io::Error::new(
                        io::ErrorKind::Unsupported,
                        "cannot seek from end when content length is unknown",
                    ));
                };
                i128::from(total) + i128::from(delta)
            }
        };
        if next < 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "seek position cannot be negative",
            ));
        }
        self.position = u64::try_from(next)
            .map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "seek position overflow"))?;
        Ok(self.position)
    }
}

impl MediaSource for HttpRangeSource {
    fn is_seekable(&self) -> bool {
        self.seekable
    }

    fn byte_len(&self) -> Option<u64> {
        self.total_len
    }
}

impl fmt::Debug for HttpRangeSource {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("HttpRangeSource")
            .field(
                "active_url",
                &redact_sensitive(url_without_query(&self.urls[self.active_url_idx])),
            )
            .field("total_len", &self.total_len)
            .field("seekable", &self.seekable)
            .field("position", &self.position)
            .field("cached_bytes", &self.cached_bytes())
            .field("max_cache_bytes", &self.max_cache_bytes)
            .finish()
    }
}

enum RangeFetch {
    Partial {
        bytes: Vec<u8>,
        total_len: Option<u64>,
    },
    Full {
        bytes: Vec<u8>,
        total_len: Option<u64>,
    },
    OutOfRange {
        total_len: Option<u64>,
    },
}

enum FetchAttemptError {
    Cancelled,
    Transient(BiliError),
    Fatal(BiliError),
}

#[derive(Clone, Copy, Debug)]
struct ContentRange {
    total_len: Option<u64>,
}

fn parse_content_range(header: &str) -> Option<ContentRange> {
    let rest = header.trim().strip_prefix("bytes ")?;
    let (_range_part, total_part) = rest.split_once('/')?;
    let total_len = match total_part.trim() {
        "*" => None,
        digits => digits.parse::<u64>().ok(),
    };
    Some(ContentRange { total_len })
}

fn origin_from_referer(referer: &str) -> Option<String> {
    let parsed = Url::parse(referer.trim()).ok()?;
    let host = parsed.host_str()?;
    let origin = match parsed.port() {
        Some(port) => format!("{}://{host}:{port}", parsed.scheme()),
        None => format!("{}://{host}", parsed.scheme()),
    };
    Some(origin)
}

fn is_retryable_status(status: StatusCode) -> bool {
    matches!(
        status,
        StatusCode::REQUEST_TIMEOUT
            | StatusCode::TOO_MANY_REQUESTS
            | StatusCode::INTERNAL_SERVER_ERROR
            | StatusCode::BAD_GATEWAY
            | StatusCode::SERVICE_UNAVAILABLE
            | StatusCode::GATEWAY_TIMEOUT
    )
}

fn url_without_query(url: &str) -> &str {
    url.split('?')
        .next()
        .unwrap_or(url)
        .split('#')
        .next()
        .unwrap_or(url)
}

fn cancelled_bili_error() -> BiliError {
    BiliError::Network("HTTP Range request cancelled".into())
}

fn cancelled_io_error() -> io::Error {
    io::Error::new(io::ErrorKind::Interrupted, "HTTP Range request cancelled")
}

fn is_cancelled_error(err: &BiliError) -> bool {
    err.to_string().to_ascii_lowercase().contains("cancelled")
}

fn bili_err_to_io(err: BiliError) -> io::Error {
    if is_cancelled_error(&err) {
        cancelled_io_error()
    } else {
        io::Error::other(err.to_string())
    }
}
