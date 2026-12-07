# Duplicate records: audit and merge plan (2026-12-05)

User (2026-12-05): merge the duplicates first so no data is lost, checking their history;
check how the app registers, saves and searches patients, users, employees, students,
guardians and teachers so daily work keeps running; then the patient clean-up and the one-CNIC
rule; madrassa duplicates and branch leaks too.

Numbers below come from COPIES of this PC's Hive data (probes in `sandbox/`:
`patient_duplicates_probe_test.dart`, `people_duplicates_probe_test.dart`,
`madrassa_dup_cases_probe_test.dart`). Other PCs hold different data: every step runs a dry run
on each PC first.

## 1. What was found

### Patients (991 patients in 1,575 records)
- 485 patients stored twice: dashed CNIC key (`99999-9999999-9`) + plain key (`9999999999999`).
  **Cause:** `LocalStorageService.repairMissingPatientData` (~12452, runs about every 6 hours via
  `healLegacyHistoricalData`) rewrites each adult's `patientId` to plain digits
  (`resolveIndividualPatientId` → `_cleanId`) and writes a SECOND copy under that plain id
  (line ~12492). The token screen folds them back for its own branch only; the repair makes them again.
- ~70 Karachi patients also under token numbers (e.g. `DDMMYY-HAJI-NNN`). **Cause:** an old token with
  no `patientId` uploads a patient profile with id = the token serial (`sync_service.dart` ~3255,
  `server.dart` ~6329); the download keeps that id as the key.
- 233 "completed", 6 "pending", 2 "waiting", 1 "skipped" in the category field. **Cause:**
  `PatientRepair` recovered children take the token's `status`; `token_screen._healPatient`
  copies a token's status when the patient's is blank.
- Risky existing tool: Data clean-up `_performMerge` queues `delete_patient` for the old spelling;
  the deleted list holds every spelling, so the merged patient reads as deleted on every PC.
- Where things point at a patient: tokens use plain `patientId` (adults) / `_child_` id; prescriptions
  plain CNIC. Most readers compare with dashes stripped, so one record per patient keeps them linked.
  A few readers do an exact key get on the plain id (`enrichRawDocs`, `branches_providers` ~931,
  `FirestoreService.saveEntry` ~175, staff link) — they must try the dashed key too.

### Madrassa students (176 records)
- **One Gujrat student (roll 32) enrolled twice on 31 Aug** (06:57 and
  12:45), two ids. BOTH have daily-log days (21 and 6): the fee of each copy is counted from its
  own days, hence Rs 2960 vs Rs 3000. Cause: no duplicate check at enrolment (roll check only
  since 2026-12-04; nothing on name / guardian / CNIC / phone).
- **A Gujrat student (roll 33) also saved under Karachi** with branchId karachi (same id,
  updated 12-03); all 36 log days are in Gujrat. Cause: `cacheStudent` stamps the branch it is
  given (screen / guardian branch) onto the student and the cross-branch fallback in
  `getStudentCached`; uploads then write it under that branch. Also `sanitizeBranchId` falls back
  to Karachi on the LAN-server upload and the structure sanitizer.
- Madrassa settings records (`<branch>__config__current`) sit in the students box, one under
  another branch's key.
- Everything else points at a student by its id: day-log entries (per day, per id), fee payments
  (`Y_M_<id>`), biometric credentials, guardian `studentIds`, queued uploads.

### Users (logins) and employees
- Users: each account is kept under 4 keys on purpose (uid, `user:uid`, `user:email`,
  `user:username`) — not duplicates. True duplicates (two uids for one person: offline `local-…`
  uid then a real one; no CNIC check at registration) still to be counted.
- **Risk found:** `repairAndSanitizeLocalAccounts` (runs at start, every 12 h) sets every account
  that has a role back to active (undoes revoke) and deletes keys it does not know (also the
  offline password keys).
