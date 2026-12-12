# School first on SQL (Hostinger): plan for Windows, APK and web (2026-12-12)

Status: **plan only, nothing built.** Decisions in section 13 come from the user first.

This is the first real step of `HOSTINGER_DATA_PLAN_2026-12-11.md` (whole app) and
`HOSTINGER_FILE_PLAN_2026-12-11.md` (file by file). Those plans put School at phase 6. **User,
2026-12-12: do School FIRST**, because School has no real data yet, so nothing can be lost and
the whole chain (Data API, MySQL, sign-in check, upload, fetch) can be tested on a module where
mistakes cost nothing. Everything built here is the shared base the other modules use later.

---

## 1. Why School is the right first module

- **No data to lose or copy.** No old-history copy, no bridge for old builds, no week of `both`
  is strictly needed (section 9).
- **One clean write path already exists.** Every School save goes through `SchoolStore.put`
  (`lib/pages/school/core/school_store.dart`) → Hive → one queue item
  (`collection: branches/<b>/<school collection>`, `docId`, `data`) → the generic writer in
  `SyncService._uploadPending` (one dedicated handler: `save_school_student`).
- **One clean read path already exists.** `SchoolSyncService.fetchRemoteSchoolData`
  (`lib/pages/school/utils/school_sync_service.dart`) pulls every collection of a branch and
  merges with `SchoolMerge` (newest `lastModified` wins, a pending local edit is never replaced,
  day logs merge per student).
- **Only two School files talk to Firestore** (`school_store.dart` for `Timestamp` only, and
  `school_sync_service.dart`). Screens never do.
- **It fixes a known weakness:** the pull is a full scan every time, on purpose, because "a
  `lastModified > x` query would skip records from a PC whose clock runs behind". The server's
  own change number (`seq`) removes that problem.

## 2. What stays exactly as it is

- **Screens, Hive boxes, keys, ids, `SchoolStore` API.** No School screen changes.
- **School over the LAN** (`lib/realtime/school_lan_share.dart`, §4zz-q): a saved record still
  goes to the branch's LAN server and desks at once; only the saving PC uploads.
- **Sign-in, users, roles, branch settings, requests:** Firestore, unchanged.
- **Rules:** own branch only (HQ Manager / Chairman / CEO see all); nothing deleted (status /
  `active: false` marks); payments append-only; a Save button never waits for the network.

## 3. The pieces

```
 Windows PC ─┐                               Hostinger
 Android APK ├─ HTTPS + Firebase sign-in ─►  data.gmwf.pk  (PHP Data API)
 Web app    ─┘   token (+ PC key on PCs)      │ checks token, role, branch
                                              │ /send  /changes  /media  /health
                                              ▼
                                            MySQL / MariaDB  (phpMyAdmin to look)
 every client ── sign in ──► Firebase Auth (unchanged); the API reads the caller's
                             users/<uid> record (role, branch) from Firestore, read-only
```

- **The "Data API" is not a physical server or a PC (user asked, 2026-12-12).** It is a folder
  of PHP files on the same Hostinger account as the MySQL database, run by Hostinger like a
  website. No extra machine, nothing to keep switched on, nothing extra to pay. GitHub uploads the
  files on each push. The only physical servers stay the LAN server PCs in the branches, unchanged.
- **Why the files are needed at all, instead of the app talking to MySQL directly:**
  - a direct connection needs the database password inside every APK and PC, where anyone can
    pull it out;
  - browsers (the web app) cannot open a MySQL connection at all;
  - Hostinger's MySQL only accepts outside connections from listed IP addresses, which phones
    on mobile data do not have;
  - the rules (own branch only, revoked accounts refused, newest wins, payments never changed,
    nothing deleted) must be checked by code nobody can change from their device;
  - the change numbers that let devices fetch "only what changed" must come from one place.
- The app **never** holds the database password and never connects to MySQL. Only the PHP API
  does (same as the whole-app plan, forbidden rule 1).
- The same API address and calls work on all three platforms; only small transport details
  differ (section 8).

## 4. Hostinger setup (phase S0)

