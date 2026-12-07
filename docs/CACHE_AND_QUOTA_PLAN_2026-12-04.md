# Caching, resources and Firestore quota: plan, round 2 (2026-12-04)

User: "make a plan for caching … use resources efficiently, no hanging / freezes … and
optimize the Firestore quota usage as well."
Round 1 (desk queues, photo shrink, stock snapshot): `APP_CACHE_SPEED_PLAN_2026-12-03.md`.

## 0. Rules for every item
1. **Measure first, then fix.** Each item starts with a number (perf log, bench in `sandbox/`,
   or a write/read counter) and ends with the same number after.
2. **A cache is cleared by the exact data change that affects it**, never only by a timer.
   A screen never shows old data.
3. **Never write a record that has not changed.** Every local write wakes the screens watching
   that box; every cloud write uses quota.
4. **Heavy work never runs on the UI thread** for more than ~16 ms at a time: split it into
   small pieces (yield between them) or run it in `compute()`.
5. **No change to what is synced, in which order, or who uploads** (CLAUDE.md §4l). Fewer or
   smaller writes are fine; different meaning is not.
6. **Memory has a limit:** every cache has a size cap (e.g. days kept, entries kept) and
   is dropped when its screen is closed, unless it is shared by several screens.
7. **Madrassa:** only with the user's OK (items marked 🔒).

## 1. Measure (before any code) — step A
- A1. Server PC: run the current build 30 min on a clinic day, collect `gmwf_perf.log`
  and `gmwf_sync.log`. The step labels added on 2026-12-02 name the blocking server job.
- A2. **Quota meter** (new, small): count every cloud read / write per kind per day on each PC
  (`CloudUsageMeter`, kept in `app_flags`, written to `gmwf_sync.log` hourly). Today we only
  know the quota runs out, not WHO uses it. This decides the order of section 3.
