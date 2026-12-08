# Loading, messages and same-look plan (2026-12-07)

Goal (user, 2026-12-07): improve the whole app from the user's side — loading screens, messages,
dialogs, long lists, silent errors — so the app never looks stuck and every screen looks alike.

**Working version for Claude:** `gmwf/CLAUDE_UX_PLAN.md` (rules, shared kit, steps, checks, Progress). Keep both in step; the Claude file's Progress is the one to update.

This plan is **look and feedback only**. It never changes what is saved, synced, sent over the LAN
or uploaded. Anything that needs a logic change goes to `REMAINING_WORK_PLAN_2026-12-05.md`
(Phase 4 / 5) instead. Security (Phase 3 of that plan: plain passwords, sign-in back doors) is
separate, paused by the user, and still the biggest real risk.

---

## What changed since the first draft (re-checked 2026-12-07 afternoon)
- **Three new commits on `1.6.7`** (02aae3a, 6c8c27c, e6391bb) and **~54 files with uncommitted
  work from the other session** ("Remaining work and issues", busy): stock batches (merge, no-expiry
  tools), expiry stored as a MONTH only, branch records under one key, the history archive read
  from disk through an index, requests, login / register, payroll / loans, server sync.
  **Rule for this plan: never edit a file that has someone else's uncommitted changes.** Phases B
  and C wait for those files to be committed (list under "Files on hold" below).
- **More shared pieces now exist** — Phase A must build on them, not make new ones:
  `GmwfLoading` (message + "still working" line after 10 s), `GmwfLoadingView` (full-page start
  screen with Lottie, 3 users), `AppSkeleton` / `AppSkeletonBox`, `GmwfDialog` / `confirmGmwf` /
  `GmwfPrimaryButton`, `GmwfEmptyState`, `GmwfMenuButton`, `GmwfSelect`, `gmwf_pickers.dart`
  (now with a month picker), `GmwfStatTile` / `GmwfStatTileRow`, `StockKpiTile`,
  `gmwf_bar_charts.dart`, `ConnectionNotice`, `DeskLinkStatus`, `FileSavedDialog`.
- **New stock dialogs already follow the rule:** `batch_tools_dialogs.dart` and
  `expiry_month_picker.dart` use the shared dialog, dropdown and month picker. That is the
  pattern every other screen should follow.
- **Expiry is a month (user, 2026-12-07):** every expiry field uses `showExpiryMonthPicker` and is
  shown as month + year. No day picker, no typed expiry in new screens.
- **History may now come from disk:** archived visits are read through
  `DispensaryArchive` / `HistoryBoxReader` (async, `historyGetAsync`, `archivedEntriesWhere`).
  Patient history, visit detail and old-day reports can take longer the first time, so they need a
  real loading state ("Loading older visits…") — added to Phase B.
- **Staff guides exist** (`docs/guides_1.6.7/`, doctor + staff, English + Urdu, md + pdf). When a
  screen's words or buttons change, the guide must change with it (Phase J).
- **Toasts guess their kind from the bar's colour** (`AppToast._kindFromColor`): a red bar becomes
  an error, a green one success. Phase A replaces that guess with an explicit kind.
- 1.6.7 is still not installed on the server PC; the LAN re-send freeze fix (`lan_old_token_rules`)
  is not yet seen on real PCs. UX work ships in 1.6.8, after the 1.6.7 checks.

---

## Baseline (recounted 2026-12-07 afternoon in `lib/`, 510 Dart files)

| Pattern | Now | Shared version to use | Used in |
|---|---|---|---|
| Bare `CircularProgressIndicator` (screen / panel loaders) | 213 in 119 files | `GmwfLoading` / `.inline` | 9 files (20 uses) |
| Placeholder rows while a list loads | — | `AppSkeleton` | 2 files |
| `FutureBuilder` whose future is made in `build()` | 21 in 16 files | load once in `initState` | — |
| `showDialog` / `AlertDialog` | 332 / 114 | `GmwfDialog`, `confirmGmwf` | 6 files |
| Raw `DropdownButton(FormField)` | 144 in 74 files | `GmwfSelect` | 5 files |
| "No …" plain text for empty lists | 79 in 50 files | `GmwfEmptyState` | 9 files |
| Bare ⋮ menus | — | `GmwfMenuButton` | 4 files |
| Empty `catch (_) {}` | 1,031 in 174 files | `logQuiet` (A4) | — |
| Non-lazy `ListView(` | 37 in 31 files | `ListView.builder` / paging | — |
| `RefreshIndicator` (pull to refresh) | 15 in 10 files | — | — |
| Raw `Icons.*` | 3,213 in 158 files | `GIcons` | — |
| `SoftPalette` | 1,023 in 20 files (mostly theme files + madrassa daily log) | theme tokens | — |
| Toasts | 429 `AppToast.showSnackBar` + 25 `AppToast.show`, 1 raw | `GmwfNotify` (A3) | — |

