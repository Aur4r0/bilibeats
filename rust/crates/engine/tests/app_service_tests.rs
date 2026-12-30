use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use bilibeats_core::auth::sms::{GeetestChallenge, GeetestResult, SmsSendResult};
use bilibeats_core::bili::api::ResolvedStream;
use bilibeats_core::bili::client::BiliHeaders;
use bilibeats_core::config::{AppConfig, AppPaths};
use bilibeats_core::error::{BiliError, Result};
use bilibeats_core::models::{
    Artist, AudioQuality, AuthStatus, BiliCollection, CollectionKind, FavFolder, LyricLine,
    LyricsDocument, PageInfo, PlayMode, QrLoginInfo, QrPollStatus, Track, TrackId,
};
use bilibeats_core::storage::LibraryStore;
use bilibeats_engine::app_service::{
    AppPreferences, AppService, AppServiceComponents, AuthProvider, CatalogProvider,
    LyricsProvider, ToastCode, ToastLevel,
};
use bilibeats_engine::controller::{
    DecoderLaunchResult, DecoderLauncher, ResolvedTrackSource, TrackResolver,
};
use bilibeats_engine::decoder::{DecodedChunk, DecoderConfig, DecoderEvent, DecoderHandle};
use bilibeats_engine::output::{
    AudioFormat, AudioOutput, ring_buffer_capacity_samples,
};
use bilibeats_engine::queue::PlaybackQueue;
use bilibeats_engine::state::{OutputDeviceState, PlaybackState};
use tokio::sync::{mpsc, watch};

fn make_track(idx: usize, bvid: &str, cid: &str) -> Track {
    Track {
        id: TrackId::new(bvid, cid),
        title: format!("Track {idx}"),
        artist: Artist {
            id: Some("10".into()),
            name: format!("Artist {idx}"),
        },
        duration_secs: 60 + idx as u64,
        cover_url: format!("https://i0.hdslb.com/{idx}.jpg"),
        page_count: 1,
        part_title: None,
    }
}

fn temp_paths(label: &str) -> (tempfile::TempDir, AppPaths) {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join(label);
    let paths = AppPaths {
        config_dir: root.join("config"),
        data_dir: root.join("data"),
        cache_dir: root.join("cache"),
    };
    (dir, paths)
}

struct TestOutput {
    format: AudioFormat,
    capacity: usize,
    samples: Mutex<Vec<f32>>,
    volume: AtomicU64,
    playing: AtomicBool,
    frames_played: AtomicU64,
    device_tx: watch::Sender<OutputDeviceState>,
}

impl TestOutput {
    fn new() -> Self {
        let format = AudioFormat {
            sample_rate: 48_000,
            channels: 2,
        };
        let (device_tx, _) = watch::channel(OutputDeviceState::Ready);
        Self {
            format,
            capacity: ring_buffer_capacity_samples(format.sample_rate, format.channels),
            samples: Mutex::new(Vec::new()),
            volume: AtomicU64::new(1.0_f32.to_bits() as u64),
            playing: AtomicBool::new(false),
            frames_played: AtomicU64::new(0),
            device_tx,
        }
    }
}

impl AudioOutput for TestOutput {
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
        self.volume.store(clamped.to_bits() as u64, Ordering::Release);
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
        self.device_tx.send_replace(OutputDeviceState::Ready);
    }
}

struct TestResolver {
    fail_map: Mutex<HashMap<String, String>>,
    calls: Mutex<Vec<(String, Option<String>, AudioQuality)>>,
}

impl TestResolver {
    fn new() -> Self {
        Self {
            fail_map: Mutex::new(HashMap::new()),
            calls: Mutex::new(Vec::new()),
        }
    }

    fn fail_bvid(&self, bvid: &str, msg: &str) {
        self.fail_map
            .lock()
            .unwrap()
            .insert(bvid.to_string(), msg.to_string());
    }

    fn calls(&self) -> Vec<(String, Option<String>, AudioQuality)> {
        self.calls.lock().unwrap().clone()
    }
}

#[async_trait]
impl TrackResolver for TestResolver {
    async fn resolve(&self, bvid: &str, quality: AudioQuality) -> Result<ResolvedTrackSource> {
        self.resolve_with_cid(bvid, None, quality).await
    }

    async fn resolve_with_cid(
        &self,
        bvid: &str,
        cid: Option<&str>,
        quality: AudioQuality,
    ) -> Result<ResolvedTrackSource> {
        self.calls
            .lock()
            .unwrap()
            .push((bvid.to_string(), cid.map(ToOwned::to_owned), quality));
        if let Some(err) = self.fail_map.lock().unwrap().get(bvid) {
            return Err(BiliError::Upstream(err.clone()));
        }
        Ok(ResolvedTrackSource {
            track: Track {
                id: TrackId::new(bvid, cid.unwrap_or("0")),
                title: format!("Resolved {bvid}"),
                artist: Artist {
                    id: None,
                    name: "Tester".into(),
                },
                duration_secs: 90,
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
                size_bytes: Some(4096),
                headers: BiliHeaders {
                    user_agent: "test".into(),
                    referer: "https://www.bilibili.com/".into(),
                    accept_language: "zh-CN".into(),
                    cookie: None,
                },
            },
        })
    }
}

struct AutoEosLauncher {
    launches: AtomicUsize,
    output: Arc<TestOutput>,
}

impl AutoEosLauncher {
    fn new(output: Arc<TestOutput>) -> Self {
        Self {
            launches: AtomicUsize::new(0),
            output,
        }
    }
}

