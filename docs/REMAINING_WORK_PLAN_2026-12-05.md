# Remaining work plan (2026-12-05)

Goal: finish everything still open without breaking what works. Built from CLAUDE.md "still open"
items and the plan files in `docs/`.

## Safety rules for every phase
1. **One phase = one version branch.** Finish, test and release a phase before the next one starts.
   A phase that needs new data rules or touches the wire bumps the version (1.6.8, 1.6.9 …).
2. **Gate before each commit:**
   - `flutter analyze` on the changed files has no new errors;
   - `flutter build bundle --debug --target-platform windows-x64 --asset-dir <temp>` passes
     (catches the `Pages/` vs `pages/` double-import);
   - the tests for that area pass, plus always `sandbox/lan_*_test.dart`, `outbox_rebuild_test`,
     `stock_lan_fixes_test`, and the School + madrassa suites;
   - no test that passed before now fails (keep the "known failures" list below up to date).
3. **LAN messages, event names, ACKs and who-uploads stay unchanged** unless the phase says so.
   A new field must be one older builds ignore.
4. **Nothing is deleted.** Data repairs are once-per-PC flags with a report and mark records
   instead of removing them. Each repair has a test against a copy of real Hive data.
5. **Pilot first:** a release goes to one branch (all of its PCs together), runs one clinic day,
   and then goes everywhere.
6. Madrassa stays off-limits except for the exceptions listed in CLAUDE.md.
7. Each phase ends with a Progress note here and in CLAUDE.md.

---

## Phase 0: secure what exists (1.6.7, no new features)
- Review and commit the uncommitted 1.6.7 work in small commits: roll numbers, card camera and
  reader, `lan_server.dart`, pubspec, archive (§4z), guide PDF.
- Run the full gate. Write down the exact list of known failures (baseline).
- Install 1.6.7 on the **server PC** plus one desk branch. Collect after 30 min and after a full
  day: `gmwf_perf.log`, `gmwf_sync.log`, `gmwf_crash.log`.
- **Done when:** everything committed and pushed to `1.6.7`, the logs are collected and the
  baseline is written down.

## Phase 1: check in the real app what was built (no code unless a bug is found)
Order it by risk. Each item gets a short "seen working / bug" note.
1. Server freeze fix: read the server logs (freeze ratio, longest block, queue size).
2. LAN clinic day: tokens → doctor → prescription → dispenser → stock agrees on both screens.
3. Uploads: the status pill, the backlog shrinking, the `[CloudUsage]` lines.
4. Patients, users and employees: edits and deletes stay done across 2 PCs.
5. Dual-token switch reaching the desks; requests matching on 2 HQ PCs.
6. Madrassa daily log saving on a phone; guardian portal; fee dialog.
7. Hardware: WhatsApp send, receipt printer, real CNIC card (webcam and phone), biometric device.
8. PDFs printed: School receipt, fee slip, report card; madrassa reports; prescription.
- Bugs found here are fixed first, as 1.6.7 patch commits, before Phase 2.
- **Done when:** every item is marked and no open item is "broken".

## Phase 2: decisions from the user (no code)
Answer before the phases that need them:
1. Two patients with one serial: how should the cloud keep both? (Phase 4)
2. School admission fee: yes or no, and how much?
3. Dark-mode contrast: whole app or School only?
4. Wheat icon: add through `tokens.json`, or Material `restaurant_rounded`?
5. Login page making a profile from a matching employee: keep or remove?
6. `serviceAccountKey.json` in the biometric installer: drop it?
7. Staff duty points plan: go ahead?

