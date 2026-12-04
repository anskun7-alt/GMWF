# GMWF 1.6.7 — Speed, Firestore quota and history archive

Date: 4 December 2026 · Branch `1.6.7` · Follows 1.6.6.

**Update all PCs of a branch together** (LAN server and desks), as with every release.

## Short text for the update notice
> Faster desks and server, fewer freezes, much lower cloud usage, and old visit history moved
> to a separate archive (nothing deleted). Update all PCs of a branch together.

## What changed

### Server PC freezes (LAN)
- The LAN server froze for up to 75 seconds while desks re-sent tokens, prescriptions and
  dispenses. For every incoming prescription or dispense it searched the whole token history
  (60,000+ tokens), up to twice. These searches now use an index. Same matching, same results.
- That also ends a loop: a frozen server could not confirm messages, so desks kept re-sending.
- Messages, order of handling and who uploads are unchanged.

### Desks (Receptionist, Hybrid, Dispenser, Doctor)
- Token screen: checking whether a patient already has a token today read the whole history
  up to 4 times while drawing the buttons. Now it reads only today's tokens
  (about 980 ms → 7 ms at 60,000 tokens).
- Hybrid "ready to dispense" count reads only days near today.
- Hybrid screen no longer asks the cloud for the branch name when the PC already knows it.

### Office, School, Madrassa
- Office: daily attendance and payroll no longer go through every attendance record of every
  employee for each employee (shared date / month index). Totals are unchanged.
- School: opening a record no longer walks the whole collection; lists refresh once per burst
  of changes instead of once per record.
- Madrassa: the daily log month view reacts only to that month's changes, once per burst
  (cause of the guardian portal freeze).

### Firestore quota (free plan)
- Login records are written once per user, device and day (were ~4 cloud operations on every
  app start).
- "All branches" patient records keep the branch list for 6 hours instead of re-reading it for
  every day shown.
- New: each PC counts its cloud writes by type and writes a summary to `gmwf_sync.log` hourly
  (`[CloudUsage] …`), so we can see what uses the quota.

### History archive
- Tokens and prescriptions older than about 6 months that are already uploaded move to separate
  archive storage on each PC (first start, then monthly). **Nothing is deleted.** History
  screens and reports read both the main and archive storage.

### Also in this release (from the work after the last 1.6.6 commit)
- Madrassa fee counting, leave history and PDFs; daily log saving fixes.
- Ramadan entries by Hijri year; CNIC reading by scanner, photo, live camera and barcode.
- Deletes / edits of employees, users and patients no longer "come back".
- Users: bulk actions, change branch, restore deleted user; photo viewer and picker.
- Payroll board figures match the payout; salary change trail; loan repayments from salary.
- Inventory batch dialog, add-medicine wizard by type, no prices; double-entry warnings.
- Dual-token switch reaches the desks; requests sync between PCs.
- Day-first dates everywhere.

## Not yet checked
- Not yet run on the real server PC or across several PCs. After updating, send the server
  PC's `gmwf_perf.log` after one clinic session to confirm the freezes are gone.
- Details and test lists: `docs/CACHE_AND_QUOTA_PLAN_2026-12-04.md` and `CLAUDE.md` §4t–§4y.
