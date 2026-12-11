# Whole-app plan: data on Hostinger, logins on Firestore (2026-12-11)

Status: **plan only, nothing built.** Answers to section 15 come from the user before any code.
File-by-file detail, saving rules, roles, forbidden and removed items:
`HOSTINGER_FILE_PLAN_2026-12-11.md`.
It covers every module: **saving (upload), fetching (download), reading (screens, reports) and
live updates.** It replaces the data part of `OWN_SERVER_HUB_PLAN_2026-12-09.md` and keeps that
plan's switch per data type and its safety rules.

## 1. Goal (user, 2026-12-11)

- **Hostinger (MySQL, seen in phpMyAdmin) holds the app's data:**
  - tokens and dispensary;
  - attendance of every kind;
  - madrassa and school;
  - donations, finance, Dasterkhwaan, Ramadan, audit.
- **Firestore keeps the logins and the small live things:**
  - Firebase sign-in, user accounts and roles;
  - branch settings, app settings;
  - requests;
  - phone notifications.
- **More reliable than today:**
  - no daily write or read limit;
  - every upload confirmed and counted;
  - every PC fetches only what changed since its last fetch;
  - reports are counted on the server, not by re-reading thousands of documents.

## 2. What does NOT change

- **The LAN stays exactly as it is.** Desks talk to their branch LAN server; a branch with no
  internet keeps working for the whole clinic day.
- **Hive on each PC stays the working copy.** Screens read Hive first. The cloud (now Hostinger)
  is where PCs send their changes and fetch other PCs' changes.
- **The same PCs upload the same data as today.** For dispensary that is the LAN server or a PC
  with no LAN link; desks never upload it. For attendance and the others it is the PC that made
  the change.
- **Nothing is deleted.** Every record keeps its id, its "newest wins" rule and its movement ids.
  A delete is a mark.
- **Own branch only** (memory `branch-data-scope`): only HQ Manager / Chairman / CEO see other
  branches. From now on **the server enforces this too**, not only the app.
- **Old builds keep working** during the move (section 11).

## 3. The full data map

"Live" = a screen needs to know within seconds.
"Fetch" = a PC brings other PCs' changes into Hive.

| Module | Data | Where | Who uploads | Who fetches | How fresh |
|---|---|---|---|---|---|
| **Sign-in & people** | Firebase sign-in, user accounts, roles, user ↔ employee links, sessions | **Firestore** | as today | as today | as today |
| **Branches & settings** | branch records, desk settings (`BranchDeskSettings`), `app_config/*`, proforma per branch, data route switch | **Firestore** | HQ / branch managers | every PC (live listener) | live |
| **Requests** | edit / restock / new stock / family fix / patient edit requests + decisions | **Firestore** | requester / approver | HQ + branch (live listener) | live |
| **Notifications** | bell items, phone pushes (FCM) | **Firestore** | as today | as today | live |
| **Dispensary** | tokens, prescriptions, dispensary records | Hostinger | LAN server / no-LAN PC | HQ reports; LAN server for catch-up | 1–2 min |
| | patients (+ deleted / restored marks, family fixes) | Hostinger | the PC that saved | LAN servers, HQ, Patients screen | 1–2 min |
| | stock batches, stock movements, month / day book, inventory log | Hostinger | LAN server / no-LAN PC | LAN servers, HQ inventory + ledger | 1–2 min |
| | proforma (master medicine list), doctor templates, medicine restrictions | Hostinger | HQ / doctor | every dispensary PC | 5 min |
| **Attendance** | staff attendance (office) | Hostinger | the PC that marked it | Office, Payroll, Tasks, HQ | 1–2 min |
| | biometric punches + device status | Hostinger | the branch reader PC | Office attendance | 1–2 min |
| | madrassa student attendance (inside the daily log) | Hostinger | teacher's PC / phone | madrassa PCs, guardian phones | 1–2 min |
| | madrassa teacher attendance, school student + teacher attendance | Hostinger | the PC that marked it | own module | 1–2 min |
| **HR & finance** | employees, salary history, payouts, loans, expenses, journal, holidays, branch monthly money, tasks (duty sheets) | Hostinger | the PC that saved | Office / Finance / Tasks | 1–5 min |
| **Madrassa** | students, daily logs, fees, payments, holidays, config, audit | Hostinger | the PC / phone that saved | madrassa PCs; guardians (own child only) | 1–2 min |
| **School** | everything under `SchoolStore` | Hostinger | the PC that saved | School PCs (and LAN as today) | 1–2 min |
| **Donations** | donations, donors, boxes, box openings, receipts | Hostinger | the PC that saved | Donations screens, donor portal | 1–5 min |
| **Dasterkhwaan** | food tokens, food logs, stock, cooking sessions | Hostinger | the issuing PC | kitchen, office, HQ | 1–2 min |
| **Ramadan** | registrations, hand-overs (card pictures if any) | Hostinger | the PC that saved | every Ramadan PC (duplicate check across PCs) | 1 min |
| **Audit** | all audit logs (global, madrassa, school, finance) | Hostinger | the PC that acted | Audit screens | 5 min |

