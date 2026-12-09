# GMWF 1.6.7.2 (patch 2 of 1.6.7) — Release notes

Date: 9 December 2026 · Branch `1.6.7` · Follows the 1.6.7 release of 4 December (commit 04a386d).

**Update all PCs of a branch together** (LAN server first, then every desk). Several fixes below
change how PCs talk to each other and to the cloud; a mix of old and new builds can undo them
(for example, an old PC can hide restored patients again).

## How patches work from now on
- Small fixes ship as patches of 1.6.7 instead of a new version: 1.6.7.2, 1.6.7.3, …
  (in the code: `version: 1.6.7+2`; GitHub release tag `v1.6.7.2`).
- PCs on 1.6.7 see 1.6.7.2 as an update by themselves. It is still the full installer
  (Windows apps cannot swap only the changed code), downloaded in the background, resumed after
  a dropped connection, then installed after a short notice.
- The app shows its version as "v1.6.7.2".

## Short text for the update notice
> Deleted patients can be restored, patient families are cleaner, desks and the LAN server no
> longer freeze on old-token re-sends, requests are never lost, stock expiry by month with batch
> merge, automatic task points, and many smaller fixes. Update all PCs of a branch together.

---

## Patients
- **Restore deleted patients:** Patients › "Restore deleted" (senior roles; All Branches = every
  branch) brings patients back from the cloud on every PC, with their history. Other PCs accept
  the restored patient once they run this patch.
- A stored record with no real name ("Unknown Patient") no longer blocks Register.
- One name per family: two people on one CNIC never share a name; a clear warning on Register
  with "Change name" / "Use this patient".
- A family member aged 18+ saved as a child counts as the family's adult; "Make the adult" button.
- Patients screen: visits, last visit, record health, merge two records, move to a family,
  Excel export.
- Never builds a login from a matching HR employee record.

## Desks, LAN and sync
- The LAN server and desks no longer freeze on a re-send loop of a year of old tokens.
- Requests and request decisions upload first and are never parked or dropped; approving needs a
  certain branch (no Gujrat fallback).
- Duplicate token copies of one visit are merged on start (copies kept, nothing deleted); made-up
  ids no longer create new copies.
- Branch records are kept under one key and merged with the cloud, never replaced.
- Desk status says whether this PC, the server PC or the internet is the problem.
- Windows: restoring from the taskbar brings the window to the front; a second launch focuses the
  running copy.

## Dispensary
- Stock expiry by month (01-MM-yyyy) with a month picker; merge two batches of one medicine;
  "No expiry" batches flagged.
- An approved edit request sets the shelf quantity.
- Restock message opens Med Inventory on that medicine; doctor windows share one design and show
  the reserved figure.
- Old visit history (older than 6 months) opens from the archive on demand.

## Tasks, office, madrassa
- Tasks: one screen; points shared equally across the day's tasks; increment from the year
  score; My tasks on every desk; salary card with base salary and potential increment.
- Madrassa: automatic roll numbers, enroll dialog redesign, Quran lines from daily logs, students
  who left hidden from the right date.
- Shared calendar, clock, dropdowns and dialogs; dates dd-mm-yyyy; leave for several days.

## Security
- The installer no longer ships `serviceAccountKey.json` and removes old copies.
- The WhatsApp access token was removed from the source.

## Not checked
- Not yet seen on the server PC or across several PCs; watch one clinic day after the update.
