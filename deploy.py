"""Copy the addons in this repo into the game's AddOns folder.

    python deploy.py                 # every addon under addons/
    python deploy.py AuctionDesk     # only the ones named
    python deploy.py --dry-run       # show what would change, change nothing

Each game folder ends up identical to its repo folder: changed files are copied,
files missing from the repo are deleted. Only the folders of addons in this repo
are touched; other addons (Questie, VuhDo, ...) are left alone.

Kept as they are in the game folder (never copied, never deleted):
  AuctionDesk/Data.lua, AuctionDesk/ShoppingList.lua
    The price tracker writes these straight into the game folder.

Every .lua file is syntax-checked with luac5.1 first; one error stops the whole
deploy before anything is copied. /reload in game to load the new code.

Paths come from .env (see .env.example): WOW_ADDONS_DIR (the game's AddOns
folder) and LUAC (luac5.1, if it isn't on PATH).
"""

import argparse
import filecmp
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "scripts"))
import config  # noqa: E402  (loads .env)

REPO = config.ROOT / "addons"

# paths relative to the addon folder, written in the game folder by other tools
KEEP = {
    "AuctionDesk": {"Data.lua", "ShoppingList.lua"},
}


def files_in(folder: Path) -> set[str]:
    return {p.relative_to(folder).as_posix() for p in folder.rglob("*") if p.is_file()}


def syntax_errors(addon: Path, keep: set[str], luac: str) -> list[str]:
    errors = []
    for rel in sorted(files_in(addon) - keep):
        if rel.endswith(".lua"):
            r = subprocess.run([luac, "-p", str(addon / rel)], capture_output=True, text=True)
            if r.returncode:
                errors.append((r.stderr or r.stdout).strip())
    return errors


def deploy(name: str, game: Path, dry: bool) -> int:
    src, dst = REPO / name, game / name
    keep = KEEP.get(name, set())
    ours, theirs = files_in(src) - keep, (files_in(dst) if dst.exists() else set()) - keep

    changed = sorted(r for r in ours if r not in theirs or not filecmp.cmp(src / r, dst / r, shallow=False))
    removed = sorted(theirs - ours)
    for r in changed:
        print(f"  {'new' if r not in theirs else 'update'}  {name}/{r}")
    for r in removed:
        print(f"  delete  {name}/{r}")
    if dry:
        return len(changed) + len(removed)

    for r in changed:
        (dst / r).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src / r, dst / r)
    for r in removed:
        (dst / r).unlink()
    # drop folders that the deletes left empty
    for d in sorted((p for p in dst.rglob("*") if p.is_dir()), key=lambda p: len(p.parts), reverse=True):
        if not any(d.iterdir()):
            d.rmdir()
    return len(changed) + len(removed)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("addons", nargs="*", help="addon folder names (default: all under addons/)")
    ap.add_argument("--dry-run", action="store_true", help="show what would change, change nothing")
    args = ap.parse_args()

    game = config.game_addons_dir()
    luac = config.luac()
    if not luac:
        print("luac5.1 not found: put it on PATH or set LUAC in .env (see .env.example)")
        return 1
    available = sorted(p.name for p in REPO.iterdir() if p.is_dir() and any(p.glob("*.toc")))
    names = args.addons or available
    unknown = [n for n in names if n not in available]
    if unknown:
        print(f"not an addon in {REPO}: {', '.join(unknown)}  (have: {', '.join(available)})")
        return 1

    errors = [e for n in names for e in syntax_errors(REPO / n, KEEP.get(n, set()), luac)]
    if errors:
        print("Lua syntax errors, nothing deployed:")
        print("\n".join(errors))
        return 1

    total = 0
    for n in names:
        total += deploy(n, game, args.dry_run)
    verb = "would change" if args.dry_run else "changed"
    print(f"{verb} {total} file(s) in {len(names)} addon(s)" + ("" if args.dry_run or not total else "; /reload in game"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