**Why requests and settings stay on Firestore:**
- They are small (a few hundred writes a day).
- They must arrive within seconds; Firestore's live listener does that for free.
- Shared web hosting cannot push live messages.

They can move later if we get a VPS (section 14).

## 4. Shape

```
 Branch                                   Hostinger                          Firestore
 ┌───────────────────────┐   HTTPS       ┌──────────────────────────┐      ┌──────────────┐
 │ desks ─► LAN server PC │ ── send ───►  │ GMWF Data API (PHP)       │      │ sign-in       │
 │ (LAN unchanged)        │ ◄─ fetch ───  │   checks the sign-in      │      │ users, roles  │
 └───────────────────────┘                │   checks branch / role    │      │ settings      │
 Office / HQ / madrassa PCs ── send/fetch │ MySQL (phpMyAdmin view)   │      │ requests      │
 Phones, guardians, web app ── fetch ───► │ cron: compare, backup,    │      │ notifications │
                                          │       old-build bridge    │      └──────────────┘
 every PC and phone ── sign in ─────────────────────────────────────────────►
```

- **The app never connects to MySQL directly.** If it did, the password would be on every PC.
  Everything goes through the **Data API** (PHP, so it runs on ordinary Hostinger web hosting
  and moves unchanged to a VPS).
  - Address: `data.gmwf.pk`, HTTPS only.
  - The web app (`erp.gmwf.pk`) is allowed to call it (CORS for that one site only).
- **Who is calling:**
  - Every request carries the user's **Firebase sign-in token**. The API checks it with Google's
    public keys; this costs no Firestore quota.
  - The API reads the user's role, branch and guardian links from their Firestore account once
    and keeps them 10 minutes.
  - PCs also send a **per-PC key** (made when an admin registers the PC, can be revoked).
  - A LAN server keeps working with its own server account and key.
- **What each caller may touch** (checked on the server for every row):
  - HQ roles: every branch.
  - Branch staff: own branch, and only the modules their role has.
  - Teachers: own branch's madrassa / school.
  - Guardians: **only their own children's rows.** Today every guardian phone downloads the
    whole branch's madrassa day log (§4zz-d). This fixes that privacy and data problem.
  - Donors: only their own donations.
- phpMyAdmin is for admins to look; its password never goes into the app.

## 5. Tables (one pattern for every data type)

Every data type gets one table with the same standard columns:

| Column | Meaning |
|---|---|
| `id` | the record's own id, exactly as in Hive today (unique with `branch`) |
| `branch` | the record's branch (the real one, never a guess, §4zz-q) |
| search columns | per table, e.g. `date_key`, `camp`, `status`, `patient_id`, `cnic_digits`, `employee_id`, `student_id`, `month` |
| `data` | the whole record as JSON (a new field never needs a database change) |
| `updated_at` | the record's own `lastModified` / `updatedAt` (decides "newest wins") |
| `deleted_at` | delete mark; the row stays |
| `seq` | **server change number**, increases by one on every stored change in the whole database |
| `by_user`, `by_pc` | who sent the last change |

Special tables:
- **`stock_movements`**, **`loan_repayments`**, **`payments`** (fees, donations, payouts):
  append-only, unique by their own id; a repeat is ignored.
  - Stock: in one database transaction the API stores the movement and, only if it was new,
    changes the batch figure. The figure may go below 0 (`quantityRaw`), as today.
- **Day logs** (madrassa / school daily log): one row per **student per day**, not one per branch
  per day. The current "merge per entry" rule (`school_merge`, madrassa `_mergeStudentEntry`)
  becomes simply "newest wins per row".
- **`upload_receipts`**: every send, with counts in / stored / already had / refused.
- **`audit`**: every change through the API (who, PC, when, before → after).

Firestore document ids map 1:1 to `id`, so nothing is renamed during the move.

## 6. Saving (upload)

