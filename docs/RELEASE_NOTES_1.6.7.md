# GMWF 1.6.7 — Release notes

Date: 4 December 2026 · Branch `1.6.7` · Follows 1.6.6.

**Update all PCs of a branch together** (LAN server and every desk), as with every release.

These notes cover **everything since the 1.6.6 release**: the work already committed on the
`1.6.6` branch (PDFs, WhatsApp, inventory, madrassa, requests, Ramadan, users, server dashboard,
biometric devices, installer…) and the new work in 1.6.7 (server freeze fix, caching, Firestore
quota, history archive).

## Short text for the update notice
> Faster desks and server with far fewer freezes, lower cloud usage, a reworked inventory,
> WhatsApp sending of prescriptions and receipts, madrassa fee and daily log fixes, CNIC camera
> reading for Ramadan, and old visit history moved to an archive (nothing deleted).
> Update all PCs of a branch together.

---

## 1. Speed and freezes
- **LAN server freezes fixed.** For every incoming prescription or dispense, the server searched
  the whole token history (60,000+ tokens), up to twice. Freezes lasted up to 75 seconds, and
  desks kept re-sending what the frozen server could not confirm. These searches now use an
  index: same matches, milliseconds instead of a full walk.
- **Desk queues** (receptionist list and shift counts, doctor queue, dispenser queue) read only
  the tokens near today, shared between screens: about 1.2 s → 18 ms per refresh at 60,000 tokens.
- **Token screen:** "does this patient already have a token today?" read the whole history up to
  4 times while drawing the buttons. Now reads today's tokens only (about 980 ms → 7 ms).
- **Hybrid:** the "ready to dispense" count reads only days near today, and the screen no longer
  asks the cloud for a branch name it already knows.
- **Office:** daily attendance and payroll use a shared date / month index instead of going
  through every attendance record of every employee for each employee. Totals are unchanged.
- **School:** opening a record no longer walks the whole collection; lists refresh once per
  burst of changes instead of once per record.
- **Madrassa:** the daily log month view reacts only to changes in that month, once per burst
  (the cause of the guardian portal freeze).
- **Branch patient records:** local rows show at once, cloud check runs in the background
  (one branch 3.1 s → 0.3 s; all branches 16 s → 0.14 s).
- **Themes are built once and reused** (the app had become slow everywhere after the theme
  change, because every refresh rebuilt the whole theme).
- **Photos** are shrunk in the background when picked (a large photo froze the screen ~0.7 s).
- **Stock:** a LAN stock update no longer rewrites batches that did not change.
- **Console logging** of LAN messages is off by default; a busy console could hang the app.
- Freezes are measured on every PC in `gmwf_perf.log`, with labels for what was running.

## 2. Firestore quota (free plan)
- Login records are written once per user, device and day (were about 4 cloud operations on
  every app start).
- "All branches" patient records keep the branch list for 6 hours instead of re-reading it for
  every day shown.
- Biometric device status is written only when it changes (at most hourly).
- Downloaded user accounts are no longer uploaded again on every PC every day.
- While the daily limit is used up, uploads wait quietly instead of retrying every second.
- **New:** each PC counts its cloud writes by type and writes a summary to `gmwf_sync.log`
  every hour (`[CloudUsage] …`), so we can see exactly what uses the quota.

## 3. History archive (new)
- Tokens and prescriptions older than about 6 months that are already uploaded move to separate
  archive storage on each PC (on first start, then monthly). **Nothing is deleted.** Patient
  history, the doctor's past visits, dashboards and reports read both main and archive storage.

