# Biometric devices: audit and redesign plan (2026-12-01)

Status: **plan only, nothing changed yet.** Waiting for the user's decisions (end of file).

## 1. What is broken today (found in the code and the two screenshots)

### Talking to the devices
- **The app's own (Dart) device reader sends wrong packets.** `_buildZkPacket`
  (`lib/services/zkteco_network_service.dart:2137`) puts the 4-byte TCP marker `50 50 82 7D`
  on every packet but no length. Over UDP the device expects no marker at all; over TCP the new
  `_ZkTcpSession.send` (`:4241`) adds marker + length again, so TCP packets carry the marker twice.
  Devices ignore these packets. This is why every device shows **OFFLINE / timed out**.
- Replies are read with `stream.first`, so a reply that arrives between two waits is lost.
- The whole device log is downloaded every 5 minutes (no "only new records" read).
- **The Python engine reads a different device list.** `scripts/config.json` holds placeholder
  devices 192.168.1.150-155 (Office HQ Main Gate, Madrassa Gate, Model School…), all "karachi".
  Nothing copies the devices you add in the app into it. That is the second screenshot.
- **Python bug:** `zkteco_sync_service.py:479` sets `_quota_cooldown_until` without `global`, so
  line 472 crashes whenever the cloud is connected. The first new punch of each device is marked
  "synced" but never written, and the device is **left disabled** (no one can punch).
- Python needs `serviceAccountKey.json` (a full-power Firebase admin key) in the `scripts` folder,
  and the installer copies that folder to every PC. That key should not be on every PC.
- Python is looked for in hard-coded places (`E:\GMWF\...`), and a custom path is forgotten on restart.
- The server page starts the Python engine every time, even when no device uses it.

### Finding devices
- Three different scanners: LAN scan (new, uncommitted), a hard-coded ping of .150-.155/.200/.1
  (`lan_hardware_scanner_service.dart`), and "device pushed to port 8088". Each creates devices
  differently; the push one creates a device with **no branch**.
- Nothing stops the same device being added twice. Screenshot: "Office Entrance Scanner" twice,
  "Saddar Dispensary" twice, and "Haji Camp Dispensary" on the same IP (.151) as the office scanner.

### Device details and names
- A device has a branch but **no camp**.
- Branch names come from a short hard-coded list, so others show as "Grt" or "Haji_camp", and
  dialogs show raw ids in capitals. The device cards don't show the branch at all.
- "Location" is a fixed list of 5 words, so the Dasterkhwaan scanner was saved as "Dispensary".
- Editing a device silently resets "enabled" and "who reads it" (Dart/Python). "Enabled" is never checked.
- Add/edit have no role check; "Wipe local punches" has no role check.

### Data that never gets uploaded (or never comes back)
- Punches from unknown PINs stay only on the PC that read them; they are never uploaded.
- `zk_last_poll` moves forward even when saving the punch failed, so failed punches are skipped forever.
- Punches pushed by a device (port 8088) older than 3 days are dropped.
- Python punches go to a separate cloud list (`biometric_punches`); every PC that replays them
  uploads them again as its own.
- The hidden force-uploader (`hidden_cloud_sync.py`) marks a failed batch as uploaded.
- Cloud attendance only reaches a PC for the day/month a screen opens, so other PCs stay incomplete.
- "Last punches" shows device IP 192.168.1.150 for every record.

### Screens
- The devices page, PIN tab, live logs and Python terminal use the old card look, not the Office ERP kit.
- "No punches received recently" is really "no heartbeat".
- The add dialog is pre-filled with fake values ("Office Entrance Scanner", 192.168.1.150).
- The setup guide (`ZKTECO_CONNECTION_GUIDE.md`) describes only push to 8088 and manual firewall commands.

## 2. Proposed rules
1. **One device = one record.** Unique by serial number (read from the device), else by IP.
   Adding a device that already exists opens the existing one instead.
2. **Every device belongs to a branch, and to a camp when the branch has camps.** Names always
   come from the branch/camp records (e.g. "Karachi — Saddar · Haji Camp"), never raw ids.
3. **Purpose** comes from the app's modules (Office staff, Dispensary, Dasterkhwaan, School,
   Madrassa) instead of a fixed word list.
4. **One reader per device.** Only the branch's LAN server PC reads its own branch's devices.
   A branch without a LAN server names one "device PC". Other PCs never read devices.
5. **One engine.** The device protocol is done by one engine only (see decision 1). The app, not
   the engine, decides who the punch belongs to and uploads it through the normal attendance path.
6. **Nothing is deleted.** A device is *retired* (with a reason), not deleted. Punches are never
   removed from the device by the app unless the user turns that on per device.
7. **Device clock:** the app shows the drift and has a "Set clock to PC time" button
   (automatic when drift is over 2 minutes, if you agree).
8. **Who may change devices:** add / edit / retire / wipe: Admin, HQ, Server roles only.
9. **A punch is "read" only after it is saved.** The "read up to" mark moves only past saved punches.

## 3. Two-way sync of data that was not sent
- **Up:** a sweep on the device PC re-sends every attendance day, unknown-PIN punch and device
  record that has no upload proof (same rule as tokens: `cloudSyncedAt`/`syncedAt`).
  Unknown-PIN punches get uploaded so HQ can map them.
- **Down:** on start and every few hours each PC pulls the last 31 days of attendance for its
  branch (only days that changed since its last pull), not only the day a screen asks for.
