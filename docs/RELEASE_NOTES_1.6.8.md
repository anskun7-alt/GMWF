# GMWF 1.6.8 — Release notes

Date: 16 December 2026 · Branch `1.6.8` · Follows 1.6.7.6.

**Update all PCs of a branch on the same day, the server PC first.** Older versions skip the new
parts (Change CNIC, family allergies, exceptions).

Staff guide (English and Urdu, with what to avoid): `docs/guides_1.6.8/WHATS_NEW_EN` / `_UR`.

## Short text for the update notice
- Wrong CNIC? Change it in Fix family: choose who moves, who stays, and what happens to the spouse.
- Doctors can add allergies and long-term illnesses, for one patient or the whole family.
- Husband, wife and their children show as one family, also in the doctor's queue.
- Medicine still left? Ask for an injection only or an emergency visit.
- Approvals show at once on the other desks.
- Avoid double entries: search CNIC, phone, then name before Register.
- Avoid double stock: look for "Requested +50" before you add.
- "Not uploaded yet" is saved. Never enter it again.

## Patients and families
- **Change CNIC** is done only in Fix family: each child on the new, the old or the spouse's CNIC;
  a CNIC already in use can be joined when it is the same person; the spouse link stays. The Edit
  windows at reception, on the Patients screen and in the patient file open the same window. It
  goes as a request and another person approves it.
- One family for both parents, the same on every screen. One spouse per person, one man and one woman.
- No token for a child until an adult is saved on the CNIC.
- The same name as adult and child on one CNIC is joined automatically (a copy is kept).
- Fixing a family is much faster, and no longer loses the new CNIC holder.

## Doctor
- Allergies and long-term illnesses: added and seen by doctors, with a warning when a medicine
  matches. For a family, each person is "Has it", "Immune" or "Not known".
- Families together in the queue, switched on or off per PC.
- 1 to 3 days also with an injection: tablets for all days, injections and drips for one day.
- Injections: how to give, body pictures, two in one syringe, no impossible pairs.

## Reception and dispensing
- Patient still has medicine: injection only, or an emergency visit with the reason.
- "Days given" was removed from the dispense screen; the doctor's days are used.
- Multi-day money is counted correctly in the branch summary.
- Tokens are kept in the branch their number belongs to.

## Stock
- New stock needs approval only in Gujrat (can be switched per branch).
- "Requested +50" shows what was already asked for.
- Shelf count: today's count beside the two before. It never changes the app figure.
- Deleting a batch asks what happened to the units; deleted batches stay listed.

## Managers
- Branches management › Token exceptions: needs the doctor, no approval, or not allowed.

## Still open
- Not yet seen in daily use across several PCs: watch one clinic day in one branch first.
- Old records filed under the wrong branch in the cloud are not cleaned yet, so some past-day
  counts on the dashboard are too high.
