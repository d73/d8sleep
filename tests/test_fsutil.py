import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import config
import fsutil


class AtomicWriteJsonTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / 'state.json'

    def test_default_output_has_no_trailing_newline(self):
        fsutil.atomic_write_json(self.path, {'label': 'café'})

        self.assertEqual(self.path.read_bytes(), b'{"label": "caf\\u00e9"}')

    def test_archive_output_keeps_utf8_indent_and_trailing_newline(self):
        fsutil.atomic_write_json(
            self.path, {'label': 'café'}, ensure_ascii=False, indent=2,
            allow_nan=False, trailing_newline=True,
        )

        expected = os.linesep.join(('{', '  "label": "café"', '}', '')).encode('utf-8')
        self.assertEqual(self.path.read_bytes(), expected)

    def test_serialization_failure_preserves_previous_file_and_removes_temp_file(self):
        original = b'{"score": 82}'
        self.path.write_bytes(original)

        with self.assertRaises(ValueError):
            fsutil.atomic_write_json(self.path, {'score': float('nan')}, allow_nan=False)

        self.assertEqual(self.path.read_bytes(), original)
        self.assertEqual(list(self.path.parent.iterdir()), [self.path])

    def test_replace_failure_preserves_previous_file_and_removes_temp_file(self):
        original = b'{"score": 82}'
        self.path.write_bytes(original)

        with patch.object(fsutil.os, 'replace', side_effect=OSError('replace failed')):
            with self.assertRaisesRegex(OSError, 'replace failed'):
                fsutil.atomic_write_json(self.path, {'score': 90})

        self.assertEqual(self.path.read_bytes(), original)
        self.assertEqual(list(self.path.parent.iterdir()), [self.path])


class LoadEnvTests(unittest.TestCase):
    def test_existing_environment_takes_precedence_over_dotenv(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / '.env').write_text('PORT=8787\nD8SLEEP_TEST_SETTING=from-file\n', encoding='utf-8-sig')

            with patch.object(config, 'ROOT', root), patch.dict(os.environ, {'PORT': '9000'}, clear=True):
                config.load_env()

                self.assertEqual(os.environ['PORT'], '9000')
                self.assertEqual(os.environ['D8SLEEP_TEST_SETTING'], 'from-file')