| Item | Choice | Note |
|---|---|---|
| Plan | the plan we already have (Business / Cloud web hosting is enough for School) | VPS only if limits are reached later |
| Address | `data.gmwf.pk` (subdomain), HTTPS (free Let's Encrypt from hPanel) | HTTPS only; plain HTTP redirects |
| PHP | 8.2 or newer, extensions `pdo_mysql`, `openssl`, `curl`, `mbstring`, `zlib` | set in hPanel → PHP Configuration |
| Database | one database `gmwf_data`, one user for the API (`SELECT, INSERT, UPDATE` only — no `DELETE / DROP / TRUNCATE / ALTER`), one admin user for migrations (used by hand, not by the API) | Hostinger shared hosting runs **MariaDB**: SQL is written to work on MariaDB 10.6+ and MySQL 8 (no MySQL-only JSON index tricks) |
| Folders | `public_html/data/` = only `index.php` + `.htaccess`; code, `config.php` and the Firebase read key in `~/gmwf_api/` (outside `public_html`) | secrets never in git, never in the app |
| Cron | nightly backup (`mysqldump` → gz, 30 days, one copy off Hostinger) | compare / bridge crons are not needed for School |
| Libraries | `firebase/php-jwt` (sign-in token check), vendored in the repo (no Composer needed on the server) | |

Check before S1: `https://data.gmwf.pk/health` answers `{ok:true}` from all three platforms;
empty tables visible in phpMyAdmin.

## 5. Tables

Every School collection gets **its own table**, so phpMyAdmin shows School the way the app
thinks about it. All tables share the standard columns; a few real columns are added for
searching and reports (filled by the API from the record, so the app sends only the record).

### 5.1 Standard columns (every table)

| Column | Type | Meaning |
|---|---|---|
| `branch` | `VARCHAR(40)` | normalised by `SchoolBranchId.normalize` rules (server copy); `all` / empty refused |
| `id` | `VARCHAR(120)` | the record's id exactly as in Hive (`PREFIX-branch-millis-rand`, `2026-04`, …) |
| `data` | `LONGTEXT` (JSON, checked with `JSON_VALID`) | the whole record; a new field never needs a database change |
| `updated_at` | `DATETIME(3)` | the record's own `lastModified` — decides "newest wins" |
| `deleted_at` | `DATETIME(3) NULL` | delete mark (School does not delete today; kept for the pattern) |
| `seq` | `BIGINT UNSIGNED` | server change number, unique across the database, indexed |
| `by_uid`, `by_pc` | `VARCHAR` | who sent the last change |
| `stored_at` | `DATETIME(3)` | server time of the last change |

Primary key `(branch, id)`; index on `seq`; index on `(branch, seq)`.

### 5.2 The School tables

| Table (= Firestore collection name) | Extra columns | How a send is stored |
|---|---|---|
| `school_students` | `admission_no`, `name`, `class_name`, `section`, `status`, `father_cnic_digits` | newest wins |
| `school_teachers` | `name`, `status` | newest wins |
| `school_homerooms` | `class_name`, `section`, `year` | newest wins |
| `school_attendance` | **one row per student per day**: `date_key`, `student_id` | entries joined (see 5.3) |
| `school_teacher_attendance` | **one row per teacher per day**: `date_key`, `teacher_id` | entries joined |
| `school_calendar` | `kind` (settings / hol / ptm / month), `date_key` | newest wins |
| `school_events` | `date_key`, `kind` | newest wins |
| `school_grades` | `student_id`, `exam`, `year` | newest wins |
| `school_grade_attachments` | `exam`, `active` | newest wins; file goes to `school_media` |
| `school_fees` (old per-month, unused) | `month`, `student_id` | newest wins |
| `school_fee_configs` | `month` | newest wins; a closed month refuses changes (rule checked in the app today; the server checks `school_calendar` month state too) |
| `school_fee_sheets` | `month`, `student_id` | newest wins (written once at month close) |
| `school_fee_payments` | `receipt_no` (unique per branch), `student_id`, `month`, `amount`, `reverses_id` | **append-only**: a second send of the same id = "already have it"; a changed copy of an existing payment = refused |
| `school_fee_adjustments` | `month`, `student_id`, `amount` | append-only, like payments |
| `school_books` | `title`, `isbn`, `listed` | newest wins |
| `school_book_loans` | `book_id`, `member_id`, `due_on`, `returned_at` | newest wins |
| `school_library_members` | `kind`, `person_id` | newest wins |
| `school_library_settings` | — | newest wins |
| `school_audit_logs` | `action`, `entity`, `entity_id`, `at` | **append-only** |

Extra (new):

| Table | Purpose |
|---|---|
| `school_media` | photos and document pictures (student / teacher photo, CNIC, letters, degrees, exam attachments): `(branch, id)` = media id, `owner_table`, `owner_id`, `field`, `mime`, `bytes LONGBLOB`, `sha256`, `size`. Records keep only a media id (`media:<id>`), so the change feed never carries pictures. Limit 2 MB each, after the app's existing shrink. |
| `change_seq` | one `AUTO_INCREMENT` row source for `seq` (section 6.3) |
| `upload_receipts` | every `/send`: caller, PC, counts in / stored / already had / refused |
| `api_audit` | every stored change: who, PC, when, table, id, before → after (changed fields only) |
| `pc_keys` | registered PCs: hashed key, name, branch, who registered, revoked |

### 5.3 Day logs (attendance)

Today one Hive record per branch per day: `{date, entries: {<studentId>: {...}}}`.

- **On the way up** the app's route adapter splits a day record into one row per student
  (`school_attendance`: `branch`, `id = <date>|<studentId>`, `date_key`, `student_id`, `data =`
  that student's entry + `lastModified`).
- **On the server** each row is "newest wins" on its own `updated_at`, which is exactly today's
  per-entry rule in `SchoolMerge.mergeDayLog`.
- **On the way down** each row is merged into the Hive day record with the existing
  `SchoolMerge.mergeDayLog(local, {date, entries: {studentId: entry}})`.
- So the Hive shape, the screens and the LAN share stay the same.
- Biometric alias copies (the device service writes teacher days under raw branch keys such as
  `grt`) are folded by `SchoolBranchId.normalize` before sending, as reads already do.

## 6. The Data API (phase S1)

In the repo at `gmwf/hosting/data_api/` (so each version branch carries its matching API). Built
generic from day one (a `types.php` entry per table), so later modules only add entries.

### 6.1 Calls

| Call | Body / answer |
|---|---|
| `GET /health` | database ok, server time, API version. No sign-in needed (no data). |
| `POST /send` | `{type: "school", rows: [{table, branch, id, data, updated_at}]}` up to 200 rows / 1 MB. Answer per row: `stored` / `have` (same or older) / `refused` + reason. |
| `POST /changes` | `{cursors: {school: 18230}}` → rows with higher `seq` the caller may see, oldest first, max 1,000, plus the new cursor and `more: true/false`. |
| `POST /media` | one picture (multipart): stores in `school_media`, answers the media id. Repeat with the same `sha256` = same id. |
| `GET /media/<branch>/<id>` | the picture (same scope check), cached by the client. |
| `POST /pc/register` | admin registers a PC, gets its key once (section 7). |

### 6.2 Who is calling (every call except `/health`)

1. `Authorization: Bearer <Firebase ID token>` — checked with Google's public keys
   (`securetoken@system.gserviceaccount.com`, cached by their own expiry): signature RS256,
   `aud` = our Firebase project id, `iss`, `exp`, `auth_time`. Costs no Firestore quota.
2. The caller's role and branch: the API reads `users/<uid>` from Firestore over REST with a
   **read-only** key that lives only on Hostinger (outside `public_html`), and keeps it 10
   minutes. Revoked / deleted / inactive accounts are refused.
3. PCs also send `X-GMWF-PC: <key>` (section 7). Phones and the web app send only the token.

### 6.3 Storing a row (one database transaction per `/send`)

1. Scope check per row (section 7.2). A row outside scope = `refused: scope`.
2. `GET_LOCK('gmwf_seq')` → for each row: read the stored `updated_at`; if the new one is newer
   (or the row is new) write it, take the next `seq` from `change_seq`, write `api_audit`;
   else answer `have`. Append-only tables: insert once, never update.
3. `COMMIT`, then `RELEASE_LOCK`. Holding the lock until the commit makes `seq` order the same as
   commit order, so `/changes` can never skip a row that committed late. At School's size (a
   few hundred writes a day) the lock costs nothing; it is revisited for dispensary.
4. Write `upload_receipts`.

"Newest wins" is the same rule as `SchoolMerge.mergeRecord`. **One set of test cases (JSON
files in `hosting/data_api/tests/cases/`) is run by both the Dart test and the PHP test**, so the
two rules can never drift apart.

### 6.4 Forbidden in the API

Prepared statements only; no SQL built from text; no row ever deleted; no branch guessed (empty /
`all` / `hq` refused); CORS only for the web app's own address; size and rate limits per caller;
errors never show database details.

## 7. Roles and scope

### 7.1 School roles (same rules as the app)

`SchoolRoles.resolve` (`lib/pages/school/core/school_roles.dart`) + `SchoolAuthHelper`, exported
by `tool/export_access_rules.dart` to `hosting/data_api/rules/access.json`; a Dart test fails
when the app's rules and the file differ.

| School role | May send | May fetch | Branches |
|---|---|---|---|
| executive (chairman, ceo, hq manager, super / global admin) | everything | everything | all |
| executive (admin, manager, branch manager, supervisor) | everything | everything | own |
| principal, school admin | everything | everything | own |
| accountant | fee tables, audit | everything except staff-only rows | own |
| librarian | books, loans, members, library settings, audit | students, teachers (names), library | own |
| teacher | attendance of own classes, grades of own classes, audit | own branch School (no staff salary / fee config edits) | own |
| anyone else | nothing | nothing | — |

Exact per-table rights are taken from the existing helper during S1 and listed in `access.json`;
the table above is the summary for the user to confirm (section 13).

### 7.2 Per row

- The row's branch must be allowed for the caller.
- A teacher's attendance / grade row must be for a class the teacher holds (from
  `school_homerooms` / `school_teachers` on the server). **Ask the user** whether S1 needs this,
  or "own branch" is enough at first (suggested: own branch first, class check in S3).

