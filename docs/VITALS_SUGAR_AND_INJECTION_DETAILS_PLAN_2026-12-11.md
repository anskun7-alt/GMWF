# Sugar test type in vitals + injection / drip details for the doctor (plan, 2026-12-11)

Nothing built yet. Questions for the user are in section 6.

## 1. What is there today (checked in the code)
- **Vitals** (`receptionist/token_screen.dart` ~4479): one box "Blood Sugar (mg/dL)", digits only, saved on the token as `vitals.sugar` (text). Nothing says if the patient was fasting, just ate, or ate 2 hours ago, so the doctor cannot tell if 160 is high or normal.
- **Doctor's medicine lines** (`doctor/doctor_right_panel.dart` ~3227): an injection / drip line holds only name, form, dose and `quantity`; `timing` and `meal` are left empty for injections. There is no place for route (IM / IV), body site, what it is mixed with, how much diluent, or which drip it goes into. Today the doctor says it out loud or writes it on paper; the dispenser / nurse has to remember.

## 2. Part A: sugar test type (reception)
- Beside the sugar box, a dropdown (`GmwfSelect`) **"Test"**, required when a sugar figure is typed:
  - **FBS** – Fasting (nothing eaten for 8+ hours)
  - **RBS** – Random (any time)
  - **2-hr PP** – 2 hours after a meal
  - **HbA1c** – (%, only if a lab report is shown; box switches to %)
- Optional small chips under it: **Known diabetic** · **On insulin** · **On tablets** (DM history, saved on the token; carried to the next visit as a hint, not forced).
- Optional box **"Last meal ~ h ago"** for RBS (1–24).
- Saved as `vitals.sugarType` (`fbs` / `rbs` / `pp2` / `hba1c`), `vitals.sugarUnit` (`mg/dL` / `%`), `vitals.lastMealHours`, `vitals.dmHistory` (list). `vitals.sugar` stays the figure as text, so old builds and old screens still show it.
- **Doctor sees** "Sugar 182 mg/dL · FBS" with a colour tag from one rule file (`lib/services/vitals/sugar_rules.dart`, like `VitalEvaluation`):
  - FBS: < 70 LOW · 70–99 normal · 100–125 WATCH (pre-diabetes) · ≥ 126 HIGH
  - RBS / 2-hr PP: < 70 LOW · < 140 normal · 140–199 WATCH · ≥ 200 HIGH
  - HbA1c: < 5.7 normal · 5.7–6.4 WATCH · ≥ 6.5 HIGH
  - No test type (old tokens) = figure only, no tag (never guess).
  - Ranges to be confirmed by the doctors (question 1).
- Also on: patient history (sugar trend with the test type), prescription PDF vitals line ("Sugar: 182 mg/dL (Fasting)").
- Keyboard flow stays: BP → BP → Temp → Sugar → **Test** → Weight → Enter. Typing F / R / P in the Test box picks it.

## 3. Part B: injection / drip details (doctor's right panel)
When the doctor adds an **injection** or **infusion**, the line opens a small "How to give" row (only for these forms; tablets etc. unchanged). Every field is a dropdown with short medical forms; nothing is typed except numbers.

**Injection line**
| Field | Choices |
|---|---|
| Route | **IM** (into muscle) · **IV** (into vein) · **SC** (under skin) · **ID** (into skin) · **IV slow push** · **In drip** |
| Site (IM / SC / ID only) | **Deltoid** (shoulder muscle, the default for IM) · **Gluteal** – ventrogluteal / dorsogluteal (hip) · **Vastus lateralis** (thigh) · **Abdomen** (SC) · **Forearm** (ID) |
| Side | **L** · **R** · (none) |
| Mix with (diluent) | **WFI** (water for injection) · **NS** 0.9% · **Lignocaine 1%** (for painful IM, e.g. Ceftriaxone) · none |
| Diluent amount | **2 / 3.5 / 5 / 10 ml** or a number |
| Mixed in same syringe with | another injection line of this prescription (e.g. Diclofenac + Dexa) |
| Given | **Stat** (now) · **Once daily** · **BD** · **TDS** · for **n** days (days already exist) |

**Infusion (drip) line**
| Field | Choices |
|---|---|
| Fluid | already the medicine: **NS** 0.9% · **RL** · **D5W** · **DNS** · **D10** … |
| Volume | **100 / 250 / 500 / 1000 ml** |
| Add to this drip | one or more injection lines (e.g. Ceftriaxone 1 g into NS 100 ml; Inj. Kcl into RL) |
| Rate | **drops / min** (number) or **over n min / h**, or **Stat / fast** |
| Cannula | size is already picked at the dispenser (§4zz-i) |

