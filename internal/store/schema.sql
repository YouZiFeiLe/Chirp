CREATE TABLE registration_settings (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    closed INTEGER NOT NULL CHECK (closed IN (0, 1)),
    admin_bootstrapped INTEGER NOT NULL DEFAULT 0 CHECK (admin_bootstrapped IN (0, 1))
) STRICT;
INSERT INTO registration_settings(id, closed) VALUES (1, 0);

CREATE TABLE maintenance_window (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    revision INTEGER NOT NULL CHECK (revision >= 0),
    started_at INTEGER NOT NULL,
    deadline_at INTEGER NOT NULL,
    CHECK ((started_at = 0 AND deadline_at = 0) OR (started_at > 0 AND deadline_at > started_at))
) STRICT;
INSERT INTO maintenance_window VALUES (1, 0, 0, 0);

CREATE TABLE members (
    id TEXT PRIMARY KEY NOT NULL,
    display_name TEXT NOT NULL,
    profile_revision INTEGER NOT NULL DEFAULT 0 CHECK (profile_revision >= 0),
    credential_hash BLOB UNIQUE CHECK (length(credential_hash) = 32),
    login_id TEXT NOT NULL DEFAULT '',
    room_join_sequence INTEGER NOT NULL DEFAULT 0 CHECK (room_join_sequence >= 0),
    credential_expires_at INTEGER NOT NULL DEFAULT 0,
    last_login_at TEXT NOT NULL DEFAULT '',
    enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
    is_admin INTEGER NOT NULL DEFAULT 0 CHECK (is_admin IN (0, 1)),
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
) STRICT;

CREATE TABLE member_avatars (
    member_id TEXT PRIMARY KEY NOT NULL REFERENCES members(id) ON DELETE CASCADE,
    image_data BLOB NOT NULL CHECK (length(image_data) > 0 AND length(image_data) < 5000000),
    revision TEXT NOT NULL
) STRICT;

CREATE TABLE passkey_accounts (
    id TEXT PRIMARY KEY NOT NULL,
    nickname TEXT COLLATE NOCASE NOT NULL UNIQUE CHECK (length(nickname) BETWEEN 3 AND 15),
    request_id TEXT NOT NULL UNIQUE,
    member_id TEXT UNIQUE REFERENCES members(id) ON DELETE CASCADE,
    created_at TEXT NOT NULL,
    approved_at TEXT
) STRICT;

CREATE TABLE passkey_credentials (
    id BLOB PRIMARY KEY NOT NULL,
    account_id TEXT NOT NULL REFERENCES passkey_accounts(id) ON DELETE CASCADE,
    credential_json BLOB NOT NULL
) STRICT;

CREATE TABLE passkey_ceremonies (
    token_hash BLOB PRIMARY KEY NOT NULL CHECK (length(token_hash) = 32),
    kind TEXT NOT NULL CHECK (kind IN ('register', 'login')),
    payload BLOB NOT NULL,
    expires_at INTEGER NOT NULL
) STRICT;
CREATE INDEX passkey_ceremonies_expiry ON passkey_ceremonies(expires_at);

CREATE TABLE passkey_sessions (
    token_hash BLOB PRIMARY KEY NOT NULL CHECK (length(token_hash) = 32),
    account_id TEXT NOT NULL REFERENCES passkey_accounts(id) ON DELETE CASCADE,
    expires_at INTEGER NOT NULL
) STRICT;
CREATE INDEX passkey_sessions_expiry ON passkey_sessions(expires_at);

CREATE TABLE client_authorizations (
    code_hash BLOB PRIMARY KEY NOT NULL CHECK (length(code_hash) = 32),
    member_id TEXT NOT NULL UNIQUE REFERENCES members(id) ON DELETE CASCADE,
    client_id TEXT NOT NULL CHECK (client_id IN ('chirp-apple', 'chirp-windows', 'chirp-android')),
    code_challenge TEXT NOT NULL,
    expires_at INTEGER NOT NULL
) STRICT;
CREATE INDEX client_authorizations_expiry ON client_authorizations(expires_at);

CREATE TABLE client_login_resumptions (
    member_id TEXT PRIMARY KEY NOT NULL REFERENCES members(id) ON DELETE CASCADE,
    token_hash BLOB NOT NULL UNIQUE CHECK (length(token_hash) = 32),
    login_id TEXT NOT NULL,
    origin TEXT NOT NULL,
    platform TEXT NOT NULL CHECK (platform IN ('ios', 'macos', 'android', 'windows')),
    challenge TEXT NOT NULL DEFAULT '',
    challenge_expires_at INTEGER NOT NULL DEFAULT 0
) STRICT;

