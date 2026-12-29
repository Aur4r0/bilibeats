use std::fmt;
use std::fs::{self, OpenOptions};
use std::io::{ErrorKind, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Nonce};
use async_trait::async_trait;
use hkdf::Hkdf;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::config::AppPaths;
use crate::error::{BiliError, Result};

pub const KEYRING_LABEL: &str = "BiliBeats Bilibili Session";
pub const KEYRING_ATTRIBUTES: [(&str, &str); 2] =
    [("application", "bilibeats"), ("kind", "bilibili-session")];

const ENC_HEADER_MAGIC: &[u8] = b"BBENC\x01";
const ENC_NONCE_LEN: usize = 12;
const ENC_HKDF_INFO: &[u8] = b"bilibeats-credential-store-v1";
static NEXT_TMP_ID: AtomicU64 = AtomicU64::new(0);

/// Sensitive Bilibili session credentials serialized into the platform credential store.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct StoredCredentials {
    pub sessdata: String,
    pub bili_jct: String,
    pub dede_user_id: String,
    pub refresh_token: String,
}

impl fmt::Debug for StoredCredentials {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("StoredCredentials")
            .field("sessdata", &"<redacted>")
            .field("bili_jct", &"<redacted>")
            .field("dede_user_id", &self.dede_user_id)
            .field("refresh_token", &"<redacted>")
            .finish()
    }
}

#[async_trait]
pub trait CredentialStore: Send + Sync {
    async fn load(&self) -> Result<Option<String>>;
    async fn save(&self, secret: &str) -> Result<()>;
    async fn clear(&self) -> Result<()>;
}

/// Deserialize [`StoredCredentials`] from a [`CredentialStore`].
pub async fn load_stored_credentials(
    store: &dyn CredentialStore,
) -> Result<Option<StoredCredentials>> {
    let Some(raw) = store.load().await? else {
        return Ok(None);
    };
    let creds = serde_json::from_str::<StoredCredentials>(&raw).map_err(|err| {
        BiliError::Keyring(format!(
            "failed to parse stored credentials at line {} column {}",
            err.line(),
            err.column()
        ))
    })?;
    Ok(Some(creds))
}

/// Serialize and persist [`StoredCredentials`] into a [`CredentialStore`].
pub async fn save_stored_credentials(
    store: &dyn CredentialStore,
    creds: &StoredCredentials,
) -> Result<()> {
    let payload = serde_json::to_string(creds)
        .map_err(|err| BiliError::Keyring(format!("failed to serialize credentials: {err}")))?;
    store.save(&payload).await
}

/// Select the default platform credential store:
/// - Linux: [`SecretServiceStore`] via `oo7` (returns [`BiliError::CredentialStoreUnavailable`]
///   if Secret Service is unreachable; never silently falls back to plaintext).
/// - macOS: [`EncryptedFileStore`] under `~/Library/Application Support/BiliBeats/credentials.enc`
///   with `0600` permissions (safe for v1.0 ad-hoc signed builds where CDHash changes break
///   Keychain ACLs across updates).
pub fn default_credential_store(paths: &AppPaths) -> Result<Arc<dyn CredentialStore>> {
    #[cfg(target_os = "linux")]
    {
        let _ = paths;
        Ok(Arc::new(SecretServiceStore::new()))
    }
    #[cfg(target_os = "macos")]
    {
        Ok(Arc::new(EncryptedFileStore::for_app_paths(paths)?))
    }
    #[cfg(not(any(target_os = "linux", target_os = "macos")))]
    {
        let _ = paths;
        Err(BiliError::CredentialStoreUnavailable(
            "no credential store backend available for this platform".into(),
        ))
    }
}

