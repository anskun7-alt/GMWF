-- School tables (docs/SCHOOL_SQL_PLAN_2026-12-12.md section 5). Applied by the API itself.
-- One table per School collection, named exactly like the Firestore collection.
-- Standard columns: branch + id (the record's own id), data (whole record as JSON),
-- updated_at (record's lastModified: newest wins), deleted_at (mark, row stays),
-- seq (server change number), by_uid / by_pc, stored_at. Extra columns are filled by the API
-- from the record, for searching and reports.

-- Students (SchoolCollection.students). Never deleted: status changes.
CREATE TABLE IF NOT EXISTS school_students (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  admission_no VARCHAR(40) NULL,
  name VARCHAR(190) NULL,
  class_name VARCHAR(40) NULL,
  section VARCHAR(20) NULL,
  status VARCHAR(20) NULL,
  father_cnic_digits VARCHAR(20) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  KEY ix_admission (branch, admission_no),
  KEY ix_class (branch, class_name, section),
  KEY ix_father (father_cnic_digits),
  CONSTRAINT ck_school_students_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Teachers (SchoolCollection.teachers).
CREATE TABLE IF NOT EXISTS school_teachers (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  name VARCHAR(190) NULL,
  status VARCHAR(20) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  CONSTRAINT ck_school_teachers_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Class teacher per class / section / year.
CREATE TABLE IF NOT EXISTS school_homerooms (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  class_name VARCHAR(40) NULL,
  section VARCHAR(20) NULL,
  year VARCHAR(10) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  KEY ix_class (branch, class_name, section),
  CONSTRAINT ck_school_homerooms_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Student attendance: ONE ROW PER STUDENT PER DAY, id = <yyyy-MM-dd>|<studentId>.
CREATE TABLE IF NOT EXISTS school_attendance (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  date_key CHAR(10) NOT NULL,
  student_id VARCHAR(120) NOT NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  KEY ix_day (branch, date_key),
  KEY ix_student (branch, student_id, date_key),
  CONSTRAINT ck_school_attendance_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Teacher attendance: ONE ROW PER TEACHER PER DAY, id = <yyyy-MM-dd>|<teacherId>.
CREATE TABLE IF NOT EXISTS school_teacher_attendance (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  date_key CHAR(10) NOT NULL,
  teacher_id VARCHAR(120) NOT NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  KEY ix_day (branch, date_key),
  KEY ix_teacher (branch, teacher_id, date_key),
  CONSTRAINT ck_school_teacher_attendance_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Calendar: settings, holidays hol-<date>, PTM ptm-<month>, month state month-<month>.
CREATE TABLE IF NOT EXISTS school_calendar (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  kind VARCHAR(20) NULL,
  date_key VARCHAR(10) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  KEY ix_kind (branch, kind, date_key),
  CONSTRAINT ck_school_calendar_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Bimonthly events (report only, no fee effect).
CREATE TABLE IF NOT EXISTS school_events (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  kind VARCHAR(40) NULL,
  date_key CHAR(10) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  KEY ix_day (branch, date_key),
  CONSTRAINT ck_school_events_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Grades per student per exam.
CREATE TABLE IF NOT EXISTS school_grades (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  student_id VARCHAR(120) NULL,
  exam VARCHAR(80) NULL,
  year VARCHAR(10) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  KEY ix_student (branch, student_id),
  KEY ix_exam (branch, year, exam),
  CONSTRAINT ck_school_grades_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- One attachment per exam (the file itself is in school_media).
CREATE TABLE IF NOT EXISTS school_grade_attachments (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  exam VARCHAR(80) NULL,
  active TINYINT(1) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  CONSTRAINT ck_school_grade_attachments_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Old per-month fee records (kept readable, no longer written by the app).
CREATE TABLE IF NOT EXISTS school_fees (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  month CHAR(7) NULL,
  student_id VARCHAR(120) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  KEY ix_month (branch, month),
  CONSTRAINT ck_school_fees_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Fee settings per month (id = yyyy-MM). A closed month is not changed.
CREATE TABLE IF NOT EXISTS school_fee_configs (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  month CHAR(7) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  CONSTRAINT ck_school_fee_configs_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Frozen fee sheets written at month close (id = <yyyy-MM>_<studentId>).
CREATE TABLE IF NOT EXISTS school_fee_sheets (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  month CHAR(7) NULL,
  student_id VARCHAR(120) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  KEY ix_month (branch, month),
  KEY ix_student (branch, student_id),
  CONSTRAINT ck_school_fee_sheets_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Payments and reversals. APPEND-ONLY: stored once, never changed.
CREATE TABLE IF NOT EXISTS school_fee_payments (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  receipt_no VARCHAR(40) NULL,
  student_id VARCHAR(120) NULL,
  month CHAR(7) NULL,
  amount DECIMAL(12,2) NULL,
  reverses_id VARCHAR(160) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  UNIQUE KEY uq_receipt (branch, receipt_no),
  KEY ix_student (branch, student_id),
  KEY ix_month (branch, month),
  CONSTRAINT ck_school_fee_payments_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Adjustments after close and concessions. APPEND-ONLY.
CREATE TABLE IF NOT EXISTS school_fee_adjustments (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  month CHAR(7) NULL,
  student_id VARCHAR(120) NULL,
  amount DECIMAL(12,2) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  KEY ix_student (branch, student_id),
  CONSTRAINT ck_school_fee_adjustments_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Library books. Never deleted: unlisted with a reason.
CREATE TABLE IF NOT EXISTS school_books (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  title VARCHAR(255) NULL,
  isbn VARCHAR(40) NULL,
  listed TINYINT(1) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  KEY ix_isbn (isbn),
  CONSTRAINT ck_school_books_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Library loans.
CREATE TABLE IF NOT EXISTS school_book_loans (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  book_id VARCHAR(160) NULL,
  member_id VARCHAR(160) NULL,
  due_on CHAR(10) NULL,
  returned_at VARCHAR(30) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  KEY ix_book (branch, book_id),
  KEY ix_member (branch, member_id),
  CONSTRAINT ck_school_book_loans_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Library members and per-person overrides.
CREATE TABLE IF NOT EXISTS school_library_members (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  kind VARCHAR(20) NULL,
  person_id VARCHAR(160) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  CONSTRAINT ck_school_library_members_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Library settings (id = default).
CREATE TABLE IF NOT EXISTS school_library_settings (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  CONSTRAINT ck_school_library_settings_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- School audit lines. APPEND-ONLY.
CREATE TABLE IF NOT EXISTS school_audit_logs (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  data LONGTEXT NOT NULL,
  updated_at DATETIME(3) NOT NULL,
  deleted_at DATETIME(3) NULL,
  seq BIGINT UNSIGNED NOT NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  action VARCHAR(60) NULL,
  entity VARCHAR(60) NULL,
  entity_id VARCHAR(160) NULL,
  at VARCHAR(30) NULL,
  PRIMARY KEY (branch, id),
  UNIQUE KEY uq_seq (seq),
  KEY ix_branch_seq (branch, seq),
  KEY ix_entity (branch, entity, entity_id),
  CONSTRAINT ck_school_audit_logs_json CHECK (JSON_VALID(data))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Pictures and documents (student / teacher photos, CNIC, letters, exam files).
-- Records hold only 'media:<id>', so fetching changes never carries pictures.
CREATE TABLE IF NOT EXISTS school_media (
  branch VARCHAR(40) NOT NULL,
  id VARCHAR(160) NOT NULL,
  owner_table VARCHAR(64) NOT NULL,
  owner_id VARCHAR(160) NOT NULL,
  field VARCHAR(64) NOT NULL,
  mime VARCHAR(80) NOT NULL,
  size_bytes INT UNSIGNED NOT NULL,
  sha256 CHAR(64) NOT NULL,
  bytes LONGBLOB NOT NULL,
  deleted_at DATETIME(3) NULL,
  by_uid VARCHAR(128) NOT NULL DEFAULT '',
  by_pc VARCHAR(64) NOT NULL DEFAULT '',
  stored_at DATETIME(3) NOT NULL,
  PRIMARY KEY (branch, id),
  KEY ix_owner (branch, owner_table, owner_id),
  KEY ix_sha (branch, sha256)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
