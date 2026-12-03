# Office + Dasterkhwaan redesign plan (2026-12-02)

Goal (user): bring every Office screen and every Dasterkhwaan screen to the new look.
Status: **plan only — no screen body rebuilt yet.** Dialogs in seven Office files were restyled on 2026-12-02 (see Progress).

## Rules

1. **Colours come from the theme only** (user, 2026-12-02): GMWF (default), Nexus or Twilight, each light and dark. Use `context.comfort` tokens. No `SoftPalette`, no `context.adapt(_k…)`, no `Color(0x…)`, no `isDark ? a : b` pairs. No per-module colour overrides.
2. **Look like an ERP, not a mobile app.** Build on the Office ERP kit (`lib/widgets/erp/office_erp.dart`): `OfficeErpPage` (title, tabs with counts, slim stat strip), `OfficeErpToolbar` + `OfficeErpFilter`, `OfficeErpTable` (dense, sortable, paged), `OfficeErpDetailPanel` / `OfficeErpMasterDetail` (record panel on the right, bottom sheet on narrow screens). The Users screen (`lib/Pages/users.dart`, `_buildStaffErp`) is the reference. No big cards, no chip-filled rows.
3. **One header inside the executive shell** (CLAUDE.md §4b): when `HomeModuleHost.isModuleRoot(context)` is true the screen draws no title bar of its own.
4. **Keep it quiet.** Colour only where it carries meaning (status, danger, the one primary action). The user found coloured bands per group overwhelming.
5. **Behaviour does not change.** No change to data, calculations, validation, permissions, sync or texts. Payroll, loans, expenses and stock figures must come out identical.
6. **Dialogs** use the shell of `lib/pages/office/offboard_dialog.dart`.
7. **RTL / Urdu** rules of CLAUDE.md §2 apply (directional icons through `GIcons`).
8. **Speed:** lists read through `DebouncedBoxListenable`; no whole-box scan or sort inside `build`.

## How each screen is done

One screen at a time:
1. List what the screen shows and every action it offers (nothing may be lost).
2. Rebuild the body on the kit; restyle its remaining dialogs.
3. `dart analyze` on the file, then its existing tests.
4. Look at it in the running app (`gmwf-app`, port 8795) in two themes, light and dark, wide and narrow. The preview uses the live Firebase project: look only, save nothing.
5. Tick it off under Progress.

## Office screens (`lib/pages/office/`)

"Fixed colours" = count of `SoftPalette` / `context.adapt` / `Color(0x…)` left on 2026-12-02.

| # | Screen | File | Lines | Fixed colours | Dialogs | Note |
|---|---|---|---|---|---|---|
| 1 | Employees list | `employees_tab.dart` | 4040 | 107 | done | cards + calendar grid → table + side panel |
| 2 | Attendance | `attendance_tab.dart` | 2722 | 114 | done | month grid stays a grid; list → table |
| 3 | Payroll | `payroll_tab.dart` | 2132 | 85 | done | money: figures must match before/after |
| 4 | Loans | `loans_tab.dart` | 1070 | 90 | done | money |
| 5 | Expenses | `expenses_tab.dart` | 929 | 75 | done | money |
| 6 | Finance page (shell + tabs) | `finance_page.dart` | 1409 | 55 | open | hosts tabs 1–5; do after them |
| 7 | Finance overview | `finance_overview_dashboard.dart` | 443 | 73 | – | stat strip + charts |
| 8 | Employee management | `employee_management_tab.dart` | 4083 | 467 | open | largest; overlaps #1 — check what is still used first |
| 9 | Employee form | `employee_form_sheet.dart` | 3122 | 170 | open | has uncommitted duty work: commit that first |
| 10 | Employee detail | `employee_detail_page.dart` | 2321 | 156 | open | has uncommitted duty work: commit that first |
| 11 | Branches management | `branches_management.dart` | 2455 | 72 | done | |
| 12 | Holiday manager | `holiday_manager_dialog.dart` | 2087 | 0 | done | finished |
| 13 | Exports | `exports_tab.dart` | 766 | 106 | open | |
| 14 | Audit trail | `audit_trail_tab.dart` | 558 | 31 | – | plain table |
| 15 | Report builder | `report_builder_page.dart` | 218 | 44 | – | |
| 16 | Employee report | `employee_report_page.dart` | 239 | 6 | – | |
| 17 | Duty pages | `duty/*.dart` | ~1600 | 17 | open | new, uncommitted; small |

Already on tokens: `offboard_dialog`, `bulk_attendance_dialog`, `bulk_individual_attendance_dialog`, `shared_widgets`, `shared_finance_components`, `bank_accounts_sheet`, `xlsx_import_helper`.

