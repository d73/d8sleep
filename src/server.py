from hmac import compare_digest
import errno
import ipaddress
import json
import os
import re
import secrets
import select
import socket
import sys
import time
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Event, Lock, RLock, Thread
from urllib.parse import urlsplit, parse_qs
from .config import (
    CREDENTIALS, ROOT, check_storage_path, load_credentials, log_directory, migrate_dotenv,
    migrate_server_layout, migrate_setting, read_storage, resolve_port,
)
from .eight import EightClient, ApiError
from .fsutil import atomic_write_json
from .retention import (
    MAINTENANCE_INTERVAL, SESSION_SWEEP_INTERVAL, ServerLog, archive_old_sessions, expire_log_zips,
)

command_lock = Lock()
prefs_lock = Lock()
idle_lock = Lock()
PREFS_PATH = ROOT / 'config' / 'prefs.json'
IDLE_PATH = ROOT / 'config' / 'idle.json'
SESSIONS_PATH = ROOT / 'data' / 'sessions'
DESKTOP_STATE_PATH = ROOT / 'data' / 'd8sleep-desktop.json'
# Pages send a heartbeat every 30 seconds. Allow for reloads and browser timer throttling.
DESKTOP_GRACE_SECONDS = 90
DESKTOP_START_SECONDS = 15
DESKTOP_ACTIVATION_SECONDS = 15
DISPLAY_ACK_SECONDS = 18
DISPLAY_TOKEN = re.compile(r'[A-Za-z0-9_-]{43}')
DESKTOP_START_ROUTES = {
    '/': ('desktop-start.html', 'text/html; charset=utf-8'),
    '/desktop-start.css': ('desktop-start.css', 'text/css; charset=utf-8'),
    '/desktop-start.js': ('desktop-start.js', 'text/javascript; charset=utf-8'),
}
STATIC_ROUTES = {
    '/': ('index.html', 'text/html; charset=utf-8'),
    '/app.js': ('app.js', 'text/javascript; charset=utf-8'),
    '/style.css': ('style.css', 'text/css; charset=utf-8'),
    '/favicon.svg': ('favicon.svg', 'image/svg+xml'),
    '/favicon.ico': ('favicon.ico', 'image/x-icon'),
    '/manifest.webmanifest': ('manifest.webmanifest', 'application/manifest+json'),
    '/icon-192.png': ('icon-192.png', 'image/png'),
    '/icon-512.png': ('icon-512.png', 'image/png'),
}
STREAMS = ('heartRate', 'hrv', 'tempBedC', 'respiratoryRate', 'tempRoomC')
DEFAULT_COLORS = {'heartRate': '#e57373', 'hrv': '#64b5f6', 'tempBedC': '#ffb74d', 'respiratoryRate': '#4db6ac', 'tempRoomC': '#9575cd'}
DEFAULT_STAGE_COLORS = {'deep': '#5c6bc0', 'rem': '#ba68c8', 'light': '#4fc3f7', 'awake': '#ffb74d'}
DEFAULT_PREFS = {'colors': dict(DEFAULT_COLORS), 'active': ['heartRate'], 'stageColors': dict(DEFAULT_STAGE_COLORS), 'order': list(STREAMS)}
client = None
_idle_cache = None

def clean_idle(data):
    value = data.get('minutes') if isinstance(data, dict) else None
    if type(value) is not int or (value != 0 and not 5 <= value <= 1440):
        raise ValueError('Idle timeout must be 0 or 5–1440 minutes.')
    return {'minutes': value}

def load_idle():
    global _idle_cache
    with idle_lock:
        path = IDLE_PATH
        try:
            check_storage_path(path)
            stat = path.stat()
            key = (path, stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns)
            if _idle_cache is not None and _idle_cache[0] == key:
                return {'minutes': _idle_cache[1]}
            try:
                minutes = clean_idle(json.loads(path.read_text(encoding='utf-8')))['minutes']
            except ValueError:
                minutes = 0
        except OSError:
            _idle_cache = None
            return {'minutes': 0}
        _idle_cache = (key, minutes)
        return {'minutes': minutes}