### 7.3 PC keys

- An admin opens Settings › Data server on a PC and presses "Register this PC" once; the key is
  stored in `%APPDATA%\GMWF\data_api_key` (Windows user protection) and shown nowhere.
- A revoked key = that PC is refused until registered again.
- Phones and the web app have no PC key; the sign-in token alone decides (section 8).

## 8. The three platforms

| | Windows | Android APK | Web app |
|---|---|---|---|
| HTTP | `package:http` (already in pubspec), gzip request bodies | same | `package:http` (browser fetch); **no gzip upload** (School batches are small); responses gzipped by the server |
| Sign-in token | `FirebaseAuth.currentUser.getIdToken()` (refreshed before 5 min to expiry) | same | same (Firebase web) |
| PC key | yes | no | no |
| Local copy | Hive files | Hive files | Hive in IndexedDB (cleared if the browser clears site data: then a full fetch from cursor 0) |
| Upload queue | `SyncService` as today | same | same (confirm in S2 that the queue runs on web — today `CloudDb` falls back to the Firestore SDK there) |
| Fetch timer | every 60 s while open + after an upload + Refresh | every 60 s **only while the app is in front**; on resume, fetch once | every 60 s while the tab is visible |
| LAN share | yes (as today) | no | no |
| Pictures | `/media` upload + cached files | same | same; shown from `/media` URL with the token as a header (`Image.memory` after fetch, since `<img>` cannot send headers) |
| Special checks | none | HTTPS only — `usesCleartextTraffic="true"` in the manifest is left alone but the API never answers plain HTTP; Let's Encrypt works on Android 7+ | **CORS:** the API answers `OPTIONS` and sends `Access-Control-Allow-Origin` for the web app's own address only (+ `Authorization`, `X-GMWF-PC`, `Content-Type` headers). If the web app moves under the same domain (`gmwf.pk/web` → `data.gmwf.pk`), still cross-origin, so CORS is needed |

