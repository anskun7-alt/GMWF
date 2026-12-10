# Server screen redesign plan (2026-12-09)

User (2026-12-09): the server dashboard "feels a lot like AI slop and does not match the whole app";
use the shared pieces everywhere, merge views, rename them, no fixed colours, easier adding / managing.

Look only, plus merges and renames. Not changed: LAN server start / stop, sync manager, branch gate,
`_lockedBranch`, catch-up, biometric engine rules (CLAUDE.md §4g, §4zz-q).

## 1. What is there today

`lib/pages/server.dart` (`ServerDashboardWithSync`) + `lib/widgets/nexus_server_dashboard/*`.

| # | Sidebar today | Widget | Look today |
|---|---|---|---|
| 0 | Overview | `ServerHealthCard` + `NexusOverviewView` (KPI cards, CPU/RAM chart, devices table, activity stream, quick actions) | Nexus colours + GoogleFonts |
| 1 | Department Activity | `DepartmentActivityWidget` | Office ERP kit |
| 2 | Connected Devices | `ServerDevicesView` (Desks / LAN hardware) | Office ERP kit |
| 3 | Users & Sessions | `ServerUsersView` | Office ERP kit |
| 4 | Biometric Devices | `BiometricDevicesPage` (Devices / PINs / Punches / Sync / Engine / Setup guide) | Office ERP kit |
| 5 | Python Sync Engine | the SAME page opened on its Engine tab (`PythonTerminalScreen` → `initialTab: 4`) | duplicate |
| 6 | Resource Monitoring | `ServerResourcesView` | Office ERP kit |
| 7 | System Logs | `ServerLogsView` | Office ERP kit |
| 8 | Network & Interfaces | `ServerNetworkView` (+ firewall fix) | Office ERP kit |
| 9 | Multi-Server Mesh | `MultiServerControlWidget` | Office ERP kit |
| 10 | Data Vault | `ServerDataViewer` (read only) | Office ERP kit |
| 11 | Settings | `NexusSettingsView` (Appearance = separate server theme picker, Inventory wipe) | Nexus colours |

Shell: `NexusSidebar` (dark purple, "GMWF SERVER / CONTROL CENTER"), `NexusTopHeader`
(queue count, Reconcile, Cloud Sync, Nexus theme picker, branch, Log out). Its own theme system:
`ServerThemeController` / `server_theme.dart` / `server_theme_selector.dart` / `serverErpTheme`
maps it onto gmwf_ui — a second theme choice that ignores the user's app theme.
Fixed colours / fonts: ~270 `NexusColors`, ~34 `Colors.*`, ~100 `GoogleFonts` in the nexus files.

## 2. Proposed menu (12 → 7)