impl DecoderLauncher for AutoEosLauncher {
    fn launch(&self, config: DecoderConfig) -> DecoderLaunchResult {
        self.launches.fetch_add(1, Ordering::SeqCst);
        let (cmd_tx, _cmd_rx) = mpsc::channel(4);
        let (event_tx, event_rx) = mpsc::channel(8);
        let output = self.output.clone();
        let cancel = config.cancel.clone();
        tokio::spawn(async move {
            let _ = event_tx
                .send(DecoderEvent::Chunk(DecodedChunk {
                    samples_f32_interleaved: vec![0.25; 16],
                    channels: 2,
                    sample_rate: 48_000,
                    position_ms: 0,
                }))
                .await;
            tokio::time::sleep(Duration::from_millis(20)).await;
            if cancel.is_cancelled() {
                return;
            }
            // Drain output so controller EOS finishes promptly.
            output.clear();
            let _ = event_tx.send(DecoderEvent::EndOfStream).await;
        });
        DecoderLaunchResult {
            handle: Some(DecoderHandle::from_channel(cmd_tx, config.cancel)),
            events: event_rx,
        }
    }
}

struct MockLyrics {
    delays: Mutex<HashMap<String, Duration>>,
    docs: Mutex<HashMap<String, LyricsDocument>>,
}

impl MockLyrics {
    fn new() -> Self {
        Self {
            delays: Mutex::new(HashMap::new()),
            docs: Mutex::new(HashMap::new()),
        }
    }

    fn set(&self, bvid: &str, delay: Duration, text: &str) {
        self.delays.lock().unwrap().insert(bvid.to_string(), delay);
        self.docs.lock().unwrap().insert(
            bvid.to_string(),
            LyricsDocument {
                source: "mock".into(),
                lines: vec![LyricLine {
                    time_ms: 0,
                    text: text.into(),
                    translation: None,
                    words: Vec::new(),
                }],
                offset_ms: 0,
            },
        );
    }
}

#[async_trait]
impl LyricsProvider for MockLyrics {
    async fn fetch_lyrics(&self, track: &Track, offset_ms: i64) -> Result<Option<LyricsDocument>> {
        let delay = self
            .delays
            .lock()
            .unwrap()
            .get(&track.id.bvid)
            .copied()
            .unwrap_or(Duration::ZERO);
        if !delay.is_zero() {
            tokio::time::sleep(delay).await;
        }
        let doc = self
            .docs
            .lock()
            .unwrap()
            .get(&track.id.bvid)
            .cloned()
            .map(|mut d| {
                d.offset_ms = offset_ms;
                d
            });
        Ok(doc)
    }
}

struct MockCatalog;

#[async_trait]
impl CatalogProvider for MockCatalog {
    async fn search_tracks(&self, keyword: &str, page: u32) -> Result<Vec<Track>> {
        Ok(vec![make_track(
            page as usize,
            &format!("BV1SEARCH{page}"),
            keyword,
        )])
    }

    async fn lookup_bvid(&self, bvid: &str) -> Result<(Track, Vec<PageInfo>)> {
        let track = make_track(1, bvid, "101");
        let pages = vec![
            PageInfo {
                page: 1,
                cid: "101".into(),
                part: "P1".into(),
                duration_secs: 60,
            },
            PageInfo {
                page: 2,
                cid: "102".into(),
                part: "P2".into(),
                duration_secs: 90,
            },
        ];
        Ok((track, pages))
    }

    async fn fetch_toplist(&self) -> Result<Vec<Track>> {
        Ok(vec![make_track(1, "BV1TOP1", "201")])
    }

    async fn fetch_region_rcmd(&self, page: u32, _count: u32) -> Result<Vec<Track>> {
        Ok(vec![make_track(page as usize, &format!("BV1RCMD{page}"), "301")])
    }

    async fn fetch_related_tracks(&self, _bvid: &str) -> Result<Vec<Track>> {
        let dup = make_track(1, "BV1REL1", "401");
        Ok(vec![dup.clone(), dup, make_track(2, "BV1REL2", "402")])
    }

    async fn search_collections(&self, _keyword: &str, _page: u32) -> Result<Vec<BiliCollection>> {
        let t = make_track(1, "BV1COL1", "501");
        Ok(vec![BiliCollection {
            id: "season:1".into(),
            kind: CollectionKind::UgcSeason,
            title: "Col".into(),
            owner: t.artist.clone(),
            cover_url: t.cover_url.clone(),
            tracks: vec![t],
        }])
    }

    async fn fetch_fav_folders(&self, uid: i64) -> Result<Vec<FavFolder>> {
        Ok(vec![FavFolder {
            id: 99,
            mid: uid,
            title: "Fav".into(),
            media_count: 2,
            is_season: false,
        }])
    }

    async fn fetch_fav_items(
        &self,
        folder: &FavFolder,
        _page: u32,
        _page_size: u32,
    ) -> Result<(Vec<Track>, bool)> {
        assert!(folder.is_season, "expected full FavFolder passed through");
        Ok((vec![make_track(1, "BV1FAV1", "601")], true))
    }
}

struct MockAuth {
    degraded: AtomicBool,
    poll_status: Mutex<QrPollStatus>,
    logged_in: AtomicBool,
}

impl MockAuth {
    fn new() -> Self {
        Self {
            degraded: AtomicBool::new(false),
            poll_status: Mutex::new(QrPollStatus::Waiting),
            logged_in: AtomicBool::new(false),
        }
    }
}

#[async_trait]
impl AuthProvider for MockAuth {
    async fn start_qr_login(&self) -> Result<QrLoginInfo> {
        Ok(QrLoginInfo {
            url: "https://passport.bilibili.com/scan?qrcode_key=secret_qr_1".into(),
            qrcode_key: "secret_qr_1".into(),
        })
    }