**Option for the web app (ask the user):** serve the API also at `<web app address>/api/` on the
same Hostinger account. Then the web app needs no CORS at all; Windows and APK keep using
`data.gmwf.pk`. Same PHP code, two addresses.

## 9. The switch and how School moves

- Firestore `app_config/data_route` → `{school: "firestore" | "both" | "hostinger"}`, copied into
  `app_settings` so it works offline. Read through `DataRoute.routeFor('school')`.
- **Test-branch override:** `{school: "firestore", school_test_branches: ["gujrat"]}` = only that
  branch's School goes to Hostinger. Used in S3 so one branch tests while others stay as they are.
- Because School has no data: **no history copy, no bridge cron, no nightly Firestore compare.**
  The `both` week is optional; suggested: skip it and go straight to `hostinger` for the test
  branch (section 13, question 3).
- Old builds: a PC on an old build still writes School to Firestore. Since nobody uses School
  yet, School stays unused on old builds; the School screen on a new build is the only one used.
  `/health` will list each PC's version from S2 on (the app sends its version header).

## 10. App changes (phase S2)

All new code is generic (used by the other modules later); only the School route is switched on.

### 10.1 New files

| File | What it does |
|---|---|
| `lib/services/data_api/data_api_client.dart` | base address (setting, default `https://data.gmwf.pk`), token, PC key, gzip (not on web), 20 s limit; errors mapped to the queue's existing kinds: offline / timeout / refused |
| `lib/services/data_api/data_route.dart` | reads `app_config/data_route` (listener + copy in `app_settings`); `routeFor(type, branch)` incl. the test-branch override |
| `lib/services/data_api/school_route_adapter.dart` | `branches/<b>/school_*` queue item → API rows (day logs split per student; pictures replaced by media ids after `/media`); answers back → queue result |
| `lib/services/data_api/change_feed.dart` | cursor per type in box `data_cursors_v1`; asks `/changes` on the timer; hands rows to the merge; **moves the cursor only after Hive has them**; pauses when hidden / in background / on LAN desks |
| `lib/services/data_api/school_merge_adapter.dart` | API row → `SchoolMerge.mergeRecord` / `mergeDayLog` → `SchoolStore.putFromCloud` (the same code `fetchRemoteSchoolData` runs today) |
| `lib/services/data_api/media_cache.dart` | picture upload / download, cached by media id (files on Windows / Android, IndexedDB on web) |
| `lib/services/data_api/pc_key_store.dart` | the PC key (Windows only) |
| `lib/pages/settings/data_server_page.dart` | admin: register this PC, address, route per type, last send / fetch, waiting count, "Fetch now" |

