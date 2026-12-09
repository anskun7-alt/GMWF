# GMWF 1.6.7.3 (patch 3 of 1.6.7) — Release notes

Date: 9 December 2026 · Branch `1.6.7` · Follows 1.6.7.2 (same day). Everything in
`RELEASE_NOTES_1.6.7.2.md` is included.

**Update all PCs of a branch together** (LAN server first, then every desk), as for 1.6.7.2.

## Short text for the update notice
> Enter Vitals: Enter moves to the next box again, temperature in °C or °F, and on the Hybrid
> desk the vitals window stays inside the token pane.

## Enter Vitals (reception and Hybrid desks)
- **Enter moves to the next box** again: Systolic → Diastolic → Temperature → Sugar → Weight,
  then Enter issues the token. (Enter had been issuing the token from the first box.)
- **Temperature in °C or °F:** a dropdown next to the Temperature box. Whatever the receptionist
  picks stays their default until they change it. Checks: 30–45 °C, 86–113 °F.
- The doctor, the dispenser, patient history and branch records show the temperature in the unit
  it was entered in (e.g. "98.6°F"). Older tokens show correctly too.
- **Hybrid desk:** the vitals window opens inside the token pane only. Today's Tokens and the
  Dispense pane stay visible and can be used while it is open.
- If another patient is opened while the vitals window is open, the window closes and nothing is
  issued, so vitals can never be saved on the wrong patient.