def save_idle(data):
    global _idle_cache
    with idle_lock:
        save_settings(IDLE_PATH, data)
        _idle_cache = None

class IdleServer(ThreadingHTTPServer):
    def __init__(self, *args, maintenance=None):
        super().__init__(*args)
        self.maintenance = maintenance
        self.activity_lock = RLock()
        self.last_activity = time.monotonic()
        self.active_requests = 0

    def begin_request(self):
        with self.activity_lock:
            self.active_requests += 1
            self.last_activity = time.monotonic()

    def end_request(self):
        with self.activity_lock:
            self.active_requests -= 1
            self.last_activity = time.monotonic()

    def stop_when_idle(self):
        next_maintenance = 0
        while not self.idle_stop.is_set():
            now = time.monotonic()
            if self.maintenance is not None and now >= next_maintenance:
                next_maintenance = now + MAINTENANCE_INTERVAL
                self.maintenance(now)
            if self.idle_stop.wait(1):
                return
            if self.idle_expired():
                self.shutdown()
                return

    def idle_expired(self):
        minutes = load_idle()['minutes']
        with self.activity_lock:
            return bool(minutes and not self.active_requests and time.monotonic() - self.last_activity >= minutes * 60)

    def serve_until_idle(self):
        self.idle_stop = Event()
        watcher = Thread(target=self.stop_when_idle, daemon=True)
        watcher.start()
        try:
            self.serve_forever()
        finally:
            self.idle_stop.set()
            watcher.join()
            self.server_close()


class DesktopServer(IdleServer):
    allow_reuse_address = False

    def __init__(self, port, *, maintenance=None):
        super().__init__(('127.0.0.1', port), Handler, maintenance=maintenance)
        self.last_heartbeat = time.monotonic()
        self.closing = False
        self.startup = 'starting'
        self.startup_deadline = time.monotonic() + DESKTOP_START_SECONDS
        self.initializer = None
        self.initializing = False
        self.pending_until = 0
        self.pages = set()
        self.display_attempt = None

    def phase(self):
        with self.activity_lock:
            if self.startup == 'starting' and time.monotonic() >= self.startup_deadline:
                self.startup = 'timeout'
            return self.startup

    def start_initializing(self):
        with self.activity_lock:
            if self.initializing:
                return
            self.initializing = True
            self.startup = 'starting'
            self.startup_deadline = time.monotonic() + DESKTOP_START_SECONDS
        Thread(target=self.initialize, daemon=True).start()

    def initialize(self):
        try:
            maintain = self.initializer()
        except Exception:
            with self.activity_lock:
                if self.phase() == 'starting':
                    self.startup = 'failed'
            try:
                traceback.print_exc()
            except OSError:
                pass
        else:
            with self.activity_lock:
                if self.phase() == 'starting':
                    self.maintenance = maintain
                    self.startup = 'ready'
        finally:
            with self.activity_lock:
                self.initializing = False

    def reserve_activation(self, *, retry=False, require_display=False):
        with self.activity_lock:
            if not self.heartbeat():
                return None
            pending = time.monotonic() < self.pending_until
            if retry and not pending and self.phase() in ('failed', 'timeout'):
                # A trusted launcher may retry. A browser status request never does.
                self.start_initializing()
            self.pages = {page for page in self.pages if connected(page)}
            activate = not (self.pages or pending)
            if activate:
                self.pending_until = time.monotonic() + DESKTOP_ACTIVATION_SECONDS
            result = {'activate': activate}
            if require_display:
                attempt = secrets.token_urlsafe(32)
                self.display_attempt = (attempt, secrets.token_urlsafe(32), time.monotonic() + DISPLAY_ACK_SECONDS)
                result['displayAttempt'] = attempt
            return result

    def active_display(self):
        # Caller holds activity_lock. The attempt ID remains available for the
        # controller until it consumes a successful acknowledgment or expires.
        if self.display_attempt and time.monotonic() >= self.display_attempt[2]:
            self.display_attempt = None
        return self.display_attempt

    def display_challenge(self):
        with self.activity_lock:
            active = self.active_display()
            return active[1] if active else None

    def acknowledge_display(self, challenge):
        with self.activity_lock:
            active = self.active_display()
            if not active or not active[1] or not compare_digest(active[1], challenge):
                return False
            self.display_attempt = (active[0], None, active[2])
            return True

    def take_display_status(self, attempt):
        with self.activity_lock:
            active = self.active_display()
            if not active or not compare_digest(active[0], attempt):
                return 'expired'
            if active[1] is not None:
                return 'pending'
            self.display_attempt = None
            return 'visible'

    def attach_page(self, connection):
        with self.activity_lock:
            if not self.heartbeat():
                return False
            self.pages.add(connection)
            self.pending_until = 0
            return True

    def detach_page(self, connection):
        with self.activity_lock:
            self.pages.discard(connection)

    def server_bind(self):
        if hasattr(socket, 'SO_EXCLUSIVEADDRUSE'):
            self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
        super().server_bind()

    def get_request(self):
        connection, address = super().get_request()
        # An idle speculative browser connection must not keep the listener
        # alive after the last page stops sending heartbeats.
        connection.settimeout(5)
        return connection, address

    def heartbeat(self):
        with self.activity_lock:
            if self.closing:
                return False
            self.last_heartbeat = time.monotonic()
            return True

    def idle_expired(self):
        with self.activity_lock:
            self.active_display()
            if self.active_requests or time.monotonic() - self.last_heartbeat < DESKTOP_GRACE_SECONDS:
                return False
            self.closing = True
            return True


