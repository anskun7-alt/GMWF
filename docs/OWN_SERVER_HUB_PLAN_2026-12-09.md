# GMWF Hub: our own server for all branches (plan, 2026-12-09)

Status: **plan only, nothing built.** Decisions in section 10 come from the user before any code.

## 1. Goal

One small server of our own (the **GMWF Hub**) that every branch in every city connects to over
the internet. It gives:

- HQ a live view of every branch server;
- relief from the Firestore daily free limit (fewer writes go to Firestore);
- later: in-app chat (with audits) and calls.

## 2. What does NOT change (user, 2026-12-09)

- **Dispensary stays on the LAN.** Tokens, doctor, dispenser and stock keep using the branch LAN
  server exactly as today. A branch with no internet keeps working.
- **Firestore stays.** Phones, the guardian portal, HQ fall-backs and PCs on older builds keep
  using it. Firestore always keeps a full copy until the user decides otherwise.
- **It stays free** (or uses what we already pay for). Only free software.
- **Nothing is deleted** and every record keeps its id.

## 3. Where the hub can live (all run the SAME hub software)

| Place | Cost | Good | Watch out |
|---|---|---|---|
| Oracle Cloud Always Free (4 cores, 24 GB, 200 GB, 10 TB/month out) | $0 | Strong machine, no daily limits | Card may be refused; idle machine can be reclaimed (Pay As You Go upgrade stops it); one home region only; no uptime promise |
| **Our own server at HQ** (small PC, see section 8) | Hardware once + electricity | Fully ours, data stays with us | Needs UPS, steady internet, a public IP or Cloudflare Tunnel; someone on site |
| Hostinger VPS (KVM 1/2/4) | ~$6.5–13/month first term, ~$12–29 renewal | Reliable, support, card already works | Monthly cost |
| HQ PC + Cloudflare Tunnel | $0 | No card, no router changes | Off when that PC or HQ internet is off; call audio cannot pass the tunnel; gmwf.pk must move to Cloudflare DNS |

**Rule: the hub is portable.** It is one program + one database + one config file. It never
depends on the place it runs on, so it can be moved between any of the above (section 7).

## 4. Shape

```
 Branch (any city)                         Hub (one place)                Firestore
 ┌───────────────────────┐   HTTPS/WSS    ┌──────────────────────┐       ┌───────────┐
 │ LAN server PC ◄─ desks │ ─────────────► │ GMWF Hub (Dart)       │ ────► │ backup +  │
 │ (unchanged LAN)        │  outbound only │ PostgreSQL           │       │ phones +  │
 └───────────────────────┘                │ Caddy (HTTPS)        │ ◄──── │ old builds│
 HQ PCs, phones ───────────────────────►  │ coturn (calls, later)│ reads └───────────┘
                                          └──────────────────────┘
```

- Branches connect **out** to `hub.gmwf.pk`, so CGNAT and router settings do not matter in any
  city. Clients always use the **name**, never an IP address (that is what makes moving easy).