### 10.2 Changed files

| File | Change | Risk |
|---|---|---|
| `lib/services/sync_service.dart` | In the generic collection writer and the `save_school_student` handler: if `colPath` is a School path and `DataRoute.routeFor('school', branch)` is `hostinger`, send through `school_route_adapter` instead of `CloudDb`; `SchoolStore.markUploaded` unchanged (called on `stored` / `have`). `both` = Firestore first, then a mirror copy. Quota pause skipped for School items on `hostinger`. | Highest: every upload passes here. Change limited to an early branch on School paths; tests per path shape. |
| `lib/pages/school/utils/school_sync_service.dart` | `syncNow` / `fetchRemoteSchoolData`: on `hostinger` call `ChangeFeed.fetch('school')` instead of the Firestore pull. Status chip shows "Data server" | Low |
| `lib/pages/school/utils/school_local_storage.dart` | `compactMediaForCloud` / `compactTeacherMediaForCloud`: on `hostinger`, pictures become media ids (upload first). Hive keeps the picture as today for the screens. | Medium (pictures) |
| `lib/widgets/sync_status_indicator.dart` | "Data server" line (waiting n / last fetch / unreachable) | Low |
| `lib/services/sync_service.dart` `start()` | start `ChangeFeed` for the types on `hostinger` | Low |

**Not changed:** School screens, `SchoolStore`, `SchoolMerge`, `school_lan_share.dart`,
`realtime_router.dart`, LAN server, sign-in, Firestore rules.

### 10.3 Tests (sandbox)

- `data_route_test` — switch, offline copy, test-branch override.
- `school_route_adapter_test` — every School collection's path → rows; day log split; payments
  append-only; `all` branch refused before sending.
- `change_feed_test` — cursor moves only after Hive; a failed page keeps the cursor; pages of
  1,000; restart resumes.
- `school_merge_parity_test` — the shared JSON cases (section 6.3) give the same result in Dart
  as in PHP.
- `data_api_client_test` — offline / timeout / 401 / 403 / 500 mapped to the right queue result
  (never dropped).
- PHP: `tests/` for token check (expired, wrong project), scope (other branch, guardian,
  teacher), newest wins, append-only, seq order, media size limit.
- Existing: all `sandbox/school_*_test.dart` and `lan_*_test.dart` must still pass.

## 11. Testing it for real (phase S3)

Test branch: Gujrat (or a made-up "test" branch, section 13). Two days per platform pair.

