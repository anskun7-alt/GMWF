# Claude task file: loading, messages, same look (GMWF app)

**Who this is for:** a Claude session asked to work on "the UX plan", "loading and messages" or
"Phase A / B / …". Read this whole file first, then the workspace rules in `../CLAUDE.md`
(they win if anything here disagrees). The human-readable plan with the reasons is
`docs/UX_LOADING_MESSAGES_PLAN_2026-12-07.md`; this file is the working version: what to do,
in what order, how to check it, what never to touch.

Start a session with: *"Read gmwf/CLAUDE_UX_PLAN.md and do the next open phase."*

---

## 0. Goal in one line
Every screen tells the user what is happening (loading says WHAT is loading, errors say what to do,
empty lists say why), and every screen is built from the same shared pieces — so the app never
looks stuck and never looks like ten different apps.

**This work is look and feedback only.** It never changes what is saved, synced, sent over the LAN,
uploaded, or which ids / keys / boxes are used. If a fix needs a logic change, stop, write it down
under "Found on the way" (§9) and tell the user; it belongs in
`docs/REMAINING_WORK_PLAN_2026-12-05.md` (Phase 4 / 5), not here.

---

## 1. Before you touch anything (every session)
1. `git status --short -- lib` and `git log -n 10 --oneline`. Another Claude session is often
   working in this folder at the same time.
2. **Never edit a file that shows as modified / untracked and that you did not change in this
   session.** That is someone else's unfinished work. Skip it, pick another screen, and list it as
   "on hold" in your report. (On 2026-12-07 evening this included `token_screen`,
   `doctor_right_panel`, `patient_queue`, `inventory`, `add_medicine_page`, `parent_report_card`,
   `madrassa_guardian_screen`, `kitchen`, `settings_page`, `home_shell`, `office_erp.dart`,
   `gmwf_app_bar`, `gmwf_loading_view`, `gmwf_logout` … — the list changes; always re-check.)
3. Branch = the version in `pubspec.yaml` (`version: 1.6.7` → branch `1.6.7`). Never commit or push
   without the user's go-ahead; when they say yes, commit only your own files.
4. Read the §8 Progress below to see what is done.

---

## 2. Hard rules
- Look and feedback only (see §0).
- Imports are lowercase `package:gmwf/pages/...` — never `Pages/` (double-loads the file, breaks
  the real build).
- Read / write files with UTF-8 without BOM (`[IO.File]::ReadAllText/WriteAllText`); Urdu text
  breaks otherwise.
- Never build a `ThemeData` / colour set inside `build()` without a cache (§4m of CLAUDE.md).
- Never add a bare `print(` (console writes freeze the app on LAN paths). Use `vprint` / `logQuiet`.
- Never write a Hive record that did not change (it wakes every screen watching that box).
- Desk screens (reception, doctor, dispenser, inventory) sit on the LAN path: no change to what they
  save or send; run the LAN gate tests (§7).
- Madrassa may be edited (look), but anything about fee / payment / data rules is explained to the
  user first.
- Keep small spinners **inside buttons** (`GmwfPrimaryButton(busy:)`) — the plan is about screen
  and panel loaders, not button spinners.
- Dates: `gmwf_pickers.dart` only, shown `dd-MM-yyyy`. Dispensary batch expiry: month picker only
  (`pickExpiryMonth` / `showGmwfMonthPicker`, stored `01-MM-yyyy` via `ExpiryFormat`).
- Words on screen: short, plain English (or Urdu where the screen is Urdu), no jargon, a word next
  to every icon action, a labelled "More ▾" (`GmwfMenuButton`) instead of a bare ⋮.
- Log out is always `GmwfLogoutButton` / `GmwfLogoutMenuRow` / `confirmLogout`.
- Icons: `GIcons` (check `gmwf_ui/lib/src/icons/g_icons.g.dart` for the name first). No emoji in UI.

---

