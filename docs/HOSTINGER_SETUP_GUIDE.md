# Setting up the GMWF Data API on Hostinger (2026-12-12)

This guide sets up the PHP files that store GMWF data in MySQL on Hostinger. **It is not a
physical server or a PC:** just a folder of PHP files on the same Hostinger account as the
database, run by Hostinger like a website. Nothing to keep switched on, nothing extra to pay. School is the
first module on it (`SCHOOL_SQL_PLAN_2026-12-12.md`).

**What you do once (about 20 minutes, all in hPanel and GitHub):** make the address, turn on
HTTPS, pick the PHP version, make an empty database, make an FTP login, and put those details
into GitHub as secrets.

**What is automatic after that:**

| Job | How it happens |
|---|---|
| Putting the code on Hostinger | GitHub uploads it every time a change under `hosting/data_api/` is pushed to a version branch, **only after the tests pass** |
| The settings file (`config.php`) | Written by GitHub from the secrets on every upload. Never typed on the server, never in git. |
| **Creating and updating tables** | The API does it itself on the first call after an upload: every file in `app/migrations/` runs once, in order, and is recorded in the `schema_migrations` table. You never create a table in phpMyAdmin. |
| Checking it works | After each upload GitHub calls `/health`; the run turns red if the API or the School tables are missing. |
| Daily backup on Hostinger | The API makes one by itself once a day (after an answer has been sent, so nobody waits), keeps 30. No cron job to set up. |
| Copy of the backup off Hostinger | GitHub makes a fresh backup every night at 03:30 (Pakistan time), encrypts it and keeps it 30 days (section 10). |

Files in the repo:

```
gmwf/hosting/data_api/
  public/            → the web folder (index.php, .htaccess)        → uploaded to the subdomain folder
  app/               → code, migrations, config (private)           → uploaded to a folder OUTSIDE the web folder
    migrations/001_core.sql, 010_school.sql   (the tables)
    lib/*.php        (the API)
  tests/             → run by GitHub before every upload
gmwf/.github/workflows/data_api.yml          → test, upload, check, nightly backup
```

---

## 1. Check the Hostinger plan

hPanel → **Websites** → the website for `gmwf.pk` → **Dashboard**.

The plan must have MySQL databases, PHP, free SSL and FTP. Premium, Business and Cloud plans
have all of them. Write down which plan it is (plan section 13, question 1).

## 2. Make the address `data.gmwf.pk`

hPanel → **Domains** → **Subdomains** → create subdomain `data`.

- Leave "custom folder" off. hPanel shows the folder it made, for example
  `public_html/data` or `domains/gmwf.pk/public_html/data`. **Write that folder down:** it is the
  web folder (step 6).
- If `gmwf.pk`'s DNS is not managed by Hostinger, add an `A` record for `data` pointing to the
  hosting IP (hPanel → Websites → Dashboard shows the IP) at the place that manages the DNS.

## 3. Turn on HTTPS

hPanel → **Security** → **SSL** → install the free SSL for `data.gmwf.pk`. Turn on **Force
HTTPS** if offered (the API redirects plain http to https anyway).

It can take up to 15 minutes. Check: open `https://data.gmwf.pk` in a browser. A "404" or an
empty page is fine for now; a certificate warning is not.

## 4. PHP version

hPanel → **Advanced** → **PHP Configuration**:

- **PHP version: 8.2** (or 8.3).
- **Extensions** tab: these must be ticked: `pdo_mysql`, `curl`, `mbstring`, `zlib`, `openssl`
  (normally on already).

## 5. Make an empty database

hPanel → **Databases** → **Management** (MySQL Databases):

- Database name: `gmwf_data`
- Username: `gmwf_api`
- Password: press **Generate**, copy it into a safe place (a password manager). **Never send it
  in chat or e-mail.**
- Create.

Hostinger adds a prefix, so the real names look like `u123456789_gmwf_data` and
`u123456789_gmwf_api`. Write down both full names.

**Do not make any tables.** Leave the database empty; the API makes all tables itself.

## 6. Make an FTP login for the uploads

hPanel → **Files** → **FTP Accounts** → create an account:

- Username: `deploy` (becomes `u123456789.deploy` or `deploy@gmwf.pk`; hPanel shows it).
- Password: generate, keep it safe.
- **Directory:** choose the folder that holds `public_html` (for example `domains/gmwf.pk`), so
  the account can reach both the web folder and a private folder next to it.

Now work out two paths **as this FTP account sees them** (relative to its directory):

| Secret | What | Example when the FTP directory is `domains/gmwf.pk` |
|---|---|---|
| `HOSTINGER_PUBLIC_DIR` | the subdomain's folder from step 2 | `public_html/data` |
| `HOSTINGER_PRIVATE_DIR` | a new folder **outside** `public_html` for the code | `gmwf_api` |

The private folder is made by the first upload; you do not create it.

If your plan only lets an FTP account see `public_html`: use `public_html/data` and
`public_html/gmwf_api` instead. It still works, because `app/.htaccess` blocks every web request
to the private folder. Outside `public_html` is better.

The FTP host is shown on the same page (for example `ftp.gmwf.pk` or an IP address).

## 7. Put the details into GitHub (once)

On GitHub, repository **gmwf-1122/GMWF** → **Settings** → **Environments** → **New environment**
→ name it exactly `hostinger` → **Add environment secret** for each line:

| Secret | Value |
|---|---|
| `HOSTINGER_FTP_HOST` | FTP host from step 6 |
| `HOSTINGER_FTP_USER` | FTP username from step 6 |
| `HOSTINGER_FTP_PASSWORD` | FTP password from step 6 |
| `HOSTINGER_PUBLIC_DIR` | from step 6, e.g. `public_html/data` |
| `HOSTINGER_PRIVATE_DIR` | from step 6, e.g. `gmwf_api` |
| `DATA_API_URL` | `https://data.gmwf.pk` |
| `DATA_API_DB_HOST` | `localhost` (Hostinger's database is on the same server) |
| `DATA_API_DB_NAME` | full database name from step 5 |
| `DATA_API_DB_USER` | full database username from step 5 |
| `DATA_API_DB_PASSWORD` | database password from step 5 |
| `DATA_API_ADMIN_TOKEN` | a new random text of 40 characters (command below) |
| `DATA_API_BACKUP_PASSPHRASE` | another random text of 40 characters (keep a copy in the password manager: without it the off-site backups cannot be opened) |
| `DATA_API_ALLOWED_ORIGINS` | the web app's address(es), comma separated, e.g. `https://erp.gmwf.pk` (exactly as in the browser's address bar, no `/` at the end) |

To make a random text, run this in PowerShell and copy the result:

```powershell
-join ((48..57) + (65..90) + (97..122) | Get-Random -Count 40 | ForEach-Object {[char]$_})
```

Optional (only if the upload step fails with a TLS / SSL error): **Settings → Secrets and
variables → Actions → Variables** → `HOSTINGER_FTP_PROTOCOL` = `ftps-legacy`. Use plain `ftp` only
as a last resort (it sends the FTP password unencrypted).

## 8. The first upload

Any push to a version branch (`1.6.7.6`, …) that changes `hosting/data_api/` uploads it. To start
it without a change: GitHub → **Actions** → **Data API** → **Run workflow** → pick the version
branch → **Run**.

What the run does (GitHub → Actions → the run):

1. **test**: starts a MariaDB, starts the API, checks that all tables create themselves, that a
   second start changes nothing, that sign-in is required, that only the web app may call from a
   browser, and that a backup imports into an empty database. If anything fails, **nothing is
   uploaded.**
2. **deploy**: writes `config.php` from the secrets, uploads `app/` and `public/`, calls
   `https://data.gmwf.pk/health` (this first call creates the tables), and checks the School
   tables are there. The run's summary page shows the health answer.

If the secrets are not set yet, the deploy step says so and skips (the run stays green).

## 9. Check it

- Browser: `https://data.gmwf.pk/health` → `{"ok":true,"api":"0.1.0","schema":"010_school",…}`.
- hPanel → Databases → **phpMyAdmin** → the database now has 26 tables: `schema_migrations`,
  `change_seq`, `api_state`, `upload_receipts`, `api_audit`, `pc_keys` and the 20 `school_…`
  tables. Look only; **never edit rows by hand.**
