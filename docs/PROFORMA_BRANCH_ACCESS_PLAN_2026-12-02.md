# Proforma per branch: plan (2026-12-02)

User request: a Dispensary screen, HQ Manager and above only, that decides which master-proforma
medicines each branch sees, and adds new medicines to the proforma with a short wizard.

Status: **plan only, waiting for the user's answers (section 5).** Nothing built yet.

## 1. What exists today (from the code)
- The master list is hard-coded in `lib/services/master_proforma_service.dart` (`_defaultProformaList`)
  and copied into the local Hive box `master_proforma_catalog`. `getAllProformaItems()` returns it.
- New items (`saveProformaItem`) and edits go **over the LAN only** (`save_proforma_item` /
  `proforma_item_updated`). `sync_service.dart` says it plainly: "The master medicine catalog is local
  (shared over LAN, no cloud copy)". So a medicine added at HQ never reaches Gujrat or Karachi today.
- Readers of the list: `add_medicine_page.dart` (proforma page), `inventory_update.dart` (Update Stock),
  `MasterProformaService.findExact*` (used by doctor / dispensar search), `stock_reader.dart`.
- Who may manage the catalog today: `MasterProformaService.canManageProformaCatalog` (anything containing
  chairman / president / manager / admin / supervisor, minus doctor / dispens / hybrid / reception).
  The biometric screens use a stricter list: server, hq, admin, superadmin, ceo, chairman, director.

## 2. Data
One small cloud document, plus a local copy on every PC:
- Firestore `app_config/proforma_branch_access`:
  - `hidden`: `{ branchId: [barcode, …] }` — the list a branch does NOT see (default: everything visible,
    so a new branch or an old PC sees the full list as today).
  - `added`: `{ barcode: { item fields, addedBy, addedAt } }` — medicines added from the wizard.
  - `updatedAt`, `updatedBy`, and a short `history` of changes (who hid / showed what, when).
- Local Hive box `proforma_branch_access` with the same content.
- Branch ids go through the existing branch rule (`BranchDirectory`), never raw names.

## 3. How it reaches every PC
- **Save (HQ screen):** write Hive at once, send a LAN event (`proforma_access_updated`) to PCs on the
  same LAN, and write the cloud doc by REST (`LanFirestoreGate.mergeDoc`, the same path user preferences use).
  If offline / quota is used up, it is queued and retried, like other uploads.
- **Other branches:** the LAN server PC (or a PC with no LAN link) reads the cloud doc
  (one read on start, then a live listener or a 2-minute check; one document = very few reads),
  stores it, and forwards it to its desks over the LAN at once.
- **Merge rule:** newest `updatedAt` wins for the whole document (only HQ writes it, so clashes are rare).

## 4. Screens
- New page `lib/pages/dispensary/proforma_access/proforma_access_page.dart` on the Office ERP kit
  (`office_erp.dart`, `context.comfort`, `GIcons`, no SoftPalette):
  - Tab **By branch**: toolbar (search, type filter, "show only hidden") + table: barcode, medicine, type,
    dose, then one tick column per branch. Bulk "show all / hide all for this branch" in the column menu.
  - Tab **Added medicines**: list of wizard-added items, with edit (fields, not barcode).
  - Tab **History**: who changed what.
  - Right panel on a row: full details + per-branch switches + stock in each branch (read-only, via `StockReader`).
- **Add medicine wizard** (dialog, 3 steps): (1) name / formula; (2) kind (oral, injectable, infusion,
  nebulization material, dressing / other consumable) and form (tablet, capsule, syrup, suspension, drops,
  injection, infusion, cream, inhaler, …); (3) one or more doses, each with a unit (mg, ml, g, mcg, IU, %, cc),
  default price, and which branches see it. One proforma row per dose, each with the next free 3-digit
  barcode and an item code made the existing way (`MED-…`, `adjustBarcodeForType`). Duplicate check with
  `findExactNameDoseTypeMatch` before saving.