## 3. The shared kit — use these, never a one-off
| Need | Use | File |
|---|---|---|
| Screen / panel loading with words | `GmwfLoading(message:, detail:)`, `GmwfLoading.inline(...)` (adds a "still working" line after 10 s) | `lib/widgets/gmwf_loading.dart` |
| Full-page app start only | `GmwfLoadingView` | `lib/widgets/gmwf_loading_view.dart` |
| Grey placeholder rows / boxes | `AppSkeleton`, `AppSkeletonBox` | `lib/widgets/app_skeleton.dart` |
| Dialog shell | `GmwfDialog`, `GmwfDialog.show(...)`, `confirmGmwf(...)`, `GmwfPrimaryButton`, `GmwfIconTile` | `lib/widgets/gmwf_dialog.dart` |
| Choice cards inside a dialog | `GmwfOptionCard` | `lib/widgets/gmwf_option_card.dart` |
| Empty list / no results | `GmwfEmptyState(illustration:, title:, message:, action:)`, `GmwfEmptyState.search()` | `lib/widgets/gmwf_empty_state.dart` |
| Dropdown / filter | `GmwfSelect` (also inside `OfficeErpFilter`) | `lib/widgets/gmwf_select.dart` |
| Date / range / time / month | `showGmwfDatePicker`, `showGmwfDateRangePicker`, `showGmwfTimePicker`, `showGmwfMonthPicker`, `GmwfDates` | `lib/widgets/gmwf_pickers.dart` |
| "More ▾" menu | `GmwfMenuButton`, `GmwfMenuItem` | `lib/widgets/gmwf_menu_button.dart` |
| Stat tiles | `GmwfStatTile`, `GmwfStatTileRow` (stock screens: `StockKpiTile`) | `lib/widgets/gmwf_stat_tile.dart` |
| Charts | grouped / monthly bars | `lib/widgets/charts/gmwf_bar_charts.dart` |
| Toast | `AppToast.show(...)` (explicit kind) — `AppToast.showSnackBar` is the old shim that guesses the kind from colour | `lib/design/components/app_toast.dart` |
| "File saved" | `FileSavedDialog.show` | `lib/widgets/file_saved_dialog.dart` |
| LAN / internet notices | `ConnectionNotice`, `DeskLinkStatus`, `DeskConnectionPill` | `lib/services/`, `lib/widgets/` |
| Log out | `GmwfLogoutButton`, `GmwfLogoutMenuRow`, `confirmLogout` | `lib/widgets/gmwf_logout.dart` |
| ERP layouts | Office: `lib/widgets/erp/office_erp.dart`; School: `school/widgets/erp/school_erp.dart` | |

Before building anything new, grep `lib/widgets/` — a shared piece may have been added since.

---

## 4. Baseline (counted 2026-12-07 evening, `lib/`, 520 Dart files)
The ratchet test (A5) starts from these numbers and they may only go DOWN.

| Pattern (regex) | Count / files |
|---|---|
| `CircularProgressIndicator\(` | 216 / 123 |
| `future:\s*[\w\.]+\(` (FutureBuilder future made in build) | 20 / 15 |
| `showDialog(<[^>]*>)?\(` | 335 / 124 |
| `AlertDialog\(` | 110 / 54 |
| `DropdownButton(FormField)?(<[^>]*>)?\(` | 144 / 74 |
| `Text\(['"]No ` | 83 / 51 |
| `catch \(_\) \{\s*\}` | 1,036 / 177 |
| `ListView\(` (not builder) | 37 / 31 |
| `AppToast\.showSnackBar` | 426 / 72 |
| `\bIcons\.` | 3,194 / 158 |
| `SoftPalette` | 1,015 / 20 |
| Shared pieces in use: `GmwfLoading` 9 files, `GmwfDialog`/`confirmGmwf` 11, `GmwfSelect` 5, `GmwfEmptyState` 9, `RefreshIndicator` 10 | |

Recount with the PowerShell loop in §7 when you start; if a number went up, someone added raw code —
note it, don't "fix" files that are on hold.

---

## 5. Phases (do them in this order; one screen or one small group per commit)

### Phase A — building blocks (new files only, no screen changed)
- **A1 `GmwfAsyncView`** (`lib/widgets/gmwf_async_view.dart`): shows loading / error / empty / data
  for a future or value the screen made ONCE (in `initState` or a controller — never inside
  `build()`). Loading = `GmwfLoading` or a skeleton builder; error = short reason + **Try again**
  (calls `reload`) + "details saved in the log"; empty = `GmwfEmptyState`; data = builder.
