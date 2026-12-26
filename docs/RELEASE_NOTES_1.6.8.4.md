# GMWF 1.6.8.4: what is fixed and what is new

26 December 2026. Replaces the 1.6.8 files of 16 to 24 December. **Do not keep using the files of 16 to 22 December:** wide windows did not open in them and the app hung on the stock screens.

**Update all PCs of a branch on the same day, the server PC first.** Windows PCs need this installer, not only a file copy.

## Fixed on 26 December (madrassa)

- **Roll numbers always show in the Daily log.** Before: the table was a little wider than the page and could hide them. On a small window the roll number and name stay in place while the rest slides.
- **The Leave switch is on the page,** on phones and PCs. Before: on phones it was inside the filter. Only head office sees it.
- **The Leave switch says what really happened:** shown to all, waiting to upload, or not saved. When it could not be saved, it goes back.
- **Phones:** the Filter and More buttons have words. Dates, counts and buttons are no longer cut off.
- **Overview, Progress and Monthly report:** headings, buttons and dates that were cut off now show in full.

## Fixed on 24 December (from the Karachi log files)

- **Desks no longer get blocked by the cloud sign-in.** Before: after a failed sign-in the app tried again every 2 seconds, and the cloud then refused the whole PC for hours.
- **Stock lag at Haji Camp and Saddar.** Before: desks kept sending old stock movements from before a stock wipe, and the server sent the whole stock list back every 45 seconds, all day.
- **Wiped stock does not come back** from an old cloud copy on a newly installed PC.
- **Doctor desk:** the "Null check" error after closing the medicine picker is gone.
- **"My tasks" on desk PCs** opens instead of staying empty.

Still to settle by hand: Haji Camp reception shows about 30 old batches the server does not have, and the Saddar server is missing some batches its desks hold. This build stops the lag from them; it does not change those figures.

## Fixed on 23 December

### Hanging and crashes

- **The app no longer hangs and lags on the doctor, dispenser and inventory screens.** Before: every look at the stock wrote to the disk, so the screens were rebuilt again and again.
- **Wide windows open again:** Fix family, Edit Prescription, medicine batches, Edit facilities, the employee form, School enrollment, the donors registry and others.
- **"How to give" opens** on every screen size. Before: it crashed.
- **Med Inventory > Requests and History** no longer crash on some dates.

### Dispensary desks

- **The open token stays open** on the Dispenser and Hybrid desks until it is given, put on hold, or you click another one. Before: it could jump to another patient by itself.
- **Hybrid desk:** the open patient does not change while medicine is being given.
- **CPM showed the wrong barcode** (019 instead of 017). A medicine the doctor typed by hand no longer guesses a barcode. It shows "Custom (not from stock)" and what is in stock.
- **Doctor:** Save cannot run twice. A prescription cannot be changed after its medicine was given. The Skip button is removed.
- **Reception:** a token that failed to issue can be issued again at once.
- **Fix family approval** no longer says a person "is not on this PC any more".
- **A merge request is approved** from the stock in the cloud, instead of being refused.

### Server and connection

- **The server never says "received" for something it could not save** (requests, decisions, patient deletes, token approvals). The desk keeps it and sends it again.
- **The server starts taking desks sooner,** keeps trying to start by itself, and hears stock changes again after an internet error.
- **A PC whose clock was set back** no longer loses its later edits.
- **A desk the server refuses** (other branch, old version) waits 20 seconds between tries. Before: it knocked every few seconds, for ever.

### Patients, madrassa, settings

- **Patients finds everyone in a branch** on a head office PC. The first time, it downloads the whole branch. A CNIC that is not on the PC is looked up online.
- **Madrassa students marked "Left" stay left.** Before: they came back in the daily log a day or two later.
- **Madrassa student photos stay.** Before: an old photo could come back.
- **User settings:** Save no longer hangs without internet, and says honestly when a password was not changed.
- **CNIC card reading:** the card's issue date is no longer saved as the date of birth.

## New

### Attendance and teachers

- **One attendance for employees, madrassa teachers and School teachers.** A mark on the teacher screen goes to the employee's day in Office, and Office marks show on the teacher screen. The teacher is linked to the employee by hand, once.
- **Edit Teacher:** head office can change the branch, link or unlink the employee record, and delete a teacher for good.

### Madrassa

- **Daily log on phones:** a simple list, and one window per student with all marks for the day. "Mark the rest present", a "Still to do" filter, a teacher's note, and the para of today's Sabak.
- **Leave requests:** tick boxes, "Tick all", and Approve or Decline for all at once.
- **Parents:** one reply per day, leave in its own colour, the teacher's note, the Islamic date, and a 30-para strip. Buttons are in English and Urdu.

### Dispensary and branches

- **"Dispenser can change days given"** is a switch per camp. It is off unless head office turns it on in Branches management > Medicines.
- **Branches management is tidy:** the list of branches on the left, and five tabs for the chosen branch: Overview, Departments, Camps, Desk rules, Medicines. Every action is a button with a name.

### Donations

- **New opening figures:** today, this month, to verify, not uploaded yet, the last 14 days, how it came in and where it goes.
- **Add donation is one page:** amount, who is giving, which fund, how it was paid. A walk-in whose phone belongs to a registered donor is offered "Use this donor".
- **"Waiting to upload"** shows on a donation that is saved on the PC but not in the cloud yet.

### Reading CNIC cards (Ramadan entries)

- **Urdu names are read from the card,** without internet. A name is filled in only when it matches the English name on the card. Always compare with the card.
- **Small cards in phone photos** are read better.
- **Two name boxes:** "Name in English" and "Name in Urdu". At least one is needed.
- **"Also read as…"** shows when two reads give two different CNIC numbers.
- **Phones:** a full-screen scanner with "Take photo" and "Use this".
- **Web version:** "Take photo" and "Choose photo" read the card in the browser. Nothing is sent anywhere.

## Good to know

- Photocopies and faded cards can give a wrong digit. Compare the number with the card every time.
- "Not uploaded yet" is saved. Never enter it again on this or another PC.

## Files

Both files are build 1.6.8.4 of 26 December.

- Windows 64-bit: `GMWF-v1.6.8.4-x64.exe`
- Android: `app-release.apk`