- **One way in.** `CloudDb` (`lib/services/cloud/cloud_db.dart`) is already the one upload path
  for `SyncService` and the LAN server's `ServerSyncManager`. It gets a **route table**: Firestore
  paths it already writes become Data API rows. For example:
  - `branches/<b>/serials/…` → `tokens`;
  - `branches/<b>/employee_attendance/<date>` → `staff_attendance` rows;
  - `madrassa_daily_logs/…` → `madrassa_day_entries`.

  **The upload code in the modules does not change.** Paths whose type is not switched go to
  Firestore as today.
- **Route switch per data type** in Firestore `app_config/data_route`:
  `tokens`, `prescriptions`, `patients`, `stock`, `staff_attendance`, `biometric`, `madrassa`,
  `school`, `donations`, `finance`, `dasterkhwaan`, `ramadan`, `audit` … each one
  `firestore` | `both` | `hostinger`.
  - Going back = one flip.
  - Old builds ignore it.
  - The existing kill switch `cloud_upload_transport` still works.
- **Batches:** up to 200 records or ~1 MB per request, gzip. Hostinger answers per record:
  *stored* / *already have it* (same or older) / *refused + reason*.
- **Queue rule:**
  - An item leaves the queue only on *stored* or *already have it*.
  - No internet, timeout or Hostinger down = wait; this is not a failed try.
  - *Refused* = stays queued, reason in `gmwf_sync.log`; never dropped.
- **Gone once a type is on `hostinger`:** the daily-quota pause, the LAN server's "upload after 10
  minutes" delay, the per-PC daily backlog share and the "unchanged skipped" tricks. They stay
  for whatever is still on Firestore.
- **Attendance becomes simpler:** each PC still uploads its own marks, but the per-PC
  3,000-a-day backlog limit (§4f) is gone, so old unsent days go up at once.

## 7. Fetching (download) — the main change for reading

Today each module has its own download (`downloadAttendance`, `downloadUsers`,
`downloadAllDonations`, `_downloadTodayTokens`, `downloadLogsForMonth`…). Each one re-reads
whole days or months from Firestore, with time-based caches, and each read counts against the
quota. That is the main reason HQ figures run late and branch downloads get skipped.

**New: one change feed.**
- Every PC keeps a **cursor per data type**: the last `seq` it has seen.
- `POST /changes` with `{tokens: 18230, staff_attendance: 9911, …}` returns every row the caller
  may see whose `seq` is higher, oldest first, up to 1,000 rows, plus the new cursors. Repeat
  until empty.
- Rows go into Hive through the **existing merge rules** of each module (newest wins, never
  overwrite a pending local edit, punch times combined for attendance…). The rules move from the
  download functions into one `merge(record)` per type that both the old and the new path call.
- **One request covers all data types**, so a PC asks once, not once per module.
- **How often:**
  - every 60 s while the app is open and online;
  - at once after this PC uploads;
  - when a screen's Refresh is pressed;
  - every 5 min for slow types (audit, proforma, templates).
- A new PC or a cleared Hive starts at 0 for its scope. The API sends that scope's rows in pages.
  For dispensary it sends the last 6 months only; older rows are fetched when opened (below),
  just like the archive rule (§4z).
- **No more "fetch failed so the figures are too low"** (§4h): a cursor only moves forward after
  the rows are stored in Hive.

**What each PC fetches** (its scope, decided by the server from the account):

