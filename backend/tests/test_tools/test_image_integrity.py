"""`tools/image-integrity/integrity.sh`: the build-time record and the start-up check baked into the images.

Runs the real shell script against a throwaway directory tree.
"""
from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[3] / "tools" / "image-integrity" / "integrity.sh"


def run(*args: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["sh", str(SCRIPT), *args],
        capture_output=True,
        text=True,
        env={**os.environ, **(env or {})},
        timeout=60,
    )


@pytest.fixture
def tree(tmp_path: Path) -> dict[str, Path]:
    code = tmp_path / "code"
    (code / "pkg").mkdir(parents=True)
    (code / "main.py").write_text("print('hello')\n")
    (code / "pkg" / "mod.py").write_text("X = 1\n")
    (code / "with space.txt").write_text("spaces are fine\n")
    (code / "link").symlink_to("main.py")
    record = tmp_path / "record"
    out = run("generate", str(record), str(code))
    assert out.returncode == 0, out.stderr
    return {"code": code, "record": record}


def verify(tree: dict[str, Path], **env: str) -> subprocess.CompletedProcess[str]:
    return run("verify", env={"TMTOOLS_INTEGRITY_DIR": str(tree["record"]), **env})


def test_generate_reports_counts_and_digest(tree: dict[str, Path]) -> None:
    out = run("generate", str(tree["record"]), str(tree["code"]))
    assert "3 files, 1 symlinks, manifest sha256 " in out.stdout


def test_unchanged_tree_passes(tree: dict[str, Path]) -> None:
    out = verify(tree)
    assert out.returncode == 0, out.stderr
    assert "passed" in out.stdout


def test_modified_file_fails(tree: dict[str, Path]) -> None:
    (tree["code"] / "pkg" / "mod.py").write_text("X = 2\n")
    out = verify(tree)
    assert out.returncode == 1
    assert "pkg/mod.py" in out.stderr and "Refusing to start" in out.stderr


def test_deleted_file_fails(tree: dict[str, Path]) -> None:
    (tree["code"] / "main.py").unlink()
    out = verify(tree)
    assert out.returncode == 1


def test_added_file_fails(tree: dict[str, Path]) -> None:
    (tree["code"] / "pkg" / "injected.py").write_text("import os\n")
    out = verify(tree)
    assert out.returncode == 1
    assert "added: " in out.stderr and "injected.py" in out.stderr


def test_symlink_retarget_fails(tree: dict[str, Path]) -> None:
    link = tree["code"] / "link"
    link.unlink()
    link.symlink_to("pkg/mod.py")
    out = verify(tree)
    assert out.returncode == 1
    assert "symlink" in out.stderr


def test_added_symlink_fails(tree: dict[str, Path]) -> None:
    (tree["code"] / "extra").symlink_to("main.py")
    assert verify(tree).returncode == 1


def test_missing_root_fails(tree: dict[str, Path]) -> None:
    for p in sorted(tree["code"].rglob("*"), reverse=True):
        p.unlink() if p.is_file() or p.is_symlink() else p.rmdir()
    tree["code"].rmdir()
    assert verify(tree).returncode == 1


def test_missing_record_fails(tmp_path: Path) -> None:
    out = run("verify", env={"TMTOOLS_INTEGRITY_DIR": str(tmp_path / "nothing")})
    assert out.returncode == 1
    assert "missing" in out.stderr


def test_warn_mode_logs_and_continues(tree: dict[str, Path]) -> None:
    (tree["code"] / "main.py").write_text("tampered\n")
    out = verify(tree, TMTOOLS_INTEGRITY="warn")
    assert out.returncode == 0
    assert "FAILED" in out.stderr and "starting anyway" in out.stderr


def test_manifest_pin(tree: dict[str, Path]) -> None:
    digest = run("generate", str(tree["record"]), str(tree["code"])).stdout.rsplit(" ", 1)[1].strip()
    assert verify(tree, TMTOOLS_MANIFEST_SHA256=digest).returncode == 0
    out = verify(tree, TMTOOLS_MANIFEST_SHA256="0" * 64)
    assert out.returncode == 1
    assert "does not match TMTOOLS_MANIFEST_SHA256" in out.stderr


def test_rewritten_record_is_caught_by_the_pin(tree: dict[str, Path]) -> None:
    """Someone edits the code and regenerates the record to match: only the pin notices."""
    digest = run("generate", str(tree["record"]), str(tree["code"])).stdout.rsplit(" ", 1)[1].strip()
    (tree["code"] / "main.py").write_text("tampered\n")
    run("generate", str(tree["record"]), str(tree["code"]))
    assert verify(tree).returncode == 0  # a record that matches its own code is not enough...
    assert verify(tree, TMTOOLS_MANIFEST_SHA256=digest).returncode == 1  # ...the known digest is


def test_generate_needs_existing_roots(tmp_path: Path) -> None:
    out = run("generate", str(tmp_path / "rec"), str(tmp_path / "nope"))
    assert out.returncode == 2