- Employees (80): no duplicates on this PC. **Risk found:** `deduplicateEmployeeRecords` runs after
  every employee download and joins employees with the SAME NAME across all branches, then deletes
  the other one permanently in the cloud. Two people with one name become one.

## 2. Plan (in this order; each step: tests, dry run on copies, numbers to the user, then real run)

### Step A — stop making new duplicates (code only, no data changed)
1. Patients: `repairMissingPatientData` never writes a second copy and never changes a stored
   patient's id; the patient record's id is its key (dashed CNIC / `_child_` id).
2. Patients: a token without `patientId` never uploads a patient profile under its serial.
3. Patients: a token's state is never copied into the patient's category.
4. Patients: Data clean-up merge stops queueing `delete_patient` for duplicate spellings.
5. Employees: the automatic same-name join stops (a join needs the same CNIC digits, same branch);
   nothing is deleted permanently — the other copy is archived.
6. Users: the account repair keeps revoked / deleted states and stops deleting unknown keys.
7. Madrassa: writing a student keeps the student's own branch (the screen's or guardian's branch is
   used only when the student has none); the cross-branch lookup is read-only; enrolment warns on
   the same name + guardian name / guardian CNIC / phone in the branch.
8. Exact readers of a patient id try the dashed key as well.

### Step B — merge what is already doubled (nothing erased; copies kept in `*_merged` boxes)
1. **Patients** (once per PC, `patient_merge_v1`): per patient (same patientId / CNIC digits):
   keep the dashed-CNIC key, the newest value of each field, blanks filled from the other copies;
   category from a real category of any copy, else none (Karachi: Standard). Other copies move to
   `local_patients_merged`. The kept record is uploaded; the cloud copies under plain / serial ids
   are marked `mergedInto: <kept id>` (never `delete_patient`) and downloads skip them. Tokens and
   prescriptions are not rewritten (they already match with dashes stripped).
2. **Patient clean-up** (user's rule: gender AND (CNIC or guardian CNIC)) — after the merge, so a
   copy that had the gender is not lost. List shown first; normal delete keeps history.
3. **Madrassa students:** duplicates proposed by same name + guardian name in a branch, shown for
   approval (siblings share a guardian, so never automatic). Merge keeps the active copy with more
   days; the other's day entries move to the kept id (same day in both: the entry with more marks;
   leave histories joined); fee payments, guardian `studentIds`, biometric links follow; queued items
   of the old id are cleared; the old record is archived and its cloud document marked
   `mergedInto`. Branch-leak copies (same id in two branches): keep the branch that holds the logs,
   remove the other key here and its cloud document in the wrong branch (marked, not erased).
4. **Users / employees:** report true duplicates (same CNIC / e-mail under different uids or ids)
   and anything the old same-name join tombstoned; merge only by hand with the user.

### Step C — one CNIC rule (user): CNIC saved with dashes
- New and edited records save the dashed form; plain values are converted during the Step B merge.
- Search accepts both forms (already true in most searches; checked by tests).

### Step D — daily-work checks (tests before release, then one clinic day)
- Receptionist: find by dashed / plain CNIC, by guardian CNIC, child of a guardian, after a merge.
- Token issue, doctor, dispenser, patient history open the merged patient with all visits.
- Madrassa: daily log, monthly report and fees of a merged student show all days; branch lists
  show only that branch's students.
- Users sign in online and offline after the account-repair change; revoked stay revoked.
- All PCs of a branch updated together.

