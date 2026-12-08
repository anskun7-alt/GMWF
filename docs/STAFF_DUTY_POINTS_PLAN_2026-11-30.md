# Staff duty points and yearly increment — plan (2026-11-30)

Source: the driver's daily duty sheet (عبدالرحیم, 27-11-2026) and the user's rules.
Status: **plan only, nothing built yet.** Open questions are at the end.

## 1. What we have today (audit)
- Staff attendance lives in Finance: `EmployeeManagementTab` (attendance + employees) and `PayrollTab`.
  `attendance_tab.dart`, `employees_tab.dart` and `bulk_individual_attendance_dialog.dart` are dead code
  (nothing opens them). The old "Annual X% increment" screens are inside that dead code.
- Attendance record: `local_employee_attendance`, key `<employeeId>_<yyyy-MM-dd>`, status
  present / late / absent / leave / half_day / holiday / off / overtime, check-in/out, punches.
  Synced to `branches/{b}/employee_attendance/{date}/records/{empId}`.
- Capture: ZKTeco devices (status is always `present`), manual popup, bulk monthly grid.
- **No late detection.** Shift times are stored as text but never compared with punches. `late` is only set by hand.
- Payroll: daily rate × paid days; late counts as paid. Salary changes go to salary history with a free-text `approvedBy`.
- Roles: login roles include chairman, hq manager, principal, doctor, receptionist, dispenser, office boy, kitchen…
  Job titles (Driver, Office Boy, Cook…) are separate from login roles.
- **No supervisor / reports-to field, no tasks, no points, no appraisal.**
- `branches/{b}/approval_requests` exists (loan / month-lock requests) but **no screen reads it**.

## 2. The new rules
### Daily duty sheet
- Every employee has a list of daily duties. Each duty has a point value (most 1, some 2; e.g. driver "safe driving" = 2).
  Half points are allowed (the sheet shows 104.5).
- **Duty types:**
  - **Permanent:** recurring every working day (from job-title template or per-person).
  - **Temporary:** active for a specific date range (start date → end date).
  - **One-day:** ad-hoc duty assigned for a single date.
