"""Offline release checks. Run with python3 -m unittest Scripts.test_release."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from Scripts import release as r


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.state = {"version": "1.02", "build": 5}

    def test_metadata_and_changelog(self):
        for name in r.FILES[:2]:
            path = self.root / name
            path.parent.mkdir(parents=True)
            path.write_text('MARKETING_VERSION = "1.01";\nCURRENT_PROJECT_VERSION = 4;\n' * 2)
        windows = self.root / r.WINDOWS
        windows.parent.mkdir(parents=True)
        windows.write_text("<Version>1.1.0</Version><FileVersion>1.1.0.4</FileVersion>"
                           "<InformationalVersion>1.01</InformationalVersion>")
        log = self.root / "CHANGELOG.txt"
        log.write_text("Unreleased\n- A change\n\nEarlier release\n")
        with self.assertRaises(RuntimeError):
            r.versions(self.root, "1.01", "today")
        self.assertEqual(r.versions(self.root, "1.02", "today"), (5, "- A change"))
        self.assertIn("1.2.0.5", windows.read_text())
        self.assertIn("v1.02 (build 5) — today", log.read_text())
        build, changes = r.versions(self.root, "1.02.1", "tomorrow")
        self.assertEqual(build, 6)
        self.assertNotIn("A change", changes)
        self.assertIn("Earlier release", log.read_text())
        self.assertIn("1.2.1.6", windows.read_text())

    def test_versions_reject_paths_and_invalid_components(self):
        for version in ("../1.01", "1.2-beta", "1.2.3.4", "1.65535", "-1.0"):
            with self.assertRaises(RuntimeError):
                r.numeric(version)

    def test_windows_download_and_manifest(self):
        names = r.filenames("1.06")
        self.assertEqual(names, ["Impono-1.06-macOS-universal.zip", "Impono-1.06-Windows-x64.exe",
                                 "Impono-1.06-iOS-Simulator-arm64-preview.zip"])
        for name in names:
            (self.root / name).write_bytes(name.encode())
        r.checksums(self.root, "1.06")
        manifest = (self.root / "SHA256SUMS.txt").read_text()
        self.assertIn(f"{r.sha(self.root / names[1])}  {names[1]}\n", manifest)
        notes = r.notes("1.06", 18, "- Updated")
        windows = next(line for line in notes.splitlines() if names[1] in line)
        self.assertNotIn("preview", windows.lower())
        self.assertNotIn("three ZIP", notes)

    def test_windows_requires_single_x64_bundle_with_matching_versions(self):
        exe = self.root / "Impono.exe"
        header = b"MZ" + bytes(58) + (64).to_bytes(4, "little") + b"PE\0\0\x64\x86"
        versions = "1.6.0.18\x001.06\x00".encode("utf-16le")
        bundle = b"Impono.dll Sync.dll System.Private.CoreLib.dll PresentationFramework.dll wpfgfx_cor3.dll"
        exe.write_bytes(header + versions + bundle)
        self.assertEqual(r.verify_windows(self.root, "1.06", 18), exe)
        with self.assertRaisesRegex(RuntimeError, "version"):
            r.verify_windows(self.root, "1.06", 17)
        exe.write_bytes(header + versions)
        with self.assertRaisesRegex(RuntimeError, "bundle"):
            r.verify_windows(self.root, "1.06", 18)
        exe.write_bytes(header[:-2] + b"\x4c\x01" + versions + bundle)
        with self.assertRaisesRegex(RuntimeError, "x64"):
            r.verify_windows(self.root, "1.06", 18)
        (self.root / "Sync.pdb").touch()
        with self.assertRaisesRegex(RuntimeError, "only"):
            r.verify_windows(self.root, "1.06", 18)

    @patch.object(r, "run")
    def test_interrupted_apple_wait_reuses_submission(self, run):
        run.side_effect = ['{"id":"abc"}', KeyboardInterrupt(), '{"status":"Accepted"}']
        with self.assertRaises(KeyboardInterrupt):
            r.notarize(self.root, self.state)
        saved = json.loads((self.root / "state.json").read_text())
        r.notarize(self.root, saved)
        self.assertEqual([c.args[2] for c in run.call_args_list], ["submit", "wait", "wait"])

    @patch.object(r, "run")
    def test_rejection_stops_before_packaging(self, run):
        run.side_effect = ['{"id":"abc"}', '{"status":"Invalid"}', None]
        with self.assertRaisesRegex(RuntimeError, "Invalid"):
            r.notarize(self.root, self.state)
        self.assertEqual(run.call_args.args[2], "log")

    def draft(self):
        for name in r.filenames("1.02"):
            (self.root / name).write_bytes(name.encode())
        self.state.update(assets=r.checksums(self.root, "1.02"), draft="123")
        (self.root / "RELEASE-1.02.md").write_text("Notes")
        assets = [dict(name=name, digest="sha256:" + digest, state="uploaded",
                       size=(self.root / name).stat().st_size)
                  for name, digest in self.state["assets"].items()]
        return dict(id="123", tagName="v1.02", isDraft=True, isPrerelease=False,
                    body="Notes", name="Impono v1.02", assets=assets, url="example")

    @patch.object(r, "run")
    @patch.object(r, "view")
    def test_resume_uploads_only_missing_files_before_publishing(self, view, run):
        draft = self.draft()
        view.side_effect = [dict(draft, assets=draft["assets"][:-1]), draft, dict(draft, isDraft=False)]
        r.publish(self.root, self.state, self.root)
        upload, publish = run.call_args_list
        self.assertEqual(upload.args[2], "upload")
        self.assertEqual(upload.args[6:], (self.root / "SHA256SUMS.txt",))
        self.assertIn("--draft=false", publish.args)
        self.assertEqual(self.state["published"], "example")

    @patch.object(r, "run")
    @patch.object(r, "view")
    def test_bad_digest_or_unknown_asset_never_publishes(self, view, run):
        for field in ("digest", "name"):
            draft = self.draft()
            draft["assets"][0][field] = "unknown"
            view.return_value = draft
            with self.assertRaisesRegex(RuntimeError, "asset"):
                r.publish(self.root, self.state, self.root)
            run.assert_not_called()

    @patch.object(r, "run")
    @patch.object(r, "view")
    def test_never_replaces_public_assets(self, view, run):
        view.return_value = dict(self.draft(), isDraft=False, assets=[])
        with self.assertRaisesRegex(RuntimeError, "public"):
            r.publish(self.root, self.state, self.root)
        run.assert_not_called()

    @patch.object(r, "check_checkout")
    @patch.object(r, "release_exists", return_value=False)
    def test_atomic_push_and_retry_in_disposable_repositories(self, *_):
        checkout = self.root / "checkout"
        checkout.mkdir()
        with patch.object(r, "ROOT", checkout):
            r.git("init", "--initial-branch=main")
            r.git("config", "user.name", "Test")
            r.git("config", "user.email", "test@example.org")
            r.git("config", "commit.gpgsign", "false")
            r.git("config", "tag.gpgsign", "false")
            r.git("init", "--bare", self.root / "remote")
            r.git("remote", "add", "origin", self.root / "remote")
            r.git("commit", "--allow-empty", "-m", "Original")
            r.git("push", "origin", "main")
            notes = self.root / "RELEASE-1.02.md"
            notes.write_text("New version")
            self.state.update(head=r.git("rev-parse", "HEAD"), metadata={notes.name: r.sha(notes)})
            r.push(self.root, self.state)
            r.push(self.root, self.state)
            self.assertEqual(r.git("rev-list", "--count", "HEAD"), "2")
            self.assertEqual(r.remote_refs("v1.02")["refs/heads/main"], self.state["commit"])
            self.assertEqual(r.git("rev-parse", "v1.02^{}"), self.state["commit"])
