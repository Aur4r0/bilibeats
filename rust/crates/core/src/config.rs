use std::fs;
use std::io::{ErrorKind, Write};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};

use serde::{Deserialize, Serialize};

use crate::error::{BiliError, Result};
use crate::models::{AudioQuality, AvatarStyle, DeckStyle, PlayMode, ThemePreset, VisualizerMode};

static CONFIG_TMP_SEQ: AtomicU64 = AtomicU64::new(0);

#[cfg(target_os = "macos")]
const APP_DIR_NAME: &str = "BiliBeats";
#[cfg(not(target_os = "macos"))]
const APP_DIR_NAME: &str = "bilibeats";

pub const DB_FILE_NAME: &str = "bilibeats.db";
pub const CREDENTIALS_FILE_NAME: &str = "credentials.enc";

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AppPaths {
    pub config_dir: PathBuf,
    pub data_dir: PathBuf,
    pub cache_dir: PathBuf,
}

impl AppPaths {
    pub fn resolve() -> Result<Self> {
        let config_dir = dirs::config_dir()
            .ok_or_else(|| BiliError::Config("cannot resolve config directory".into()))?
            .join(APP_DIR_NAME);
        let data_dir = dirs::data_dir()
            .ok_or_else(|| BiliError::Config("cannot resolve data directory".into()))?
            .join(APP_DIR_NAME);
        let cache_dir = dirs::cache_dir()
            .ok_or_else(|| BiliError::Config("cannot resolve cache directory".into()))?
            .join(APP_DIR_NAME);

        Ok(Self {
            config_dir,
            data_dir,
            cache_dir,
        })
    }

    pub fn config_file(&self) -> PathBuf {
        self.config_dir.join("config.toml")
    }

    pub fn db_file(&self) -> PathBuf {
        self.data_dir.join(DB_FILE_NAME)
    }

    pub fn credentials_file(&self) -> PathBuf {
        self.data_dir.join(CREDENTIALS_FILE_NAME)
    }

    pub fn covers_dir(&self) -> PathBuf {
        self.cache_dir.join("covers")
    }

