# Rotating POSTGRES_PASSWORD (Kyle only)

Written 2026-12-17 (spec `docs/specs/2026-12-17-m2-close.md`, item 4). **Claude Code does not generate, see or set the
password.** Every step that touches it is Kyle's, typed or pasted by hand.

## How the password is used (why the order below matters)

- **Postgres stores it in the data directory.** `POSTGRES_PASSWORD` in `.env` is read by the image only when the
  volume is first initialised. Changing `.env` alone changes nothing in the database; `ALTER ROLE` (here psql's
  `\password`) does.
- **Every client reads it from `.env`, by name.** Compose passes `PGPASSWORD: ${POSTGRES_PASSWORD}` to `api`,
  `worker`, `worker-ops`, `beat`, `migrate` and `backup`. Since 2026-12-17 no `DATABASE_URL` carries it (spec item
  3), so its characters no longer need URL-encoding. The scripts and smokes take it from `.env` the same way.
- **Inside the container, `psql` over the local socket needs no password** (the image's `local ... trust`). That is
  why step 3 works whatever the password is at that moment. The other services connect over TCP, which checks it.

So the database is changed first, then `.env`, then every service is recreated so it reads the new value. Between
step 3 and step 5, new connections from the services fail. The services are stopped for that window, so it shows up
as no errors and no page.

## Steps

**0. Pick the moment.** Not near 03:00 ET (the nightly backup) or 08:00 ET (the FRED poll). Take a backup newer than
the last change you care about: `docs/RUNBOOK-IMAGE-CVE.md`, the 16.16 deploy, step (a). If the 16.16 deploy is done
the same day, do this after it.

**1. Generate the new value in Bitwarden** and save it there first, in the FlowDesk entry, keeping the old value in
the entry's history. Generator settings: **letters and digits only** (no symbols), 32 characters or more. Scripts
source `.env` as shell (`set -a; . ./.env`) and Compose interpolates `$` in it. A `$`, quote, backtick, `#`, space or
backslash would be read as something other than the password.

**2. Stop the services that connect** (from the repo root):

```
docker compose -p flowdesk stop api worker worker-ops beat backup
```

**3. Change it in the database.** Open psql inside the Postgres container:

```
docker compose -p flowdesk exec postgres psql -U flowdesk -d flowdesk
```

At the `flowdesk=#` prompt, type `\password flowdesk`. Paste the new value from Bitwarden at both prompts; nothing is
echoed. Then type `\q`.

`\password` sends the server an already-hashed `ALTER ROLE flowdesk PASSWORD 'SCRAM-SHA-256$...'`. So the plain
value is in no command line, no shell history and no server log. Do not type `ALTER ROLE ... PASSWORD '<value>'`
yourself: psql's history and the server's statement log would keep it.

**4. Change it in `.env`.** Open `.env` in Notepad (`notepad .env`). Replace the value after `POSTGRES_PASSWORD=`
(one line, no quotes, no spaces around `=`). Save with Ctrl+S, without changing Notepad's encoding or line-ending
setting, and close it. This is the only copy outside Bitwarden; it never goes in git (`.env` is ignored).

**5. Recreate every service so it reads the new value:**

```
docker compose -p flowdesk up -d
```

Compose recreates every container whose environment changed. That is all of them, `postgres` included, whose own
`POSTGRES_PASSWORD` variable is ignored once the volume exists. `migrate` runs again and is a no-op.

## Health check

```
curl -s http://127.0.0.1:8000/health/ready
docker compose -p flowdesk exec -T backup sh -c 'psql -h postgres -Atc "select 1"'
docker compose -p flowdesk logs --since 10m worker worker-ops beat backup | grep -iE "password authentication failed|InvalidPassword" || echo "no authentication failures"
```

1. `/health/ready` says `"status":"ok"`. That proves `api` logs in over TCP with the new value. Its worker and Beat
   checks need the canary to complete, which proves `worker-ops`; allow up to three canary intervals.
2. The `backup` probe prints `1`. That is the backup service's own login (`PGHOST`/`PGPASSWORD` from compose), the
   same one the nightly run uses.
3. The log search prints `no authentication failures`.
4. The next morning, `/health/data` shows the 03:00 ET backup `ok` and its copy succeeded.

**If step 5's checks fail with authentication errors**, `.env` and the database disagree. Repeat step 3 with the
value that is in `.env`, then step 5. To go back to the old password, repeat steps 2 to 5 with the old value from
Bitwarden's history.

## Other machines

- **The laptop's `.env` is its own** (its own Postgres, used for restore drills). Nothing there changes.
- **CI** uses `.env.example`'s throwaway value.