| # | Check | Windows | APK | Web |
|---|---|---|---|---|
| 1 | Sign in as principal, enrol a student with photo → row in phpMyAdmin within seconds | ✓ | ✓ | ✓ |
| 2 | Same student appears on the other two platforms within ~1 minute | ✓ | ✓ | ✓ |
| 3 | Edit on two platforms offline, then online → newest edit wins everywhere; audit has both | ✓ | ✓ | ✓ |
| 4 | Mark a day's attendance on two PCs for different students → both kept (per-student rows) | ✓ | ✓ | ✓ |
| 5 | Fee payment twice (double click / two PCs) → one row; reversal = new row | ✓ | | ✓ |
| 6 | Month close → fee config of that month refused afterwards | ✓ | | |
| 7 | Teacher account from another branch → refused (`scope`); token of a revoked user → refused | ✓ | ✓ | ✓ |
| 8 | Hostinger unreachable (wrong address) → saves still instant, queue waits, nothing lost; fixed address → everything goes up | ✓ | ✓ | ✓ |
| 9 | Clear the app's data (web: clear site data) → full fetch from 0 restores everything | ✓ | ✓ | ✓ |
| 10 | PC clock set 1 day behind → its edits still reach others (seq, not clock, drives the fetch) | ✓ | ✓ | |
| 11 | LAN: two PCs on one LAN server still see School saves at once (unchanged) | ✓ | | |
| 12 | Backup restore into a second database: counts match | — | — | — |

Gate to S4: all twelve pass; `upload_receipts` show no refused rows except the deliberate ones;
`gmwf_sync.log` shows no stuck School items.

## 12. Phases (revised 2026-12-12: "I will do the Hostinger side when I get the time")

Two tracks. **Track C (Claude)** needs no Hostinger at all: everything is tested on GitHub
against a real MariaDB, and in the app with the switch still on `firestore`, so users see no
change. **Track H (user)** is the one-time Hostinger setup in `HOSTINGER_SETUP_GUIDE.md`, done
whenever there is time. The tracks meet at phase 4.

```
Track C:  P0 ─► P1 ─► P2 ─► P3 ─┐
Track H:  H (any time) ─────────┴─► P4 ─► P5 ─► P6 ─► P7
```

| # | Who | Phase | What is done | Gate before the next phase |
|---|---|---|---|---|
| **P0** | Claude | **Server base** | Settings, automatic tables (`001_core`, `010_school`), sign-in check, `/health`, `/whoami`, backups, test-and-upload workflow. **Built 2026-12-12, not run yet.** | Pushed to the version branch; GitHub run "test" green (lint, add-only migrations, smoke test incl. backup restore). Fix whatever the first run finds. |
| **P1** | Claude | **Server: store and fetch** | `/send` (newest wins, append-only payments / audit, attendance row per student, change numbers under the lock, audit lines, receipts), `/changes` (after a number, own branch only, 1,000 per page), `/media` (pictures, 2 MB limit, same picture once), `/pc/register` + revoke, School role rules (`rules/access.json` from `tool/export_access_rules.dart`), shared "newest wins" test cases (`tests/cases/*.json`). **Test-only sign-in:** CI signs its own tokens with a test key that exists only in CI; the deploy refuses to upload when that key is set, so it can never reach Hostinger. | GitHub tests: store / already-have / refused per row; another branch refused; payment changed after storing refused; no row skipped by `/changes` when two sends overlap; picture round trip; tables still create themselves. |
| **P2** | Claude | **App: the road to Hostinger (switch off)** | Section 10: `data_api_client`, `data_route` (+ test-branch override), `school_route_adapter`, `change_feed`, `school_merge_adapter`, `media_cache`, `pc_key_store`, Data server settings page; small changes in `sync_service.dart`, `school_sync_service.dart`, `school_local_storage.dart`, `sync_status_indicator.dart`. The switch stays `firestore`, so School keeps using Firestore. | Build check for Windows, `flutter build apk`, `flutter build web`; all `sandbox/school_*` and `sandbox/lan_*` tests pass; new tests (section 10.3) pass against a fake API in Dart; the Dart side passes the same shared test cases as PHP. |
| **P3** | Claude | **Release with the road built** | Commit on the version branch; included in the next patch build (`1.6.7.N`) so every PC and phone that updates already has it. Nothing changes for users while the switch is off. | Patch built; PCs updated as usual. |
| **H** | **User** | **Hostinger setup (any time)** | Guide sections 1–7: subdomain `data.gmwf.pk`, HTTPS, PHP 8.2, empty database, FTP login, GitHub `hostinger` environment with the 13 secrets. Then guide section 8: run the workflow once. | `https://data.gmwf.pk/health` answers `ok`; phpMyAdmin shows 26 tables (guide section 9). |
| **P4** | Together | **Connect** | Each platform signs in and calls `/whoami` from the Data server page: one Windows PC (also "Register this PC"), one Android phone, the web app. Check role and branch come back right. | All three platforms get their own role / branch; a revoked account and another branch are refused. |
| **P5** | Together | **Test branch** | Switch School to `hostinger` for the test branch only (`school_test_branches`, decision 4: separate "test" branch first). Run the 12 checks of section 11 on Windows, APK and web. | All 12 checks pass; no refused rows except deliberate ones; no stuck School items in `gmwf_sync.log`. |
| **P6** | User decides | **Every branch** | School on `hostinger` everywhere; Firestore School collections get no new writes (kept read-only). | A week steady; backups and the nightly copy working. |
| **P7** | Claude | **Next module** | Lessons written into the whole-app plans; the next module (dispensary or attendance) reuses the same server and app road, adding only its tables, adapter and merge. | User picks the module. |

