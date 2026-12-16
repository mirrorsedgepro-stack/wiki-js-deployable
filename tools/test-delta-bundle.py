import runpy
import tempfile
import unittest
from pathlib import Path

module = runpy.run_path(str(Path(__file__).with_name("delta-bundle.py")))
build, git = module["build"], module["git"]


class DeltaTest(unittest.TestCase):
    def test_round_trip(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "src"
            repo.mkdir()
            git(repo, "init", "-q", "-b", "main")
            git(repo, "config", "core.autocrlf", "false")
            def commit():
                git(repo, "add", "-A")
                git(repo, "-c", "user.name=Fixture", "-c", "user.email=test@example.org",
                    "commit", "-qm", "Test")
                return git(repo, "rev-parse", "HEAD").decode().strip()
            pages = repo / "en/jcee"
            pages.mkdir(parents=True)
            for name in ["edit.md", "remove.md", "old.md", "picture.png"]:
                (pages / name).write_bytes(b"old")
            old = commit()
            git(root, "clone", "-q", "--no-local", "--bare", str(repo), "target")
            (pages / "edit.md").write_bytes(b"edited")
            (pages / "remove.md").unlink()
            (pages / "old.md").rename(pages / "new.md")
            (pages / "picture.png").write_bytes(b"new")
            (pages / "folder").mkdir()
            (pages / "folder/add.md").write_bytes(b"added")
            new = commit()
            out = root / "kit"
            args = (repo, out, old, "sha256:" + "a" * 64, "fixture")
            result = build(*args, dry_run=True)
            self.assertFalse(out.exists())
            self.assertEqual((result["added_pages"], result["deleted_pages"], result["modified_pages"],
                              result["modified_assets"]), (2, 2, 1, 1))
            build(*args)
            git(root / "target", "fetch", "-q", str(out / "delta.bundle"), "main:main")
            self.assertEqual(git(root / "target", "rev-parse", "main").decode().strip(), new)
            with self.assertRaises(ValueError):
                build(*args)
            (repo / "private.md").write_bytes(b"must never ship")
            commit()
            (repo / "private.md").unlink()
            commit()
            with self.assertRaisesRegex(ValueError, "out-of-scope"):
                build(*args, dry_run=True)


if __name__ == "__main__":
    unittest.main()
