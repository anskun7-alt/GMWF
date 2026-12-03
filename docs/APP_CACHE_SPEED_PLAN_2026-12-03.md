# App-wide speed pass with caching — plan (2026-12-03)

User: "in the madrassa we have caching in a few places but it should be in the whole app".
Rule for every item: a cache is cleared on the exact box changes that affect it, so a screen
never shows old data. No sync / LAN behaviour changes (CLAUDE.md §4l). Madrassa untouched.

## 1. What the measurements say (dev PC, `gmwf_perf.log`, 2026-12-03 07:00–17:30)

- 654 freezes of the UI thread, ~783 s blocked in ~10 h (debug build, so roughly 3–5× worse
  than release). Worst hours: 07:00 (225 s), 14:00 (124 s, one of 13.8 s), 10:00 (160 s).
- `StallProfile`: 66 profiles, almost all "on top" in the Flutter engine (layout / paint /
  frame work in `flutter_windows.dll`), "In app code" is empty in every one. So no single Dart
  function dominates: the cost is **too many rebuilds of big widget trees**, each re-reading
  data. That is what caches fix: the rebuild becomes cheap, and fewer things change.
- Steps logged just before freezes (most common): `open box local_employee_attendance` (243 —
  only the last label before unlabelled work; that box is 0.5 MB), `lan in: stock_snapshot`
  (99), dialog / sheet close (81), `receptionist list/summary build (3022 entries)` (40+),
  `sync: downloadUsers` (36), `HomeRouter.build` (25), `lan in: dispense_completed / save_entry
  / save_prescription` (45).
- Also seen: webp decoding in Dart (`VP8…`, image package) and a colour scheme built from a
  seed (`HctSolver`) inside a freeze window — rare (1–2 profiles each).
- Biggest stores on this PC: tokens 52.7 MB, prescriptions 35.7 MB, `branch_data_cache` 20 MB,
  madrassa students 19.1 MB (photos), sync queue 12 MB, users 8.9 MB.

## 2. Hot spots and what to cache

| # | Where | Today | Cache / fix | Cleared when | Expected gain |
|---|---|---|---|---|---|
| 1 | Desk queues: receptionist list + shift counts (`receptionist_screen.dart` `_getFilteredTodayTokens`, `_getSessionCounts`), doctor queue (`patient_queue.dart` `_getSortedQueue`), dispenser list (`patient_list.dart` `_getSortedQueue`) | Copy and filter the WHOLE token history of the branch on every rebuild after each LAN message (3,000 on this PC, 60,000 on a server) | Read only yesterday / today / tomorrow through the existing day index (`getLocalEntries(onlyDateKeys:)`, same as the server since §4k); exact date check unchanged. One shared helper for the day set. | Already: the entries box watch clears the index on any token write | Per rebuild ~43 ms → ~4 ms at 60k tokens; 3 screens × several rebuilds per LAN message |
| 2 | Dasterkhwaan: `office_boy.dart`, `kitchen.dart`, `food_token_upload_strip.dart` | Loop over every food token ever saved on each rebuild / tick | Day → tokens index for the food-token box (memo keyed by box generation) | Any put / delete in the food-token box (box watch) | Whole-history scans → today's tokens only |
| 3 | Home dashboard aux counts (`home_snapshot_widgets.dart` `_computeLocalDashboardAuxCounts`) | Scans attendance + users + school logs every 10 s (time-only cache, can be stale up to 10 s) | Memo per branch, cleared on change of `local_employee_attendance`, users, school logs boxes (not a timer) | Those boxes change, or the day changes | One scan per real change, no stale window |
| 4 | Home shell search (`home_*` shell) | Each keystroke rebuilds the hosted module | Keep the search field's state in its own `ValueNotifier` so only the results list rebuilds | n/a (no data cache) | No module rebuild per keystroke |
| 5 | `notification_screen.dart` | FutureBuilder future created in `build()` (re-reads on every rebuild) | Create the future once in `initState`, refresh on box change | Notifications box change | Fewer reads; **file has another session's uncommitted work — later** |
| 6 | `LocalStorageService.putBranchDayCache` | Scans every key of the 20 MB `branch_data_cache` per save (30–100 ms) | Prefix → keys index | Put / delete in that box | ~100 ms → <1 ms per save; **file has other uncommitted work — later** |
| 7 | Image decode (`ImageUploadService.processBytesToBase64`, Dart image package) | Runs on the UI thread when a photo is picked | Run in `compute()` | n/a | No freeze when attaching a photo |
| 8 | `lan in: stock_snapshot` (99 freezes after it) | Unlabelled | **Measure only** (add step labels inside the handler); no LAN change without a measured cause | — | Names the next fix |

