# Karachi camps: uploads, dashboard and biometric — plan (2026-12-03)

Hand-over for a new session. Read CLAUDE.md first (rules: never touch madrassa, nothing deleted,
commit/push only to the branch named after `pubspec.yaml` version, ask before outward-facing steps).
Nothing below is fixed yet. Causes are from reading the code; **confirm them from the user's files
before changing code**.

## What the user reported
1. **Biometric:** Saddar Camp and Haji Camp employees scan their thumb; the scanner is linked to the
   camp's server PC, which should record the punch and upload it. The HQ PC (another city) shows no
   marked attendance for them any more.
2. **Uploads:** patients, tokens, prescriptions, dispensary and other data from the two camps are not
   fully in the cloud. The HQ dashboard shows either Saddar OR Haji Camp figures, and fewer than the
   camps hold locally.

## Setup (Karachi)
- One branch `karachi`, two camps `saddar` and `haji_camp` (old records use `saddar` / `haji_camp` /
  `karachi_saddar` as the branch). Separate buildings, separate LANs, each with its own LAN server PC.
- Biometric: Python engine (`scripts/zkteco_sync_service.py`) reads devices on port 4370, writes
  punch files to `%APPDATA%\GMWF\biometric\outbox\`; the app (`lib/services/biometric/biometric_engine.dart`
  `ingestOutbox` → `ZkTecoNetworkService.processIncomingPunch`) records and uploads them to
  `branches/<b>/employee_attendance/<date>/records/<employeeId>` (`sync_service.dart` ~4129).

## Evidence already seen (HQ PC's own gmwf_sync.log, 3 Dec 2026)
- Attendance self-check: 0 punches on every day of the last 14 days; records present are hand-marked.
- Device list: "Saddar Dispensary" and "dasterkhawaan" both 192.168.1.150 (karachi);
  "Haji Camp Dispensary" and "Office Entrance Scanner" both 192.168.1.151 (karachi); one more
  "Office Entrance Scanner" 192.168.1.151 with branch `all`.

## Likely causes — biometric
1. `BiometricDeviceRules.findDuplicate` (`lib/services/biometric/biometric_device_rules.dart` ~104):
   same IP + port + **branch** = same device; the **camp is ignored**. The two camps are different
   networks with the same 192.168.1.x addresses, so the repair (`biometric_repair_v1`) may have retired a
   real camp scanner as "merged"; retired devices are never read again.
2. `BiometricEngine.devicesForThisPc` (`biometric_engine.dart` ~165) filters by branch only: each camp
   server tries to read the OTHER camp's scanners too (wrong network → nothing, or a different device).
3. `ZkTecoNetworkService.getDeviceByIpOrSn` (`zkteco_network_service.dart` ~1189) matches a punch by IP
   → with two devices on one IP the punch can be filed under the other camp's device.
4. Not yet checked: whether the camp server PCs are reader PCs at all (`isReaderPc` = LAN server
   running, or a Sync-tab override), and whether the outbox is being drained.

**Fix plan:** camp becomes part of a device's identity — duplicate rule compares branch + camp; a camp
server reads only its own camp's devices (reader camp from the server's camp session); IP lookup prefers
the device of this PC's camp; bring back camp devices retired as "merged" by the old rule (log it,
never delete). Tests next to `sandbox/biometric_rules_test.dart`.

## Likely causes — camp uploads / dashboard
1. Both camps upload under ONE branch doc `branches/karachi` (`LocalStorageService.sanitizeBranchId`
   `local_storage_service.dart` ~6269 folds every Karachi id to `karachi`; `server.dart` ~6232, ~461).
2. Records are kept apart only by the camp tag inside the token serial (`-SADD-005` / `-HAJI-005`):
   - tokens: `branches/karachi/serials/<date>_<camp>/<queue>/<serial>` (`server.dart` ~6266,
     `server_sync_manager.dart` ~1759; camp doc from `CampSessionService.getCampDateDocId` ~1281);
   - dispensary: `branches/karachi/dispensary/<date>/<date>/<serial>` (`server.dart` ~6275) — no camp;
   - prescriptions: `branches/karachi/prescriptions/<cnic>/prescriptions/<serial>` (~6286) — no camp;
   - patients: `branches/karachi/patients/<patientId>` (~6304).
   A serial WITHOUT a camp tag (server with no dispensary tag, old tokens) gives both camps the same
   document id → the later upload overwrites the other camp → cloud has fewer than the PCs.
3. Dashboard (`home_dashboard_service.dart` `_fetchCloudDayCounts` ~566-599, Karachi summary
   ~1604-1633): doc ids containing "haji" = Haji Camp, everything else = Saddar. Untagged tokens all
   count as Saddar → one camp looks full, the other empty/short. Branch page
   (`branches_providers.dart` ~995, ~1015) reads the unsplit dispensary path.
4. `applyEntrySync` (`server.dart` ~6313) marks the token synced under `karachi-<serial>`: with
   untagged serials one camp's upload can mark the OTHER camp's token as uploaded → never uploaded.
5. Uploader skips ops without `dateKey` / `serial` (`server_sync_manager.dart` ~1752, ~1803;
   `server.dart` ~6247). Unknown op types go to `branches/<b>/sync_records` (~7385), never counted.
6. Patient id scheme per camp not checked — two camps may create the same patient id.
7. Daily Firestore write quota runs out most days (uploads wait until 13:00 PKT) — see CLAUDE.md §4h.

**Fix plan (after confirming):** every camp record carries the camp in its cloud id or path
(dispensary, prescriptions, token fallbacks); a server without a dispensary tag must not issue untagged
serials; synced marks use the camp-specific key; the dashboard groups by the record's camp field, not
the doc id guess; a one-time repair re-queues camp records marked synced without proof (pattern:
`token_sync_repair.dart`). Keep LAN rules of CLAUDE.md §4l unchanged; all PCs of a branch update together.

## Files the user will provide (named per PC: saddar_server, haji_server, saddar_desk1, …)
From each camp server PC (and one desk per camp if possible):
1. `%APPDATA%\com.example\gmwf\gmwf_sync.log`
2. `%APPDATA%\com.example\gmwf\gmwf_perf.log` and `gmwf_crash.log`
3. `%APPDATA%\GMWF\biometric\status.json` and `devices.json`
4. Number of files in `%APPDATA%\GMWF\biometric\outbox\`
5. A COPY of all `*.hive` files (app closed first) — read only from copies
   (`dart run tool/audit_sync_backlog.dart`, `GMWF_BENCH_HIVE=<folder>`); never the originals.
6. App version on each PC and the dispensary tag each server puts in its token serials.

## First steps for the next session
1. Read the files: which devices each server reads, last punch, outbox backlog, `upload failed`
   / 429 lines, queue size; in the Hive copies count tokens/patients per camp and how many are
   untagged or marked synced without `cloudSyncedAt`.
2. Confirm or drop each cause above; write the findings into this file (Progress section).
3. Fix biometric camp identity, then camp upload ids + dashboard grouping, with tests in `sandbox/`.
4. Build check: `flutter build bundle --debug --target-platform windows-x64 --asset-dir <temp>`.

## Progress
- 2026-12-03: causes found from code; waiting for the user's files. Nothing changed.
