# GMWF App 1.6.7 — Dispensary Staff Guide
For receptionists, dispensers and hybrid desks

> 📷 boxes show where a screenshot goes. **Mark:** tells what to circle or point at with an arrow.

---

## 1. What is new in 1.6.7
- The app is faster and no longer freezes.
- Inventory now shows the same stock on every screen.
- Each branch now has **its own proforma** (medicine list).
- Packaging items are deducted automatically.
- **Nebulization** is new (only for branches that do it).
- You can choose your own theme, dark or light mode, text size and medicine icons.
- The desk status says **which side** is offline: this PC, the server PC or the internet.
- An approved edit request sets the batch to the **exact shelf figure**.
- Dates are typed **day first** (dd-mm-yyyy) with one calendar everywhere.
- Visits older than 6 months move to an archive. **Nothing is deleted.**

**Important:** all PCs of the branch must be updated on the same day.

---

## 2. Inventory list

📷 **SCREENSHOT 1:** the Med Inventory list with several medicines.
**Mark:** (1) one medicine with "3 batches" (one row per expiry), (2) the red 0 in QTY, (3) the "To check" chip in the toolbar.

📷 **SCREENSHOT 1b:** a row with the "Entered 2×" tag.
**Mark:** the "Entered 2×" tag.

📷 **SCREENSHOT 1c:** the "What do these tags mean?" window (the **Tag meanings** button in the toolbar).
**Mark:** (1) Entered 2×, (2) Empty batch, (3) n batches, (4) No expiry, (5) Got it.

- Each medicine has **one row** for each expiry month.
- Batches of the same medicine are listed together.
- A **red quantity** (for example a red 0 or 4) means the stock is low or empty.
- **Tags** are the small labels after a medicine's name. Click a tag to open that batch. Press **Tag meanings** in the toolbar to see this list on screen.

| Tag | What it means | What to do |
|---|---|---|
| **Entered 2×** | The same medicine with the same expiry month was added as a new batch more than once. | Open it and use **Merge batches** to make them one. |
| **Empty batch** | This batch holds 0 while another batch of the same medicine has stock. | Merge it into the other batch, or hide it in **Batch check**. |
| **n batches** | The medicine has several batches with different expiry months. That is normal. | Nothing. The batch that expires first is given out first. |
| **No expiry** | The batch has no expiry month saved. | Add the expiry, merge it into a batch that has one, or ask to remove it. |

- **To check (n)**: tap it to see only the rows that need a look: Entered 2×, Empty batch and No expiry.

---

## 3. Batch history

📷 **SCREENSHOT 2:** the batch window opened by clicking a tag or row.
**Mark:** (1) the summary at the top (In stock now / Batches / Given out next), (2) the Batches table with the arrow on the batch given out next, (3) Month by month, (4) What happened.

- Click a tag or row to open the batch window.
- **Summary:** how much is in stock, how many batches there are, and which batch is given out next. The batch that expires first is given out first (arrow →).
- **Month by month:** how much was added, given out and corrected in each month.
- **What happened:** every addition, every amount given to patients, every correction and count, with the person's name and the token number.
- Month by month and What happened show what **this PC** has recorded. A batch added long ago that nothing has happened to since can show "No month figures on this PC yet". The server PC has the fullest record.
- This window is read-only. To correct a batch, use Edit.

---

## 3b. Merge batches

📷 **SCREENSHOT 17:** the Merge batches window.
**Mark:** (1) the batch that **Stays**, (2) a batch that **Goes into the other**, (3) "Keep this one" and "Merge this one in".

📷 **SCREENSHOT 18:** the bottom of the same window.
**Mark:** (1) "After merging: …", (2) the expiry of the merged batch, (3) the reason chips, (4) Send for approval.

- Use it when two batches of the **same medicine** should be one: the same delivery entered twice, one batch with no expiry, or an empty batch.
- Open the batch window and press **Merge batches**. Choose the batch that stays; tick the batches that go into it.
- If the expiry months differ, the **earlier** one is chosen for you (safer: nothing is given out after its real expiry). You can change it.
- A reason is required. Tap a chip (Entered twice, Same delivery, One has no expiry, Empty batch) or type one.
- **A supervisor must approve.** Nothing changes until then. No stock is lost: the units move into the batch that stays.

---

## 3c. Batch check (was "Expiry")