### Answers (user, 2026-12-05)
1. Same token number: the user asks how it can happen at all (number = date + camp/branch +
   shift + 3 digits). Measured on this PC's copy: **2,850 of 5,742 tokens are marked
   "collision"** (mostly Sep–Oct 2026), and the samples are mostly the SAME patient stored twice
   ("Wahid / Wahid", "sajjad / sajjad ahmad"), plus old-format numbers without camp/shift
   ("010426-004"). 308 numbers are held by 2+ different patient ids. A real same number can only
   come from two PCs issuing while they cannot reach each other (LAN down); the per-PC offline
   number blocks were made to prevent that. → No cloud redesign. New Phase 4 item: find why
   repeat saves of one token get marked "collision" and clean up the false marks (never delete:
   merge into one token, keep both copies' data). Probe: `sandbox/token_collision_probe_test.dart`.
2. School admission fee: none for now.
3. Dark-mode contrast: whole app (stays as built).
4. Food icon: wheat → add through `tokens.json` + generator (Phase 7, also fixes the guard test).
5. Login page building a profile from a matching employee: **remove** → done (step 4.6 of
   `login_page._fetchUserDataFromFirestore` removed; a sign-in with no account ends as "not
   set up", admin creates it). Related, NOT changed (ask): `_resolveRoleFromMap` step 3 still
   guesses the role of an EXISTING account with a vague role ("staff") from a matching employee.
6. `serviceAccountKey.json`: user "attendance must keep uploading, do what is better" → **dropped**:
   both installers exclude it and delete the copy older installers left (`[InstallDelete]`).
   Without it `hidden_force_uploader` already falls back to the app's own upload
   (`SyncService.triggerUpload(force: true)`); the Python route also wrongly marked failed
   batches as uploaded. The fingerprint engine never used it. Key stays on the dev PC only.
7. Staff duty points: on hold.
- Madrassa "Report Saved" dialog exception added to CLAUDE.md (user allowed).

## Phase 3: security (1.6.8)
- Rotate the Meta WhatsApp token (user does it in Meta); remove it from `constants.dart`.
- Passwords: store only the hash in Firestore. Add a one-time cleanup that removes the plain field
  only after a hash exists. Test sign-in offline and online on two PCs before the cleanup runs.
- Biometric: drop `serviceAccountKey.json` if the user agrees (decision 6).
- **Risk:** sign-in. Pilot on one branch for one day.
- **Done 2026-12-05:** WhatsApp token removed from `constants.dart` (7c16eea); the unused Cloud API
  service sends nothing without one. The old token is still in the git history: revoke it in Meta.
- **Password map (2026-12-05, read-only audit):**
  - Hash = plain SHA-256, no salt (`LocalStorageService.hashPassword`).
  - The plain password goes to Firestore on almost every user save: `sanitizeForCloudUpload` keeps
    `password`, so every `save_user` upload (sync_service, LAN server uploader, server page) sends it.
    It is also in Hive (`local_users`, `offline_pw__*`, `app_settings.user_data`, `sync_queue`), in
    secure storage without DPAPI, and in LAN `save_user` messages (plain `ws://`), kept 7 days in
    `lan_event_log`.
  - Every sign-in path already accepts the hash, so the plain copy is not needed to sign in.
  - Traps: where only a hash exists, `saveLocalUser` / `saveCredentials` / `downloadUsers` write
    '112233' as the password AND overwrite the hash; admin edit without a new password saves '112233';
    settings (online) and the madrassa guardian override set `password` without a new hash (the OLD
    password keeps working).
  - Back doors in sign-in: '112233' accepted when any plain password exists; the stored hash itself
    works as a password; any password works on a record with neither field; hard-coded master-admin
    passwords; '123456' / 'admin123' in branches management; 'admin1122' admin gate; delete-account
    tries default passwords against Firebase.
  - Shown to admins: the user edit dialog pre-fills the real password; the madrassa enrollment
    dialog can reveal the guardian's password.
- **Proposed order (each its own commit, pilot first):**
  A. Keep the hash right: every password change writes a new hash; never write '112233' over a
     real hash. (No sign-in change.)
  B. Stop sending the plain password: strip it from cloud uploads and LAN messages; stop pre-filling
     it in edit dialogs. Sign-in keeps working through the hash.
  C. Remove the back doors (needs the user's yes per item: some people may sign in that way today).
  D. One-time clean-up removing the plain field from cloud user documents, only where a hash exists.
  E. Later: salted slow hash (needs a migration at each user's next sign-in).

## Phase 4: data correctness (1.6.8 / 1.6.9, one item per commit)
Each one gets a test written first that shows the bug.
1. Payroll: a fixed payout id per employee + month (no double payout from two offline PCs);
   reversing a payout also reverses its expense; refresh the advance balance after repayments.
2. Branch settings reaching the desks: move doctor approval, donation box, food details policy,
   madrassa mode and session timings into `BranchDeskSettings`, the same way as dual token.
   Uses the existing `branch_settings_changed` event (no new event).
3. Inventory: one expiry format on save (readers keep accepting all three); the edit sheet cannot
   rename a batch into another medicine; the stale-batch check in `inventory.dart`
   `_applyEditMedicine`; a "merge two records" action done as movements (never editing a figure).
4. Requests: the status check ignores case and spaces; no Gujrat fallback (ask for the branch).
5. False "collision" copies (answer 1). User: the new serial (date + camp + shift + number) stops
   new ones; merge old copies that are exactly the same. **Done (local) 2026-12-05:**
   `lib/services/token_duplicate_merge.dart`, runs 2 min after every start. Merges only copies
   with the same branch + number + person + medicines (incl. timing / days) + dispense status +
   CNIC + patient id; blank-name copies join by entryUid. Copies go to `local_entries_merged`
   (mergedInto / mergedAt), then leave the token box; the kept copy only gains missing fields.
   **Extended (user: "Yes, merge those too"):** copies of one visit where some are "not
   dispensed yet" and another is "dispensed" merge too; the kept copy takes the dispense fields
   (dispensedAt / By, deductedBatches, stockMoves, "completed") and uploads again. Cancelled /
   reversed vs anything else stays apart.
   On this PC's data: **1,137 copies merged into 138 tokens** (5,742 → 4,605), ~1.2 s, second
   run 0 (the kept copy was already the dispensed one in every case here, so none re-uploads).
   Tests: `sandbox/token_duplicate_merge_test.dart` (12), real-data run
   `token_duplicate_merge_real_data_test.dart`.
   - Left as they are (need a decision): ~290 same-person groups with another CNIC (often
     child vs guardian) or other medicines, and 50 really different people under one
     old-format number.
   - Not done: the CLOUD still holds each copy as its own document (HQ counts stay high), and
     `local_prescriptions` / the archive boxes may hold copies too.
6. **Dispense check (user, 2026-12-05):** for every dispensed token, compare what the doctor
   prescribed with what stock actually lost, so wrong deductions are visible.
   - Expected = each prescription line converted to units with the SAME rule
     `StockActions.dispense` uses (lines × days, syrup = bottles, quantity-only items as
     written), plus the automatic extras listed separately (envelope, empty bottle, drip set,
     cannula, syringe / needle).
   - Taken = the dispense movements of that token in the stock book (`StockMoveKind.dispense`,
     movements carry the token).
   - Flags: **taken more** / **taken less** than prescribed, **taken twice** (two dispenses of
     one token), **taken but not prescribed**, **dispensed with no stock movement**, **short**
     (not in stock, already noted by the dispense).
   - Where: a read-only "Dispense check" screen (day / branch, filter "only problems", click a
     row → prescription vs movements side by side) and a line in the weekly stock check. Runs on
     the server PC (fullest data) and HQ. Never changes stock: a wrong deduction is corrected by
     a person with a normal stock correction.
   - Also the proof for the LAN fix: after it, the check must show no "taken twice" from replays.
   - Test first with made-up tokens for every flag, then on a copy of real data.
- **Risk:** stock and payroll. A real-data copy test for each, then a pilot branch.

## Phase 5: speed and quota (1.6.9)
- Q4: skip uploads that did not change (extend the CloudDb fingerprint to batches).
- Count the direct SDK writes in the usage meter (login, stock, biometric).
- Server jobs (L1), using the Phase 0 / 1 logs: `_downloadTodayTokens`, the 15-minute sweep,
  `purgeClientDispensaryQueue`.
- Users list (L7); archive as a lazy box with a key index (saves memory).
- **Gate:** the bench tests and the perf log ratio, not just the feel.

## Phase 6: screens left unfinished (1.7.0, look only)
- Office: `employee_form_sheet`, `employee_detail_page`, the duty pages, dialog batches A5 / A6 / A8.
- Dispensary: weekly stock report screen, quarantine list screen, cannula size picker.
- `TAB-001` on printed labels; photo viewer on staff, employee and user photos.
- Madrassa daily-log student card restyle (needs a user exception first).
- **"Report Saved" dialog (user, 2026-12-05, screenshot):** one shared look for the app-wide
  `widgets/file_action_helper.dart` and the madrassa copy in
  `madrassa/utils/madrassa_report_helper.dart:1764` (madrassa: look only, user exception
  2026-12-05). Now: plain caps text buttons, the whole path in a grey box, and an Urdu name
  inside the path flips the line's order. New: success icon + title; the FILE NAME as the main
  line (Urdu shown right-to-left on its own, never mixed into the path); the folder small below;
  buttons Open file (main), Show in folder, Copy path, Close; same on phones ("Report Generated"
  with Share). Theme tokens, Material Rounded icons via GIcons.
  **Done 2026-12-05:** `lib/widgets/file_saved_dialog.dart` (`FileSavedDialog.show`), used by the
  madrassa report save. The "saved" dialog existed only there; `file_action_helper` is a
  different sheet (WhatsApp / Open / Folder / Print) and is unchanged. Folder and PDF icons are
  Material Rounded (GIcons has none; regenerating waits for the wheat icon). Test:
  `sandbox/file_saved_dialog_test.dart` (2). Not seen in the running app.
- Medicine icons and the Settings › Appearance page; Add Medicine "Stock month" in proforma.
- **Rule:** look only. Any logic change in a screen goes to Phase 4 or 5 instead.

- **See also** `UX_LOADING_MESSAGES_PLAN_2026-12-07.md` for loaders, messages, dialogs, dropdowns and long lists across the app.

## Phase 7: clean-up and tests
- Fix or update the old failing tests so the baseline is zero: stock_ledger, proforma_medicines,
  prescription_integrity, doctor_panel_update_survival, stock_sync_and_report (hang),
  stock_wipe (compile), zkteco_recent_filter, gmwf_ui guard (decision 4).
- Remove the unused old Dart biometric reader code.

## Phase 8: new features (each after a user go-ahead)
- **Task marking system and yearly increment (user, 2026-12-08: put it in the plan; no longer on hold).**
  Full rules and build steps: `STAFF_DUTY_POINTS_PLAN_2026-11-30.md`. In short:
  - Tasks are **assigned** to each user (by their upper management; the Chairman assigns the HQ Manager's).
  - The user **marks** each task done.
  - Upper management **verifies** every marked task: approved = counted as done; not approved
    (rejected, or never checked) = not counted. Nothing is approved automatically.
  - Users are **told plainly** in the app that these tasks decide their yearly increment (performance).
  - **Increment told to users:** 10% at 95% of tasks done, rising over the last 5% to 20% at 100%
    (96% = 12, 97% = 14, 98% = 16, 99% = 18, 100% = 20), as decided on 2026-11-30.
  - **To confirm with the user before building:** the 2026-11-30 decision also gives 10% from 90%
    to 95% and 0% below 90%. The 2026-12-08 wording says "10 percent on 95". Is 90–94% still 10%,
    or 0%?
  - Order: after Phases 0–7, or earlier if the user says so. Build steps 1–6 of the duty plan, one per commit.
- Tesseract with Urdu for CNIC names.
- WhatsApp Business Cloud API (server side only, after Phase 3).

---

## Known failures (baseline, measured 2026-12-05 on commit 23e2c7b)
- `sandbox/stock_ledger_test.dart`: 13 pass, 2 fail.
- `sandbox/proforma_medicines_test.dart`: 2 fail.
- `sandbox/doctor_panel_update_survival_test.dart`: hangs (stopped after 10 min).
- `sandbox/app_theme_selection_test.dart`: 5 pass, 3 fail.
- `test/stock_wipe_test.dart`: 1 fail (does not compile).
- `test/zkteco_recent_filter_test.dart`: 3 fail.
- `sandbox/stock_sync_and_report_test.dart`: hangs (from earlier notes, not re-run).
- Now passing (was listed as failing): `sandbox/prescription_integrity_test.dart` (16 pass).
- Gate set (must stay green): all `sandbox/lan_*_test.dart`, `outbox_rebuild`, `stock_lan_fixes`,
  `madrassa_roll_numbers`, `card_photo_reader`, `ramadan_year_and_scan`,
  `server_entry_lookup_index`, `dispensary_archive`: 64 pass, 1 skipped.

## Progress
- 2026-12-05: plan written.
- 2026-12-05 Phase 0 (code part done): analyze has no errors (infos only); build bundle check
  passed; gate tests green. Committed and pushed to `1.6.7` in four commits (44889df LAN server
  saves one at a time, 38e4835 madrassa enroll + roll numbers, 51ed979 CNIC reader + ML Kit
  package, 23e2c7b guide + plan). Waiting on the user: install 1.6.7 on the server PC + one
  branch, then send `gmwf_perf.log`, `gmwf_sync.log`, `gmwf_crash.log` (after 30 min and after
  a full day).
- 2026-12-05 Phase 1 started with this PC's own logs (the server PC's logs have not arrived;
  the Desktop copies are the old pre-fix server logs from 12-04 11:19):
  - Fixed: desk connection pill → "setState() called during build" (gmwf_crash.log 12-04
    14:03 / 14:34). An expired quota pause was cleared inside build() and changed watched
    notifiers. `QuotaService.clearDailyResetPause` now changes them after the frame (a new
    pause in the same frame wins). Test `sandbox/quota_pause_build_test.dart` (2).
  - Watch: stock upload "Quota exceeded" every ~30 s in gmwf_crash.log (12-04 12:32–15:47,
    `StockCloud.uploadPending`). The 1.6.7 commit (14:46) already guards this (pause check,
    late errors handled, one sync-log line per 10 min); no entries after 15:47. Confirm on the
    server PC log.
  - Seen once, harmless: bonsoir MissingPluginException after a hot restart (dev only).
  - **Open, important:** this dev PC ran as the LAN server on 12-04 15:00–18:00 (debug build)
    and froze 304 s / 409 s / 755 s per hour, longest 148 s, always during desk re-send bursts
    (save_entry / save_prescription / dispense_completed). That is after the 1.6.7 index fix,
    and `lan_server.dart` (save one at a time) was saved at 15:47, so it may already have been
    running. StallProfile timed out every time, so the slow function is not named. Next:
    benchmark the server's incoming handler on a copy of this PC's Hive data
    (`GMWF_BENCH_HIVE`) to name it, before touching more code. After 18:00 and on 12-05: only
    3 startup stalls (~2 s, box opening).
  - **Freeze measured (2026-12-05)** on a copy of this PC's data (benches
    `sandbox/lan_burst_real_data_bench_test.dart`, `sandbox/lan_queues_probe_test.dart`; user:
    the desks freeze too, not only the server):
    - Not the cause: the storage functions. 60 tokens replayed in 0.64 s (save ~4 ms), 150 OLD
      re-sent messages in 1.1 s (~7 ms each), token lists 4–65 ms, compaction ≤ 0.26 s.
    - The cause is a re-send loop. On 12-04 ~14:00 this PC queued 4,799 messages
      (`realtime_outbox`: ~1,600 tokens × entry / prescription / dispense, dated Dec 2025 → Dec
      2026). The server parked 5,577 of them (`lan_unsaved_messages`, all "TimeoutException
      after 25 s", parked 15:00 / 16:00 / 17:00 = the freeze hours). Nothing was ACKed, so the
      desk re-sent 250 every 2 s, and the server forwarded them to every desk again (its
      memory of forwarded messages, `_maxRoutedTracked`, is smaller than the backlog) → every PC
      saved thousands of old tokens and redrew its screens.
    - Why a year of tokens: `SyncService._pushUnsyncedEntriesToLanServer` limits old tokens to
      100 per pass and skips > 60 days, but a token with `pendingSync: true` (piles up while the
      cloud quota is used up) or without a created date skips BOTH rules.
    - Why every save timed out: before 44889df the server started all incoming saves at once,
      each with its own 25 s limit counted from arrival; thousands at once all overran. 44889df
      (one at a time, limit counted from its turn) removes that part.
    - Proposed fix (LAN-side, needs the user's go-ahead): (1) the desk push loop puts every old
      token (by created date OR dateKey) under the 100-per-pass limit, pending or not, and sends
      no old tokens while its outbox already holds ≥ 250 unACKed items; (2) the server does not
      forward tokens older than 2 days to the other desks (it still saves, ACKs and uploads
      them; desks get today's tokens from the catch-up as now); (3) a one-time clean-up of the
      parked box on the server is NOT needed: once saves succeed, the 60 s retry empties it.
  - **Fixed (user: "Yes, fix it", 2026-12-05)** — rules in `lib/realtime/lan_old_token_rules.dart`:
    (1) desk push loop: a token's age is its created time, else its date key / serial (undated
    tokens used to count as new); every old token (> 48 h), pending or not, counts against 100
    per pass, counted only when it is really sent; no old tokens while the outbox holds ≥ 250
    (`RealtimeManager.outboxWaitingCount`); (2) LAN server: token messages (entry /
    prescription / dispense) for a day more than 2 days back are saved, ACKed and uploaded but
    not forwarded to the desks; a message carrying stock movements (`stockMoves` /
    `deductedBatches`) or with an unreadable day is forwarded as before. Message format,
    events, ACKs, order and who uploads are unchanged. Tests: `sandbox/lan_old_token_rules_test.dart`
    (9); `lan_missed_forward_test` and `lan_token_protocol_test` used fixed November serials and
    now use today's date. 18 LAN / outbox / push / quota test files: 76 pass. Build check passed.
    Not yet seen on real PCs: the existing backlog (thousands per PC) drains at the outbox's
    250 per 2 s now that the server saves one at a time; watch `realtime_outbox` shrink and the
    perf log on the server and one desk. All PCs of a branch must be updated together.
  - Still needs the user: server PC logs, clinic-day LAN check, hardware, printed PDFs.
- 2026-12-05 later (all pushed to `1.6.7`; none seen in the running app yet):
  - 58da9c0 version "v1.6.7" under the GMWF name (home, school, server sidebar, office boy, module
    wrapper). `gmwf_ui` is not under git: its `AppSidebarHeader.version` change lives on this PC only.
    Desk placement still to decide (user).
  - 7c16eea WhatsApp token removed from the source (user: revoke it in Meta).
  - a0a50b9 window comes to the front when restored from the taskbar; second launch hands focus to
    the running copy. Not checked on a real PC (no desktop tests on the user's PC, user 2026-12-05).
  - Phase 3 (security) paused by the user; password audit + order A–E are in Phase 3 above.
  - Requests "not appearing": they were in Jalalpur (user checked Gujrat). Still fixed on the way:
    61e5bf7 status checks ignore case / spaces, Med Inventory approve skips edits whose batch is gone;
    77bd315 requests and decisions upload before everything else and are never backlog.
  - 06bb147 Update Stock edit sheet: "Ask to delete this batch" (delete_medicine request, approval
    hides the batch in that branch / camp only); approving an edit changes only quantity and expiry
    (name / form / strength / codes come from the batch); request panel compares only Quantity and
    Expiry, one "Uploaded" row, plain dates; Dispensary › Patients passes the role, so HQ Manager /
    Chairman get Edit / Delete (the module never passed it); edits / deletes store the person's name.
  - f0530d0 donation delete of a cloud-listed donation really deletes (it said "deleted" and did
    nothing); donations toolbar buttons one size; Patients list one row per patient; categories only
    Zakat / Non-Zakat / GMWF, Karachi Rs 20 = "Standard" app-wide.
  - **Measured on this PC's patients box (copy, `sandbox/patient_duplicates_probe_test.dart`):**
    1,575 records = 991 patients. 485 patients stored twice (dashed + plain CNIC key), ~70 Karachi
    patients also under token numbers (`011026-HAJI-030`). Status field: Zakat 1,109, none 191,
    completed 233, pending 6, waiting 2, skipped 1, Non-Zakat 28, GMWF 5.
  - **Waiting on the user's go-ahead:**
    (a) patient clean-up rule (user): keep only records with gender AND (CNIC or guardian CNIC);
        phone / blood / age optional. On this PC: 11 of 991 removed (10 Gujrat, 1 Karachi), history
        kept, through the normal delete (shared deleted list).
    (b) one CNIC rule (user): CNIC always stored with dashes (`99999-9999999-9`); records saved
        without dashes are converted; one record per patient (copies joined, blanks filled, the
        other copies moved to an archive box, never erased). Needs: which key / patientId stays
        (tokens and prescriptions point at it), cloud documents, all PCs together.
    (c) madrassa: the same student listed twice (e.g. Muhammad Hassan twice in the monthly report)
        and Gujrat students showing in Karachi. User asked to fix these properly (madrassa
        exception to record in CLAUDE.md when started).
- 2026-12-05 evening (none seen in the running app yet; see CLAUDE.md §4zz-d):
  - Add Medicine looks like Update Stock (shared `stock_kpi_tile.dart`); Med Inventory "HQ tools"
    bar with one "Clean up ▾" menu; approved edit requests SET the quantity (`setApprovedQuantity`).
  - Desk status names the offline side ("This PC has no network" / "can't reach the server PC" /
    "Internet: …"); connection notices; shared dialogs / empty states / "More ▾" menu button.
  - Branch desk settings (doctor approval, donation box, food details, madrassa mode, session
    timings) reach the desks like dual tokens. Payroll: one payout per employee per month.
    Cloud quota: LAN server uploads a token once dispensed (or after 10 min still), unchanged
    documents skipped. Simpler bar charts. Finance Overview redesign. Wheat icon from tokens.
  - Guardian portal (phones): fee payments are now downloaded for the child; an offline read is no
    longer counted as a real read; the child's record is re-read every 30 min; holidays use the
    folded branch name (they could be wiped on the phone); stock following no longer starts on
    guardian / madrassa / school / donation / dasterkhwaan / welfare roles; "Last updated · Pull
    down to refresh" bar with offline / server busy warnings. Main remaining cause: desk entries
    made after the daily cloud limit reach parents the next afternoon. Test
    `sandbox/guardian_portal_freshness_test.dart` (13).
  - `test/add_medicine_page_test.dart` fixed: uploads suppressed, saves wait outside the fake
    clock, Express flow moved to `test/add_medicine_page_express_test.dart` (a leftover Hive
    write lock from the first test blocked it). Add Medicine no longer needs Firebase started to
    save (offline preview / tests). `test/office_modules_order_test.dart` fails on files not
    changed today (baseline).
  - Data merges: dry-run numbers in `docs/DATA_MERGE_PLAN_2026-12-05.md`; real runs still wait for
    the user's go-ahead.
- 2026-12-08 Phase 6 re-checked against the code (see CLAUDE.md §4zz-i): already done = weekly stock report + quarantine list (dispensary Report screen), Add Medicine "Stock month", office boy + kitchen on the ERP kit, desk screens on theme colours; no label printing exists for `TAB-001`. Done today = madrassa daily log on theme tokens, photo viewer on register / user detail / employee detail / employee form, the three plain Office dialogs on `GmwfDialog`, cannula size picker (`sandbox/cannula_size_test.dart`, 6). Still open (files held by another session): madrassa dashboard / guardian / report card colours, medicine icons in Settings › Appearance, tags on the inventory phone cards. Not seen in the running app; not committed.

- **2026-12-08 (later):** Phase A5 (ratchet test with real limits), I (892 silent catches -> logQuiet), B-D (43 screen loaders name what loads), empty states, E (84 dialogs, 45 dropdowns to the shared ones), F (two long lists lazy), G (SyncStateChip built, placed on expenses only) done; Log out button red; guardian calendar shows what is missing per day; Appearance overflow fixed. Open: H (ask the user), J (guides), dropdowns that need a hint / validator in GmwfSelect, upload tag on the other screens, small inline spinners. Details: workspace CLAUDE.md section 4zz-j. Not committed; not seen in the running app.