/// Local AES-256-GCM encrypted credential file (`0600` permissions on Unix).
///
/// Each write generates a fresh 96-bit random nonce and derives a 256-bit key via
/// HKDF-SHA256 from the supplied machine/user-scoped salt (`ikm`) and random nonce.
///
/// Security boundary note: for v1.0 ad-hoc signed macOS builds (without Developer ID
/// signing), this protects credentials against casual plaintext inspection and cross-user
/// filesystem reads, but does not offer hardware-backed isolation against a process
/// running as the same OS user.
#[derive(Clone)]
pub struct EncryptedFileStore {
    path: PathBuf,
    salt: Vec<u8>,
}

impl fmt::Debug for EncryptedFileStore {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("EncryptedFileStore")
            .field("path", &self.path)
            .field("salt", &"<redacted>")
            .finish()
    }
}

impl EncryptedFileStore {
    pub fn new(path: PathBuf, salt: Vec<u8>) -> Self {
        Self { path, salt }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    /// Construct an [`EncryptedFileStore`] at `paths.credentials_file()` using an
    /// OS/user-scoped salt derived from non-secret local identity parameters.
    pub fn for_app_paths(paths: &AppPaths) -> Result<Self> {
        let salt = derive_local_salt(paths)?;
        Ok(Self::new(paths.credentials_file(), salt))
    }

    fn derive_cipher(&self, nonce: &[u8; ENC_NONCE_LEN]) -> Result<Aes256Gcm> {
        if self.salt.is_empty() {
            return Err(BiliError::Keyring(
                "encrypted credential store salt must not be empty".into(),
            ));
        }
        let hk = Hkdf::<Sha256>::new(Some(nonce), &self.salt);
        let mut key = [0u8; 32];
        hk.expand(ENC_HKDF_INFO, &mut key)
            .map_err(|_| BiliError::Keyring("HKDF expansion failed".into()))?;
        Aes256Gcm::new_from_slice(&key)
            .map_err(|_| BiliError::Keyring("failed to initialize AES-256-GCM cipher".into()))
    }
}

#[async_trait]
impl CredentialStore for EncryptedFileStore {
    async fn load(&self) -> Result<Option<String>> {
        let raw = match fs::read(&self.path) {
            Ok(bytes) => bytes,
            Err(err) if err.kind() == ErrorKind::NotFound => return Ok(None),
            Err(err) => return Err(BiliError::Io(err)),
        };

        let header_end = ENC_HEADER_MAGIC.len();
        let nonce_end = header_end + ENC_NONCE_LEN;
        if raw.len() < nonce_end || &raw[..header_end] != ENC_HEADER_MAGIC {
            return Err(BiliError::Keyring(
                "encrypted credential file header is invalid or corrupted".into(),
            ));
        }

        let mut nonce = [0u8; ENC_NONCE_LEN];
        nonce.copy_from_slice(&raw[header_end..nonce_end]);
        let ciphertext = &raw[nonce_end..];

        let cipher = self.derive_cipher(&nonce)?;
        let plaintext = cipher
            .decrypt(
                Nonce::from_slice(&nonce),
                Payload {
                    msg: ciphertext,
                    aad: ENC_HEADER_MAGIC,
                },
            )
            .map_err(|_| BiliError::Keyring("failed to decrypt stored credentials".into()))?;

        let text = String::from_utf8(plaintext).map_err(|_| {
            BiliError::Keyring("decrypted credential payload is not valid UTF-8".into())
        })?;
        Ok(Some(text))
    }

    async fn save(&self, secret: &str) -> Result<()> {
        let mut nonce = [0u8; ENC_NONCE_LEN];
        getrandom::getrandom(&mut nonce)
            .map_err(|err| BiliError::Keyring(format!("CSPRNG failed for nonce: {err}")))?;

        let cipher = self.derive_cipher(&nonce)?;
        let ciphertext = cipher
            .encrypt(
                Nonce::from_slice(&nonce),
                Payload {
                    msg: secret.as_bytes(),
                    aad: ENC_HEADER_MAGIC,
                },
            )
            .map_err(|_| BiliError::Keyring("failed to encrypt credentials".into()))?;

        let mut blob =
            Vec::with_capacity(ENC_HEADER_MAGIC.len() + ENC_NONCE_LEN + ciphertext.len());
        blob.extend_from_slice(ENC_HEADER_MAGIC);
        blob.extend_from_slice(&nonce);
        blob.extend_from_slice(&ciphertext);

        write_secret_file_atomic(&self.path, &blob)
    }

