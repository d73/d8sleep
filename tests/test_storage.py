import io
import json
import os
import stat
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import Mock, patch

from src import config, pod, server
from src.eight import CLIENT_ID, CLIENT_SECRET, EightClient


REPO = Path(__file__).resolve().parents[1]
PORT_CASES = Path(__file__).parent / 'fixtures' / 'storage-ports.json'
LEGACY = b'\xef\xbb\xbfport="\'9_011\'"\nPORT=0\neight_email=fixture\nEIGHT_EMAIL=duplicate\nEIGHT_PASSWORD=fixture\n'


class StorageTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.prefs = self.root / 'config/prefs.json'
        self.idle = self.root / 'config/idle.json'
        self.secrets = self.root / config.CREDENTIALS
        self.server_config = self.root / config.SERVER_CONFIG
        self.legacy = self.root / 'config/.env'
        for context in (
            patch.object(config, 'ROOT', self.root),
            patch.object(server, 'PREFS_PATH', self.prefs),
            patch.object(server, 'IDLE_PATH', self.idle),
            patch.dict(os.environ, {}, clear=True),
        ):
            context.start()
            self.addCleanup(context.stop)
        self.warn = Mock()

    def write(self, path, data):
        path = self.root / path
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data if isinstance(data, bytes) else data.encode('utf-8'))
        return path

    def test_shared_port_cases(self):
        inputs = {'serverJson': 'config/server.json', 'legacyConfigEnv': 'config/.env', 'legacyRootEnv': '.env'}
        for fixture in json.loads(PORT_CASES.read_text(encoding='utf-8')):
            with self.subTest(case=fixture['name']):
                for key, relative in inputs.items():
                    (self.root / relative).unlink(missing_ok=True)
                    if key in fixture:
                        self.write(relative, fixture[key])
                env = {'PORT': fixture['processPort']} if 'processPort' in fixture else {}
                with patch.dict(os.environ, env, clear=True):
                    if 'error' in fixture:
                        with self.assertRaises(ValueError) as error:
                            config.resolve_port()
                        self.assertEqual(str(error.exception), fixture['error'])
                    else:
                        self.assertEqual(config.resolve_port(), fixture['port'])

    def test_fresh_checkout_and_examples(self):
        self.assertEqual(config.migrate_dotenv(), [])
        self.assertEqual(config.migrate_setting('prefs.json', server.clean_prefs), [])
        self.assertEqual(config.migrate_setting('idle.json', server.clean_idle), [])
        self.assertEqual(config.resolve_port(), 8787)
        self.assertEqual(config.load_credentials(warn=self.warn), {})
        self.assertEqual(server.load_prefs(), server.DEFAULT_PREFS)
        self.assertEqual(server.load_idle(), {'minutes': 0})
        self.assertEqual(list(self.root.iterdir()), [])
        examples = REPO / 'config/examples'
        prefs = json.loads((examples / 'prefs.json').read_text(encoding='utf-8'))
        self.assertEqual(prefs, server.DEFAULT_PREFS)
        self.assertEqual(server.clean_prefs(prefs), prefs)
        idle = json.loads((examples / 'idle.json').read_text(encoding='utf-8'))
        self.assertEqual(server.clean_idle(idle), {'minutes': 0})
        self.assertIsNone(config.port_from_json((examples / 'server.json').read_bytes()))
        entries = config.dotenv_entries((examples / 'credentials.example').read_bytes(), strict=True)
        self.assertEqual(config.dotenv_values(entries), {'EIGHT_EMAIL': '', 'EIGHT_PASSWORD': ''})

    def test_legacy_cli_file_fallback_without_environment_writes(self):
        self.write('.env', LEGACY)
        with patch.dict(os.environ, {'EIGHT_EMAIL': 'inherited-value', 'EIGHT_INHERITED': 'also-inherited'}):
            before = dict(os.environ)
            values = config.load_credentials(warn=self.warn)
            self.assertEqual(values, {'EIGHT_EMAIL': 'fixture', 'EIGHT_PASSWORD': 'fixture'})
            self.assertEqual(dict(os.environ), before)
            self.warn.assert_called_once()
            warning = self.warn.call_args.args[0]
            self.assertIn(str(self.root / '.env'), warning)
            self.assertNotIn('inherited-value', warning)
            self.assertNotIn('also-inherited', warning)
            self.assertEqual(config.child_environment(), {})
        with patch.object(pod, 'EightClient') as client, redirect_stdout(io.StringIO()):
            client.return_value.discover.return_value = {}
            client.return_value.status.return_value = []
            self.assertEqual(pod.main(['status']), 0)
        client.assert_called_once_with('fixture', 'fixture', client_id=None, client_secret=None)

    def test_exclusive_split_restarts_and_accepts_canonical_edit(self):
        self.write(self.legacy, LEGACY)
        notices = config.migrate_dotenv()
        self.assertEqual(len(notices), 2)
        self.assertEqual(self.legacy.read_bytes(), LEGACY)
        self.assertEqual(config.read_server_port(), 9011)
        self.assertEqual(config.resolve_port(), 9011)
        self.assertEqual(config.load_credentials(warn=self.warn), {'EIGHT_EMAIL': 'fixture', 'EIGHT_PASSWORD': 'fixture'})
        self.assertNotIn(b'PORT=', self.secrets.read_bytes().upper())
        if os.name != 'nt':
            self.assertEqual(stat.S_IMODE(self.secrets.stat().st_mode), 0o600)
        self.assertEqual(config.migrate_dotenv(), [])
        edited = b'EIGHT_EMAIL=changed-fixture\nEIGHT_PASSWORD=fixture\n'
        self.write(self.secrets, edited)
        self.assertIn(str(self.secrets), config.migrate_dotenv()[0])
        self.assertEqual(self.secrets.read_bytes(), edited)
        self.assertEqual(self.legacy.read_bytes(), LEGACY)
        self.assertEqual(config.load_credentials(warn=self.warn)['EIGHT_EMAIL'], 'changed-fixture')
        self.write(self.server_config, '{"port": 9012}')
        self.assertIn(str(self.server_config), config.migrate_dotenv()[0])
        self.assertEqual(config.resolve_port(), 9012)

    def test_partial_publish_preserves_source_and_can_retry(self):
        self.write(self.legacy, LEGACY)
        actual_publish = config.publish_new

        def interrupt(path, *args, **kwargs):
            if path == self.secrets:
                raise OSError('simulated interruption')
            return actual_publish(path, *args, **kwargs)

        with patch.object(config, 'publish_new', side_effect=interrupt):
            self.assertIn('Could not migrate', config.migrate_dotenv()[-1])
        self.assertEqual(config.read_server_port(), 9011)
        self.assertFalse(self.secrets.exists())
        self.assertEqual(self.legacy.read_bytes(), LEGACY)
        self.assertEqual(len(config.migrate_dotenv()), 1)
        self.assertTrue(self.secrets.exists())

    def test_concurrent_starts_keep_each_destination_and_original(self):
        self.write(self.legacy, LEGACY)
        with ThreadPoolExecutor(max_workers=4) as pool:
            notices = list(pool.map(lambda _: config.migrate_dotenv(), range(12)))
        self.assertEqual(sum(map(len, notices)), 2, notices)
        self.assertEqual(config.read_server_port(), 9011)
        self.assertEqual(self.legacy.read_bytes(), LEGACY)
        self.assertEqual(config.load_credentials(warn=self.warn)['EIGHT_EMAIL'], 'fixture')
        self.assertEqual(list(self.secrets.parent.iterdir()), [self.secrets])

    def test_bad_legacy_inputs_never_publish_or_diagnose_values(self):
        for raw in (b'PORT=0\nEIGHT_EMAIL=sample-input\n', b'OTHER=sample-input\n',
                    b'EIGHT_EMAIL=sample-input\nmalformed', b'\xffsample-input'):
            with self.subTest(length=len(raw)):
                self.write(self.legacy, raw)
                self.assertIn('Could not migrate', config.migrate_dotenv()[0])
                self.assertNotIn('sample-input', '\n'.join(config.migrate_dotenv()))
                self.assertFalse(self.secrets.exists())
                self.assertFalse(self.server_config.exists())
                self.assertEqual(self.legacy.read_bytes(), raw)

    def test_conflicting_destination_holds_the_split(self):
        self.write(self.legacy, LEGACY)
        self.write(self.secrets, 'EIGHT_EMAIL=edited-sample\n')
        self.assertIn('credentials differ', config.migrate_dotenv()[0])
        self.assertFalse(self.server_config.exists())
        self.assertEqual(self.secrets.read_bytes(), b'EIGHT_EMAIL=edited-sample\n')

    def test_redirected_destination_holds_the_split(self):
        self.write(self.legacy, LEGACY)
        self.secrets.parent.mkdir()
        target = self.write('other.env', 'EIGHT_EMAIL=other-sample\n')
        try:
            self.secrets.symlink_to(target)
        except OSError:
            self.skipTest('Creating symbolic links is unavailable')
        self.assertIn('Could not migrate', config.migrate_dotenv()[0])
        self.assertFalse(self.server_config.exists())
        self.assertEqual(config.load_credentials(warn=self.warn), {})
        self.assertEqual(target.read_bytes(), b'EIGHT_EMAIL=other-sample\n')

    def test_chart_and_idle_migration_with_reader_save_and_restart(self):
        old_prefs = self.write('data/prefs.json', '{"order":["hrv"],"active":["hrv"]}')
        old_idle = self.write('data/idle.json', '{"minutes":15}')
        for name, validate in (('prefs.json', server.clean_prefs), ('idle.json', server.clean_idle)):
            self.assertEqual(len(config.migrate_setting(name, validate)), 1)
            self.assertEqual(config.migrate_setting(name, validate), [])
        self.assertEqual(server.load_prefs()['order'][0], 'hrv')
        self.assertEqual(server.load_idle(), {'minutes': 15})
        server.save_idle({'minutes': 29})
        server.save_settings(self.prefs, server.clean_prefs({'colors': {'hrv': '#123456'}}))
        with patch.object(server, '_idle_cache', None):
            config.migrate_setting('idle.json', server.clean_idle)
            config.migrate_setting('prefs.json', server.clean_prefs)
            self.assertEqual(server.load_idle(), {'minutes': 29})
            self.assertEqual(server.load_prefs()['colors']['hrv'], '#123456')
        self.assertEqual(old_idle.read_bytes(), b'{"minutes":15}')
        self.assertEqual(old_prefs.read_bytes(), b'{"order":["hrv"],"active":["hrv"]}')

    def test_unknown_legacy_setting_stays_out_of_canonical_files(self):
        legacy = self.write('data/idle.json', '{"minutes":15,"unrecognized":"fixture"}')
        self.assertIn('Could not migrate', config.migrate_setting('idle.json', server.clean_idle)[0])
        self.assertFalse(self.idle.exists())
        self.assertTrue(legacy.exists())

    def test_server_start_hands_credentials_and_port_directly_to_readers(self):
        self.write(self.legacy, LEGACY + b'EIGHT_CLIENT_ID=fixture-id\nEIGHT_CLIENT_SECRET=fixture-client\n')
        with (
            patch.object(server, 'client', None),
            patch.object(server, 'IdleServer') as httpd,
            patch.object(server, 'EightClient') as client,
            patch.dict(os.environ, {'EIGHT_CLIENT_ID': 'inherited-id', 'PORT': '9002'}),
            redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()) as stderr,
        ):
            before = dict(os.environ)
            server.main()
            self.assertEqual(dict(os.environ), before)
        httpd.assert_called_once()
        self.assertEqual(httpd.call_args.args[0], ('0.0.0.0', 9002))
        client.assert_called_once_with('fixture', 'fixture', archive_dir=server.SESSIONS_PATH,
                                       client_id='fixture-id', client_secret='fixture-client')
        self.assertIn(str(self.secrets), stderr.getvalue())
        self.assertNotIn('inherited-id', stderr.getvalue())

    def test_invalid_port_stops_before_migration_or_bind(self):
        self.write(self.legacy, LEGACY)
        with patch.dict(os.environ, {'PORT': '0'}), patch.object(server, 'IdleServer') as httpd:
            with redirect_stderr(io.StringIO()) as errors, self.assertRaises(SystemExit) as exc:
                server.main()
            self.assertEqual(exc.exception.code, 1)
            self.assertEqual(errors.getvalue().strip(), 'Set PORT to a number from 1 to 65535.')
        httpd.assert_not_called()
        self.assertFalse(self.secrets.exists())

    def test_client_defaults_and_overrides_apply_when_refreshing(self):
        with patch.dict(os.environ, {'EIGHT_CLIENT_ID': 'wrong-id', 'EIGHT_CLIENT_SECRET': 'wrong-secret'}):
            for options, expected in (({}, (CLIENT_ID, CLIENT_SECRET)),
                                      ({'client_id': 'fixture-id', 'client_secret': 'fixture-secret'},
                                       ('fixture-id', 'fixture-secret'))):
                transport = Mock(return_value={'access_token': 'fixture-token', 'expires_in': 3600})
                client = EightClient('fixture', 'fixture', transport=transport, **options)
                client.authenticate()
                client.expires = 0
                client.authenticate()
                self.assertEqual(transport.call_count, 2)
                for call in transport.call_args_list:
                    payload = call.args[2]
                    self.assertEqual((payload['client_id'], payload['client_secret']), expected)
