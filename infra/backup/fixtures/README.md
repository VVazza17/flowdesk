# Backup fixtures: where each one came from

**Stand-ins answer in a captured shape, never a hand-written one** (CLAUDE.md). Where no capture exists yet, the file says
which of the two weaker labels it carries, and the code that matches it says the same. Replace a file with the real
answer the first time one is seen, and record that in `docs/BUILD-LOG.md`.

| File | Label | Source |
|---|---|---|
| `b2-authorize-v4-write.json` | **captured** | The real write key's `b2_authorize_account` v4 answer, 2026-12-01, redacted (BUILD-LOG 2026-12-01). |
| `b2-cap-authorize-403.json` | **documented, not captured** | `b2_authorize_account`'s error table, 403 `transaction_cap_exceeded`, message verbatim (https://www.backblaze.com/apidocs/b2-authorize-account, read 2026-12-13). The JSON shape is the one the 2026-12-01 400 had (`code`, `message`, `status`). |
| `b2-cap-s3-403.xml` | **ASSUMED: neither documented nor captured** | B2's S3 API documents no cap error (https://www.backblaze.com/apidocs/introduction-to-the-s3-compatible-api, read 2026-12-13). `AccessDenied` with the native message's wording is a guess. |
| `b2-cap-rclone-403.txt` | **ASSUMED: neither documented nor captured** | rclone's 403 line as it printed one against the stand-in (selftest's "a wrong secret"), with the guessed S3 cap text above. |
| `b2-refused-s3-403.xml` | **ASSUMED: neither documented nor captured** | A refusal with no cap wording: the case that must stay `AuthRefused` and page. |

What a wrong guess costs (Kyle's amendment 2, 2026-12-13): every path examines a body only on a 401/403, and a refusal that
matches no cap pattern stays `AuthRefused`, which pages the same way (exit 76). A wrong guess can only mislabel a page,
never silence one.
