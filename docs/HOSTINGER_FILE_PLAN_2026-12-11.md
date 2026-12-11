# Hostinger move: file-by-file plan, saving, roles, forbidden, removed (2026-12-11)

Status: **plan only, nothing built.** This is the working detail for
`HOSTINGER_DATA_PLAN_2026-12-11.md` (the "what and why"). This file says **which file changes,
how, what it affects, how each thing is saved, who may do what, what is forbidden and what is
removed.**

Numbers come from the code on branch 1.6.7.5 (2026-12-11):
- `_uploadPending` in `sync_service.dart` handles about 105 kinds of queued saves;
- about 70 files read or write Firestore directly;
- roles come from `permission_service.dart` (what each role may do) and `branch_scope.dart`
  (which branches).

---

## 1. Who does what (the parts of the system)

| Part | Its job after the move | Its job is NOT |
|---|---|---|
| **Hive on each PC / phone** | The working copy. Every screen reads it. Every save lands here first. | Never the only copy for long: everything is queued for upload. |
| **Upload queue** (`sync_queue`, `SyncService`, `ServerSyncManager`) | Holds every change until the store confirms it. | Never drops an item because of a failed try. |
| **LAN server PC** | Live link for desks (tokens, prescriptions, stock), as today. Uploads dispensary data for its branch. Fetches its branch's changes. | Not a store for other branches. |
| **Desks** (receptionist, doctor, dispenser, hybrid) | Work over the LAN only, as today. | Never talk to Hostinger for dispensary data; never upload it. |
| **Firestore** | Sign-in, user accounts and roles, branch records and desk settings, `app_config/*` (including the new `data_route`), requests and decisions, notifications, phone pushes, update info. | After its type is switched: no longer the store for tokens, attendance and the other data. |
| **Data API (PHP on Hostinger)** | The only door to MySQL. Checks who is calling, their role and branch. Stores, answers fetches and reports. | Never trusts the app's own word about role or branch. |
| **MySQL** (seen in phpMyAdmin) | Stores the data, with change numbers (`seq`), delete marks and audit. | Never edited by hand. |
| **Hostinger cron jobs** | Copy old builds' Firestore writes in, nightly compare, nightly backup, phone push. | Never deletes anything. |

---

## 2. People's roles: what the Data API lets each one do

The API uses the **same two rule sets the app already has**, so nothing new is invented:
- **What a role may do** = `PermissionService` (`lib/services/permission_service.dart`).
- **Which branches** = `BranchScope.otherBranchRoles` (`hqmanager`, `chairman`, `ceo`, `superadmin`,
  `globaladmin`): these see every branch. Everyone else sees their own branch only. Plain
  "admin" / "manager" have every permission but **only in their own branch** (the existing rule).

`tool/export_access_rules.dart` (new) writes both tables to `hosting/data_api/rules/access.json`.
A test fails when the app's tables and that file differ, so the two never drift apart.

| Role (as stored) | Sends (writes) | Fetches / reads | Branches |
|---|---|---|---|
| chairman, ceo, hq manager, global admin, super admin | everything | everything, all reports | all |
| admin, manager | everything | everything in own branch | own |
| global accounts | finance, donations | finance, donations, reports | all (has `viewBranchSpecificStats` only, so: summaries) — **ask user** |
| branch manager | stock, finance, donations, kitchen, madrassa, school, patients, users' data (not sign-in) | the same + branch reports | own |
| supervisor | stock, patients, madrassa admin | the same + branch reports | own |
| server (LAN server PC) | tokens, prescriptions, dispensary records, patients, stock, food tokens | own branch dispensary + catch-up | own |
| doctor, receptionist, dispenser, combined desk roles | **nothing directly** (their LAN server sends) | nothing (LAN) — if a desk has no LAN link it behaves like the server for its own records | own |
| office boy, kitchen, dasterkhwaan kitchen | food tokens, food logs, kitchen stock, donations they take | the same | own |
| donations | donations, donors, boxes | the same | own |
| madrassa admin / principal | madrassa everything | madrassa | own |
| madrassa teacher | day entries, attendance, leave decisions of their classes | own branch madrassa | own |
| madrassa guardian (phone) | reply, leave request, PTM join, rejoin request **for own children only** | own children only | children's branch |
| school principal / admin / teacher | School collections (as `SchoolAuthHelper` allows) | School | own |
| staff, user, employee | own attendance marks where the screen allows, own tasks | own records + what their screens show today | own |
| donor (portal) | nothing | own donations only | — |