- **Who assigns duties:**
  - The **HQ Manager** assigns duties to HQ/general employees.
  - Each **Branch Manager** (supervisor for each branch) assigns tasks to their branch's staff.
  - Each **supervisor** (e.g. Principal / School Principal) can also assign duties to their direct staff.
  - The **Chairman** can assign duties as well (and assigns/approves the **HQ Manager's** duties).
  Examples:
  - everyone: on-time arrival, conduct/attitude, permission before leaving;
  - driver: inside cleaning, outside cleaning, daily vehicle check, safe driving (2), traffic rules, maintenance, following instructions;
  - dispenser / receptionist: also cleaning of their area;
  - doctor: on-time arrival, …
- Day total = points earned that day; possible = sum of duty points on working days.

### Claim → approve
1. Each employee marks their own duties as done from their app (and/or the **HQ Manager** can mark on their behalf, tagged with who entered it).
2. Their **supervisor** (HQ Manager for HQ/general staff; Branch Manager for branch staff; Principal for Madrassa staff; School Principal for School staff; **Chairman** for HQ Manager) approves, gives partial points, or rejects with a reason.
3. Only approved points count.
4. The **Chairman** can view all users, all their tasks, and all approvals done by the HQ Manager, and can revoke or change anything at any level with a reason.
5. **HQ Manager change requests:** If the HQ Manager needs to increase, decrease, revert, or edit an already-approved duty/points or increment, they submit a **request to the Chairman**. The underlying data is only updated when the Chairman approves the request (or left unchanged with a logged reason if denied).
- Nothing is deleted: a revoke/reject/request/decision is a new entry on top, with who, when and why (audit like School).

### Who approves whom
| Staff | Supervisor |
|---|---|
| Madrassa staff | Principal |
| School staff | School principal |
| Branch staff (each branch) | Branch manager |
| Dastarkhwan, dispensary, office, drivers, everyone else (HQ / general) | HQ manager |
| HQ manager | Chairman |
| Chairman | — (can override all) |

Stored as a `supervisorRole` (and optional named `supervisorUserId`) on the employee, filled from the department by default.

### On-time arrival
- Taken from the biometric punch automatically: first punch ≤ shift start + grace → point earned. The supervisor still approves.
- Needs a real shift start time per employee (today it is free text) and a grace (e.g. 10 min).

### Yearly score and increment
- Performance % = approved points ÷ possible points for the year.
- Increment (as understood, to confirm):

| Performance | Increment |
|---|---|
| below 90% | 0% |
| 90% – 95% | 10% |
| 96% | 12% |
| 97% | 14% |
| 98% | 16% |
| 99% | 18% |
| 100% | 20% |

- At year end the system proposes each person's increment; it is written to salary history with `approvedBy`
  (the existing retroactive/arrears logic keeps working).

## 3. Build steps (proposed)
1. **Rules + models** (`lib/pages/office/duty/`): duty templates, daily duty sheet, claim/approval entries,
   pure maths (`duty_rules.dart`: day total, year %, increment curve, current progress & year-end projection / target-to-next-tier). Tests in `sandbox/`.
2. **Supervisor field + shift start/grace** on the employee form; defaults from department.
3. **My duties** screen for each user (today's sheet, tick and submit; Urdu, like the WhatsApp sheet) + warning banner reminding employees to mark their done tasks or face a salary decrease/deduction + Duty assignment UI (HQ Manager / supervisor / Chairman) supporting permanent, temporary, and one-day duties.
4. **Approvals inbox** for principal / HQ manager / chairman (ERP table: person, date, claimed, approve/partial/reject; bulk approve) + Chairman oversight view (all users, all tasks, all HQ Manager approvals, HQ Manager change-request inbox).
5. **Auto on-time & late detection** from biometric punches; automatically set `late` and on-time arrival duty status.
6. **Year view + increment progress & override**: per-person %, **current salary vs. potential next-year salary side-by-side**, **percentage drop**, **most missed / not-marked tasks**, year-end potential estimate (and vice versa: points/rate needed for next/target tier), printable/shareable Urdu card, and Chairman controls to approve, block, revert, decrease, or increase any increment manually at any time → salary history.
7. Sync: Hive + LAN events + Firestore `branches/{b}/duty_sheets/...`, same last-write-wins + pending-edit rules as School.

## 4. Decided (user, 2026-11-30 & 2026-12-01)
1. **Increment curve:** the table above is right (below 90% = 0; 90–95% = 10%; +2% per point above 95; 100% = 20%).
2. **Leave, holidays, weekly off:** not counted. They drop out of "possible", so they neither help nor hurt the %.
3. **Year:** January–December. Increments take effect from 1 January.
4. **Applying & overriding increments:** the system proposes each person's increment from the curve (and auto-applies if Chairman takes no action at year-end). The **Chairman** can **block, revert, decrease, or increase** any increment manually whenever needed (with audit reason). If the **HQ Manager** needs to increase, decrease, revert, or edit an increment or approved entry, they send a **request to the Chairman**; data is updated only upon Chairman approval (or kept as-is on denial).
5. **Duty assignment & marking:** HQ Manager assigns duties to all employees, each supervisor can assign duties to their staff, and Chairman can assign as well (and assigns HQ Manager's duties). Duties support **permanent**, **temporary** (date range), and **one-day** durations. Employees mark their own duties from their app, and/or HQ Manager can mark on their behalf.
6. **HQ Manager & Chairman oversight:** Chairman assigns and approves HQ Manager's tasks, can see all users and their tasks, and can see all tasks approved by HQ Manager.
7. **Progress, salary comparison & warnings:** Show **current salary vs. potential next-year salary side-by-side** based on current progress, plus **percentage drop** and the **most frequently not-done / not-marked tasks**, as well as year-end potential estimate (and vice versa). Employees receive a clear **warning** that failing to mark completed tasks will lead to a salary decrease or deduction.
8. **Arrival & late detection:** Arrival time and late detection are calculated automatically from attendance/biometric punches.

## 5. Remaining defaults (confirm if needed)
- **If a supervisor never approves a day:** stays pending and shows as overdue in the inbox; never auto-approved.
- **Grace time for on-time arrival:** 10 minutes after shift start.
- **"Principal" login:** existing madrassa principal login; approvals screen lives in Office, madrassa code is not touched.

## 6. Status (2026-12-08)
- User: include the task marking system in the main plan (`REMAINING_WORK_PLAN_2026-12-05.md`, Phase 8). No longer on hold; nothing built yet.
- User's wording that day: tasks assigned → users mark them → upper management verifies (approved = done, otherwise not) → users are told the tasks decide the yearly increment: "10 percent on 95 tasks done and 20 on the other remaining 5 percent".
- To confirm: section 4.1 gives 10% for 90–95%. Does 90–94% still earn 10%, or does the increment start at 95%?