| Who | Fetches |
|---|---|
| LAN server PC | own branch: tokens/prescriptions of the last 3 days (desks' catch-up), patients, stock, proforma, templates |
| Dispensary desks | nothing from Hostinger: they get everything over the LAN, as today |
| Office / HR PC | own branch (HQ: all): employees, staff attendance, punches, payroll, loans, expenses, tasks |
| Madrassa PC | own branch: students, day entries, fees, holidays, config |
| School PC | own branch School data (plus the LAN share as today) |
| Donations PC | own branch donations, donors, boxes |
| Dasterkhwaan PC | own branch food tokens, logs, stock |
| Ramadan PC | registrations + hand-overs of the current Hijri year (all Ramadan PCs see each other's, fixing "duplicate check per PC", §4zz-t) |
| HQ PC | summaries for every branch (section 8), not every row |
| Guardian phone | own children only: student record, day entries, fees, holidays |
| Donor phone | own donations only |

## 8. Reading for screens and reports

Three kinds of reads, each with its own rule:

1. **Normal screens read Hive** (filled by the change feed). No change to screens.
2. **Reports and dashboards ask the API for ready figures.** SQL counts on the server and one
   call returns the result:
   - `/report/day-counts` (tokens / prescriptions / dispensed per branch per day);
   - `/report/branch-day` (records for a branch and day);
   - `/report/performance?from&to`;
   - `/report/stock-sheet?branch&from&to`;
   - `/report/attendance-month?branch&month`;
   - `/report/payroll-month`;
   - `/report/donations?from&to`;
   - `/report/madrassa-month`;
   - `/report/food-tokens`.

   These replace the per-day cloud re-reads in `home_dashboard_service`, `branches_providers`,
   the medicine ledger and the finance overviews. Results are kept 1 minute on the server and
   1–5 minutes on the PC. A failed call is never stored as a figure.
3. **Opening old history fetches it on demand:** a patient's visits older than this PC holds, an
   archived month, an old payslip. `GET /record/<type>/<id>` or `/history/patient/<id>` is
   stored in the archive box (§4z), never in the live boxes.

**Search across branches** (Patients › All Branches, Users, donors) uses `/search?type&q` on the
server (CNIC digits, name, phone). It no longer downloads every branch to the PC (§4r).

**Every direct Firestore read in the app goes through one reader.** About 45 files read Firestore
directly (most: `download_screen`, `sync_service`, `local_storage_service`, `users`,
`user_detail_screen`, `login_page`, `finance_local_storage`, `madrassa_local_storage`,
`home_dashboard_service`, `server_sync_manager`, `kitchen`, `donations_local_storage`,
`medicine_ledger`, `token_screen`).
- They move to a `DataRead` service that asks the route switch which side to use.
- Login / user / settings reads stay on Firestore.
- A ratchet test (like `ui_consistency_ratchet_test`) counts the direct Firestore reads that are
  left; the count may only go down.

## 9. Live updates (within seconds)

| Need | How |
|---|---|
| Desk ↔ desk in a branch (tokens, prescriptions, stock) | **LAN**, unchanged |
| Requests and decisions | **Firestore** live listener, unchanged (§4q rules stay) |
| Branch settings, data route | **Firestore** live listener, unchanged |
| Phone alerts (guardians, staff) | **FCM** push, free and not part of the quota. After a save, the API (cron or webhook) asks FCM to wake the phone, which then fetches its changes |
| Everything else | change feed every 60 s (section 7) |

## 10. Attendance in detail (user asked)

| Kind | Today | New |
|---|---|---|
| **Staff attendance** (office) | Each PC uploads its own days to `branches/<b>/employee_attendance/<date>`; never over the LAN; 3,000/day backlog share; downloads re-read months; unsent edits could be undone by a download (§4f) | One row per **employee per day** (`staff_attendance`: employee, date, status, leave, note, punches, `updated_at`). Upload at once, no backlog limit. Every Office PC of the branch fetches changes within a minute, so two PCs see the same day. Same merge rule: an unsent local edit is never overwritten; punch times are combined. |
| **Biometric punches** | Reader PC (Python pyzk engine → app) uploads; other PCs read all branches (§4zz-q open) | `biometric_punches` rows (device, user pin, time); unique by device + pin + time, so a punch re-read from the device is stored once. Fetched by own branch only. Device status: one small row per device, updated when it changes. |
| **Leave (several days)** | One normal save per day | Same; each day is a row. |
| **Madrassa student attendance** | Inside the branch's day document; guardian phones download all students | Row per student per day (`madrassa_day_entries`). Teachers fetch their branch; guardians fetch their child only. Leave history stays on the entry. |
| **Madrassa / school teacher attendance, school student attendance** | Per module documents | Row per person per day, same pattern. |
| **Reports** | Office attendance / payroll build from Hive (`AttendanceDayIndex`) | Unchanged on the PC; HQ month views use `/report/attendance-month`. |
| **Payroll / tasks** | Read attendance from Hive | Unchanged: Hive now holds every PC's marks, fetched within a minute. |

## 11. Moving without breaking anything

1. **Per data type:** `firestore` → `both` (a week, nightly compare) → `hostinger`.
2. **Old history copy:** a script copies older Firestore data into MySQL in daily parts, staying
   under 50,000 reads/day, type by type. Counts are compared per month.
3. **Old builds:** while any PC still writes to Firestore, a **Hostinger cron job** (every 15 min)
   reads new Firestore documents over REST and stores them with the same "newest wins" rule.
   - The cron's read key lives **on Hostinger only**, never on PCs.
   - New builds stop writing a switched type to Firestore, so the bridge sees only old-build
     writes.
   - Each PC reports its version to `/health`, so HQ can see who still needs the update.
4. **Phones read Firestore until the phone build is out.** Madrassa therefore stays on `both`
   until every guardian / teacher phone has the new app (the update card already covers Android,
   §4zz-h).
5. **All PCs of a branch update together**, as for every LAN change.
6. **Going back** = flip the type to `firestore`. While it was `both`, Firestore has everything.
   After `hostinger`, the nightly export (section 12) can refill Firestore if ever needed.

## 12. Reliability, backups, watching

- **Hostinger down:** PCs keep working on Hive + LAN, queues wait and resend, and fetches resume
  from their cursor. Nothing is lost.
- **Nightly compare** (cron): per branch / day / type, MySQL vs `upload_receipts` (vs Firestore
  while `both`). Differences go to HQ.
- **Backups:**
  - Hostinger's daily backup.
  - Our own nightly `mysqldump`, compressed, kept 30 days, with one copy off Hostinger (Google
    Drive or the HQ PC).
  - **Restore test once a month.**
- **Security:**
  - HTTPS only; prepared statements only.
  - Per-PC keys hashed and revocable.
  - Limits on size and rate.
  - The API's database user may not drop or empty tables.
  - Passwords are never stored in data rows (the old plain-text password in user documents stays
    on Firestore and should be replaced, §4j).
  - phpMyAdmin for named admins only.
- **Watching:**
  - `/health` shows the database, disk, last send and fetch per PC, queue sizes, app versions.
  - HQ gets a message when a branch has not sent anything for 2 hours in clinic time.
  - The desk status pill shows "Data server" and "Firestore" separately.

## 13. Phases (each ends with a check before the next starts)

| # | Phase | What happens | Check before going on |
|---|---|---|---|
| 0 | Decide | Answers to section 15; database + `data.gmwf.pk` on Hostinger | HTTPS works; empty tables in phpMyAdmin |
| 1 | Data API core | Sign-in check, roles / branch / guardian scope, `/send`, `/changes`, `/health`, audit, backups, receipts; tests with a test PC | a restore works; wrong-branch and wrong-guardian calls are refused |
| 2 | App foundations | `CloudDb` route table, `DataRead`, change-feed puller with cursors, one `merge()` per type, status pill, ratchet test | builds pass; all types still on `firestore` (nothing changes for users) |
| 3 | Dispensary | tokens + prescriptions → patients → stock + proforma + templates (`both`, compare, `hostinger`); HQ reports from `/report/*` | a week per type; Firestore writes/day clearly down (`[CloudUsage]`) |
| 4 | Attendance + HR | staff attendance + punches → employees, salary, payroll, loans, expenses, tasks | two Office PCs show the same month for a week; payroll matches |
| 5 | Donations, Dasterkhwaan, Ramadan, audit | one at a time | per type |
| 6 | School | `SchoolStore` collections (LAN share unchanged) | a week |
| 7 | Madrassa + phones | new phone build first; then madrassa on `both`; guardians fetch own child only | every phone updated; a month steady |
| 8 | Old history | copy remaining Firestore history in daily parts | counts match per month |
| 9 | Later (VPS only) | live push from our own server, requests off Firestore, chat (hub plan) | decide then |

The app can stop after any phase and still be better than today.

## 14. Which Hostinger plan

- **Web / Business / Cloud hosting** (MySQL + phpMyAdmin + PHP + cron): enough for phases 0–8.
  - Load estimate: ~60 PCs and phones fetching once a minute is ~1 request per second, plus
    uploads in batches. Gujrat's busiest day was ~11,000 writes, which is a few hundred batched
    requests.
  - Check the plan's limits (entry processes, database size, inodes) before phase 3. Raise the
    fetch interval to 2 minutes if needed.
  - No live push from Hostinger itself, which is why requests / settings stay on Firestore.
- **VPS:** everything above plus live push, chat and moving requests off Firestore. The PHP API
  and database move over unchanged (dump + restore, then point `data.gmwf.pk` at the new place).
- **Start on the plan we already have; move to a VPS only when its limits are actually
  reached.**

## 15. Decisions needed from the user

1. Which Hostinger plan do we have (web / Business / Cloud / VPS)? Is `gmwf.pk` on it; may we use
   `data.gmwf.pk`?
2. Keep requests and branch settings on Firestore (suggested) until a VPS?
3. After a type is on `hostinger`: should Firestore still get a copy (more writes, extra safety),
   or nothing (suggested, after the week of matching counts)?
4. Order after dispensary: attendance + HR next (suggested), or another module?
5. Where does the off-Hostinger backup go: Google Drive or the HQ PC disk?
6. Who looks after the Hostinger side: backups, monthly restore test, phpMyAdmin password?
7. First branch for dispensary `both` (suggested: Gujrat).
8. Madrassa / guardians last (suggested, because every phone must update first)?

## Progress

- 2026-12-11: first plan (dispensary only), then widened the same day to the whole app (saving,
  fetching, reading, live, attendance). Nothing built.