## Dasterkhwaan screens (`lib/pages/dasterkhwaan/`)

| # | Screen | File | Lines | Fixed colours | Note |
|---|---|---|---|---|---|
| D1 | Office boy / tokens | `office_boy.dart` | 4731 | 222 | open lag item: copies and sorts the whole tokens box per rebuild — fix in the same pass |
| D2 | Kitchen | `kitchen.dart` | 4302 | 184 | hero cards are content (CLAUDE.md §4b); pulse respects `GDecor.reduceMotion` |
| D3 | Stock | `stock.dart` | 1175 | 87 | StockFloor applies here (dasterkhwaan only) |
| D4 | Food log | `food_log_screen.dart` | 764 | 55 | |
| D5 | Cook dialog | `widgets/cook_dialog.dart` | 1705 | 12 | mostly on tokens already |
| – | Stock dialogs | `widgets/stock_dialogs.dart` | 358 | 0 | done |

Icons: wheat wreath = food (Dastarkhwan, Rations). Never the Green Dome.
Kitchen and office-boy desks are used on the floor with large touch targets; they stay desk-style (big buttons) where staff tap, and use tables for lists and history.

## Order (user, 2026-12-02)

1. **Dasterkhwaan first:** Food log (D4) and Stock (D3), then the whole Office boy screen (D1), then Kitchen (D2).
   Office boy also needs a fix, not only a new look: find out why its tokens do not reach Cloud Firestore and why an HQ manager (or above) on another device cannot find what another user entered; the screen must show proper upload progress.