---

## Rules for every phase
1. Look and feedback only. No change to Hive writes, queue items, LAN events, uploads or ids.
2. **Never touch a file with another session's uncommitted changes.** Check `git status` first.
3. One screen (or one small group) per commit, on the version branch (`1.6.7` now; `1.6.8` once
   the version is bumped).
4. Before a commit: `flutter analyze` on the changed files, the screen's own tests, the LAN gate set
   (`sandbox/lan_*_test.dart`, `outbox_rebuild`, `stock_lan_fixes`) for desk screens, the
   ratchet test (A5), and the `flutter build bundle` check (CLAUDE.md §5).
5. See it in a preview (`gmwf-app`, `school-preview`, `madrassa-daily-log-preview`, …) where one
   exists; say plainly when a screen was not seen.
6. Madrassa is open, but anything touching fee / payment / data rules is explained first.
7. Keep small spinners INSIDE buttons (`GmwfPrimaryButton(busy:)`); this is about screen loaders.
8. Expiry fields: month picker only. Dates: `gmwf_pickers.dart`, shown dd-mm-yyyy.
9. Progress goes in the Progress section below and in one line in CLAUDE.md.

---

## Phase A: the building blocks (one commit, no screen changed yet)
Only new files under `lib/widgets/` / `lib/utils/` + tests, so it cannot clash with the other session.
- **A1. `GmwfAsyncView`** (`lib/widgets/gmwf_async_view.dart`): the four states of a screen or
  panel, made from what exists — loading = `GmwfLoading` (or A2 rows), error = short reason +
  **Try again** + "details saved in the log", empty = `GmwfEmptyState`, data. It takes a future /
  value the screen made ONCE (never in `build()`) and a `reload` callback.
- **A2. `GmwfTableSkeleton` / `GmwfTileSkeleton`** on `AppSkeleton`: grey rows shaped like an ERP
  table row and like `GmwfStatTile`, so dashboards show tile outlines instead of a spinner.
  Respects reduce-motion.
- **A3. `GmwfNotify`** (on `AppToast.show`, explicit kind — never guessed from colour):
  `saved(what, uploaded:)` → "Patient saved on this PC — will upload when online" / "… saved and
  uploaded"; `failed(what, why:, next:)`; `done`, `info`, `warn`. Shape everywhere: what happened →
  where it is now → what to do next. Plain words, as in the staff guides.
- **A4. `logQuiet(e, st, where)`** in `lib/utils/quiet_log.dart` (next to `vprint`): one line to
  the log, rate-limited, never throws, never a console write per LAN message (§4k).
- **A5. Ratchet test** `sandbox/ui_consistency_ratchet_test.dart`: counts the baseline patterns
  and FAILS if any count goes UP. Numbers are lowered as phases land, so new code can only use the
  shared pieces.
- **A6. Loader choice written down:** `GmwfLoadingView` = full-page app start only;
  `GmwfLoading` = screens and panels; A2 = lists, tables, dashboards; spinner = inside buttons.
- Tests for A1–A4.

## Phase B: desk screens (staff feel "stuck" here most)
- **Free now:** reception `token_screen`, `receptionist_screen`; doctor `doctor_right_panel`;
  dispenser `patient_form`.