Already cached (patterns to reuse): `ThemeCache` (theme), `PhotoThumbCache` (96 px photos),
`BranchRecordsDayIndex` (day → records), `StockReader.reservedByMedicine`,
`DebouncedBoxListenable.shared`, madrassa `_watchMonthLogs`, `getLocalEntries` index.

## 3. Order of work

1 → 2 → 3 → 4 → 7, each with a test in `sandbox/` that (a) gives the same rows as before on
mixed old / new record shapes and (b) shows the time saved. 5, 6 wait until the other
sessions' work in those files is committed. 8 is measuring only.

## Progress
User (2026-12-03): do the desk queues first, then stop and report.
- [x] 1 Desk queues — done 2026-12-03. `lib/services/today_tokens_cache.dart`
  (`TodayTokensCache.forBranch`): the branch's tokens dated within ±2 days of today (or with no
  date), by the same `CampSessionService.tokenDateKey` rule the screens use — a superset, so each
  screen's own exact "today" check (unchanged) gives the same rows. One shared, read-only list,
  rebuilt when the tokens box changes (`entriesGeneration` + size), the day changes, or after 3 s.
  Used by receptionist `_getFilteredTodayTokens` + `_getSessionCounts`, doctor
  `patient_queue._getSortedQueue`, `DispenseQueue.compute` (dispenser + Hybrid pharmacy tab).
  Not changed: `patient_list` memo, `doctor_screen` next-patient pick, `token_screen`,
  Hybrid ready count (not per rebuild). Bench (`sandbox/today_tokens_cache_test.dart`, debug
  test run, 120 tokens today): one desk rebuild 110 ms → 8 ms at 5k tokens, 391 → 8 ms at 20k,
  1,216 → 18 ms at 60k; the one shared rebuild after a token write costs 9 / 38 / 87 ms.
  Only possible difference: a legacy token whose number has no date, stored twice with
  different days — the dispenser list now shows the near-today copy instead of possibly hiding it.
  Not seen in the running app yet.
User (2026-12-03, later): continue with the rest.
- [—] 2 Dasterkhwaan — measured, NOT changed: a full year of food tokens (91k) costs ~10 ms per
  scan (5k: 2 ms). Not a hot spot; an index would add risk for little gain.
- [—] 3 Dashboard aux counts — NOT changed: the "online users" figure depends on the clock
  (last 15 min), so a box-change-only cache would go stale; the 10 s refresh is right there,
  and it runs per dashboard load, not per frame.
- [—] 4 Home search — already fixed earlier (`home_shell.dart` keeps the hosted module widget
  while the shell rebuilds for typing). Nothing to do.
- [x] 7 Photo pick — `ImageUploadService.processBytesToBase64Async` runs the shrink + JPEG in
  `compute()` (falls back to the direct call), used by `pickAndProcessImage` and
  `pickDocumentFile`. Same bytes as before. 3000×2000 photo: screen blocked 661 ms → 12 ms
  (`sandbox/image_compress_isolate_test.dart`). The sync `processBytesToBase64` callers in
  school / madrassa storage are unchanged (madrassa off-limits; school ones are sync save paths).
User (2026-12-03, later): "fix what is found as well, continue with the remaining".
- [x] 8 `lan in: stock_snapshot` — found: `StockLedger.applySnapshot` rewrote EVERY batch twice
  (details put + `_recompute` put with a fresh local `updatedAt`) even when nothing changed,
  and each write woke every stock screen. Now `saveDetails` / `applyBase` skip the write when
  the record is unchanged (`_sameRecord`, ignoring the local-only `updatedAt`, which a
  snapshot carries from the server), and `_recompute` skips it when the figure is the same.
  Change events (`StockLedger.changes`, which the LAN server uses to re-send bases) still go
  out exactly as before, so LAN traffic is unchanged; figures unchanged. Repeat snapshot of
  300 batches: ~600 writes → 0 (`sandbox/stock_snapshot_noop_test.dart`, 2). Other stock tests
  unchanged (`stock_ledger_test` keeps its 2 old failures).
- [—] 5 `notification_screen` — already fixed by another session (future opened once).
- [—] 6 `putBranchDayCache` — not a hot spot: the box holds ~115 keys, so the eviction scan is
  microseconds; the cost is the save of the large day list itself. Left alone.
