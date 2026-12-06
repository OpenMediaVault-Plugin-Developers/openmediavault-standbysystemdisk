"""Tests for tools/upstream-release.sh, against throwaway git repositories.

Each test builds a bare "fork" (remote upstream), a bare "origin" and a
working clone, then runs the real script in the clone.

Run with: python3 -m unittest discover -s tests -v
"""

import os
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                      "tools", "upstream-release.sh")
ME = "me@example.com"
MAINTAINER = "maintainer@example.com"

# What the first releases sent the fork: the whole repository.
FIRST_RELEASE = {
    "debian/control": "Package: p\n",
    "debian/rules": "rules\n",
    "debian/changelog": "p (1.0.1) stable; urgency=low\n\n  * A fix.\n\n -- A <a@example.com>  Fri, 04 Dec 2026 10:00:00 +1100\n",
    "srv/salt/state.sls": "state\n",
    "usr/sbin/daemon": "v1\n",
    "usr/share/old.txt": "old\n",
    "README.md": "readme\n",
    "LICENSE": "gpl\n",
    ".gitignore": "*.deb\n",
    ".gitattributes": "* text=auto\n",
    "AGENTS.md": "agents\n",
    "CLAUDE.md": "claude\n",
    "docs/index.md": "site\n",
    "tests/test_x.py": "test\n",
    "tools/upstream-release.sh": "script\n",
    "Makefile": "make\n",
    ".github/workflows/ci.yml": "ci\n",
}


def git(cwd, *args, email=ME, check=True):
    env = dict(os.environ,
               GIT_AUTHOR_NAME="A", GIT_AUTHOR_EMAIL=email,
               GIT_COMMITTER_NAME="A", GIT_COMMITTER_EMAIL=email,
               GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
    return subprocess.run(["git", *args], cwd=cwd, env=env, check=check,
                          capture_output=True, text=True)


def write(root, files):
    for path, text in files.items():
        full = os.path.join(root, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w") as f:
            f.write(text)


class UpstreamReleaseTest(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.fork = os.path.join(self.tmp, "fork.git")
        self.origin = os.path.join(self.tmp, "origin.git")
        self.work = os.path.join(self.tmp, "work")
        for bare in (self.fork, self.origin):
            git(self.tmp, "init", "-q", "--bare", "-b", "main", bare)
        git(self.tmp, "init", "-q", "-b", "main", self.work)
        git(self.work, "config", "user.email", ME)
        git(self.work, "remote", "add", "origin", self.origin)
        git(self.work, "remote", "add", "upstream", self.fork)
        write(self.work, FIRST_RELEASE)
        self.commit("first release")
        git(self.work, "push", "-q", "origin", "main")
        git(self.work, "push", "-q", "upstream", "main")

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def commit(self, message, cwd=None, email=ME):
        cwd = cwd or self.work
        git(cwd, "add", "-A")
        git(cwd, "commit", "-q", "-m", message, email=email)

    def tag(self, name):
        git(self.work, "tag", name)
        git(self.work, "push", "-q", "origin", "main", name)

    def maintainer_commit(self, files, message):
        """A commit made directly on the fork by its maintainer."""
        clone = os.path.join(self.tmp, "maintainer")
        if not os.path.isdir(clone):
            git(self.tmp, "clone", "-q", self.fork, clone)
        git(clone, "pull", "-q")
        write(clone, files)
        self.commit(message, cwd=clone, email=MAINTAINER)
        git(clone, "push", "-q")

    def release(self, tag):
        return subprocess.run(["sh", SCRIPT, tag], cwd=self.work,
                              capture_output=True, text=True,
                              env=dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull,
                                       GIT_CONFIG_NOSYSTEM="1"))

    def branch_files(self, branch):
        out = git(self.work, "ls-tree", "-r", "--name-only", branch).stdout
        return set(out.split())

    def show(self, rev, path):
        return git(self.work, "show", f"{rev}:{path}").stdout

    def test_sends_listed_paths_and_removes_our_other_files(self):
        write(self.work, {"usr/sbin/daemon": "v2\n", "AGENTS.md": "agents v2\n",
                          "tools/new.sh": "new\n", "NOTES.md": "notes\n"})
        os.remove(os.path.join(self.work, "usr/share/old.txt"))
        self.commit("v1.0.1")
        self.tag("v1.0.1")

        result = self.release("v1.0.1")
        self.assertEqual(result.returncode, 0, result.stderr)
        files = self.branch_files("omv-extras/v1.0.1")
        self.assertEqual(files, {
            "debian/control", "debian/rules", "debian/changelog", "srv/salt/state.sls",
            "usr/sbin/daemon", "README.md", "LICENSE",
            ".gitignore", ".gitattributes"})
        self.assertEqual(self.show("omv-extras/v1.0.1", "usr/sbin/daemon"), "v2\n")
        # The script leaves the working tree where it was.
        self.assertEqual(git(self.work, "branch", "--show-current").stdout.strip(), "main")
        self.assertEqual(git(self.work, "status", "--porcelain").stdout, "")

    def test_keeps_files_the_maintainer_added(self):
        self.maintainer_commit({"usr/share/locale/de.po": "de\n",
                                ".github/FUNDING.yml": "fund\n"}, "add locale")
        git(self.work, "fetch", "-q", "upstream")
        git(self.work, "cherry-pick", "upstream/main")
        write(self.work, {"usr/sbin/daemon": "v2\n"})
        self.commit("v1.0.1")
        self.tag("v1.0.1")

        result = self.release("v1.0.1")
        self.assertEqual(result.returncode, 0, result.stderr)
        files = self.branch_files("omv-extras/v1.0.1")
        self.assertIn("usr/share/locale/de.po", files)
        self.assertIn(".github/FUNDING.yml", files)
        self.assertNotIn(".github/workflows/ci.yml", files)

    def test_stops_when_the_fork_has_commits_we_lack(self):
        self.maintainer_commit({"debian/rules": "fixed\n"}, "fix rules")
        write(self.work, {"usr/sbin/daemon": "v2\n"})
        self.commit("v1.0.1")
        self.tag("v1.0.1")

        result = self.release("v1.0.1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("fix rules", result.stderr)
        self.assertNotIn("omv-extras/v1.0.1", git(self.work, "branch").stdout)

    def test_stops_when_a_listed_path_is_missing(self):
        shutil.rmtree(os.path.join(self.work, "srv"))
        self.commit("drop srv")
        self.tag("v1.0.1")

        result = self.release("v1.0.1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("has no srv", result.stderr)
        self.assertNotIn("omv-extras/v1.0.1", git(self.work, "branch").stdout)

    def test_nothing_to_send_after_a_release(self):
        write(self.work, {"usr/sbin/daemon": "v2\n"})
        self.commit("v1.0.1")
        self.tag("v1.0.1")
        self.assertEqual(self.release("v1.0.1").returncode, 0)
        git(self.work, "push", "-q", "upstream", "omv-extras/v1.0.1:main")
        git(self.work, "fetch", "-q", "upstream")

        write(self.work, {"tools/new.sh": "dev only\n"})
        self.commit("dev change")
        self.tag("v1.0.2")
        result = self.release("v1.0.2")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Nothing to send", result.stdout)


if __name__ == "__main__":
    unittest.main()
