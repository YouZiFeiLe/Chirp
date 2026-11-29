#!/usr/bin/env python3
"""Exercise GitHub PR publication with local Git remotes and disposable signing files."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


PUBLISH = Path(__file__).with_name("publish-open-source.sh").resolve()


class GitHubSnapshotTest(unittest.TestCase):
    def test_signing_stays_on_gitlab(self):
        with tempfile.TemporaryDirectory() as sandbox:
            root = Path(sandbox)
            source, gitlab, github = (root / name for name in ("source", "gitlab.git", "github.git"))
            source.mkdir()
            tools = root / "bin"
            tools.mkdir()
            payload = root / "pull.json"
            env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
            env.update(PATH=str(tools) + os.pathsep + env["PATH"],
                       GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", GIT_ALLOW_PROTOCOL="file",
                       GIT_AUTHOR_NAME="Test", GIT_AUTHOR_EMAIL="test@example.invalid",
                       GIT_COMMITTER_NAME="Test", GIT_COMMITTER_EMAIL="test@example.invalid",
                       CI_JOB_ID="1", DOCKERHUB_TOKEN="test", TEST_PR_PAYLOAD=str(payload))

            def git(*args, cwd=source):
                return subprocess.check_output(["git", *args], cwd=cwd, env=env, text=True).strip()

            def commit(subject):
                git("add", "-A")
                git("commit", "-qm", subject)
                return git("rev-parse", "HEAD")

            def publish(tag, *, token="test", existing_pr=False):
                git("tag", tag)
                git("push", "-q", "origin", "push-to-github", "refs/tags/" + tag)
                result = subprocess.run(["sh", "scripts/publish-open-source.sh"], cwd=source,
                                        env=dict(env, CI_COMMIT_SHA=git("rev-parse", "HEAD"),
                                                 CI_COMMIT_TAG=tag, GITHUB_PUSH_TOKEN=token,
                                                 TEST_OPEN_PRS='[{"number": 7}]' if existing_pr else '[]'),
                                        capture_output=True, text=True, check=False)
                self.assertEqual(result.returncode, 0, result.stderr)
                return result.stdout

            (tools / "docker").write_text("#!/bin/sh\nexit 0\n")
            (tools / "curl").write_text("""#!/usr/bin/env python3
import os, shutil, sys
from pathlib import Path
args = sys.argv[1:]
output = Path(args[args.index('-o') + 1])
if args[args.index('-X') + 1] == 'GET':
    output.write_text(os.environ['TEST_OPEN_PRS'])
else:
    shutil.copyfile(args[args.index('--data-binary') + 1][1:], os.environ['TEST_PR_PAYLOAD'])
    output.write_text('{}')
print('200', end='')
""")
            for tool in tools.iterdir():
                tool.chmod(0o755)
            git("init", "-q", "--bare", "-b", "main", github)
            git("init", "-q", "--bare", "-b", "push-to-github", gitlab)
            git("init", "-q", "-b", "legacy")
            git("remote", "add", "origin", gitlab.as_uri())
            git("config", f"url.{github.as_uri()}.insteadOf", "https://github.com/YouZiFeiLe/Chirp.git")
            scripts = source / "scripts"
            scripts.mkdir()
            shutil.copyfile(PUBLISH, scripts / PUBLISH.name)
            (scripts / "test-open-source-compose.sh").write_text("exit 0\n")
            trust = source / "Client/apple/Shared/Resources/AuthorizationTrust.json"
            trust.parent.mkdir(parents=True)
            trust.write_text("{}\n")
            signing = source / "Client/android/signing"
            signing.mkdir(parents=True)
            store = signing / "release.p12"
            store.write_text("previously public fixture")
            legacy = commit("Previous release")
            git("push", "-q", github.as_uri(), "HEAD:main")
            git("update-ref", "refs/heads/release/migration", legacy, cwd=github)

            git("checkout", "-q", "--orphan", "push-to-github")
            store.write_text("private baseline")
            commit("GitLab baseline with the same public files")
            store.write_text("GitLab-only fixture")
            hidden = signing / "nested/.future-key"
            hidden.parent.mkdir()
            hidden.write_text("nested GitLab-only fixture")
            private_commit = commit("Private signing rotation")
            private_objects = [private_commit, git("hash-object", store), git("hash-object", hidden)]
            self.assertIn("Updated pull request #7", publish("migration", existing_pr=True))
            snapshot = git("rev-parse", "release/migration", cwd=github)
            self.assertEqual(git("show", "-s", "--format=%P", snapshot, cwd=github), legacy)
            self.assertEqual(git("diff", "--name-status", legacy, snapshot, cwd=github),
                             "D\tClient/android/signing/release.p12")
            description = json.loads(payload.read_text())["body"] + git("show", "-s", "--format=%B", snapshot, cwd=github)
            self.assertNotIn("Private signing rotation", description)
            self.assertNotIn("GitLab baseline", description)
            git("update-ref", "refs/heads/main", snapshot, cwd=github)

            store.write_text("next private signing fixture")
            commit("Second private rotation")
            payload.unlink()
            publish("private-only", token="")
            self.assertFalse(payload.exists())
            self.assertEqual(git("branch", "--list", "release/private-only", cwd=github), "")

            public_file = source / "Client/android/signing-tools.txt"
            public_file.write_text("public change")
            hidden.write_text("updated nested GitLab-only fixture")
            commit("Public Android tools")
            self.assertIn("Created pull request", publish("mixed"))
            snapshot = git("rev-parse", "release/mixed", cwd=github)
            self.assertEqual(git("ls-tree", "-r", "--name-only", snapshot, "--", "Client/android", cwd=github),
                             "Client/android/signing-tools.txt")
            description = json.loads(payload.read_text())["body"] + git("show", "-s", "--format=%B", snapshot, cwd=github)
            self.assertIn("Public Android tools", description)
            self.assertNotIn("Second private rotation", description)
            self.assertEqual(git("status", "--porcelain"), "")
            self.assertEqual(git("show", "push-to-github:Client/android/signing/release.p12", cwd=gitlab),
                             store.read_text())
            self.assertEqual(git("tag", "--list", cwd=github), "")
            for obj in [*private_objects, git("hash-object", store), git("hash-object", hidden)]:
                check = subprocess.run(["git", "cat-file", "-e", obj], cwd=github, env=env, capture_output=True)
                self.assertNotEqual(check.returncode, 0, f"Private object reached GitHub: {obj}")


if __name__ == "__main__":
    unittest.main()
