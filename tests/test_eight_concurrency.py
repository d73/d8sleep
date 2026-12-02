import hashlib
import json
import tempfile
import threading
import unittest
from concurrent.futures import Future, ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

from src.eight import APP, AUTH, CLIENT, ApiError, EightClient
from src.fsutil import atomic_write_json


WAIT = 5
ORIGINAL = {'id': 'session', 'ts': '2026-01-01T00:00:00Z', 'duration': 60}
CORRECTED = dict(ORIGINAL, ts='2026-01-01T01:00:00Z', duration=120)


def wait(event):
    if not event.wait(WAIT):
        raise AssertionError('Timed out waiting for the other client thread')


def watch_join(event):
    class NotifyingFuture(Future):
        def result(self, timeout=None):
            event.set()
            return super().result(timeout)

    return patch('src.eight.Future', NotifyingFuture)


class FakeUpstream:
    def __init__(self):
        self.calls = []
        self.device = 'original'
        self.before = lambda method, url, payload, token: None

    def __call__(self, method, url, payload, token):
        self.calls.append((method, url, payload, token))
        response = self.before(method, url, payload, token)
        if response is not None:
            return response
        if url == AUTH:
            return {'access_token': 'test-token', 'expires_in': 3600}
        if url == CLIENT + '/users/me':
            return {'user': {'devices': [self.device]}}
        if '/devices/' in url:
            name = url.split('/devices/', 1)[1].split('?', 1)[0]
            return {'result': {'leftUserId': f'{name}-left', 'rightUserId': f'{name}-right', 'modelString': name}}
        if url.endswith('/intervals'):
            return {'intervals': [ORIGINAL.copy()]}
        if url.endswith('/temperature'):
            return {'currentLevel': -10, 'currentState': {'type': 'smart'}}
        return {}

    def count(self, url):
        return sum(call[1] == url for call in self.calls)


