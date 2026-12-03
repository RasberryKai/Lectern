#!/usr/bin/env python3
"""Exercise the slot protocol in disposable directories, without opening the app."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stdout
import io
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import tempfile
import threading
import unittest
from unittest.mock import patch


qa = runpy.run_path(str(Path(__file__).with_name("qa-slot.py")))
Registry, SlotError = qa["Registry"], qa["SlotError"]
LEASE_SECONDS = qa["LEASE_SECONDS"]


class SlotProtocol(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.base = Path(temporary.name).resolve() / "slots"
        self.now = 10_000
        self.registry = self.connect()
        self.addCleanup(self.registry.db.close)

    def connect(self):
        return Registry(self.base, clock=lambda: self.now)

    def acquire(self):
        return self.registry.acquire(os.getpid())

    def stage(self, slot, token, contents):
        destination = self.registry.bundle(slot)
        staged = self.registry.work(slot, token) / "output" / destination.name
        staged.mkdir(parents=True)
        (staged / "sentinel").write_text(contents)
        self.write_identity(staged, f"com.lectern.qa.{slot}")
        self.registry.db.execute(
            "UPDATE leases SET activity = 'build', controller = ? WHERE slot = ?", (os.getpid(), slot)
        )
        return staged

    @staticmethod
    def write_identity(app, identifier):
        contents = app / "Contents"
        contents.mkdir(exist_ok=True)
        with (contents / "Info.plist").open("wb") as stream:
            plistlib.dump({"CFBundleIdentifier": identifier, "CFBundleExecutable": "LecternApp"}, stream)

    def test_production_bundle_identity_is_rejected(self):
        slot, token = self.acquire()
        staged = self.stage(slot, token, "production")
        self.write_identity(staged, "com.lectern.mac")
        with self.assertRaisesRegex(SlotError, "bundle identity"):
            self.registry.publish(slot, token, None, staged)
        staged.rename(self.registry.bundle(slot))
        self.registry.db.execute("UPDATE leases SET built = 1, activity = NULL WHERE slot = ?", (slot,))
        with self.assertRaisesRegex(SlotError, "bundle identity"):
            self.registry.perform(slot, token, "run")

    def test_qa_signature_requires_the_specific_slot(self):
        app = self.registry.bundle("a")
        (app / "Contents" / "MacOS").mkdir(parents=True)
        self.write_identity(app, "com.lectern.qa.a")
        executable = app / "Contents" / "MacOS" / "LecternApp"
        shutil.copyfile("/usr/bin/true", executable)
        executable.chmod(0o700)
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(app)],
                       check=True, capture_output=True)
        qa["verify_bundle_signature"](app, "a")
        with self.assertRaisesRegex(SlotError, "signature verification failed"):
            qa["verify_bundle_signature"](app, "b")

    def test_simultaneous_acquire_exhaustion_and_release(self):
        start = threading.Barrier(2)

        def claim():
            registry = self.connect()
            try:
                start.wait(timeout=5)
                return registry.acquire(os.getpid())
            finally:
                registry.db.close()

        with ThreadPoolExecutor(2) as pool:
            first, second = [future.result() for future in (pool.submit(claim), pool.submit(claim))]
        self.assertEqual({first[0], second[0]}, {"a", "b"})
        self.assertIsNone(self.acquire())
        self.registry.end(*first)
        successor = self.acquire()
        self.assertEqual(successor[0], first[0])
        self.assertNotEqual(successor[1], first[1])
        self.assertTrue(self.registry.fixture(*second).is_dir())

    def test_acquire_specific_identity(self):
        slot, token = self.registry.acquire(os.getpid(), preferred="b")
        self.assertEqual(slot, "b")
        self.assertIsNone(self.registry.acquire(os.getpid(), preferred="b"))
        self.assertEqual(self.acquire()[0], "a")
        self.registry.end(slot, token)
        self.assertEqual(self.registry.acquire(os.getpid(), preferred="b")[0], "b")

    def test_publish_is_fenced_and_swaps_nonempty_bundle(self):
        slot, token = self.acquire()
        other_slot, other_token = self.acquire()
        other = self.registry.bundle(other_slot)
        other.mkdir()
        (other / "sentinel").write_text("other")
        bundle = self.registry.bundle(slot)
        bundle.mkdir()
        (bundle / "sentinel").write_text("previous")
        staged = self.stage(slot, token, "new")

        with self.assertRaisesRegex(SlotError, "stale"):
            self.registry.publish(slot, other_token, None, staged)
        with self.assertRaisesRegex(SlotError, "Unexpected staged"):
            self.registry.publish(slot, token, None, other)
        self.registry.publish(slot, token, None, staged)
        self.assertEqual((bundle / "sentinel").read_text(), "new")
        self.assertEqual((staged / "sentinel").read_text(), "previous")
        self.assertEqual((other / "sentinel").read_text(), "other")
        self.assertTrue(self.registry.fixture(other_slot, other_token).is_dir())

    def test_expiry_blocks_late_worker_and_preserves_successor(self):
        slot, token = self.acquire()
        staged = self.stage(slot, token, "late")
        self.now += LEASE_SECONDS
        for action in (lambda: self.registry.publish(slot, token, None, staged),
                       lambda: self.registry.perform(slot, token, "run"),
                       lambda: self.registry.perform(slot, token, "build"),
                       lambda: self.registry.renew(slot, token), lambda: self.registry.end(slot, token)):
            with self.assertRaisesRegex(SlotError, "expired"):
                action()

        # The controller still exists, so another client receives B, even after expiry.
        self.assertEqual(self.acquire()[0], "b")
        self.assertIsNone(self.acquire())
        self.registry.db.execute("UPDATE leases SET controller = NULL WHERE slot = ?", (slot,))
        output = io.StringIO()
        with redirect_stdout(output):
            self.registry.status()
        self.assertIn("a: free", output.getvalue())
        successor_slot, successor = self.acquire()
        self.assertEqual(successor_slot, slot)
        for action in (lambda: self.registry.publish(slot, token, None, staged),
                       lambda: self.registry.end(slot, token), lambda: self.registry.renew(slot, token)):
            with self.assertRaisesRegex(SlotError, "stale"):
                action()
        self.assertTrue(self.registry.fixture(slot, successor).is_dir())
        self.assertFalse(self.registry.bundle(slot).exists())

    def test_live_ui_blocks_reclaim_and_a_second_ui(self):
        slot, token = self.acquire()
        other_slot, other_token = self.acquire()
        self.now += LEASE_SECONDS - 1
        self.registry.renew(other_slot, other_token)
        worker = subprocess.Popen(["/bin/sleep", "30"], start_new_session=True)
        try:
            self.registry.db.execute("UPDATE leases SET built = 1")
            self.registry.db.execute("UPDATE leases SET activity = 'run', worker = ? WHERE slot = ?",
                                     (worker.pid, slot))
            self.now += 1
            output = io.StringIO()
            with redirect_stdout(output):
                self.registry.status()
            self.assertIn("expired, waiting for cleanup", output.getvalue())
            self.assertIn(f"UI: {slot}", output.getvalue())
            with self.assertRaisesRegex(SlotError, "UI lease is busy"):
                self.registry.perform(other_slot, other_token, "run")
            with self.assertRaisesRegex(SlotError, "Owner PID .* still running"):
                self.registry.end(slot, None, recover=True)
        finally:
            worker.terminate()
            worker.wait()
        self.registry.reclaim_expired()
        self.assertEqual(self.acquire()[0], slot)
        self.assertEqual(self.registry.check(other_slot, other_token)["slot"], other_slot)

    def test_recovery_requires_worker_to_exit_even_when_owner_exited(self):
        slot, token = self.acquire()
        owner = subprocess.Popen(["/usr/bin/true"])
        owner.wait()
        worker = subprocess.Popen(["/bin/sleep", "30"], start_new_session=True)
        try:
            self.registry.db.execute(
                "UPDATE leases SET owner = ?, worker = ?, activity = 'build' WHERE slot = ?",
                (owner.pid, worker.pid, slot)
            )
            with self.assertRaisesRegex(SlotError, "still running"):
                self.registry.end(slot, None, recover=True)
        finally:
            worker.terminate()
            worker.wait()
        self.registry.end(slot, None, recover=True)
        self.assertFalse(self.registry.fixture(slot, token).exists())

    def test_missing_unsafe_and_overlapping_fixture_fail_closed(self):
        slot, token = self.acquire()
        root = self.registry.fixture(slot, token)
        library = root / "Library"
        library.rmdir()
        with self.assertRaises(FileNotFoundError):
            self.registry.perform(slot, token, "build")
        outside = self.base / "outside"
        outside.mkdir()
        library.symlink_to(outside, target_is_directory=True)
        with self.assertRaisesRegex(SlotError, "private"):
            qa["validate_fixture"](root)
        library.unlink()
        library.mkdir(mode=0o700)
        target = outside / "sentinel"
        target.write_text("external")
        os.link(target, library / "hardlink")
        with self.assertRaisesRegex(SlotError, "link or special file"):
            qa["validate_fixture"](root)
        (library / "hardlink").unlink()
        live_link = outside / "live-library-link"
        live_link.symlink_to(library, target_is_directory=True)
        with patch.dict(os.environ, {"LECTERN_LIBRARY_ROOT": str(live_link)}):
            with self.assertRaisesRegex(SlotError, "overlaps"):
                qa["validate_fixture"](root)
        alternate_case = Path(str(library).swapcase())
        if alternate_case.exists() and alternate_case.samefile(library):
            with patch.dict(os.environ, {"LECTERN_LIBRARY_ROOT": str(alternate_case)}):
                with self.assertRaisesRegex(SlotError, "overlaps"):
                    qa["validate_fixture"](root)
        self.assertEqual(target.read_text(), "external")
        self.assertIsNone(self.registry.check(slot, token)["activity"])

    def test_renew_only_before_expiry(self):
        slot, token = self.acquire()
        self.now += LEASE_SECONDS - 1
        self.registry.renew(slot, token)
        self.now += LEASE_SECONDS - 1
        self.assertEqual(self.registry.check(slot, token)["slot"], slot)
        self.now += 1
        with self.assertRaisesRegex(SlotError, "expired"):
            self.registry.renew(slot, token)


if __name__ == "__main__":
    os.umask(0o077)
    unittest.main()