- An injection "Added to drip" shows indented under its drip; the drip shows "+ Ceftriaxone 1 g".
- **Checks (warn, never block):** a mix not in a small known list shows "Check this mix"; IV route on an IM-only item (e.g. Depo / oily injections), a site without a route, a dorsogluteal site for a child under 2 ("prefer thigh"), more than 2 ml into the deltoid for an adult or 1 ml for a child ("the shoulder takes up to 2 ml; use thigh or hip, or split the dose"). The list of known safe / unsafe mixes comes from the doctors (question 3); we do not invent drug compatibility.
- **Saved on the line** as one map `admin`: `{route, site, side, diluent, diluentMl, mixWith: [lineIds], intoDrip: lineId, rate, rateUnit, freq}`. `timing` / `meal` stay as they are. Older builds keep the extra map and ignore it (to verify on the LAN path: the prescription line is sent as a map, so extra keys should pass; a test will prove it).
- **Stock:** unchanged in Part B1. Later option (question 4): a diluent picked from stock (WFI ampoule, Lignocaine) is taken from stock at dispense like the envelope / drip set today.

**Who sees it**
- **Dispenser / nurse** (dispense form): a clear card per injection: "Ceftriaxone 500 mg — IM · Deltoid (shoulder) R · mix with Lignocaine 1% 2 ml". Drips: "NS 100 ml + Ceftriaxone 1 g · 40 drops/min".
- **Prescription PDF**: same one-line text under the medicine.
- **Templates**: doctor templates keep the `admin` map, so "Diclo + Dexa IM deltoid" is one click.
- **Patient history**: the line shows route and site, so the next doctor sees "IM deltoid R yesterday".

## 4. Steps
1. Rules files + tests: `sugar_rules.dart`, `injection_admin.dart` (fields, labels, short forms, checks, one-line text). No screens.
2. Reception: Test dropdown + DM chips, saved on the token; doctor card + history show the tag.
3. Doctor panel: "How to give" row for injections / drips, mix and "add to drip" links, templates.
4. Dispenser card + prescription PDF line + patient history line.
5. LAN check: prescription with `admin` and token with `sugarType` sent desk → server → desk, older build ignores it (test like `sandbox/lan_*`).
6. (Optional, after questions) diluent from stock; known-mix list from the doctors.

All PCs of a branch must be updated together for the dispenser to see the details the doctor sets (an older dispenser build just shows the medicine as today).

## 5. Is it possible?
Yes. Both parts are extra fields on records that already exist (token vitals, prescription lines), shown through shared controls (`GmwfSelect`, chips). No change to stock rules, tokens, LAN events or uploads is needed for Parts A and B.

## 6. Questions for the user
1. Sugar ranges in section 2: are these what your doctors use?
2. Should reception also take **Pulse** and **SpO2** while we are here?
3. Who gives us the list of mixes that are OK / not OK (doctor in charge)? Until then only the general warning shows.
4. Should the diluent (WFI, Lignocaine) be taken from stock automatically when picked?
5. Must the doctor fill route / site for every injection (required), or optional with a reminder?

