//! Seekable HTTP Range `MediaSource` with bounded sliding block cache, retry backoff,
//! backup CDN rotation, and immediate `CancellationToken` abort.

use std::collections::{HashMap, VecDeque};
use std::fmt;
use std::io::{self, Read, Seek, SeekFrom};
use std::time::Duration;

use bilibeats_core::bili::client::{BiliHeaders, redact_sensitive};
use bilibeats_core::error::{BiliError, Result};
use bytes::Bytes;
use http::header::{
    ACCEPT, ACCEPT_LANGUAGE, CONTENT_LENGTH, CONTENT_RANGE, COOKIE, LOCATION, ORIGIN, RANGE,
    REFERER, USER_AGENT,
};
use http::{Method, Request, StatusCode, Uri};
use http_body_util::{BodyExt, Empty};
use hyper::body::Incoming;
use hyper_rustls::{HttpsConnector, HttpsConnectorBuilder};
use hyper_util::client::legacy::Client;
use hyper_util::client::legacy::connect::HttpConnector;
use hyper_util::rt::TokioExecutor;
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
const MAX_REDIRECTS: usize = 10;
const MIN_READ_BUF_BYTES: usize = 8 * 1024;
const MAX_READ_BUF_BYTES: usize = 64 * 1024;
const HTTP2_MAX_FRAME_SIZE: u32 = 16 * 1024;

type HttpClient = Client<HttpsConnector<HttpConnector>, Empty<Bytes>>;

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
    client: HttpClient,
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
    body: Incoming,
    leftover: Bytes,
    leftover_offset: usize,
    next_pos: u64,
    eof: bool,
}

impl FullResponseStream {
    fn buffered_bytes(&self) -> usize {
        self.leftover.len().saturating_sub(self.leftover_offset)
    }