    async fn clear(&self) -> Result<()> {
        match fs::remove_file(&self.path) {
            Ok(()) => Ok(()),
            Err(err) if err.kind() == ErrorKind::NotFound => Ok(()),
            Err(err) => Err(BiliError::Io(err)),
        }
    }
}

/// Parse `IOPlatformUUID` from the output of `ioreg -rd1 -c IOPlatformExpertDevice`.
#[cfg(any(target_os = "macos", test))]
pub(crate) fn parse_ioplatform_uuid(ioreg_output: &str) -> Option<String> {
    for line in ioreg_output.lines() {
        let Some((key, raw_value)) = line.split_once('=') else {
            continue;
        };
        if key.trim().trim_matches('"') != "IOPlatformUUID" {
            continue;
        }
        let value = raw_value.trim().trim_matches('"').trim();
        if !value.is_empty() && value.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-') {
            return Some(value.to_string());
        }
    }
    None
}

#[cfg(target_os = "macos")]
fn read_machine_id() -> Option<String> {
    let output = std::process::Command::new("ioreg")
        .args(["-rd1", "-c", "IOPlatformExpertDevice"])
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    let stdout = String::from_utf8_lossy(&output.stdout);
    parse_ioplatform_uuid(&stdout)
}

#[cfg(not(target_os = "macos"))]
fn read_machine_id() -> Option<String> {
    for candidate in ["/etc/machine-id", "/var/lib/dbus/machine-id"] {
        if let Ok(raw) = fs::read_to_string(candidate) {
            let trimmed = raw.trim();
            if !trimmed.is_empty() {
                return Some(trimmed.to_string());
            }
        }
    }
    None
}

fn derive_local_salt(paths: &AppPaths) -> Result<Vec<u8>> {
    let machine_id = read_machine_id();
    #[cfg(target_os = "macos")]
    let machine_id = machine_id.ok_or_else(|| {
        BiliError::CredentialStoreUnavailable(
            "unable to read macOS IOPlatformUUID for credential encryption".into(),
        )
    })?;

    let mut hasher = Sha256::new();
    hasher.update(b"bilibeats-local-salt-v1\0");
    if let Ok(user) = std::env::var("USER").or_else(|_| std::env::var("LOGNAME")) {
        hasher.update(user.as_bytes());
    }
    hasher.update(b"\0");
    if let Ok(home) = std::env::var("HOME") {
        hasher.update(home.as_bytes());
    }
    hasher.update(b"\0");
    hasher.update(paths.data_dir.to_string_lossy().as_bytes());
    hasher.update(b"\0");
    #[cfg(target_os = "macos")]
    hasher.update(machine_id.as_bytes());
    #[cfg(not(target_os = "macos"))]
    if let Some(id) = machine_id {
        hasher.update(id.as_bytes());
    }
    let digest = hasher.finalize();
    if digest.is_empty() {
        return Err(BiliError::Keyring("failed to derive local salt".into()));
    }
    Ok(digest.to_vec())
}

