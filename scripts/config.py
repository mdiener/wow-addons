"""Machine-specific settings, read from .env at the repo root (see .env.example).

Variables already set in the environment win over .env, so CI and one-off
overrides (WOW_ADDONS_DIR=... python deploy.py) need no file.
"""

import os
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ENV_FILE = ROOT / ".env"


def load_env(path: Path = ENV_FILE) -> None:
    """NAME=value lines; # comments, blank lines, optional quotes and 'export '."""
    if not path.is_file():
        return
    for n, line in enumerate(path.read_text(encoding="utf-8-sig").splitlines(), 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export "):]
        key, sep, value = line.partition("=")
        if not sep or not key.strip():
            raise SystemExit(f"{path.name} line {n}: expected NAME=value")
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        os.environ.setdefault(key.strip(), value)


load_env()


def game_addons_dir() -> Path:
    """The game's Interface/AddOns folder (WOW_ADDONS_DIR)."""
    value = os.environ.get("WOW_ADDONS_DIR")
    if not value:
        raise SystemExit("WOW_ADDONS_DIR is not set. Copy .env.example to .env and set it "
                         "to your game's Interface\\AddOns folder.")
    path = Path(value)
    if not path.is_dir():
        raise SystemExit(f"WOW_ADDONS_DIR is not a folder: {path}")
    return path


def luac() -> str | None:
    """The Lua 5.1 compiler (LUAC: a path or a command on PATH; default luac5.1)."""
    cmd = os.environ.get("LUAC") or "luac5.1"
    return shutil.which(cmd) or (cmd if Path(cmd).is_file() else None)