- A3. Firebase console › Usage: reads / writes / deletes per day for the last 30 days
  (user reads this; I can't open it).

## 2. Local caching and freezes, per module

| # | Module | Today (known or suspected) | Plan | Measure |
|---|---|---|---|---|
| L1 | Dispensary server | Catch-up every 5 s rebuilds today's list; `_downloadTodayTokens` scans twice; 15-min sweep and `purgeClientDispensaryQueue` scan the whole history | Shared `TodayTokensCache` on the server too; one scan; sweep in small pieces with yields | A1 log, `server_entries_scan_bench` |
| L2 | Dispensary | Missing doctor names looked up in the cloud on every LAN message | Name cache per doctor id (local users box first, cloud once per id per day, remember "not found") | quota meter |
| L3 | Office | Payroll board, attendance summaries, finance totals recalculated per employee on every rebuild (not yet measured) | Per employee + month result cache, cleared when that employee's attendance / payouts / loans for that month change | new bench at 200 employees × 12 months |
| L4 | Office | `open box local_employee_attendance` before 243 freezes | Open the box once at start; month index (employee+month → days) | perf log |
| L5 | School | Lists filter a whole collection on each rebuild | Index inside `SchoolStore` by branch → class → date, kept current on each write | bench at 2,000 students × 1 year of daily logs |
| L6 | 🔒 Madrassa | `streamLogsForMonthCached` re-reads + deep-compares the whole month on every log change (the guardian freeze) | Listen only to this month's keys, re-read once per burst (as already done in the parent report card) | bench |
| L7 | All | `users` box (8.9 MB) read whole on many screens | Shared users index by id / branch / role | perf log |
| L8 | All | Large boxes: tokens 53 MB, prescriptions 36 MB, sync queue 12 MB | Archive older than N months into separate boxes read only by history/reports (no data deleted); prune sync-queue items already uploaded | box open time, RAM |

## 3. Firestore quota

Free daily limit ≈ 20,000 writes / 50,000 reads. It runs out most days (Nov 21, 22, 27, 30,
Dec 1, Dec 2: 11,440 writes on the server alone).

| # | Where | Plan | Expected |
|---|---|---|---|
| Q1 | Login: `device_info_service.recordUserSession` (~10–15 writes per login) | One write per login (merge into one document); skip if same device + same day | −10 per login |
| Q2 | Biometric device status (1 write / device / 15 min = 96 per device per day) | Write only when the status CHANGES, plus one heartbeat per day | ~−90 per device |
| Q3 | Stock cloud transactions | Group movements of one batch into one transaction per upload pass (ids still checked, §4d) | depends on A2 |
| Q4 | Uploads of unchanged records (users, employees, patients re-pushed) | Before upload compare with the last uploaded copy (hash) and skip if equal | depends on A2 |
| Q5 | Dashboards: cloud day counts | Keep the existing caches; one shared counter document per branch per day updated with the token upload instead of counting many documents | fewer reads |
| Q6 | Listeners with no limits that re-download | Query only "changed since last sync" (`lastModified >`) everywhere a full download is done daily (users already partly) | fewer reads |
| Q7 | Batching | Send queued writes as batch commits (up to 500 per request): saves time and requests, but **each document still counts as one write**, so batching alone does not save quota | speed only |
| Q8 | Long term (user decision) | Paid Blaze plan (cheap at this volume: ~$0.18 per 100k writes) **or** keep free and do Q1–Q6 | — |

## 4. Order
1. A1 + A2 (measure; ~1 short session).
2. Q1, Q2 (small, certain savings), then Q4 / Q3 by what A2 shows.
3. L1, L2 (server freezes + quota).
4. L4, L3 (Office), L7.
5. L5 (School).
6. L8 (archive) — needs a user decision on the cut-off months.
7. 🔒 L6 only if the user allows.
Each step: tests in `sandbox/`, LAN tests from §4l pass, nothing committed without the user.

## 5. Questions for the user
- Allow L6 (madrassa month reader)?
- Archive cut-off for old tokens / prescriptions (e.g. older than 6 months)?
- Stay on the free quota, or consider the paid plan (Q8)?

## User decisions (2026-12-04)
- Stay on the FREE plan for now; paid plan only when needed / more branches.
- Fix ALL caching issues, madrassa included (L6 allowed: caching only, no fee / data logic).
- Archive cut-off: 6 months (user: "6 months is fine, even 3"). Archive = move, never delete.

## Progress
- [ ] A1 server log (needs the server PC's gmwf_perf.log / gmwf_sync.log)
- [x] A2 `lib/services/cloud/cloud_usage_meter.dart`: every write through CloudDb counted per
  kind (ids removed), today's totals in `app_flags` → `cloud_usage_<date>` (14 days), and a
  `[CloudUsage] … total n | branches/*/entries n | …` line in gmwf_sync.log hourly. Direct SDK
  writes (`FirebaseFirestore.instance…set`) are NOT counted yet.
- [x] Q1 login session: once per user + device + app version + day, kept across restarts
  (`app_flags` → `session_recorded_<uid>`); `user_sessions` no longer written there (its reader
  uses `users/<uid>.lastDeviceInfo` first); `devices.<key>` was written as a literal dotted field
  → now a nested map. Per login ~4 ops → 0 after the first of the day.
- [x] Q2 biometric status: already "on change, else hourly" (found done). Note: HQ's Online
  window is 15 min, so an unchanged device may look stale on HQ between hourly writes.
- [x] Branch records "All branches": the cloud branch list was read once per day shown on every
  refresh → kept 6 h (`_cloudBranchIds`).
- [—] L2 doctor-name lookups: no longer in `branches_providers.dart` (removed earlier).
- [x] Desk screens (user asked: receptionist, Hybrid, dispenser):
  - Token screen `_getPatientTodayToken` / `_tokenExistsToday` read the WHOLE token history, up
    to 4× per patient check while building the issue buttons → `TodayTokensCache.forBranch`
    (same rows as `getLocalEntries(branchId)` near today; exact today check unchanged).
  - Hybrid "ready to dispense" count (after every token-box change) → `onlyDateKeys:
    TodayTokensCache.nearDays` (same camp filter, exact today check unchanged).
  - Hybrid branch name: no cloud read when this PC already knows the name; 6 s limit otherwise.
  - Checked and left: dispenser prescription cloud fallbacks (only when missing locally and
    online), patient list / doctor manual cloud pulls (30 s throttle; doctor auto-pull only
    with an empty queue every 15 min), restock listeners (pending only), receptionist branch
    read (only when not cached).
- [x] L6 Madrassa `streamLogsForMonthCached`: reacts only to this month's keys
  (`isMonthLogKey`) and reads once per burst (300 ms); was a full month re-read + deep compare
  on every change anywhere in the logs box. Same rows.
- [x] L3/L4 Office `lib/services/attendance_day_index.dart`: date / month → attendance KEYS (box
  order), rebuilt after any box change; values read live. Used by `getAttendanceForDate` (was
  employees × ALL records per refresh) and `getPayrollAttendanceSummary` (was all records per
  employee per month). Exact date checks unchanged. Test `sandbox/attendance_day_index_test.dart`.
- [x] L5 School `SchoolStore`: key index (id → keys) per collection + branch for `get` / `all`
  (`get` walked every key per record); values always read live because services write boxes
  directly and Hive's change events arrive later; "all" lookups keep the old walk;
  `watchAll` emits once per burst (250 ms). All School tests pass.
- [x] A1 server logs (Desktop copies, 2026-12-03 14:42 → 12-04 11:19): 472 freezes, ~2,400 s
  blocked, longest 75 s. All during bursts of desk re-sends (save_entry / save_prescription /
  dispense_completed triples, ~2,600 each). Cause: per prescription / dispense the server walked
  the WHOLE entries box by `entryUid`, and again by serial when the direct key missed (8 places
  in `server.dart`). A frozen server sends no ACKs → desk outboxes re-send every sweep → bigger
  burst (loop). Fixed: `entryKeyForUid` + `entryKeysForSerialInKeyOrder` (realtime_router.dart,
  index kept by box events, hit checked on the current value, sorted = same key as the walk).
  Test `sandbox/server_entry_lookup_index_test.dart`; all `lan_*` tests pass. Next: update the
  server PC and read its gmwf_perf.log again.
- [ ] L8 archive: needs ~92 history readers in ~30 files to read the archive too → own task.
- Lesson: never cache Hive VALUES behind box.watch alone — cache keys, read values live.
- Tests: `sandbox/cloud_usage_meter_test.dart` (3); 149 school / madrassa / attendance tests pass. Not seen in the running app; not committed.
- Next: Q4 (skip unchanged uploads — CloudDb already fingerprints single writes; extend to
  batches), L1 server jobs (after A1), L3/L4 Office, L5 School, L6 madrassa, L7 users, L8 archive.
- [x] Q3/Q4 round (2026-12-05). Evidence: on 12-05 the quota was gone ~50 min after the 13:00
  reset while this PC wrote 126; the server log (12-02 / 12-03) shows 2,386 items → 7,982
  writes and 1,600 → 5,954 (~3.4 writes per item: a token upload writes serials + dispensary
  + prescriptions + patient). Changes:
  - CloudDb: batches are now fingerprinted per write (they never were; e.g. every token
    upload re-wrote the same patient stub). A document written twice in one batch, deletes
    (now also single deletes), increments / array changes and transactions are always sent.
    Comparison is order-free (sorted keys / mask) and ignores only the VALUE of upload / LAN
    stamps (`cloudSyncedAt`, `lastSyncedAt`, `lanPushedAt`, …): a LAN re-send of an unchanged
    token no longer re-writes its 3–4 documents.
  - SyncService: LAN server token items (`lastChangeAt`) wait until the visit settled
    (dispensed, or 10 min unchanged, max 45 min) — the old server uploader's rule, lost when
    SyncService took over; a forced sync sends at once. Queue revision now also reads
    `lastChangeAt` (a change merged in during an upload was lost on the server).
  - StockCloud: transactions counted in the meter; details / deleted marks go through CloudDb
    (counted, unchanged ones skipped). Biometric status: unchanged every 3 h (was hourly).
  - `CloudUsageMeter.todayUsage()` / `.shortLine()`: today's writes + skipped by kind.
  Tests: `sandbox/cloud_quota_skip_rules_test.dart` (19). Not seen on the server PC yet.