- **On hold (other session's work):** `inventory`, `inventory_update`, `add_medicine_page`,
  `patient_queue`, `patient_history`, `patient_detail_screen`, `stock_check_report`.
- Steps per screen: loads started once (inventory 3, receptionist 2, patient_queue 1 made in
  `build()`); spinners → `GmwfLoading` saying what loads; queues / tables → skeleton rows; toasts →
  `GmwfNotify`; empty queue / no result → `GmwfEmptyState`; empty catches → `logQuiet`.
- **Patient history and visit detail:** "Loading older visits…" while archived visits are read
  from disk; recent visits show first, older ones join below when ready.
- **Risk:** desk screens sit on the LAN path. Gate: LAN tests + one clinic day on a pilot branch.

## Phase C: Office, Home, Users, Donations, Branches
- **Free now:** `users.dart` (70 toasts), `home_dashboard` / `home_snapshot_widgets`,
  `finance_page`, `donation_boxes_screen`, `donations_dashboard`, `employee_management_tab`.
- **On hold:** `user_detail_screen`, `request.dart`, `payroll_tab`, `loans_tab`, `branches.dart`,
  `branches_register`, `branches_management`, `download_screen`, `data_cleanup_screen`,
  `donations_shared`, `global_modular_dashboard`, `dashboard_widgets`, `login_page`, `register`.
- Same steps as Phase B. Dashboards: tile skeletons, then numbers; on refresh the old numbers stay
  with a small "updating…" instead of a blank.

## Phase D: phone screens (madrassa teachers, guardians, office boy, supervisor)
All free now: `madrassa_guardian_screen`, `parent_report_card`, `daily_log_view`, office boy,
kitchen.
- Same steps as Phase B, plus: pull-to-refresh on every list (10 screens have it), the
  "Last updated · Pull down to refresh" bar wherever cloud data is shown (guardian has it), touch
  targets ≥ 44 px, no hover-only controls.
- `daily_log_view` `SoftPalette` (276) → tokens (look only; madrassa open).

## Phase E: dialogs and dropdowns sweep
File by file, worst first, free files only: `showDialog` + `AlertDialog` → `GmwfDialog` /
`confirmGmwf`; raw dropdowns → `GmwfSelect`; bare ⋮ → `GmwfMenuButton`. Same fields and results;
only the shell changes. Ratchet numbers go down with each file.

## Phase F: long lists
The 37 non-lazy `ListView(`s and `SingleChildScrollView` + `Column` + `for` over data: lists that
can grow past ~50 rows become `ListView.builder` or an ERP table with paging (50 / 100 / 200).
Short fixed lists stay. Check one big list with real-size data.

## Phase G: upload state on each record
Shared `SyncStateChip`: "On this PC · waiting to upload" / "Uploaded" / "Waiting for the daily
limit (after 13:00)", read only from the fields that exist (`pendingSync`, `syncStatus`,
`cloudSyncedAt`, the quota pause). Token history, stock batches, payroll payouts, donations, users.
The madrassa daily log's own line moves onto the chip.

## Phase H: admin health page (needs the user's yes on what to show)
Settings › System health (Admin / HQ only): upload backlog per kind (`CloudUsageMeter`, sync
activity), daily-limit pause and reset time, LAN server link (`DeskLinkStatus`), LAN outbox size,
last freezes (gmwf_perf.log), last crashes (gmwf_crash.log), "Copy report". Read only. Saves
reading `%APPDATA%` files on each PC — the server PC's logs are still awaited for 1.6.7.

## Phase I: empty catches in services
After the screens and after the other session has committed: `local_storage_service`,
`sync_service`, `server.dart`, `realtime_manager`. Each becomes `logQuiet` — same behaviour, just
no longer silent. LAN files: rate-limited logging only.

## Phase J: staff guides follow the screens
Each phase that changes words, buttons or messages on a screen covered by
`docs/guides_1.6.7/` updates the guide (English and Urdu, then the PDF) in the same commit, or
lists what is out of date in Progress.

## Later / needs a decision
- **Urdu interface:** no translation files; Urdu is added per screen. Decide whether staff
  screens should be fully Urdu before building anything.
- **Raw `Icons.*` → `GIcons`** (3,213): only as screens are touched. The wheat icon is now in the
  tokens, so `g_icons` can be regenerated to add camera / folder / PDF.
- **Splitting very big files** (`local_storage_service` 14k lines, `inventory` 8k,
  `parent_report_card` 7.9k, `server.dart` 7.4k): only along the way.

---

## Order (rough)
| Phase | What | Can start | Release |
|---|---|---|---|
| A | building blocks + ratchet test | now (new files only) | 1.6.8 |
| D | phone screens | now | 1.6.8 |
| B | desk screens — free ones first | now (4 files); rest after commit | 1.6.8, pilot day |
| C | office / home / users / donations | free ones now; rest after commit | 1.6.8 |
| F, G | long lists, upload chip | after B / C | 1.6.9 |
| E | dialogs + dropdowns | spread out, free files | 1.6.9 → 1.7.0 |
| H | health page | after the user's yes | 1.7.0 |
| I | service catches | after the other session commits | 1.7.0 |
| J | guides | with every phase | — |

## Progress
- 2026-12-07 evening: Claude task file `CLAUDE_UX_PLAN.md` written; recount (520 files): spinners 216, showDialog 335, AlertDialog 110, raw dropdowns 144, empty catches 1,036. The files on hold changed again (token_screen, doctor_right_panel, guardian, parent report card, kitchen, settings… now in another session's work): always check `git status` instead of the list above.
- 2026-12-07: plan written, baseline counted.
- 2026-12-07 afternoon: re-checked after commits 02aae3a / 6c8c27c / e6391bb and the other
  session's uncommitted work; plan updated (files on hold, new shared pieces, month-only expiry,
  history from disk, guides, toast kind). Nothing built yet.
