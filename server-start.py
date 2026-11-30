"""Run the Windows-managed server and log failures before its logger is ready."""

import runpy
import sys
import traceback
from pathlib import Path


if __name__ == '__main__':
    root = Path(__file__).resolve().parent
    original_stderr = sys.stderr
    try:
        runpy.run_path(str(root / 'server.py'), run_name='__main__')
    except Exception:
        if sys.stderr is not original_stderr:
            raise
        try:
            with (root / '.d8sleep-server-error.log').open('a', encoding='utf-8', errors='backslashreplace') as output:
                traceback.print_exc(file=output)
        except OSError:
            # Retain the normal traceback if the error log is unavailable.
            raise
        raise SystemExit(1)