| New menu item | Made of | Tabs inside |
|---|---|---|
| **Overview** | Overview + Resource monitoring + server health card | one page: status strip (server on/off, desks, uploads waiting, last upload), "This PC" (processor / memory / disk bars + chart), desks right now (top 5 → "See all"), latest activity (5 → "See all"), quick actions (Send uploads now, Check desks, Repair data) |
| **Desks & staff** | Connected devices + Users & sessions + Department activity | Desks · Staff · By department · Other LAN devices |
| **Attendance devices** | Biometric devices + Python sync engine | Devices · PINs · Punches · Sending · Reader service (was "Engine") · Setup guide |
| **Network** | Network & interfaces + Multi-server mesh | This server (address, ports, firewall fix) · Server PCs (was mesh) |
| **Saved records** | Data vault | as today (read only) |
| **Activity log** | System logs | as today |
| **Settings** | Settings + server location | Appearance (the app's own per-user theme + dark mode, same as Settings › Appearance) · Server location · Stock wipe |

Renames: "Python Sync Engine" → "Reader service" (a tab of Attendance devices); "Biometric Devices"
→ "Attendance devices"; "Multi-Server Mesh" → "Server PCs"; "Data Vault" → "Saved records";
"System Logs" → "Activity log"; "Reconcile" → "Check desks"; "Cloud Sync" → "Send uploads now";
"GATEWAY ONLINE / STANDBY" → "Server running / Server stopped".

## 3. Shell

- Sidebar = the home shell look (gmwf_ui sidebar tokens, real `GLogo`, "Server" + branch, version
  at the foot), counts as small badges, Start / Stop server button with a word, at the foot.
- Top bar: page title, branch chip (opens Server location, camp only — `_lockedBranch` stays),
  one "Uploads" pill (count + state; opens the queue dialog), "Send uploads now", "Check desks",
  red `GmwfLogoutButton`. No theme picker in the bar.
- The separate server theme (`ServerThemeController`, Midnight Plum / Nexus Core) is retired:
  the screen follows the signed-in user's app theme (GMWF / Nexus / Twilight, light + dark) through
  `ThemeCache`. Old `nexus_*` widgets that are no longer used are deleted.
- Dialogs on `GmwfDialog` / `confirmGmwf`, menus `GmwfMenuButton`, dropdowns `GmwfSelect`,
  empty states `GmwfEmptyState`, icons `GIcons`. Zero `NexusColors`, `Colors.*`, hex, `GoogleFonts`
  in touched files.
- Attendance devices: "Add device" as a labelled button in the toolbar, one dialog (name, IP, port
  prefilled 4370, branch fixed to this server's branch, camp optional), "Test connection" inside
  the dialog; edit / retire from the record panel.

## 4. Checks

`flutter analyze` on changed files, `sandbox/ui_consistency_ratchet_test.dart`, `sandbox/lan_*_test.dart`,
`sandbox/biometric_rules_test.dart`, `flutter build bundle --debug --target-platform windows-x64`.
Preview launch config `server-preview` (light + dark) with seeded demo data.

## Progress

- 2026-12-09: survey done, plan written. Waiting for the user to confirm the menu and the names.
- 2026-12-09: user confirmed ("Yes, build it"). Built:
  - `lib/widgets/server_screen/`: `server_shell.dart` (`ServerSection`, `ServerSidebar` on gmwf_ui `AppSidebar` with a Server running/stopped card + Start / Stop, `ServerTopBar` like the home shell: branch chip, uploads pill, Send uploads now / Check desks / More, red Log out, section tabs), `server_overview_view.dart` (stat strip, This PC meters + `GLineChart`, Uploads + health facts, desks, latest activity, maintenance), `server_views.dart` (Desks, Staff, Activity log, This server), `server_settings_view.dart` (Appearance = the user's own theme + dark mode, Server location, Stock wipe on `GmwfSelect` / `confirmGmwf`), `server_models.dart`.
  - `server.dart`: 7 sections in a `LazyIndexedStack` inside `OfficeErpOuterHeader`; no `Theme` override (follows the signed-in user's theme); location, queue and repair dialogs on `GmwfDialog` / `confirmGmwf`; other-server bar on tokens. Narrow windows (< 720 px): sidebar in a drawer, closed with `closeDrawer()`.
  - Retired: `lib/widgets/nexus_server_dashboard/` (13 files, incl. the separate server theme), `server_overview_panel.dart`, `test/nexus_server_dashboard_test.dart`. `test/stock_wipe_test.dart` now tests `ServerStockWipePanel`.
  - Attendance devices page: title "Attendance devices", tabs Devices · PINs · Punches · Sending · Reader service · Setup guide. The add-device dialog was already on `GmwfDialog` with port 4370 prefilled and a network scan; left as is.
  - Behaviour unchanged: start / stop, sync manager, `_lockedBranch`, catch-up, queue actions, wipe calls, biometric rules.
  - Checks: analyze 0 errors on the changed files; LAN + biometric tests pass; the ratchet fails on `AppToast.showSnackBar` 427 / 426, already so in the committed tree (not this change); 4 old `stock_wipe_test` logic tests fail (the file did not compile before; the new panel test passes); `flutter build bundle` passed. Seen in the preview `server-tabs-preview` (port 8794, `?section=…&tab=…&theme=…&dark`): Overview light + dark, Desks, Settings (Nexus). Not seen on the real server PC.
  - Left: the Settings › "Biometric Devices" link in `settings_page.dart` keeps its old name (not this screen's file).
- 2026-12-09 (round 3, user feedback): no tabs on top any more — Desks & staff, Attendance devices and Network are drop-down groups in the sidebar, like the dashboard (`ServerSectionPages`; the top bar title shows "Section › Page"). Settings is ONE page with no dialog: Look (theme cards, dark mode, text size, medicine icons, same per-user settings as the Appearance window), Where this server works, Stock wipe folded away. Another server on the network = a big red card under the top bar (who, what goes wrong, 3 steps, "See server PCs") and a red line on the sidebar status card. Attendance › Reader service: one plain status with one button + one card per machine; Python facts and the log under "Technical details (for IT)". Setup guide: a picture per step drawn from theme tokens. This PC chart back to the app's own `GLineChart` (user preferred it); `server_load_chart.dart` removed. `BiometricDevicesPage` takes `tab` / `onTabChanged` (hides its own tabs when the host picks the page). Seen in the preview (`server-tabs-preview`); the red card and the attendance pages inside the real server screen not seen (need a running server).
- 2026-12-09 (round 4): Overview redesigned. "This server" card with a labelled Stop / Start server button (it was only in the top-bar pill's menu) plus Send uploads now / Check desks / Upload queue / Repair / Speed test; "This PC" = three meter tiles + `ServerLoadChart` (GLineChart, last 15 min, up to 90 points, fixed 0–100 %, distinct time labels; `ServerLoadSeries`, test `sandbox/server_load_series_test.dart`). Brought back: "Waiting to upload" stat, desk OS / version / message count. Sidebar not changed (already rows with drop-down groups). Seen in `server-tabs-preview` at 1440 and 1000 px, light + dark.
- 2026-12-09 (round 5, user: "still showing old style … empty white spaces"): sidebar "Today" = Overview, Desks & staff, Attendance devices as three boxes side by side (gmwf_ui `GNavItem.tiles`, new; their pages open as rows below the boxes; collapsed sidebar = plain icons); the rest of the sidebar unchanged. Overview: "This server" is a full-width strip (state + address + location + desks on one line, buttons on the next) above This PC, so no empty block beside it. Seen in the preview (Nexus dark, 1440 px); build check passed.