📷 **SCREENSHOT 21:** Med Inventory › Batch check, the Expired group.
**Mark:** (1) the five groups: Expired, Within 1 month, Within 3 months, Empty (0 stock), All with stock, (2) the line that says what to do, (3) Remove all expired, (4) Fix expiry and Remove on a row.

📷 **SCREENSHOT 22:** the Empty (0 stock) group.
**Mark:** (1) "Empty · only batch" and "Empty · other batch", (2) the tick boxes, (3) Hide all shown, (4) Hide on a row.

- In the side menu of Med Inventory, the **Expiry** page is now called **Batch check**.
- Tap a group at the top to list its batches. The line under the groups says what to do with them.
- **Expired:** take the medicine off the shelf, then press **Remove** (one batch) or **Remove all expired**. Its stock is written down to 0.
- **Within 1 month / 3 months:** give these out first. If a date was typed wrong, press **Fix expiry** and choose the right month.
- **Empty (0 stock):** batches with nothing on the shelf. Press **Hide** on the ones no longer needed, or tick several and press **Hide selected**.
  - **Empty · other batch:** the medicine still has stock in another batch. Safe to hide.
  - **Empty · only batch:** the medicine has no other stock here. After hiding, it does not show in Med Inventory until new stock is added.
- Nothing is deleted. A hidden batch keeps its history, and it shows again if new stock goes into it.
- A dispenser's Remove, Fix expiry and Hide go to a supervisor for approval ("Changes need approval" at the top right). Nothing changes until it is approved.

---

## 4. Warning before adding stock twice

📷 **SCREENSHOT 3:** the "This was already added" dialog on Add Medicine / Update Stock.
**Mark:** the details of the earlier entry, and both buttons.

- If you add the **same medicine, the same quantity and the same expiry month** again within 12 hours, the app asks you first.
- It shows who added it and when. Press **Do not add** if the delivery was already entered. Press **Add again** only if the stock really arrived twice.

---

## 5. Barcodes: TAB-001

📷 **SCREENSHOT 4:** a medicine row showing its barcode (e.g. TAB-001 / SYP-401).
**Mark:** the barcode.

- Barcodes now show the form: **TAB** (tablet), **SYP** (syrup), **INJ** (injection), **INF** (infusion), and so on.
- In search you can type **001**, **1**, **TAB-001** or **tab001**. All of them find the same medicine.

---

## 6. Adding stock and "Stock month"

📷 **SCREENSHOT 5:** the Add Stock / Add Medicine window.
**Mark:** (1) the "Stock month" field, (2) Select Old Expiry / + Add New Expiry, (3) the quantity and the +10 / +50 buttons.

- **Stock month:** "Automatic" means this month. If you are entering last month's stock late, choose that month.
- The shelf figure changes straight away. Only the ledger month is different.
- Expiry is **month and year only** (mm-yyyy, e.g. 12-2027). Pick the month in the Expiry month window, or type it; the dash appears by itself.

---

## 6a. Add Medicines: Guided and Express

Add Medicines has two modes. Switch with **Guided / Express** at the top right. The tiles at the top count what you added this session (Guided) or what is in your list (Express), and show the branch you are adding stock to.

**Guided: one medicine at a time, in 3 steps**

📷 **SCREENSHOT G1:** Guided, Step 1 Find (full list open).
**Mark:** (1) the steps Find / Quantity & Expiry / Done, (2) the search box, (3) the type chips (All, Tablet, Syrup…), (4) "In stock" / "Not in stock", (5) Select.

📷 **SCREENSHOT G2:** Guided, Step 2 Quantity & Expiry.
**Mark:** (1) Change medicine, (2) the quantity with − / + and +10 / +50 / +100 / +500, (3) "Stock after adding: 0 + 100 = 100", (4) the expiry buttons (6 months, 1 year, 2 years, 3 years) or the month picker, (5) Stock month, (6) "Add 100 to Stock".

📷 **SCREENSHOT G3:** Guided, Step 3 Done.
**Mark:** (1) "Added: +100", (2) "New stock: 100", (3) the expiry, (4) Add another medicine.