## 4. Dispensary and inventory
- **One stock figure everywhere:** doctor and dispenser of the same branch / camp always see the
  same stock. Stock changes only through recorded movements, each applied once. The doctor
  sees what is really available (on shelf minus today's prescriptions not yet given).
- **Med Inventory reworked:**
  - one row per medicine and expiry month, batches of one medicine sorted together;
  - warning tags "Entered 2×", "Empty batch", "n batches", and a "To check" filter;
  - batch window: in stock, expiry ("Jun 2029 (in 30 mo)"), and a full history of what happened
    (added, given to patient, corrected, counted, returned — with who and which token);
  - asks before adding the same medicine, quantity and expiry again within 12 hours.
- **Month-wise stock book** and **Medicine ledger** with Month-wise / Medicine-wise views;
  dispensed medicines now show correctly; "Stock month" when adding stock.
- **Add-medicine wizard:** choose only the type (Tablet, Syrup, Injection…); the barcode is given
  automatically. No custom barcodes and no prices on the forms.
- **Barcodes shown as `TAB-001`**; typing or scanning "001", "1", "TAB-001" or "tab 001" all work.
- **Proforma per branch:** HQ shows / hides medicines per branch; branches can request a hidden
  medicine from HQ; all kept in the audit.
- **Packaging:** 1 envelope per patient and 1 empty bottle per syrup are taken from stock
  automatically on dispense.
- **Infusions:** each infusion takes 1 drip set + 1 cannula automatically; syringes only for
  injections.
- **Nebulization:** one item for the doctor; Ventolin and saline taken as bottle fractions.
- Catalogue fixes: Paracetamol injection vs infusion, Ceftriaxone 1 g / 500 mg, Panadol 500 mg,
  Antacid (Similone) vs Trisil, no "Standard" dose.
- Medicine icons coloured by form; New / Classic icon style.
- Doctor list grouped by source and kind (Consumables / Injectables / Dressing), no "Tab." prefix.
- Approving an old edit request no longer creates an empty batch when the batch is already gone.
- "Request approved / rejected" notice no longer repeats on every reconnect.
- **Dual-token switch** set by HQ now reaches the desks (the vitals token button hides / shows
  without a restart).
- **Hybrid desk layout:** three columns on wide screens, two stacked panes on medium, tabs on small.
- Desk header: one connection pill (local server + cloud + waiting count) and a tidy ⋮ menu.

## 5. WhatsApp and PDFs
- **WhatsApp button works from Windows desks:** prescriptions and donation receipts are sent as a
  PDF. The button shows the WhatsApp logo and is disabled when there is no phone number. You
  confirm the person and number; the app opens the chat, attaches the PDF and sends it.
  The greeting never goes without the PDF.
- A small on-top note shows each step ("opening the chat", "attaching the PDF — please wait",
  "Sent") and tells you which keys to press if something needs you.
- Other reports open the chat with the PDF attached for you to send.
- **Prescription PDF redesigned** in GMWF colours: patient card, diagnosis box, medicines with
  form and dose, timing pills, "Suggested Lab Tests", correct Urdu (right-to-left), real branch
  helpline.
- **Donation receipts:** GMWF colours, and a new **receipt printer** option (80 mm / 58 mm rolls),
  remembered per PC.
- One PDF style for the whole app (Inter font, Urdu support).

## 6. Madrassa
- **Fee counting fixed:** nothing is asked or charged on leave, holidays, Sundays or closed days;
  counts can no longer go above the working days ("Msg 28/26"); leave counts for attendance,
  uniform and reply; PTM rules fixed (last reschedule wins).
- Small leftover charges now clear; a month with no records charges nothing; left / dropped
  students are not charged from their leaving date.
- **Fee dialog redesigned:** summary tiles, "Record a payment" with a preview of which months it
  covers, and "Why this amount" for each month.
- **Daily log saving fixed:** saving no longer waits for the internet; unsent fields are never
  dropped; unsaved ticks are kept as drafts when leaving the screen; the screen says when a day is
  saved but not uploaded yet.
- **Leave history:** every request, approval and decline is kept, with a History view.
- Monthly and individual report PDFs in the new GMWF style.
- **Guardian portal:** one top bar, desktop side menu, Quran card first, cards fill the window,
  freeze fixed.
- Student photos: small copies for lists, tap to view full size, replace by camera or gallery.
- Teachers stay in their own branch; edits and deletes stick. Edit Teacher dialog redesigned.
- Config page layout and overview page rebalanced; quick links to profile, report card and fee ledger.

## 7. Office, staff and users
- **Payroll board** figures now match the payout (pay was pro-rated twice before); correct loan
  instalment; "Salary Rate" shows the current salary; PAID only for payouts not reversed.
- **Salary change trail:** reason and start date asked for each change; history shows old → new
  and who changed it; future-dated increments wait for their date.
- **Loans:** repayments taken from salary are recorded properly and undone if the payout is reversed.
- Staff attendance edits now upload; an unsent change is no longer undone by a download.
- Office dialogs restyled; dates typed day-first (dd-mm-yyyy) everywhere.
- **Users:** tick boxes with bulk revoke / restore / change branch / delete; Change branch and
  Delete buttons in the panel; restore a deleted user; clear names instead of "Unknown".
- **Users and employees are kept separate;** a suggestion helps link them by hand when wanted.
- Deleted or edited employees, users and patients no longer "come back" from another PC.
- Settings › Account: name and email edited directly on the card; profile photo viewer.

## 8. Patients and requests
- Patients: Urdu names and siblings kept correctly; a child is never shown with the father's
  name; BP like 90/50 shown LOW, not HIGH; a one-time repair restores lost details.
- Senior roles can edit, add a child, remove from family and bulk delete (reason required);
  medical history is always kept.
- "All Branches" patients list now shows patients (it showed 0).
- **Requests** now match between PCs of the same account; new and decided requests no longer go
  missing past 100 per branch.
- Token uploads: tokens are marked uploaded only with proof; a one-time repair re-uploads ones
  wrongly marked.

## 9. Welfare (Ramadan Rations & Libaas)
- Entries are kept per **Hijri year** (Ramadan 1448); the same person may register again in another year.
- **CNIC reading:** USB scanner, paste, card photo, **live camera** and **barcode / QR**; a
  "Check the card details" step before anything is filled in. Phones read the card barcode.

## 10. Dasterkhwaan and donations
- Office-boy food tokens upload reliably and show on other devices; upload status strip with
  "Upload now"; history fetches older days from the cloud.
- Food log and stock screens redesigned.
- Donations toolbar fits smaller screens; Share Receipt redesigned.
- Change Password no longer gets stuck without internet.

## 11. Server PC, biometric devices and installer
- **New server dashboard** in the Office ERP style: connected desks, upload queue and health at a glance.
- **Biometric devices redesigned:** one reader PC per branch, device clock set automatically,
  devices retired (never deleted), duplicates merged, branch and camp shown by name.
  Only Admin / HQ / Server roles can change devices.
- **Upload backlog fixes** and a status pill showing "↑ Uploading n" / "↓ Downloading …".
- **Installer:** GMWF look, 64-bit and 32-bit versions, and the app **starts automatically when
  Windows signs in**.
- **Master inventory reset and cloud clean-up** tools for HQ, and an executive branch switcher.

## 12. Guides
- Inventory and role guides in English and Urdu, in the official GMWF PDF style; Jalalpur Jattan
  sample data guide.

## 13. Stability
- A doctor never sees a prescription that was not written for this token.
- Several screens that went to Safe Mode are fixed (Branches management, Med Inventory requests,
  Dasterkhwaan stock).
- Branch and facilities screens simplified.
- Madrassa ERP redesign with theme colours, top-branch spotlight and monthly report actions.

---

## Not yet checked
- Not yet run on the real server PC or across several PCs. After updating, send the server PC's
  `gmwf_perf.log` after one clinic session to confirm the freezes are gone.
- WhatsApp sending, receipt printer and CNIC camera reading not yet tried with the real app /
  device / card.
- Details and test lists: `docs/CACHE_AND_QUOTA_PLAN_2026-12-04.md` and `CLAUDE.md` §4d–§4y.
