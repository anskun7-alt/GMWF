# Stock audit plan (2026-12-11)

User, 2026-12-11: "we will do them all properly so that we always know where exactly the
medicines went and how many came as well … better audit, and in PDFs as well and everywhere".

## Why (what Gujrat showed)

- Vitamin B-complex: 800 entered on 1 Dec (user: 500 came), 22 counted as given, app 775, shelf 365.
- 471 of 478 December prescriptions in Gujrat are saved as **1 day**; dispensers give **1–3 days,
  mostly 1 or 2** (user). The stock takes off one day per patient, so every 2-day patient is
  half counted.
- 2–3 Dec: figures jumped on the LAN server (Omeprazole 513 → 913 …) with no entry anywhere.
  Base changes are now recorded (`StockBaseLog`, done 2026-12-11) but only on the PC where
  they happen.
- The wipe time was not kept on the HQ PC; deletions / wipes are only partly in the history.

## Rule for every part

Every unit that comes in or goes out has: **when, how many, which batch, who, why, on which PC**,
and shows up in the medicine history, the batch window, the day-wise / stock sheet / medicine
history downloads (Excel + PDF) and the branch audit screen. Nothing changes a figure without a
line. Old records are never rewritten.

## Parts

### 1. Days actually given (dispense screen)
- Dispense screen: "Days given" 1 / 2 / 3, starts at the doctor's days.
- Stock takes off per-day dose × days given (one rule: `StockMath.lineUnits`).
- Different from the doctor → short reason (list + free text), kept on the token
  (`daysGiven`, `daysGivenReason`, `daysGivenBy`). Money: see decision D1.
- Shown: token / patient visit, day-wise patient list ("2 days, doctor said 1"), PDFs.
- Per-medicine days (one medicine 2 days, another 1)? decision D1.

### 2. Delivery details on every addition
- Add Medicine / Update Stock / approved new stock: supplier, invoice or delivery-note number,
  date received, received by; optional photo of the note (decision D2).
- Kept on the restock movement (new optional fields, ignored by older builds) and the request.
- Shown in history, batch window, downloads; "Deliveries" list per month with totals per supplier.

### 3. Second check for large additions
- Branch setting (exists): "New stock needs approval". Add a threshold (decision D3).
- The approver sees the delivery details (part 2) and can correct the quantity before approving.

### 4. Shelf count (signed)
- Count screen per pool: list of medicines, counted figure typed, difference shown at once.
- Saved as one count session: who counted, who checked (decision D4), time, every line with
  app figure → counted figure and a reason for each difference.
- Applies `StockActions.setCounted` per line (one movement each, ref = session id).
- Count report PDF / Excel: what the app said, what the shelf had, the difference, reasons,
  signatures box.

### 4b. On-shelf record for the HQ Manager (user, 2026-12-11)
- Every shelf count (part 4) is kept for good and goes to the cloud, so the HQ Manager sees it
  from any PC: per branch / camp, per medicine, per count date — shelf figure, app figure at that
  moment, difference, who counted, reason.
- HQ Manager can also enter a shelf figure themselves (e.g. a count reported by phone, or HQ's
  own visit), marked "entered by HQ".
- Screen "On shelf" (HQ): all branches, latest count per medicine, shelf vs app now, change
  since the last count, history per medicine; Excel + PDF.
- D6 (user, 2026-12-11): a count is RECORD ONLY. The app figure changes only when the HQ Manager
  presses "Set to shelf figure" with a reason (one counted movement, ref = the count id), so a
  gap stays visible until someone explains it. This also changes part 4: the branch count no
  longer applies setCounted by itself.

### 5. Base changes reach HQ
- `StockBaseLog` lines (figure changed with no entry) also go to the LAN server and the cloud
  (one small document per day per pool, appended), so HQ sees the server's lines from any PC.
- Cloud writes kept low (one write per batch of lines, not per line).