### Step E — madrassa: lines, hidden statuses, transfers, double saves (user, 2026-12-05)
Probe: `sandbox/madrassa_lines_probe_test.dart` (copies of this PC's data).
1. **Quran lines are wrong (cause found).** The total shown is `prevHifzLines + student.currentLines`,
   and `currentLines` is a running counter: each day's log stores
   `currentLines = (yesterday's counter, from the cached student) + today's new lines`. When the
   cached counter is old or 0 (download of an older copy, another PC / phone, a copy under another
   branch) the counter starts again from a low number. Real days: 106 → 47, 92 → 18, 151 → 71 → 23.
   Before September the log held each DAY's lines in `currentLines` (20–100 per day, not a running
   total), and those days were never added up: two hifz students show 5,760 and 6,912 (their lines
   from before joining), while their daily lines here add up to roughly 1,200–2,500 more — close to
   the full 8,640. The student with roll 15 shows 21 because his counter restarted on 1 Dec (it was 106
   on 23 Oct).
   **Fix:** one rule (`MadrassaHifzProgress`): lines memorised here = the sum of each day's new lines
   from the logs (`sabakLines`; days from before September: that day's `currentLines`), across all
   branches (logs are found by student id), capped at 8,640; total = that + `prevHifzLines`. A student
   with status "Hifz completed" always shows 8,640. All screens and PDFs that use 8,640 read this rule
   (daily log, student list, profile, overview, progress, report card, monthly report, PDFs). The
   running counter is still written as before (older builds read it) but no screen trusts it.
   Shown to the user first: per student, old figure → new figure, before it goes live.
2. **Left / dropped / expelled / archived / hifz-completed students** are not listed in the daily log or
   the monthly report (from the date they left; a month with a payment still shows), and are listed in
   the Students screen under their status. Check every status the status menu can set is in
   `MadrassaFeeLogic.leavingStatuses` (expelled / kicked out is not yet).
3. **Student in another branch without a transfer** (the roll-15 student under Karachi): on this PC he is
   only under Gujrat, so the Karachi copy comes from another PC / the cloud — the same cause as the
   roll-33 student (Step A.7: a write stamps the screen's or guardian's branch onto the student).
   Fixed by Step A.7 and cleaned by Step B.3.
4. **Transfers keep study progress:** today a transfer copies the student record but the days stay
   under the old branch, so the new branch counts from the stale counter. With rule E.1 the lines
   follow the student by id. The transfer also keeps sabki / manzil para, qaida lesson, program and
   `prevHifzLines`, and writes a history line (from → to, lines at transfer). The old branch's cloud
   document is marked `transferredTo` instead of being deleted (nothing is deleted).
5. **Double saves cost cloud quota:** each daily-log save also writes the student's counter straight
   to the cloud AND queues it (`madrassa_local_storage.dart` ~2348 and ~2435); patients are uploaded under
   two ids (Step B.1); the account repair and the patient repair rewrite unchanged records every 6–12 h.
   Rule (as for stock, §4v): never write a record that has not changed, one upload path per change.
   Each is counted with the `[CloudUsage]` lines before and after.

## 3. Defaults to confirm
- The student enrolled twice: keep the active copy (21 days) and move the 6 days of the
  pending copy into it.
- The student saved under two branches: Gujrat (all his days are there); the Karachi copy is removed.
- Same day in both copies of a student: keep the entry with more marks.

## Progress
- 2026-12-05: audit done (three read-only audits + probes on copies). Plan written. Waiting for the
  user's go-ahead on Step A.
- 2026-12-05: Step E added (Quran lines cause found, hidden statuses, transfers, double saves).
- 2026-12-05: **Step A done in code** (user: "Yes, start both"): A.1 patient repair writes no second
  copy; A.2 token uploads use `patientId` only and never a token number
  (`PatientRecordRules.isTokenNumber`); A.3 token states never become a category
  (`isPatientCategory`, token screen heal + PatientRepair); A.4 Data clean-up merge archives old
  spellings in `local_patients_merged`, no `delete_patient`; A.5 employee same-name join no longer
  automatic (`byHand` only, same CNIC + branch, archive in `local_employees_merged`); A.6 account
  repair keeps revoked / deleted states, removes only alias copies of repaired accounts, skips
  unchanged writes; A.7 madrassa writes keep the student's own branch
  (`MadrassaLocalStorage.ownBranchFor`), removed duplicate keys fill blanks first, enrolment warns on
  a likely same student (`MadrassaStudentMatch`); A.8 exact patient lookups try every spelling
  (`PatientRecordRules.patientFor`). Not seen in the running app.
- 2026-12-05: **Step E.1 started:** `models/madrassa_hifz_progress.dart` (rule + cached per-box sums).
  Old → new on this PC: roll 7 5,760 → 8,433, roll 6 6,912 → 8,112, roll 15 21 → 754; nazra
  unchanged. Wired: student list (cell, sort, card bar, progress dialog), profile page, overview
  (progress dialog, Overall / Daily / Weekly / Monthly). **Still to wire:** progress view,
  parent report card, daily log card ("Hifz complete" badge), monthly report, report PDFs
  (`madrassa_report_helper` 776 / 1248). Tests: `sandbox/data_merge_step_a_test.dart` (12).
- 2026-12-05: **Step E.1 done:** the rest is wired too — progress view, parent report card
  (estimate, pace, month gain, completion), daily log (row total, "Hifz complete" badge), monthly
  report, report helper (month lines + both PDFs), overview today list and pace, student list pace
  (`MadrassaHifzProgress.recentPace`: new lines of the last 4 weeks ÷ days). Build check passed;
  madrassa tests pass. Not seen in the running app.
- 2026-12-05: **Step E.2 done:** daily log and monthly report already hid left / dropped / archived
  / finished students (since 2026-12-03). Fixed: "Hifz completed" saves `hifzCompletionDate` but the
  rule read `hifzCompletedDate`, so those students vanished from every PAST day and month too; now
  `MadrassaFeeLogic.leftOn` reads the current status's own date first (an old `leftDate` from before
  a re-join no longer wins). The daily log list uses the same rule (`isOnRollOn`). Monthly report no
  longer lists "pending" (not approved yet) students unless paid. Students screen unchanged (all
  statuses listed). Probe: `sandbox/madrassa_status_probe_test.dart` (counts only). 3 tests added.
