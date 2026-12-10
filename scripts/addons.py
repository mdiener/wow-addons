"""Checks, release zips and GitHub releases for the addons under addons/.

    python scripts/addons.py check [--base origin/main]   # what CI runs on every PR
    python scripts/addons.py build [Addon ...]            # zips into dist/
    python scripts/addons.py publish                      # CI on main: release new versions

An addon is a folder addons/<Name>/ with <Name>.toc. Its version is the TOC's
"## Version:" line, and a release is tagged <Name>-v<version>. Raising the version
in a PR is what makes a release when that PR is merged into main.
"""

import argparse
import hashlib
import os
import re
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ADDONS = ROOT / "addons"
DIST = ROOT / "dist"
# files that replace or join an addon's own files inside its release zip
EXTRAS = Path(__file__).resolve().parent / "release-extras"
# never shipped
SKIP_NAMES = {"luac.out", "Thumbs.db", ".DS_Store"}

# Words that must not appear in this public repo (character names, private tools).
# Stored as hashes so this file doesn't spell them out: sha256(word)[:16].
PRIVATE = {
    "7568d29c54d06084", "57e66da73cac014c", "c24e61c87b3425cb",
    "24a75e0a4129bd49", "a73eb378dcb4c7cb",
}
TEXT = {".lua", ".toc", ".md", ".xml", ".txt", ".py", ".yml", ".yaml"}


# ---------------------------------------------------------------- helpers

def git(*args: str, check: bool = True) -> str:
    r = subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True)
    if check and r.returncode:
        sys.exit(f"git {' '.join(args)} failed:\n{r.stderr}")
    return r.stdout.strip()


def addon_names() -> list[str]:
    return sorted(p.name for p in ADDONS.iterdir() if (p / f"{p.name}.toc").is_file())


def parse_version(toc_text: str) -> str | None:
    m = re.search(r"^## Version:\s*(\S+)", toc_text, re.M)
    return m.group(1) if m else None


def version_key(v: str) -> tuple:
    return tuple(int(x) for x in re.findall(r"\d+", v))


def version(name: str) -> str:
    v = parse_version((ADDONS / name / f"{name}.toc").read_text(encoding="utf-8-sig"))
    if not v:
        sys.exit(f"{name}.toc has no '## Version:' line")
    return v


def shipped_files(name: str) -> dict[str, Path]:
    """zip path -> source file, for one addon's release."""
    src = ADDONS / name
    out = {}
    for p in sorted(src.rglob("*")):
        rel = p.relative_to(src)
        if p.is_file() and p.name not in SKIP_NAMES and not any(part.startswith(".") for part in rel.parts):
            out[f"{name}/{rel.as_posix()}"] = p
    extra = EXTRAS / name
    if extra.is_dir():
        for p in sorted(extra.rglob("*")):
            if p.is_file():
                out[f"{name}/{p.relative_to(extra).as_posix()}"] = p
    return out


def private_words(text: str) -> set[str]:
    hits = set()
    for tok in re.findall(r"[\w-]+", text.lower()):
        for w in {tok, *tok.split("-"), *tok.split("_")}:
            if w and hashlib.sha256(w.encode()).hexdigest()[:16] in PRIVATE:
                hits.add(w)
    return hits


def luac() -> str | None:
    for c in ("luac5.1", r"D:\bin\luabinaries\luac5.1.exe"):
        if shutil.which(c) or Path(c).is_file():
            return shutil.which(c) or c
    return None


# ---------------------------------------------------------------- check