    async fn poll_qr_login(&self, _qrcode_key: &str) -> Result<QrPollStatus> {
        let st = *self.poll_status.lock().unwrap();
        if st == QrPollStatus::Success {
            self.logged_in.store(true, Ordering::SeqCst);
        }
        Ok(st)
    }

    async fn restore_session(&self) -> Result<AuthStatus> {
        if self.degraded.load(Ordering::SeqCst) {
            return Err(BiliError::CredentialStoreUnavailable(
                "keyring unavailable SESSDATA=secret_tok".into(),
            ));
        }
        if self.logged_in.load(Ordering::SeqCst) {
            Ok(AuthStatus {
                logged_in: true,
                uid: Some("4242".into()),
                username: Some("BiliUser".into()),
                avatar_url: Some("https://i0.hdslb.com/avatar.jpg".into()),
                degraded_reason: None,
            })
        } else {
            Ok(AuthStatus::default())
        }
    }

    async fn logout(&self) -> Result<()> {
        self.logged_in.store(false, Ordering::SeqCst);
        Ok(())
    }

    async fn start_sms_captcha(&self) -> Result<GeetestChallenge> {
        Ok(GeetestChallenge {
            token: "tok_sms".into(),
            gt: "gt_sms".into(),
            challenge: "chal_sms".into(),
        })
    }

    async fn run_sms_geetest(&self, challenge: &GeetestChallenge) -> Result<GeetestResult> {
        Ok(GeetestResult {
            challenge: challenge.challenge.clone(),
            validate: "val_sms".into(),
            seccode: "sec_sms|jordan".into(),
        })
    }

    async fn send_sms_code(
        &self,
        _country_cid: &str,
        _phone: &str,
        _challenge: &GeetestChallenge,
        _result: &GeetestResult,
    ) -> Result<SmsSendResult> {
        Ok(SmsSendResult {
            captcha_key: "ck_sms".into(),
        })
    }

    async fn submit_sms_login(
        &self,
        _country_cid: &str,
        _phone: &str,
        _code: &str,
        _captcha_key: &str,
    ) -> Result<AuthStatus> {
        self.logged_in.store(true, Ordering::SeqCst);
        Ok(AuthStatus {
            logged_in: true,
            uid: Some("4242".into()),
            username: Some("SmsUser".into()),
            avatar_url: Some("https://i0.hdslb.com/sms.jpg".into()),
            degraded_reason: None,
        })
    }
}

fn build_service(
    label: &str,
    resolver: Arc<TestResolver>,
    output: Arc<TestOutput>,
    launcher: Arc<dyn DecoderLauncher>,
    lyrics: Arc<MockLyrics>,
    auth: Arc<MockAuth>,
) -> (tempfile::TempDir, AppPaths, AppService) {
    let (dir, paths) = temp_paths(label);
    let config = AppConfig::load_or_default(&paths).unwrap();
    let store = LibraryStore::open_in_memory().unwrap();
    let svc = AppService::new_for_test(AppServiceComponents {
        paths: paths.clone(),
        config,
        store,
        resolver,
        output,
        launcher,
        catalog: Arc::new(MockCatalog),
        lyrics,
        auth,
        rt_handle: tokio::runtime::Handle::current(),
    })
    .unwrap();
    (dir, paths, svc)
}

#[test]
fn playback_queue_modes_shuffle_enqueue_remove_and_clear() {
    let mut q = PlaybackQueue::new();
    let t0 = make_track(0, "BV0", "1");
    let t1 = make_track(1, "BV1", "2");
    let t2 = make_track(2, "BV2", "3");

    q.replace(vec![t0.clone(), t1.clone(), t2.clone()], 0);
    assert_eq!(q.current_index(), Some(0));
    assert_eq!(q.next_index(), Some(1));
    assert_eq!(q.prev_index(), None);

    q.set_current_index(Some(2));
    assert_eq!(q.next_index(), None);
    assert_eq!(q.prev_index(), Some(1));

    q.set_play_mode(PlayMode::LoopAll);
    assert_eq!(q.next_index(), Some(0));
    q.set_current_index(Some(0));
    assert_eq!(q.prev_index(), Some(2));

    q.set_play_mode(PlayMode::LoopOne);
    assert_eq!(q.next_index(), Some(0));
    assert_eq!(q.prev_index(), Some(0));
    assert_eq!(q.manual_next_index(), Some(1));
    assert_eq!(q.manual_prev_index(), Some(2));

    q.set_play_mode(PlayMode::Shuffle);
    q.shuffle_with_seed(12345);
    assert_eq!(q.current_index(), Some(0));
    let mut seen = vec![0];
    for _ in 0..2 {
        let nxt = q.next_index().unwrap();
        seen.push(nxt);
        q.set_current_index(Some(nxt));
    }
    seen.sort();
    assert_eq!(seen, vec![0, 1, 2]);

    // Enqueue adds new track without dropping existing items.
    let t3 = make_track(3, "BV3", "4");
    let new_idx = q.enqueue(t3.clone());
    assert_eq!(new_idx, 3);
    assert_eq!(q.len(), 4);

    // Removing index before current shifts current_index down by 1.
    q.set_play_mode(PlayMode::Sequential);
    q.set_current_index(Some(2));
    let removed = q.remove_at(0).unwrap();
    assert_eq!(removed.id, t0.id);
    assert_eq!(q.current_index(), Some(1));
    assert_eq!(q.current_track().unwrap().id, t2.id);

    // Clear resets queue completely.
    q.clear();
    assert!(q.is_empty());
    assert_eq!(q.current_index(), None);
    assert_eq!(q.next_index(), None);
}