CREATE TABLE room_settings (
    sort_order INTEGER PRIMARY KEY AUTOINCREMENT,
    room_id TEXT NOT NULL UNIQUE,
    deleted INTEGER NOT NULL DEFAULT 0 CHECK (deleted IN (0, 1)),
    display_name TEXT NOT NULL CHECK (length(display_name) BETWEEN 1 AND 80),
    description TEXT NOT NULL DEFAULT '一个房间，几个朋友，随时聊聊。' CHECK (length(description) BETWEEN 1 AND 280),
    password_salt BLOB,
    password_hash BLOB,
    password_revision INTEGER NOT NULL DEFAULT 0 CHECK (password_revision >= 0),
    CHECK (room_id <> 'friends' OR deleted = 0),
    CHECK ((password_salt IS NULL AND password_hash IS NULL) OR
        (password_salt IS NOT NULL AND password_hash IS NOT NULL AND
         length(password_salt) = 16 AND length(password_hash) = 32))
) STRICT;
INSERT INTO room_settings(room_id, display_name) VALUES ('friends', '公开大厅');

CREATE TABLE room_join_reservations (
    member_id TEXT PRIMARY KEY NOT NULL REFERENCES members(id) ON DELETE CASCADE,
    login_id TEXT NOT NULL,
    room_id TEXT NOT NULL REFERENCES room_settings(room_id),
    entry_id TEXT NOT NULL UNIQUE,
    join_sequence INTEGER NOT NULL CHECK (join_sequence > 0),
    password_revision INTEGER NOT NULL CHECK (password_revision >= 0),
    expires_at INTEGER NOT NULL
) STRICT;

CREATE TABLE room_admissions (
    member_id TEXT PRIMARY KEY NOT NULL REFERENCES members(id) ON DELETE CASCADE,
    login_id TEXT NOT NULL,
    entry_id TEXT NOT NULL UNIQUE,
    room_id TEXT NOT NULL REFERENCES room_settings(room_id),
    join_sequence INTEGER NOT NULL CHECK (join_sequence > 0),
    expires_at INTEGER NOT NULL
) STRICT;
CREATE INDEX room_admissions_room ON room_admissions(room_id, expires_at);
CREATE INDEX room_admissions_expiry ON room_admissions(expires_at);

CREATE TRIGGER clear_login_grants AFTER UPDATE OF login_id ON members
WHEN OLD.login_id <> NEW.login_id
BEGIN
    DELETE FROM client_login_resumptions WHERE member_id = OLD.id;
    DELETE FROM room_join_reservations WHERE member_id = OLD.id;
    DELETE FROM room_admissions WHERE member_id = OLD.id;
END;

CREATE TABLE client_version_policies (
    platform TEXT PRIMARY KEY NOT NULL CHECK (platform IN ('ios', 'macos', 'windows', 'android')),
    latest_version TEXT NOT NULL,
    latest_build INTEGER NOT NULL CHECK (latest_build > 0),
    minimum_version TEXT NOT NULL,
    minimum_build INTEGER NOT NULL CHECK (minimum_build > 0),
    updated_at TEXT NOT NULL
) STRICT;
INSERT INTO client_version_policies(platform, latest_version, latest_build, minimum_version, minimum_build, updated_at)
SELECT column1, column2, column3, column2, column3, strftime('%Y-%m-%dT%H:%M:%SZ', 'now')
FROM (VALUES
    ('ios', '2026.12.6', 1),
    ('macos', '2026.12.6', 1),
    ('windows', '2026.12.6', 1),
    ('android', '2026.12.6', 1)
);

CREATE TABLE room_attachments (
    id TEXT PRIMARY KEY NOT NULL CHECK (length(id) = 32),
    room_id TEXT NOT NULL REFERENCES room_settings(room_id),
    owner_identity TEXT NOT NULL,
    ciphertext_size INTEGER NOT NULL CHECK (ciphertext_size BETWEEN 16 AND 104865792),
    uploaded_chunks INTEGER NOT NULL DEFAULT 0 CHECK (uploaded_chunks >= 0),
    ciphertext_sha256 TEXT NOT NULL CHECK (length(ciphertext_sha256) = 64),
    state TEXT NOT NULL DEFAULT 'reserved' CHECK (state IN ('reserved','uploading','paused','completed','delivered','cancelled','expired')),
    revision INTEGER NOT NULL DEFAULT 1 CHECK (revision > 0),
    updated_at INTEGER NOT NULL,
    completed_at INTEGER NOT NULL DEFAULT 0,
    terminal_at INTEGER NOT NULL DEFAULT 0,
    expires_at INTEGER NOT NULL
) STRICT;
CREATE INDEX room_attachments_expiry ON room_attachments(expires_at);

CREATE TABLE attachment_recipients (
    attachment_id TEXT NOT NULL REFERENCES room_attachments(id) ON DELETE CASCADE,
    identity TEXT NOT NULL,
    state TEXT NOT NULL DEFAULT 'pending' CHECK (state IN ('pending','received','skipped')),
    PRIMARY KEY (attachment_id, identity)
) STRICT;