## 7. Fewer clicks + where it fits on today's screens (user, 2026-12-11: "does this not feel complicated for doctors")
- **No new boxes on the doctor's list.** In `doctor_right_panel.dart` (~2850–2905) injection / drip rows show "—" in the Timing and When columns. Those two columns take the details as two pills (same `pillDropdown`): Timing → route + site ("IM · Shoulder R", drip: "IV drip", injection in a drip: "Into NS drip"); When → mix ("Ligno 2 ml", drip: "40 drops/min"). Rows do not get taller. Narrow (compact) panel: the grey line under the name becomes "Injection · IM · Shoulder R · Ligno 2 ml · Qty 1"; tapping the name opens the existing edit dialog (`_addMedicineDialog`) with a "How to give" part.
- **Pre-filled, usually 0 clicks:** each medicine has a usual way (set by the doctors, then the doctor's own most-used choice); tapping a pill opens quick buttons (IM / IV / SC, Shoulder / Thigh / Hip, L / R, 1 / 2 / 3.5 / 5 ml), one tap per change. An injection is put into a drip with one tap ("Into drip") and shows indented under it. Templates and "Same as last time" keep the details.
- **Vitals:** the Test dropdown sits beside the sugar box like the temperature unit beside temperature; default RBS, keys F / R / P. The existing SUGAR tile (`PatientInfo.evaluateSugar`, dispense form ~3184) shows "FBS · fasting" in its small second line and colours by the test type.
- **The app remembers the patient:** diabetes chips (Known diabetic / On insulin / On tablets) come pre-ticked from the patient's last visit; reception confirms with one look (they are shown ticked and can be unticked, never hidden). The doctor's card shows "Known diabetic · last sugar 210 FBS (3 visits ago)" and "Regular medicines: Metformin 500 mg (last given 02-12-2026)" from past prescriptions. Limit: only visits this PC / its LAN server holds (history older than ~6 months is in the archive and read only on demand); a patient seen only at another branch shows nothing.

## 8. The app learns each doctor's choices (user, 2026-12-11: "make sure algorithm learns about the choices perfectly")
- **What it learns, per medicine (catalogue code, else name + form + strength):** route, site, side, diluent + amount, mixed-with medicine, drip it goes into, drip rate; for vitals the usual sugar test per patient (diabetic patients' last test type).
- **Order of the pre-filled choice:** (1) the doctor's own choice for this medicine, once they picked the same thing at least 2 of their last 5 times; (2) else the branch's most-used choice (all doctors, last 60 days); (3) else the doctors' "usual way" list; (4) else nothing (pill shows "Pick"). Age matters: a child (< 12) learns separately from adults (site / amount differ), so a child is never pre-filled with an adult deltoid 3.5 ml.
- **Recent choices weigh more:** each use counts 1, halved every 30 days, so a doctor who changes habit is followed within a few days. A pick the doctor changes right after it was pre-filled counts as a correction (weighs double for the new choice).
- **Never learns a warned choice:** a choice that showed a check warning (IV on an IM-only drug, too many ml in the shoulder, a mix not on the safe list) is saved on the line but never becomes a pre-fill.
- **Where it is kept:** box `doctor_choice_memory` on this PC, filled from saved prescriptions (also those arriving over the LAN, so the server PC learns from every desk); a one-time fill from this PC's last 60 days of prescriptions. Nothing new on the LAN or the cloud. A new PC starts from the branch list once its LAN server has prescriptions.
- **The doctor sees why:** a pre-filled pill has a small dot; hovering / long-press says "Your usual (4 of last 5)" or "Branch usual". "Forget this" on the pill resets it for that medicine.
- **Tests:** given histories → the expected pre-fill; a warned choice never learned; child vs adult apart; a habit change followed after 2 picks.

## 9. Enter Vitals must get lighter, not heavier (user, 2026-12-11: "feels a little congested … adding the sugar fasting things will make it look even worse")
- Today's window (screenshot): patient bar, BP as two big boxes, Temperature + unit dropdown, Sugar, Weight, "Days suggestion", then two buttons. Every box is a full 56 px field.
- **New layout (no new rows for sugar):**
  - One compact grid, two columns on desktop: **BP** (120 / 80 in one field-pair) | **Temp** (°F / °C as a tiny toggle INSIDE the field's end, not a separate dropdown) — **Sugar** | **Weight**.
  - The sugar test is 3 small letters inside the sugar field's end: **R · F · PP** (one tap, keys R / F / P); HbA1c only from "More" (rare). No extra box, no extra row.
  - The colour tag shows inside the field as the figure is typed (green / amber / red dot + "High for fasting").
  - Diabetes chips (Known diabetic / insulin / tablets) are NOT shown as a row: a single "Diabetic" toggle chip in the patient bar, pre-ticked from the last visit; the details only when tapped.
  - Fields 44 px tall, labels inside, weight marked optional in grey. The patient bar shows name + Adult + age in one line.
- Goal: the window is SHORTER than today on a laptop screen, with sugar type included; checked by a render test at 1366 × 768 and at phone width.

## 10. Where it is switched on: per camp AND per session (user, 2026-12-12)
- User: "only Karachi Haji Camp evening has it on by default and all others off, even Haji Camp morning and Saddar"; on / off in Branches management; sessions controlled along with camps.
- **Built (2026-12-12):** desk setting `DeskSetting.careDetails` (field `patientCareDetails`, dated `patientCareDetailsAt`), travels like the other desk settings (this PC, cloud `branches/<id>`, LAN server → desks in `branch_settings_changed`; nothing new on the wire). The value is a map keyed `all` / `<camp>` / `<camp>@<session>` / `@<session>`; the most exact key wins, then the built-in default (`careDetailsDefaultOn`: Karachi + Haji Camp + evening only). Camp mode (together / separate) does not apply to it.
- Read with `BranchDeskSettings.careDetailsOn(branch, camp:, session:)`. Every screen of Parts A / B asks this with the TOKEN's own camp and session (not the clock), so a morning token opened in the evening follows the morning rule.
- **Branches management** › branch panel › card "Sugar test and injection details": one row per camp (or the branch), one switch per session the camp runs; "(default)" while nothing is stored. HQ and the Chairman change it (same rule as the medicine switches).
- Off = the desks work exactly as today (no Test letters in vitals, no How-to-give pills, nothing extra on the dispenser card or PDF). Values already saved on a token / prescription are still SHOWN everywhere, even where the switch is off (never hide what a doctor wrote).
- Tests: `sandbox/care_details_setting_test.dart` (3).
- **Open:** the other branch rules (medicine names, medicines listed, stock approval) are per camp only, not per session; extend them to `camp@session` too only if the user wants morning and evening of one camp to differ in those as well.
- **Jalal Pur Jattan (user, 2026-12-12: "has everything enabled by default"):** default ON for every camp and session there (`careDetailsDefaultOn`); a switch set in Branches management still wins.

## 11. Progress (2026-12-12): Parts A and B built behind the switch
Not seen in the running app or across PCs; not committed. Build check passed.
- **Rules:** `lib/services/vitals/sugar_rules.dart` (`SugarRules`: types, ranges from §2, hint, line; `DiabeticMemory`: box `patient_care_flags`, "Known diabetic" per patient on this PC) and `lib/services/vitals/injection_admin.dart` (`InjectionAdmin`: which lines take details (injections / drips; syringes, needles, cannulas, drip sets, nebulization do not), choices, one-line text, warnings; `DoctorChoiceMemory`: box `doctor_choice_memory`, per doctor + medicine, child / adult apart, pre-fill once picked 2 of the last 5 times, else this PC's usual; warned choices never learned).
- **Reception** (`token_screen.dart`, Enter Vitals): where the switch is on, a Test choice beside the sugar box (RBS default; typing R / F / P / H in the box picks it), a live "High for fasting" line, one "Known diabetic" chip (pre-ticked from the last visit on this PC). Saved on the token: `vitals.sugarType`, `vitals.sugarUnit`, `vitals.diabetic`. Off = the box exactly as before.
- **Doctor / dispenser tiles:** the sugar tile colours by the test type and shows "FBS · Diabetic" under the figure (`PatientInfo.evaluateSugar(type:)`); old tokens unchanged.
- **Doctor panel** (`doctor_right_panel.dart`): for injections / drips where the switch is on (or details already saved), the Dose / When cells become "How to give" / "Mix with" (drips: "Rate") pills; the compact panel has "How to give ›". Window `lib/pages/dispensary/widgets/injection_admin_dialog.dart`: route, into which drip, site, side, mix with + amount, same syringe as; drips: drops/min / over n min / h / fast; live "The dispenser sees: …" and warnings. Pre-filled pills have a dot and say why. Templates keep the details.
- **Dispenser card** (`patient_form.dart`) shows the line under the medicine; **prescription PDF** prints it under the medicine name (the PDF has no vitals line, so no sugar there).
- Tests: `sandbox/sugar_and_injection_rules_test.dart` (4), `care_details_setting_test.dart` (3).
- **Not done / open:** patient history line and sugar trend; doctor card hint "Known diabetic · last sugar …"; LAN round-trip test that `admin` / `sugarType` pass desk → server → desk (they ride inside existing maps, not yet proven by a test); diluent from stock; doctors' safe-mix list; the §6 questions (ranges, required or optional) still need the doctors' answers — everything is optional now.

### Progress 2026-12-12 (later)
- **Dispenser saw no "how to give":** the doctor's save copied each medicine field by field and dropped `admin`. Fixed in `doctor_right_panel.dart` (the save now keeps `admin`). LAN test `sandbox/lan_care_details_test.dart` (2): `sugarType` / `diabetic` and `admin` pass through the router; the doctor's vitals copy does not wipe the test type.
- **One syringe for two injections (user):** the window's first choice is "Give it: On its own / In one syringe with X". The mixed injection takes X's route and site (`InjectionAdmin.partnerOf / effectiveOf / mixedInto / lineIn`); doctor pills read "One syringe · IM · Hip L" and "+ X"; the dispenser line and the PDF say it on both lines; syringes and needles count one for the pair (`sharedSyringes`). The "check the safe-mix list" note no longer turns the pill amber. Test added to `sandbox/sugar_and_injection_rules_test.dart`.
- **Hybrid Enter Vitals:** fills the Reception pane (no grey backdrop, no card in the pane), patient in the header with Close, short select labels (°F, 2-h PP; plain words in the menu), weight + days on one line, buttons at the pane bottom. Test `sandbox/vitals_pane_layout_test.dart` (3).
- **Look:** syringes + needles = one slim card (`_buildInjectionSuppliesCard`); doctor and dispenser patient cards use one slim vitals strip (`lib/pages/dispensary/widgets/vitals_strip.dart`) instead of the pastel boxes; the dispenser's strip sits inside the patient card. Test `sandbox/vitals_strip_layout_test.dart` (2).