Checked **on the server for every row**:
- the row's branch must be allowed for the caller;
- a branch of `all` / empty is refused;
- a guardian's row must belong to one of their linked children (from their Firestore account).

Approvals stay where they are: requests and decisions stay on Firestore, and the approve buttons
keep their role checks (`ExpiryService.canApprove`, `RequestApprovalRules`). An approval's
**effect** (stock movement, patient fix) is a normal queued save and goes through the API like
any other.

---

## 3. How each thing is saved (step by step)

### 3.1 The common path (every data type)

1. **Screen → Hive.** The screen saves to Hive exactly as today and returns. **A Save button never
   waits for Hostinger** (rule from §4zz-z6).
2. **Hive → queue.** The same queue item as today (`save_entry`, `save_attendance_record`…).
3. **Queue → `CloudDb`.** The upload code in `_uploadPending` / `ServerSyncManager` writes the
   same Firestore path it writes today, for example `branches/gujrat/serials/2026-12-11/…`.
4. **`CloudDb` asks the route table** (`data_route_table.dart`) what this path is (type, table, id,
   branch), then asks the switch (`data_route.dart`) where that type goes:
   - `firestore` → Firestore REST, as today.
   - `both` → Firestore first (still the main copy, so the item's result is Firestore's
     answer). Then a copy goes to the **mirror queue** (`hostinger_mirror_v1`, Hive), which sends
     it to the API in the background. A failed mirror copy waits there; it is never lost and
     never blocks the main queue.
   - `hostinger` → the API's `/send`. Firestore is not written.
5. **API stores it** (one database transaction):
   - checks caller, role, branch;
   - "newest wins" on `updated_at`;
   - writes the row, gives it the next `seq`, writes an audit line;
   - answers *stored* / *already have it* / *refused + reason*.
6. **Queue item leaves** only on *stored* or *already have it*. No internet, timeout or server
   error = not a try (same as `planAfterFailedTry`). *Refused* = stays, reason in
   `gmwf_sync.log`.
7. **Other PCs fetch it** through the change feed within ~1 minute and merge it into their Hive
   with that type's merge rule (section 3.3).

### 3.2 Special cases

| What | How it is saved | Why |
|---|---|---|
| **Token** (`save_entry`, `update_serial_status`) | One row per branch + serial in `tokens`. `-COLLISION-` copies are never sent (`isCollisionCopyKey`, unchanged). | Same as Firestore today (one document per serial). |
| **Prescription** | One row per branch + serial in `prescriptions`. | Same. |
| **Stock** | Every change is a **movement** with its own id in `stock_movements` (insert once; a repeat is "already have it"). In the same transaction the batch row's `qty` changes only if the movement was new. Batch details (name, expiry…) are a normal "newest wins" row. **No quantity figure is ever sent on its own.** | Rule §4d. Replaces the Firestore transaction with `lastOps`. |
| **Patient delete** | Row gets `deleted_at` + `deleted_made_at` (when the person pressed delete). A delete older than the row's `restored_at` is refused (the rule from `deleteOvertakenByRestore`, now on the server). | Restores can no longer be undone by an old queued delete from another PC (§4zz-o). |
| **Staff attendance** | One row per employee per day (`staff_attendance`). Punch times **joined**, never replaced. Status / leave / note "newest wins". | Rule §4f. |
| **Biometric punch** | `biometric_punches` unique on device + pin + time. | A punch read twice is stored once. |
| **Madrassa / School day log** | One row per student per day. The madrassa day document per branch is split into rows by the route table. `leaveHistory` lists are joined, never shortened. | Guardians fetch only their child. |
| **Payments** (fees, payouts, donations, loan repayments) | Append-only; a void / reversal is a new row pointing at the old one. Payout id `payout_<employee>_<yyyy-MM>` stays unique. Receipt numbers stay as made by the app. | Rules §4 fees, §4zz-d payroll. |
| **Ramadan entry / hand-over** | Row per entry. Hand-over fields "newest wins". | — |
| **Audit lines** | Append-only. | — |
| **User account, role, branch move** | **Firestore, unchanged** (`save_user`, `delete_user`, `access_restore_request`). | Sign-in stays on Firestore. |
| **Requests and decisions** | **Firestore, unchanged** (`save_*_request`, `update_request_status`…). | Live, small. |
| **Branch record / desk settings** | **Firestore, unchanged** (`BranchDeskSettings`, `BranchRecords`). | Live, small. |

