import json
import tempfile
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path
from http.client import HTTPConnection
from unittest.mock import patch
from http.server import ThreadingHTTPServer
from src import server
from src.eight import EightClient, ApiError

class FakeTransport:
    def __init__(self): self.calls = []
    def __call__(self, method, url, payload, token):
        self.calls.append((method, url, payload, token))
        if '/tokens' in url: return {'access_token':'test-token','expires_in':3600}
        if url.endswith('/users/me'): return {'user':{'devices':['device']}}
        if '/devices/' in url: return {'result':{'leftUserId':'left-id','rightUserId':'right-id','modelString':'Pod 4'}}
        if method == 'GET' and '/temperature' in url: return {'currentState':{'type':'smart'},'currentLevel':-20,'currentDeviceLevel':-15}
        return {}

class ClientTests(unittest.TestCase):
    def setUp(self):
        self.fake = FakeTransport()
        self.client = EightClient('a', 'b', self.fake)
    def test_discovery_status_and_authenticated_requests(self):
        sides = self.client.status()
        self.assertEqual({s['side'] for s in sides}, {'left', 'right'})
        self.assertEqual(self.client.pod_name, 'Pod 4')
        self.assertEqual(sides[0]['target'], -20)
        self.assertEqual(sides[0]['current'], -15)
        self.assertTrue(all(call[3] == 'test-token' for call in self.fake.calls[1:]))
    def test_discovery_handles_away_side_user_id_keys(self):
        original = self.client.transport
        def away_device(method, url, payload, token):
            if '/devices/' in url:
                return {'result': {'leftUserId': 'left-id', 'rightUserId': 'right-id',
                                   'awaySides': {'leftUserId': 'left-id', 'rightUserId': 'right-id'}}}
            return original(method, url, payload, token)
        self.client.transport = away_device
        self.assertEqual(self.client.discover(), {'left': 'left-id', 'right': 'right-id'})

    def test_control_targets_selected_side_and_validates_input(self):
        self.client.discover()
        self.client.set_level('right', -33)
        self.assertTrue(self.fake.calls[-1][1].endswith('/users/right-id/temperature'))
        self.assertEqual(self.fake.calls[-1][2], {'currentLevel':-33})
        self.client.set_power('left', False)
        self.assertEqual(self.fake.calls[-1][2], {'currentState':{'type':'off'}})
        with self.assertRaises(ValueError): self.client.set_level('left', 101)
        with self.assertRaises(ValueError): self.client.set_level('left', True)
        with self.assertRaises(ApiError): self.client.set_level('other', 1)
    def test_status_caches_discovery_and_recovers_from_read_failure(self):
        self.client.status()
        self.client.status()
        self.assertEqual(sum(c[1].endswith('/users/me') for c in self.fake.calls), 1)
        original = self.client.transport
        failed = False
        def fail_once(method, url, payload, token):
            nonlocal failed
            if '/temperature' in url and not failed:
                failed = True
                raise ApiError('stale side')
            return original(method, url, payload, token)
        self.client.transport = fail_once
        self.assertEqual(len(self.client.status()), 2)
        self.assertEqual(sum(c[1].endswith('/users/me') for c in self.fake.calls), 2)

    def test_device_status_is_allowlisted_and_handles_missing_fields(self):
        original = self.client.transport
        def device_response(method, url, payload, token):
            if '/devices/' in url and '?' not in url:
                return {'result': {'online': True, 'hasWater': False, 'deviceId': 'private-id', 'wifiInfo': {'password': 'private'}}}
            return original(method, url, payload, token)
        self.client.transport = device_response
        result = self.client.device_status()
        self.assertTrue(result['online'])
        self.assertFalse(result['hasWater'])
        self.assertIsNone(result['priming'])
        self.assertNotIn('deviceId', result)
        self.assertNotIn('wifiInfo', result)

    def test_session_biometrics_selects_latest_and_allowlists_data(self):
        original = self.client.transport
        def transport(method, url, payload, token):
            if url.endswith('/intervals'):
                return {'intervals': [
                    {'ts': '2026-01-01T00:00:00Z', 'timeseries': {}},
                    {'ts': '2026-01-02T00:00:00Z', 'presenceEnd': '2026-01-02T02:00:00Z',
                     'incomplete': True, 'device': {'id': 'secret-device'}, 'id': 'secret-session',
                     'timeseries': {'heartRate': [['2026-01-02T01:20:00Z', 60], ['bad-date', 70], ['2026-01-02T01:10:00Z', True], ['2026-01-02T01:00:00Z', 55]],
                                    'hrv': [['bad-date', 1]], 'tempBedC': [['2026-01-02T01:00:00Z', 25.5]]}}
                ]}
            return original(method, url, payload, token)
        self.client.transport = transport
        result = self.client.session_biometrics('left')
        self.assertEqual(result['start'], '2026-01-02T00:00:00Z')
        self.assertEqual(result['metrics']['heartRate']['value'], 60)
        self.assertEqual(result['heart_rate_series'], [{'timestamp':'2026-01-02T01:00:00Z','value':55}, {'timestamp':'2026-01-02T01:20:00Z','value':60}])
        self.assertEqual(result['metrics']['tempBedC']['value'], 25.5)
        self.assertEqual(result['series']['tempBedC'], [{'timestamp': '2026-01-02T01:00:00Z', 'value': 25.5}])
        self.assertEqual(result['series']['heartRate'], result['heart_rate_series'])
        self.assertEqual(result['series']['hrv'], [])
        self.assertEqual(set(result['series']), {'heartRate', 'hrv', 'respiratoryRate', 'tempBedC', 'tempRoomC'})
        self.assertIsNone(result['metrics']['hrv'])
        self.assertIsNone(result['metrics']['tempRoomC'])
        self.assertNotIn('id', result)
        self.assertNotIn('device', result)
        with self.assertRaises(ValueError): self.client.session_biometrics('unknown')

    def test_respiratory_chart_uses_the_hourly_series_when_the_nightly_value_is_single(self):
        original = self.client.transport
        def transport(method, url, payload, token):
            if url.endswith('/intervals'):
                return {'intervals': [{'ts': '2026-01-02T00:00:00Z', 'timeseries': {
                    'respiratoryRate': [['2026-01-02T00:30:00Z', 15.5]],
                    'nemeanRespiratoryRate': [['2026-01-02T01:00:00Z', 16.0], ['2026-01-02T00:00:00Z', 15.0], ['bad', 1]]}}]}
            return original(method, url, payload, token)
        self.client.transport = transport
        result = self.client.session_biometrics('left')
        self.assertEqual(result['metrics']['respiratoryRate']['value'], 15.5)  # snapshot card unchanged
        self.assertEqual(result['series']['respiratoryRate'], [{'timestamp': '2026-01-02T00:00:00Z', 'value': 15.0}, {'timestamp': '2026-01-02T01:00:00Z', 'value': 16.0}])

    def test_sessions_list_newest_first_with_stages_score_and_clean_fields(self):
        original = self.client.transport
        def interval(ts, **extra):
            return {'ts': ts, 'timeseries': {}, **extra}
        def transport(method, url, payload, token):
            if url.endswith('/intervals'):
                return {'intervals': [
                    interval('2026-01-01T00:00:00Z', score=0),
                    interval('2026-01-03T00:00:00Z', score=88, duration=27000, sleepStart='2026-01-03T00:30:00Z', sleepEnd='2026-01-03T07:00:00Z',
                             id='secret', device={'id': 'secret-device'},
                             stages=[{'stage': 'awake', 'duration': 600}, {'stage': 'deep', 'duration': 3600}, {'stage': 'bogus', 'duration': 5}, {'stage': 'rem', 'duration': -1}, {'stage': 'light', 'duration': 'x'}],
                             stageSummary={'sleepDuration': 16200, 'totalDuration': 27000, 'deepDuration': 3600, 'unknown': 9}),
                    interval('2026-01-02T00:00:00Z', score=70),
                    {'ts': 'bad'},
                ]}
            return original(method, url, payload, token)
        self.client.transport = transport
        result = self.client.session_biometrics('left')
        self.assertEqual([x['start'] for x in result['sessions']], ['2026-01-03T00:00:00Z', '2026-01-02T00:00:00Z', '2026-01-01T00:00:00Z'])
        self.assertEqual(result['start'], '2026-01-03T00:00:00Z')  # top level mirrors the latest night
        latest = result['sessions'][0]
        self.assertEqual(latest['score'], 88)
        self.assertIsNone(result['sessions'][2]['score'])  # a score of 0 means not reported
        self.assertEqual(latest['stages'], [{'stage': 'awake', 'duration': 600}, {'stage': 'deep', 'duration': 3600}])
        self.assertEqual(latest['stage_summary']['sleepDuration'], 16200)
        self.assertNotIn('unknown', latest['stage_summary'])
        self.assertEqual(latest['sleep_start'], '2026-01-03T00:30:00Z')
        self.assertEqual(latest['duration'], 27000)
        self.assertNotIn('id', latest); self.assertNotIn('device', latest)

    def test_sleep_score_comes_from_trends_by_main_session_and_failure_is_harmless(self):
        original = self.client.transport
        urls = []
        def make(trends):
            def transport(method, url, payload, token):
                if url.endswith('/intervals'):
                    return {'intervals': [
                        {'id': '111', 'ts': '2026-01-02T00:00:00Z', 'score': 0, 'timezone': 'America/Los_Angeles', 'timeseries': {}},
                        {'id': '222', 'ts': '2026-01-01T00:00:00Z', 'score': 0, 'timezone': 'America/Los_Angeles', 'timeseries': {}},
                        {'id': '333', 'ts': '2025-12-31T00:00:00Z', 'score': 0, 'timeseries': {}}]}
                if '/trends' in url:
                    urls.append(url)
                    return trends()
                return original(method, url, payload, token)
            return transport
        self.client.transport = make(lambda: {'days': [
            {'day': '2026-01-02', 'score': 90, 'mainSessionId': '111', 'sessionIds': ['111', '999']},
            {'day': '2026-01-01', 'score': 0, 'mainSessionId': '222'},
            {'day': '2025-12-31', 'score': True, 'mainSessionId': '333'}, {'bad': 1}]})
        result = self.client.session_biometrics('left')
        self.assertEqual([x['score'] for x in result['sessions']], [90, None, None])  # 0 and non-numeric scores are not reported
        self.assertEqual(result['score'], 90)
        self.assertIn('tz=America/Los_Angeles', urls[0])
        self.assertIn('from=2025-12-30', urls[0]); self.assertIn('to=2026-01-03', urls[0])
        def broken():
            raise ApiError('trends down')
        self.client.transport = make(broken)
        result = self.client.session_biometrics('left')  # scores unavailable, sessions still load
        self.assertEqual([x['score'] for x in result['sessions']], [None, None, None])
        self.client.transport = make(lambda: {'days': 'not a list'})
        self.assertEqual(self.client.session_biometrics('left')['score'], None)

    def test_session_biometrics_empty_response(self):
        original = self.client.transport
        self.client.transport = lambda method,url,payload,token: {'intervals': []} if url.endswith('/intervals') else original(method,url,payload,token)
        self.assertIsNone(self.client.session_biometrics('left'))

    def test_session_archive_keeps_raw_data_separate_and_updates_without_duplicates(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.client.archive_dir = Path(tmp)
            original = self.client.transport
            intervals = [{'id': f'session-{i}', 'ts': f'2026-01-{i + 1:02}T00:00:00Z',
                          'timeseries': {'unrecognizedFutureMetric': [[1, 2]]}, 'extra': {'value': i}}
                         for i in range(16)]
            def transport(method, url, payload, token):
                if url.endswith('/intervals'):
                    return {'intervals': intervals}
                if '/trends?' in url:
                    return {'days': [{'mainSessionId': 'session-15', 'score': 90}]}
                return original(method, url, payload, token)
            self.client.transport = transport
            response = self.client.session_biometrics('left')
            files = list(Path(tmp).glob('*.json'))
            self.assertEqual(len(files), 16)  # even sessions beyond the 14 shown by the UI
            self.assertTrue(any(p.name.startswith('left-2026-01-16T000000Z-') for p in files))
            self.assertEqual(len(response['sessions']), 14)
            saved = [json.loads(p.read_text(encoding='utf-8')) for p in files]
            newest = next(x for x in saved if x['interval']['id'] == 'session-15')
            self.assertEqual(newest['score'], 90)
            self.assertEqual(newest['interval']['timeseries']['unrecognizedFutureMetric'], [[1, 2]])
            self.assertNotIn('id', response['sessions'][0])
            intervals[-1]['extra']['value'] = 999
            intervals[-1]['ts'] = '2026-01-16T01:00:00Z'  # corrected upstream: still one file
            self.client.transport = lambda method, url, payload, token: ({'days': []} if '/trends?' in url else transport(method, url, payload, token))
            self.client.session_biometrics('left')
            self.assertEqual(len(list(Path(tmp).glob('*.json'))), 16)
            updated = next(json.loads(p.read_text(encoding='utf-8')) for p in files if json.loads(p.read_text(encoding='utf-8'))['interval']['id'] == 'session-15')
            self.assertEqual(updated['interval']['extra']['value'], 999)
            self.assertEqual(updated['score'], 90)  # a temporary trends failure does not erase it
            self.client.session_biometrics('right')
            self.assertEqual(len(list(Path(tmp).glob('*.json'))), 32)

    def test_archive_failure_does_not_break_live_session(self):
        original = self.client.transport
        def transport(method, url, payload, token):
            if url.endswith('/intervals'):
                return {'intervals': [{'id': 'one', 'ts': '2026-01-01T00:00:00Z'}]}
            return original(method, url, payload, token)
        self.client.transport = transport
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'not-a-folder'
            path.write_text('x', encoding='utf-8')
            self.client.archive_dir = path
            with self.assertLogs(level='WARNING'):
                self.assertEqual(self.client.session_biometrics('left')['start'], '2026-01-01T00:00:00Z')

    def test_refreshes_expired_token(self):
        self.client.discover()
        self.client.expires = 0
        self.client.temperature('left')
        self.assertEqual(sum('/tokens' in c[1] for c in self.fake.calls), 2)

class DesktopDisplayTests(unittest.TestCase):
    def setUp(self):
        self.http = server.DesktopServer(0)
        self.thread = threading.Thread(target=self.http.serve_forever)
        self.thread.start()
        self.addCleanup(self.finish)

    def finish(self):
        self.http.shutdown()
        self.thread.join()
        self.http.server_close()

    def post(self, path, body=None, **headers):
        with closing(HTTPConnection('127.0.0.1', self.http.server_port, timeout=3)) as conn:
            conn.request('POST', path, json.dumps(body) if body is not None else None,
                         {'Content-Type': 'application/json', **headers})
            response = conn.getresponse()
            return response.status, json.loads(response.read())

    def activate(self):
        status, response = self.post('/api/desktop-activation', **{
            'X-D8Sleep-Launcher': '1', 'X-D8Sleep-Display': '1',
        })
        self.assertEqual(status, 200)
        return response

    def acknowledged(self, challenge, site='same-origin'):
        return self.post('/api/desktop-display-ack', {'challenge': challenge}, **{
            'Sec-Fetch-Site': site,
        })

    def display_status(self, attempt, **headers):
        status, reply = self.post('/api/desktop-display-status', {'attempt': attempt}, **{
            'X-D8Sleep-Launcher': '1', **headers,
        })
        self.assertEqual(status, 200)
        self.assertEqual(reply['port'], self.http.server_port)
        return reply['display']

    def test_activation_supersedes_challenge_and_single_use_ack_is_private(self):
        old = self.activate()
        old_challenge = self.http.display_challenge()
        current = self.activate()
        challenge = self.http.display_challenge()
        self.assertTrue(old['activate'])
        self.assertFalse(current['activate'])
        self.assertNotEqual(old['displayAttempt'], current['displayAttempt'])
        self.assertNotEqual(old_challenge, challenge)
        self.assertNotEqual(challenge, current['displayAttempt'])
        self.assertEqual(self.display_status(old['displayAttempt']), 'expired')
        self.assertEqual(self.display_status(current['displayAttempt']), 'pending')
        self.assertEqual(self.acknowledged(old_challenge)[0], 409)
        self.assertEqual(self.acknowledged(challenge, 'same-site')[0], 403)
        self.assertEqual(self.acknowledged('é' * 43)[0], 409)
        status, _ = self.post('/api/desktop-display-status', {'attempt': current['displayAttempt']},
                              **{'X-D8Sleep-Launcher': '1', 'Sec-Fetch-Site': 'same-origin'})
        self.assertEqual(status, 403)
        self.assertEqual(self.acknowledged(challenge), (200, {'acknowledged': True}))
        self.assertIsNone(self.http.display_challenge())
        self.assertEqual(self.acknowledged(challenge)[0], 409)
        self.assertEqual(self.display_status(current['displayAttempt']), 'visible')
        self.assertEqual(self.display_status(current['displayAttempt']), 'expired')
        self.assertEqual(self.http.phase(), 'starting')

    def test_challenge_expires_before_ack(self):
        with patch.object(server, 'DISPLAY_ACK_SECONDS', 0):
            activation = self.activate()
        self.assertIsNone(self.http.display_challenge())
        self.assertEqual(self.display_status(activation['displayAttempt']), 'expired')
        self.assertIsNone(self.http.display_attempt)


class ServerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.httpd = ThreadingHTTPServer(('127.0.0.1', 0), server.Handler)
        cls.thread = threading.Thread(target=cls.httpd.serve_forever, daemon=True)
        cls.thread.start()
    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown(); cls.httpd.server_close(); cls.thread.join()
    def request(self, path, body, origin=None):
        port = self.httpd.server_port
        conn=HTTPConnection('127.0.0.1', port)
        conn.request('POST', path, json.dumps(body), {'Content-Type':'application/json','Origin':origin or f'http://127.0.0.1:{port}'})
        res=conn.getresponse(); data=json.loads(res.read()); conn.close(); return res.status, data

    def json_request(self, method, path, data=None, headers=None):
        port = self.httpd.server_port
        request_headers = {'Origin': f'http://127.0.0.1:{port}', 'Content-Type': 'application/json'}
        request_headers.update(headers or {})
        with closing(HTTPConnection('127.0.0.1', port, timeout=3)) as connection:
            connection.request(method, path, json.dumps(data) if data is not None else None, request_headers)
            response = connection.getresponse()
            return response.status, json.loads(response.read())

    def test_write_guards_and_client_errors_preserve_response_order(self):
        for method, path in [('PUT', '/api/prefs'), ('POST', '/api/power')]:
            with self.subTest(method=method):
                for headers in [
                    {'Host': 'attacker.example'}, {'Origin': 'https://127.0.0.1'},
                    {'Content-Type': 'text/plain'}, {'Content-Type': 'Application/JSON'},
                ]:
                    self.assertEqual(self.json_request(method, path, {}, headers), (
                        403, {'error': 'Request origin is not allowed.'},
                    ))
                self.assertEqual(self.json_request(method, path, None), (400, {'error': 'Invalid request size.'}))

        with patch.object(server, 'client', None):
            self.assertEqual(self.json_request('POST', '/api/power', []), (400, {'error': 'Invalid request.'}))
            self.assertEqual(self.json_request('PUT', '/unknown')[0], 404)
            self.assertEqual(self.json_request('POST', '/unknown')[0], 400)
            self.assertEqual(self.json_request('POST', '/unknown', {})[0], 401)
            self.assertEqual(self.json_request('GET', '/api/session?side=bad')[0], 401)

        def unavailable(*_):
            raise ApiError('fixture offline')

        with patch.object(server, 'client', EightClient('a', 'b', unavailable)):
            self.assertEqual(self.json_request('GET', '/api/status'), (502, {'error': 'fixture offline'}))

    def test_slow_status_leaves_settings_and_independent_commands_responsive(self):
        fake = FakeTransport()
        first_read = threading.Event()
        release_read = threading.Event()
        first_read_lock = threading.Lock()
        first_read_started = False

        def transport(method, url, data, token):
            nonlocal first_read_started
            if method == 'GET' and url.endswith('/left-id/temperature'):
                with first_read_lock:
                    wait = not first_read_started
                    first_read_started = True
                if wait:
                    first_read.set()
                    if not release_read.wait(5):
                        raise ApiError('fixture read timed out')
            return fake(method, url, data, token)

        current = EightClient('a', 'b', transport)
        with tempfile.TemporaryDirectory() as directory, ThreadPoolExecutor(max_workers=4) as pool, \
                patch.object(server, 'client', current), \
                patch.object(server, 'PREFS_PATH', Path(directory) / 'prefs.json'), \
                patch.object(server, 'IDLE_PATH', Path(directory) / 'idle.json'):
            pending = pool.submit(self.json_request, 'GET', '/api/status')
            try:
                self.assertTrue(first_read.wait(2))
                prefs = pool.submit(self.json_request, 'PUT', '/api/prefs', {'active': ['hrv']})
                idle = pool.submit(self.json_request, 'PUT', '/api/idle', {'minutes': 15})
                command = pool.submit(self.json_request, 'POST', '/api/level', {'side': 'left', 'level': 10})
                self.assertEqual(prefs.result(2)[1]['prefs']['active'], ['hrv'])
                self.assertEqual(idle.result(2), (200, {'minutes': 15}))
                self.assertEqual(self.json_request('GET', '/api/idle'), (200, {'minutes': 15, 'readonly': False}))
                status, data = command.result(2)
                self.assertEqual(status, 200)
                self.assertEqual(data['pod_name'], 'Pod 4')
                self.assertFalse(data['readonly'])
                self.assertFalse(pending.done())
            finally:
                release_read.set()
            self.assertEqual(pending.result(2)[0], 200)
        self.assertEqual([call[2] for call in fake.calls if call[0] == 'PUT'], [{'currentLevel': 10}])

    def test_overlapping_commands_wait_for_the_first_readback(self):
        fake = FakeTransport()
        first_readback = threading.Event()
        release_readback = threading.Event()
        second_arrived = threading.Event()
        second_write = threading.Event()
        current_level = 0

        def transport(method, url, data, token):
            nonlocal current_level
            if url.endswith('/left-id/temperature'):
                if method == 'PUT':
                    current_level = data['currentLevel']
                    if current_level == 20:
                        second_write.set()
                elif method == 'GET':
                    if current_level == 10:
                        first_readback.set()
                        if not release_readback.wait(5):
                            raise ApiError('fixture readback timed out')
                    return {'currentLevel': current_level, 'currentState': {'type': 'smart'}}
            return fake(method, url, data, token)

        original_response = server.Handler.command_response

        def command_response(handler, current, data):
            if data['level'] == 20:
                second_arrived.set()
            return original_response(handler, current, data)

        current = EightClient('a', 'b', transport)
        current.discover()
        with ThreadPoolExecutor(max_workers=2) as pool, patch.object(server, 'client', current), \
                patch.object(server.Handler, 'command_response', command_response):
            first = pool.submit(self.json_request, 'POST', '/api/level', {'side': 'left', 'level': 10})
            try:
                self.assertTrue(first_readback.wait(2))
                second = pool.submit(self.json_request, 'POST', '/api/level', {'side': 'left', 'level': 20})
                self.assertTrue(second_arrived.wait(2))
                self.assertFalse(second_write.wait(0.2))
            finally:
                release_readback.set()
            for request, level in [(first, 10), (second, 20)]:
                status, data = request.result(2)
                self.assertEqual(status, 200)
                self.assertEqual(data['pod_name'], 'Pod 4')
                self.assertEqual(data['sides'][0]['target'], level)
    def test_host_validation_blocks_dns_rebinding(self):
        self.assertFalse(server.valid_host('attacker.example:8787'))
        self.assertTrue(server.valid_host('192.168.1.2:8787'))
        self.assertTrue(server.valid_host('localhost:8787'))

    def test_favicons_are_linked_and_served_with_correct_types(self):
        for url, mime, signature in [('/', 'text/html', b'/favicon.svg'),
                                      ('/favicon.svg', 'image/svg+xml', b'<svg'),
                                      ('/favicon.ico', 'image/x-icon', b'\x00\x00\x01\x00')]:
            conn = HTTPConnection('127.0.0.1', self.httpd.server_port)
            conn.request('GET', url)
            res = conn.getresponse()
            data = res.read()
            self.assertEqual(res.status, 200)
            self.assertTrue(res.getheader('Content-Type').startswith(mime))
            self.assertIn(signature, data)
            if url == '/': self.assertIn(b'/favicon.ico', data)
            conn.close()

    def test_install_manifest_and_icons(self):
        conn = HTTPConnection('127.0.0.1', self.httpd.server_port)
        self.addCleanup(conn.close)
        conn.request('GET', '/')
        self.assertIn(b'<link rel="manifest" href="/manifest.webmanifest">', conn.getresponse().read())

        conn.request('GET', '/manifest.webmanifest')
        response = conn.getresponse()
        self.assertEqual(response.status, 200)
        self.assertEqual(response.getheader('Content-Type'), 'application/manifest+json')
        manifest = json.loads(response.read())
        for key in ('id', 'start_url', 'scope'):
            self.assertEqual(manifest[key], '/')
        self.assertEqual(manifest['display'], 'standalone')
        self.assertEqual({icon['sizes'] for icon in manifest['icons']}, {'192x192', '512x512'})
        for icon in manifest['icons']:
            with self.subTest(icon=icon['src']):
                conn.request('GET', icon['src'])
                response = conn.getresponse()
                self.assertEqual(response.status, 200)
                self.assertEqual(response.getheader('Content-Type'), 'image/png')
                png = response.read()
                self.assertEqual(png[:8], b'\x89PNG\r\n\x1a\n')
                self.assertEqual(png[12:16], b'IHDR')
                width = int.from_bytes(png[16:20], 'big')
                height = int.from_bytes(png[20:24], 'big')
                self.assertEqual(f'{width}x{height}', icon['sizes'])

    def test_post_requires_this_pc(self):
        self.assertTrue(server.local_client('127.0.0.1'))
        self.assertTrue(server.local_client('::ffff:127.0.0.1'))
        self.assertFalse(server.local_client('192.168.1.250'))
        self.assertFalse(server.local_client('8.8.8.8'))
        with patch.object(server, 'local_client', return_value=False):
            status, data = self.request('/api/power', {'side': 'left', 'on': True})
        self.assertEqual(status, 403)
        self.assertIn('Read-only', data['error'])

    def put(self, body, headers=None, host_origin=True):
        port = self.httpd.server_port
        conn = HTTPConnection('127.0.0.1', port)
        head = {'Content-Type': 'application/json', 'Origin': f'http://127.0.0.1:{port}'}
        head.update(headers or {})
        conn.request('PUT', '/api/prefs', body if isinstance(body, str) else json.dumps(body), head)
        res = conn.getresponse(); data = json.loads(res.read()); conn.close(); return res.status, data

    def get_prefs(self):
        conn = HTTPConnection('127.0.0.1', self.httpd.server_port)
        conn.request('GET', '/api/prefs')
        res = conn.getresponse(); data = json.loads(res.read()); conn.close(); return res.status, data

    def test_prefs_validate_persist_and_reload(self):
        import tempfile, pathlib
        with tempfile.TemporaryDirectory() as tmp, patch.object(server, 'PREFS_PATH', pathlib.Path(tmp) / 'data' / 'prefs.json'):
            status, data = self.get_prefs()
            self.assertEqual(status, 200)
            self.assertEqual(data['prefs']['active'], ['heartRate'])
            self.assertEqual(data['prefs']['colors']['hrv'], server.DEFAULT_COLORS['hrv'])
            status, data = self.put({'colors': {'heartRate': '#ABCDEF'}, 'active': ['hrv', 'heartRate']})
            self.assertEqual(status, 200)
            self.assertEqual(data['prefs']['colors']['heartRate'], '#abcdef')
            self.assertEqual(data['prefs']['active'], ['heartRate', 'hrv'])
            self.assertEqual(self.get_prefs()[1]['prefs'], data['prefs'])
            self.assertEqual(server.load_prefs(), data['prefs'])  # survives a restart: read from disk
            for bad in ({'colors': {'heartRate': 'red'}}, {'colors': {'bogus': '#000000'}}, {'active': ['nope']}, {'active': ['hrv', 'hrv']}, {'active': [{}]}, {'active': [['hrv']]}, {'colors': []}, []):
                self.assertEqual(self.put(bad)[0], 400, bad)
            self.assertEqual(self.get_prefs()[1]['prefs'], data['prefs'])
            status, data = self.put({'stageColors': {'deep': '#0A0B0C'}})
            self.assertEqual(status, 200)
            self.assertEqual(data['prefs']['stageColors']['deep'], '#0a0b0c')
            self.assertEqual(data['prefs']['stageColors']['rem'], server.DEFAULT_STAGE_COLORS['rem'])
            status, data = self.put({'order': ['tempBedC', 'hrv'], 'stageColors': {'deep': '#0A0B0C'}})  # a PUT replaces all preferences
            self.assertEqual(status, 200)
            self.assertEqual(data['prefs']['order'], ['tempBedC', 'hrv', 'heartRate', 'respiratoryRate', 'tempRoomC'])  # the rest follow in default order
            self.assertEqual(server.load_prefs()['order'], data['prefs']['order'])
            for bad in ({'order': ['nope']}, {'order': ['hrv', 'hrv']}, {'order': 'hrv'}, {'order': [{}]}, {'order': [['hrv']]}):
                self.assertEqual(self.put(bad)[0], 400, bad)
            for bad in ({'stageColors': {'deep': 'blue'}}, {'stageColors': {'bogus': '#000000'}}, {'stageColors': []}):
                self.assertEqual(self.put(bad)[0], 400, bad)
            self.assertEqual(server.load_prefs()['stageColors']['deep'], '#0a0b0c')

    def test_prefs_write_needs_this_pc_origin_and_json(self):
        import tempfile, pathlib
        with tempfile.TemporaryDirectory() as tmp, patch.object(server, 'PREFS_PATH', pathlib.Path(tmp) / 'prefs.json'):
            self.assertEqual(self.put({'active': ['hrv']}, {'Origin': 'http://evil.example'})[0], 403)
            self.assertEqual(self.put({'active': ['hrv']}, {'Content-Type': 'text/plain'})[0], 403)
            with patch.object(server, 'local_client', return_value=False):
                self.assertEqual(self.put({'active': ['hrv']})[0], 403)
            self.assertFalse((pathlib.Path(tmp) / 'prefs.json').exists())

    def test_corrupt_prefs_file_falls_back_to_defaults(self):
        import tempfile, pathlib
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp) / 'prefs.json'
            path.write_text('{not json', encoding='utf-8')
            self.assertEqual(server.load_prefs(path), server.clean_prefs({}))
            path.write_text('{"active": [{}]}', encoding='utf-8')
            self.assertEqual(server.load_prefs(path), server.clean_prefs({}))
            path.write_text('{"order": [["hrv"]]}', encoding='utf-8')
            self.assertEqual(server.load_prefs(path), server.clean_prefs({}))

    def test_rejects_cross_origin(self):
        status,_ = self.request('/api/login', {'email':'a','password':'b'}, 'http://evil.test')
        self.assertEqual(status, 403)
    def test_device_endpoint_exposes_safe_status(self):
        fake=FakeTransport()
        server.client=EightClient('a', 'b', fake)
        conn=HTTPConnection('127.0.0.1', self.httpd.server_port)
        try:
            conn.request('GET', '/api/device')
            res=conn.getresponse(); data=json.loads(res.read())
            self.assertEqual(res.status, 200)
            self.assertIn('online', data['device'])
            self.assertNotIn('leftUserId', data['device'])
        finally:
            conn.close(); server.client=None

    def test_session_endpoint_validates_side_and_hides_identifiers(self):
        fake=FakeTransport()
        def transport(method,url,payload,token):
            if url.endswith('/intervals'):
                return {'intervals': [{'ts':'2026-01-02T00:00:00Z','id':'private','timeseries':{'hrv':[['2026-01-02T01:00:00Z',42]], 'heartRate':[['2026-01-02T01:02:00Z', 70], ['2026-01-02T01:00:00Z', 68]]}}]}
            return fake(method,url,payload,token)
        server.client=EightClient('a', 'b', transport)
        conn=HTTPConnection('127.0.0.1', self.httpd.server_port)
        try:
            conn.request('GET', '/api/session?side=left')
            res=conn.getresponse(); data=json.loads(res.read())
            self.assertEqual(res.status, 200)
            self.assertEqual(data['session']['metrics']['hrv']['value'],42)
            self.assertEqual([p['value'] for p in data['session']['heart_rate_series']], [68,70])
            self.assertNotIn('private', json.dumps(data))
            conn.request('GET', '/api/session?side=invalid')
            res=conn.getresponse();res.read();self.assertEqual(res.status,400)
        finally:
            conn.close();server.client=None

    def test_control_with_fake_upstream(self):
        fake=FakeTransport()
        server.client = EightClient('a', 'b', fake)
        server.client.discover()
        status,_=self.request('/api/level', {'side':'left','level':101})
        self.assertEqual(status,400)
        status,_=self.request('/api/power', {'side':'right','on':False})
        self.assertEqual(status,200)
        self.assertTrue(any(c[2]=={'currentState':{'type':'off'}} for c in fake.calls))
        server.client = None

if __name__ == '__main__': unittest.main()