- **One-time repair** (`biometric_repair_v1`, once per PC, nothing deleted): merge duplicate
  devices (keep the one with serial/most punches, remember the others as merged), fill missing
  branches, and send back to "pending" any attendance day from the last 60 days with no upload proof.
- The force-uploader only marks what the cloud confirmed.

## 4. Screens (Office ERP kit, `lib/widgets/erp/office_erp.dart`)
One "Biometric devices" page with tabs:
- **Devices:** table (Name · Branch · Camp · Purpose · IP / Serial · Status · Last punch · Clock).
  Status is clear: *Online · Reading · No reply · Retired*. Right panel: details, Test connection,
  Read now, Set clock, Edit, Retire. Filter by branch/camp. Duplicates flagged.
- **Add device wizard:** 1) Find on network (scan, shows IP + serial + model) or type the IP,
  2) Test connection, 3) Branch, camp, purpose and name, 4) Save. No fake pre-filled values.
- **PINs:** table of staff/students ↔ device PIN, unknown PINs list with "Map to person".
- **Punch log:** live table (time, person, device, branch, uploaded ✓/…).
- **Sync status:** waiting to upload / last upload / last download per branch, with "Upload now"
  and "Download now".
- **Engine** (if Python is kept): status, Python found / version, packages, restart, log. No stdin box.
- **Setup guide** inside the app: step-by-step, with pictures of the device menu
  (Comm. → Ethernet: IP, mask, gateway; Comm. Key 0; port 4370), the PC firewall rule done by the
  installer, and a "Test" button at each step. `ZKTECO_CONNECTION_GUIDE.md` rewritten to match.
- Same look in the server dashboard and the settings entry (one page, not copies).

## 5. Order of work
1. Engine fix (decision 1) + tests with recorded device packets.
2. Device model: camp, purpose, serial, retired, reader PC; branch/camp names; duplicate rule.
3. Sync up/down + one-time repair + tests.
4. New screens + add wizard + setup guide.
5. Installer: no `serviceAccountKey.json` / `pending_punches.json` / `synced_keys.json` in the
   package; firewall rule for port 4370/8088.
6. Check on a real device in Karachi (needs someone at the PC).

## 6. Decisions (user, 2026-12-01)
- **D1 Engine: Python (pyzk) only.** The app writes the device list for Python and takes the
  punches back; the app saves and uploads them through the normal attendance path. Python no
  longer talks to Firestore and no longer needs `serviceAccountKey.json`. The Dart device reader
  is retired (kept only as dead code removal later).
- **D2 PC reads only (port 4370).** No push / port 8088 listener.
- **D3 Clock:** set automatically when drift is over 2 minutes, and log it.
- **D4 Device memory:** never cleared by the app.

## 7. Progress
- 2026-12-01: audit + plan written; decisions D1-D4 taken.
- 2026-12-01: built (not committed, not yet checked on a real device):
  - **Engine** `scripts/zkteco_sync_service.py` rewritten (v2): reads the app's `devices.json`,
    pyzk TCP→UDP, clock fix > 120 s, writes `outbox/punches_*.jsonl` + `status.json`, never
    clears devices, always re-enables, `--probe` for Test connection. No Firebase.
  - **App side** `lib/services/biometric/biometric_engine.dart`: reader-PC rule, device list,
    start/stop, outbox → `processIncomingPunch`, status → device records (+ cloud every 15 min),
    probe, LAN scan. `startServer` no longer opens 8088/UDP or runs the Dart reader;
    `syncAllDevices` = "read now". `PythonRunnerService.initAutoStart` / server start go through it.
  - **Model** `BiometricDeviceConfig`: campId, purpose, commKey, model, firmware, lastPunchAt,
    lastError, driftSeconds, clockFixedAt, retired/retiredReason/retiredAt/retiredBy, mergedInto.
  - **Rules** `biometric_device_rules.dart`: branch/camp names, camp-as-branch fix, port 8088→4370,
    duplicates (serial, else IP+port+branch), status. Camp is optional ("No camp (branch office)").
  - **Sync** `biometric_sync.dart`: unknown-PIN punches uploaded to
    `branches/{b}/biometric_unmapped_punches`; attendance sweep; this + last month downloaded every
    3 h; one-time `biometric_repair_v1` (tidy, merge duplicates as retired, re-send unproven days).
    Attendance uploads now stamp `cloudSyncedAt`.
  - **Screens** `lib/pages/settings/biometric/` (Office ERP kit): Devices / PINs / Punches / Sync /
    Engine / Setup guide, add wizard (Find → Test → Place), retire instead of delete.
    `BiometricDeviceManagerPage` and `PythonTerminalScreen` are thin wrappers to it.
  - Installer: engine state files and `config.json` no longer packaged. Guide rewritten.
  - Tests: `sandbox/biometric_rules_test.dart` (15). Preview: launch config `biometric-preview`.
- Still open:
  - Test against a real device (Karachi): engine read, clock fix, punches reaching attendance.
  - `scripts/serviceAccountKey.json` is still packaged (needed by the hidden force-uploader
    `hidden_cloud_sync.py`); decide whether to drop it.
  - Old Dart reader code (packets, ADMS handler) is unused but not yet removed.
  - `test/zkteco_recent_filter_test.dart` has 3 failures from before this work (it expects a 24 h
    window; the old reader uses 90 days).
