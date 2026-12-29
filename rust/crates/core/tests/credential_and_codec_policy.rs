use bilibeats_core::auth::credential_store::{CredentialStore, EncryptedFileStore};
use bilibeats_core::bili::api::validate_supported_stream;
use bilibeats_core::bili::client::redact_sensitive;
use bilibeats_core::error::BiliError;
use bilibeats_core::models::AudioQuality;
use bilibeats_core::storage::{CURRENT_SCHEMA_VERSION, LibraryStore};

#[test]
fn rejects_legacy_non_dash_flv_with_explicit_error() {
    let err = validate_supported_stream("https://upos.bilivideo.com/old.flv", false).unwrap_err();
    assert!(matches!(err, BiliError::UnsupportedLegacyFormat(_)));
}

#[test]
fn rejects_legacy_flv_with_query_params_and_allows_dash_or_mp4() {
    let err = validate_supported_stream(
        "https://upos.bilivideo.com/old.FLV?e=12345&token=abc",
        false,
    )
    .unwrap_err();
    assert!(matches!(err, BiliError::UnsupportedLegacyFormat(_)));

    assert!(validate_supported_stream("https://upos.bilivideo.com/audio.m4s", true).is_ok());
    assert!(validate_supported_stream("https://upos.bilivideo.com/fallback.mp4", false).is_ok());
}

#[test]
fn audio_quality_tiers_exclude_dolby() {
    let tiers = AudioQuality::all_ui_tiers();
    assert_eq!(
        tiers,
        vec![
            AudioQuality::Standard,
            AudioQuality::High,
            AudioQuality::HiRes
        ]
    );
}

#[tokio::test]
async fn encrypted_file_store_roundtrips_without_plaintext_on_disk() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("credentials.enc");
    let store = EncryptedFileStore::new(path.clone(), b"test-machine-salt".to_vec());
    store
        .save("SESSDATA=super_secret_cookie_123")
        .await
        .unwrap();
    let raw = std::fs::read(&path).unwrap();
    assert!(!String::from_utf8_lossy(&raw).contains("super_secret_cookie_123"));
    assert_eq!(
        store.load().await.unwrap().as_deref(),
        Some("SESSDATA=super_secret_cookie_123")
    );

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = std::fs::metadata(&path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o600, "credential file must be 0600");
    }

    // Re-saving must use a fresh nonce and produce different ciphertext.
    store
        .save("SESSDATA=super_secret_cookie_123")
        .await
        .unwrap();
    let raw2 = std::fs::read(&path).unwrap();
    assert_ne!(raw, raw2, "each save must use a random nonce");

    // Wrong salt must fail decryption instead of returning plaintext or None.
    let wrong_salt_store = EncryptedFileStore::new(path.clone(), b"wrong-salt".to_vec());
    assert!(wrong_salt_store.load().await.is_err());

    store.clear().await.unwrap();
    assert_eq!(store.load().await.unwrap(), None);
}

#[test]
fn redact_sensitive_masks_sessdata_and_bili_jct() {
    let masked = redact_sensitive("Cookie: SESSDATA=abc123; bili_jct=xyz789");
    assert!(!masked.contains("abc123"));
    assert!(!masked.contains("xyz789"));
}

