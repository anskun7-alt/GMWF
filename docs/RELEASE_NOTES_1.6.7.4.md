# GMWF 1.6.7.4 (patch 4 of 1.6.7) — Release notes

Date: 9 December 2026 · Branch `1.6.7` · Follows 1.6.7.3 (same day, not published on its own).
Everything in `RELEASE_NOTES_1.6.7.2.md` and `RELEASE_NOTES_1.6.7.3.md` is included.

**Update all PCs of every branch** (LAN server first, then every desk) BEFORE the deleted
patients are restored.

## Short text for the update notice
> Restored patients stay restored: an old delete waiting on any PC can no longer remove them again.

## Restored patients stay restored
- On 8 Dec about 100 patients restored on 7 Dec were deleted again: deletes made on 7 Dec were
  still waiting on another PC and were sent after the restore.
- Every patient delete now carries the time it was made (queue item `deleteMadeAt`, LAN message
  `deletedAt`; older desks: the message time).
- Before a delete is sent to the cloud (normal PCs and the LAN server), the patient's cloud
  record is checked. A delete made **before** the record was restored (`restoredAt`) is dropped,
  never sent. A delete with no known time is dropped too when the record was restored.
- A LAN server or desk that receives such an old delete keeps the patient and does not put it
  on its deleted list.
- A delete made **after** the restore still works as before.
- If the cloud cannot be reached, the delete waits and is checked again (never sent blind).

## After every PC is updated
Patients › All Branches › **Restore deleted** (senior account, internet): untick "Adults only",
"Tick all shown", reason, Restore. Updated PCs take the patients back on their next download
or over the LAN.

## New-look installer
- Windows 11 style (Inno Setup 7) that follows light / dark mode, GMWF stone backgrounds and a matching title bar.
- Sharper transparent logo, gold step timeline, Rub el Hizb pattern and version pill in the sidebar; larger headings, gold-accented cards and a success badge.
- Same steps and same safety as before (records never touched, app closed during the update).

Tests: `sandbox/stale_patient_delete_test.dart` (8).
