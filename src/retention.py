import hashlib
import io
import logging
import os
import re
import tempfile
import time
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from threading import Lock
from uuid import uuid4
from zipfile import BadZipFile, ZIP_DEFLATED, ZipFile

from .config import LOG_ZIP_NAME

LOG_MAX_BYTES = 10 * 1024 * 1024
LOG_MAX_AGE = timedelta(days=7).total_seconds()
LOG_ZIP_MAX_AGE = timedelta(days=30).total_seconds()
SESSION_MAX_AGE = timedelta(days=90)
SESSION_SWEEP_INTERVAL = timedelta(days=1).total_seconds()
MAINTENANCE_INTERVAL = 60

SESSION_NAME = re.compile(
    r'(left|right|solo)-(\d{4}-\d{2}-\d{2}T\d{6}Z)-([0-9a-f]{64})\.json'
)
SESSION_ZIP_NAME = re.compile(r'sessions-\d{4}\.zip')
LOG_START = b'# d8sleep log started at '
ZIP_ERRORS = (OSError, ValueError, BadZipFile, RuntimeError, NotImplementedError)


def publish_zip(destination, entries):
    """Verify every entry before publishing a complete replacement ZIP."""
    with tempfile.NamedTemporaryFile(dir=destination.parent, suffix='.tmp', delete=False) as target:
        temporary = target.name
    try:
        expected = {}
        with ZipFile(temporary, 'w', compression=ZIP_DEFLATED) as archive:
            for name, content in entries:
                if name in expected:
                    raise ValueError('Duplicate ZIP entry')
                expected[name] = hashlib.sha256(content).digest()
                archive.writestr(name, content)
        with ZipFile(temporary) as archive:
            names = archive.namelist()
            if len(names) != len(expected) or set(names) != expected.keys():
                raise BadZipFile('ZIP entry names or count differ')
            for name in names:
                if hashlib.sha256(archive.read(name)).digest() != expected[name]:
                    raise BadZipFile('ZIP entry hash differs')
        os.replace(temporary, destination)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def session_zips(directory):
    archive_dir = directory.parent / 'archive'
    for path in archive_dir.glob('sessions-*.zip'):
        if SESSION_ZIP_NAME.fullmatch(path.name):
            yield path


def archived_session_names(directory):
    for path in session_zips(directory):
        with ZipFile(path) as archive:
            yield from archive.namelist()


def store_year(destination, paths):
    removable = {}

    def entries():
        if destination.exists():
            with ZipFile(destination) as archive:
                for info in archive.infolist():
                    yield info.filename, archive.read(info)
        for path in new_paths:
            content = path.read_bytes()
            removable[path] = hashlib.sha256(content).digest()
            yield path.name, content

    existing = {}
    if destination.exists():
        with ZipFile(destination) as archive:
            entries_in_zip = archive.namelist()
            names = set(entries_in_zip)
            if len(names) != len(entries_in_zip):
                raise BadZipFile('Duplicate session ZIP entries')
            for path in paths:
                if path.name in names:
                    existing[path] = hashlib.sha256(archive.read(path.name)).digest()
    new_paths = [path for path in paths if path not in existing]
    if new_paths:
        publish_zip(destination, entries())
    removable.update(existing)
    for path, digest in removable.items():
        try:
            if hashlib.sha256(path.read_bytes()).digest() == digest:
                path.unlink()
            else:
                logging.warning('A sleep session differs from its archived copy and was kept.')
        except OSError:
            logging.warning('Could not remove a verified sleep session copy; it will be retried.')
    return [path.name for path in removable]


def archive_old_sessions(directory, now=None):
    """Archive by UTC interval start, leaving conflicting or unverified files intact."""
    now = datetime.now(timezone.utc) if now is None else now
    groups = defaultdict(list)
    archived = []
    try:
        for path in directory.iterdir():
            match = SESSION_NAME.fullmatch(path.name)
            if not match or not path.is_file():
                continue
            try:
                start = datetime.strptime(match[2], '%Y-%m-%dT%H%M%SZ').replace(tzinfo=timezone.utc)
            except ValueError:
                continue
            if start < now - SESSION_MAX_AGE:
                groups[start.year].append(path)
    except FileNotFoundError:
        return archived
    except OSError:
        logging.warning('Could not scan for old sleep sessions; originals were kept.')
        return archived
    for year, paths in groups.items():
        destination = directory.parent / 'archive' / f'sessions-{year:04}.zip'
        try:
            destination.parent.mkdir(parents=True, exist_ok=True)
            archived.extend(store_year(destination, paths))
        except ZIP_ERRORS:
            logging.warning('Could not archive sleep sessions for %s; originals were kept.', year)
    return archived


