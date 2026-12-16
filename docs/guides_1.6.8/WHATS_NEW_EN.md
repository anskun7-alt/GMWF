# GMWF 1.6.8 — What is new, and what to avoid

For reception, doctors, dispensers, supervisors and managers.

---

## 1. Before you start

@rules: + Update **every PC of the branch** on the same day, the **server PC first** || + Close GMWF and open it again after the update || - Working with some PCs on the old version: they skip the new parts

---

## 2. What is new

**Reception**

@tiles: card | Change CNIC | In **Fix family**: choose who moves, who stays, and what happens to the spouse || family | One family | Husband, wife and their children show together || token | Medicine still left? | Ask for an **injection only** or an **emergency** visit || check | Another desk was faster? | The window says the token is already given

**Doctor**

@tiles: warn | Allergies and illnesses | Add them in Visit history. The app warns if you give such a medicine || family | Whole family or some | Each person: **Has it**, **Immune** or **Not known** || list | Families together | Tokens of one family sit together. Turn off with the **Families** button || clock | 1 to 3 days | Tablets for all the days. Injections and drips for **one day**

**Dispenser**

@tiles: clock | Days come from the doctor | "Days given" is gone from the dispense screen || list | Requested +50 | The medicine was already asked for || ruler | Shelf count | Ledger › Shelf count: today's count beside the last two

**Supervisors and managers**

@tiles: approve | Faster approvals | The other desks see a decision at once || edit | Token exceptions | Branches › Token exceptions: switch each kind per branch || plus | New stock | Approval only in **Gujrat**. Change it in Branches › Medicines

---

## 3. Avoid: the same patient twice

@flow: search | Search the **CNIC** || phone | Not found? Search the **phone** || user | Still not found? Search the **name** || plus | Only then **Register**

@rules: + The name is already there? Press **Use this patient** || + Wrong CNIC? **Change CNIC** in Fix family || - Registering again because the CNIC, name or age is **wrong** || - A **made-up** CNIC, or all zeros || - Saving a wife, husband or adult son as a **child** || - Deleting a patient and registering them again

@tiles: family | A child | Goes under the father's or mother's CNIC, never a CNIC of their own || link | Husband and wife | Each has their own CNIC. **Link** them as spouse || check | Saved twice already? | Tell a manager: Patients › **Merge these 2**

---

## 4. Avoid: two tokens for one patient

@rules: + Press **Issue** once and wait for the number || + **Token already given**? Press **Cancel** || - Pressing Issue again because it looks slow || - A new visit while medicine is left, unless it is an **emergency** || - Registering the patient again to get another token

---

## 5. Avoid: the same stock twice

@flow: eye | Look for **Requested +50** on the row || list | Open **Requested** to see who sent it || plus | Not there? Then press **Add**, once || clock | In **Gujrat**: wait for the approval

@chips: warn | Requested +50 | Somebody already sent it. Do not send it again || warn | This was already added | Press **Do not add**, unless it really came twice || warn | Entered 2× | Two records of the same stock. Press **Merge batches**

@rules: + Write the **invoice number** of the delivery || + Shelf and app differ? Write it in **Shelf count** || - Adding stock to make the number **match the shelf** || - Two people entering the **same delivery**

---

## 6. "Not uploaded yet" is not lost

@rules: + It is saved on this PC and goes up **by itself** || + Keep the PC on and connected || - Entering it **again** on this PC or another one

---

## 7. Send family requests with care

@rules: + Read **After approval** at the top before sending || + Write a clear **reason** || + One request per family, then wait || - Choosing **Same person** for two different people

---
Not sure? Stop and ask your supervisor before you enter it a second time.
