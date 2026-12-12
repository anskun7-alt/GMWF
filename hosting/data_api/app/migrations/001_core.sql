-- Core tables of the GMWF Data API. Applied by the API itself (Migrator.php).
-- Rules for every migration file:
--   * never edit a file after it was deployed: add a new numbered file instead;
--   * additive only (CREATE ... IF NOT EXISTS, ADD COLUMN); never DROP / DELETE / TRUNCATE;
--   * a statement ends with ";" at the end of a line; no ";" inside text.

-- Server change numbers. Every stored change takes the next number (under a lock, so the
-- order of numbers is the order of commits: a fetch can never skip a row).
CREATE TABLE IF NOT EXISTS change_seq (
  seq BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  tbl VARCHAR(64) NOT NULL,
  made_at DATETIME(3) NOT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Small key/value notes of the API itself (last backup time, ...).
CREATE TABLE IF NOT EXISTS api_state (
  k VARCHAR(64) NOT NULL PRIMARY KEY,
  v TEXT NULL,
  updated_at DATETIME(3) NOT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Every /send: who, from where, how many stored / already had / refused.
CREATE TABLE IF NOT EXISTS upload_receipts (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  at DATETIME(3) NOT NULL,
  uid VARCHAR(128) NOT NULL,
  pc VARCHAR(64) NOT NULL DEFAULT '',
  app_version VARCHAR(32) NOT NULL DEFAULT '',
  data_type VARCHAR(32) NOT NULL,
  rows_in INT UNSIGNED NOT NULL,
  rows_stored INT UNSIGNED NOT NULL,
  rows_had INT UNSIGNED NOT NULL,
  rows_refused INT UNSIGNED NOT NULL,
  refused_reasons TEXT NULL,
  KEY ix_at (at),
  KEY ix_uid (uid)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Every stored change: who, PC, when, table, id, changed fields (before -> after).
CREATE TABLE IF NOT EXISTS api_audit (
  id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  at DATETIME(3) NOT NULL,
  uid VARCHAR(128) NOT NULL,
  pc VARCHAR(64) NOT NULL DEFAULT '',
  tbl VARCHAR(64) NOT NULL,
  branch VARCHAR(40) NOT NULL,
  row_id VARCHAR(160) NOT NULL,
  action VARCHAR(16) NOT NULL,
  changes LONGTEXT NULL,
  KEY ix_row (tbl, branch, row_id),
  KEY ix_at (at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Registered Windows PCs (only the SHA-256 of each key is kept).
CREATE TABLE IF NOT EXISTS pc_keys (
  id VARCHAR(64) NOT NULL PRIMARY KEY,
  key_hash CHAR(64) NOT NULL,
  pc_name VARCHAR(120) NOT NULL,
  branch VARCHAR(40) NOT NULL,
  registered_by VARCHAR(128) NOT NULL,
  registered_at DATETIME(3) NOT NULL,
  last_seen_at DATETIME(3) NULL,
  app_version VARCHAR(32) NOT NULL DEFAULT '',
  revoked_at DATETIME(3) NULL,
  revoked_by VARCHAR(128) NULL,
  UNIQUE KEY uq_key (key_hash)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