- 2026-12-05: **Step E.4 done** (user: "yes do them all"): `utils/madrassa_transfer_rules.dart`.
  A transfer keeps program / class / nazra / `prevHifzLines` / qaida lesson / hifz dates (a blank
  or lower value from the screen never wins), adds ONE history line (`type: branch_transfer`, from →
  to, lines at transfer, latest sabki / manzil para) with no status, and the old branch's cloud
  document is MARKED `transferredTo` (`mark_madrassa_student_transferred`), never deleted. Queued
  uploads of the old branch copy are dropped. Downloads / the live listener skip a marked document
  and move the local copy to the new branch (`rehomeMovedAwayLocal`); a `mergedInto` copy goes to
  `local_madrassa_students_merged`. Guardian download follows `transferredTo`. Lines follow the
  student by id (rule E.1). Status menu history shows "transfer".
- 2026-12-05: **Step E.5 done:** daily-log save no longer writes the student's counter straight to
  the cloud; one queued `update_madrassa_student` to the student's OWN branch, and only when the
  counter really changed (the student cache is not rewritten either when unchanged). Patient
  repairs: ids are compared as the same patient (`samePatientId`, dashed = plain), an identical
  child copy is not rewritten, and the identity repair only sets an id the base repair agrees with.
  On a copy of this PC's data the two repairs swapped the id of **60 visits** back and forth on
  EVERY run (child id ↔ adult CNIC); the identity repair's second run still changed 120 visits
  before this fix; now the second run changes 0 / 0 / 0 (the first run on a PC still settles 8
  patients, 269 visits and 9,888 prescriptions once, on this PC only, nothing uploaded). Legacy heal writes its flags only once; `markUploaded` skips synced records.
  Patients under two ids are only fixed by the B.1 merge. `[CloudUsage]` today on this PC
  (before the fix is live): madrassa students 12, madrassa daily logs 2, fee payments 13, users 5.