- **Step 1 Find:** scan the barcode (Enter opens it straight away), type a name, or open the full list and press **Select**.
- **Step 2 Quantity & Expiry:** type the quantity or use the + buttons. Pick the expiry: a quick button (6 months … 3 years) or the exact month. Check **"Stock after adding"**, then press **Add … to Stock**.
- **Step 3 Done:** shows what was added and the new stock. Press **Add another medicine** for the next one.
- Wrong medicine? Press **Change medicine** in step 2.

**Express: many medicines at once**

📷 **SCREENSHOT E1:** Express with an empty list.
**Mark:** (1) the search / scan box, (2) Show full list, (3) "Your list (0)" on the right.

📷 **SCREENSHOT E2:** Express with a search ("para").
**Mark:** (1) the search word, (2) the type chips with counts, (3) the STOCK column, (4) + Add.

📷 **SCREENSHOT E3:** Express with the full list open.
**Mark:** (1) Hide full list, (2) "Showing 183 of 183 medicines", (3) + Add on each row.

- Scan box after box: each **Enter** adds the scanned medicine to **Your list**. Or search and press **+ Add**.
- In Your list, set the quantity and expiry of each medicine, or use **Quantity for all** / **Expiry for all** and then change single rows.
- Remove a medicine with **×**. Press **+ Add** again on the left to take it off the list.
- Press **Add n medicines to Stock** once everything is ready. All of them are added together.

---

## 6b. How quantities and batches work

📷 **SCREENSHOT 5b:** Add Medicines in **Express** mode with two medicines in "Your list".
**Mark:** (1) the Guided / Express switch, (2) "Quantity for all" and "Expiry for all", (3) the orange "Enter a quantity or pick an expiry date" note, (4) the Add button at the bottom.

📷 **SCREENSHOT 5c:** the Expiry month window (month grid).
**Mark:** the year arrows, the chosen month and Select.

**A batch is one medicine with one expiry month.** The same medicine with a different expiry month is a separate batch.

**Quantity**
- The number you type is **added on top** of what is there. In stock 100, add 50 → 150. **Never type the new total.**
- Same medicine + **same expiry month** as a batch already there → it joins that batch.
- Same medicine + **different expiry month** → a new batch. The old units keep their own expiry.
- Quantity **without an expiry** → it joins the batch already there.
- A medicine with **no batch yet must have an expiry month**. The app does not add it without one.
- An expiry month that has already passed is not accepted.

**Expiry only, no quantity**
- This only changes the expiry of the batch already there; no stock is added.
- Use it only to correct a wrong expiry. If the medicine has more than one batch, correct it from Med Inventory instead.

**Guided and Express**
- **Guided:** one medicine at a time, step by step.
- **Express:** many medicines at once. "Quantity for all" and "Expiry for all" fill every row; then change single rows if needed.
- The Add button stays off until every row has a quantity or an expiry (the orange note shows which rows).

**Adding the same medicine twice**
- **In the same list:** scanning or typing it again does not make a second row. You see "already in your list". Change the quantity in its row instead.
- **The same delivery entered again:** if the same medicine, quantity and expiry month were added in the last 12 hours, the app asks **"This was already added"**, with who added it and when.
  - **Do not add**: the delivery was already entered (the usual answer).
  - **Add again**: only if the stock really arrived twice.
- A different quantity or a different expiry is **not** warned about, so check your list before pressing Add.

**Entered a wrong quantity?**
- Do not add a minus figure. In **Update Stock**, press the pencil on that batch and send the correct quantity. When it is approved, the batch is **set to that figure**.
- Two batches that should be one (same delivery entered twice, or one has no expiry): use **Merge batches** in the batch window (section 3b). A supervisor approves it.

**Check that it was added**

📷 **SCREENSHOT 5d:** Express list ready to add.
**Mark:** (1) "All ready" at the top, (2) the chosen expiry (Dec 2027), (3) "Stock after adding: 100 + 10 = 110", (4) the Add button.

📷 **SCREENSHOT 5e:** Med Inventory › the same medicine opened after adding.
**Mark:** (1) In stock now 110, (2) the new batch (Dec 2027, 10) in Batches, (3) the new line in Month by month, (4) "Stock added +10" with your name in What happened.

- Before pressing Add, read **"Stock after adding"** on each row: old stock + what you add = new stock.
- After adding, open the medicine in **Med Inventory**. The new stock shows as a batch, in **Month by month**, and in **What happened** with your name.
- A different expiry month shows as a **second batch** of the same medicine. That is correct.

