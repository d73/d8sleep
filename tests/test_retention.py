import ctypes
import io
import os
import tempfile
import time
import unittest
from contextlib import redirect_stdout
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

from src.eight import EightClient
from src import server
from src.retention import (
    LOG_MAX_AGE, LOG_ZIP_MAX_AGE, SESSION_SWEEP_INTERVAL, ServerLog, archive_old_sessions, expire_log_zips,
)


NOW = datetime(2026, 4, 1, tzinfo=timezone.utc)


class RetentionTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.sessions = self.root / 'data' / 'sessions'
        self.sessions.mkdir(parents=True)
        self.archives = self.sessions.parent / 'archive'
        self.logs = self.root / 'data' / 'logs'
        self.logs.mkdir()
        self.stdout = self.logs / 'd8sleep-server.log'
        self.stderr = self.logs / 'd8sleep-server-error.log'

    def save(self, stamp, digest='a', body=b'{"score": 84}'):
        path = self.sessions / f'left-{stamp}-{digest * 64}.json'
        path.write_bytes(body)
        return path

    def test_size_rotates_and_failed_zip_keeps_the_raw_log_for_retry(self):
        log = ServerLog(self.stdout)
        with patch('src.retention.LOG_MAX_BYTES', 64):
            log.write('a' * 64)
        self.assertFalse(self.stdout.exists())
        with patch('src.retention.os.replace', side_effect=PermissionError):
            log.maintain(time.time())
        self.assertEqual([path.suffix for path in self.logs.iterdir()], ['.pending'])
        log.write('after failure')
        log.maintain(time.time())
        archive_path, = self.logs.glob('*.zip')
        with ZipFile(archive_path) as archive:
            self.assertTrue(archive.read(self.stdout.name).endswith(b'a' * 64))
        self.assertTrue(self.stdout.read_bytes().endswith(b'after failure'))

    def test_age_tracks_first_output_even_after_later_writes_and_restart(self):
        now = time.time()
        with patch('src.retention.time.time', return_value=now - LOG_MAX_AGE):
            ServerLog(self.stdout).write('oldest')
        with patch('src.retention.time.time', return_value=now - 1):
            ServerLog(self.stdout).write('latest')
        ServerLog(self.stdout).maintain(now)
        archive_path, = self.logs.glob('*.zip')
        with ZipFile(archive_path) as archive:
            self.assertTrue(archive.read(self.stdout.name).endswith(b'oldestlatest'))

    def test_legacy_logs_append_and_streams_keep_separate_archives(self):
        self.stdout.write_bytes(b'stdout before update\n')
        self.stderr.write_bytes(b'stderr before update\n')
        out, err = ServerLog(self.stdout), ServerLog(self.stderr)
        out.write('stdout after update')
        err.write('stderr after update')
        with patch('src.retention.LOG_MAX_BYTES', 1):
            out.maintain(time.time())
            err.maintain(time.time())
        actual = {}
        for path in self.logs.glob('*.zip'):
            with ZipFile(path) as archive:
                name, = archive.namelist()
                actual[name] = archive.read(name)
        self.assertEqual(actual, {
            self.stdout.name: b'stdout before update\nstdout after update',
            self.stderr.name: b'stderr before update\nstderr after update',
        })

    def test_expiry_only_removes_expired_managed_log_zips(self):
        log = ServerLog(self.stdout)
        with patch('src.retention.LOG_MAX_BYTES', 1):
            log.write('expired')
            log.maintain(time.time())
            stale, = self.logs.glob('*.zip')
            log.write('fresh')
            log.maintain(time.time())
        other = self.logs / 'other.zip'
        other.touch()
        now = time.time()
        old = now - LOG_ZIP_MAX_AGE - 1
        for path in (stale, other):
            os.utime(path, (old, old))
        expire_log_zips(self.logs, now)
        self.assertFalse(stale.exists())
        self.assertTrue(other.exists())
        self.assertEqual(len(list(self.logs.glob('d8sleep-server-*.zip'))), 1)

    def test_pending_log_can_finish_against_migrated_archive_with_legacy_member_name(self):
        name = f'd8sleep-server-20261130T114459081642Z-{"a" * 32}'
        archive = self.logs / (name + '.zip')
        pending = self.logs / (name + '.pending')
        pending.write_bytes(b'legacy log')
        with ZipFile(archive, 'w') as saved:
            saved.writestr('.d8sleep-server.log', b'legacy log')
        ServerLog(self.stdout).maintain(time.time())
        self.assertFalse(pending.exists())
        with ZipFile(archive) as saved:
            self.assertEqual(saved.read('.d8sleep-server.log'), b'legacy log')

    @unittest.skipUnless(os.name == 'nt', 'Windows sharing rules')
    def test_locked_windows_log_preserves_output_and_rotates_after_release(self):
        from ctypes import wintypes

        kernel = ctypes.WinDLL('kernel32', use_last_error=True)
        create = kernel.CreateFileW
        create.argtypes = (wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, wintypes.LPVOID,
                           wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE)
        create.restype = wintypes.HANDLE
        kernel.CloseHandle.argtypes = (wintypes.HANDLE,)
        for sharing in (3, 0):
            with self.subTest(sharing=sharing):
                self.stdout.write_bytes(b'original\n')
                handle = create(str(self.stdout), 0x80000000, sharing, None, 3, 0, None)
                self.assertNotEqual(handle, ctypes.c_void_p(-1).value)
                try:
                    log = ServerLog(self.stdout)
                    with patch('src.retention.LOG_MAX_BYTES', 1):
                        log.write(f'held open {sharing}')
                    self.assertTrue(self.stdout.exists())
                finally:
                    kernel.CloseHandle(handle)
                with patch('src.retention.LOG_MAX_BYTES', 1):
                    log.maintain(time.time())
                self.assertFalse(self.stdout.exists())
        contents = []
        for path in self.logs.glob('*.zip'):
            with ZipFile(path) as archive:
                contents.append(archive.read(self.stdout.name))
        self.assertCountEqual(contents, [b'original\nheld open 3', b'original\n', b'held open 0'])

    def test_sessions_zip_by_utc_year_keep_cutoff_and_preserve_prior_contents(self):
        older = self.save('2024-12-31T235959Z')
        old = self.save('2025-12-31T235959Z')
        boundary = self.save('2026-01-01T000000Z')
        other = self.sessions / 'unrecognized.json'
        other.touch()
        archive_old_sessions(self.sessions, NOW)
        self.assertFalse(older.exists())
        self.assertFalse(old.exists())
        self.assertTrue(boundary.exists())
        self.assertTrue(other.exists())
        year = self.archives / 'sessions-2025.zip'
        new = self.save('2025-12-30T000000Z', digest='b')
        archive_old_sessions(self.sessions, NOW)
        self.assertFalse(new.exists())
        with ZipFile(year) as archive:
            self.assertCountEqual(archive.namelist(), [old.name, new.name])
            self.assertEqual(archive.read(old.name), b'{"score": 84}')
        snapshot = {path.name: (path.read_bytes(), path.stat().st_mtime_ns) for path in self.archives.iterdir()}
        self.assertEqual(set(snapshot), {'sessions-2024.zip', 'sessions-2025.zip'})
        archive_old_sessions(self.sessions, NOW)
        self.assertEqual(snapshot, {
            path.name: (path.read_bytes(), path.stat().st_mtime_ns) for path in self.archives.iterdir()
        })

    def test_session_hash_failure_leaves_existing_zip_and_all_originals(self):
        existing = self.save('2025-10-01T000000Z')
        archive_old_sessions(self.sessions, NOW)
        year = self.archives / 'sessions-2025.zip'
        before = year.read_bytes()
        originals = [self.save('2025-10-02T000000Z'), self.save('2025-10-03T000000Z')]
        read = ZipFile.read

        def bad_hash(archive, name, *args):
            data = read(archive, name, *args)
            return b'wrong content' if str(archive.filename).endswith('.tmp') else data

        with patch.object(ZipFile, 'read', bad_hash), self.assertLogs(level='WARNING'):
            archive_old_sessions(self.sessions, NOW)
        self.assertEqual(year.read_bytes(), before)
        self.assertEqual([path.read_bytes() for path in originals], [b'{"score": 84}'] * 2)
        self.assertEqual(list(self.archives.iterdir()), [year])
        with ZipFile(year) as archive:
            self.assertEqual(archive.namelist(), [existing.name])

    def test_retry_removes_only_identical_copies_after_zip_was_published(self):
        same = self.save('2025-01-01T000000Z')
        different = self.save('2025-01-02T000000Z')
        archive_old_sessions(self.sessions, NOW)
        same.write_bytes(b'{"score": 84}')
        different.write_bytes(b'{"score": 99}')
        with self.assertLogs(level='WARNING'):
            archive_old_sessions(self.sessions, NOW)
        self.assertFalse(same.exists())
        self.assertEqual(different.read_bytes(), b'{"score": 99}')
        with ZipFile(self.archives / 'sessions-2025.zip') as archive:
            self.assertEqual(archive.read(different.name), b'{"score": 84}')

    def test_archived_interval_does_not_get_recreated_or_overwritten(self):
        interval = {'id': 'sample', 'ts': '2025-01-01T00:00:00Z'}
        client = EightClient('fixture', 'fixture', archive_dir=self.sessions)
        client._archive_sessions('left', 'fixture', [interval], {'sample': 84}, 1)
        original, = self.sessions.iterdir()
        client.maintain_archive()
        year = self.archives / 'sessions-2025.zip'
        snapshot = year.read_bytes()
        for current in (client, EightClient('fixture', 'fixture', archive_dir=self.sessions)):
            with patch.object(ZipFile, 'read', side_effect=AssertionError('Index must read names only')):
                current._archive_sessions('left', 'fixture', [{**interval, 'ts': '2025-01-02T00:00:00Z'}],
                                          {'sample': 99}, 2)
        self.assertEqual(list(self.sessions.iterdir()), [])
        self.assertEqual(year.read_bytes(), snapshot)
        with ZipFile(year) as archive:
            self.assertIn(b'"score": 84', archive.read(original.name))

    def test_server_schedules_sweep_on_startup_and_at_most_once_per_day(self):
        with (
            patch.dict(os.environ, {}, clear=True),
            patch.object(server, 'migrate_server_layout', return_value=[]),
            patch.object(server, 'load_credentials', return_value={}),
            patch.object(server, 'client', None),
            patch.object(server, 'IdleServer') as httpd,
            patch.object(server, 'archive_old_sessions') as sweep,
            redirect_stdout(io.StringIO()),
        ):
            server.main()
            maintain = httpd.call_args.kwargs['maintenance']
            maintain(0)
            maintain(SESSION_SWEEP_INTERVAL - 1)
            self.assertEqual(sweep.call_count, 1)
            maintain(SESSION_SWEEP_INTERVAL)
            maintain(SESSION_SWEEP_INTERVAL + 1)
            self.assertEqual(sweep.call_count, 2)