def connected(connection):
    try:
        readable, _, _ = select.select([connection], [], [], 0)
        return not readable or bool(connection.recv(1, socket.MSG_PEEK))
    except OSError:
        return False


def serve_desktop(port, initialize):
    try:
        server = DesktopServer(port)
    except OSError as exc:
        if exc.errno != errno.EADDRINUSE and getattr(exc, 'winerror', None) not in (10013, 10048):
            raise
        server = DesktopServer(0)
    server.initializer = initialize
    identity = {'pid': os.getpid(), 'port': server.server_port}
    published = False
    try:
        # This rendezvous file is scoped to the checkout. The controller still
        # checks the child process and Windows listener ownership before using it.
        save_settings(DESKTOP_STATE_PATH, identity)
        published = True
        server.start_initializing()
        server.serve_until_idle()
    finally:
        server.server_close()
        if published:
            try:
                if json.loads(read_storage(DESKTOP_STATE_PATH)) == identity:
                    DESKTOP_STATE_PATH.unlink()
            except (OSError, ValueError):
                pass  # The controller can discard stale state on the next launch.


def loopback(address):
    try:
        return ipaddress.ip_address(address).is_loopback
    except ValueError:
        return False

_own_ips = (0.0, frozenset())

def own_ips():
    global _own_ips
    if time.time() - _own_ips[0] < 30 and _own_ips[1]:
        return _own_ips[1]
    ips = {'127.0.0.1', '::1'}
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None):
            ips.add(info[4][0].split('%')[0])
    except OSError:
        pass
    try:  # primary outbound interface; a UDP connect sends no packets
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.connect(('192.0.2.1', 9))
            ips.add(probe.getsockname()[0])
    except OSError:
        pass
    _own_ips = (time.time(), frozenset(ips))
    return _own_ips[1]