#[test]
fn open_with_backup_backs_up_old_schema_and_refuses_downgrade() {
    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("bilibeats.db");

    // Seed an older v1 database using raw SQLite and PRAGMA user_version = 1.
    {
        let conn = rusqlite::Connection::open(&db_path).unwrap();
        conn.execute_batch(
            "CREATE TABLE legacy_note (id INTEGER PRIMARY KEY, body TEXT NOT NULL);
             INSERT INTO legacy_note (id, body) VALUES (1, 'keep me');
             PRAGMA user_version = 1;",
        )
        .unwrap();
    }

    let store = LibraryStore::open_with_backup(&db_path).unwrap();
    drop(store);

    let backups: Vec<_> = std::fs::read_dir(dir.path())
        .unwrap()
        .filter_map(|e| e.ok())
        .map(|e| e.path())
        .filter(|p| {
            let name = p.file_name().and_then(|n| n.to_str()).unwrap_or("");
            name.starts_with("bilibeats.db.v1.") && name.ends_with(".bak")
        })
        .collect();
    assert_eq!(
        backups.len(),
        1,
        "expected one timestamped .v1.<unix_ms>.bak backup, found {backups:?}"
    );
    let backup_path = backups[0].clone();
    let backup_name = backup_path.file_name().unwrap().to_str().unwrap();
    let ts_part = backup_name
        .strip_prefix("bilibeats.db.v1.")
        .and_then(|s| s.strip_suffix(".bak"))
        .expect("timestamp segment");
    assert!(
        !ts_part.is_empty() && ts_part.bytes().all(|b| b.is_ascii_digit()),
        "expected numeric unix_ms timestamp in backup filename, got {backup_name}"
    );

    let migrated_conn = rusqlite::Connection::open(&db_path).unwrap();
    let user_ver: i64 = migrated_conn
        .query_row("PRAGMA user_version", [], |row| row.get(0))
        .unwrap();
    assert_eq!(user_ver, CURRENT_SCHEMA_VERSION);
    let preserved: String = migrated_conn
        .query_row("SELECT body FROM legacy_note WHERE id = 1", [], |row| {
            row.get(0)
        })
        .unwrap();
    assert_eq!(preserved, "keep me");
    drop(migrated_conn);

    let backup_conn = rusqlite::Connection::open(&backup_path).unwrap();
    let backup_ver: i64 = backup_conn
        .query_row("PRAGMA user_version", [], |row| row.get(0))
        .unwrap();
    assert_eq!(backup_ver, 1);
    let backup_body: String = backup_conn
        .query_row("SELECT body FROM legacy_note WHERE id = 1", [], |row| {
            row.get(0)
        })
        .unwrap();
    assert_eq!(backup_body, "keep me");
    drop(backup_conn);

    // Calling open_with_backup again on a separate v1 DB with the same filename must not overwrite.
    {
        let conn = rusqlite::Connection::open(&db_path).unwrap();
        conn.execute_batch(
            "DROP TABLE schema_migrations;
             PRAGMA user_version = 1;",
        )
        .unwrap();
    }
    let store2 = LibraryStore::open_with_backup(&db_path).unwrap();
    drop(store2);
    let backups_after: Vec<_> = std::fs::read_dir(dir.path())
        .unwrap()
        .filter_map(|e| e.ok())
        .map(|e| e.path())
        .filter(|p| {
            let name = p.file_name().and_then(|n| n.to_str()).unwrap_or("");
            name.starts_with("bilibeats.db.v1.") && name.ends_with(".bak")
        })
        .collect();
    assert_eq!(
        backups_after.len(),
        2,
        "second pre-migration backup must not overwrite first: {backups_after:?}"
    );

    // A future version in schema_migrations MUST be refused even if user_version is lower.
    let mismatch_db = dir.path().join("mismatch.db");
    {
        let conn = rusqlite::Connection::open(&mismatch_db).unwrap();
        conn.execute_batch(&format!(
            "CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at_ms INTEGER NOT NULL);
             INSERT INTO schema_migrations (version, applied_at_ms) VALUES ({}, 0);
             PRAGMA user_version = 1;",
            CURRENT_SCHEMA_VERSION + 2
        ))
        .unwrap();
    }
    assert!(
        LibraryStore::open_with_backup(&mismatch_db).is_err(),
        "must refuse downgrade when schema_migrations > CURRENT_SCHEMA_VERSION even if user_version is lower"
    );

    // A future DB version (> CURRENT_SCHEMA_VERSION) must be refused without downgrade.
    let future_db = dir.path().join("future.db");
    {
        let conn = rusqlite::Connection::open(&future_db).unwrap();
        conn.execute_batch(&format!(
            "PRAGMA user_version = {};",
            CURRENT_SCHEMA_VERSION + 5
        ))
        .unwrap();
    }
    assert!(LibraryStore::open_with_backup(&future_db).is_err());
    let still_future: i64 = rusqlite::Connection::open(&future_db)
        .unwrap()
        .query_row("PRAGMA user_version", [], |row| row.get(0))
        .unwrap();
    assert_eq!(still_future, CURRENT_SCHEMA_VERSION + 5);
}
