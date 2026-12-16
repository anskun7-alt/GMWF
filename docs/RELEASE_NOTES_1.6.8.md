# GMWF 1.6.8 — What is new, and what the older version did not have

16 December 2026. Compared with 1.6.7 (last build 1.6.7.6, 14 December).

**Update all PCs of a branch on the same day, the server PC first.** Older versions skip the new parts.

## Reception and families

- **Change a CNIC in one place.** Before: no way to say where each child or the spouse goes. Now: Fix family asks who moves, who stays, what happens to the spouse, and what to do when the CNIC is already used.
- **The spouse shows in the Fix family tree**, with the children saved on the spouse's CNIC. Before: only the people on the opened CNIC.
- **"Edit family" button** in the family list. Before: you had to open one person first.
- **Husband, wife and their children are one family** on every screen, whoever you search. Before: it depended on whose CNIC you searched.
- **Patient still has medicine?** Ask for an injection only, or an emergency visit with the reason. Before: one request for everything, and medicine could be given twice.
- **A CNIC change by a manager also needs approval.** Before: it was saved at once from the Edit window.
- **The same person saved as adult and child is joined automatically** (a copy is kept). Before: by hand only.

## Doctor

- **Allergies and long-term illnesses.** Before: there was no place for them. Now: the doctor adds them and is warned when a medicine matches.
- **For the whole family or some people:** each person is "Has it", "Immune" or "Not known". New.
- **Families sit together in the queue**, with a button to switch it off. Before: a plain list.
- **1 to 3 days also with an injection:** tablets for all the days, injections and drips for one day. Before: one day only with an injection.

## Dispenser and stock

- **"Requested +50"** shows stock somebody already asked for. Before: the same stock could be requested twice without knowing.
- **Shelf count** in the Medicine ledger: today's count beside the two before. Before: only in Excel.
- **New stock needs approval only in Gujrat**, and can be switched per branch. Before: every branch, always.
- **"Days given" is gone** from the dispense screen. The doctor's days are used.

## Managers and head office

- **Token exceptions per branch:** the doctor approves, no approval, or not allowed. Before: always the doctor.
- **Approvals show at once on the other desks of the branch.** Before: often only after a refresh.
- **Allergies, illnesses and the family** on the Patients screen. New.

## Updates

- **From 1.6.8 on, the app finds new versions by itself.** Before: it looked at a page that is closed to the public. PCs and phones on an older version need 1.6.8 installed by hand once.

## Fixed

- Money for 2 and 3 day visits was counted as one day in the branch summary.
- Tokens of one branch could be saved under another branch.
- The "has medicine" block stayed when the doctor changed the days.
- Fixing a family could lose the new CNIC holder, and was slow.
- The patient history kept only the first change of an edit.

## To avoid double entries

- Search the CNIC, then the phone, then the name before you press Register.
- Wrong CNIC, name or age? Correct it. Never register the person again.
- Press Issue once and wait for the number.
- Look for "Requested +50" before you add stock, and let one person enter each delivery.
- Never add stock to match the shelf: write the difference in Shelf count.
- "Not uploaded yet" is saved. Never enter it again on this or another PC.

## Files

- Windows 64-bit: `GMWF-v1.6.8-x64.exe`
- Android: `app-release.apk`
