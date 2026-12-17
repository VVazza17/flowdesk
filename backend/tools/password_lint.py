"""No database password inside a URL or a command-line argument (spec 2026-12-17 item 3, B3).

A password in a URL or an argument is readable by every process on the host: `ps`, the Docker API
(`docker inspect` shows a container's command and environment entries given as -e NAME=value), and
any log that echoes a command line. It reaches a process by NAME instead: an exported variable
passed as `-e NAME` (no value), or a compose `environment:` entry, which asyncpg and libpq read as
PGPASSWORD when the DSN carries none.

Scanned: every shell script under infra/ and docker-compose.yml, the files the spec names. Until
2026-12-17 the lint looked at ci-checks.sh and mutation-check.sh only (spec 2026-12-13 item 5).

Three rules, per line (a line that is only a comment is skipped):

1. A URL with a password in its user part: scheme://user:password@host, whatever the two parts are
   (a literal, $VAR or ${VAR...}).
2. `-e NAME=value` (or --env) for any NAME containing PASSWORD, a literal value included: by
   name only.
3. The VALUE of POSTGRES_PASSWORD or PGPASSWORD ($NAME, ${NAME...}) anywhere but a plain assignment:
   `[export] NAME="$POSTGRES_PASSWORD"` in a script, `NAME: ${POSTGRES_PASSWORD...}` in compose.

    python -m tools.password_lint /repo        (from backend/; exit 1 and every hit named)
"""

import re
import sys
from pathlib import Path

PASSWORD_VARS = r"(?:POSTGRES_PASSWORD|PGPASSWORD)"
# A value expansion of a password variable: $NAME or ${NAME...}. `\b` so PGPASSWORD_FILE is not it.
EXPANSION = re.compile(r"\$\{?" + PASSWORD_VARS + r"\b")
# One part of a URL's user info: shell expansions (which may hold ':' and spaces, ${X:?msg}) or
# plain characters that cannot end it.
_PART = r"(?:\$\{[^}]*\}|\$\w+|[^\s/@'\"$:])+"
URL_PASSWORD = re.compile(r"[A-Za-z][A-Za-z0-9+.-]*://" + _PART + ":" + _PART + "@")
ENV_ARGUMENT = re.compile(r"(?:^|[\s(])(?:-e|--env)(?:\s+|=)[\"']?[A-Za-z_]*PASSWORD[A-Za-z_]*=")
SHELL_ASSIGNMENT = re.compile(
    r"^\s*(?:export\s+)?[A-Za-z_]+=([\"']?)\$\{?" + PASSWORD_VARS + r"\}?\1\s*(?:#.*)?$"
)
COMPOSE_ENTRY = re.compile(
    r"^\s+[A-Za-z_]+:\s*([\"']?)\$\{" + PASSWORD_VARS + r"(?::\?[^}]*)?\}\1\s*(?:#.*)?$"
)


def scan_text(text: str, *, compose: bool) -> list[tuple[int, str]]:
    """(line number, what is wrong) for every hit in one file's text."""
    hits: list[tuple[int, str]] = []
    allowed = COMPOSE_ENTRY if compose else SHELL_ASSIGNMENT
    for n, line in enumerate(text.splitlines(), 1):
        if line.lstrip().startswith("#"):
            continue
        if URL_PASSWORD.search(line):
            hits.append((n, "a password inside a URL (leave it out; pass PGPASSWORD by name)"))
        elif ENV_ARGUMENT.search(line):
            hits.append((n, "a password as a -e NAME=value argument (export it, pass -e NAME)"))
        elif EXPANSION.search(line) and not allowed.match(line):
            hits.append((n, "a password value outside a plain assignment"))
    return hits


def files(root: Path) -> list[Path]:
    return [*sorted((root / "infra").rglob("*.sh")), root / "docker-compose.yml"]


def scan(root: Path) -> list[str]:
    out: list[str] = []
    for path in files(root):
        text = path.read_text(encoding="utf-8")
        for n, why in scan_text(text, compose=path.suffix in (".yml", ".yaml")):
            out.append(f"{path.relative_to(root).as_posix()}:{n}: {why}")
    return out


def main(argv: list[str]) -> int:
    root = Path(argv[1] if len(argv) > 1 else "..").resolve()
    scanned = files(root)
    missing = [p for p in scanned if not p.is_file()]
    if missing or len(scanned) < 2:
        print(f"password lint: nothing to scan under {root} (missing: {missing})")
        return 1
    hits = scan(root)
    for h in hits:
        print(h)
    print(f"password lint: {len(scanned)} files scanned, {len(hits)} hits")
    return 1 if hits else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