### 6. Alerts
- HQ / branch manager notification when: a figure changes with no entry; a desk and the server
  differ by more than N units (decision D5); a count difference is above N; an addition is above
  the threshold without delivery details.

### 7. Wipes, removals, merges in the history
- Wipe: time, who, reason, every batch's figure before the wipe kept in the history (as one line
  per batch), sent to all PCs with the wipe itself.
- Remove batch / merge: already logged in `StockLog`; show them in the medicine history and
  downloads too.

### 8. Month close for stock
- After the month's count (part 4) a manager closes the month per pool: opening, in, out,
  corrections, closing, count difference, fixed for good (copy kept, like School fee months).
- A change dated in a closed month is refused (or booked in the open month, with a note).
- Month report PDF per pool.

### 9. Branch audit screen + downloads
- One list per branch / camp: additions (with delivery details), dispenses (with patient and days),
  edits, approvals / rejections, counts, merges, removals, wipes, figure changes with no entry.
- Filters: person, medicine, kind, date range, PC. Excel + PDF ("where every unit went").
- Same plain-words rule as `LedgerExport`.

### 10. Damaged / expired / lost stock through requests (user, 2026-12-11)
- New request "Remove from stock" with a reason picked from a dropdown: Damaged, Expired, Lost /
  missing, Returned to supplier, Other (text). Quantity, batch, who found it, optional photo.
- Goes for approval like new stock (second person); approving takes the units off as their own
  movement kind (`removed`, with the reason), never as a "correction".
- Every report and download splits the month into: **Came** (new stock) · **Dispensed** ·
  **Damaged / expired / lost** (by reason) · **Corrected** (edits, counts, figure changes with no
  entry) · **Deleted** batches — each with date, who asked, who approved, reason.
- Requests / approvals screen: one detailed card per request (what, how many, batch, delivery or
  reason, who asked, when) before Approve / Reject.

### 11. Checks and dropdowns everywhere in these forms (user, 2026-12-11)
- Every stock form: required fields checked before sending, plain error lines, choices as
  dropdowns (`GmwfSelect`) instead of free text where a list exists (suppliers, reasons, camps,
  batches).

### 12. Code tidy-up and overflows (user, 2026-12-11)
- Merge duplicate stock code (several add-stock / approve paths in inventory.dart, request.dart,
  inventory_update.dart, add_medicine_page.dart; unused old functions).
- Fix screen overflows: needs the screen names or screenshots from the user, plus a narrow-width
  render test per stock screen (320 / 400 / 1400 px).

## Order
1 → 2 + 3 → 4 → 5 + 6 → 7 → 9 → 8. All PCs of a branch must be updated together for 1, 2, 5, 7.

## Decided (user, 2026-12-11)
- D1: dispenser may give other days than the doctor; a reason is required and kept; stock takes
  off what was really given; money at reception stays as the doctor's days.
- D2: supplier, invoice / delivery-note number and received by are REQUIRED on every addition;
  photo of the note optional (kept on that PC, not uploaded).
- D3: EVERY addition needs approval (no threshold).
- D4: one person counts and signs; weekly reminder.
- D6: shelf counts are record only; HQ Manager decides "Set to shelf figure" (see 4b).
- Still open: D5 (alert thresholds and who gets them); per-token or per-medicine days (start
  with one figure per token).

## Decisions asked (2026-12-11)
- D1: days given different from the doctor — allowed freely with a reason? money for extra days?
  one days figure per token or per medicine?
- D2: delivery fields required or optional; photo yes / no (photos stay on the PC that took them
  unless told otherwise — cloud space and quota).
- D3: approval for all additions or above a number of units.
- D4: count signed by one person or counted by one and checked by another; how often.
- D5: alert thresholds and who gets them.