    pub fn lyrics_dir(&self) -> PathBuf {
        self.cache_dir.join("lyrics")
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct AppConfig {
    pub terminal_cmd: Vec<String>,
    pub preferred_quality: AudioQuality,
    #[serde(alias = "play_mode")]
    pub default_play_mode: PlayMode,
    pub deck_style: DeckStyle,
    pub avatar_style: AvatarStyle,
    pub default_visualizer: VisualizerMode,
    pub visualizer_fps: u8,
    pub show_mini_visualizer: bool,
    pub theme: ThemePreset,
    pub cover_cache_max_mb: u64,
    pub show_lyric_translation: bool,
    pub theme_mode: String,
    pub locale: String,
    pub motion_mode: String,
    pub volume: f32,
}

impl Default for AppConfig {
    fn default() -> Self {
        Self {
            terminal_cmd: vec![
                "ptyxis".into(),
                "--new-window".into(),
                "--".into(),
                "bilibeats".into(),
            ],
            preferred_quality: AudioQuality::High,
            default_play_mode: PlayMode::Sequential,
            deck_style: DeckStyle::BiliTv,
            avatar_style: AvatarStyle::Headphone,
            default_visualizer: VisualizerMode::SpectrumBars,
            visualizer_fps: 30,
            show_mini_visualizer: true,
            theme: ThemePreset::AppleRose,
            cover_cache_max_mb: 100,
            show_lyric_translation: true,
            theme_mode: "system".into(),
            locale: "system".into(),
            motion_mode: "immersive".into(),
            volume: 1.0,
        }
    }
}

impl AppConfig {
    pub fn load_or_default(paths: &AppPaths) -> Result<Self> {
        let config_path = paths.config_file();
        let raw = match fs::read_to_string(&config_path) {
            Ok(content) => content,
            Err(err) if err.kind() == ErrorKind::NotFound => return Ok(Self::default()),
            Err(err) => return Err(BiliError::Io(err)),
        };

        toml::from_str(&raw).map_err(|err| {
            BiliError::Config(format!("failed to parse {}: {err}", config_path.display()))
        })
    }

    pub fn save(&self, paths: &AppPaths) -> Result<()> {
        fs::create_dir_all(&paths.config_dir)?;
        let target = paths.config_file();
        let encoded = toml::to_string_pretty(self)
            .map_err(|err| BiliError::Config(format!("failed to serialize config: {err}")))?;
        let seq = CONFIG_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
        let tmp_path = paths
            .config_dir
            .join(format!(".config.toml.{}.{seq}.tmp", std::process::id()));
        {
            let mut file = fs::File::create(&tmp_path)?;
            file.write_all(encoded.as_bytes())?;
            file.sync_all()?;
        }
        fs::rename(&tmp_path, &target).inspect_err(|_| {
            let _ = fs::remove_file(&tmp_path);
        })?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn unique_temp_dir(label: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        std::env::temp_dir().join(format!(
            "bilibeats-core-{label}-{}-{nanos}",
            std::process::id()
        ))
    }

    #[test]
    fn default_config_uses_ptyxis_and_spectrum_bars() {
        let cfg = AppConfig::default();
        assert_eq!(
            cfg.terminal_cmd,
            vec!["ptyxis", "--new-window", "--", "bilibeats"]
        );
        assert_eq!(cfg.preferred_quality, AudioQuality::High);
        assert_eq!(cfg.default_visualizer, VisualizerMode::SpectrumBars);
        assert_eq!(cfg.theme, ThemePreset::AppleRose);
    }

    #[test]
    fn load_or_default_handles_missing_partial_and_invalid_toml() {
        let root = unique_temp_dir("config");
        let paths = AppPaths {
            config_dir: root.join("config"),
            data_dir: root.join("data"),
            cache_dir: root.join("cache"),
        };

        let missing = AppConfig::load_or_default(&paths).unwrap();
        assert_eq!(missing, AppConfig::default());

        fs::create_dir_all(&paths.config_dir).unwrap();
        fs::write(
            paths.config_file(),
            "theme = \"nord\"\npreferred_quality = \"hi_res\"\n",
        )
        .unwrap();
        let partial = AppConfig::load_or_default(&paths).unwrap();
        assert_eq!(partial.theme, ThemePreset::Nord);
        assert_eq!(partial.preferred_quality, AudioQuality::HiRes);
        assert_eq!(partial.default_visualizer, VisualizerMode::SpectrumBars);
        assert_eq!(
            partial.terminal_cmd,
            vec!["ptyxis", "--new-window", "--", "bilibeats"]
        );

        fs::write(paths.config_file(), "not valid = [toml").unwrap();
        let err = AppConfig::load_or_default(&paths);
        assert!(matches!(err, Err(BiliError::Config(_))));

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn app_paths_resolve_bilibeats_subdirectories() {
        let paths = AppPaths::resolve().unwrap();
        assert!(paths.config_dir.ends_with(APP_DIR_NAME));
        assert!(paths.data_dir.ends_with(APP_DIR_NAME));
        assert!(paths.cache_dir.ends_with(APP_DIR_NAME));
        assert!(
            paths
                .config_file()
                .ends_with(format!("{APP_DIR_NAME}/config.toml"))
        );
        assert!(
            paths
                .db_file()
                .ends_with(format!("{APP_DIR_NAME}/bilibeats.db"))
        );
        assert!(
            paths
                .credentials_file()
                .ends_with(format!("{APP_DIR_NAME}/credentials.enc"))
        );
        assert!(
            paths
                .covers_dir()
                .ends_with(format!("{APP_DIR_NAME}/covers"))
        );
        assert!(
            paths
                .lyrics_dir()
                .ends_with(format!("{APP_DIR_NAME}/lyrics"))
        );
    }
}