---

## 7. Month-wise ledger

📷 **SCREENSHOT 6:** Report › Medicine ledger in Month-wise view.
**Mark:** (1) the Month-wise / Medicine-wise switch, (2) one month opened, (3) the Added / Dispensed / Adjusted columns.

- Each month shows what was **added**, **dispensed** and **adjusted** for each medicine.
- Switch to **Medicine-wise** to see one medicine's history. The app remembers your choice.

---

## 8. Branch proforma: requesting a medicine to be added or removed

Every branch now has **its own proforma**. A medicine that is hidden for your branch is not listed or prescribed there.

📷 **SCREENSHOT 7:** Dispensary › Proforma (branch view) with shown and hidden medicines.
**Mark:** (1) a hidden medicine, (2) the "Request from HQ" button.

📷 **SCREENSHOT 8:** the request window with a reason filled in.
**Mark:** the Add / Remove choice, the reason field and the Send button.

- **A medicine is missing:** find it and press **Request from HQ** to have it added to your branch.
- **A medicine is not used in your branch:** send a request to remove it from your branch's list.
- The branch manager, supervisor or HQ approves the request. Every request and decision is kept.
- Removing a medicine **does not delete** its stock or history. It is only hidden.
- A completely new medicine (not in the master list) is registered through **Register New**. **Only HQ and Branch Managers** can register a medicine. Supervisors and desk staff ask their Branch Manager.

---

## 9. Automatic deductions (envelopes, bottles, drip sets, cannulas)

📷 **SCREENSHOT 9:** the dispense confirm window listing the medicines and the automatic items.
**Mark:** the automatic items (Medicine Envelope, Empty Bottle, Drip set, Cannula).

When you press Dispense, the app takes these out of stock by itself:

| Item | How many |
|---|---|
| Medicine Envelope | 1 per patient |
| Empty Bottle | 1 per syrup medicine (not per spoon or ml) |
| Drip set | 1 per infusion |
| Cannula | 1 per infusion |
| Syringe | 1 per injection |
| Ventolin + saline | 1 dose each per nebulization (see section 10) |

- You **do not** add these to the prescription.
- Add envelopes, empty bottles, drip sets, cannulas and syringes with **Add Stock**, like any medicine.

**When something is not in stock**

📷 **SCREENSHOT 9b:** the Confirm Dispense window with "Not enough on the shelf".
**Mark:** (1) "Not enough on the shelf (only what is there will be taken)", (2) the item with Required and Available (for example Syringe, Required: 1, Available: 0), (3) Dispense.

- **Doctor:** a medicine with **0 available** cannot be chosen from stock. In the medicine list an amber **"Avail: n"** means only a few are left. If nothing is left, the doctor writes it as a **custom medicine**.
- **Dispenser:** when you press **Dispense Medicine**, the Confirm Dispense window lists anything that is short: the item, how many are needed (**Required**) and how many are on the shelf (**Available**).
  - Press **Dispense**: the patient still gets the medicines. Only what is on the shelf is taken; stock never goes below 0.
  - The shortfall is written in the month ledger as "Not in stock when needed", so the supervisor can see what must be bought.
  - Press **Cancel** if you want to add the stock first, then dispense again.
- Dispensing **cannot be undone**. Check the list before you press Dispense.

---

## 10. Nebulization (only for branches that do nebulization)

📷 **SCREENSHOT 10:** Add Stock with type "Nebulization" chosen (Salbutamol (Ventolin), 40 doses).
**Mark:** the type "Nebulization" and the quantity in doses.

📷 **SCREENSHOT 11:** the inventory list with the Nebulization group open (Ventolin and Saline).
**Mark:** (1) the group header with "1 nebulization = …", (2) its two materials, (3) "available" on the right.

📷 **SCREENSHOT 11b:** a Nebulization group with only Ventolin.
**Mark:** the message "The doctor cannot prescribe it yet: No saline (type Nebulization) in stock".

- If the message says **no saline**, add saline with the type **"Nebulization"**. Normal Saline stocked as an **Infusion** (1000 ml drip) does **not** count for nebulization.

