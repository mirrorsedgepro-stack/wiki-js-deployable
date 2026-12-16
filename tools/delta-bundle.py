#!/usr/bin/env python3
"""Build and verify a private staging bundle. This is not a sealed transfer kit."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import subprocess
import tempfile


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), "--no-replace-objects", *args])


def sha(text):
    if not re.fullmatch("[0-9a-f]{40}", text):
        raise ValueError("expected a full SHA-1 commit ID")
    return text


def counts(repo, old, new):
    result = {f"{k}_{t}": 0 for k in ("added", "modified", "deleted") for t in ("pages", "assets")}
    fields = git(repo, "diff", "--no-renames", "--name-status", "-z", old, new).split(b"\0")
    for change, name in zip(fields[::2], fields[1::2]):
        operation = {b"A": "added", b"M": "modified", b"D": "deleted"}[change]
        kind = "pages" if name.lower().endswith((b".md", b".html")) else "assets"
        result[f"{operation}_{kind}"] += 1
    return result


def check_tree(repo, commit):
    # A final-tree check alone misses out-of-scope content added and then deleted.
    for entry in git(repo, "ls-tree", "-rz", commit).split(b"\0"):
        if not entry:
            continue
        meta, name = entry.split(b"\t", 1)
        if not (name == b".gitignore" or name.startswith(b"en/jcee/")):
            raise ValueError("out-of-scope file in " + commit)
        if meta.split()[0] not in (b"100644", b"100755"):
            raise ValueError("unexpected link or submodule in " + commit)


def build(repo, out, old, image, host, dry_run=False):
    old = sha(old)
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", image):
        raise ValueError("supply the full Wiki.js image digest")
    if not re.fullmatch(r"[A-Za-z0-9._-]+", host):
        raise ValueError("invalid source host")
    new = sha(git(repo, "rev-parse", "refs/heads/main").decode().strip())
    if new == old:
        raise ValueError("already up to date")
    git(repo, "merge-base", "--is-ancestor", old, new)
    commits = git(repo, "rev-list", old + ".." + new).decode().splitlines()
    for commit in [old, *commits]:
        check_tree(repo, commit)
    info = {"from": old, "to": new, "commits": len(commits), "wiki_digest": image,
            "source_host": host, **counts(repo, old, new)}
    if dry_run:
        return info
    out = Path(out)
    if out.exists():
        raise ValueError("choose a new private staging directory")
    with tempfile.TemporaryDirectory(dir=out.parent) as scratch:
        stage = Path(scratch) / "stage"
        stage.mkdir(mode=0o700)
        bundle = (stage / "delta.bundle").resolve()
        git(repo, "bundle", "create", str(bundle), old + "..refs/heads/main")
        head = git(repo, "bundle", "list-heads", str(bundle)).decode().strip()
        if head != new + " refs/heads/main":
            raise ValueError("main changed while building, retry")
        git(repo, "bundle", "verify", str(bundle))
        with bundle.open("rb") as f:
            h = hashlib.sha256()
            for part in iter(lambda: f.read(1024 * 1024), b""):
                h.update(part)
        info["bundle_sha256"] = h.hexdigest()
        (stage / "manifest.txt").write_text("".join(f"{k}={v}\n" for k, v in info.items()), encoding="utf8")
        os.rename(stage, out)
    return info


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repo", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--since", required=True)
    parser.add_argument("--wiki-digest", required=True)
    parser.add_argument("--source-host", required=True)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    try:
        data = build(args.repo, args.out, args.since, args.wiki_digest, args.source_host, args.dry_run)
    except (ValueError, subprocess.CalledProcessError, OSError) as exc:
        parser.error(str(exc))
    for key, value in data.items():
        print(f"{key}={value}")
