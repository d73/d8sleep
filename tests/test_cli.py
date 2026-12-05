import contextlib
import io
import os
import unittest
from unittest.mock import patch
from src import pod
from src.eight import ApiError

class FakeClient:
    def __init__(self, *args):
        self.calls = []
    def discover(self): return {'left':'id1', 'right':'id2'}
    def set_level(self, side, level): self.calls.append(('level',side,level))
    def set_power(self, side, on): self.calls.append(('power',side,on))
    def status(self):
        return [{'side':'left', 'power':True, 'current':60, 'target':100},
                {'side':'right', 'power':False, 'current':None, 'target':-15}]

class CliTests(unittest.TestCase):
    def setUp(self):
        self.client = FakeClient()
        self.factory = patch('src.pod.EightClient', return_value=self.client)
        self.factory.start()
        load_credentials = patch('src.pod.load_credentials', return_value={
            'EIGHT_EMAIL': 'test', 'EIGHT_PASSWORD': 'test',
        })
        load_credentials.start()
        self.addCleanup(load_credentials.stop)
        self.stdout = io.StringIO()
        self.output = contextlib.redirect_stdout(self.stdout); self.output.__enter__()
        self.stderr = io.StringIO()
        self.errors = contextlib.redirect_stderr(self.stderr); self.errors.__enter__()
    def tearDown(self):
        self.errors.__exit__(None,None,None); self.output.__exit__(None,None,None)
        self.factory.stop()
    def test_set_maps_scale_and_side(self):
        self.assertEqual(pod.main(['left','-5']),0)
        self.assertEqual(self.client.calls,[('power','left',True),('level','left',-50)])
    def test_on_and_off(self):
        self.assertEqual(pod.main(['right','on']),0)
        self.assertEqual(pod.main(['left','off']),0)
        self.assertEqual(self.client.calls,[('power','right',True),('power','left',False)])

    def test_bare_off_targets_every_discovered_side(self):
        self.assertEqual(pod.main(['off']), 0)
        self.assertEqual(self.client.calls, [('power', 'left', False), ('power', 'right', False)])
        self.assertEqual(self.stdout.getvalue(), 'left: off\nright: off\n')

    def test_bare_off_targets_a_solo_side(self):
        with patch.object(self.client, 'discover', return_value={'solo': 'id3'}):
            self.assertEqual(pod.main(['off']), 0)
        self.assertEqual(self.client.calls, [('power', 'solo', False)])

    def test_explicit_off_targets_only_the_requested_side(self):
        for side, sides in (('left', {'left': 'id1', 'right': 'id2'}),
                            ('right', {'left': 'id1', 'right': 'id2'}),
                            ('solo', {'solo': 'id3'})):
            with self.subTest(side=side), patch.object(self.client, 'discover', return_value=sides):
                self.client.calls.clear()
                self.assertEqual(pod.main([side, 'off']), 0)
                self.assertEqual(self.client.calls, [('power', side, False)])

    def test_bare_off_fails_when_no_sides_are_discovered(self):
        with patch.object(self.client, 'discover', return_value={}):
            self.assertEqual(pod.main(['off']), 1)
        self.assertEqual(self.client.calls, [])
        self.assertIn('No Pod sides discovered.', self.stderr.getvalue())

    def test_bare_off_continues_after_a_failed_request(self):
        with patch.object(self.client, 'set_power', side_effect=[ApiError('unavailable'), None]) as set_power:
            self.assertEqual(pod.main(['off']), 1)
        self.assertEqual([call.args for call in set_power.call_args_list], [('left', False), ('right', False)])
        self.assertEqual(self.stdout.getvalue(), 'right: off\n')
        self.assertIn('left: turn-off request failed: unavailable', self.stderr.getvalue())

    def test_status_shows_all_sides_and_unavailable_values(self):
        self.assertEqual(pod.main(['status']), 0)
        self.assertEqual(self.stdout.getvalue(),
                         'left: on 6/10 (current/target)\nright: off ?/-1.5 (current/target)\n')
        self.assertEqual(self.client.calls, [])
    def test_status_can_filter_and_reject_unavailable_side(self):
        self.assertEqual(pod.main(['left', 'status']), 0)
        self.assertEqual(self.stdout.getvalue(), 'left: on 6/10 (current/target)\n')
        self.assertEqual(pod.main(['solo', 'status']), 1)
    def test_no_arguments_show_status_before_usage(self):
        with patch('src.pod.sys.argv', ['pod']), contextlib.redirect_stderr(self.stdout):
            with self.assertRaises(SystemExit) as exc:
                pod.main()
        self.assertEqual(exc.exception.code, 2)
        self.assertEqual(self.stdout.getvalue(),
                         'left: on 6/10 (current/target)\n'
                         'right: off ?/-1.5 (current/target)\n'
                         'usage: pod [left|right|solo] {on,off,LEVEL,status} [ui]\n'
                         '       pod ui\n'
                         'pod: error: missing action: on, off, status, ui or a LEVEL from -10 to 10\n')
        self.assertEqual(self.client.calls, [])

    def test_bounds_and_missing_side_do_not_write(self):
        with self.assertRaises(SystemExit): pod.main(['left','11'])
        self.assertEqual(pod.main(['0']),1)
        self.assertEqual(pod.main(['solo','off']),1)
        self.assertEqual(self.client.calls,[])
    def test_consistent_positional_grammar(self):
        for bad in (['left'], ['left','on','3'], ['left','1','2'], ['left','hot'], ['left','set','5'], ['--side','left','on']):
            with self.assertRaises(SystemExit): pod.main(bad)
        self.assertEqual(self.client.calls,[])
        self.assertEqual(pod.main(['left','+3']),0)
        self.assertEqual(self.client.calls,[('power','left',True),('level','left',30)])
    def test_power_failure_stops_level_change(self):
        self.client.set_power = lambda *_: (_ for _ in ()).throw(ApiError('unavailable'))
        self.assertEqual(pod.main(['left', '-5']), 1)
        self.assertEqual(self.client.calls, [])
    def test_level_failure_follows_successful_power_request(self):
        self.client.set_level = lambda *_: (_ for _ in ()).throw(ApiError('unavailable'))
        self.assertEqual(pod.main(['left', '-5']), 1)
        self.assertEqual(self.client.calls, [('power', 'left', True)])
    def test_api_errors_return_nonzero(self):
        self.client.set_power = lambda *_: (_ for _ in ()).throw(ApiError('unavailable'))
        self.assertEqual(pod.main(['left','off']),1)

    def test_ui_combines_with_a_pod_action_in_any_position(self):
        for args in (['ui', 'left', '-5'], ['left', 'ui', '-5'], ['left', '-5', 'ui']):
            with self.subTest(args=args), patch('src.pod.open_ui') as open_ui:
                self.client.calls.clear()

                def check_action_completed():
                    self.assertEqual(self.client.calls, [('power', 'left', True), ('level', 'left', -50)])
                    return 0

                open_ui.side_effect = check_action_completed
                self.assertEqual(pod.main(args), 0)
                open_ui.assert_called_once_with()

    def test_ui_only_skips_the_pod_and_invalid_commands_skip_ui(self):
        with patch('src.pod.load_credentials') as load_credentials, patch('src.pod.open_ui', return_value=0) as open_ui:
            self.assertEqual(pod.main(['ui']), 0)
            for args in (['left', 'ui'], ['ui', 'ui'], ['ui', 'left', '11']):
                with self.subTest(args=args), self.assertRaises(SystemExit):
                    pod.main(args)
            open_ui.assert_called_once_with()
            load_credentials.assert_not_called()

    def test_open_ui_runs_powershell_in_a_hidden_process(self):
        with (
            patch('src.pod.sys.platform', 'win32'),
            patch('src.pod.subprocess.CREATE_NO_WINDOW', 0x08000000, create=True),
            patch('src.pod.subprocess.run') as run,
            patch.dict(os.environ, {'EIGHT_PASSWORD': 'inherited fixture', 'KEEP_ME': 'yes'}, clear=True),
        ):
            run.return_value.returncode = 0
            self.assertEqual(pod.open_ui(), 0)
        run.assert_called_once_with([
            'powershell.exe', '-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass',
            '-File', str(pod.ROOT / 'scripts' / 'app-control.ps1'), 'ui',
        ], creationflags=0x08000000, env={'KEEP_ME': 'yes'})

    def test_combined_command_reports_either_failure(self):
        with patch('src.pod.open_ui', return_value=2) as open_ui:
            self.assertEqual(pod.main(['status', 'ui']), 2)
            open_ui.assert_called_once_with()
        with patch('src.pod.open_ui', return_value=0) as open_ui:
            self.assertEqual(pod.main(['solo', 'status', 'ui']), 1)
            open_ui.assert_called_once_with()

if __name__ == '__main__': unittest.main()