def local_client(address):
    """True for this PC: loopback or one of its own interface addresses (e.g. its LAN IP)."""
    address = (address or '').split('%')[0]
    if address.startswith('::ffff:'):
        address = address[7:]
    return loopback(address) or address in own_ips()

def clean_colors(given, defaults, object_error, value_error):
    if not isinstance(given, dict):
        raise ValueError(object_error)
    colors = dict(defaults)
    for key, value in given.items():
        if key not in defaults or not isinstance(value, str) or not re.fullmatch(r'#[0-9a-fA-F]{6}', value):
            raise ValueError(value_error)
        colors[key] = value.lower()
    return colors

def clean_unique_list(value, known, error):
    if (not isinstance(value, list) or any(not isinstance(item, str) or item not in known for item in value)
            or len(set(value)) != len(value)):
        raise ValueError(error)
    return value

def clean_prefs(data):
    """Validate chart preferences; unknown keys and bad values are rejected, missing ones default."""
    if not isinstance(data, dict):
        raise ValueError('Invalid preferences.')
    colors = clean_colors(
        data.get('colors', {}), DEFAULT_COLORS,
        'Colors must be an object.', 'Colors must be #rrggbb values for the known indicators.',
    )
    active = clean_unique_list(
        data.get('active', DEFAULT_PREFS['active']), STREAMS,
        'Active indicators must be a list of known, distinct indicators.',
    )
    order = clean_unique_list(
        data.get('order', list(STREAMS)), STREAMS, 'Order must be a list of known, distinct indicators.',
    )
    order = order + [s for s in STREAMS if s not in order]  # anything left out keeps its default place at the end
    stage_colors = clean_colors(
        data.get('stageColors', {}), DEFAULT_STAGE_COLORS,
        'Stage colors must be an object.', 'Stage colors must be #rrggbb values for deep, rem, light and awake.',
    )
    return {'colors': colors, 'active': [a for a in STREAMS if a in active], 'stageColors': stage_colors, 'order': order}

def load_prefs(path=None):
    path = path or PREFS_PATH
    with prefs_lock:
        try:
            return clean_prefs(json.loads(read_storage(Path(path)).decode('utf-8')))
        except (OSError, ValueError):
            return clean_prefs({})

def save_settings(path, data):
    path = Path(path)
    check_storage_path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    atomic_write_json(path, data)

def valid_host(host):
    try:
        name = urlsplit('http://' + host).hostname
        if name == 'localhost':
            return True
        address = ipaddress.ip_address(name)
        return address.is_private or address.is_loopback or address.is_link_local
    except (ValueError, TypeError):
        return False

