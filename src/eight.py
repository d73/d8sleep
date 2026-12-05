import hashlib
import json
import logging
import math
import re
from collections.abc import Mapping
from concurrent.futures import Future
from dataclasses import dataclass, replace
from datetime import datetime, timedelta, timezone
from pathlib import Path
from threading import Lock, RLock
import time
from types import MappingProxyType
from urllib import request, error, parse

from .fsutil import atomic_write_json
from .retention import ZIP_ERRORS, archive_old_sessions, archived_session_names

AUTH = 'https://auth-api.8slp.net/v1/tokens'
CLIENT = 'https://client-api.8slp.net/v1'
APP = 'https://app-api.8slp.net/v1'
# Public client credentials published by the community pyEight client.
CLIENT_ID = '0894c7f33bb94800a03f1f4df13a4f38'
CLIENT_SECRET = 'f0954a3ed5763ba3d06834c73731a32f15f168f47d4f164751275def86db0c76'

class ApiError(Exception):
    pass


def is_number(value):
    return not isinstance(value, bool) and (
        isinstance(value, int) or isinstance(value, float) and math.isfinite(value)
    )


def path_id(value):
    return parse.quote(str(value), safe='')


def _content_hash(value):
    canonical = json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=True, allow_nan=False)
    return hashlib.sha256(canonical.encode()).hexdigest()


def timestamp(value):
    if not isinstance(value, str):
        return None
    try:
        dt = datetime.fromisoformat(value.replace('Z', '+00:00'))
        return dt.astimezone(timezone.utc).timestamp() if dt.tzinfo else None
    except (ValueError, OverflowError):
        return None


def clean(samples):
    if not isinstance(samples, list):
        return []
    valid = [x for x in samples if isinstance(x, (list, tuple)) and len(x) >= 2
             and timestamp(x[0]) is not None and is_number(x[1])]
    valid.sort(key=lambda x: timestamp(x[0]))
    return valid


def number(value):
    return value if is_number(value) and value >= 0 else None


def night(session):
    series = session.get('timeseries') or {}
    if not isinstance(series, dict):
        series = {}
    metrics, all_series = {}, {}
    for key in ('heartRate', 'hrv', 'respiratoryRate', 'tempBedC', 'tempRoomC'):
        valid = clean(series.get(key))
        metrics[key] = {'timestamp': valid[-1][0], 'value': valid[-1][1]} if valid else None
        all_series[key] = [{'timestamp': point[0], 'value': point[1]} for point in valid]
    # respiratoryRate holds one nightly value; the hourly curve is nemeanRespiratoryRate.
    hourly = clean(series.get('nemeanRespiratoryRate'))
    if len(hourly) > len(all_series['respiratoryRate']):
        all_series['respiratoryRate'] = [{'timestamp': point[0], 'value': point[1]} for point in hourly]
    stages = []
    for item in session.get('stages') if isinstance(session.get('stages'), list) else []:
        if isinstance(item, dict) and item.get('stage') in ('awake', 'light', 'deep', 'rem', 'out') and number(item.get('duration')) is not None:
            stages.append({'stage': item['stage'], 'duration': item['duration']})
    summary_raw = session.get('stageSummary') if isinstance(session.get('stageSummary'), dict) else {}
    summary = {key: number(summary_raw.get(key)) for key in
               ('totalDuration', 'sleepDuration', 'outDuration', 'awakeDuration', 'lightDuration', 'deepDuration', 'remDuration')}
    score = number(session.get('score'))
    return {'start': session.get('ts'), 'presence_end': session.get('presenceEnd'),
            'sleep_start': session.get('sleepStart') if timestamp(session.get('sleepStart')) is not None else None,
            'sleep_end': session.get('sleepEnd') if timestamp(session.get('sleepEnd')) is not None else None,
            'duration': number(session.get('duration')),
            'score': score if score else None,
            'stages': stages, 'stage_summary': summary,
            'incomplete': session.get('incomplete') if isinstance(session.get('incomplete'), bool) else None,
            'metrics': metrics, 'heart_rate_series': all_series['heartRate'], 'series': all_series}


class _SingleFlight:
    """Share one fetch and publish its result only when it succeeds."""

    def __init__(self, value=None):
        self.lock = Lock()
        self.value = value
        self.pending = None

    def snapshot(self):
        with self.lock:
            return self.value

    def get(self, fetch, is_current):
        with self.lock:
            if is_current(self.value):
                return self.value
            pending = self.pending
            if pending is None:
                flight = self.pending = Future()
        if pending is not None:
            return pending.result()
        try:
            result = fetch()
        except BaseException as exc:
            with self.lock:
                flight.set_exception(exc)
                self.pending = None
            raise
        with self.lock:
            self.value = result
            flight.set_result(result)
            self.pending = None
        return result


