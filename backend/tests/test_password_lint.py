"""The password lint catches a password in a URL or an argument (spec 2026-12-17 item 3, B3).

The negative tests: each forbidden shape, in a script and in compose, is a hit; each allowed shape
(by name) is not. The last test scans the real repo, so a password reintroduced anywhere under
infra/ or in docker-compose.yml fails the test gate as well as lint.
"""

from pathlib import Path

import pytest

from tools import password_lint
from tools.password_lint import scan_text

REPO = Path(__file__).resolve().parents[2]

FORBIDDEN_SHELL = [
    '-e DATABASE_URL="postgresql+asyncpg://${POSTGRES_USER}:${POSTGRES_PASSWORD}@postgres:5432/db"',
    'url="postgresql://flowdesk:hunter2@localhost/flowdesk"',
    "psql postgresql://u:$PGPASSWORD@h/db",
    '  -e POSTGRES_PASSWORD="$POSTGRES_PASSWORD" "$image"',
    "docker run -e PGPASSWORD=literal image",
    'docker run --env "PGPASSWORD=x" image',
    'psql "password=$POSTGRES_PASSWORD host=x"',
    'echo "$POSTGRES_PASSWORD" | something',
]
ALLOWED_SHELL = [
    'export PGPASSWORD="$POSTGRES_PASSWORD"',
    "PGPASSWORD=$POSTGRES_PASSWORD",
    "export POSTGRES_PASSWORD=bench   # throwaway",
    "  -e PGPASSWORD -e POSTGRES_PASSWORD image",
    '-e DATABASE_URL="postgresql+asyncpg://${POSTGRES_USER}@postgres:5432/db"',
    "# a comment: postgresql://u:${POSTGRES_PASSWORD}@h/db",
    "redis://redis:6379/0",
]
FORBIDDEN_COMPOSE = [
    "  DATABASE_URL: postgresql+asyncpg://${POSTGRES_USER:?x}:${POSTGRES_PASSWORD:?x}@postgres:5432/x",
    '    command: ["psql", "-W", "${POSTGRES_PASSWORD}"]',
]
ALLOWED_COMPOSE = [
    "      PGPASSWORD: ${POSTGRES_PASSWORD:?set in .env}",
    "      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?set in .env}",
    "  DATABASE_URL: postgresql+asyncpg://${POSTGRES_USER:?x}@postgres:5432/${POSTGRES_DB:?x}",
]


@pytest.mark.parametrize("line", FORBIDDEN_SHELL)
def test_a_password_in_a_script_is_caught(line: str) -> None:
    assert [n for n, _ in scan_text(line, compose=False)] == [1]


@pytest.mark.parametrize("line", ALLOWED_SHELL)
def test_a_password_by_name_in_a_script_passes(line: str) -> None:
    assert scan_text(line, compose=False) == []


@pytest.mark.parametrize("line", FORBIDDEN_COMPOSE)
def test_a_password_in_compose_is_caught(line: str) -> None:
    assert [n for n, _ in scan_text(line, compose=True)] == [1]


@pytest.mark.parametrize("line", ALLOWED_COMPOSE)
def test_a_password_by_name_in_compose_passes(line: str) -> None:
    assert scan_text(line, compose=True) == []


def test_every_hit_is_named_by_line() -> None:
    text = "ok=1\n" + FORBIDDEN_SHELL[0] + "\nok=2\n" + FORBIDDEN_SHELL[3] + "\n"
    assert [n for n, _ in scan_text(text, compose=False)] == [2, 4]


def test_a_planted_password_in_a_copy_of_the_repo_fails_main(tmp_path: Path) -> None:
    # The negative test end to end (B3): a clean tree passes; the same tree with one DSN
    # password fails.
    (tmp_path / "infra" / "sub").mkdir(parents=True)
    (tmp_path / "infra" / "sub" / "s.sh").write_text("echo ok\n", encoding="utf-8")
    (tmp_path / "docker-compose.yml").write_text("services: {}\n", encoding="utf-8")
    assert password_lint.main(["x", str(tmp_path)]) == 0
    (tmp_path / "infra" / "sub" / "s.sh").write_text(FORBIDDEN_SHELL[0] + "\n", encoding="utf-8")
    assert password_lint.main(["x", str(tmp_path)]) == 1


def test_nothing_to_scan_fails(tmp_path: Path) -> None:
    assert password_lint.main(["x", str(tmp_path)]) == 1


def test_the_repo_has_no_password_in_a_url_or_argument() -> None:
    assert password_lint.scan(REPO) == []
