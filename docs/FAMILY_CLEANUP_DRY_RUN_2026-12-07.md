# Family clean-up: dry run and cause (2026-12-07)

Staff report: reception search by CNIC shows one person as both Adult and Child, and children
whose "guardian" is themselves. User: remove orphan "child" records in all branches; new rule
against the same name twice in one family. **Nothing has been removed yet** — this is the dry run.

Numbers come from COPIES of this PC's Hive files (dev PC, all branches downloaded):
`sandbox/family_cleanup_dry_run_test.dart` (counts), `sandbox/family_case_probe_test.dart`
(every record of given CNICs). Other PCs hold different data (see "Caution").

## 1. New rule (built)
Two people on one CNIC can never have the same name (two children, or a child and the adult).
Names compared with `LocalStorageService.normalizeNameKey` (case / spaces ignored, Urdu kept).
`lib/services/family_name_rules.dart` (`FamilyNameRules.findClash`), used by:
- Reception › Register Patient (`patient_register.dart`): warning, form stays filled.
- Patients › Edit details / Add child (`users.dart`): error in the dialog.
- Patient file edit (`patient_detail_screen.dart`) and approval of a patient edit request (`request.dart`).
- New child records arriving from LAN / cloud (`saveLocalPatient(isFromSync: true)`): a NEW
  same-name child is not stored (records already on a PC are not touched).
- `PatientRepair` no longer rebuilds a child whose family has no adult on the PC, nor a
  same-name child; `repairPatientIdentityCorruption` (every 6 h) no longer copies a CNIC-key
  record into a same-name `_child_` copy.
Tests: `sandbox/family_name_rules_test.dart` (11). Only EXACT names are caught: "m shaheer" /
"shaheer" / "m shahir" or "Almas" / "Almas Rafiq" still pass.

Also: Patients (Dashboard) shows **Registered** (dd-mm-yyyy) in the panel and the table
(from ≥ 980 px). Field: `registeredAt`, else `createdAt`; "—" when none. Records rebuilt by the
old repair carry their first visit's time there.

## 2. Dry run (this PC, nothing changed)
1,557 patient records, 460 of them children.

| Branch | Children | No adult in family | No guardian CNIC | Same name as adult | Same name as sibling | Total to move |
|---|---:|---:|---:|---:|---:|---:|
| Gujrat | 251 | 225 (218 made by the repair) | 0 | 11 (3 by repair) | 0 | 236 |
| Karachi | 175 | 131 (49 by repair) | 5 | 18 | 0 | 154 |
| Sialkot | 19 | 5 | 0 | 4 | 0 | 9 |
| Jalalpur Jattan | 15 | 4 | 8 | 0 | 0 | 12 |
| **All** | **460** | **365** | **13** | **33** | **0** | **411** |

- 270 of the 411 were made by the one-time `PatientRepair` (`recoveredBy: patient_repair_v1`).
- 136 of the 411 are 18 years or older ("child" here means anyone on someone else's CNIC:
  wives, mothers).
- "No guardian CNIC" are test / dummy records (`00000-0000000-0_child_new`, `…_child_token_…`).

Samples: Gujrat `34201-0873614-5_child_shaheer` / `_child_mshaheer` (no adult on this PC),
`34201-7854419-2_child_almas` (Gujrat, 30 y), `10006-1100236-6_child_hadia` (same name as adult),
Karachi `02112-0261111-1_child_maryam` (no adult).

## 3. Caution before the real run
- **"No adult" depends on the PC.** This PC has no adult record for "shaheer" or "almas", but the
  Gujrat reception PC does (the staff photos show both adults). A per-PC run would remove
  different children on each PC. The list must be decided ONCE from the fullest data (cloud, or
  the branch LAN server PC) and then sent to every PC.
- Most of the 365 are real children with visits whose adult never registered as a patient. They
  stay in the medical history, but reception must register them again — and the form then asks
  for the adult first.

## 4. How the real run would work (needs the user's yes)
One list of ids (decided from the fullest data) → each id goes on the shared deleted list
(`DeletedRecords` patient, cloud `app_config/deleted_patients`), so every PC drops it on its
next download and LAN / uploads never bring it back; the local copy MOVES to
`local_patients_merged` (`mergedRule: family_cleanup_v1`). Tokens, prescriptions and visits are
not touched. `PatientRepair` already skips deleted ids. Choices:
- **A** only same-name-as-adult + same-name siblings: 33 here (safe).
- **B** A + orphans made by the repair: ~300 here.
- **C** everything listed: 411 here.

**User's choice (2026-12-07): A.** Built as a button, not an automatic job: Patients ›
Record health › "Same name in family" › **Clean up** (senior roles). It lists this PC's
same-name children first; each is MERGED into the person it repeats (`PatientManage.mergeInto`,
rule `family_cleanup_v1`): copy kept in `local_patients_merged`, missing details go to the kept
record, this PC's tokens of the child are pointed at the kept person (`patientIdBeforeMerge`),
then the normal delete puts it on the shared deleted list (all PCs, history kept). Safe on any
PC: it only acts when the adult / older sibling is on that PC. Not run yet.

## 5. Staff error or app error? (the "almas" and "shaheer" cases)
Evidence (this PC's tokens and records):
- CNIC 34201-0873614-5: tokens "m shahir" 5 y (19-03-2026, another user), "m shaheer" 5 y
  (10-11-2026), "shaheer" 5 y (12, 23, 24, 25, 30-11-2026, Sadia Amir). Each token already
  carried a `_child_` id. The same boy was registered three times with different spellings. The
  "shaheer · Adult · 5 yrs" record is a 5-year-old saved as the CNIC's adult (not on this PC).
- CNIC 34201-7854419-2: "Almas Rafiq" 30 F (28-10 and 02-11) with son "M Rehan" 3 y; then
  "almas" 30 F, born 10-12-1995 (20-11) with son "rehan" 4 y; on 07-12 an adult "almas" and
  "rehan" got tokens again. Same mother and son, registered 2–3 times.
- On this PC all five of these child records were made by `PatientRepair` on 02-12 and 05-12
  from tokens (`recoveredBy`, audit action RECOVER by "system"), then uploaded.

Verdict: **both**.
- Staff: registered the same people again under new spellings instead of selecting them from
  the search.
- App: (1) no check for the same name in a family (now added, exact names only); (2) the form
  silently makes every second person on a CNIC a "child", even a 30-year-old; (3) "a child needs
  an adult" made staff save a 5-year-old as the CNIC's adult; (4) `PatientRepair` rebuilt
  children from tokens on PCs that had no adult and uploaded them to all PCs, and the 6-hourly
  identity repair could copy an adult-key record into a same-name child (both now blocked).
- Not proven from this PC: who first saved "almas" as a child on 20-11 (the reception PC's own
  data would show it).
