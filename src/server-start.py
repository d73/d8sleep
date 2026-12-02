"""Run the Windows-managed server and log failures before its logger is ready."""

import runpy
import sys
import traceback
from pathlib import Path


if __name__ == '__main__':
    # Absolute script entry point lets the launcher identify this checkout's PID.
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from src.config import log_directory, migrate_server_layout

    original_stderr = sys.stderr
    try:
        runpy.run_module('src.server', run_name='__main__')
    except Exception:
        if sys.stderr is not original_stderr:
            raise
        try:
            notices = migrate_server_layout()
            logs = log_directory()
            logs.mkdir(parents=True, exist_ok=True)
            with (logs / 'd8sleep-server-error.log').open('a', encoding='utf-8', errors='backslashreplace') as output:
                for notice in notices:
                    print(notice, file=output)
                traceback.print_exc(file=output)
        except OSError:
            # Retain the normal traceback if the error log is unavailable.
            raise
        raise SystemExit(1)