    fn clear_leftover(&mut self) {
        self.leftover = Bytes::new();
        self.leftover_offset = 0;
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

        let block_size = config.block_size.max(1);
        let max_cache_bytes = config.max_cache_bytes.max(block_size);
        let read_buf_size = (max_cache_bytes / 2).clamp(MIN_READ_BUF_BYTES, MAX_READ_BUF_BYTES);

        let mut http_connector = HttpConnector::new();
        http_connector.set_connect_timeout(Some(CONNECT_TIMEOUT));
        http_connector.enforce_http(false);
        // Match `bilibeats-core`'s `reqwest` (`rustls-tls` / `ring`) TLS backend without pulling
        // in `aws-lc-rs` or native OpenSSL.
        #[allow(deprecated)]
        let tls_provider = rustls::crypto::ring::default_provider();
        let https_connector = HttpsConnectorBuilder::new()
            .with_provider_and_webpki_roots(tls_provider)
            .map_err(|err| {
                BiliError::Network(format!(
                    "failed to initialize TLS configuration: {}",
                    redact_sensitive(&err.to_string())
                ))
            })?
            .https_or_http()
            .enable_http1()
            .enable_http2()
            .wrap_connector(http_connector);
        let client = Client::builder(TokioExecutor::new())
            .http1_read_buf_exact_size(read_buf_size)
            .http2_max_frame_size(HTTP2_MAX_FRAME_SIZE)
            .http2_initial_stream_window_size(read_buf_size as u32)
            .http2_initial_connection_window_size((read_buf_size * 2) as u32)
            .build(https_connector);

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

    /// Peek up to `buf.len()` bytes starting at offset 0 without advancing the read
    /// cursor or triggering a re-download on non-seekable `200 OK` streams.
    pub fn peek_initial_bytes(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if buf.is_empty() {
            return Ok(0);
        }
        if self.cancel.is_cancelled() {
            self.set_network_state(NetworkState::Disconnected);
            return Err(cancelled_io_error());
        }

        if let Some(mut stream) = self.full_stream.take() {
            let res = (|| -> io::Result<usize> {
                if stream.next_pos != 0 {
                    return Err(io::Error::new(
                        io::ErrorKind::Unsupported,
                        "cannot peek initial bytes after advancing non-range stream",
                    ));
                }
                while stream.buffered_bytes() < buf.len() && !stream.eof {
                    match self.next_full_chunk(&mut stream)? {
                        Some(chunk) if chunk.is_empty() => continue,
                        Some(chunk) => {
                            if stream.buffered_bytes() == 0 {
                                stream.leftover = chunk;
                                stream.leftover_offset = 0;
                            } else {
                                let start = stream.leftover_offset;
                                let mut combined =
                                    Vec::with_capacity(stream.buffered_bytes() + chunk.len());
                                combined.extend_from_slice(&stream.leftover[start..]);
                                combined.extend_from_slice(&chunk);
                                stream.leftover = Bytes::from(combined);
                                stream.leftover_offset = 0;
                            }
                        }
                        None => {
                            stream.eof = true;
                            break;
                        }
                    }
                }
                let start = stream.leftover_offset;
                let take = stream.buffered_bytes().min(buf.len());
                buf[..take].copy_from_slice(&stream.leftover[start..start + take]);
                Ok(take)
            })();
            self.full_stream = Some(stream);
            return res;
        }

        if self.probe_prefix.len() >= buf.len()
            || (!self.probe_prefix.is_empty()
                && self.total_len == Some(self.probe_prefix.len() as u64))
        {
            let take = self.probe_prefix.len().min(buf.len());
            buf[..take].copy_from_slice(&self.probe_prefix[..take]);
            return Ok(take);
        }

        let saved_pos = self.position;
        self.position = 0;
        let mut filled = 0usize;
        let res = loop {
            if filled >= buf.len() {
                break Ok(filled);
            }
            match self.read(&mut buf[filled..]) {
                Ok(0) => break Ok(filled),
                Ok(n) => filled += n,
                Err(err) => break Err(err),
            }
        };
        self.position = saved_pos;
        res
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
            RangeFetch::Full { body, total_len } => {
                self.total_len = total_len;
                self.seekable = false;
                self.full_stream = Some(FullResponseStream {
                    body,
                    leftover: Bytes::new(),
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
                        stream.clear_leftover();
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
                            stream.leftover = chunk;
                            stream.leftover_offset = drop_n;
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
                    stream.clear_leftover();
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
                        stream.leftover = chunk;
                        stream.leftover_offset = to_copy;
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

    fn next_full_chunk(&self, stream: &mut FullResponseStream) -> io::Result<Option<Bytes>> {
        let cancel = &self.cancel;
        let res = self.runtime.block_on(async {
            tokio::select! {
                biased;
                _ = cancel.cancelled() => Err(FetchAttemptError::Cancelled),
                chunk = tokio::time::timeout(REQUEST_TIMEOUT, next_data_frame(&mut stream.body)) => {
                    match chunk {
                        Ok(Ok(opt)) => Ok(opt),
                        Ok(Err(err)) => Err(FetchAttemptError::Transient(BiliError::Network(format!(
                            "HTTP 200 stream read failed: {}",
                            redact_sensitive(&err.to_string())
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
        let mut current_uri: Uri = url.parse().map_err(|_| {
            FetchAttemptError::Fatal(BiliError::InvalidArgument(format!(
                "invalid stream URL: {}",
                redact_sensitive(url_without_query(url))
            )))
        })?;
        validate_http_scheme(&current_uri)?;
        let mut send_cookie = true;

        let response = 'redirects: {
            for hop in 0..=MAX_REDIRECTS {
                let mut builder = Request::builder()
                    .method(Method::GET)
                    .uri(current_uri.clone())
                    .header(RANGE, format!("bytes={start}-{end}"))
                    .header(ACCEPT, "*/*")
                    .header(USER_AGENT, &self.headers.user_agent)
                    .header(REFERER, &self.headers.referer)
                    .header(ACCEPT_LANGUAGE, &self.headers.accept_language);

                if let Some(origin) = origin_from_referer(&self.headers.referer) {
                    builder = builder.header(ORIGIN, origin);
                }
                if send_cookie
                    && let Some(cookie) = self.headers.cookie.as_deref()
                    && !cookie.is_empty()
                {
                    builder = builder.header(COOKIE, cookie);
                }

                let req = builder.body(Empty::<Bytes>::new()).map_err(|err| {
                    FetchAttemptError::Fatal(BiliError::InvalidArgument(format!(
                        "failed to build HTTP Range request: {}",
                        redact_sensitive(&err.to_string())
                    )))
                })?;

                let resp = tokio::select! {
                    biased;
                    _ = self.cancel.cancelled() => return Err(FetchAttemptError::Cancelled),
                    res = tokio::time::timeout(REQUEST_TIMEOUT, self.client.request(req)) => match res {
                        Ok(Ok(resp)) => resp,
                        Ok(Err(err)) => {
                            return Err(FetchAttemptError::Transient(BiliError::Network(format!(
                                "HTTP Range request failed: {}",
                                redact_sensitive(&err.to_string())
                            ))));
                        }
                        Err(_) => {
                            return Err(FetchAttemptError::Transient(BiliError::Network(
                                "HTTP Range request timed out".into(),
                            )));
                        }
                    },
                };

                if is_redirect_status(resp.status()) {
                    if hop == MAX_REDIRECTS {
                        return Err(FetchAttemptError::Fatal(BiliError::Network(
                            "too many HTTP redirects".into(),
                        )));
                    }
                    let Some(location) = resp.headers().get(LOCATION).and_then(|v| v.to_str().ok())
                    else {
                        return Err(FetchAttemptError::Fatal(BiliError::Network(format!(
                            "HTTP {} redirect missing Location header",
                            resp.status().as_u16()
                        ))));
                    };
                    let next_uri = resolve_redirect_uri(&current_uri, location)?;
                    validate_http_scheme(&next_uri)?;
                    if !same_origin(&current_uri, &next_uri) {
                        send_cookie = false;
                    }
                    current_uri = next_uri;
                    continue;
                }

                break 'redirects resp;
            }
            unreachable!("redirect loop always returns or breaks")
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
                redact_sensitive(url_without_query(&current_uri.to_string()))
            );
            return if is_retryable_status(status) {
                Err(FetchAttemptError::Transient(BiliError::Network(msg)))
            } else {
                Err(FetchAttemptError::Fatal(BiliError::Network(msg)))
            };
        }

        let content_range = match response.headers().get(CONTENT_RANGE) {
            Some(raw) => {
                let raw_str = raw.to_str().map_err(|_| {
                    FetchAttemptError::Fatal(BiliError::Network(
                        "invalid Content-Range header encoding".into(),
                    ))
                })?;
                let parsed = parse_content_range(raw_str).ok_or_else(|| {
                    FetchAttemptError::Fatal(BiliError::Network(format!(
                        "invalid Content-Range header: {raw_str}"
                    )))
                })?;
                Some(parsed)
            }
            None => None,
        };
        let content_length = response
            .headers()
            .get(CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.trim().parse::<u64>().ok());

        let body = response.into_body();
        if status == StatusCode::PARTIAL_CONTENT {
            let Some(range) = content_range else {
                return Err(FetchAttemptError::Fatal(BiliError::Network(
                    "HTTP 206 Partial Content missing Content-Range header".into(),
                )));
            };
            if range.start != Some(start) {
                return Err(FetchAttemptError::Fatal(BiliError::Network(format!(
                    "Content-Range start byte mismatch: expected {start}, got {:?}",
                    range.start
                ))));
            }
            let requested_len = end.saturating_sub(start).saturating_add(1);
            let max_body_bytes = requested_len.min(self.max_cache_bytes as u64) as usize;
            let bytes = self.read_bounded_body(body, max_body_bytes).await?;
            Ok(RangeFetch::Partial {
                bytes,
                total_len: range.total_len,
            })
        } else {
            Ok(RangeFetch::Full {
                body,
                total_len: content_length,
            })
        }
    }

    async fn read_bounded_body(
        &self,
        mut body: Incoming,
        max_bytes: usize,
    ) -> std::result::Result<Vec<u8>, FetchAttemptError> {
        let mut out = Vec::with_capacity(max_bytes.min(64 * 1024));
        while out.len() < max_bytes {
            let chunk = tokio::select! {
                biased;
                _ = self.cancel.cancelled() => return Err(FetchAttemptError::Cancelled),
                res = tokio::time::timeout(REQUEST_TIMEOUT, next_data_frame(&mut body)) => match res {
                    Ok(Ok(Some(c))) => c,
                    Ok(Ok(None)) => break,
                    Ok(Err(err)) => {
                        return Err(FetchAttemptError::Transient(BiliError::Network(format!(
                            "HTTP Range body read failed: {}",
                            redact_sensitive(&err.to_string())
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
        body: Incoming,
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

async fn next_data_frame(body: &mut Incoming) -> std::result::Result<Option<Bytes>, hyper::Error> {
    loop {
        match body.frame().await {
            Some(Ok(frame)) => {
                if let Ok(data) = frame.into_data() {
                    return Ok(Some(data));
                }
            }
            Some(Err(err)) => return Err(err),
            None => return Ok(None),
        }
    }
}

fn validate_http_scheme(uri: &Uri) -> std::result::Result<(), FetchAttemptError> {
    match uri.scheme_str() {
        Some("http") | Some("https") if uri.authority().is_some() => Ok(()),
        _ => Err(FetchAttemptError::Fatal(BiliError::InvalidArgument(
            format!(
                "unsupported stream URL scheme: {}",
                redact_sensitive(url_without_query(&uri.to_string()))
            ),
        ))),
    }
}

fn is_redirect_status(status: StatusCode) -> bool {
    matches!(
        status,
        StatusCode::MOVED_PERMANENTLY
            | StatusCode::FOUND
            | StatusCode::SEE_OTHER
            | StatusCode::TEMPORARY_REDIRECT
            | StatusCode::PERMANENT_REDIRECT
    )
}

fn resolve_redirect_uri(base: &Uri, location: &str) -> std::result::Result<Uri, FetchAttemptError> {
    let trimmed = location.trim();
    let candidate = if trimmed.starts_with("http://") || trimmed.starts_with("https://") {
        trimmed.to_string()
    } else if trimmed.starts_with("//") {
        let scheme = base.scheme_str().unwrap_or("https");
        format!("{scheme}:{trimmed}")
    } else if trimmed.starts_with('/') {
        let scheme = base.scheme_str().unwrap_or("https");
        let auth = base.authority().map(|a| a.as_str()).unwrap_or("");
        format!("{scheme}://{auth}{trimmed}")
    } else {
        let scheme = base.scheme_str().unwrap_or("https");
        let auth = base.authority().map(|a| a.as_str()).unwrap_or("");
        let path = base.path();
        let dir = match path.rfind('/') {
            Some(idx) => &path[..=idx],
            None => "/",
        };
        format!("{scheme}://{auth}{dir}{trimmed}")
    };
    candidate.parse::<Uri>().map_err(|_| {
        FetchAttemptError::Fatal(BiliError::Network(format!(
            "invalid redirect Location URL: {}",
            redact_sensitive(url_without_query(&candidate))
        )))
    })
}

fn same_origin(a: &Uri, b: &Uri) -> bool {
    let scheme_a = a.scheme_str();
    let scheme_b = b.scheme_str();
    if scheme_a != scheme_b {
        return false;
    }
    let default_port = match scheme_a {
        Some("https") => Some(443),
        Some("http") => Some(80),
        _ => None,
    };
    let port_a = a.port_u16().or(default_port);
    let port_b = b.port_u16().or(default_port);
    a.host()
        .zip(b.host())
        .is_some_and(|(ha, hb)| ha.eq_ignore_ascii_case(hb))
        && port_a == port_b
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct ContentRange {
    start: Option<u64>,
    end: Option<u64>,
    total_len: Option<u64>,
}

fn parse_content_range(header: &str) -> Option<ContentRange> {
    let trimmed = header.trim();
    let (unit, rest) = trimmed.split_once(' ')?;
    if !unit.eq_ignore_ascii_case("bytes") {
        return None;
    }
    let (range_part, total_part) = rest.trim().split_once('/')?;
    let total_len = match total_part.trim() {
        "*" => None,
        digits => Some(digits.parse::<u64>().ok()?),
    };
    let range_trimmed = range_part.trim();
    let (start, end) = if range_trimmed == "*" {
        (None, None)
    } else {
        let (start_s, end_s) = range_trimmed.split_once('-')?;
        let s = start_s.trim().parse::<u64>().ok()?;
        let e = end_s.trim().parse::<u64>().ok()?;
        if e < s {
            return None;
        }
        (Some(s), Some(e))
    };
    Some(ContentRange {
        start,
        end,
        total_len,
    })
}

fn origin_from_referer(referer: &str) -> Option<String> {
    let uri: Uri = referer.trim().parse().ok()?;
    let scheme = uri.scheme_str()?;
    let authority = uri.authority()?;
    Some(format!("{scheme}://{authority}"))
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_content_range_validates_bounds_and_star() {
        assert_eq!(
            parse_content_range("bytes 0-65535/100000"),
            Some(ContentRange {
                start: Some(0),
                end: Some(65535),
                total_len: Some(100000),
            })
        );
        assert_eq!(
            parse_content_range("Bytes 128-255/*"),
            Some(ContentRange {
                start: Some(128),
                end: Some(255),
                total_len: None,
            })
        );
        assert_eq!(
            parse_content_range("bytes */1000"),
            Some(ContentRange {
                start: None,
                end: None,
                total_len: Some(1000),
            })
        );
        assert_eq!(parse_content_range("bytes 200-100/1000"), None);
        assert_eq!(parse_content_range("items 0-10/100"), None);
        assert_eq!(parse_content_range("bytes bad/100"), None);
    }
}
