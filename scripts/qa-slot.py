#!/usr/bin/env python3
"""Reserve and run one of two local Lectern QA apps (Python 3.9+, macOS)."""

import argparse
from contextlib import contextmanager
import ctypes
import os
from pathlib import Path
import plistlib
import pwd
import secrets
import shutil
import sqlite3
import stat
import subprocess
import sys
import time


CHECKOUT = Path(__file__).resolve().parent.parent
USER_HOME = Path(pwd.getpwuid(os.getuid()).pw_dir)
SUPPORT = USER_HOME / "Library" / "Application Support"
REGISTRY = SUPPORT / "Lectern QA"
SLOTS = ("a", "b")
LEASE_SECONDS = 30 * 60
FIXTURE_PARTS = ("Library", "Thumbnails", "Logs")


class SlotError(Exception):
    pass


def private_directory(path, *, create=False):
    if create:
        path.mkdir(mode=0o700, exist_ok=True)
    info = path.lstat()
    if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid()
            or info.st_mode & 0o077 or path.resolve(strict=True) != path):
        raise SlotError(f"Expected a private, user-owned directory: {path}")
    return path


def directory_contains(parent, path):
    try:
        identity = parent.stat()
    except FileNotFoundError:
        return parent == path or parent in path.parents
    for candidate in (path, *path.parents):
        try:
            if os.path.samestat(identity, candidate.stat()):
                return True
        except FileNotFoundError:
            continue
    return False


def bundle_identity(slot):
    return f"com.lectern.qa.{slot}"


def validate_bundle(app, slot):
    if not stat.S_ISDIR(app.lstat().st_mode):
        raise SlotError(f"Expected a QA app directory: {app}")
    with (app / "Contents" / "Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    if (info.get("CFBundleIdentifier") != bundle_identity(slot)
            or info.get("CFBundleExecutable") != "LecternApp"):
        raise SlotError(f"Expected the bundle identity for QA slot {slot}: {app}")


def verify_bundle_signature(app, slot):
    result = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--deep", "--strict",
         "-R", f'=identifier "{bundle_identity(slot)}"', str(app)], capture_output=True, text=True,
    )
    if result.returncode:
        raise SlotError(f"QA app signature verification failed: {result.stderr.strip()}")


def validate_fixture(path):
    private_directory(path)
    live_roots = [SUPPORT / "Lectern" / "Library"]
    if os.environ.get("LECTERN_LIBRARY_ROOT"):
        live_roots.append(Path(os.environ["LECTERN_LIBRARY_ROOT"]).expanduser())
    for live_root in live_roots:
        resolved = live_root.resolve()
        if directory_contains(path, resolved) or directory_contains(resolved, path):
            raise SlotError(f"Fixture overlaps a live library: {path}")

    for part in FIXTURE_PARTS:
        private_directory(path / part)
    device = path.stat().st_dev
    pending = [path]
    while pending:
        with os.scandir(pending.pop()) as items:
            for item in items:
                info = item.stat(follow_symlinks=False)
                if info.st_uid != os.getuid() or info.st_dev != device:
                    raise SlotError(f"Fixture contains a foreign file: {item.path}")
                if stat.S_ISDIR(info.st_mode):
                    pending.append(item.path)
                elif not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                    raise SlotError(f"Fixture contains a link or special file: {item.path}")


