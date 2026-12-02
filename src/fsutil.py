import json
import os
import tempfile
from pathlib import Path


def atomic_write_json(path, data, *, trailing_newline=False, **dump_kwargs):
    """Write UTF-8 JSON via a temporary file beside the destination."""
    path = Path(path)
    handle, temp = tempfile.mkstemp(dir=path.parent, suffix='.tmp')
    try:
        with os.fdopen(handle, 'w', encoding='utf-8') as out:
            json.dump(data, out, **dump_kwargs)
            if trailing_newline:
                out.write('\n')
        os.replace(temp, path)
    except BaseException:
        try:
            os.unlink(temp)
        except OSError:
            pass
        raise
