import json
import os
import re
import stat
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
LOG_ZIP_NAME = re.compile(r'd8sleep-server(?:-error)?-\d{8}T\d{12}Z-[0-9a-f]{32}\.zip')
SERVER_CONFIG = Path('config/server.json')
CREDENTIALS = Path('config/secrets/.env')
LEGACY_DOTENV = (Path('config/.env'), Path('.env'))
CREDENTIAL_KEYS = ('EIGHT_EMAIL', 'EIGHT_PASSWORD', 'EIGHT_CLIENT_ID', 'EIGHT_CLIENT_SECRET')
DEFAULT_PORT = 8787
SERVER_PORT_ERROR = 'Set port in config/server.json to an integer from 1 to 65535.'


def check_storage_path(path):
    """Reject non-regular files and redirects below the checkout root."""
    parents = tuple(path.parents)
    if ROOT in parents:
        parents = parents[:parents.index(ROOT)]
    for entry in (*reversed(parents), path):
        try:
            info = entry.lstat()
        except FileNotFoundError:
            continue
        expected_type = stat.S_ISREG if entry == path else stat.S_ISDIR
        if (not expected_type(info.st_mode)
                or getattr(info, 'st_file_attributes', 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT):
            raise OSError(f'Unsafe storage path {entry}.')


def read_storage(path):
    check_storage_path(path)
    return path.read_bytes()


def existing_legacy_dotenv():
    return next((ROOT / relative for relative in LEGACY_DOTENV if os.path.lexists(ROOT / relative)), None)


def dotenv_entries(raw, *, strict=False):
    for original in raw.decode('utf-8-sig').splitlines():
        line = original.strip()
        if not line or line.startswith('#'):
            continue
        key, sep, value = line.partition('=')
        if not sep or not key.strip() or '\x00' in line:
            if strict:
                raise ValueError('Invalid dotenv entry.')
            continue
        yield key.strip().upper(), value.strip().strip('"').strip("'"), original


def dotenv_values(entries):
    values = {}
    for key, value, _ in entries:
        values.setdefault(key, value)
    return values


def text_port(value, error):
    try:
        port = int(value)
    except (TypeError, ValueError):
        raise ValueError(error) from None
    if not 1 <= port <= 65535:
        raise ValueError(error)
    return port


def reject_json_constant(_value):
    raise ValueError('Invalid JSON constant.')


def port_from_json(raw):
    data = json.loads(raw.decode('utf-8-sig'), parse_constant=reject_json_constant)
    if not isinstance(data, dict):
        raise ValueError(SERVER_PORT_ERROR)
    if 'port' not in data:
        return None
    port = data['port']
    if type(port) is not int or not 1 <= port <= 65535:
        raise ValueError(SERVER_PORT_ERROR)
    return port


def read_server_port():
    try:
        return port_from_json(read_storage(ROOT / SERVER_CONFIG))
    except FileNotFoundError:
        return None
    except (OSError, ValueError, RecursionError):
        raise ValueError(SERVER_PORT_ERROR) from None


def resolve_port():
    if 'PORT' in os.environ:
        return text_port(os.environ['PORT'], 'Set PORT to a number from 1 to 65535.')
    port = read_server_port()
    if port is not None:
        return port
    legacy = existing_legacy_dotenv()
    if legacy is not None:
        error = f'Set PORT in {legacy.relative_to(ROOT).as_posix()} to a number from 1 to 65535.'
        try:
            values = dotenv_values(dotenv_entries(read_storage(legacy)))
        except (OSError, ValueError):
            raise ValueError(error) from None
        if 'PORT' in values:
            return text_port(values['PORT'], error)
    return DEFAULT_PORT


def is_eight_variable(key):
    return key.upper().startswith('EIGHT_')


def child_environment():
    return {key: value for key, value in os.environ.items() if not is_eight_variable(key)}


def load_credentials(*, warn):
    canonical = ROOT / CREDENTIALS
    if os.path.lexists(canonical):
        path = canonical
    else:
        path = existing_legacy_dotenv() or canonical
    if any(is_eight_variable(key) for key in os.environ):
        warn(f'Ignored inherited Eight Sleep variables. Credential file: {path}.')
    try:
        entries = list(dotenv_entries(read_storage(path), strict=True))
        if path == canonical and any(key not in CREDENTIAL_KEYS for key, *_ in entries):
            raise ValueError('Invalid credential entry.')
        return {key: value for key, value in dotenv_values(entries).items() if key in CREDENTIAL_KEYS}
    except FileNotFoundError:
        return {}
    except (OSError, ValueError):
        warn(f'Could not read credentials from {path}.')
        return {}


def restrict_windows_file(path):
    """Set a protected owner, SYSTEM and Administrators DACL before writing credentials."""
    import ctypes
    from ctypes import wintypes

    advapi = ctypes.WinDLL('advapi32', use_last_error=True)
    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    convert = advapi.ConvertStringSecurityDescriptorToSecurityDescriptorW
    convert.argtypes = (wintypes.LPCWSTR, wintypes.DWORD, ctypes.POINTER(ctypes.c_void_p), ctypes.c_void_p)
    set_security = advapi.SetFileSecurityW
    set_security.argtypes = (wintypes.LPCWSTR, wintypes.DWORD, ctypes.c_void_p)
    kernel.LocalFree.argtypes = (ctypes.c_void_p,)
    kernel.LocalFree.restype = ctypes.c_void_p
    descriptor = ctypes.c_void_p()
    if not convert('D:P(A;;FA;;;OW)(A;;FA;;;SY)(A;;FA;;;BA)', 1, ctypes.byref(descriptor), None):
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        protected_dacl = 0x80000004
        if not set_security(str(path), protected_dacl, descriptor):
            raise ctypes.WinError(ctypes.get_last_error())
    finally:
        kernel.LocalFree(descriptor)


def publish_new(path, data, validate, *, secret=False):
    """Publish a whole file without replacing another writer's version."""
    check_storage_path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    check_storage_path(path)
    expected = validate(data)
    handle, temporary = tempfile.mkstemp(dir=path.parent, suffix='.tmp')
    try:
        with os.fdopen(handle, 'wb') as output:
            if secret and os.name == 'nt':
                restrict_windows_file(temporary)
            output.write(data)
            output.flush()
            os.fsync(output.fileno())
        try:
            os.link(temporary, path, follow_symlinks=False)
        except FileExistsError:
            if validate(read_storage(path)) != expected:
                raise ValueError('Conflicting destination.') from None
            return False
        if validate(read_storage(path)) != expected:
            raise ValueError('Published file changed.')
        return True
    finally:
        os.unlink(temporary)


def migrate_setting(name, validate):
    source = ROOT / 'data' / name
    destination = ROOT / 'config' / name
    try:
        if not os.path.lexists(source):
            return []
        raw = read_storage(source)
        # Validate with the reader's own schema, while preserving the original bytes.
        def checked(data):
            parsed = json.loads(data.decode('utf-8'), parse_constant=reject_json_constant)
            validated = validate(parsed)
            if parsed.keys() - validated.keys():
                raise ValueError('Unknown setting.')
            return data

        checked(raw)
        if os.path.lexists(destination):
            if checked(read_storage(destination)) != raw:
                return [f'Legacy setting retained at {source}; using {destination}.']
            return []
        if publish_new(destination, raw, checked):
            return [f'Copied {source} to {destination}.']
    except (OSError, ValueError, RecursionError):
        return [f'Could not migrate {source} to {destination}.']
    return []


def migrate_dotenv():
    source = existing_legacy_dotenv()
    if source is None:
        return []
    credentials = ROOT / CREDENTIALS
    server = ROOT / SERVER_CONFIG
    notices = []
    try:
        raw = read_storage(source)
        entries = list(dotenv_entries(raw, strict=True))
        values = dotenv_values(entries)
        if values.keys() - {*CREDENTIAL_KEYS, 'PORT'}:
            raise ValueError('Unknown legacy entry.')
        other_source = ROOT / LEGACY_DOTENV[-1]
        if source != other_source and os.path.lexists(other_source):
            other = dotenv_values(dotenv_entries(read_storage(other_source), strict=True))
            if other != values:
                return [f'Conflicting legacy files at {source} and {other_source}.']

        expected_port = text_port(values['PORT'], SERVER_PORT_ERROR) if 'PORT' in values else None
        expected_credentials = {key: values[key] for key in CREDENTIAL_KEYS if key in values}

        def checked_credentials(data):
            parsed = dotenv_values(dotenv_entries(data, strict=True))
            if parsed.keys() - set(CREDENTIAL_KEYS):
                raise ValueError('Invalid credential file.')
            return parsed

        has_server = os.path.lexists(server)
        has_credentials = os.path.lexists(credentials)
        check_storage_path(server)
        check_storage_path(credentials)
        if expected_port is not None and has_server and read_server_port() != expected_port:
            return [f'Legacy dotenv retained at {source}; port differs at {server}.']
        if expected_credentials and has_credentials and checked_credentials(read_storage(credentials)) != expected_credentials:
            return [f'Legacy dotenv retained at {source}; credentials differ at {credentials}.']
        if read_storage(source) != raw:
            return [f'Legacy dotenv changed at {source}; retry a later startup.']
        if expected_port is not None:
            if not has_server and publish_new(server, f'{{"port": {expected_port}}}\n'.encode(), port_from_json):
                notices.append(f'Published {server} from {source}.')
            if read_server_port() != expected_port:
                raise ValueError('Published port changed.')
        if expected_credentials and not has_credentials:
            if read_storage(source) != raw:
                raise ValueError('Legacy dotenv changed.')
            credential_lines = [original for key, _, original in entries if key in CREDENTIAL_KEYS]
            credential_data = ('\n'.join(credential_lines) + '\n').encode('utf-8')
            if publish_new(credentials, credential_data, checked_credentials, secret=True):
                notices.append(f'Published {credentials} from {source}.')
    except (OSError, ValueError, RecursionError):
        notices.append(f'Could not migrate {source} to {server} and {credentials}.')
    return notices

def log_directory():
    return ROOT / 'data' / 'logs'


def migrate_server_layout():
    """Move layout files before opening them and return path-only notices."""
    logs = log_directory()
    legacy_logs = ROOT / 'logs'
    moves = [
        (ROOT / '.d8sleep-server.log', logs / 'd8sleep-server.log'),
        (ROOT / '.d8sleep-server-error.log', logs / 'd8sleep-server-error.log'),
    ]
    notices = []
    try:
        for source in legacy_logs.iterdir():
            if source.suffix in ('.pending', '.zip') and LOG_ZIP_NAME.fullmatch(source.with_suffix('.zip').name):
                moves.append((source, logs / source.name))
    except FileNotFoundError:
        pass
    except OSError:
        notices.append(f'Could not scan legacy logs at {legacy_logs}.')

    for source, destination in moves:
        if source.is_symlink() or not source.is_file() or os.path.lexists(destination):
            continue
        try:
            destination.parent.mkdir(parents=True, exist_ok=True)
            if os.name == 'nt':
                source.rename(destination)  # Windows rejects an existing destination.
            else:
                # POSIX rename can replace an existing file. A hard link publishes
                # the original inode only if the target is free.
                os.link(source, destination, follow_symlinks=False)
                source.unlink()
        except (FileExistsError, FileNotFoundError):
            continue
        except OSError:
            notices.append(f'Could not move {source} to {destination}.')
        else:
            notices.append(f'Moved {source} to {destination}.')
    return notices