fn write_secret_file_atomic(target: &Path, bytes: &[u8]) -> Result<()> {
    let parent = target.parent().unwrap_or_else(|| Path::new("."));
    if !parent.as_os_str().is_empty() && !parent.exists() {
        fs::create_dir_all(parent)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(parent, fs::Permissions::from_mode(0o700));
        }
    }

    let stem = target
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("credentials");
    let seq = NEXT_TMP_ID.fetch_add(1, Ordering::Relaxed);
    let tmp_path = parent.join(format!(".{stem}.{}.{seq}.tmp", std::process::id()));

    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }

    let mut file = options.open(&tmp_path)?;
    let write_res = (|| -> std::io::Result<()> {
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            file.set_permissions(fs::Permissions::from_mode(0o600))?;
        }
        file.write_all(bytes)?;
        file.sync_all()
    })();
    drop(file);

    if let Err(err) = write_res {
        let _ = fs::remove_file(&tmp_path);
        return Err(BiliError::Io(err));
    }

    if let Err(err) = fs::rename(&tmp_path, target) {
        let _ = fs::remove_file(&tmp_path);
        return Err(BiliError::Io(err));
    }
    Ok(())
}

/// Production Linux credential store backed by GNOME Keyring / Secret Service via `oo7`.
///
/// Returns [`BiliError::CredentialStoreUnavailable`] if the Secret Service is unreachable
/// or cannot be unlocked; never falls back silently to plaintext storage.
#[cfg(target_os = "linux")]
#[derive(Clone, Debug, Default)]
pub struct SecretServiceStore;

#[cfg(target_os = "linux")]
impl SecretServiceStore {
    pub fn new() -> Self {
        Self
    }

    async fn open_keyring() -> Result<oo7::Keyring> {
        let keyring = oo7::Keyring::new().await.map_err(|err| {
            BiliError::CredentialStoreUnavailable(format!("secret service unavailable: {err}"))
        })?;
        if keyring.is_locked().await.map_err(|err| {
            BiliError::CredentialStoreUnavailable(format!(
                "failed to query keyring lock state: {err}"
            ))
        })? {
            keyring.unlock().await.map_err(|err| {
                BiliError::CredentialStoreUnavailable(format!("failed to unlock keyring: {err}"))
            })?;
        }
        Ok(keyring)
    }

    fn attributes() -> std::collections::HashMap<&'static str, &'static str> {
        std::collections::HashMap::from(KEYRING_ATTRIBUTES)
    }
}

#[cfg(target_os = "linux")]
#[async_trait]
impl CredentialStore for SecretServiceStore {
    async fn load(&self) -> Result<Option<String>> {
        let keyring = Self::open_keyring().await?;
        let attrs = Self::attributes();
        let items = keyring.search_items(&attrs).await.map_err(|err| {
            BiliError::CredentialStoreUnavailable(format!("failed to search keyring: {err}"))
        })?;
        let Some(item) = items.into_iter().next() else {
            return Ok(None);
        };
        if item.is_locked().await.map_err(|err| {
            BiliError::CredentialStoreUnavailable(format!("failed to query item lock state: {err}"))
        })? {
            item.unlock().await.map_err(|err| {
                BiliError::CredentialStoreUnavailable(format!(
                    "failed to unlock keyring item: {err}"
                ))
            })?;
        }
        let secret = item.secret().await.map_err(|err| {
            BiliError::CredentialStoreUnavailable(format!("failed to read keyring secret: {err}"))
        })?;
        let text = String::from_utf8(secret.as_bytes().to_vec()).map_err(|_| {
            BiliError::Keyring("stored credential payload is not valid UTF-8".into())
        })?;
        Ok(Some(text))
    }

    async fn save(&self, secret: &str) -> Result<()> {
        let keyring = Self::open_keyring().await?;
        let attrs = Self::attributes();
        keyring
            .create_item(KEYRING_LABEL, &attrs, oo7::Secret::from(secret), true)
            .await
            .map_err(|err| {
                BiliError::CredentialStoreUnavailable(format!("failed to store credentials: {err}"))
            })?;
        Ok(())
    }

    async fn clear(&self) -> Result<()> {
        let keyring = Self::open_keyring().await?;
        let attrs = Self::attributes();
        keyring.delete(&attrs).await.map_err(|err| {
            BiliError::CredentialStoreUnavailable(format!("failed to delete credentials: {err}"))
        })?;
        Ok(())
    }
}