**Adding stock: you count the doses yourself**
- Add **Salbutamol (Ventolin)** (NEB-702) and **Normal Saline (N/S)** (NEB-703) with the type **"Nebulization"**.
- Do **not** type the number of bottles. Type **how many times** the bottle can be used.
- **One use = what you put in the machine for one patient, one time.**
- You work this out from how much your branch uses. Example from **Gujrat**: one nebulization uses **0.5 ml Ventolin** and **1 ml saline**.
  - A 20 ml Ventolin bottle: 20 ÷ 0.5 = **40** uses. Type **40**.
  - A 100 ml saline bottle: 100 ÷ 1 = **100** uses. Type **100**.
- Each nebulization takes **1** away from Ventolin and **1** away from saline.
- **How many nebulizations you can give** = the smaller number. Ventolin 40 and saline 100 = **40**, because after 40 the Ventolin is finished.

**Doctor's screen**

📷 **SCREENSHOT 10b:** Select Prescription Medicine, searching "nebu".
**Mark:** (1) the one item "Nebulization", (2) "Ventolin 6 × 0.5 ml · Saline 5 × 1 ml" (doses on the shelf), (3) "Avail: 5", (4) Select.

📷 **SCREENSHOT 10c:** the Add Inventory Medicine window for Nebulization.
**Mark:** (1) "Available: 5", (2) "Ventolin 0.5 ml + Saline 1 ml", (3) the quantity (1 = one nebulization), (4) Add & Done.

📷 **SCREENSHOT 10d:** the doctor's prescription list with Nebulization in it.
**Mark:** the Nebulization row with quantity 1 (no timing or meal).

- Search **"nebu"** and press **Select**. The doctor sees **one item, "Nebulization"**, never Ventolin and saline separately.
- The line under it shows the doses on the shelf. **Avail** is how many nebulizations can be given.
- Quantity **1 = one nebulization** (0.5 ml Ventolin + 1 ml saline). For two sittings, choose 2.
- In the prescription it is listed with the injectables and has no timing or meal.

**Hybrid and dispenser screens**

📷 **SCREENSHOT 10e:** Active Patient on the dispenser (or hybrid) desk with the NEB row.
**Mark:** (1) the row "NEB" with Qty 1, (2) the box that opens when you point at it: Nebulization, Ventolin 0.5 ml + Saline 1 ml, Quantity 1 (one time).

- Nebulization shows as **NEB** in the medicine list. Point at it to see what it is.
- Press **Dispense Medicine** as usual. The app takes **1 Ventolin dose + 1 saline dose** for each nebulization, the batch that expires first first.

**Stock after a nebulization**

📷 **SCREENSHOT 11c:** Med Inventory, the Nebulization group after one nebulization was given.
**Mark:** (1) Salbutamol (Ventolin) 6 → **5**, (2) Normal Saline 5 → **4**, (3) "**4 available**" on the group row.

- Example: before, Ventolin 6 doses and saline 5 doses (5 nebulizations available). After one nebulization: Ventolin **5**, saline **4**, and the group shows **4 available**.
- In the inventory, Nebulization is **one item** with one number, and its materials are listed under it (11a, 11b).

---

## 11. Appearance: theme, dark mode, text size, icons

📷 **SCREENSHOT 12:** the Appearance window (⋮ menu › Appearance).
**Mark:** (1) the theme choice (GMWF / Nexus / Twilight), (2) the dark mode switch, (3) text size, (4) Medicine icons: New / Classic.

📷 **SCREENSHOT 13:** the same desk in dark mode, next to light mode.

- **Theme:** GMWF (green and gold), Nexus or Twilight.
- **Dark mode:** on or off, separately from the theme.
- **Text size:** make the text bigger or smaller.
- **Medicine icons:** **New** (drawn) or **Classic** (the old icons).
- Your choice is saved for your account.

---

## 12. Desk header and connection

📷 **SCREENSHOT 14:** the desk top bar with the connection pill.
**Mark:** (1) the "Server PC:" line, (2) the "Internet:" line with the waiting count.

📷 **SCREENSHOT 14b:** the Connection & sync window opened from the pill.
**Mark:** (1) what is wrong and where, (2) the "check" list, (3) Reconnect, (4) Upload everything now.

The pill now says **which side** has the problem: this PC, the server PC or the internet.

