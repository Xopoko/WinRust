"""Exercise the actual fork merge script with disposable, file-only remotes."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("candidate.sh").resolve()
UPSTREAM = "https://github.com/HuhDept/WinRust.git"


class CandidateTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=os.environ.get("RUNNER_TEMP"))
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        # A Windows checkout may use CRLF, while the actual workflow runs on Linux.
        self.script = self.root / "candidate.sh"
        self.script.write_bytes(SCRIPT.read_bytes().replace(b"\r\n", b"\n"))
        self.env = dict(
            os.environ, GIT_ALLOW_PROTOCOL="file", GIT_CONFIG_GLOBAL=os.devnull,
            GIT_AUTHOR_NAME="Xopoko", GIT_AUTHOR_EMAIL="Xopoko@users.noreply.github.com",
            GIT_COMMITTER_NAME="Xopoko", GIT_COMMITTER_EMAIL="Xopoko@users.noreply.github.com",
            GITHUB_ACTOR="Xopoko", GITHUB_EVENT_NAME="schedule", RESOLUTION="",
            RUNNER_TEMP=self.root.as_posix(), MERGE_DATE="2026-01-01T10:00:00Z",
            GITHUB_OUTPUT=(self.root / "output").as_posix(),
            GITHUB_STEP_SUMMARY=(self.root / "summary").as_posix(),
        )
        self.git("init", "-q", "-b", "main")
        self.git("init", "-q", "--bare", "origin.git")
        self.git("init", "-q", "--bare", "source.git")
        self.git("remote", "add", "origin", (self.root / "origin.git").as_posix())
        source = (self.root / "source.git").as_posix()
        self.git("config", f"url.{source}.insteadOf", UPSTREAM)
        self.commit({"src/app": "original", ".github/workflows/test.yml": "original"})
        self.git("branch", "source")
        self.base = self.commit({
            "src/app": "fork", "scripts/fork/check": "protected",
            "scripts/sync-upstream.ps1": "protected",
        })
        self.git("push", "-q", "origin", "main")

    def git(self, *args, data=None):
        return subprocess.check_output(
            ["git", *args], input=data, text=True, cwd=self.root, env=self.env
        ).strip()

    def commit(self, files):
        for name, value in files.items():
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(value + "\n", encoding="utf-8")
            self.git("add", "--", name)
        self.git("commit", "-qm", "Change sample")
        return self.git("rev-parse", "HEAD")

    def upstream(self, conflict=True):
        self.git("switch", "-q", "source")
        changes = {"src/new": "incoming", ".github/workflows/test.yml": "upstream"}
        if conflict:
            changes["src/app"] = "incoming"
        self.incoming = self.commit(changes)
        self.git("push", "-q", UPSTREAM, "source:main")
        self.git("switch", "-q", "main")

    def run_script(self, stage="plan", ok=True):
        output = self.root / "output"
        output.unlink(missing_ok=True)
        result = subprocess.run(
            [shutil.which("bash") or "bash", "candidate.sh", stage], cwd=self.root, env=self.env,
            capture_output=True, text=True, timeout=30
        )
        self.assertEqual(result.returncode == 0, ok, result.stderr + result.stdout)
        self.report = result.stdout
        if not output.exists():
            return {}
        return dict(line.split("=", 1) for line in output.read_text().splitlines())

    def propose(self, value="fork and incoming", protected=False, parents=None):
        self.git("read-tree", self.base)
        for path, text in [("src/app", value), ("src/new", "incoming")]:
            blob = self.git("hash-object", "-w", "--stdin", data=text + "\n")
            self.git("update-index", "--add", "--cacheinfo", f"100644,{blob},{path}")
        if protected:
            self.git("update-index", "--force-remove", "scripts/fork/check")
        others = ("-p", self.incoming) if parents is None else parents
        sha = self.git("commit-tree", self.git("write-tree"), "-p", self.base,
                       *others, "-m", "Resolve sample")
        self.git("read-tree", self.base)
        self.git("push", "-q", "origin", f"{sha}:refs/heads/sync-review/{sha}")
        self.env.update(GITHUB_EVENT_NAME="workflow_dispatch", RESOLUTION=sha,
                        EXPECTED_SOURCE=self.incoming, EXPECTED_COMMIT=sha)
        return sha

    def published(self):
        return self.git("ls-remote", "origin", "refs/heads/main").split()[0]

    def test_conflict_requires_an_exact_tested_resolution(self):
        self.upstream()
        self.run_script(ok=False)
        self.assertIn(f"::error title=Upstream merge conflict::{self.base} {self.incoming}", self.report)
        sha = self.propose()
        self.assertEqual(self.run_script(), {"source": self.incoming, "candidate": sha})
        self.assertEqual(self.published(), self.base)
        self.env["EXPECTED_COMMIT"] = "0" * 40
        self.run_script("publish", ok=False)
        self.assertNotIn("Upstream merge conflict", self.report)
        self.assertEqual(self.published(), self.base)
        self.env["EXPECTED_COMMIT"] = sha
        self.run_script("publish")
        self.assertEqual(self.published(), sha)

    def test_reject_unsafe_candidates(self):
        self.upstream()
        self.propose(protected=True)
        self.run_script(ok=False)
        self.propose(value="<<<<<<< HEAD")
        self.run_script(ok=False)
        self.propose(parents=())
        self.run_script(ok=False)
        self.propose()
        self.env["GITHUB_ACTOR"] = "someone-else"
        self.run_script(ok=False)
        self.assertEqual(self.published(), self.base)

    def test_concurrent_main_change_stops_publication(self):
        self.upstream()
        self.propose()
        self.run_script()
        new = self.commit({"src/local": "newer"})
        self.git("push", "-q", "origin", "main")
        self.git("switch", "-q", "--detach", self.base)
        self.run_script("publish", ok=False)
        self.assertEqual(self.published(), new)

    def test_clean_merge_keeps_fork_and_workflow(self):
        self.upstream(conflict=False)
        result = self.run_script()
        sha = result["candidate"]
        self.assertEqual(self.git("show", sha + ":src/app"), "fork")
        self.assertEqual(self.git("show", sha + ":src/new"), "incoming")
        self.assertEqual(self.git("show", sha + ":.github/workflows/test.yml"), "original")
        self.env.update(EXPECTED_SOURCE=self.incoming, EXPECTED_COMMIT=sha)
        self.run_script("publish")
        self.assertEqual(self.published(), sha)

    def test_skip_only_when_there_is_nothing_to_build(self):
        self.git("push", "-q", UPSTREAM, "source:main")
        self.assertEqual(self.run_script(), {})
        self.env.update(GITHUB_EVENT_NAME="push", PUSH_BASE=self.base)
        self.commit({"scripts/fork/check": "only tooling"})
        self.assertEqual(self.run_script(), {})
        tip = self.commit({"src/app": "new behavior"})
        self.assertEqual(self.run_script()["candidate"], tip)


if __name__ == "__main__":
    unittest.main()
