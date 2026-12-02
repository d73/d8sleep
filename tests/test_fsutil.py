import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from src import config
from src import fsutil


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

    def test_canonical_env_wins_over_legacy(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'config').mkdir()
            (root / 'config' / '.env').write_text('PORT=8789\n', encoding='utf-8')
            (root / '.env').write_text('PORT=8788\n', encoding='utf-8')
            with patch.object(config, 'ROOT', root), patch.dict(os.environ, {}, clear=True):
                config.load_env()
                self.assertEqual(os.environ['PORT'], '8789')

    def test_migration_moves_old_only_files_and_keeps_conflicts(self):
        for state in ('old only', 'both', 'neither'):
            with self.subTest(state=state), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                archive = f'd8sleep-server-20261130T114459081642Z-{"a" * 32}.zip'
                pending = Path(archive).with_suffix('.pending').name
                pairs = (
                    (root / '.env', root / 'config' / '.env'),
                    (root / '.d8sleep-server.log', root / 'data' / 'logs' / 'd8sleep-server.log'),
                    (root / '.d8sleep-server-error.log', root / 'data' / 'logs' / 'd8sleep-server-error.log'),
                    (root / 'logs' / archive, root / 'data' / 'logs' / archive),
                    (root / 'logs' / pending, root / 'data' / 'logs' / pending),
                )
                if state != 'neither':
                    for source, _ in pairs:
                        source.parent.mkdir(parents=True, exist_ok=True)
                        source.write_bytes(b'legacy fixture')
                    (root / 'logs' / 'other.zip').write_bytes(b'unrelated')
                if state == 'both':
                    for _, destination in pairs:
                        destination.parent.mkdir(parents=True, exist_ok=True)
                        destination.write_bytes(b'canonical fixture')

                with patch.object(config, 'ROOT', root):
                    notices = config.migrate_server_layout()
                    self.assertEqual(config.migrate_server_layout(), [])
                if state == 'old only':
                    self.assertEqual(set(notices), {f'Moved {a} to {b}.' for a, b in pairs})
                    for source, destination in pairs:
                        self.assertFalse(source.exists())
                        self.assertEqual(destination.read_bytes(), b'legacy fixture')
                elif state == 'both':
                    self.assertEqual(notices, [])
                    for source, destination in pairs:
                        self.assertEqual(source.read_bytes(), b'legacy fixture')
                        self.assertEqual(destination.read_bytes(), b'canonical fixture')
                else:
                    self.assertEqual(notices, [])
                    self.assertEqual(list(root.iterdir()), [])
                if state != 'neither':
                    self.assertEqual((root / 'logs' / 'other.zip').read_bytes(), b'unrelated')