class ClientConcurrencyTests(unittest.TestCase):
    def setUp(self):
        self.fake = FakeUpstream()
        self.client = EightClient('fixture', 'fixture', self.fake)

    def test_expired_token_has_one_refresh_for_overlapping_requests(self):
        self.client.authenticate()
        self.client.expires = 0
        entered, joined, release = threading.Event(), threading.Event(), threading.Event()

        def refresh(method, url, payload, token):
            if url == AUTH:
                entered.set()
                wait(release)
                return {'access_token': 'new-token', 'expires_in': 3600}
            return {'token': token}

        self.fake.before = refresh
        with ThreadPoolExecutor(max_workers=2) as pool, watch_join(joined):
            first = pool.submit(self.client.call, 'GET', CLIENT + '/first')
            try:
                wait(entered)
                second = pool.submit(self.client.call, 'GET', CLIENT + '/second')
                wait(joined)
                self.assertEqual(self.fake.count(AUTH), 2)
            finally:
                release.set()
            for pending in (first, second):
                self.assertEqual(pending.result(WAIT), {'token': 'new-token'})

    def test_failed_token_refresh_is_shared_and_can_be_retried(self):
        entered, joined, release = threading.Event(), threading.Event(), threading.Event()

        def fail(method, url, payload, token):
            if url == AUTH:
                entered.set()
                wait(release)
                return {'access_token': 'partial'}

        self.fake.before = fail
        with ThreadPoolExecutor(max_workers=2) as pool, watch_join(joined):
            first = pool.submit(self.client.call, 'GET', CLIENT + '/first')
            try:
                wait(entered)
                second = pool.submit(self.client.call, 'GET', CLIENT + '/second')
                wait(joined)
            finally:
                release.set()
            for pending in (first, second):
                with self.assertRaisesRegex(ApiError, 'Unexpected authentication'):
                    pending.result(WAIT)
        self.assertEqual(self.fake.count(AUTH), 1)
        self.assertIsNone(self.client.token)
        self.fake.before = lambda *_: None
        self.client.call('GET', CLIENT + '/third')
        self.assertEqual(self.fake.count(AUTH), 2)
        self.assertEqual(self.client.token, 'test-token')

    def test_discovery_shares_one_fetch_and_publishes_only_complete_state(self):
        entered, joined, release = threading.Event(), threading.Event(), threading.Event()

        def delay_device(method, url, payload, token):
            if '/devices/' in url:
                entered.set()
                wait(release)

        self.fake.before = delay_device
        with ThreadPoolExecutor(max_workers=2) as pool, watch_join(joined):
            first = pool.submit(self.client.discover)
            try:
                wait(entered)
                second = pool.submit(self.client.status_snapshot)
                wait(joined)
                self.assertEqual((self.client.device_id, self.client.pod_name, self.client.sides), (None, 'Pod', {}))
            finally:
                release.set()
            self.assertEqual(first.result(WAIT), {'left': 'original-left', 'right': 'original-right'})
            self.assertEqual(second.result(WAIT)[1], 'original')
        self.assertEqual(self.fake.count(CLIENT + '/users/me'), 1)

        self.fake.device = 'unassigned'
        self.fake.before = lambda method, url, *_: {'result': {}} if '/devices/' in url else None
        with self.assertRaisesRegex(ApiError, 'No assigned bed sides'):
            self.client.discover()
        self.assertEqual((self.client.device_id, self.client.pod_name), ('original', 'original'))
        copy = self.client.sides
        copy.clear()
        self.assertEqual(self.client.sides['right'], 'original-right')
        self.fake.before = lambda *_: None
        self.assertEqual(self.client.discover()['right'], 'unassigned-right')

    def test_slow_read_uses_one_snapshot_while_rediscovery_and_write_finish(self):
        self.client.discover()
        entered, release = threading.Event(), threading.Event()

        def delay_read(method, url, payload, token):
            if method == 'GET' and url.endswith('/original-left/temperature'):
                entered.set()
                wait(release)

        self.fake.before = delay_read
        with ThreadPoolExecutor(max_workers=2) as pool:
            reading = pool.submit(self.client.status_snapshot)
            try:
                wait(entered)
                self.fake.device = 'updated'
                self.assertEqual(pool.submit(self.client.discover).result(WAIT)['right'], 'updated-right')
                pool.submit(self.client.set_level, 'right', 30).result(WAIT)
                self.assertEqual(self.fake.calls[-1][1], APP + '/users/updated-right/temperature')
            finally:
                release.set()
            readings, pod_name = reading.result(WAIT)
        self.assertEqual(pod_name, 'original')
        self.assertEqual([row['side'] for row in readings], ['left', 'right'])
        self.assertEqual(self.fake.calls[-1][1], APP + '/users/original-right/temperature')

    def test_stale_read_failures_reuse_the_discovery_that_already_replaced_the_snapshot(self):
        self.client.discover()
        first, second, release_first, release_second = (threading.Event() for _ in range(4))
        order = iter(((first, release_first), (second, release_second)))

        def fail_old_side(method, url, payload, token):
            if url.endswith('/original-left/temperature'):
                entered, release = next(order)
                entered.set()
                wait(release)
                raise ApiError('old side')

        self.fake.before = fail_old_side
        with ThreadPoolExecutor(max_workers=2) as pool:
            first_read = pool.submit(self.client.status_snapshot)
            try:
                wait(first)
                second_read = pool.submit(self.client.status_snapshot)
                wait(second)
                self.fake.device = 'updated'
                release_first.set()
                self.assertEqual(first_read.result(WAIT)[1], 'updated')
            finally:
                release_first.set()
                release_second.set()
            self.assertEqual(second_read.result(WAIT)[1], 'updated')
        self.assertEqual(self.fake.count(CLIENT + '/users/me'), 2)

    def test_overlapping_commands_run_in_order_and_failed_write_is_not_retried(self):
        self.client.discover()
        entered, second_entered, release = threading.Event(), threading.Event(), threading.Event()
        ready_to_write = threading.Event()

        def control(method, url, payload, token):
            if method != 'PUT':
                return None
            if 'currentLevel' in payload:
                entered.set()
                wait(release)
                raise ApiError('write failed')
            second_entered.set()

        def power():
            ready_to_write.set()
            return self.client.set_power('right', False)

        self.fake.before = control
        with ThreadPoolExecutor(max_workers=2) as pool:
            first = pool.submit(self.client.set_level, 'left', 30)
            try:
                wait(entered)
                second = pool.submit(power)
                wait(ready_to_write)
                self.assertFalse(second_entered.wait(0.1))
            finally:
                release.set()
            with self.assertRaisesRegex(ApiError, 'write failed'):
                first.result(WAIT)
            second.result(WAIT)
        self.assertEqual([call[2] for call in self.fake.calls if call[0] == 'PUT'],
                         [{'currentLevel': 30}, {'currentState': {'type': 'off'}}])


class ArchiveConcurrencyTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)
        self.fake = FakeUpstream()
        self.client = EightClient('fixture', 'fixture', self.fake, self.directory)

    def record(self):
        files = list(self.directory.glob('*.json'))
        self.assertEqual(len(files), 1)
        return files[0], json.loads(files[0].read_text(encoding='utf-8'))

    def test_unchanged_has_no_archive_file_operations_and_can_gain_a_score(self):
        self.client.session_biometrics('left')
        path, record = self.record()
        self.assertIsNone(record['score'])
        with (
            patch.object(Path, 'mkdir') as mkdir, patch.object(Path, 'iterdir') as index,
            patch.object(Path, 'read_text') as read, patch.object(Path, 'exists') as exists,
            patch.object(Path, 'glob') as glob, patch('src.eight.atomic_write_json') as write,
        ):
            self.client.session_biometrics('left')
            for operation in (mkdir, index, read, exists, glob, write):
                operation.assert_not_called()
        self.fake.before = lambda method, url, *_: (
            {'days': [{'mainSessionId': 'session', 'score': 88}]} if '/trends?' in url else None
        )
        live = self.client.session_biometrics('left')
        self.assertEqual(live['score'], 88)
        self.assertEqual(self.record()[0], path)
        self.assertEqual(self.record()[1]['score'], 88)

        self.fake.before = lambda method, url, *_: (
            {'intervals': [CORRECTED.copy()]} if url.endswith('/intervals') else None
        )
        reopened = EightClient('fixture', 'fixture', self.fake, self.directory)
        reopened.session_biometrics('left')
        corrected_path, corrected = self.record()
        self.assertEqual(corrected_path, path)
        self.assertEqual(corrected['interval'], CORRECTED)
        self.assertEqual(corrected['score'], 88)

    def test_failed_archive_write_does_not_advance_persisted_identity(self):
        with patch('src.eight.atomic_write_json', side_effect=PermissionError('fixture failure')) as write:
            with self.assertLogs(level='WARNING'):
                self.assertEqual(self.client.session_biometrics('left')['start'], ORIGINAL['ts'])
            write.assert_called_once()
        self.assertEqual(list(self.directory.glob('*.json')), [])
        self.client.session_biometrics('left')
        self.assertEqual(self.record()[1]['interval'], ORIGINAL)

        self.fake.before = lambda method, url, *_: (
            {'intervals': [CORRECTED.copy()]} if url.endswith('/intervals') else None
        )
        with patch('src.eight.atomic_write_json', side_effect=PermissionError('fixture failure')) as write:
            with self.assertLogs(level='WARNING'):
                self.client.session_biometrics('left')
            write.assert_called_once()
        self.assertEqual(self.record()[1]['interval'], ORIGINAL)
        self.client.session_biometrics('left')
        self.assertEqual(self.record()[1]['interval'], CORRECTED)

    def test_overlapping_identical_responses_write_once(self):
        barrier = threading.Barrier(2, timeout=WAIT)

        def trends(method, url, payload, token):
            if '/trends?' in url:
                barrier.wait()

        self.fake.before = trends
        with patch('src.eight.atomic_write_json', wraps=atomic_write_json) as write, ThreadPoolExecutor(max_workers=2) as pool:
            requests = [pool.submit(self.client.session_biometrics, 'left') for _ in range(2)]
            for request in requests:
                self.assertEqual(request.result(WAIT)['start'], ORIGINAL['ts'])
            write.assert_called_once()
        self.assertEqual(self.record()[1]['interval'], ORIGINAL)

    def test_late_older_response_cannot_overwrite_a_correction(self):
        entered, release = threading.Event(), threading.Event()

        def intervals_and_scores(method, url, payload, token):
            if url.endswith('/intervals') and entered.is_set():
                return {'intervals': [CORRECTED.copy()]}
            if '/trends?' in url and not entered.is_set():
                entered.set()
                wait(release)
                return {'days': [{'mainSessionId': 'session', 'score': 88}]}

        self.fake.before = intervals_and_scores
        with ThreadPoolExecutor(max_workers=2) as pool:
            slow = pool.submit(self.client.session_biometrics, 'left')
            try:
                wait(entered)
                newer = pool.submit(self.client.session_biometrics, 'left').result(WAIT)
                self.assertEqual(newer['start'], CORRECTED['ts'])
            finally:
                release.set()
            self.assertEqual(slow.result(WAIT)['score'], 88)
        self.assertEqual(self.record()[1]['interval'], CORRECTED)
        self.assertIsNone(self.record()[1]['score'])

    def test_older_request_can_fill_a_missing_score_for_identical_content(self):
        entered, release = threading.Event(), threading.Event()

        def trends(method, url, payload, token):
            if '/trends?' in url and not entered.is_set():
                entered.set()
                wait(release)
                return {'days': [{'mainSessionId': 'session', 'score': 88}]}

        self.fake.before = trends
        with ThreadPoolExecutor(max_workers=2) as pool:
            slow = pool.submit(self.client.session_biometrics, 'left')
            try:
                wait(entered)
                self.assertIsNone(pool.submit(self.client.session_biometrics, 'left').result(WAIT)['score'])
            finally:
                release.set()
            self.assertEqual(slow.result(WAIT)['score'], 88)
        self.assertEqual(self.record()[1]['score'], 88)

    def test_archive_uses_the_user_from_the_same_snapshot_as_the_interval_request(self):
        self.client.discover()
        entered, release = threading.Event(), threading.Event()

        def delay_intervals(method, url, payload, token):
            if url.endswith('/original-left/intervals'):
                entered.set()
                wait(release)

        self.fake.before = delay_intervals
        with ThreadPoolExecutor(max_workers=2) as pool:
            reading = pool.submit(self.client.session_biometrics, 'left')
            try:
                wait(entered)
                self.fake.device = 'updated'
                self.assertEqual(pool.submit(self.client.discover).result(WAIT)['left'], 'updated-left')
            finally:
                release.set()
            reading.result(WAIT)
        path, record = self.record()
        digest = hashlib.sha256(json.dumps(['original-left', 'session']).encode()).hexdigest()
        self.assertTrue(path.name.endswith('-' + digest + '.json'))
        self.assertEqual(record['interval'], ORIGINAL)