**What can go wrong before Hostinger exists, and why it is safe:** P1–P3 never talk to Hostinger.
The app's switch is off, the deploy job skips itself while the secrets are missing (the run stays
green), and the tests use their own database on GitHub. So Track C can be finished and shipped
long before Track H.

Each phase is its own commit on the version branch (CLAUDE.md git rule). Nothing changes for users
until P5, and then only on the test branch.

## 13. Decisions needed from the user

1. **Hostinger plan** (Premium / Business / Cloud / VPS) and may we use `data.gmwf.pk`? Where is
   the web app hosted today (the `web/htaccess` uses `/web/`)?
2. **Web app API address:** `data.gmwf.pk` with CORS (suggested), or also `<web address>/api/`
   so the web app needs no CORS?
3. **Skip the `both` week for School** (suggested, since there is no data) and go straight to
   `hostinger` on a test branch?
4. **Test branch:** Gujrat (real School branch) or a separate "test" branch that never mixes with
   real data (suggested for the first days, then Gujrat)?
5. **Teacher scope:** own branch only at first (suggested), class check later?
6. **Pictures:** in MySQL (`school_media`, simplest backups, suggested) or as files on Hostinger
   disk?
7. **Who registers PCs** (PC keys): HQ Manager / admin only (suggested)?
8. **Off-Hostinger backup:** Google Drive or the HQ PC?
9. Who holds the phpMyAdmin / database admin password (never in the app or chat)?

## Progress

- 2026-12-12: plan written from the code on branch 1.6.7.5 (`SchoolStore`, `SchoolSyncService`,
  `SyncService` School handlers, `school_lan_share`, School roles). Nothing built.
- 2026-12-12 (user: "nothing manual … tables create by themselves"): **S0 base built**, setup
  guide `HOSTINGER_SETUP_GUIDE.md`. `hosting/data_api/`: the API creates / updates its own tables
  (`Migrator`: `app/migrations/*.sql` run once each, recorded in `schema_migrations`, lock against
  two at once, fingerprint so normal calls skip the check); tables `001_core.sql` + `010_school.sql`
  (19 School tables + `school_media`); Firebase sign-in check with Google's certificates and the
  caller's role / branch read from their own `users/<uid>` with their own token (no Firebase key
  on Hostinger); `/health` (admin detail with token), `/whoami`, admin backup run / download;
  daily backup made by the API itself after an answer (no cron). `.github/workflows/data_api.yml`:
  tests on MariaDB 10.11 (PHP lint, migrations add-only, smoke test incl. backup restore) →
  config from GitHub secrets → FTPS upload → live `/health` check; nightly encrypted backup copy.
  Section 4's "two database users" is dropped (hPanel cannot limit rights); the API itself refuses
  DELETE / DROP / TRUNCATE. **Not run anywhere yet:** no PHP / MySQL on the dev PC; the tests run
  on GitHub at the first push. `/send`, `/changes`, `/media`, PC registration = S1.