class Handler(BaseHTTPRequestHandler):
    def handle_one_request(self):
        tracking = hasattr(self.server, 'begin_request')
        if tracking:
            self.server.begin_request()
        try:
            super().handle_one_request()
        finally:
            if tracking:
                self.server.end_request()

    def log_message(self, fmt, *args):
        pass  # Never log credentials or request bodies.

    def send(self, code, data, content_type='application/json; charset=utf-8'):
        body = data if isinstance(data, bytes) else json.dumps(data).encode()
        self.send_response(code)
        self.send_header('Content-Type', content_type)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Content-Security-Policy', "default-src 'self'; frame-ancestors 'none'")
        self.end_headers()
        self.wfile.write(body)

    def with_client(self, operation):
        current = client
        if current is None:
            return self.send(401, {'error': f'Set EIGHT_EMAIL and EIGHT_PASSWORD in {CREDENTIALS.as_posix()} and restart d8sleep.'})
        try:
            code, data = operation(current)
        except ApiError as exc:
            return self.send(502, {'error': str(exc)})
        return self.send(code, data)

    def status_response(self, current, readonly):
        sides, pod_name = current.status_snapshot()
        return 200, {'sides': sides, 'pod_name': pod_name, 'readonly': readonly}

    def session_response(self, current, query):
        sides = parse_qs(query).get('side', [])
        if len(sides) != 1 or sides[0] not in ('left', 'right', 'solo'):
            return 400, {'error': 'Specify a valid side.'}
        try:
            return 200, {'session': current.session_biometrics(sides[0])}
        except ValueError as exc:
            return 400, {'error': str(exc)}

    def allowed_host_origin(self):
        hosts = self.headers.get_all('Host', [])
        origins = self.headers.get_all('Origin', [])
        if isinstance(self.server, DesktopServer):
            port = self.server.server_port
            authority = '127.0.0.1' if port == 80 else f'127.0.0.1:{port}'
            valid_hosts = (authority, '127.0.0.1:80') if port == 80 else (authority,)
            return len(hosts) == 1 and hosts[0] in valid_hosts and (not origins or origins == [f'http://{authority}'])
        return valid_host(self.headers.get('Host', ''))

    def launcher_request(self):
        return (self.headers.get_all('X-D8Sleep-Launcher') == ['1']
                and not self.headers.get_all('Origin')
                and not self.headers.get_all('Sec-Fetch-Site'))

    def desktop_start_state(self):
        if isinstance(self.server, DesktopServer):
            return self.server.phase()
        return 'ready'

    def serve_page_connection(self):
        if (self.headers.get('Sec-Fetch-Site') != 'same-origin'
                or self.headers.get('Accept') != 'text/event-stream'
                or not self.server.attach_page(self.connection)):
            return self.send(403, {'error': 'Page connection is not allowed.'})
        try:
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            while connected(self.connection):
                challenge = self.server.display_challenge()
                if challenge:
                    self.wfile.write(f'event: display\ndata: {challenge}\n\n'.encode('ascii'))
                else:
                    self.wfile.write(b': connected\n\n')
                self.wfile.flush()
                if select.select([self.connection], [], [], 1)[0]:
                    break
        except OSError:
            pass
        finally:
            self.server.detach_page(self.connection)

    def do_GET(self):
        if not self.allowed_host_origin():
            return self.send(403, {'error': 'Use localhost or the computer’s LAN IP address.'})
        parsed = urlsplit(self.path)
        desktop = isinstance(self.server, DesktopServer)
        phase = self.desktop_start_state()
        if parsed.path == '/api/desktop-ready' and desktop:
            if not self.launcher_request():
                return self.send(403, {'error': 'Launcher readiness request is required.'})
            if not self.server.heartbeat():
                return self.send(503, {'error': 'd8sleep is stopping.'})
            return self.send(200, {'pid': os.getpid(), 'port': self.server.server_port, 'phase': phase})
        if parsed.path == '/api/desktop-startup' and desktop:
            if self.headers.get('Sec-Fetch-Site') != 'same-origin':
                return self.send(403, {'error': 'Startup status is not allowed.'})
            return self.send(200, {'phase': phase})
        if parsed.path == '/api/desktop-page' and desktop:
            return self.serve_page_connection()
        routes = STATIC_ROUTES if phase == 'ready' else DESKTOP_START_ROUTES
        if desktop and self.path in ('/desktop-start.css', '/desktop-start.js'):
            routes = DESKTOP_START_ROUTES
        if self.path in routes:
            filename, mime = routes[self.path]
            return self.send(200, (ROOT / 'static' / filename).read_bytes(), mime)
        if phase != 'ready':
            return self.send(503, {'error': 'Dashboard unavailable.'})
        if parsed.path == '/api/heartbeat':
            if desktop and (self.headers.get('Sec-Fetch-Site', 'same-origin') != 'same-origin'
                            or not self.server.heartbeat()):
                return self.send(403, {'error': 'Heartbeat is not allowed.'})
            return self.send(200, {'ok': True})
        if parsed.path == '/api/idle':
            if desktop:
                return self.send(200, {'managed': True, 'readonly': True})
            return self.send(200, {'minutes': load_idle()['minutes'], 'readonly': not local_client(self.client_address[0])})
        if parsed.path == '/api/status':
            return self.with_client(lambda current: self.status_response(
                current, readonly=not local_client(self.client_address[0]),
            ))
        if parsed.path == '/api/device':
            return self.with_client(lambda current: (200, {'device': current.device_status()}))
        if parsed.path == '/api/session':
            return self.with_client(lambda current: self.session_response(current, parsed.query))
        if parsed.path == '/api/prefs':
            return self.send(200, {'prefs': load_prefs()})
        self.send(404, {'error': 'Not found.'})

    def require_local_json(self):
        host = self.headers.get('Host', '')
        origin = self.headers.get('Origin', '')
        mime = self.headers.get('Content-Type', '').split(';')[0]
        if isinstance(self.server, DesktopServer):
            allowed = bool(origin) and self.allowed_host_origin()
        else:
            origin_url = urlsplit(origin)
            allowed = valid_host(host) and origin_url.scheme == 'http' and origin_url.netloc == host
        if not allowed or mime != 'application/json':
            self.send(403, {'error': 'Request origin is not allowed.'})
            return False
        if not local_client(self.client_address[0]):
            self.send(403, {'error': 'Read-only from other devices. Use d8sleep on the PC it runs on.'})
            return False
        return True

    def read_json(self):
        length = int(self.headers.get('Content-Length', '0'))
        if not 0 < length <= 4096:
            raise ValueError('Invalid request size.')
        return json.loads(self.rfile.read(length))

    def do_PUT(self):
        if self.desktop_start_state() != 'ready':
            return self.send(503, {'error': 'Dashboard unavailable.'})
        if not self.require_local_json():
            return
        path = urlsplit(self.path).path
        if path not in ('/api/prefs', '/api/idle'):
            return self.send(404, {'error': 'Not found.'})
        try:
            data = self.read_json()
            if path == '/api/idle':
                if isinstance(self.server, DesktopServer):
                    return self.send(403, {'error': 'Idle timeout is managed by the desktop launcher.'})
                idle = clean_idle(data)
                save_idle(idle)
                return self.send(200, idle)
            prefs = clean_prefs(data)
            with prefs_lock:
                save_settings(PREFS_PATH, prefs)
            return self.send(200, {'prefs': prefs})
        except ValueError as exc:
            return self.send(400, {'error': str(exc)})
        except OSError:
            return self.send(500, {'error': 'Could not save preferences.'})

    def command_response(self, current, data):
        if self.path not in ('/api/level', '/api/power'):
            return 404, {'error': 'Not found.'}
        # Include the readback so a later command cannot change what this response reports.
        with command_lock:
            if self.path == '/api/level':
                current.set_level(data.get('side'), data.get('level'))
            else:
                current.set_power(data.get('side'), data.get('on'))
            return self.status_response(current, readonly=False)

    def display_token(self, key):
        try:
            data = self.read_json()
        except (ValueError, OSError):
            return None
        value = data.get(key) if isinstance(data, dict) else None
        return value if isinstance(value, str) and DISPLAY_TOKEN.fullmatch(value) else None

    def do_POST(self):
        desktop = isinstance(self.server, DesktopServer)
        if desktop and self.path == '/api/desktop-display-ack':
            if (not self.allowed_host_origin() or self.headers.get_all('Sec-Fetch-Site') != ['same-origin']
                    or self.headers.get('Content-Type') != 'application/json'):
                return self.send(403, {'error': 'Page acknowledgment is not allowed.'})
            token = self.display_token('challenge')
            if not token or not self.server.acknowledge_display(token):
                return self.send(409, {'acknowledged': False})
            return self.send(200, {'acknowledged': True})
        if desktop and self.path == '/api/desktop-display-status':
            if not self.allowed_host_origin() or not self.launcher_request():
                return self.send(403, {'error': 'Launcher status request is required.'})
            attempt = self.display_token('attempt')
            if not attempt:
                return self.send(400, {'error': 'Invalid display status request.'})
            phase = self.server.take_display_status(attempt)
            return self.send(200, {'pid': os.getpid(), 'port': self.server.server_port, 'display': phase})
        if desktop and self.path == '/api/desktop-activation':
            if not self.allowed_host_origin() or not self.launcher_request():
                return self.send(403, {'error': 'Launcher activation request is required.'})
            retry = self.headers.get_all('X-D8Sleep-Retry') == ['1']
            display = self.headers.get_all('X-D8Sleep-Display') == ['1']
            activation = self.server.reserve_activation(retry=retry, require_display=display)
            if activation is None:
                return self.send(503, {'error': 'd8sleep is stopping.'})
            return self.send(200, {'pid': os.getpid(), 'port': self.server.server_port, **activation})
        if self.desktop_start_state() != 'ready':
            return self.send(503, {'error': 'Dashboard unavailable.'})
        if not self.require_local_json():
            return
        try:
            data = self.read_json()
            if not isinstance(data, dict):
                raise ValueError('Invalid request.')
            return self.with_client(lambda current: self.command_response(current, data))
        except ValueError as exc:
            return self.send(400, {'error': str(exc)})

