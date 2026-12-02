import os
import re
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
LOG_ZIP_NAME = re.compile(r'd8sleep-server(?:-error)?-\d{8}T\d{12}Z-[0-9a-f]{32}\.zip')


def log_directory():
    return ROOT / 'data' / 'logs'


def migrate_server_layout():
    """Move layout files before opening them and return path-only notices."""
    logs = log_directory()
    legacy_logs = ROOT / 'logs'
    moves = [
        (ROOT / '.env', ROOT / 'config' / '.env'),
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


def load_env():
    path = ROOT / 'config' / '.env'
    if not os.path.lexists(path):
        path = ROOT / '.env'
    if path.exists():
        for line in path.read_text(encoding='utf-8-sig').splitlines():
            line = line.strip()
            if line and not line.startswith('#') and '=' in line:
                key, value = line.split('=', 1)
                os.environ.setdefault(key.strip(), value.strip().strip('"').strip("'"))
