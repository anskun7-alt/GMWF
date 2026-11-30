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
- Duties are set per **job title** (template) and can be changed per person.
  Examples:
  - everyone: on-time arrival, conduct/attitude, permission before leaving;
  - driver: inside cleaning, outside cleaning, daily vehicle check, safe driving (2), traffic rules, maintenance, following instructions;
  - dispenser / receptionist: also cleaning of their area;
  - doctor: on-time arrival, …
- Day total = points earned that day; possible = sum of duty points on working days.

### Claim → approve
1. The employee ticks the duties they did (their own phone/PC, or someone marks for them).
2. Their **supervisor** approves, gives partial points, or rejects with a reason.
3. Only approved points count.
4. The **chairman** can revoke or change anything, at any level, with a reason.
- Nothing is deleted: a revoke/reject is a new entry on top, with who, when and why (audit like School).

### Who approves whom
| Staff | Supervisor |
|---|---|
| Madrassa staff | Principal |
| School staff | School principal (to confirm) |
| Dastarkhwan, dispensary, office, drivers, everyone else | HQ manager |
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
   pure maths (`duty_rules.dart`: day total, year %, increment curve). Tests in `sandbox/`.
2. **Supervisor field + shift start/grace** on the employee form; defaults from department.
3. **My duties** screen for each user (today's sheet, tick and submit; Urdu, like the WhatsApp sheet).
4. **Approvals inbox** for principal / HQ manager / chairman (ERP table: person, date, claimed, approve/partial/reject; bulk approve).
5. **Auto on-time** from biometric punches; also start setting `late` automatically.
6. **Year view + increment proposal**: per-person %, the daily sheet as a printable/shareable Urdu card,
   chairman approves → salary history.
7. Sync: Hive + LAN events + Firestore `branches/{b}/duty_sheets/...`, same last-write-wins + pending-edit rules as School.

## 4. Decided (user, 2026-11-30)
1. **Increment curve:** the table above is right (below 90% = 0; 90–95% = 10%; +2% per point above 95; 100% = 20%).
2. **Leave, holidays, weekly off:** not counted. They drop out of "possible", so they neither help nor hurt the %.
3. **Year:** January–December. Increments take effect from 1 January.
4. **Applying the increment:** the system proposes each person's increment from the curve. The chairman can
   approve, change or reject it. If the chairman does nothing, the proposal applies automatically as calculated.

## 5. Still open (proposed defaults in brackets)
5. Who writes the duty lists per job title? [HQ manager and chairman; principal for their own staff]
6. If the supervisor never approves a day? [stays pending and shows as overdue in the inbox; never auto-approved]
7. Grace time for on-time arrival? [10 minutes]
8. Can someone else submit for a staff member without the app? [yes, their supervisor can fill the sheet; it is marked "entered by"]
9. "Principal" = the existing madrassa principal login? [yes; the approvals screen lives in Office, madrassa code is not touched]