class ServerLog(io.TextIOBase):
    """Append output; release our Windows file handle before attempting rotation."""

    def __init__(self, path, fallback=None):
        self.path = path
        self.directory = path.parent
        self.fallback = fallback
        self.lock = Lock()
        self.start = None

    @property
    def encoding(self):
        return 'utf-8'

    def writable(self):
        return True

    def _archive_path(self, now):
        stamp = datetime.fromtimestamp(now, timezone.utc).strftime('%Y%m%dT%H%M%S%fZ')
        return self.directory / f'{self.path.stem.lstrip(".")}-{stamp}-{uuid4().hex}.pending'

    def _oldest(self, stat):
        if self.start is None:
            with self.path.open('rb') as log:
                header = log.readline(96)
            if header.startswith(LOG_START):
                try:
                    self.start = float(header[len(LOG_START):])
                    return self.start
                except ValueError:
                    pass
            # Logs created by the previous launcher have no header.
            created = getattr(stat, 'st_birthtime', stat.st_ctime if os.name == 'nt' else stat.st_mtime)
            self.start = min(stat.st_mtime, created)
        return self.start

    def _rotate(self, now):
        try:
            stat = self.path.stat()
            if not stat.st_size:
                return
            if stat.st_size < LOG_MAX_BYTES and now - self._oldest(stat) < LOG_MAX_AGE:
                return
            self.directory.mkdir(exist_ok=True)
            self.path.rename(self._archive_path(now))
            self.start = None
        except OSError:
            # A reader may deny delete sharing. Keep appending and retry later.
            pass

    def _append(self, content, now):
        try:
            with self.path.open('ab') as log:
                if log.tell() == 0:
                    log.write(LOG_START + f'{now}\n'.encode('ascii'))
                    self.start = now
                log.write(content)
        except PermissionError:
            # An exclusive reader may also deny append. Save this output separately.
            self.directory.mkdir(exist_ok=True)
            self._archive_path(now).write_bytes(content)

    def write(self, text):
        if not text:
            return 0
        with self.lock:
            now = time.time()
            self._rotate(now)
            try:
                self._append(text.encode(self.encoding, 'backslashreplace'), now)
            except OSError:
                if self.fallback is not None:
                    try:
                        self.fallback.write(text)
                    except OSError:
                        pass
                return len(text)
            self._rotate(now)
        return len(text)

    def maintain(self, now):
        try:
            with self.lock:
                self._rotate(now)
                pending_files = list(self.directory.glob(f'{self.path.stem.lstrip(".")}-[0-9]*.pending'))
        except OSError:
            return
        for pending in pending_files:
            destination = pending.with_suffix('.zip')
            if not LOG_ZIP_NAME.fullmatch(destination.name):
                continue
            try:
                content = pending.read_bytes()
                if destination.exists():
                    with ZipFile(destination) as archive:
                        name = self.path.name
                        if name not in archive.namelist():
                            name = f'.{name}'  # Archives from the root log layout.
                        if name not in archive.namelist() or archive.read(name) != content:
                            continue
                else:
                    publish_zip(destination, [(self.path.name, content)])
                pending.unlink()
            except ZIP_ERRORS:
                # The renamed raw file survives an interrupted or failed ZIP write.
                continue


def expire_log_zips(directory, now):
    try:
        candidates = list(directory.glob('d8sleep-server-*.zip'))
    except OSError:
        return
    for path in candidates:
        try:
            if not LOG_ZIP_NAME.fullmatch(path.name) or path.with_suffix('.pending').exists():
                continue
            if now - path.stat().st_mtime > LOG_ZIP_MAX_AGE:
                path.unlink()
        except OSError:
            continue
