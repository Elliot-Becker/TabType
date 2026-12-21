"""Offline tests. No git remote, keychain or GitHub token is used."""
import copy
import hashlib
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import release_update as release


OLD = release.Build("2.4.0", 18, release.LEGACY[1])
NEW = release.Build("2.4.1", 19, "a" * 40)
CONTENT = b"test disk image"
SHA = hashlib.sha256(CONTENT).hexdigest()
ENV = {
    "GITHUB_REPOSITORY": release.REPO,
    "GITHUB_REF": "refs/heads/main",
    "GITHUB_EVENT_NAME": "workflow_dispatch",
    "GITHUB_SHA": NEW.commit,
    "GITHUB_WORKFLOW_REF": f"{release.REPO}/.github/workflows/{release.WORKFLOW}@refs/heads/main",
    "RELEASE_MODE": "publish",
}


def example():
    return dict(id=17, tag_name=NEW.tag, target_commitish=NEW.commit, draft=True,
                prerelease=False, body=release.release_notes("Release notes\n", SHA),
                assets=[dict(id=23, state="uploaded", size=len(CONTENT), name=NEW.filename, digest="sha256:" + SHA,
                             browser_download_url=f"{release.WEB}/releases/download/{NEW.tag}/{NEW.filename}")])


class ReleaseTests(unittest.TestCase):
    def stub(self, target, **kw):
        p = patch.object(release, target, **kw)
        self.addCleanup(p.stop)
        return p.start()

    def setUp(self):
        # Prevent simulated publication messages from appearing in real release logs.
        self.stub("print", create=True)
        env = patch.dict(os.environ, ENV, clear=True)
        env.start()
        self.addCleanup(env.stop)
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(temp.name)
        Path("docs/releases").mkdir(parents=True)
        Path(f"docs/releases/{NEW.version}.md").write_text("Release notes\n")
        self.draft = example()
        self.live = False
        self.gh = self.stub("api", side_effect=self.github)
        self.commands = self.stub("run", side_effect=self.command)
        self.read = self.stub("output", return_value="")
        self.check_app = self.stub("verify_app")
        self.stable = self.stub("current_release", side_effect=lambda: (NEW if self.live else OLD, self.draft))
        self.source = self.stub("build_at", return_value=NEW)
        self.mac = dict(head_sha=NEW.commit, head_branch="main", event="push",
                        head_repository={"full_name": release.REPO}, status="completed",
                        conclusion="success", html_url="fixture")
        self.main = NEW.commit
        self.download = CONTENT
        self.changes = []

    def github(self, path, *args):
        if path == "commits/main":
            return {"sha": self.main}
        if path.startswith("actions/workflows/tabtype-mac.yml/runs?"):
            self.assertIn("head_sha=" + NEW.commit, path)
            return {"workflow_runs": [self.mac]}
        if path == "releases?per_page=100":
            return [self.draft]
        if path == "releases/latest":
            return self.draft
        self.assertEqual(path, "releases/17")
        if args:
            self.changes.append(args)
            self.assertEqual(args, ("--method", "PATCH", "-F", "draft=false", "-f", "make_latest=true"))
            self.live = True
            self.draft["draft"] = False
        return copy.deepcopy(self.draft)

    def command(self, *args, **kwargs):
        if args[:2] == ("gh", "api"):
            self.assertEqual(args[-1], f"repos/{release.REPO}/releases/assets/23")
            kwargs["stdout"].write(self.download)

    def refuse(self, draft_id="17", digest=SHA):
        with self.assertRaises(release.Stop):
            release.promote(draft_id, digest, NEW.commit)
        self.assertEqual([], self.changes)

    def test_success_rechecks_the_public_download(self):
        release.promote("17", SHA, NEW.commit)
        self.assertTrue(self.live)
        self.assertEqual(1, len(self.changes))
        self.assertEqual(2, self.check_app.call_count)
        self.assertEqual(2, [c.args[:2] for c in self.commands.call_args_list].count(("hdiutil", "detach")))

    def test_only_explicit_main_dispatch_can_promote(self):
        for key, bad in (("GITHUB_REF", "refs/heads/feature"), ("GITHUB_EVENT_NAME", "push"),
                         ("GITHUB_REPOSITORY", "someone/another"), ("GITHUB_SHA", OLD.commit),
                         ("RELEASE_MODE", "verify"), ("GITHUB_WORKFLOW_REF", "other")):
            with self.subTest(key=key), patch.dict(os.environ, {key: bad}):
                self.refuse()
        for identifier, digest in [("", SHA), ("17/assets", SHA), ("17", ""), ("17", "f" * 64)]:
            self.refuse(identifier, digest)

    def test_versions_must_increase(self):
        for version in ("v2.4.1", "02.4.1", "2.4", "2.4.1-rc", "../2.4.1", "2.4.1\n"):
            with self.assertRaises(release.Stop):
                release.version_parts(version)
        for version, number in (("2.4.0", 19), ("2.4.1", 18), ("2.3.1", 17)):
            self.source.return_value = release.Build(version, number, NEW.commit)
            self.refuse()

    def test_reviewed_notes_required(self):
        notes = Path(f"docs/releases/{NEW.version}.md")
        for text in (" ", release.release_notes("bad", SHA), "changed after staging"):
            notes.write_text(text)
            self.refuse()

    def test_moving_main_and_existing_tags(self):
        self.main = OLD.commit
        self.refuse()
        self.main = NEW.commit
        self.read.return_value = "existing tag"
        self.refuse()
        self.read.return_value = ""
        self.check_app.side_effect = lambda *_: setattr(self, "main", OLD.commit)
        self.refuse()

    def test_unrelated_failed_pending_or_cancelled_checks(self):
        for changes in (dict(head_sha=OLD.commit), dict(head_branch="dev"), dict(event="pull_request"),
                        dict(head_repository={"full_name": "another/fork"}), dict(status="queued"),
                        dict(conclusion="failure"), dict(conclusion="cancelled")):
            with self.subTest(changes=changes), patch.dict(self.mac, changes):
                self.refuse()

    def test_malformed_draft(self):
        for changes in (dict(target_commitish=OLD.commit), dict(tag_name=OLD.tag), dict(draft=False),
                        dict(prerelease=True), dict(assets=[]), dict(assets=self.draft["assets"] * 2),
                        dict(body=self.draft["body"] * 2), dict(id=77)):
            with self.subTest(changes=changes), patch.dict(self.draft, changes):
                self.refuse()
        for changes in (dict(size=0), dict(size=release.MAX_SIZE + 1), dict(name="TabType.zip"),
                        dict(state="pending"), dict(digest=None), dict(digest="sha256:" + "f" * 64)):
            with self.subTest(changes=changes), patch.dict(self.draft["assets"][0], changes):
                self.refuse()

    def test_replaced_asset_and_changed_stable_release(self):
        self.check_app.side_effect = lambda *_: self.draft["assets"][0].update(id=44)
        self.refuse()
        self.draft = example()
        self.check_app.side_effect = None
        self.stable.side_effect = [(OLD, {}), (NEW, {})]
        self.refuse()

    def test_bad_download_never_mounted(self):
        for bad in (b"", b"x" * len(CONTENT)):
            self.download = bad
            self.refuse()
        self.check_app.assert_not_called()
        self.assertFalse(any(c.args[0] == "hdiutil" for c in self.commands.call_args_list))

    def test_untrusted_app_is_detached_and_never_published(self):
        self.check_app.side_effect = release.Stop("wrong certificate")
        self.refuse()
        self.assertEqual(("hdiutil", "detach"), self.commands.call_args.args[:2])

    def test_signed_metadata_must_match(self):
        info = dict(CFBundleIdentifier=release.IDENTIFIER, CFBundleShortVersionString=NEW.version,
                    CFBundleVersion=str(NEW.number), TabTypeUpdateRepo=release.REPO,
                    TabTypeSourceRevision=NEW.commit)
        release.check_info(info, NEW)
        for k in [*info, "TabTypeForkBuild"]:
            with self.subTest(key=k), self.assertRaises(release.Stop):
                release.check_info(dict(info, **{k: "wrong"}), NEW)

    def test_public_url_is_pinned(self):
        self.draft["draft"] = False
        self.draft["assets"][0]["browser_download_url"] += "?other"
        with self.assertRaises(release.Stop):
            release.check_asset(self.draft, NEW, False)

    def test_stage_only_requests_publication_of_the_approved_draft(self):
        image = Path(NEW.filename)
        image.write_bytes(CONTENT)
        release.stage(NEW, OLD, image, Path("notes"), SHA)
        create, dispatch = self.commands.call_args_list
        self.assertIn("--draft", create.args)
        self.assertIn(NEW.commit, create.args)
        self.assertEqual(("gh", "workflow", "run", release.WORKFLOW), dispatch.args[:4])
        for value in ("mode=publish", "draft_id=17", "sha256=" + SHA):
            self.assertIn(value, dispatch.args)
        self.assertEqual([], self.changes)

    def test_existing_draft_never_replaced(self):
        self.read.side_effect = ["", NEW.tag]
        with self.assertRaises(release.Stop):
            release.stage(NEW, OLD, Path("image"), Path("notes"), SHA)
        self.commands.assert_not_called()


if __name__ == "__main__":
    unittest.main()
