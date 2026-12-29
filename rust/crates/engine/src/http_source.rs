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
    full_stream: Option<FullResponseStream>,
    network_state_tx: Option<watch::Sender<NetworkState>>,
}

struct FullResponseStream {
    response: reqwest::Response,
    leftover: Vec<u8>,
    leftover_offset: usize,
    next_pos: u64,
    eof: bool,
}

impl FullResponseStream {
    fn buffered_bytes(&self) -> usize {
        self.leftover.len().saturating_sub(self.leftover_offset)
    }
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
            full_stream: None,
            network_state_tx: config.network_state_tx,
        };

        source.probe_initial()?;
        Ok(source)
    }

    /// Total bytes currently held in the probe prefix, sliding block cache, and any
    /// active non-range sequential response buffer.
    pub fn cached_bytes(&self) -> usize {
        self.probe_prefix.len()
            + self.cached_block_bytes
            + self
                .full_stream
                .as_ref()
                .map_or(0, FullResponseStream::buffered_bytes)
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
            RangeFetch::Full {
                response,
                total_len,
            } => {
                self.total_len = total_len;
                self.seekable = false;
                self.full_stream = Some(FullResponseStream {
                    response,
                    leftover: Vec::new(),
                    leftover_offset: 0,
                    next_pos: 0,
                    eof: false,
                });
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
        if self.cancel.is_cancelled() {
            self.set_network_state(NetworkState::Disconnected);
            return Err(cancelled_io_error());
        }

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
            RangeFetch::Full { .. } => {
                // Server unexpectedly ignored Range mid-stream; avoid O(N^2) full-body re-downloads.
                self.set_network_state(NetworkState::Exhausted);
                Err(io::Error::new(
                    io::ErrorKind::Unsupported,
                    "server ignored HTTP Range header mid-stream",
                ))
            }
            RangeFetch::OutOfRange { total_len } => {
                if let Some(total) = total_len {
                    self.total_len = Some(total);
                }
                Ok(())
            }
        }
    }

    fn read_from_full_stream(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let Some(mut stream) = self.full_stream.take() else {
            return Ok(0);
        };

        let result = (|| -> io::Result<usize> {
            if self.position < stream.next_pos {
                return Err(io::Error::new(
                    io::ErrorKind::Unsupported,
                    "cannot seek backward on non-range HTTP 200 stream",
                ));
            }

            // Skip forward sequentially if caller seeked ahead, without retaining skipped bytes.
            while self.position > stream.next_pos {
                let skip_remaining = (self.position - stream.next_pos) as usize;
                let buffered = stream.buffered_bytes();
                if buffered > 0 {
                    let drop_n = buffered.min(skip_remaining);
                    stream.leftover_offset += drop_n;
                    stream.next_pos += drop_n as u64;
                    if stream.leftover_offset >= stream.leftover.len() {
                        stream.leftover.clear();
                        stream.leftover_offset = 0;
                    }
                    continue;
                }
                if stream.eof {
                    return Ok(0);
                }
                match self.next_full_chunk(&mut stream)? {
                    Some(chunk) => {
                        let drop_n = chunk.len().min(skip_remaining);
                        stream.next_pos += drop_n as u64;
                        if drop_n < chunk.len() {
                            stream.leftover = chunk[drop_n..].to_vec();
                            stream.leftover_offset = 0;
                        }
                    }
                    None => {
                        stream.eof = true;
                        return Ok(0);
                    }
                }
            }

            if stream.buffered_bytes() > 0 {
                let avail = stream.buffered_bytes();
                let to_copy = avail.min(buf.len());
                let start = stream.leftover_offset;
                buf[..to_copy].copy_from_slice(&stream.leftover[start..start + to_copy]);
                stream.leftover_offset += to_copy;
                stream.next_pos += to_copy as u64;
                self.position += to_copy as u64;
                if stream.leftover_offset >= stream.leftover.len() {
                    stream.leftover.clear();
                    stream.leftover_offset = 0;
                }
                return Ok(to_copy);
            }

            if stream.eof {
                return Ok(0);
            }

            match self.next_full_chunk(&mut stream)? {
                Some(chunk) => {
                    let to_copy = chunk.len().min(buf.len());
                    buf[..to_copy].copy_from_slice(&chunk[..to_copy]);
                    if to_copy < chunk.len() {
                        stream.leftover = chunk[to_copy..].to_vec();
                        stream.leftover_offset = 0;
                    }
                    stream.next_pos += to_copy as u64;
                    self.position += to_copy as u64;
                    self.set_network_state(NetworkState::Streaming);
                    Ok(to_copy)
                }
                None => {
                    stream.eof = true;
                    Ok(0)
                }
            }
        })();

        self.full_stream = Some(stream);
        result
    }

    fn next_full_chunk(&self, stream: &mut FullResponseStream) -> io::Result<Option<Vec<u8>>> {
        let cancel = &self.cancel;
        let res = self.runtime.block_on(async {
            tokio::select! {
                biased;
                _ = cancel.cancelled() => Err(FetchAttemptError::Cancelled),
                chunk = tokio::time::timeout(REQUEST_TIMEOUT, stream.response.chunk()) => {
                    match chunk {
                        Ok(Ok(opt)) => Ok(opt.map(|b| b.to_vec())),
                        Ok(Err(err)) => Err(FetchAttemptError::Transient(BiliError::Network(format!(
                            "HTTP 200 stream read failed: {}",
                            redact_sensitive(&err.without_url().to_string())
                        )))),
                        Err(_) => Err(FetchAttemptError::Transient(BiliError::Network(
                            "HTTP 200 stream read timed out".into(),
                        ))),
                    }
                }
            }
        });
        match res {
            Ok(opt) => Ok(opt),
            Err(FetchAttemptError::Cancelled) => {
                self.set_network_state(NetworkState::Disconnected);
                Err(cancelled_io_error())
            }
            Err(FetchAttemptError::Transient(err)) | Err(FetchAttemptError::Fatal(err)) => {
                self.set_network_state(NetworkState::Exhausted);
                Err(bili_err_to_io(err))
            }
        }
    }

    fn fetch_range_with_retry(&mut self, start: u64, end: u64) -> Result<RangeFetch> {
        let max_retries = self.retry_delays.len();
        let mut last_err: Option<BiliError> = None;

        for attempt in 0..=max_retries {
            if self.cancel.is_cancelled() {
                self.set_network_state(NetworkState::Disconnected);
                return Err(cancelled_bili_error());
            }

            let url = self.urls[self.active_url_idx].clone();
            let attempt_res = self
                .runtime
                .block_on(self.fetch_range_once(&url, start, end));

            match attempt_res {
                Ok(fetch) => return Ok(fetch),
                Err(FetchAttemptError::Cancelled) => {
                    self.set_network_state(NetworkState::Disconnected);
                    return Err(cancelled_bili_error());
                }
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
                    self.set_network_state(NetworkState::Exhausted);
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
                        self.set_network_state(NetworkState::Disconnected);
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
            res = tokio::time::timeout(REQUEST_TIMEOUT, req.send()) => match res {
                Ok(Ok(resp)) => resp,
                Ok(Err(err)) => {
                    return Err(FetchAttemptError::Transient(BiliError::Network(format!(
                        "HTTP Range request failed: {}",
                        redact_sensitive(&err.without_url().to_string())
                    ))));
                }
                Err(_) => {
                    return Err(FetchAttemptError::Transient(BiliError::Network(
                        "HTTP Range request timed out".into(),
                    )));
                }
            },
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

        if status == StatusCode::PARTIAL_CONTENT {
            let requested_len = end.saturating_sub(start).saturating_add(1);
            let max_body_bytes = requested_len.min(self.max_cache_bytes as u64) as usize;
            let bytes = self.read_bounded_body(response, max_body_bytes).await?;
            let total_len = content_range.and_then(|r| r.total_len);
            Ok(RangeFetch::Partial { bytes, total_len })
        } else {
            Ok(RangeFetch::Full {
                response,
                total_len: content_length,
            })
        }
    }

    async fn read_bounded_body(
        &self,
        mut response: reqwest::Response,
        max_bytes: usize,
    ) -> std::result::Result<Vec<u8>, FetchAttemptError> {
        let mut out = Vec::with_capacity(max_bytes.min(64 * 1024));
        while out.len() < max_bytes {
            let chunk = tokio::select! {
                biased;
                _ = self.cancel.cancelled() => return Err(FetchAttemptError::Cancelled),
                res = tokio::time::timeout(REQUEST_TIMEOUT, response.chunk()) => match res {
                    Ok(Ok(Some(c))) => c,
                    Ok(Ok(None)) => break,
                    Ok(Err(err)) => {
                        return Err(FetchAttemptError::Transient(BiliError::Network(format!(
                            "HTTP Range body read failed: {}",
                            redact_sensitive(&err.without_url().to_string())
                        ))));
                    }
                    Err(_) => {
                        return Err(FetchAttemptError::Transient(BiliError::Network(
                            "HTTP Range body read timed out".into(),
                        )));
                    }
                },
            };
            let remaining = max_bytes - out.len();
            let take = chunk.len().min(remaining);
            out.extend_from_slice(&chunk[..take]);
            if take < chunk.len() {
                break;
            }
        }
        Ok(out)
    }
}

impl Read for HttpRangeSource {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if buf.is_empty() {
            return Ok(0);
        }
        if self.cancel.is_cancelled() {
            self.set_network_state(NetworkState::Disconnected);
            return Err(cancelled_io_error());
        }
        if let Some(total) = self.total_len
            && self.position >= total
        {
            return Ok(0);
        }

        if self.full_stream.is_some() {
            return self.read_from_full_stream(buf);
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
            self.set_network_state(NetworkState::Disconnected);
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
        response: reqwest::Response,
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