- **Filtering:** a single helper `ProformaBranchAccess.visibleFor(branchId)` used by the proforma page,
  Update Stock and the doctor's search. HQ / Admin users and the new screen always see everything.
- Nav: an item under Dispensary, shown only to the allowed roles.

## 5. Open points for the user
1. **Where it syncs:** cloud doc + LAN forward as in section 3? (Today the catalog has no cloud copy at all.)
2. **Who counts as "HQ Manager and above":** Server, HQ, HQ Manager, Admin, Super admin, Chairman, CEO,
   Director? Not branch managers or supervisors?
3. **Hidden but in stock:** if a branch still has stock of a hidden medicine, should it stay visible there
   (and dispensable) until the stock is used up, or be hidden anyway (stock kept, just not shown)?
4. Should wizard-added medicines also go into the hard-coded seed list in a later app update, or live only
   in the cloud doc?

## 6. Rules kept
- Hiding never deletes stock, movements, prescriptions or history.
- Nothing is deleted from the catalog; a mistaken added medicine is hidden from all branches.
- Tests in `gmwf/sandbox/proforma_branch_access_test.dart` (temp-dir Hive, `SyncService.suppressUploadsForTests = true`):
  visibility filter, merge rule, barcode assignment, duplicate check, role gate.

### Answers (user, 2026-12-02)
1. Sync: **cloud doc + LAN forward** (section 3).
2. Roles: **HQ / Admin / Server group and also branch managers / supervisors** (the existing
   `canManageProformaCatalog` rule plus server, hq, ceo, director).
3. Hidden but in stock: **hide anyway.** Stock is kept, just not shown or dispensed in that branch until shown again.
4. Wizard medicines live in the **cloud doc only**, merged into the list on every PC.

### Adding medicines and batches (user, 2026-12-02)
- **New medicine (catalogue):** only through the HQ wizard. Update Stock's "Register New" tab opens the same
  wizard (one path; it syncs to all branches).
- **Monthly batches:** the Add Medicine page (Guided / Express). It gets the "Stock month" picker.
- **Update Stock:** single top-ups and corrections only; never creates catalogue items.
- **Request from HQ:** a branch that searches for a medicine hidden for it can send a request. It can be
  approved by a branch manager, HQ manager, chairman or supervisor. Approving switches the medicine on for that
  branch. Every request, approval and rejection is kept in the audit.

## Progress
- 2026-12-02: plan written; answers received; building.
- 2026-12-02: built. Not checked in the running app or across PCs; not committed.
  - Store + sync: `lib/services/stock/proforma_branch_access.dart` (Hive box `proforma_branch_access`,
    LAN event `proforma_access_changed`, cloud doc `app_config/proforma_branch_access`, newest entry wins).
    Started in `main.dart`; LAN server applies desk changes, forwards cloud changes and sends the full state
    to a desk on connect (`server.dart`); desks apply it in `realtime_router.dart`.
  - Screen: Dispensary › Proforma per branch (`lib/pages/dispensary/proforma_access/`, module `proforma_access`,
    permission `manageInventory`): By branch matrix with switches + bulk change, Requests (approve / reject),
    Added medicines, Changes. Branch managers / supervisors change their own branch only.
  - Wizard: `proforma_add_medicine_wizard.dart`. Barcodes: after the highest of the group (medicines 001–799,
    consumables 800–899); numbers still on stock records are never reused (so 062 is not handed out again).
  - Filters: Add Medicine list, Update Stock list, doctor's prescribing list. Add Medicine's no-match state shows
    hidden matches with "Request from HQ". Register New (Update Stock / Add Medicine) opens the wizard; the old
    register form is kept in code, unused.
  - Add Medicine has the "Stock month" picker (Guided + Express).
  - Tests: `sandbox/proforma_branch_access_test.dart` (7, all pass).
- Limits: two PCs adding a medicine offline at the same moment could pick the same barcode (each reads the cloud
  first when online). A new branch sees every medicine until HQ hides some.