| Line | What it says | What it means |
|---|---|---|
| Server PC | connected | Everything is fine. |
| Server PC | looking for it… | This PC's network works; it is finding the server PC (normally under a minute). |
| Server PC | can't reach … | This PC's network works, but the server PC is off, the app is closed there, or it is on another network. |
| This PC | not connected to the network | The problem is **this** computer: check its cable or Wi-Fi. |
| Server PC | update this PC's app | The app on this PC is older than on the server PC. Update it. |
| Internet | none · n waiting | No internet. The items wait on this PC and upload by themselves later. |
| Internet | cloud daily limit (until …) | The internet works, but the cloud's daily limit is used up. Uploads start again by themselves at that time. |
| Internet | working · all uploaded | Everything is uploaded. |

- Tap the pill for the full explanation and a short **check list** of what to look at.
- **Reconnect**, **Server settings** and **Upload everything now** are in the same window.
- When the server PC or the internet is lost or comes back, a short notice shows on the screen.
- You can keep working while offline. Everything is saved on this PC and sent when the link is back.

---

## 13. Hybrid desk layout

📷 **SCREENSHOT 15:** a wide screen with three columns (Tokens | Reception | Dispense).

- **Wide screen:** three columns side by side.
- **Medium screen:** one pane on the left, two stacked on the right.
- **Small screen:** tabs.

---

## 14. WhatsApp prescription

📷 **SCREENSHOT 16:** the WhatsApp confirm window showing the patient, the number and the document.
**Mark:** the number and the Send button.

- The WhatsApp button only works when the patient has a phone number.
- Check the name and number, then press Send. The app sends the PDF by itself.
- **Do not click or type** while the small "Sending on WhatsApp" note is showing.

---

## 15. Edit requests: correcting or removing a batch

📷 **SCREENSHOT 19:** Update Stock › the pencil on a batch, with the edit window open.
**Mark:** (1) the quantity, (2) the expiry, (3) "Delete this batch", (4) Send request.

- In **Update Stock**, press the pencil on a batch to ask for a correction.
- A request can change **only the quantity and the expiry**. The name, form, strength and barcode always come from the catalogue.
- **Quantity:** type the real figure on the shelf, not a difference. When it is approved, the batch is **set to that figure**. Medicines given out while the request waited are not added back: the approver confirms the real shelf figure.
- **Expiry only:** changes the expiry and leaves the quantity as it is.
- **Delete this batch:** asks to remove a batch entered by mistake. It is hidden only in your branch / camp; its history is kept.
- Nothing changes until a supervisor, Branch Manager or HQ approves. You can see your requests under **Pending**.

---

## 16. What the doctor sees

- The doctor sees what is **available**: what is on the shelf **minus** today's prescriptions not yet given out.
- So the doctor's figure can be **lower** than the shelf figure during the day. That is correct: those medicines are already promised to patients.
- A medicine with **0 available** cannot be prescribed from stock. Add stock first, or the doctor writes it as a custom medicine.
- The doctor and the dispenser of the same branch / camp always see the same stock.

---

## 17. Dates

📷 **SCREENSHOT 20:** the app's calendar (date picker).
**Mark:** (1) the typed date dd-mm-yyyy, (2) the calendar.

- Dates are shown and typed **day first**: **dd-mm-yyyy** (07-12-2026 = 7 December 2026).
- The dashes appear by themselves as you type.
- Every date field in the app opens the same calendar.
- Expiry is **month and year only** (mm-yyyy).

---

## 18. Old visits move to the archive

- Tokens and prescriptions **older than about 6 months**, that are already uploaded, move to an archive on each PC. This keeps the desks fast.
- **Nothing is deleted.** Patient history and the doctor's past visits still show them.
- It runs by itself (on the first start after the update, then once a month). The first time may take a few minutes: do not close the app.

---

## 19. Catalogue corrections

| Medicine | Now |
|---|---|
| Paracetamol injection | **INJ-516**, Injection 2 cc. A separate item from the Paracetamol **infusion** (**INF-609**, 100 ml). |
| Ceftriaxone | **502 = 1 g**, **503 = 500 mg**. |
| Panadol tablet | Only **500 mg** (**TAB-064**). Old 20 mg batches were moved to 500 mg. |
| Antacid / Similone syrup | One medicine: **Antacid (Similone)**, 403. |
| Trisil | A separate medicine (043), not Antacid. |

- Only names, doses and codes were corrected. **No quantity was changed.**
- Check these batches on your shelf when you next count stock.

---

Problems? Report them to your supervisor or IT straight away.