- Full details (tables with row counts, last backup, PHP and database versions), in PowerShell:

```powershell
Invoke-RestMethod https://data.gmwf.pk/health -Headers @{ 'X-GMWF-Admin' = (Read-Host 'Admin token') } | ConvertTo-Json -Depth 5
```

## 10. Backups

- **On Hostinger:** `gmwf_api/backups/gmwf_data_<date>.sql.gz`, one a day, the newest 30 kept,
  made by the API itself. Hostinger's own daily / weekly backups (hPanel → Files → Backups) come
  on top.
- **Off Hostinger:** GitHub → Actions → **Data API** → the nightly run → **Artifacts** →
  `gmwf-data-backup-<date>` (encrypted, kept 30 days).
  - **One-time condition:** GitHub runs nightly jobs only from the repository's **default branch**
    (`main`). The workflow file must be on `main` for the nightly copy to start; until then, run
    it by hand (Run workflow) or rely on the Hostinger copies.
- **Restore (test it once a month):**
  1. Download the artifact, unzip it, decrypt it (needs GnuPG, e.g. Gpg4win):
     ```powershell
     gpg --output backup.sql.gz --decrypt backup.sql.gz.gpg
     ```
  2. hPanel → make a **new empty** database (e.g. `gmwf_restore_test`) → phpMyAdmin → that
     database → **Import** → choose `backup.sql.gz` → Go.
  3. Compare table row counts with the live one. Never import into the live database.

## 11. Changing tables later (automatic)

- Add a new file `app/migrations/NNN_what_it_does.sql` (next number, e.g. `020_dispensary.sql`)
  with `CREATE TABLE IF NOT EXISTS …` or `ALTER TABLE … ADD COLUMN …`.
- Push. The tests run it against a fresh database; the upload puts it on Hostinger; the next call
  applies it once and records it.
- **Never edit a file that has already been uploaded** (it will not run again; `/health` and the
  GitHub run warn about it). **Never** `DROP`, `DELETE`, `TRUNCATE` or `RENAME`: the tests refuse
  such a file. GMWF never deletes data.

## 12. When something is wrong

| You see | Meaning / what to do |
|---|---|
| `{"error":"not_configured"}` | `config.php` missing: run the workflow again; check the `DATA_API_DB_*` secrets |
| `{"error":"database_unreachable"}` | wrong database name / user / password, or `DATA_API_DB_HOST` is not `localhost`. Fix the secret, run again |
| `{"error":"server_error","errorId":"ab12cd34"}` | details in `gmwf_api/logs/api-<month>.log` (hPanel → File Manager), search for the errorId |
| `{"error":"busy_updating_tables"}` | another call is creating tables; it answers normally a moment later |
| `account_unreadable` (from the app later) | Firestore did not let that user read their own `users/<uid>` record; the Firestore rules need to allow it |
| Upload step: TLS / SSL error | set the variable `HOSTINGER_FTP_PROTOCOL` = `ftps-legacy` (step 7) |
| Upload step: login failed | FTP user / password / host secret wrong |
| `/health` gives the Hostinger "parked" page | the subdomain or its DNS is not ready, or `HOSTINGER_PUBLIC_DIR` is not the subdomain's folder |
| Certificate warning | SSL for `data.gmwf.pk` not installed yet (step 3) |

## 13. Safety rules

- Passwords and tokens live **only** in the GitHub `hostinger` environment and in a password
  manager. Never in the app, the repo, the installer, chat or e-mail.
- The app never connects to MySQL; only the API does.
- phpMyAdmin is for looking. Fixes go through the app or a reviewed script with a dry run.
- To change a password: change it in hPanel, update the GitHub secret, run the workflow.
- If the admin token leaks: make a new one, update the secret, run the workflow (the old one stops
  working at once).

## What is not built yet

`/send`, `/changes` and `/media` (storing and fetching School records), PC registration, and the
app side. Those are phases S1 and S2 of `SCHOOL_SQL_PLAN_2026-12-12.md`. What exists now is the
base: settings, database connection, automatic tables, sign-in check (`/whoami`), health,
backups, and the test-and-upload workflow.