- Software: hub in Dart (compiled with `dart compile exe`, shares models/rules with the app),
  PostgreSQL, Caddy (free Let's Encrypt certificate), coturn for calls later, systemd services,
  Ubuntu Server LTS.

### Where it plugs into the app
- `lib/services/cloud/cloud_db.dart` (`CloudDb`) is already the ONE upload path for
  `SyncService` and the LAN server's `ServerSyncManager`, with a kill switch
  (`app_flags` → `cloud_upload_transport`). A third transport **`hub`** is added there: the
  write goes to the hub, the hub answers only once it has stored it, and the hub passes a copy on
  to Firestore. Same paths, same data, same merge rules.
- `lib/realtime/` (LAN) is **not touched**. The LAN server gets one extra outbound connection to
  the hub, like it already has to Firestore.
- Reads stay on the Firestore SDK until a data type is switched (phase 5).

## 5. Safety rules (so nothing breaks during or after the move)

1. **One route switch per data type**, kept in the cloud (`app_config/cloud_route`):
   `tokens`, `prescriptions`, `stock`, `attendance`, `donations`, `madrassa`, `school`, `users`,
   `chat` … each `firestore` | `both` | `hub`. Going back = flip the switch. Old builds ignore it.
2. **Same ids, same "newest wins", same movement ids.** A record arriving twice (both paths) is
   stored once; a stock movement is applied once. So `both` is always safe.
3. **One main store per data type at a time.** Firestore stays main until that type has run on
   `both` for at least a week with matching counts.
4. **Firestore always gets a copy** while any phone or old build reads it. When the hub is main
   it sends Firestore finished records in batches (far fewer writes than today).
5. **Old builds keep working.** The hub reads what old builds still write to Firestore (the
   hub's Firestore key lives only on the hub, never on PCs), so branches can update at different
   times.
6. **A PC keeps an item in its queue until the hub (or Firestore) confirms it.** A hub that is
   down or being moved loses nothing: PCs wait and resend.
7. **The hub is never the only copy:** nightly backups to two other places (section 9).

## 6. Phases (each ends with a check before the next starts)

| # | Phase | What happens | Risk to today's work | Check before going on |
|---|---|---|---|---|
| 0 | Decide | Answers to section 10; get the machine; add `hub.gmwf.pk` | none | machine reachable over HTTPS |
| 1 | Hub alone | Hub + database + HTTPS + logins (per-PC key, per-user sign-in); health page | none | survives a restart; backup restore tested |
| 2 | Branches connect | LAN server PCs connect out; HQ sees each branch live (online, queue size, last upload, version) | none (read only) | every branch shows up for 7 days |
| 3 | Mirror | Route `both` for one data type at a time; hub stores copies; nightly compare report hub vs Firestore per branch / day | none (Firestore still main) | 7 days of matching counts |
| 4 | Old history | Copy older Firestore data into the hub over several days, staying under 50,000 reads/day | none | counts match per month |
| 5 | Switch | Route `hub` for the biggest writers first: tokens + prescriptions → stock → attendance → the rest; hub feeds Firestore in batches | low (one flip back) | a week per type; Firestore writes/day go down (`[CloudUsage]` lines) |
| 6 | Phones | Guardian portal / phones read the hub, Firestore as fall-back | low | a month of steady hub |
| 7 | Chat | 1-to-1 and branch groups, files, sharing app items; audits (section 11) | none (new) | — |
| 8 | Calls | 1-to-1 voice (WebRTC + coturn), then video, then groups (LiveKit) | none (new) | — |

The app can stop after any phase and still be better than today.

## 7. Moving the hub to another server (Oracle ⇄ own server ⇄ VPS)

Done the same way every time; nothing on the branch PCs changes.

1. **Prepare the new machine:** same setup script, same hub version, same config.
2. **Lower the DNS time** of `hub.gmwf.pk` to 5 minutes one day before.
3. **Copy the data:** latest backup restored on the new machine.
4. **Run both for a day:** the old hub forwards every new write to the new one; the compare
   report must match.
5. **Switch the name:** point `hub.gmwf.pk` at the new machine (low-traffic hour, e.g. after
   clinic). PCs reconnect by themselves; queued items wait and resend (rule 6).
6. **Keep the old machine read-only for 7 days**, then switch it off (keep its last backup).
7. **If anything looks wrong:** point the name back. Firestore still has everything (rule 4).

Things that make this work and must stay true: clients use the name only; the certificate is
issued per machine by Caddy (no certificate inside the app); the hub holds no state outside its
database + config file; backups are tested by restoring them.

## 8. Option: our own server at HQ

A small always-on machine of our own (not a desk PC):

- **Hardware:** a mini PC or used business desktop, 4+ cores, 16 GB memory, 512 GB SSD
  (+ a second disk or external drive for backups). Prices: get local quotes (Lahore/Karachi
  markets); no new parts beyond this.
- **Power:** UPS that runs it for at least 1–2 hours + auto power-on after an outage (BIOS
  setting).
- **Internet:** a line with a **public IP** (ask the ISP; PTCL/Nayatel/fibre providers offer it)
  and port 443 forwarded, **or** Cloudflare Tunnel (then gmwf.pk moves to Cloudflare DNS, and
  calls need a relay elsewhere). A second line or 4G backup is worth it.
- **Keep a cloud spare:** with Oracle Free or a VPS ready (phase 0 setup only), section 7 can
  move the hub there within hours if the HQ server fails.
- Fits "nationwide": branches anywhere connect out to `hub.gmwf.pk`; it does not matter where the
  hub physically is.

## 9. Backups and watching

- Nightly database dump, kept 30 days: one copy on the hub machine, one off-site (Hostinger
  web-hosting space as a few large files, Oracle object storage, or the HQ backup disk).
- **Restore test once a month** on a spare machine.
- Health page + a message to HQ when the hub, its disk or a branch connection is down.
- Hub log kept like `gmwf_sync.log` (no per-message console printing, see §4k rules).

## 10. Decisions needed from the user

1. Where first: Oracle / own server at HQ / Hostinger VPS / HQ PC + Cloudflare (trial)?
2. Domain: `hub.gmwf.pk` OK? Where is gmwf.pk registered, and does email run on it (matters for
   the Cloudflare route)?
3. Who looks after the server (updates, backups, restarts)?
4. Which data type to switch first (suggested: tokens + prescriptions, the biggest writers)?
5. Chat rules: who may talk to whom (e.g. staff within branch, HQ with all, guardians only
   with their child's teacher)? Audit = management can read; staff are told chats are audited.
6. Calls: voice only first? Recording: none (suggested) unless decided otherwise.

## 11. Chat and calls (later phases, for reference)

- Messages stored on the hub, never deleted (hidden only); edits keep the old text; audit has
  who / when / which PC / who read it. Encryption in transit and on the hub (not end-to-end, so
  audits are possible).
- Phones woken by Firebase Cloud Messaging (free, not part of the Firestore quota).
- Calls: WebRTC (`flutter_webrtc`, Windows + Android + web), hub as the call signal, coturn
  relay; call log (who, when, how long), no recording by default.

## Progress

- 2026-12-09: plan written. Nothing built.