CREATE TABLE attachment_chunks (
    attachment_id TEXT NOT NULL REFERENCES room_attachments(id) ON DELETE CASCADE,
    chunk_index INTEGER NOT NULL CHECK (chunk_index >= 0),
    sha256 TEXT NOT NULL CHECK (length(sha256) = 64),
    PRIMARY KEY (attachment_id, chunk_index)
) STRICT;

CREATE TABLE member_identities (
    member_id TEXT PRIMARY KEY NOT NULL REFERENCES members(id) ON DELETE CASCADE,
    account_key TEXT NOT NULL UNIQUE,
    device_identity BLOB NOT NULL,
    login_id TEXT NOT NULL
) STRICT;

CREATE TABLE registered_devices (
    device_key TEXT PRIMARY KEY NOT NULL,
    member_id TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE,
    account_key TEXT NOT NULL,
    document BLOB NOT NULL,
    name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 80),
    platform TEXT NOT NULL CHECK (platform IN ('ios', 'macos', 'windows', 'android')),
    created_at INTEGER NOT NULL,
    last_login_at INTEGER NOT NULL DEFAULT 0
) STRICT;
CREATE INDEX registered_devices_member ON registered_devices(member_id);

CREATE TABLE identity_blacklist (
    sequence INTEGER PRIMARY KEY AUTOINCREMENT,
    kind TEXT NOT NULL CHECK(kind IN ('account', 'device')),
    subject TEXT NOT NULL,
    account_id TEXT NOT NULL,
    account_key TEXT NOT NULL,
    username TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    UNIQUE(kind, subject)
) STRICT;
CREATE TRIGGER identity_blacklist_no_delete BEFORE DELETE ON identity_blacklist BEGIN SELECT RAISE(ABORT, 'permanent blacklist'); END;
CREATE TRIGGER identity_blacklist_no_update BEFORE UPDATE ON identity_blacklist BEGIN SELECT RAISE(ABORT, 'permanent blacklist'); END;

CREATE TABLE identity_setups (
    token_hash BLOB PRIMARY KEY NOT NULL CHECK (length(token_hash) = 32),
    member_id TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE,
    client_id TEXT NOT NULL CHECK (client_id IN ('chirp-apple', 'chirp-windows', 'chirp-android')),
    origin TEXT NOT NULL,
    code_challenge TEXT NOT NULL,
    expires_at INTEGER NOT NULL,
    candidate_root TEXT NOT NULL DEFAULT '',
    candidate_device TEXT NOT NULL DEFAULT '',
    challenge TEXT NOT NULL DEFAULT ''
) STRICT;
CREATE INDEX identity_setups_expiry ON identity_setups(expires_at);

CREATE TABLE identity_signals (
    sequence INTEGER PRIMARY KEY AUTOINCREMENT,
    sender TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE,
    recipient TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE,
    document BLOB NOT NULL,
    expires_at INTEGER NOT NULL
) STRICT;
CREATE INDEX identity_signals_expiry ON identity_signals(expires_at);
CREATE INDEX identity_signals_sender ON identity_signals(sender);
CREATE INDEX identity_signals_recipient ON identity_signals(recipient);

CREATE TABLE retired_passkeys (
    credential_id BLOB PRIMARY KEY NOT NULL,
    account_id TEXT NOT NULL,
    nickname TEXT NOT NULL,
    credential_json BLOB NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('rejected', 'blacklisted'))
) STRICT;

-- A row exists only once the corresponding revocation commits. Keep the
-- display record separate from the exact identities needed by the worker.
CREATE TABLE admin_operations (
    id TEXT PRIMARY KEY NOT NULL,
    kind TEXT NOT NULL CHECK(kind IN ('remove_participant','revoke_login','end_room')),
    room_id TEXT NOT NULL,
    member_id TEXT NOT NULL,
    status TEXT NOT NULL CHECK(status IN ('pending','completed','needs_attention')),
    target_count INTEGER NOT NULL DEFAULT 0,
    attempts INTEGER NOT NULL DEFAULT 0,
    failures INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    last_failure_at INTEGER NOT NULL DEFAULT 0,
    next_retry_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL
) STRICT;
CREATE INDEX admin_operations_due ON admin_operations(status, next_retry_at, created_at);
CREATE INDEX admin_operations_expiry ON admin_operations(expires_at);

-- Remove each row as soon as both stages succeed. Targets intentionally
-- survive account deletion, room changes, and application restarts.
CREATE TABLE admin_operation_entries (
    operation_id TEXT NOT NULL REFERENCES admin_operations(id) ON DELETE CASCADE,
    identity TEXT NOT NULL,
    group_done INTEGER NOT NULL DEFAULT 0 CHECK(group_done IN (0,1)),
    media_done INTEGER NOT NULL DEFAULT 0 CHECK(media_done IN (0,1)),
    PRIMARY KEY(operation_id, identity)
) STRICT;
