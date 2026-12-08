# Family links between CNICs — plan (2026-12-07)

Asked by the user on 2026-12-07. Nothing is built yet. This is a plan to agree on first.

## Why
- Today a family is "everyone on one CNIC": the adult and the children registered under it.
- A mother and a father each have their own CNIC, so the same child gets registered twice, once
  under each parent. The app cannot see that the two CNICs are one household.
- Goal: link CNIC to CNIC (husband, wife, father, mother …) so that
  1. a child is registered once, and found from either parent's CNIC;
  2. typing one person's CNIC shows the whole family;
  3. the Patients screen shows these relations.

## How it works for the user (kept simple)
One sentence, one button: **"Link a relative"**.

1. Open a patient (an adult with a CNIC). Press **Link a relative**.
2. Type or scan the other person's CNIC. The app shows who that is (name, age, branch).
   If that CNIC is not registered, it offers "Register this person first".
3. Pick the relation from a short list, read as a sentence:
   **"Ayesha is the [Wife] of Ahmed"**.
   List: Husband · Wife · Father · Mother · Son · Daughter · Brother · Sister · Guardian.
4. Press Save. The other side is filled in by the app (Wife ↔ Husband, Father ↔ Son/Daughter by
   gender). The user never enters a link twice.

Removing a link: "Remove link" with a reason. The link is marked removed, never deleted.

## What the user sees afterwards
- **Reception (token screen / Register Patient):** after a CNIC is typed, the family list shows
  the person's own family first, then each linked family under a small heading
  ("Wife — Ayesha", with her children). One CNIC is enough to find anyone in the household.
- **Registering a child:** the "one name per family" check also looks at the husband / wife's
  CNIC. If "Ali" is already a child under the father, registering "Ali" under the mother shows
  the existing warning card: "Already registered under Ahmed (father) — Use this patient".
  This is what stops the double registration.
- **Patients screen:** the panel's Family section becomes a small tree: parents on top, the
  person and spouse in the middle, children below; each name opens that patient. The Family
  column counts linked relatives too. A "Has links" filter. Link a relative / Remove link
  buttons here (labelled, no hover-only controls).
- **When a link is made and both sides already have a child with the same name:** the app
  lists them ("Ali is under both parents") and offers the existing **Merge** for each pair.
  Never merged automatically.

## Rules
- A link joins two **adult CNICs**. Children stay registered under ONE CNIC (their record and
  id do not change); the link is what makes them show under the other parent.
- Only husband–wife links share children. Father / mother / brother / sister links between two
  adults show the relative in the tree but do not mix their children.
- Several links per person are allowed (two wives, parents and a spouse…).
- One link per pair of CNICs. Saving the same pair again changes the relation.
- A link to a deleted patient is hidden, not removed; it shows again if the patient is restored.
- Nothing is deleted. Every add / change / remove goes to the patient audit log with who and why.
- CNICs in links are stored with dashes (the one CNIC rule).

## Data (efficient for the system)
- One small record per link, in its own box `family_links_v1`:
  key = the two CNICs in order (`<cnicA>|<cnicB>`), fields: `a`, `b`, `relation`
  (`spouse` / `parent` / `sibling` / `guardian`), `aRole` / `bRole` (the words shown),
  `branchId`, `createdBy`, `updatedAt`, `removed`, `removeReason`.
- Patient records are NOT changed. No copy of the link is written on the patients, so there is
  nothing to keep in step and no extra patient uploads.
- Reads go through one service (`FamilyLinks`): an in-memory index CNIC → links, rebuilt only
  when the links box changes. A family lookup is a handful of key reads, never a scan of all
  patients.
- Sync: newest `updatedAt` wins. LAN: one new event `family_link_changed` (older builds ignore
  it). Cloud: one document per link, written once when made or changed — a link costs one
  write, and a branch makes few links per day.

## Phases
| Phase | What | Checked by |
|---|---|---|
| A | `FamilyLinks` rules + storage + index (no screens): add, change, remove, household of a CNIC, inverse relation words, cross-CNIC same-name check | unit tests |
| B | Patients screen: tree in the panel, Link a relative dialog (`GmwfDialog`), Remove link, Family column + filter | widget tests + seen in the app |
| C | Reception: linked families in the CNIC family list; child-name warning across husband / wife | tests + seen in the app |
| D | Sync: LAN event + cloud document + download; deleted / restored patients | LAN tests, two PCs |
| E | Dry run: children with the same name under two linked parents; count only, merge needs the user's yes | dry-run numbers |

Each phase ends with its tests passing and a build check; B and C are looked at in the running
app before D starts. All PCs of a branch are updated together (new LAN event).

## To decide (user)
1. Relation list: is Husband / Wife / Father / Mother / Son / Daughter / Brother / Sister /
   Guardian right, or shorter?
2. Who may add a link: reception staff too, or only branch manager and above? (Proposed:
   reception may add; removing needs branch manager or above, with a reason.)
3. May a link point at a CNIC that is not registered yet (stored as CNIC + name only), or must
   both be registered patients? (Proposed: both registered — simpler and no half records.)
4. Links across branches (father in Gujrat, mother in Karachi): allowed? (Proposed: yes; the
   link is filed under the branch that made it and shown wherever either patient is.)
5. Should children also be shared with a linked **father / mother** of the adult (grandparents
   see grandchildren)? (Proposed: no — tree only.)

## Progress
- 2026-12-07: plan written. Nothing built.