## Progress
- 2026-12-11: `StockBaseLog` (figure changes with no entry recorded per PC, shown in reports).
- 2026-12-11: day-wise download shows stock added / corrected.
- 2026-12-11: **Part 1 built** (not seen in the running app): dispense screen "Days given" 1 / 2 / 3
  (`DaysGivenPicker`, under Medicine duration in both layouts), starts at the doctor's days; another
  number asks for a reason (`askDaysGivenReason`), asked again at Dispense if missing. Stock check,
  quantities, Dispense button and stock movements use the days given; `daysOfMedicine` stays the
  doctor's (money, return rule). Token / dispensary record / LAN `dispense_completed` / cloud status
  carry `daysGiven`, `daysGivenReason`, `daysGivenBy`, `daysGivenAt` (`DaysGiven`,
  `lib/services/stock/days_given.dart`; older builds ignore them). Day-wise view tag + download
  column "Days of medicine given"; medicine history "Given to X (adult), 2 days (doctor wrote 1: …)".
  Test: `sandbox/days_given_test.dart` (3).
- 2026-12-11: **Parts 2 + 3 built** (not seen in the running app): every addition (Update Stock, Add
  Medicine) asks for delivery details first (`askDeliveryDetails`: supplier with suggestions,
  invoice / delivery-note number, received by, date received, note; photo optional, kept in box
  `stock_delivery_photos` on that PC) and ALWAYS goes as an `add_stock` request, for every role
  (`StockAddApproval.mustAsk` = true; branch switch shown as a fixed line). The request carries
  `delivery` + `deliveryPc`; the summary approvers read includes it. Nobody approves their own
  request (`isOwnRequest`, refused in `applyRequest`). Approved movements carry the request id in
  their ref, so reports find the request exactly: day-wise download column "Delivery (supplier,
  invoice, received by)", batch window "Delivery: …", medicine history line. Tests:
  `sandbox/stock_add_approval_test.dart` (+2, all pass).
- 2026-12-11: **Part 10 built** (not seen in the running app): batch window › "Remove damaged / expired" (`remove_stock_dialog.dart`): batch, reason (Damaged / Expired / Lost / Returned to supplier / Other), units (never more than the shelf), what happened, found by → `remove_stock` request (`StockRemoval`, travels like every stock request). Approved on the Requests screen by a second person (sender refused); one movement from the request id (kind adjust, ref `removed|<reason>|<id>`, older builds apply the same figure); refused when the shelf holds less by then. One rule for reports, `StockMoveClasses` (came / dispensed / removed / corrected / merged; expired write-offs count as removed): Stock sheet, Medicine history, Day-wise, Month-wise (month book `removed`), batch window and their Excel / PDF downloads show "Damaged, expired or lost" as its own column, with reason, who asked and who approved. Tests: `sandbox/stock_removal_test.dart` (4).