### 3.3 Fetching and merging (how other PCs get it)

- **New `ChangeFeed`** runs on every PC and phone that is not a LAN desk:
  - asks `/changes` with its cursors every 60 s, right after an upload, and on Refresh;
  - writes the rows into Hive through `MergeRegistry`;
  - only then moves its cursors (box `data_cursors_v1`).
- `MergeRegistry` holds **one merge function per type**, taken out of today's download code so
  the rules stay the same:

| Type | Merge rule (today's rule, moved) | Taken from |
|---|---|---|
| tokens, prescriptions | `realEntryUid`, collision guard, never undo a dispensed status | `local_storage_service.downloadTodayTokens`, `server.dart _downloadTodayTokens` |
| patients | `PatientRecordRules` (deleted list, `restoredSinceDelete`, never undo a newer edit) | `_downloadAllPatients` |
| stock | `StockLedger._apply` (movement once by id) | `stock_sync.dart`, `stock_cloud.dart` |
| staff attendance | `_mergeDownloadedAttendance` (unsent local edit kept, punches joined) | `finance_local_storage.downloadAttendance` |
| employees | `pickNewestEmployeeDocs`, deleted list | `downloadEmployees` |
| madrassa | `_mergeStudentEntry`, `mergeTeacherCopies`, stub rule `isRealStudentRecord` | `madrassa_local_storage` downloads |
| school | `SchoolMerge` | `school_sync_service.dart` |
| donations, food tokens, finance, ramadan, audit | each existing download's merge | their storage files |

**LAN desks never run the feed.** They get everything over the LAN as today.

---

## 4. Forbidden (hard rules, for code and for people)

1. **The app never holds the MySQL password and never connects to MySQL.** Only the API does.
   phpMyAdmin passwords are never in the app, the repo, the installer or chat.
2. **No Firestore service key on PCs** (§4 open questions rule). The cron's key lives only on
   Hostinger, outside `public_html`.
3. **No SQL built from text.** Prepared statements only.
4. **No row is ever deleted.** The API's database user has no `DELETE`, `DROP`, `TRUNCATE` or
   `ALTER` right. A delete is `deleted_at`.
5. **No stock quantity is written directly.** Only movements change `qty`.
6. **No branch is guessed.**
   - A row with branch empty / `all` / `hq` is refused.
   - A record is never relabelled to the sender's or server's branch (§4zz-q).
7. **No Save button waits for the network** (§4zz-z6).
8. **Desks never send dispensary data to Hostinger.** The LAN path stays the only desk path.
9. **A cursor never moves before the rows are in Hive.**
10. **A failed fetch or report is never stored as a figure** (§4h).
11. **No type goes to `hostinger` without a week on `both` and matching nightly counts.** Only
    one main store per type at a time.
12. **Ids never change in the move.** Firestore document id = row `id`.
13. **No hand edits in phpMyAdmin.** Fixes go through the app (audited) or a reviewed script with
    a dry run and the user's yes (the way patient fixes were done in §4zz-h).
14. **No new direct `FirebaseFirestore.instance` write or read for a moved type.** Everything goes
    through `CloudDb` (writes) or `DataRead` / `ChangeFeed` (reads). A ratchet test counts the
    direct calls that are left; the count may only go down.
15. **No passwords in data rows** (the plain-text password in Firestore user documents is a
    separate open item, §4j).
16. **Guardians and donors never receive other people's rows**, even in a report.
17. **No bare `print(` on the change-feed path** (§4k): it runs every minute on every PC.

---

## 5. What is removed (and when)

Removed **per type, only after that type is on `hostinger` and every PC of every branch runs the
new build**. Until then the old code stays as the fall-back for `firestore` / `both`.

| Removed | Where | Replaced by |
|---|---|---|
| Daily-quota pause and "wait until 13:00" for moved types | `quota_service.dart`, `SyncService.triggerUpload`, `planAfterFailedTry` quota branch | nothing (no daily limit) — kept for Firestore types |
| Per-PC 3,000/day backlog share for attendance and old items | `sweepAllPendingLocalData` | sent at once |
| LAN server "upload a token after it is dispensed or after 10 min" delay | `server_sync_manager.dart` | sent at once (no write cost) |
| "Unchanged skipped" hashes for moved types | `cloud_db.dart` (`_UnchangedCache`) | "already have it" from the API |
| Day-document existence checks (`_dayDocListHas`, `restListHas`) for food tokens | `sync_service.dart`, `cloud_db.dart` | row ids |
| Per-module Firestore downloads (≈40 functions, listed in section 6.3) | storage services | `ChangeFeed` |
| Dashboard / branch day-count caches (1 h / 6 h / 7 days) and their cloud re-reads | `home_dashboard_service.dart`, `branches_providers.dart` | `/report/*` |
| Cloud deleted lists `app_config/deleted_patients`, `deleted_employees` | `deleted_records.dart` | `deleted_at` column. **`deleted_users` stays** (users stay on Firestore) |
| Cloud lookups of doctor name / "token by" per LAN message | `EnrichLookupCache`, `enrichRawDocs` | fields already on the token row |
| `_downloadAllFromFirestore` on the LAN server | `server_sync_manager.dart` | `ChangeFeed` (server scope) |
| Firestore clean-up of moved collections | `tools/firestore_structure_sanitizer.dart` | nothing (the sanitizer skips moved types from phase 2) |
| Madrassa day document "one per branch" for new data | upload path of `save_madrassa_daily_log` | row per student per day |
| Guardian phone's direct cloud copy | `parent_report_card._cloudCopyInBackground` | the normal queue only |

**Never removed:**
- Hive boxes and the LAN;
- the Firestore copy of history (kept read-only, no new writes after the switch);
- requests, sign-in, settings on Firestore;
- the upload queue and its rules.

---

## 6. File-by-file changes

Phase numbers refer to `HOSTINGER_DATA_PLAN_2026-12-11.md` section 13.

### 6.1 New: Data API on Hostinger (`gmwf/hosting/data_api/`, in this repo so each version branch carries its matching API)

| File | What it does | Phase |
|---|---|---|
| `public/index.php` | One entry, routes `/send`, `/changes`, `/record`, `/search`, `/report/*`, `/health`, `/pc/register` | 1 |
| `lib/db.php` | PDO to MySQL, transactions, prepared statements only | 1 |
| `lib/auth.php` | Checks the Firebase sign-in token against Google's public keys (cached 6 h); checks the per-PC key (hashed in `pc_keys`) | 1 |
| `lib/account.php` | Reads the caller's Firestore user record (role, branch, guardian links) with the read-only key, keeps it 10 min | 1 |
| `lib/scope.php` | Role + branch + guardian rules from `rules/access.json` | 1 |
| `lib/types.php` | One entry per data type: table, key columns, search columns, merge kind (newest wins / append / movement / joined list) | 1 |
| `routes/send.php` | Store rows (newest wins, append, stock movement, joined lists), give `seq`, audit, answer per row | 1 |
| `routes/changes.php` | Rows after each cursor, only what the caller may see, 1,000 per page | 1 |
| `routes/report_*.php` | day-counts, branch-day, performance, stock-sheet, attendance-month, payroll-month, donations, madrassa-month, food-tokens | 3–6 |
| `routes/record.php`, `routes/search.php` | One old record; search by CNIC digits / name / phone | 3 |
| `routes/health.php` | Database, disk, last send / fetch per PC, versions | 1 |
| `routes/pc_register.php` | Admin registers a PC, gets its key once | 1 |
| `sql/001_core.sql` | `seq_counter`, `audit`, `upload_receipts`, `pc_keys`, `type_cursors` | 1 |
| `sql/010_dispensary.sql` … `070_ramadan.sql` | One file per module's tables (section 5 of the main plan) | per phase |
| `cron/bridge_firestore.php` | Every 15 min: new Firestore documents of moved types (old builds) → rows, newest wins | 2 |
| `cron/nightly_compare.php` | Counts per branch / day / type: MySQL vs receipts vs Firestore (while `both`) → HQ | 2 |
| `cron/backup.php` | Nightly dump, 30 days, copy off Hostinger | 1 |
| `cron/push.php` | Asks FCM to wake guardian / staff phones after their rows change | 7 |
| `rules/access.json` | Written by `tool/export_access_rules.dart` | 1 |
| `config.example.php` | Shape of the secrets file. The real `config.php` lives outside `public_html` and is in `.gitignore` | 1 |
| `tests/` | PHP tests for scope, newest wins, movements, guardian rows | 1 |

### 6.2 New in the app

| File | What it does | Phase |
|---|---|---|
| `lib/services/data_api/data_api_client.dart` | HTTPS calls, sign-in token (refreshed), PC key, gzip, 20 s limit; turns errors into the same codes the queue already understands (offline / timeout / refused) | 2 |
| `lib/services/data_api/data_route.dart` | Reads `app_config/data_route` (Firestore listener, copy in `app_settings`); `routeFor(type)` | 2 |
| `lib/services/data_api/data_route_table.dart` | Firestore path → type, table, id, branch (e.g. `branches/<b>/serials/<date>/…` → tokens). Unknown path = stays Firestore | 2 |
| `lib/services/data_api/mirror_queue.dart` | Copies for `both` mode; sends in background; never lost | 2 |
| `lib/services/data_api/change_feed.dart` | Cursors, 60 s timer, pages, scope; pauses on LAN desks | 2 |
| `lib/services/data_api/merge_registry.dart` | One merge per type (moved from the download code) | 2–7 |
| `lib/services/data_api/data_read.dart` | `/report/*`, `/record`, `/search`; short caches; failures never cached | 3 |
| `lib/services/data_api/pc_key_store.dart` | Keeps this PC's key in `%APPDATA%\GMWF\` (Windows user protection); phones use the sign-in token only | 2 |
| `lib/pages/settings/data_server_page.dart` | Admin: register this PC, see route per type, last send / fetch, waiting counts | 2 |
| `tool/export_access_rules.dart` | Writes `rules/access.json` from `PermissionService` + `BranchScope` | 1 |
| Tests in `sandbox/`: `data_route_table_test`, `mirror_queue_test`, `change_feed_test` (cursor only after Hive), `merge_registry_test` (each merge = old download result), `access_rules_export_test`, `direct_firestore_ratchet_test` | | 2 |

### 6.3 Changed files

Grouped by job. "Effect" = what users notice.

**Upload path (phase 2, used by every type later)**

| File | Change | Effect / risk |
|---|---|---|
| `services/cloud/cloud_db.dart` | Before each write / batch / transaction, ask the route table + switch; send to Firestore, both, or the API. `CloudBatch` → one `/send`. `runTransaction` on stock paths → movement send. Kill switch kept. | None while every type is `firestore`. Highest-risk file: every upload passes here. Covered by tests per path shape. |
| `services/sync_service.dart` (6,447 lines) | `_uploadPending` branches stay. Changes: (a) the SDK reads done before some writes (`_dayDocListHas`, `PatientRecordRules.cloudRestoredAt`, `_keepDecidedRequestStatus`) go through the route (API types skip them; the server does the check); (b) quota pause only for Firestore types; (c) `start()` starts `ChangeFeed` and stops per-module downloads of `hostinger` types; (d) `isCollisionCopyKey` unchanged. | Uploads of switched types no longer stop at the daily limit. |
| `realtime/server_sync_manager.dart` | Same as above for the LAN server: route per type, no 10-min delay for API types, `_downloadAllFromFirestore` / `_download*` replaced by the feed per type. **LAN messages, ACKs, outbox unchanged.** | Server PC uploads at once; HQ sees tokens within a minute. |
| `services/quota_service.dart`, `services/cloud/cloud_usage_meter.dart` | Counts per store; quota only for Firestore | Status pill honest per store. |
| `services/branch_scope.dart` | Rules unchanged. `uploadHoldReason` also runs before API sends. Export helper for the rules file. | None. |
| `services/permission_service.dart` | Unchanged rules; export helper. | None. |

**Fetching (each in its module's phase)**

| File | Download functions replaced by the feed (when the type is `hostinger`) |
|---|---|
| `services/local_storage_service.dart` | `downloadTodayTokens`, `downloadAllPatients` / `_downloadAllPatients`, `refreshPrescriptions`, `downloadInventory`, `downloadMedicineRestrictions`, `downloadDasterkhwaanTokens`, `downloadDasterkhwaanFoodLogs`, `downloadDonations`, `enrichRawDocs` cloud part. **Stays:** `downloadUsers` / `_downloadUsers` (Firestore). |
| `pages/server.dart` | `_downloadTodayTokens` |
| `services/finance_local_storage.dart` | `downloadEmployees`, `downloadAttendance`, `downloadLoans`, `downloadSalaryHistory`, `downloadSalaryLedger`, `downloadTransfers`, `downloadFinanceHolidays`, `downloadFinanceSettings`, `downloadAuditLogs`, `downloadAllFinanceData` |
| `services/finance_expenses_storage.dart` | `downloadExpenses` |
| `pages/madrassa/utils/madrassa_local_storage.dart` | `downloadStudents`, `downloadStudentsForGuardian`, `refreshGuardianStudent`, `downloadLogsForMonth`, `downloadFeePaymentsForMonth`, `downloadFeePaymentsForStudent`, `downloadHolidays`, `downloadConfig`, `downloadTeacherAttendance`, `downloadAllMadrassaData`. **Stays:** `downloadTeachers` reads accounts (Firestore). |
| `pages/school/utils/school_sync_service.dart` | the full collection pull per branch |
| `services/donations_local_storage.dart`, `services/donation_box_storage.dart` | `downloadAllDonations`, `downloadUserDonations`, `downloadDonors`, `downloadTodayDonations`, `downloadBoxes` |
| `services/biometric/biometric_sync.dart`, `biometric_engine.dart`, `zkteco_network_service.dart` | `downloadRecent`, device status reads/writes |
| `services/stock/stock_sync.dart`, `stock_cloud.dart` | stock listeners (2) and cloud transactions → movements over the API |
| `services/ramadan_welfare_service.dart` | entries download (never existed: new) + hand-over CNIC lookup → `/search` |
| `pages/dasterkhwaan/office_boy.dart` (`_downloadBranchData`), `kitchen.dart`, `stock.dart`, `widgets/cook_dialog.dart`, `widgets/stock_dialogs.dart` | direct reads / writes → queue + feed |

Effect: other PCs see changes within about a minute instead of hours. No more "only the last 7
days from the cloud" (§4j).

**Screens that read the cloud directly (move to `DataRead`)**

| File | Today | After |
|---|---|---|
| `services/home_dashboard_service.dart` | per-day cloud counts with caches | `/report/day-counts` |
| `providers/branches_providers.dart` | cloud pass per day per branch | `/report/branch-day`, `/report/performance` |
| `pages/dispensary/dispensar/medicine_ledger.dart` | cloud reads for other branches | `/report/stock-sheet` |
| `pages/users.dart` (patients, All Branches) | downloads every branch | `/search`, `/record` (users part stays Firestore) |
| `pages/dispensary/patient_detail_screen.dart`, `dispensar/patient_form.dart`, `doctor/patient_queue.dart`, `receptionist/token_screen.dart` | cloud look-ups for old visits / patients | `/record`, `/history/patient`. **Desk live paths stay LAN.** |
| `services/patient_restore.dart`, `services/deleted_records.dart` | cloud marks and lists | API restore (`restored_at`) and `deleted_at` |
| `pages/admin/data_cleanup_screen.dart`, `pages/download_screen.dart`, `fix_data.dart` | bulk cloud reads / writes | API record export; `fix_data.dart` retired (old one-off) |
| `pages/office/audit_trail_tab.dart` | cloud audit reads | feed + `/search` |
| `pages/donations/donor_portal.dart`, `donations_dashboard.dart`, `widgets/edit_donation_dialog.dart` | cloud reads / writes | feed (own donations for donors) + queue |
| `pages/madrassa/madrassa_guardian_screen.dart`, `widgets/parent_report_card.dart` | phone reads Firestore; direct cloud copy | feed (own children); queue only |
| `pages/madrassa/dialogs/enrollment_dialog.dart`, `views/madrassa_config_view.dart`, `views/daily_log_view.dart`, `utils/madrassa_csv_service.dart` | direct reads / writes | queue + feed |
| `services/camp_session_service.dart`, `services/serials_service.dart`, `services/prescription_template_service.dart`, `services/stock_floor.dart` | direct reads / writes | queue + feed (camp sessions are branch data) |

**Status and admin screens**

| File | Change |
|---|---|
| `widgets/sync_status_indicator.dart`, `widgets/desk_connection_pill.dart`, `services/desk_link_status.dart` | Line "Data server" (waiting n / reachable / last fetch) beside "Firestore" |
| `widgets/sync_state_chip.dart` | "Uploaded" means confirmed by the main store of that type |
| `pages/admin/queue_doctor` screens | Show the mirror queue too |
| `tools/firestore_structure_sanitizer.dart` | Skips moved types from phase 2 |

### 6.4 Files that do NOT change (on purpose)

- **LAN:** everything in `lib/realtime/` except `server_sync_manager.dart` (router, manager,
  outbox, connection manager, `lan_branch_gate`, `school_lan_share`). Message format, events,
  ACKs, catch-up and order stay as they are (§4l).
- **Sign-in and accounts:** `auth_service.dart`, `offline_auth_service.dart`, `login_page.dart`,
  `home_router.dart`, `user_detail_screen.dart`, `settings_page.dart`,
  `access_revoked_screen.dart`, `device_info_service.dart`, `pre_login_security_service.dart`,
  `user_language_service.dart`.
- **Settings and live things:** `branch_desk_settings.dart`, `branch_records.dart`,
  `branches_management.dart`, `branch_profile_dialog.dart`, `branch_facility_editor.dart`,
  `branches_register.dart`, `proforma_branch_access.dart`, `branch_operations_fund.dart`,
  `request.dart`, `request_cloud_feed.dart`, `server_request_decision_listener.dart`,
  `notification_bell_popover.dart`, `notification_screen.dart`,
  `cloud_messaging_service.dart`, `auto_update_service.dart`, `lan_firestore_gate.dart`.
- **Desk screens** (doctor, dispenser, receptionist, hybrid) except the old-history look-ups
  listed above.
- **Installers:** no secrets are added. The API address is a setting, not a key.
- **Firestore security rules:** unchanged until phase 8. After every PC is updated, the rules
  refuse new writes to moved collections (old copies stay readable).

---

## 7. How it affects each group

| Group | During `both` | After `hostinger` |
|---|---|---|
| Receptionist, doctor, dispenser | Nothing changes | Nothing changes (LAN) |
| LAN server PC | Same uploads + a background copy | Uploads at once, never paused; less work at the daily limit |
| Office / HR | Nothing | Two PCs see the same attendance and payroll within a minute; old unsent days go up at once |
| HQ | Nothing (reports still from Firestore) | Dashboards and branch records come ready from the server; figures no longer "late" or "too low" |
| Madrassa teachers | Nothing | Day entries reach other PCs and parents within a minute, even after Firestore's daily limit |
| Guardians (phone) | Need the new phone app first (phase 7) | Get only their child; faster, less data |
| Donations, Dasterkhwaan, Ramadan | Nothing | Other PCs see entries; Ramadan duplicate check works across PCs |
| PCs on an old build | Keep working (bridge copies their Firestore writes in) | Must update before phase 8 closes Firestore writes |
| Admins | New page: Data server; register each PC once | phpMyAdmin view only |

**Biggest risks and how they are covered:**
- `cloud_db.dart` routing a path wrong → route table tests per path shape; `both` week with
  nightly compare.
- A merge rule changed while moving it → `merge_registry_test` compares new merge vs old
  download on the same input.
- Hostinger shared-hosting limits → `/health` watches; fetch interval can go to 2 min; move to
  a VPS without app changes.
- Old builds → bridge cron + versions on `/health`.

---

## 8. Order of work (gate before each step)

1. **API core + export tool + tests** (6.1 phase 1). Gate: scope tests pass; a backup restores.
2. **App foundations** (6.2 + `cloud_db.dart` / `sync_service.dart` / `server_sync_manager.dart`
   routing), every type still `firestore`. Gate: build check, all LAN tests
   (`sandbox/lan_*_test.dart`, `outbox_rebuild_test`, `stock_lan_fixes_test`), the new tests, one
   clinic day watched on a pilot branch.
3. Then one type at a time as in the main plan's phases 3–8. Each type has its own pull request
   on the version branch, its own `both` week and its own flip.

## 9. Decisions still needed (on top of the main plan's section 15)

1. `global accounts` role: summaries of all branches only (suggested), or every row?
2. Combined desk roles with **no** LAN link (a lone PC): may they send their own records to the
   API like a server (suggested yes, as they upload to Firestore today)?
3. May `fix_data.dart` (old one-off repair) be retired?
4. phpMyAdmin access: which named people?

## Progress

- 2026-12-11: written from a scan of the code (upload switch, cloud files, downloads, roles).
  Nothing built.