/// In-memory credential store for unit and integration tests.
#[derive(Clone, Debug, Default)]
pub struct MemoryCredentialStore {
    inner: Arc<Mutex<Option<String>>>,
}

impl MemoryCredentialStore {
    pub fn new() -> Self {
        Self::default()
    }
}

#[async_trait]
impl CredentialStore for MemoryCredentialStore {
    async fn load(&self) -> Result<Option<String>> {
        let guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        Ok(guard.clone())
    }

    async fn save(&self, secret: &str) -> Result<()> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        *guard = Some(secret.to_string());
        Ok(())
    }

    async fn clear(&self) -> Result<()> {
        let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        *guard = None;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stored_credentials_debug_redacts_secrets() {
        let creds = StoredCredentials {
            sessdata: "secret_sess_123".into(),
            bili_jct: "secret_csrf_456".into(),
            dede_user_id: "99999".into(),
            refresh_token: "secret_rt_789".into(),
        };
        let dbg = format!("{creds:?}");
        assert!(!dbg.contains("secret_sess_123"));
        assert!(!dbg.contains("secret_csrf_456"));
        assert!(!dbg.contains("secret_rt_789"));
        assert!(dbg.contains("99999"));
        assert!(dbg.contains("<redacted>"));
    }

    #[test]
    fn encrypted_file_store_debug_redacts_salt() {
        let store =
            EncryptedFileStore::new(PathBuf::from("/tmp/c.enc"), b"top-secret-salt".to_vec());
        let dbg = format!("{store:?}");
        assert!(!dbg.contains("top-secret-salt"));
        assert!(dbg.contains("<redacted>"));
    }

    #[tokio::test]
    async fn encrypted_file_store_rejects_corrupted_file_and_empty_salt() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("credentials.enc");
        fs::write(&path, b"not-a-valid-encrypted-blob").unwrap();
        let store = EncryptedFileStore::new(path.clone(), b"valid-salt".to_vec());
        assert!(store.load().await.is_err());

        let empty_salt = EncryptedFileStore::new(dir.path().join("other.enc"), Vec::new());
        assert!(empty_salt.save("secret").await.is_err());
    }

    #[test]
    fn parse_ioplatform_uuid_extracts_valid_uuid_and_rejects_malformed() {
        let sample = r#"
+-o Root  <class IORegistryEntry, id 0x100000100, retain 30>
  {
    "IOPlatformSerialNumber" = "C02XYZ123456"
    "IOPlatformUUID" = "12345678-1234-5678-9ABC-DEF012345678"
  }
"#;
        assert_eq!(
            parse_ioplatform_uuid(sample).as_deref(),
            Some("12345678-1234-5678-9ABC-DEF012345678")
        );
        assert_eq!(parse_ioplatform_uuid(r#""IOPlatformUUID" = """#), None);
        assert_eq!(
            parse_ioplatform_uuid(r#""IOPlatformUUID" = "not a uuid!""#),
            None
        );
        assert_eq!(parse_ioplatform_uuid("no uuid here"), None);
    }

    #[test]
    fn keyring_attributes_match_spec() {
        assert_eq!(
            KEYRING_ATTRIBUTES,
            [("application", "bilibeats"), ("kind", "bilibili-session")]
        );
    }

    #[tokio::test]
    async fn memory_credential_store_roundtrips_and_clears() {
        let store = MemoryCredentialStore::new();
        assert_eq!(load_stored_credentials(&store).await.unwrap(), None);

        let creds = StoredCredentials {
            sessdata: "sess_abc".into(),
            bili_jct: "csrf_def".into(),
            dede_user_id: "12345".into(),
            refresh_token: "rt_ghi".into(),
        };
        save_stored_credentials(&store, &creds).await.unwrap();
        assert_eq!(load_stored_credentials(&store).await.unwrap(), Some(creds));

        store.clear().await.unwrap();
        assert_eq!(load_stored_credentials(&store).await.unwrap(), None);
    }
}