@dataclass(frozen=True)
class _Device:
    device_id: str
    pod_name: str
    sides: Mapping


@dataclass(frozen=True)
class _ArchiveEntry:
    path: Path
    interval_hash: str | None = None
    score: int | float | None = None
    order: int = 0
    zipped: bool = False


_ARCHIVE_NAME = re.compile(r'(left|right|solo)-.+-([0-9a-f]{64})\.json')


class EightClient:
    def __init__(self, email, password, transport=None, archive_dir=None, *, client_id=None, client_secret=None):
        self.email, self.password = email, password
        self.client_id = CLIENT_ID if client_id is None else client_id
        self.client_secret = CLIENT_SECRET if client_secret is None else client_secret
        self.transport = transport or self._http
        self._auth = _SingleFlight((None, 0))
        self._device = _SingleFlight()
        self._commands = RLock()
        self._archive_lock = Lock()
        self._archive_root = None
        self._archived = {}
        self._interval_order_lock = Lock()
        self._interval_order = 0
        self.archive_dir = Path(archive_dir) if archive_dir is not None else None

    @property
    def token(self):
        return self._auth.snapshot()[0]

    @property
    def expires(self):
        return self._auth.snapshot()[1]

    @expires.setter
    def expires(self, value):
        with self._auth.lock:
            self._auth.value = (self._auth.value[0], value)

    @property
    def sides(self):
        device = self._device.snapshot()
        return dict(device.sides) if device else {}

    @property
    def pod_name(self):
        device = self._device.snapshot()
        return device.pod_name if device else 'Pod'

    @property
    def device_id(self):
        device = self._device.snapshot()
        return device.device_id if device else None

    @staticmethod
    def _http(method, url, payload=None, token=None):
        headers = {'Accept': 'application/json', 'User-Agent': 'd8sleep/1.0'}
        body = None
        if payload is not None:
            body = json.dumps(payload).encode()
            headers['Content-Type'] = 'application/json'
        if token:
            headers['Authorization'] = 'Bearer ' + token
        try:
            with request.urlopen(request.Request(url, data=body, method=method, headers=headers), timeout=20) as response:
                data = response.read()
                return json.loads(data) if data else {}
        except error.HTTPError as exc:
            if exc.code in (401, 403):
                raise ApiError('Authentication failed or access expired.') from exc
            raise ApiError(f'Eight Sleep returned HTTP {exc.code}.') from exc
        except (error.URLError, TimeoutError, OSError, ValueError) as exc:
            raise ApiError('Could not reach Eight Sleep. Check your connection and try again.') from exc

    def _fetch_token(self):
        result = self.transport('POST', AUTH, {'client_id': self.client_id,
            'client_secret': self.client_secret, 'grant_type': 'password',
            'username': self.email, 'password': self.password}, None)
        try:
            token = result['access_token']
            lifetime = float(result['expires_in'])
            if not isinstance(token, str) or not token or not math.isfinite(lifetime):
                raise ValueError('Invalid token or expiration')
            return token, time.time() + lifetime - 60
        except (KeyError, OverflowError, ValueError, TypeError) as exc:
            raise ApiError('Unexpected authentication response.') from exc

    def authenticate(self):
        self._auth.get(self._fetch_token, lambda _: False)

    def _request(self, method, url, payload):
        token, _ = self._auth.get(self._fetch_token, lambda current: current[0] and time.time() < current[1])
        return self.transport(method, url, payload, token)

    def call(self, method, url, payload=None):
        if method.upper() in ('GET', 'HEAD', 'OPTIONS'):
            return self._request(method, url, payload)
        with self._commands:
            return self._request(method, url, payload)

    def _fetch_device(self):
        try:
            devices = self.call('GET', CLIENT + '/users/me')['user']['devices']
            if not devices:
                raise ApiError('No Eight Sleep device found on this account.')
            device_id = str(devices[0])
            filters = '?filter=leftUserId,rightUserId,awaySides,modelString'
            device = self.call('GET', CLIENT + '/devices/' + path_id(device_id) + filters)['result']
            pod_name = device.get('modelString') or 'Pod'
            ids = {device.get('leftUserId'): 'left', device.get('rightUserId'): 'right'}
            for side, uid in (device.get('awaySides') or {}).items():
                label = {'leftuserid': 'left', 'rightuserid': 'right', 'left': 'left', 'right': 'right', 'solo': 'solo'}.get(side.lower())
                if uid and label:
                    ids[uid] = label
            sides = {side: uid for uid, side in ids.items() if uid and side in ('left', 'right', 'solo')}
            if not sides:
                raise ApiError('No assigned bed sides were found on this account.')
        except (KeyError, TypeError, AttributeError) as exc:
            raise ApiError('Unexpected device response from Eight Sleep.') from exc
        return _Device(device_id, pod_name, MappingProxyType(sides))

    def discover(self):
        return dict(self._device.get(self._fetch_device, lambda _: False).sides)

    def _device_snapshot(self):
        return self._device.get(self._fetch_device, lambda device: device is not None)

    def temperature(self, side, payload=None):
        if payload is None:
            return self._temperature(self._device.snapshot(), side)
        with self._commands:
            return self._temperature(self._device.snapshot(), side, payload)

    def _temperature(self, device, side, payload=None):
        if not device or side not in device.sides:
            raise ApiError('Unknown bed side. Refresh and try again.')
        uid = path_id(device.sides[side])
        return self.call('PUT' if payload is not None else 'GET', APP + '/users/' + uid + '/temperature', payload)

    def status(self):
        return self.status_snapshot()[0]

    def status_snapshot(self):
        """Return the side readings and model from the same discovery result."""
        device = self._device_snapshot()
        try:
            sides = self._read_status(device)
        except ApiError:
            # Side assignments can change. Rediscover once on a read failure;
            # never automatically repeat a temperature or power write.
            stale = device
            device = self._device.get(self._fetch_device, lambda current: current is not None and current is not stale)
            sides = self._read_status(device)
        return sides, device.pod_name

    def _read_status(self, device):
        result = []
        for side in device.sides:
            data = self._temperature(device, side)
            state = data.get('currentState') or {}
            smart = data.get('smart') or {}
            timed = data.get('timeBased') or {}
            result.append({'side': side, 'power': state.get('type') != 'off' if state.get('type') else None,
                           'target': data.get('currentLevel'), 'current': data.get('currentDeviceLevel'),
                           'mode': state.get('type'), 'mode_started': state.get('started'),
                           'schedule_type': data.get('scheduleType'),
                           'smart': {k: smart.get(k) for k in ('bedTimeLevel', 'initialSleepLevel', 'finalSleepLevel')},
                           'timed': {k: timed.get(k) for k in ('level', 'durationSeconds')}})
        return result

    def device_status(self):
        device = self._device_snapshot()
        data = self.call('GET', CLIENT + '/devices/' + path_id(device.device_id)).get('result', {})
        # Do not send device IDs, account details or network information to the browser.
        fields = ('online', 'hasWater', 'needsPriming', 'priming', 'isTemperatureAvailable',
                  'lastHeard', 'lastPrime', 'firmwareVersion', 'firmwareUpdating',
                  'leftNowHeating', 'rightNowHeating', 'leftHeatingDuration', 'rightHeatingDuration')
        return {key: data.get(key) for key in fields}

    def session_biometrics(self, side):
        device = self._device_snapshot()
        if side not in device.sides:
            raise ValueError('Unknown bed side.')
        user_id = device.sides[side]
        uid = path_id(user_id)
        with self._interval_order_lock:
            self._interval_order += 1
            order = self._interval_order
        response = self.call('GET', CLIENT + '/users/' + uid + '/intervals')
        intervals = response.get('intervals') or []
        candidates = [x for x in intervals if isinstance(x, dict) and timestamp(x.get('ts')) is not None]
        if not candidates:
            return None
        candidates.sort(key=lambda x: timestamp(x['ts']), reverse=True)

        chosen = candidates[:14]
        sessions = [night(x) for x in chosen]
        scores = self._daily_scores(uid, chosen)
        for item, raw in zip(sessions, chosen):
            if item['score'] is None:
                item['score'] = scores.get(str(raw.get('id')))
        self._archive_sessions(side, user_id, candidates, scores, order)
        return {**sessions[0], 'sessions': sessions}

    def _index_archive(self, directory):
        if directory == self._archive_root:
            return True
        try:
            directory.mkdir(parents=True, exist_ok=True)
            entries = {}
            for filename in archived_session_names(directory):
                name = _ARCHIVE_NAME.fullmatch(filename)
                if name:
                    entries.setdefault(name.groups(), _ArchiveEntry(directory / filename, zipped=True))
            for path in directory.iterdir():
                name = _ARCHIVE_NAME.fullmatch(path.name)
                if name:
                    entries.setdefault(name.groups(), _ArchiveEntry(path))
        except ZIP_ERRORS:
            logging.warning('Could not open the sleep session archive; live data is still available.')
            return False
        self._archived = entries
        self._archive_root = directory
        return True

    @staticmethod
    def _read_archive_entry(entry, side):
        try:
            prior = json.loads(entry.path.read_text(encoding='utf-8'))
        except (FileNotFoundError, ValueError):
            return entry
        if not isinstance(prior, dict):
            return entry
        interval_hash = None
        if prior.keys() == {'side', 'interval', 'score'} and prior['side'] == side:
            try:
                interval_hash = _content_hash(prior['interval'])
            except (TypeError, ValueError):
                pass
        return replace(entry, interval_hash=interval_hash, score=prior.get('score'))

    def _save_interval(self, directory, side, user_id, interval, scores, order):
        session_id = interval.get('id')
        # A timestamp is the fallback when the upstream response has no session ID.
        identity = str(session_id) if session_id is not None else 'start:' + interval['ts']
        digest = hashlib.sha256(json.dumps([str(user_id), identity], ensure_ascii=True).encode()).hexdigest()
        key = (side, digest)
        entry = self._archived.get(key)
        if entry is not None and entry.zipped:
            return
        interval_hash = _content_hash(interval)
        score = scores.get(str(session_id))
        if entry is None:
            start = datetime.fromisoformat(interval['ts'].replace('Z', '+00:00')).astimezone(timezone.utc)
            stamp = start.strftime('%Y-%m-%dT%H%M%SZ')
            entry = _ArchiveEntry(directory / f'{side}-{stamp}-{digest}.json')
        elif entry.interval_hash is None:
            entry = self._read_archive_entry(entry, side)

        # A slow overlapping request can fill a missing score for the same interval,
        # but must not roll back a correction or overwrite a newer score.
        if order < entry.order and (interval_hash != entry.interval_hash or entry.score is not None or score is None):
            return
        if score is None:
            score = entry.score
        if interval_hash != entry.interval_hash or score != entry.score:
            record = {'side': side, 'interval': interval, 'score': score}
            atomic_write_json(entry.path, record, ensure_ascii=False, indent=2, allow_nan=False, trailing_newline=True)
        self._archived[key] = _ArchiveEntry(entry.path, interval_hash, score, max(entry.order, order))

    def maintain_archive(self):
        directory = self.archive_dir
        if directory is None:
            return
        with self._archive_lock:
            filenames = archive_old_sessions(directory)
            if directory == self._archive_root:
                for filename in filenames:
                    key = _ARCHIVE_NAME.fullmatch(filename).groups()
                    self._archived[key] = _ArchiveEntry(directory / filename, zipped=True)

    def _archive_sessions(self, side, user_id, intervals, scores, order):
        """Persist raw intervals locally, serializing the index and writes."""
        directory = self.archive_dir
        if directory is None:
            return
        with self._archive_lock:
            if not self._index_archive(directory):
                return
            for interval in intervals:
                try:
                    self._save_interval(directory, side, user_id, interval, scores, order)
                except (OSError, ValueError, TypeError):
                    logging.warning('Could not save a sleep session; live data is still available.')

    def _daily_scores(self, uid, intervals):
        """Sleep scores come from /trends (per day, keyed by the day's main session); /intervals reports 0."""
        try:
            stamps = [timestamp(x['ts']) for x in intervals]
            zone = next((x.get('timezone') for x in intervals if isinstance(x.get('timezone'), str)
                         and re.fullmatch(r'[A-Za-z_]+(/[A-Za-z_+-]+)+', x['timezone'])), 'UTC')
            first = datetime.fromtimestamp(min(stamps), timezone.utc).date() - timedelta(days=1)
            last = datetime.fromtimestamp(max(stamps), timezone.utc).date() + timedelta(days=1)
            url = (CLIENT + '/users/' + uid + '/trends?tz=' + parse.quote(zone, safe='/') + '&from=' + first.isoformat() + '&to=' + last.isoformat()
                   + '&include-main=false&include-all-sessions=true&model-version=v2')
            days = self.call('GET', url).get('days') or []
        except (ApiError, AttributeError, KeyError, TypeError, ValueError):
            return {}
        scores = {}
        for day in days:
            if isinstance(day, dict) and is_number(day.get('score')) and day['score'] > 0:
                scores[str(day.get('mainSessionId'))] = day['score']
        return scores

    def set_level(self, side, level):
        if isinstance(level, bool) or not isinstance(level, int) or not -100 <= level <= 100:
            raise ValueError('Level must be a whole number from -100 to 100.')
        self.temperature(side, {'currentLevel': level})

    def set_power(self, side, on):
        if not isinstance(on, bool):
            raise ValueError('Power must be on or off.')
        self.temperature(side, {'currentState': {'type': 'smart' if on else 'off'}})