- 2026-12-05: **Step C done (new / edited records only):** `PatientRecordRules.dashedCnic` (13
  digits in any typing, Urdu digits too → `99999-9999999-9`; anything else unchanged).
  `saveLocalPatient` saves CNIC / patient CNIC / guardian CNIC dashed. Search finds both forms
  (test). Stored records are NOT converted here: that is part of the B.1 real run.
- 2026-12-05: **Step B dry runs** (copies of this PC's Hive files; probe
  `sandbox/data_merge_dry_run_probe_test.dart`, env `GMWF_MERGE_HIVE`; counts only):
  - **B.1 patients:** 1,606 records = 1,027 patients. **544 patients are stored under 2+ keys**;
    628 keys would move to `local_patients_merged`; 56 kept dashed keys do not exist yet (made by
    the merge); 3 merged patients get their category fixed. Key shapes: 478 dashed + plain, 44 plain
    + token number, 10 plain + 2 token numbers, 7 dashed + plain + token number, 5 others. Left
    alone: 0 groups with a deleted copy, 1 token-number record with no CNIC, 6 other keys.
  - **C (in the same run):** 20 records still hold a CNIC without dashes after the merge; 276 single
    records hold a token state (completed / waiting …) as category — it is moved to
    `statusWasTokenState` and the category left empty.
  - **B.2 clean-up (after the merge):** 35 patients fail the rule — 8 no gender, 27 no CNIC and no
    guardian CNIC. By branch: Karachi 11, Jalalpur Jattan 15, Gujrat 7, Sialkot 2.
  - **B.3 madrassa:** 101 student records, 100 ids. **1 branch leak** (one key under a branch with
    0 log days, removed here). **1 proposed duplicate** (2 ids, both with days): 6 day entries move
    to the kept id, 5 of them on days both copies have (entry with more marks kept), 0 fee records.
    13 settings records sit in the students box, 7 under another branch's key (left alone).
  - **B.4 users / employees (report only):** 386 user keys = 97 accounts; 0 accounts share a CNIC
    or e-mail with another uid; 0 offline twins. 80 employees, 0 share a CNIC; 18 ids on the deleted
    list, 0 of them with the same name still here; 0 copies in `local_employees_merged`.
    Nothing to merge by hand on this PC.
  - **What the real runs will do (NOT started; nothing in the app calls them):**
    - `PatientMerge.runOnce(approved: true)` (flag `patient_merge_v1`, once per PC): every copy of
      the 544 patients goes to `local_patients_merged` (with `mergedInto`); the kept record (dashed
      key, newest value of each field, blanks filled, real category) is saved and uploaded
      (`save_patient`); the cloud documents under the other spellings / token numbers are marked
      `mergedInto` (`mark_patient_merged`), never deleted; then every remaining record's CNIC fields
      get dashes and token states leave the category (each changed record uploaded once). Tokens and
      prescriptions are not rewritten. Downloads / LAN skip `mergedInto` copies.
    - `PatientMerge.runCleanup(approved: true)` (after the merge): each failing patient copied to
      `local_patients_merged` (`removedBy: patient_cleanup_v1`), then the normal delete that keeps
      the medical history.
    - `MadrassaStudentMerge.fixLeak`: the wrong-branch copy archived in
      `local_madrassa_students_merged`, removed here, blanks of the kept copy filled, its cloud
      document marked `transferredTo` the kept branch.
    - `MadrassaStudentMerge.mergeStudents` (per pair, user approves): day entries of the other id
      move to the kept id (same day: more marks wins, leave histories joined), fee records move (a
      month the kept id has stays; the other goes to the archive), guardian `studentIds` and local
      biometric links follow, the other record archived and its cloud document marked `mergedInto`.
      Its old day entries stay inside the cloud day documents (not shown: no student record).
  - Tests: `sandbox/data_merge_steps_ce_test.dart` (13), `sandbox/data_merge_step_b_test.dart` (11).
    Not seen in the running app.