#[tokio::test]
async fn app_service_auto_advances_sequential_loop_all_and_loop_one() {
    let output = Arc::new(TestOutput::new());
    let resolver = Arc::new(TestResolver::new());
    let launcher = Arc::new(AutoEosLauncher::new(output.clone()));
    let (_dir, _paths, svc) = build_service(
        "auto-advance",
        resolver.clone(),
        output.clone(),
        launcher.clone(),
        Arc::new(MockLyrics::new()),
        Arc::new(MockAuth::new()),
    );

    let t0 = make_track(0, "BV_A0", "10");
    let t1 = make_track(1, "BV_A1", "20");

    // Sequential: plays t0 -> t1 -> stops.
    svc.set_play_mode(PlayMode::Sequential).unwrap();
    svc.play_queue(vec![t0.clone(), t1.clone()], 0).unwrap();

    let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
    loop {
        if resolver.calls().len() >= 2 && launcher.launches.load(Ordering::SeqCst) >= 2 {
            break;
        }
        assert!(tokio::time::Instant::now() < deadline, "did not auto-advance to t1");
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    tokio::time::sleep(Duration::from_millis(120)).await;
    assert_eq!(resolver.calls().len(), 2, "sequential must stop after last track");
    assert_eq!(resolver.calls()[0].1.as_deref(), Some("10"));
    assert_eq!(resolver.calls()[1].1.as_deref(), Some("20"));

    // LoopAll: wraps from t1 back to t0 automatically.
    svc.set_play_mode(PlayMode::LoopAll).unwrap();
    svc.play_queue(vec![t0.clone(), t1.clone()], 0).unwrap();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
    while resolver.calls().len() < 5 {
        assert!(
            tokio::time::Instant::now() < deadline,
            "LoopAll did not wrap from t1 back to t0; got {:?}",
            resolver.calls()
        );
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    assert_eq!(resolver.calls()[2].0, "BV_A0");
    assert_eq!(resolver.calls()[3].0, "BV_A1");
    assert_eq!(resolver.calls()[4].0, "BV_A0");

    // LoopOne: replays same track automatically.
    svc.set_play_mode(PlayMode::LoopOne).unwrap();
    svc.play_queue(vec![t0.clone(), t1.clone()], 1).unwrap();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
    let baseline = resolver.calls().len();
    while resolver.calls().len() < baseline + 2 {
        assert!(tokio::time::Instant::now() < deadline, "LoopOne did not replay t1");
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    let tail = resolver.calls();
    assert_eq!(tail[baseline].0, "BV_A1");
    assert_eq!(tail[baseline + 1].0, "BV_A1");
    svc.stop_playback().unwrap();
}

#[tokio::test]
async fn app_service_caps_consecutive_error_skips_at_five_and_redacts_toasts() {
    let output = Arc::new(TestOutput::new());
    let resolver = Arc::new(TestResolver::new());
    for i in 0..7 {
        resolver.fail_bvid(
            &format!("BV_FAIL{i}"),
            &format!("boom SESSDATA=secret_sess_{i} qrcode_key=qr_secret_{i}"),
        );
    }
    let (_dir, _paths, svc) = build_service(
        "five-error-cap",
        resolver.clone(),
        output.clone(),
        Arc::new(AutoEosLauncher::new(output)),
        Arc::new(MockLyrics::new()),
        Arc::new(MockAuth::new()),
    );

    let mut toast_rx = svc.subscribe_toasts();
    let queue: Vec<Track> = (0..7)
        .map(|i| make_track(i, &format!("BV_FAIL{i}"), &i.to_string()))
        .collect();

    svc.set_play_mode(PlayMode::Sequential).unwrap();
    svc.play_queue(queue, 0).unwrap();

    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(
        resolver.calls().len(),
        5,
        "must stop auto-skipping after exactly 5 consecutive errors, got {:?}",
        resolver.calls()
    );

    let mut toasts = Vec::new();
    while let Ok(t) = toast_rx.try_recv() {
        toasts.push(t);
    }
    assert!(!toasts.is_empty(), "expected error toast events");
    for toast in &toasts {
        assert_eq!(toast.level, ToastLevel::Error);
        assert!(
            matches!(
                toast.code,
                ToastCode::TrackSkippedOnError | ToastCode::ConsecutiveErrorsStopped
            ),
            "unexpected toast code: {:?}",
            toast.code
        );
        assert!(toast.message.is_empty());
        let detail = toast.detail.as_deref().unwrap_or_default();
        assert!(!detail.contains("secret_sess_"));
        assert!(!detail.contains("qr_secret_"));
        assert!(detail.contains("<redacted>"));
    }
    let stopped = toasts.last().expect("expected final stopped toast");
    assert_eq!(stopped.code, ToastCode::ConsecutiveErrorsStopped);
    assert_eq!(stopped.count, Some(5));
}

#[tokio::test]
async fn app_service_resets_consecutive_errors_after_successful_play() {
    let output = Arc::new(TestOutput::new());
    let resolver = Arc::new(TestResolver::new());
    for i in [0, 1, 2, 3, 5, 6] {
        resolver.fail_bvid(&format!("BV_MIX{i}"), "transient fail");
    }
    // Track 4 succeeds -> resets consecutive error counter so tracks 5 and 6 also attempt.
    let (_dir, _paths, svc) = build_service(
        "reset-error-cap",
        resolver.clone(),
        output.clone(),
        Arc::new(AutoEosLauncher::new(output.clone())),
        Arc::new(MockLyrics::new()),
        Arc::new(MockAuth::new()),
    );

    let queue: Vec<Track> = (0..7)
        .map(|i| make_track(i, &format!("BV_MIX{i}"), &i.to_string()))
        .collect();
    svc.play_queue(queue, 0).unwrap();

    let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
    while resolver.calls().len() < 7 {
        assert!(
            tokio::time::Instant::now() < deadline,
            "expected counter reset after BV_MIX4 TrackOutcome::Ended so all 7 tracks run; got {:?}",
            resolver.calls()
        );
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
}

struct PlayThenFailLauncher;

impl DecoderLauncher for PlayThenFailLauncher {
    fn launch(&self, config: DecoderConfig) -> DecoderLaunchResult {
        let (cmd_tx, _cmd_rx) = mpsc::channel(4);
        let (event_tx, event_rx) = mpsc::channel(8);
        tokio::spawn(async move {
            let _ = event_tx
                .send(DecoderEvent::Chunk(DecodedChunk {
                    samples_f32_interleaved: vec![0.25; 16],
                    channels: 2,
                    sample_rate: 48_000,
                    position_ms: 0,
                }))
                .await;
            tokio::time::sleep(Duration::from_millis(15)).await;
            let _ = event_tx
                .send(DecoderEvent::Error(BiliError::Playback(
                    "mid-stream decode failure".into(),
                )))
                .await;
        });
        DecoderLaunchResult {
            handle: Some(DecoderHandle::from_channel(cmd_tx, config.cancel)),
            events: event_rx,
        }
    }
}

#[tokio::test]
async fn app_service_playing_then_error_does_not_reset_five_error_cap() {
    let output = Arc::new(TestOutput::new());
    let resolver = Arc::new(TestResolver::new());
    let (_dir, _paths, svc) = build_service(
        "play-then-fail-cap",
        resolver.clone(),
        output,
        Arc::new(PlayThenFailLauncher),
        Arc::new(MockLyrics::new()),
        Arc::new(MockAuth::new()),
    );

    let queue: Vec<Track> = (0..7)
        .map(|i| make_track(i, &format!("BV_PF{i}"), &i.to_string()))
        .collect();
    svc.set_play_mode(PlayMode::Sequential).unwrap();
    svc.play_queue(queue, 0).unwrap();

    tokio::time::sleep(Duration::from_millis(400)).await;
    assert_eq!(
        resolver.calls().len(),
        5,
        "mid-stream failures after Playing must still hit the 5-consecutive-error cap; got {:?}",
        resolver.calls()
    );
}

#[tokio::test]
async fn app_service_config_and_play_mutations_are_transactional_on_error() {
    let output = Arc::new(TestOutput::new());
    let resolver = Arc::new(TestResolver::new());
    let (_dir, paths, svc) = build_service(
        "transactional",
        resolver.clone(),
        output.clone(),
        Arc::new(AutoEosLauncher::new(output.clone())),
        Arc::new(MockLyrics::new()),
        Arc::new(MockAuth::new()),
    );

    let initial_prefs = svc.preferences();
    assert!((output.volume() - initial_prefs.volume).abs() < 1e-4);

    // Replace config.toml path with a directory so AppConfig::save fails atomically.
    std::fs::create_dir_all(paths.config_file()).unwrap();

    assert!(svc.set_volume(0.2).is_err());
    assert!((svc.preferences().volume - initial_prefs.volume).abs() < 1e-4);
    assert!((output.volume() - initial_prefs.volume).abs() < 1e-4);

    assert!(svc.set_play_mode(PlayMode::Shuffle).is_err());
    assert_eq!(svc.preferences().play_mode, initial_prefs.play_mode);
    assert_eq!(
        svc.subscribe_queue().recv().await.unwrap().play_mode,
        initial_prefs.play_mode
    );

    assert!(
        svc.update_preferences(AppPreferences {
            theme_mode: "dark".into(),
            locale: "en".into(),
            motion_mode: "reduced".into(),
            audio_quality: AudioQuality::HiRes,
            volume: 0.3,
            play_mode: PlayMode::LoopAll,
        })
        .is_err()
    );
    assert_eq!(svc.preferences(), initial_prefs);
    assert!((output.volume() - initial_prefs.volume).abs() < 1e-4);
    assert_eq!(
        svc.subscribe_queue().recv().await.unwrap().play_mode,
        initial_prefs.play_mode
    );

    // Failed play_track / play_queue with empty bvid must preserve active state & queue.
    let valid = make_track(0, "BV_GOOD", "1");
    svc.play_track(valid.clone()).unwrap();
    let invalid = make_track(1, "   ", "2");
    assert!(svc.play_track(invalid.clone()).is_err());
    assert!(svc.play_queue(vec![invalid], 0).is_err());
    let snap = svc.subscribe_queue().recv().await.unwrap();
    assert_eq!(snap.items.len(), 1);
    assert_eq!(snap.items[0].id, valid.id);
    assert_eq!(snap.current_index, Some(0));
}

#[tokio::test]
async fn app_service_likes_recent_and_stale_lyrics_protection() {
    let output = Arc::new(TestOutput::new());
    let resolver = Arc::new(TestResolver::new());
    let lyrics = Arc::new(MockLyrics::new());
    lyrics.set("BV_SLOW", Duration::from_millis(200), "stale lyrics A");
    lyrics.set("BV_FAST", Duration::from_millis(10), "fresh lyrics B");

    let (_dir, _paths, svc) = build_service(
        "likes-lyrics",
        resolver,
        output.clone(),
        Arc::new(AutoEosLauncher::new(output)),
        lyrics,
        Arc::new(MockAuth::new()),
    );

    let t_a = make_track(1, "BV_SLOW", "11");
    let t_b = make_track(2, "BV_FAST", "22");

    assert!(svc.toggle_like(t_a.clone()).unwrap());
    assert_eq!(svc.list_liked().unwrap(), vec![t_a.clone()]);
    assert!(!svc.toggle_like(t_a.clone()).unwrap());
    assert!(svc.list_liked().unwrap().is_empty());

    svc.play_track(t_a.clone()).unwrap();
    tokio::time::sleep(Duration::from_millis(20)).await;
    svc.play_track(t_b.clone()).unwrap();

    tokio::time::sleep(Duration::from_millis(300)).await;
    let doc = svc.current_lyrics().expect("lyrics for BV_FAST");
    assert_eq!(doc.lines[0].text, "fresh lyrics B");

    let recent = svc.list_recent(10).unwrap();
    assert_eq!(recent[0].id, t_b.id);
    assert_eq!(recent[1].id, t_a.id);
}

#[tokio::test]
async fn app_service_persists_preferences_and_handles_auth_catalog() {
    let output = Arc::new(TestOutput::new());
    let resolver = Arc::new(TestResolver::new());
    let auth = Arc::new(MockAuth::new());
    let (_dir, paths, svc) = build_service(
        "prefs-auth",
        resolver.clone(),
        output.clone(),
        Arc::new(AutoEosLauncher::new(output.clone())),
        Arc::new(MockLyrics::new()),
        auth.clone(),
    );

    // Partial legacy config compatibility check.
    std::fs::create_dir_all(&paths.config_dir).unwrap();
    std::fs::write(paths.config_file(), "preferred_quality = \"hi_res\"\n").unwrap();
    let loaded = AppConfig::load_or_default(&paths).unwrap();
    assert_eq!(loaded.preferred_quality, AudioQuality::HiRes);
    assert_eq!(loaded.theme_mode, "system");
    assert_eq!(loaded.locale, "system");
    assert_eq!(loaded.motion_mode, "immersive");
    assert_eq!(loaded.volume, 1.0);

    let updated = svc
        .update_preferences(AppPreferences {
            theme_mode: "dark".into(),
            locale: "en".into(),
            motion_mode: "reduced".into(),
            audio_quality: AudioQuality::HiRes,
            volume: 0.42,
            play_mode: PlayMode::LoopAll,
        })
        .unwrap();
    assert_eq!(updated.theme_mode, "dark");
    assert!((output.volume() - 0.42).abs() < 1e-4);

    let saved = AppConfig::load_or_default(&paths).unwrap();
    assert_eq!(saved.theme_mode, "dark");
    assert_eq!(saved.locale, "en");
    assert_eq!(saved.motion_mode, "reduced");
    assert_eq!(saved.preferred_quality, AudioQuality::HiRes);
    assert_eq!(saved.default_play_mode, PlayMode::LoopAll);
    assert!((saved.volume - 0.42).abs() < 1e-4);

    // Invalid theme_mode rejected cleanly.
    assert!(
        svc.update_preferences(AppPreferences {
            theme_mode: "neon".into(),
            ..updated
        })
        .is_err()
    );

    // Catalog delegation.
    let results = svc.search_tracks("music".into(), 2).await.unwrap();
    assert_eq!(results.len(), 1);
    assert_eq!(results[0].id.bvid, "BV1SEARCH2");
    let (_, pages) = svc.lookup_bvid("BV1LOOKUP".into()).await.unwrap();
    assert_eq!(pages.len(), 2);

    // QR Auth flow + degraded credential store redaction.
    let qr = svc.start_qr_login().await.unwrap();
    assert_eq!(qr.qrcode_key, "secret_qr_1");
    *auth.poll_status.lock().unwrap() = QrPollStatus::Success;
    let (poll, status) = svc.poll_qr_login(qr.qrcode_key).await.unwrap();
    assert_eq!(poll, QrPollStatus::Success);
    assert!(status.logged_in);
    assert_eq!(svc.auth_status().uid.as_deref(), Some("4242"));

    let out = svc.logout().await.unwrap();
    assert!(!out.logged_in);

    auth.degraded.store(true, Ordering::SeqCst);
    let degraded = svc.restore_session().await.unwrap();
    assert!(!degraded.logged_in);
    let reason = degraded.degraded_reason.unwrap();
    assert!(!reason.contains("secret_tok"));
}

#[tokio::test]
async fn app_service_queue_commands_and_subscribers_emit_snapshots() {
    let output = Arc::new(TestOutput::new());
    let resolver = Arc::new(TestResolver::new());
    let (_dir, _paths, svc) = build_service(
        "queue-cmds",
        resolver.clone(),
        output.clone(),
        Arc::new(AutoEosLauncher::new(output)),
        Arc::new(MockLyrics::new()),
        Arc::new(MockAuth::new()),
    );

    let mut queue_rx = svc.subscribe_queue();
    let mut lyrics_rx = svc.subscribe_lyrics();
    let mut auth_rx = svc.subscribe_auth();
    let mut states_rx = svc.subscribe_states();
    let mut clock_rx = svc.subscribe_clock();

    assert!(queue_rx.recv().await.unwrap().items.is_empty());
    assert!(lyrics_rx.recv().await.unwrap().is_none());
    assert!(!auth_rx.recv().await.unwrap().logged_in);
    assert_eq!(states_rx.recv().await.unwrap().playback, PlaybackState::Idle);
    assert!(!clock_rx.recv().await.unwrap().is_playing);

    let t0 = make_track(0, "BV_Q0", "1");
    let t1 = make_track(1, "BV_Q1", "2");
    svc.enqueue_track(t0.clone()).unwrap();
    svc.enqueue_track(t1.clone()).unwrap();
    assert_eq!(svc.subscribe_queue().recv().await.unwrap().items.len(), 2);

    svc.play_queue_index(1).unwrap();
    svc.remove_queue_index(0).unwrap();
    let snap = svc.subscribe_queue().recv().await.unwrap();
    assert_eq!(snap.items.len(), 1);
    assert_eq!(snap.current_index, Some(0));
    assert_eq!(snap.items[0].id, t1.id);

    svc.clear_queue().unwrap();
    assert!(svc.subscribe_queue().recv().await.unwrap().items.is_empty());

    // Removing the currently active track from a 3-item queue clears current_index to None
    // and leaves a subsequent next_track() starting cleanly at index 0.
    let t2 = make_track(2, "BV_Q2", "3");
    svc.play_queue(vec![t0.clone(), t1.clone(), t2.clone()], 1)
        .unwrap();
    svc.remove_queue_index(1).unwrap();
    let snap = svc.subscribe_queue().recv().await.unwrap();
    assert_eq!(snap.items.len(), 2);
    assert_eq!(snap.items[0].id, t0.id);
    assert_eq!(snap.items[1].id, t2.id);
    assert_eq!(snap.current_index, None);

    svc.next_track().unwrap();
    let after_next = svc.subscribe_queue().recv().await.unwrap();
    assert_eq!(after_next.current_index, Some(0));
    assert_eq!(after_next.items[0].id, t0.id);
}

#[tokio::test]
async fn app_service_m2_playlists_collections_lyric_offset_queue_restore_roaming_stats_and_sms() {
    let output = Arc::new(TestOutput::new());
    let resolver = Arc::new(TestResolver::new());
    let lyrics = Arc::new(MockLyrics::new());
    lyrics.set("BV_LYR", Duration::from_millis(5), "offset line");
    let auth = Arc::new(MockAuth::new());
    let (_dir, _paths, svc) = build_service(
        "m2-full",
        resolver,
        output.clone(),
        Arc::new(AutoEosLauncher::new(output)),
        lyrics,
        auth.clone(),
    );

    // 1. Playlist CRUD + move between playlists
    let pl_a = svc.create_playlist("歌单 A".into()).unwrap();
    let pl_b = svc.create_playlist("歌单 B".into()).unwrap();
    let t0 = make_track(0, "BV_LYR", "100");
    let t1 = make_track(1, "BV_MOVE", "101");
    assert!(svc.add_to_playlist(pl_a.id, t0.clone()).unwrap());
    assert!(svc.add_to_playlist(pl_a.id, t1.clone()).unwrap());
    assert_eq!(svc.playlist_tracks(pl_a.id).unwrap().len(), 2);
    assert!(svc.move_track_between_playlists(pl_a.id, pl_b.id, t1.clone()).unwrap());
    assert_eq!(svc.playlist_tracks(pl_a.id).unwrap(), vec![t0.clone()]);
    assert_eq!(svc.playlist_tracks(pl_b.id).unwrap(), vec![t1.clone()]);
    let renamed = svc.rename_playlist(pl_b.id, "歌单 B2".into()).unwrap();
    assert_eq!(renamed.name, "歌单 B2");
    assert!(svc.remove_from_playlist(pl_b.id, t1.id.bvid.clone(), t1.id.cid.clone()).unwrap());
    assert!(svc.playlist_tracks(pl_b.id).unwrap().is_empty());
    svc.delete_playlist(pl_b.id).unwrap();
    assert!(svc.list_playlists().unwrap().iter().all(|p| p.id != pl_b.id));

    // 2. Saved collections toggle/list/remove
    let col = BiliCollection {
        id: "season:42".into(),
        kind: CollectionKind::UgcSeason,
        title: "合集".into(),
        owner: t0.artist.clone(),
        cover_url: t0.cover_url.clone(),
        tracks: vec![t0.clone()],
    };
    assert!(svc.toggle_saved_collection(col.clone()).unwrap());
    assert_eq!(svc.list_saved_collections().unwrap(), vec![col.clone()]);
    assert!(svc.remove_saved_collection("season:42".into()).unwrap());
    assert!(svc.list_saved_collections().unwrap().is_empty());

    // 3. Lyric offset clamp + live emission + persistence on next play
    let mut lyrics_rx = svc.subscribe_lyrics();
    svc.play_track(t0.clone()).unwrap();
    tokio::time::sleep(Duration::from_millis(60)).await;
    // Drain earlier initial/cleared/fetched emissions.
    while lyrics_rx.try_recv().is_ok() {}
    assert_eq!(
        svc.set_lyric_offset(t0.id.bvid.clone(), t0.id.cid.clone(), 25_000)
            .unwrap(),
        10_000
    );
    assert_eq!(svc.current_lyrics().unwrap().offset_ms, 10_000);
    assert_eq!(lyrics_rx.recv().await.unwrap().unwrap().offset_ms, 10_000);
    assert_eq!(
        svc.set_lyric_offset(t0.id.bvid.clone(), t0.id.cid.clone(), -500)
            .unwrap(),
        -500
    );
    assert_eq!(svc.current_lyrics().unwrap().offset_ms, -500);
    assert_eq!(lyrics_rx.recv().await.unwrap().unwrap().offset_ms, -500);

    // 4. Listening stats recorded after AutoEosLauncher finishes playback
    let stats = svc.get_listening_stats().unwrap();
    assert!(stats.total_plays >= 1);

    // 5. Queue snapshot restore without auto-play (and no-op when non-empty)
    let saved_queue = svc.subscribe_queue().recv().await.unwrap();
    assert!(!saved_queue.items.is_empty());
    svc.stop_playback().unwrap();
    let noop = svc.restore_queue_snapshot().unwrap();
    assert_eq!(noop.items.len(), saved_queue.items.len());

    // 6. Discovery & Favorites pass-through
    let toplist = svc.fetch_toplist().await.unwrap();
    assert!(!toplist.is_empty());
    let rcmd = svc.fetch_region_rcmd(1, 20).await.unwrap();
    assert!(!rcmd.is_empty());
    let related = svc.fetch_related_tracks("BV_SEED".into()).await.unwrap();
    assert!(!related.is_empty());
    let collections = svc.search_collections("music".into(), 1).await.unwrap();
    assert!(!collections.is_empty());
    let folders = svc.fetch_fav_folders(42).await.unwrap();
    assert_eq!(folders.len(), 1);
    let fav_page = svc
        .fetch_fav_items(
            FavFolder {
                id: 99,
                mid: 42,
                title: "Season".into(),
                media_count: 2,
                is_season: true,
            },
            1,
            20,
        )
        .await
        .unwrap();
    assert!(fav_page.has_more);
    assert!(!fav_page.items.is_empty());

    // 7. Roaming deduplication
    svc.clear_queue().unwrap();
    let added = svc.start_roaming(Some("BV_SEED".into())).await.unwrap();
    assert_eq!(added.len(), 2);
    let unique_ids: std::collections::HashSet<_> = added.iter().map(|t| t.id.clone()).collect();
    assert_eq!(unique_ids.len(), 2);

    // 8. SMS login clears stale degraded_reason and broadcasts auth status
    auth.degraded.store(true, Ordering::SeqCst);
    let degraded = svc.restore_session().await.unwrap();
    assert!(degraded.degraded_reason.is_some());
    auth.degraded.store(false, Ordering::SeqCst);
    let challenge = svc.start_sms_captcha().await.unwrap();
    let result = svc.run_sms_geetest(challenge.clone()).await.unwrap();
    let sent = svc
        .send_sms_code("86".into(), "13800138000".into(), challenge, result)
        .await
        .unwrap();
    let sms_auth = svc
        .submit_sms_login(
            "86".into(),
            "13800138000".into(),
            "123456".into(),
            sent.captcha_key,
        )
        .await
        .unwrap();
    assert!(sms_auth.logged_in);
    assert_eq!(sms_auth.degraded_reason, None);
    assert_eq!(svc.auth_status().degraded_reason, None);

    // 9. poll_qr_login fallback clears stale degraded_reason when profile fetch fails
    auth.degraded.store(true, Ordering::SeqCst);
    let _ = svc.restore_session().await.unwrap();
    *auth.poll_status.lock().unwrap() = QrPollStatus::Success;
    let (_poll, qr_auth) = svc.poll_qr_login("secret_qr_1".into()).await.unwrap();
    assert!(qr_auth.logged_in);
    assert_eq!(qr_auth.degraded_reason, None);
}

#[tokio::test]
async fn app_service_restores_persisted_queue_snapshot_in_idle_without_autoplay() {
    let (dir, paths) = temp_paths("queue-restore-sqlite");
    let db_path = paths.db_file();
    let t0 = make_track(0, "BV_PERSIST0", "10");
    let t1 = make_track(1, "BV_PERSIST1", "20");

    // Seed a saved snapshot via the first service instance backed by SQLite.
    {
        let config = AppConfig::load_or_default(&paths).unwrap();
        let store = LibraryStore::open(&db_path).unwrap();
        let resolver = Arc::new(TestResolver::new());
        let output = Arc::new(TestOutput::new());
        let svc = AppService::new_for_test(AppServiceComponents {
            paths: paths.clone(),
            config,
            store,
            resolver,
            output: output.clone(),
            launcher: Arc::new(AutoEosLauncher::new(output)),
            catalog: Arc::new(MockCatalog),
            lyrics: Arc::new(MockLyrics::new()),
            auth: Arc::new(MockAuth::new()),
            rt_handle: tokio::runtime::Handle::current(),
        })
        .unwrap();
        svc.enqueue_track(t0.clone()).unwrap();
        svc.enqueue_track(t1.clone()).unwrap();
        svc.set_play_mode(PlayMode::LoopAll).unwrap();
    }

    // Reopen a fresh AppService and verify restore_queue_snapshot stays Idle and never resolves audio.
    let resolver = Arc::new(TestResolver::new());
    let output = Arc::new(TestOutput::new());
    let config = AppConfig::load_or_default(&paths).unwrap();
    let store = LibraryStore::open(&db_path).unwrap();
    let svc2 = AppService::new_for_test(AppServiceComponents {
        paths,
        config,
        store,
        resolver: resolver.clone(),
        output: output.clone(),
        launcher: Arc::new(AutoEosLauncher::new(output)),
        catalog: Arc::new(MockCatalog),
        lyrics: Arc::new(MockLyrics::new()),
        auth: Arc::new(MockAuth::new()),
        rt_handle: tokio::runtime::Handle::current(),
    })
    .unwrap();

    let restored = svc2.restore_queue_snapshot().unwrap();
    assert_eq!(restored.items, vec![t0.clone(), t1.clone()]);
    assert_eq!(restored.play_mode, PlayMode::LoopAll);
    assert_eq!(
        svc2.subscribe_states().recv().await.unwrap().playback,
        PlaybackState::Idle
    );
    tokio::time::sleep(Duration::from_millis(50)).await;
    assert!(
        resolver.calls().is_empty(),
        "restore_queue_snapshot must not auto-play audio"
    );

    // Roaming without seed falls back to toplist and deduplicates against existing queue.
    let added = svc2.start_roaming(None).await.unwrap();
    assert_eq!(added.len(), 1);
    assert_eq!(added[0].id.bvid, "BV1TOP1");
    drop(dir);
}