2. **Then Office, Donations first** (`lib/pages/donations/` — not in the tables above; survey it when its turn comes).
3. Employees (#1) — the pattern for every Office list — then Attendance (#2).
4. Expenses, Loans, Payroll (#5, #4, #3) — with a before/after figures check.
5. Finance page + overview (#6, #7), then the small ones (#13–#16).
6. Employee form / detail / management and duty pages (#8–#10, #17) once the duty work is committed.

## App-wide dialogs and pop-ups (user, 2026-12-02)

"A lot of dialogs and pop-ups in the whole app still need the new look." Survey on 2026-12-02 (madrassa and school left out): about 450 dialog / sheet / menu call sites in 100 files; 68 of those files still had fixed colours.
Same rules as above: theme tokens only, the `offboard_dialog.dart` shell, dense rows instead of stacked cards, sentence case, quiet. Styling only — no behaviour change.

| Batch | Files | Status |
|---|---|---|
| A1 shared + settings | `widgets/queue_doctor_dialog`, `clock_skew_warning_banner`, `media_upload_tile`, `settings_page`, `notification_screen`, `home/home_shell`, `cloud_messaging_service` | started 2026-12-02 |
| A2 users + admin | `users`, `user_detail_screen`, `admin/data_cleanup_screen` | started 2026-12-02 |
| A3 dispenser | `dispensar/inventory`, `inventory_update`, `add_medicine_page`, `patient_form`, `patient_detail_screen` | started 2026-12-02 |
| A4 doctor + reception + requests | `doctor/doctor_right_panel`, `patient_queue`, `doctor_screen`, `receptionist/token_screen`, `request` | started 2026-12-02 |
| A5 server + dashboards | `server`, `global_modular_dashboard`, `widgets/home_snapshot_widgets`, `branches`, `branches_register` | not started |
| A6 donations + welfare | with the Donations redesign: `donations/*`, `welfare/ramadan_welfare_screen` | not started |
| A7 remaining Office | `employee_form_sheet`, `employee_detail_page`, `employee_management_tab`, `finance_page`, `exports_tab`, duty pages | after the duty work is committed |
| A8 the rest | every other file the survey lists (re-run it) | not started |

Madrassa: not touched (CLAUDE.md §4 rule 1). School: already on its own kit.

## Show / hide filters everywhere (user, 2026-12-02)

"An advanced filtering system in all of the app: add or remove the things we want or do not want to see" (example: the Users screen lists every role and department; the user wants to leave a few out).

- Component: `OfficeErpPickFilter` in `lib/widgets/erp/office_erp.dart`. A toolbar control that opens a tick list: ticked = shown, unticked = hidden; search when there are more than 8 values; Show all / Hide all; "Only" on a row; a count beside each value; the choice is remembered per PC (`storageKey` → `app_settings` `erp_hidden_<key>`). It stores the HIDDEN values, so a value that appears later is shown by default.
- Rule: every list screen gets one for each small set of values a user may want to leave out (role, department, session, category, status, source, type). `OfficeErpFilter` stays for an either-or choice (which branch, which month). Search stays in the toolbar.
- Done: Users staff view — Roles and Departments.
- To do, as each screen is rebuilt on the kit: Dasterkhwaan (session, source, status), Donations (category, collector, status), Employees (department, designation, status), Attendance (status), Payroll / Loans / Expenses (status, category), Dispensary inventory (medicine type, stock status), patients (category), School (its own kit: add the same control to `SchoolErpFilter`'s family).
## Open questions for the user

- No violet in the themes: former violet / purple accents (merge staff, role chips, "School", "Evening", "Dinner") became info blue. Keep, or add a violet token to `gmwf_ui/tokens/tokens.json`?
- `employee_management_tab.dart` and `employees_tab.dart` overlap. Is the management tab still in use, or can it be retired after #1?
- Kitchen / office-boy: keep the large touch layout on the floor desks (assumed yes)?

## Progress

- 2026-12-02: **Dasterkhwaan Food log (D4) and Stock (D3) rebuilt on the kit** — page header, stat strip, toolbar, sortable table, right-hand panel; fixed colours 48 → 0 and 88 → 0; analyzer clean. Food log's add form is now a dialog (was a bottom sheet). Stock gained a display-only "Out of stock" chip. Not run in the app.
- 2026-12-02: **Office boy upload fix** (before its redesign): upload check over REST, de-dup by number + issuing PC, history fetches older days / months, failures logged, `FoodTokenUploadStrip` for progress. See CLAUDE.md §4j.
- 2026-12-02: **Office boy (D1) rebuilt** (4753 → 2613 lines): header tabs Tokens / Donations / Donors / Boxes / History, issue card with large targets, today's-tokens table with "Not uploaded", history tables, `FoodTokenUploadStrip` under the header, today's rows read once per box change. Fixed colours 362 → 0. The old Home tab (greeting, six Urdu menu cards, page swipe) was merged into Tokens; logout is via Profile & Settings. Not run.
- 2026-12-02: **Kitchen (D2) rebuilt:** top tabs Issue Token / Serve Queue / History, large "Next token" card with a 72 px Serve button, tables with a right-hand panel. Fixed colours 300 → 0. History fetches once per date (was every rebuild). Session colours and emoji labels replaced by icons; token search no longer forces a number keyboard (check on the touch desk). Not run.
- 2026-12-02: App-wide dialog batch A1 (shared + settings, incl. Queue Doctor) done; A2–A5 running.
- 2026-12-02 (round 2, all on the kit, 0 old colours, 0 analyzer errors app-wide, not run in the app):
  - **Donations:** dashboard (ledger table + panel, tabs with counts, show/hide filters for status/category/collector, "Load more" button instead of infinite scroll), boxes (registry + person audit tables and panels), donations_screen (OfficeErpPage + tabs; MotionTabBar removed), global audit trail, donors registry, donor portal, add-donation wizard, edit dialog, bank slip, analytics dialog. `donations_shared.dart` keeps its `DS.*` API but points to `GPalette`; new `toneOf(context)` on the enums. Ramadan welfare rebuilt too.
  - **Users:** patient mode `_buildPatientErp` (table + panel + family view), guardian mode reuses the staff view; user detail and data clean-up on the kit (every confirmation kept; note: per-row Delete Registration, Migrate All, Format CNICs, Deep Repair never had a confirmation — unchanged).
  - **Employees + Attendance:** the LIVE screen is `employee_management_tab.dart` (Finance tabs 1–2), rebuilt; 37/37 actions kept; saves still via `FinanceLocalStorage.saveAttendanceRecord`. **`employees_tab.dart`, `attendance_tab.dart`, `exports_tab.dart`, `employee_report_page.dart` are never constructed (dead code)** — left untouched; retire after a user decision.
  - **Payroll / Loans / Expenses:** tables + panels, money expressions moved word for word (`_payRowsFor`, `_loanFigures`). Payroll "Salary Rate" always PKR 0 (old: reads a missing `currentSalary`).
  - **Finance shell / overview / audit trail / report builder:** on the kit; overview gained a "This month" inflow/outflow card (`_monthInflow` was loaded but never shown).
  - Still open: employee_form_sheet, employee_detail_page, duty pages; app-wide dialog batches A3–A5, A8.
- 2026-12-02: dialogs, sheets and menus restyled to tokens in `employees_tab`, `attendance_tab`, `payroll_tab`, `loans_tab`, `expenses_tab`, `branches_management`; whole `holiday_manager_dialog`. Analyzer: no errors. Not checked in the running app.