def cmd_check(args) -> int:
    problems = []

    # 1. Lua syntax
    compiler = luac()
    if not compiler:
        problems.append("luac5.1 not found (install Lua 5.1)")
    else:
        for f in sorted(ADDONS.rglob("*.lua")):
            r = subprocess.run([compiler, "-p", str(f)], capture_output=True, text=True)
            if r.returncode:
                problems.append((r.stderr or r.stdout).strip())

    # 2. every addon has a version; changed addons have a higher one than base
    changed = set()
    if args.base:
        for line in git("diff", "--name-only", f"{args.base}...HEAD", "--", "addons").splitlines():
            parts = line.split("/")
            if len(parts) > 2:
                changed.add(parts[1])
    for name in addon_names():
        new = version(name)
        if not re.fullmatch(r"\d+(\.\d+){1,3}", new):
            problems.append(f"{name}: version '{new}' should look like 1.2.3")
            continue
        if name not in changed:
            continue
        old_toc = git("show", f"{args.base}:addons/{name}/{name}.toc", check=False)
        old = parse_version(old_toc) if old_toc else None
        if old and version_key(new) <= version_key(old):
            problems.append(f"{name}: files changed but version is still {new} (main has {old}). "
                            f"Raise '## Version:' in {name}.toc: patch for fixes, minor for features.")
        else:
            print(f"{name}: {old or 'new addon'} -> {new}, released when merged")

    # 3. nothing private in any tracked or shippable text file
    files = {ROOT / f for f in git("ls-files", "--cached", "--others", "--exclude-standard").splitlines()}
    for name in addon_names():
        files |= set(shipped_files(name).values())
    for f in sorted(files):
        if f.suffix.lower() in TEXT and f.is_file():
            hits = private_words(f.read_text(encoding="utf-8", errors="replace"))
            if hits:
                problems.append(f"{f.relative_to(ROOT).as_posix()}: private name or tool mentioned "
                                f"({len(hits)} word(s)); this repo is public")

    for p in problems:
        print(f"::error::{p}" if os.environ.get("GITHUB_ACTIONS") else f"error: {p}")
    print("check failed" if problems else "check passed")
    return 1 if problems else 0


# ---------------------------------------------------------------- build

def build(name: str) -> Path:
    v = version(name)
    DIST.mkdir(exist_ok=True)
    out = DIST / f"{name}-{v}.zip"
    tmp = out.with_suffix(".zip.tmp")
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as z:
        for arc, src in shipped_files(name).items():
            z.write(src, arc)
    tmp.replace(out)
    print(f"built {out.relative_to(ROOT)} ({out.stat().st_size // 1024} KB)")
    return out


def cmd_build(args) -> int:
    names = args.addons or addon_names()
    unknown = set(names) - set(addon_names())
    if unknown:
        sys.exit(f"unknown addon(s): {', '.join(sorted(unknown))}")
    for n in names:
        build(n)
    return 0


# ---------------------------------------------------------------- publish (CI)

def cmd_publish(args) -> int:
    tags = git("tag", "--list").splitlines()
    sha = os.environ.get("GITHUB_SHA") or git("rev-parse", "HEAD")
    made = 0
    for name in addon_names():
        v = version(name)
        tag = f"{name}-v{v}"
        if tag in tags:
            continue
        zip_path = build(name)
        older = sorted((t for t in tags if t.startswith(f"{name}-v")),
                       key=lambda t: version_key(t[len(name) + 2:]))
        log_range = [f"{older[-1]}..{sha}"] if older else [sha]
        changes = git("log", "--format=- %s", *log_range, "--", f"addons/{name}")
        notes = (f"{name} {v}\n\nInstall: unzip into `World of Warcraft/_forever_/Interface/AddOns/`.\n\n"
                 f"## Changes{' since ' + older[-1] if older else ''}\n\n{changes or '- first release'}\n")
        cmd = ["gh", "release", "create", tag, str(zip_path), "--target", sha,
               "--title", f"{name} {v}", "--notes", notes]
        if args.dry_run:
            print("would run:", " ".join(cmd[:4]), "...")
        else:
            subprocess.run(cmd, cwd=ROOT, check=True)
            print(f"released {tag}")
        made += 1
    print(f"{made} new release(s)")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("check", help="syntax, version bump and privacy checks")
    c.add_argument("--base", help="git ref to compare versions against, e.g. origin/main")
    b = sub.add_parser("build", help="build release zips into dist/")
    b.add_argument("addons", nargs="*")
    p = sub.add_parser("publish", help="create GitHub releases for versions not released yet")
    p.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()
    return {"check": cmd_check, "build": cmd_build, "publish": cmd_publish}[args.cmd](args)


if __name__ == "__main__":
    sys.exit(main())