- **A2 `GmwfTableSkeleton` / `GmwfTileSkeleton`** on `AppSkeleton`: rows shaped like an ERP table row,
  tiles shaped like `GmwfStatTile`. No shimmer when `GDecor.reduceMotion`.
- **A3 `GmwfNotify`** on `AppToast.show` with an explicit kind: `saved(context, what, uploaded:)`,
  `failed(context, what, why:, next:)`, `done`, `info`, `warn`. Wording shape: what happened → where it
  is now ("saved on this PC — will upload when online") → what to do next.
- **A4 `logQuiet(Object e, StackTrace? st, String where)`** in `lib/utils/quiet_log.dart`: one log line,
  rate-limited per `where`, never throws, never writes to the console.
- **A5 ratchet test** `sandbox/ui_consistency_ratchet_test.dart`: counts the §4 patterns under `lib/`
  and fails if any count is above its stored maximum. Lower the maximums as phases land.
- Tests for A1–A4 in `sandbox/`. Done when: tests pass, `flutter analyze` clean on the new files.

### Phase B — desk screens (reception, receptionist, doctor, dispenser, Med Inventory, Update Stock, Add Medicine, patient history / detail)
Only files not on hold. Per screen:
1. Move any future made in `build()` into `initState` (or a cached getter) — same call, same data.
2. Screen / panel spinners → `GmwfLoading` saying what loads; lists / queues / tables → skeleton rows.
3. `AppToast.showSnackBar(...)` → `GmwfNotify` / `AppToast.show` with the three-part wording.
4. "No …" text → `GmwfEmptyState`.
5. Empty catches in the screen file → `logQuiet` (same behaviour).
6. Patient history / visit detail: older visits come from disk (`DispensaryArchive`, async) — show
   recent visits first and an inline "Loading older visits…" row until the archive part arrives.
Gate: LAN tests (§7) + the screen's own tests. Real check needs a clinic day on a pilot branch —
say so in the report.

### Phase C — Office, Home, Users, Donations, Branches
`users.dart` (most toasts), `user_detail_screen`, home dashboard / `home_snapshot_widgets`,
`finance_page`, `payroll_tab`, `loans_tab`, donations screens, branches screens, `download_screen`,
`data_cleanup_screen`, `request.dart`. Same steps as B. Dashboards: tile skeletons first; on refresh
keep the old numbers with a small "updating…" instead of blanking.

### Phase D — phone screens (madrassa teachers, guardians, office boy, supervisor)
Guardian screen, parent report card, daily log, office boy, kitchen. Same steps as B, plus:
pull-to-refresh on every list, a "Last updated · Pull down to refresh" bar wherever cloud data is
shown, touch targets ≥ 44 px, nothing hover-only. `daily_log_view` `SoftPalette` → theme tokens.

### Phase E — dialogs, dropdowns, menus
File by file, worst first: `showDialog` + `AlertDialog` → `GmwfDialog` / `confirmGmwf`; raw
`DropdownButton` → `GmwfSelect`; bare ⋮ → `GmwfMenuButton`. Same fields, same return values.

### Phase F — long lists
Non-lazy `ListView(` and `SingleChildScrollView` + `Column` + `for` over data that can pass ~50 rows →
`ListView.builder` or an ERP table with paging (50 / 100 / 200). Short fixed lists stay.

### Phase G — upload state on each record
Shared `SyncStateChip` (read only): "On this PC · waiting to upload" / "Uploaded" / "Waiting for the
daily limit (after 13:00)", from fields that already exist (`pendingSync`, `syncStatus`,
`cloudSyncedAt`, the quota pause). Token history, stock batches, payroll payouts, donations, users.

### Phase H — admin "System health" page — **ask the user first** what to show
Read only, Admin / HQ: upload backlog, daily-limit pause + reset time, LAN link, LAN outbox size,
recent freezes (`gmwf_perf.log`), crashes (`gmwf_crash.log`), "Copy report".