### 13. Month close and carry-forward (user, 2026-12-11: "in the next month those that survived in previous … we need complete audit so nothing goes like we do not know what happened")
- At the end of each month the app writes a **month close** per pool: for every batch, Opening (= last month's Closing), Came, Dispensed, Damaged / expired / lost, Corrected, Closing, and the shelf count if one was done. Stored in box `stock_month_close_v1` (`<pool>|yyyy-MM`), never changed afterwards, also sent to the cloud once (one document per pool per month).
- **Carry-forward rule:** next month's Opening must equal this month's Closing. If the app's figure on the 1st differs from the stored Closing, the difference is shown as "Changed after the month was closed" with when / who / source (StockBaseLog, late LAN movements) — never silently absorbed.
- Late movements (a dispense from an offline desk that arrives on the 3rd for the 30th) are booked in the month they happened and listed under that closed month as "Arrived after close", with the corrected Closing beside the original.
- Month-wise report and its PDF / Excel: one line per medicine Opening → Came → Dispensed → Damaged → Corrected → Closing, and "Carried to next month"; a red mark when Opening ≠ previous Closing.
- HQ sees a "Months closed" list per branch with the counts that were done and the gaps found.

### Progress — part 13 + user rules (2026-12-11, not seen in the running app)
- **Month close built:** `lib/services/stock/stock_month_close.dart` (box `stock_month_close_v1`, `<pool>|yyyy-MM`, never rewritten; closed from the stock book start-up in `SyncService`, only months this PC holds every change of). Report › Medicine ledger › **Month close** (`ledger_month_close_view.dart`): month pick, six totals, "Not carried over" (Opening ≠ last month's Closing) and "Changed after the month was closed", Excel / PDF. Shown only in the report (user).
- **No overwrites (user: "only addition and subtraction will happen for the requests"):** an approved edit adds / takes off exactly (asked figure − figure the requester saw) (`StockActions.setApprovedQuantity(askedFrom:)`, both approve paths; renamed batch = old figure now ± the difference). Dispenses made while the request waited stay counted. Only an old request with no stored figure uses the figure now.
- **Delete = this place's stock only (user):** the master proforma is never touched; before hiding the batch its units leave as a removal "Batch deleted" with the request's reason (`StockRemoval.writeOffForDelete`, once per request). Reports now read deleted batches too (`StockReader.batches(includeDeleted:)`), so their history and units stay visible.
- **Deductions:** the edit window's "Damaged" quick reason is gone; "Damaged, expired or lost? Remove from stock" opens the removal request; an edit that lowers stock with a damage / expiry / loss reason is stopped and sent there. Reasons: Damaged, Expired, Lost / missing, Returned to supplier, Other, Batch deleted — shown in every report.
- Med Inventory toolbar: one row only from 1,650 px (overflowed at 1,280 px). Ledger view switch on its own line.
- Tests: `sandbox/stock_month_close_test.dart` (5); `stock_sheet_test` updated (deleted batches stay).

### Progress — ledger picker, stock left per day, missing days (2026-12-11, not seen in the running app)
- **Medicine picker** (`ledger_medicine_picker.dart`): one row per medicine (name + form + strength, batches added together, whole numbers), search (name, formula, strength, code TAB-002), form chips with counts, stock now with Low / Out of stock, deleted medicines faded. The ledger's medicine filter now matches name + form + strength (it matched the name only, so Amoxil 250 and 500 mg were joined).
- **Day-wise**: header "At start of month" and "In stock now" (or "At end of month"); each day shows patients, given, +added, −removed, ±corrected and "n left" (one medicine picked: now − every change after that day). Every day with any change opens; the day window has a search (patient, CNIC, medicine, who) and lists stock added / removed / corrected with who and why. Download: "Stock left at end of day" column + start / now lines.
- **Missing days (this PC, read-only probe `sandbox/ledger_missing_days_probe_test.dart` on a copy):** this desk PC shows 81 tokens dispensed on 1 Dec but holds the dispense record of 1; 2 Dec 21 of 56; 4 Dec 8 of 88; 5 Dec 16 of 59; 7 Dec 26 of 108; 8 Dec 26 of 63; from 9 Dec all. The records were made on the dispenser PC and did not all reach this PC (the LAN server PC should hold them all — not checked). Day-wise now marks such days amber ("8 of 88 recorded here") with a note to make the report on the server PC; the download says so too (`StockDayCoverage`).
- **Med Inventory › History Safe Mode fixed:** request cards cast this PC's stored requests (`Map<dynamic, dynamic>`) as `Map<String, dynamic>`; now copied safely.
- Tests: `sandbox/ledger_picker_and_stock_left_test.dart` (6); `ledger_day_view_test` updated.
- 2026-12-14: **Parts 4 / 4b built as record-only shelf counts** (not seen in the running app): Medicine ledger › "Shelf count" (type the shelf figure per medicine per day, earlier counts beside it, since-last-count change, Excel tracker import, Excel / PDF), `StockShelfCount` (Hive + one cloud doc per pool per day). Not built yet: signatures / second checker (D4), HQ all-branches "On shelf" screen, "Set to shelf figure".

- 2026-12-16: part 1 ("Days given" chosen by the dispenser) removed by the user: it can be misused. Stock goes out for the doctor's days; injections, drips and nebulization for one day only. See CLAUDE.md 4zz-z21.