def initialize_app(*, managed_logs, desktop, port=None):
    global client
    notices = migrate_server_layout()
    log_dir = log_directory()
    logs = ()
    if managed_logs:
        log_dir.mkdir(parents=True, exist_ok=True)
        if not isinstance(sys.stdout, ServerLog):
            sys.stdout = ServerLog(log_dir / 'd8sleep-server.log', sys.stdout)
            sys.stderr = ServerLog(log_dir / 'd8sleep-server-error.log', sys.stderr)
        logs = (sys.stdout, sys.stderr)
    try:
        # Validate the launcher's effective choice before publishing a migration.
        if port is None:
            port = resolve_port()
    except ValueError as exc:
        print(exc, file=sys.stderr)
        raise SystemExit(1) from None
    if not desktop:
        notices.extend(migrate_dotenv())
    notices.extend(migrate_setting('prefs.json', clean_prefs))
    notices.extend(migrate_setting('idle.json', clean_idle))
    for notice in notices:
        print(notice)
    credentials = load_credentials(warn=lambda line: print(line, file=sys.stderr))
    client = None
    if credentials.get('EIGHT_EMAIL') and credentials.get('EIGHT_PASSWORD'):
        client = EightClient(
            credentials['EIGHT_EMAIL'], credentials['EIGHT_PASSWORD'], archive_dir=SESSIONS_PATH,
            client_id=credentials.get('EIGHT_CLIENT_ID'), client_secret=credentials.get('EIGHT_CLIENT_SECRET'),
        )

    next_session_sweep = 0

    def maintain(now):
        nonlocal next_session_sweep
        if logs:
            wall_time = time.time()
            for log in logs:
                log.maintain(wall_time)
            expire_log_zips(log_dir, wall_time)
        if now >= next_session_sweep:
            next_session_sweep = now + SESSION_SWEEP_INTERVAL
            if client is None:
                archive_old_sessions(SESSIONS_PATH)
            else:
                client.maintain_archive()

    return port, maintain


def main(*, managed_logs=False, desktop=False):
    if desktop:
        port = resolve_port()

        def initialize():
            _, maintain = initialize_app(managed_logs=managed_logs, desktop=True, port=port)
            return maintain

        serve_desktop(port, initialize)
        return

    port, maintain = initialize_app(managed_logs=managed_logs, desktop=False)
    print(f'd8sleep: http://localhost:{port} (also available on your home network)')
    IdleServer(('0.0.0.0', port), Handler, maintenance=maintain).serve_until_idle()

if __name__ == '__main__':
    main(managed_logs='--managed-logs' in sys.argv[1:], desktop='--desktop' in sys.argv[1:])