### Phase I — silent errors in services
`local_storage_service`, `sync_service`, `server.dart`, `realtime_manager` …: empty catches →
`logQuiet`, behaviour unchanged, rate-limited on LAN paths. Only after the other sessions have
committed these files.

### Phase J — guides follow the screens
If a phase changes words / buttons on a screen covered by `docs/guides_<version>/` (doctor + staff,
English + Urdu, md + pdf, kept together in that folder), update the guide text in the same change
or list what is out of date in §8.

### Needs the user's decision — do not start
Full Urdu interface (no translation files exist); mass `Icons.*` → `GIcons`; splitting the huge
files (`local_storage_service` 14k lines, `inventory` 8k, `parent_report_card` 7.9k, `server.dart`
7.4k) — only along the way.

---

## 6. How a screen change is "done"
- No raw spinner / dialog / dropdown / "No …" text left in the parts you touched.
- No future created in `build()`.
- Every message says what happened and what to do next.
- Ratchet numbers not higher; lower them for what you removed.
- Same data, same saves, same LAN messages (diff shows only UI code).
- Checks in §7 pass; seen in a preview if one exists — otherwise say "not seen in the running app".

---

## 7. Checks
```powershell
cd D:\Dev\Projects\GMWF\gmwf
flutter analyze <changed files>
flutter test sandbox/ui_consistency_ratchet_test.dart
flutter test sandbox/lan_*_test.dart sandbox/outbox_rebuild_test.dart sandbox/stock_lan_fixes_test.dart   # desk screens
flutter build bundle --debug --target-platform windows-x64 --asset-dir <temp folder>                    # before a commit
```
Widget tests that save: `SyncService.suppressUploadsForTests = true`, Hive writes inside
`tester.runAsync`, `pump(duration)` not `pumpAndSettle` while a spinner shows.
Previews (`.claude/launch.json`): `gmwf-app` (8795), `school-preview` (8790),
`madrassa-daily-log-preview`, `desk-header-preview` (8791), `update-preview` (8797).
No mouse / desktop-window tests on the user's PC (Windows Security blocks them).

Recount (PowerShell, from `gmwf/`):
```powershell
$files = Get-ChildItem lib -Recurse -Filter *.dart; $p='CircularProgressIndicator\('; ($files | % { [regex]::Matches([IO.File]::ReadAllText($_.FullName),$p).Count } | Measure-Object -Sum).Sum
```

---

## 8. Progress (update after every piece of work)
Format: `- yyyy-mm-dd Phase X: what was done (files) · tests · seen / not seen · committed or not`
- 2026-12-07: plan written, baseline counted (§4). Nothing built yet.
- 2026-12-08 Phase A (A1–A4 done, A5 ratchet test NOT written): `gmwf_async_view.dart`, `gmwf_skeletons.dart` (table / tile / list), `gmwf_notify.dart`, `logQuiet` in `quiet_log.dart` (file `gmwf_errors.log`) · `sandbox/ux_building_blocks_test.dart` (10 pass), analyze clean, build check passed · used by no screen yet · not committed. Also that day, outside this plan: `daily_log_view.dart` has 0 `SoftPalette` left (Phase D item done).

## 9. Found on the way (logic problems for the other plan — do not fix here)
- (none yet)

## 10. Report to the user at the end of each session
Short and plain: what changed on which screens, what was checked, what was NOT seen in the running
app, which files were skipped because another session had them open, and the next phase.
Also add one line to `../CLAUDE.md` §4zz under the UX plan entry.

- **2026-12-08 (later):** Phase A5 (ratchet test with real limits), I (892 silent catches -> logQuiet), B-D (43 screen loaders name what loads), empty states, E (84 dialogs, 45 dropdowns to the shared ones), F (two long lists lazy), G (SyncStateChip built, placed on expenses only) done; Log out button red; guardian calendar shows what is missing per day; Appearance overflow fixed. Open: H (ask the user), J (guides), dropdowns that need a hint / validator in GmwfSelect, upload tag on the other screens, small inline spinners. Details: workspace CLAUDE.md section 4zz-j. Not committed; not seen in the running app.
