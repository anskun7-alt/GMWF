# Own branch only, round 2 + School over the LAN (2026-12-09)

User: "why are other branches' data being downloaded and being uploaded from the Gujrat PC, and is
uploading as Gujrat's data as well. We need to be stricter: the dispensary servers will be working
only for their own branch, and the server will also now route the school data." Later: "the server
branch will also be locked automatically via the user details".

Round 1 (2026-12-04, `branch_scope.dart`) covered sweeps, direct saves and most `local_storage`
downloads. This round closes what it missed.

## What was found (code + this PC's logs)

| # | Where | What went wrong |
|---|---|---|
| 1 | `lan_server.dart` identify | A desk's branch was replaced by the SERVER's branch (`_senderBranch`). A record with no branch from a Jalalpur desk was saved and uploaded as Gujrat's. |
| 2 | `lan_server.dart` `_routeMessage` | With a server branch set, every message went to every desk (any branch). |
| 3 | server: any message | Saved and uploaded whatever branch it named: other branches were uploaded "from the Gujrat PC". |
| 4 | `SyncService.start` | Accepted any branch from any screen: guardian screen (child's branch, fallback `gujrat`), exec dashboards (first branch / `karachi`), all branches as "authorised". This started the stock book, desk settings and the refresh fan-out for that branch. |
| 5 | `refreshPrescriptions`, `initialFullDownload` patients step | No branch check. |
| 6 | Madrassa downloads | No branch check at all; `all` / `main` / `hq` / empty fanned out to every branch. |
| 7 | School `syncNow` / `fetchRemoteSchoolData` | No check; no branch = `gujrat` + every branch. |
| 8 | Requests feed (`branchesFor`) | `all` / another branch from a screen or push payload read that branch. |
| 9 | Users download | Root `/users` (all branches) stored on every PC. |
| 10 | Firestore structure sanitizer | Read every branch (and every branch's users) once per PC, any role. |
| 11 | SyncService upload loop | `action.branchId ?? data.branchId ?? this PC's branch`: an item with a mismatching or missing branch was filed under this PC's (or Karachi). |

Evidence on this PC (`gmwf_sync.log`): a Jalalpur doctor login received Gujrat tokens over the LAN
(`refused save_entry for branch "gujrat" (home jalalpurjattan)`), Jalalpur stock pools and Karachi
biometric devices on the same PC, "records with no branch are filed under karachi" lines.

## What changed

- **LAN gate** `lib/realtime/lan_branch_gate.dart` (pure rules) used by `lan_server.dart`:
  - a desk signed in to another branch is refused at identify (`lan_branch_refused` event, close 4009);
    HQ Manager / Chairman / CEO desks and not-yet-logged-in desks may connect;
  - a record of another branch, or with no certain branch from an HQ account, is HELD: kept in box
    `lan_other_branch_held` on the server, logged (one line per kind per 10 min), ACKed; never saved,
    forwarded or uploaded. A record with no branch from a desk of this branch = this branch;
  - control messages and `all`/`global` (app-wide) messages are not gated.
- **Desk:** `RealtimeManager.branchRefusedNotifier`; the desk pill shows "Server PC: other branch"
  (`LanCause.otherBranch`). The desk then works through the cloud under its own branch.
- **Server branch locked** (`server.dart` `_lockedBranch`): a non-HQ account signed in on the server
  PC fixes the server's branch to its own; "Server location" only lets you pick the camp.
  HQ accounts keep the saved location.
- **Upload gate** `BranchScope.uploadHoldReason` in the SyncService queue loop: held (kept, logged
  once per 30 min) when the item's branch and its record's branch differ, a non-HQ PC holds another
  branch's record, or an HQ account with no branch uploads a branch record with no branch (was
  Karachi). Account / employee moves and requests may name another branch.
- **Sync branch** `BranchScope.scopedSyncBranches`: non-HQ = own branch only (guardians keep the
  child's branch).
- **Downloads guarded:** prescriptions, first-start patients, madrassa (students, logs, listeners,
  all-data; `all` = own branch for non-HQ), School cloud sync, requests feed, users (other branches'
  accounts are not stored; HQ / no-branch accounts are), sanitizer (HQ only).
- **School over the LAN** `lib/realtime/school_lan_share.dart`: a School record queued for upload is
  also sent as `school_record_saved`; the server keeps a copy and forwards it to the branch's desks;
  receivers merge it with `SchoolMerge` and store it without queueing. Only the saving PC uploads.
  (Hooked in `enqueueSync`; `school_store.dart` untouched — another session had it open.)

## Not changed / open

- Nothing is deleted. Other-branch data already on a PC stays there (hidden by the existing
  screen filters); held queue items stay in the queue.
- Biometric punches (`zkteco_network_service` root `biometric_punches`, device collectionGroup when
  the branch is null) still read every branch — needs a device→branch rule.
- Several screens keep their own "executive" role lists (see the audit table in the session notes):
  they decide what a screen shows, not what is downloaded.
- `homeBranch() == null` (no login yet, or a non-HQ account with no branch) still lets everything
  through, as before.
- Older desks refused by a new server keep retrying the connection (log line once per 30 min).
  New `school_record_saved` on an OLD server would be queued into `sync_records`: update all PCs of
  a branch together.
- Not seen in the running app or across PCs.

## Tests

`sandbox/branch_strict_lan_test.dart` (14). `sandbox/lan_*_test.dart`, `branch_scope_test`,
`request_*`, `outbox_rebuild_test`, `stock_lan_fixes_test`: 98 pass. Build check passed.