def process_exists(pid, *, group=False):
    if pid is None:
        return False
    try:
        # A negative ID probes the entire worker process group. Signal 0 changes no process.
        os.kill(-pid if group else pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def swap_bundle(staged, destination):
    if not stat.S_ISDIR(staged.lstat().st_mode):
        raise SlotError(f"Expected a staged app directory: {staged}")
    if not os.path.lexists(destination):
        staged.rename(destination)
        return
    if not stat.S_ISDIR(destination.lstat().st_mode):
        raise SlotError(f"Expected a QA app directory: {destination}")

    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    rename_swap = 0x00000002  # macOS RENAME_SWAP
    if rename(os.fsencode(staged), os.fsencode(destination), rename_swap) != 0:
        raise OSError(ctypes.get_errno(), "Could not atomically swap the QA bundle", destination)


class Registry:
    def __init__(self, base, *, clock=time.time):
        self.clock = clock
        self.base = private_directory(base, create=True)
        database = self.base / "slots.sqlite3"
        if os.path.lexists(database):
            info = database.lstat()
            if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1
                    or info.st_uid != os.getuid() or info.st_mode & 0o077):
                raise SlotError(f"Unsafe registry database: {database}")
        self.db = sqlite3.connect(database, isolation_level=None, timeout=5)
        self.db.row_factory = sqlite3.Row
        self.db.execute("""
            CREATE TABLE IF NOT EXISTS leases (
                slot TEXT PRIMARY KEY CHECK (slot IN ('a', 'b')),
                token TEXT NOT NULL,
                owner INTEGER NOT NULL,
                checkout TEXT NOT NULL,
                expires REAL NOT NULL,
                built INTEGER NOT NULL DEFAULT 0,
                activity TEXT CHECK (activity IN ('build', 'run')),
                controller INTEGER,
                worker INTEGER
            )
        """)
        self.db.execute("CREATE UNIQUE INDEX IF NOT EXISTS one_ui ON leases(activity) WHERE activity = 'run'")

    @contextmanager
    def transaction(self):
        self.db.execute("BEGIN IMMEDIATE")
        try:
            yield
            self.db.execute("COMMIT")
        except BaseException:
            self.db.execute("ROLLBACK")
            raise

    def bundle(self, slot):
        return self.base / slot / f"Lectern QA {slot.upper()}.app"

    def fixture(self, slot, token):
        return self.base / slot / "fixtures" / token

    def work(self, slot, token):
        return self.base / slot / "work" / token

    def reclaim_expired(self):
        expired = []
        with self.transaction():
            for row in self.db.execute("SELECT * FROM leases WHERE expires <= ?", (self.clock(),)).fetchall():
                if self.worker_active(row):
                    continue
                self.db.execute("DELETE FROM leases WHERE slot = ?", (row["slot"],))
                expired.append((row["slot"], row["token"]))
        for slot, token in expired:
            self.clean(slot, token)

    @staticmethod
    def worker_active(row):
        return process_exists(row["controller"]) or process_exists(row["worker"], group=True)

    def acquire(self, owner, preferred=None):
        if owner <= 1 or not process_exists(owner):
            raise SlotError("Choose a running owner PID (normally your shell).")
        self.reclaim_expired()
        with self.transaction():
            used = {row["slot"] for row in self.db.execute("SELECT slot FROM leases")}
            choices = (preferred,) if preferred else SLOTS
            slot = next((name for name in choices if name not in used), None)
            if slot is None:
                return None
            token = secrets.token_hex(32)
            self.db.execute("INSERT INTO leases (slot, token, owner, checkout, expires) VALUES (?, ?, ?, ?, ?)",
                            (slot, token, owner, str(CHECKOUT), self.clock() + LEASE_SECONDS))
        try:
            slot_dir = private_directory(self.base / slot, create=True)
            private_directory(slot_dir / "fixtures", create=True)
            private_directory(slot_dir / "work", create=True)
            fixture = private_directory(self.fixture(slot, token), create=True)
            for part in FIXTURE_PARTS:
                private_directory(fixture / part, create=True)
            validate_fixture(fixture)
        except (OSError, ValueError, SlotError):
            # Initialization has never published an app or started a worker.
            self.end(slot, token)
            raise
        return slot, token

    def status(self):
        self.reclaim_expired()
        rows = {row["slot"]: row for row in self.db.execute("SELECT * FROM leases")}
        for slot in SLOTS:
            row = rows.get(slot)
            if row:
                owner_state = "" if process_exists(row["owner"]) else " (exited)"
                activity = row["activity"] or ("ready" if row["built"] else "reserved")
                remaining = row["expires"] - self.clock()
                expiry = (f"expires in {max(1, round(remaining / 60))} min" if remaining > 0
                          else "expired, waiting for cleanup")
                worker = f", process group {row['worker']}" if row["worker"] else ""
                print(f"{slot}: {activity}, {expiry}, owner {row['owner']}{owner_state}{worker}, {row['checkout']}")
            else:
                print(f"{slot}: free")
        ui = next((slot for slot, row in rows.items() if row["activity"] == "run"), "free")
        print(f"UI: {ui}")

    def check(self, slot, token, *, allow_expired=False):
        row = self.db.execute("SELECT * FROM leases WHERE slot = ?", (slot,)).fetchone()
        if row is None or (token is not None and not secrets.compare_digest(row["token"], token)):
            raise SlotError(f"No matching lease for slot {slot} (stale or invalid token).")
        if not allow_expired and row["expires"] <= self.clock():
            raise SlotError(f"Lease for slot {slot} has expired.")
        return row

    def renew(self, slot, token):
        with self.transaction():
            row = self.check(slot, token)
            if not process_exists(row["owner"]):
                raise SlotError("The lease owner exited.")
            self.db.execute("UPDATE leases SET expires = ? WHERE slot = ?",
                            (self.clock() + LEASE_SECONDS, slot))

    def end(self, slot, token, *, recover=False):
        with self.transaction():
            row = self.check(slot, token, allow_expired=recover)
            if recover:
                if process_exists(row["owner"]):
                    raise SlotError(f"Owner PID {row['owner']} is still running.")
                if self.worker_active(row):
                    raise SlotError("The build or QA app is still running.")
            elif self.worker_active(row):
                raise SlotError("Slot is busy. Wait for the build to finish or quit the QA app.")
            self.db.execute("DELETE FROM leases WHERE slot = ?", (slot,))
        self.clean(slot, row["token"])

    def clean(self, slot, token):
        # Unique token directories can't belong to the next owner, even after the slot is free.
        for folder in (self.fixture(slot, token), self.work(slot, token)):
            if os.path.lexists(folder):
                try:
                    private_directory(folder)
                    if folder.parent.name == "fixtures":
                        validate_fixture(folder)
                    shutil.rmtree(folder)
                except (OSError, ValueError, SlotError) as error:
                    print(f"Slot freed. Inspect leftover files at {folder}: {error}", file=sys.stderr)

    def perform(self, slot, token, activity):
        def start_worker(command, env):
            # The worker waits for the DB commit before exec. A crash before commit sends EOF.
            gate = 'IFS= read -r start && [ "$start" = start ] && exec "$@"'
            return subprocess.Popen(
                ["/bin/sh", "-c", gate, "qa-slot-worker", *command],
                stdin=subprocess.PIPE, start_new_session=True, env=env, cwd=CHECKOUT,
            )

        worker = None
        started = False
        try:
            with self.transaction():
                row = self.check(slot, token)
                if row["activity"]:
                    raise SlotError(f"Slot {slot} already has an active {row['activity']}.")
                if not process_exists(row["owner"]):
                    raise SlotError("The lease owner exited. Recover the slot and acquire it again.")
                if row["checkout"] != str(CHECKOUT):
                    raise SlotError(f"Use the checkout that acquired the slot: {row['checkout']}")
                if activity == "run":
                    if not row["built"]:
                        raise SlotError("Build this lease before running the QA app.")
                    if self.db.execute("SELECT 1 FROM leases WHERE activity = 'run'").fetchone():
                        raise SlotError("The UI lease is busy. Quit the active QA app or run headless.")

                fixture = self.fixture(slot, token)
                # The recursive check below runs before the worker gets permission to exec.
                private_directory(fixture)
                app = self.bundle(slot)
                if activity == "build":
                    work = private_directory(self.work(slot, token), create=True)
                    output = private_directory(work / "output", create=True)
                    staged = output / app.name
                    command = [str(CHECKOUT / "scripts/package-app.sh"), "--qa", slot, str(output)]
                    env = None
                else:
                    validate_bundle(app, slot)
                    command = [str(app / "Contents" / "MacOS" / "LecternApp")]
                    env = {
                        "HOME": str(USER_HOME), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                        "LECTERN_QA_FIXTURE_ROOT": str(fixture),
                    }
                worker = start_worker(command, env)
                self.db.execute("""
                    UPDATE leases SET activity = ?, controller = ?, worker = ?,
                        built = CASE WHEN ? = 'build' THEN 0 ELSE built END WHERE slot = ?
                """, (activity, os.getpid(), worker.pid, activity, slot))

            try:
                validate_fixture(fixture)
                if activity == "build" and os.path.lexists(staged):
                    shutil.rmtree(private_directory(staged))
                if activity == "run":
                    verify_bundle_signature(app, slot)
                with self.transaction():
                    self.check(slot, token)
                    worker.stdin.write(b"start\n")
                    worker.stdin.flush()
                    started = True
                if activity == "run":
                    print(f"UI lease {slot}: {app} (PID {worker.pid}). Quit Lectern QA to return it.", flush=True)
            finally:
                worker.stdin.close()
            result = worker.wait()
            if result != 0:
                raise SlotError(f"{activity} exited with status {result}.")
            if activity == "build":
                validate_fixture(fixture)
                self.publish(slot, token, worker.pid, staged)
                print(f"Published {app}")
        finally:
            if worker is not None:
                if not worker.stdin.closed:
                    worker.stdin.close()
                if not started:
                    worker.wait()
                if worker.poll() is not None and not process_exists(worker.pid, group=True):
                    with self.transaction():
                        self.db.execute("""
                            UPDATE leases SET activity = NULL, controller = NULL, worker = NULL
                            WHERE slot = ? AND token = ? AND controller = ? AND worker = ?
                        """, (slot, token, os.getpid(), worker.pid))

    def publish(self, slot, token, worker, staged):
        with self.transaction():
            row = self.check(slot, token)
            if (row["activity"] != "build" or row["controller"] != os.getpid()
                    or row["worker"] != worker or process_exists(worker, group=True)):
                raise SlotError("Only a finished build may publish to its leased slot.")
            expected = self.work(slot, token) / "output" / self.bundle(slot).name
            if staged != expected:
                raise SlotError("Unexpected staged bundle path.")
            validate_bundle(staged, slot)
            self.check(slot, token)
            swap_bundle(staged, self.bundle(slot))
            self.db.execute("UPDATE leases SET built = 1 WHERE slot = ?", (slot,))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("status", help="show both slots and the global UI lease")
    acquire = commands.add_parser("acquire", help="reserve a free slot and create a disposable fixture")
    acquire.add_argument("--slot", choices=SLOTS, help="reserve this specific QA identity")
    acquire.add_argument("--owner-pid", type=int, default=os.getppid())
    acquire.add_argument("--wait", type=float, default=0, metavar="SECONDS")
    for command in ("build", "run", "release", "renew"):
        subparser = commands.add_parser(command)
        subparser.add_argument("slot", choices=SLOTS)
        subparser.add_argument("token")
    recover = commands.add_parser("recover", help="release a confirmed abandoned slot")
    recover.add_argument("slot", choices=SLOTS)
    recover.add_argument("--confirm-idle", action="store_true", required=True)

    args = parser.parse_args()
    if args.command == "acquire":
        if not 0 <= args.wait <= 600:
            parser.error("--wait must be between 0 and 600 seconds")
        if args.owner_pid == os.getpid():
            parser.error("Use a persistent shell or another live process as the owner.")
    os.umask(0o077)
    registry = Registry(REGISTRY)
    if args.command == "status":
        registry.status()
    elif args.command == "acquire":
        deadline = time.monotonic() + args.wait
        while True:
            lease = registry.acquire(args.owner_pid, args.slot)
            if lease:
                slot, token = lease
                print(f"slot={slot}\ntoken={token}\nfixture={registry.fixture(slot, token)}")
                return
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                reason = f"QA slot {args.slot} is reserved." if args.slot else "Both QA slots are reserved."
                raise SlotError(f"{reason} Try --wait or continue headless.")
            time.sleep(min(0.25, remaining))
    elif args.command in ("build", "run"):
        registry.perform(args.slot, args.token, args.command)
    elif args.command == "renew":
        registry.renew(args.slot, args.token)
        print(f"Renewed slot {args.slot} for 30 minutes.")
    else:
        registry.end(args.slot, getattr(args, "token", None), recover=args.command == "recover")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, sqlite3.Error, subprocess.SubprocessError, SlotError) as error:
        sys.exit(f"Lectern QA: {error}")
    except KeyboardInterrupt:
        sys.exit("Lectern QA: interrupted. Check status and let the worker finish or quit the QA app.")
