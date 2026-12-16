import '../services/login_store.dart';
import '../services/history_store.dart';
import '../services/storage.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../services/eight_api.dart';
import '../services/pod_session.dart';

const versionLabel = 'Version 0.14';

class SignInPage extends StatefulWidget {
  const SignInPage({
    super.key,
    required this.clientFactory,
    required this.store,
    required this.restore,
    required this.storage,
    required this.stay,
    required this.idleSignedOut,
    required this.onStay,
    required this.onConnected,
  });
  final http.Client Function()? clientFactory;
  final LoginStore store;
  final Storage storage;
  final bool restore, stay;
  final bool idleSignedOut;
  final ValueChanged<bool> onStay;
  final ValueChanged<PodSession> onConnected;
  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  late final api = EightApi(widget.clientFactory?.call() ?? http.Client());
  final email = TextEditingController();
  final password = TextEditingController();
  int devices = 0;
  int index = 0;
  bool busy = false;
  late bool loading = widget.restore;
  bool transferred = false;
  bool hasSavedLogin = false;
  String? error;

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    if (!transferred) api.close();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (loading) restoreLogin();
  }

  Future<void> restoreLogin() async {
    final firstFrame = Future<void>.delayed(const Duration(milliseconds: 350));
    try {
      if (!widget.stay || widget.idleSignedOut) {
        // Discard records left by older versions after idle or opt-out.
        await clearSavedLogin();
        return;
      }
      final login = await widget.store.read();
      if (!mounted) return;
      if (login == null) {
        if (widget.store.expired) {
          error = 'Saved login expired after 30 days. Sign in again.';
        }
        return;
      }
      hasSavedLogin = true;
      final store = widget.store;
      api.onRotation = (token) =>
          store.save((refresh: token, device: login.device), rotation: true);
      final count = await api.resume(login.refresh);
      if (!mounted) return;
      index = api.deviceIndex(login.device);
      if (index < 0) {
        devices = count;
        index = 0;
        error = 'The saved Pod is unavailable. Confirm a Pod to continue.';
        return;
      }
      final pod = await api.read(index);
      if (!mounted) return;
      // Only successful Pod access counts as a sign-in.
      await store.save((refresh: api.refreshToken!, device: login.device));
      await firstFrame;
      if (!mounted) return;
      transferred = true;
      widget.onConnected(
        PodSession(api, index + 1, pod, archive: HistoryStore(widget.storage)),
      );
    } catch (e) {
      error = e is PodError
          ? e.message
          : 'Could not restore your session. Sign in to continue.';
      index = 0;
      api.onRotation = null;
    } finally {
      await firstFrame;
      if (mounted && !transferred) setState(() => loading = false);
    }
  }

  Future<void> clearSavedLogin() async {
    hasSavedLogin = false;
    api.onRotation = null;
    try {
      await widget.store.clear();
    } catch (_) {
      error = 'Could not delete the saved login. Check folder permissions.';
    }
  }

  Future<void> changeStay(bool? value) async {
    if (busy || value == null) return;
    widget.onStay(value);
    if (value) return;
    setState(() => busy = true);
    await clearSavedLogin();
    if (mounted) setState(() => busy = false);
  }

  void retrySavedLogin() {
    if (busy || loading || !widget.stay) return;
    password.clear();
    setState(() {
      loading = true;
      error = null;
      devices = 0;
      index = 0;
      hasSavedLogin = false;
    });
    restoreLogin();
  }

  Future<void> connect() async {
    if (busy) return;
    if (devices == 0 && (email.text.trim().isEmpty || password.text.isEmpty)) {
      setState(() => error = 'Enter your email and password.');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (devices == 0) {
        api.onRotation = null;
        // Keep the saved login until the new account and Pod are verified.
        final auth = api.signIn(email.text, password.text);
        password.clear();
        devices = await auth;
        if (!mounted || devices > 1) return;
      }
      final pod = await api.read(index);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (widget.stay) {
        final store = widget.store;
        final device = api.deviceAt(index);
        final token = api.refreshToken;
        try {
          if (token == null) throw const FormatException();
          await store.save((refresh: token, device: device));
          api.onRotation = (token) =>
              store.save((refresh: token, device: device), rotation: true);
        } catch (_) {
          if (mounted) {
            // Avoid restoring an older account if saving its replacement failed.
            widget.onStay(false);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Could not save this login. You will need to sign in next time.',
                ),
              ),
            );
          }
        }
      }
      if (!mounted) return;
      transferred = true;
      widget.onConnected(
        PodSession(api, index + 1, pod, archive: HistoryStore(widget.storage)),
      );
    } on PodError catch (e) {
      error = e.message;
    } catch (_) {
      error = 'Could not connect to your Pod.';
    } finally {
      if (mounted && !transferred) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => loading
      ? Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.bedtime_rounded,
                  size: 44,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(height: 12),
                Text(
                  'd8sleep',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  versionLabel,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 20),
                const SizedBox(width: 160, child: LinearProgressIndicator()),
                const SizedBox(height: 12),
                const Text('Loading…'),
              ],
            ),
          ),
        )
      : Scaffold(
          body: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                child: AlertDialog(
                  title: const Text('Sign in to Eight Sleep'),
                  scrollable: true,
                  content: SizedBox(
                    width: 350,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (widget.storage.notice != null)
                          SelectableText(widget.storage.notice!),
                        if (widget.idleSignedOut)
                          const Text(
                            'Signed out after inactivity. Please sign in again.',
                          ),
                        if (devices == 0) ...[
                          const Text(
                            'Sign in directly to Eight Sleep. Your password is not saved.',
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: email,
                            enabled: !busy,
                            autocorrect: false,
                            keyboardType: TextInputType.emailAddress,
                            textInputAction: TextInputAction.next,
                            decoration: const InputDecoration(
                              labelText: 'Email',
                            ),
                          ),
                          TextField(
                            controller: password,
                            enabled: !busy,
                            autocorrect: false,
                            enableSuggestions: false,
                            obscureText: true,
                            onSubmitted: (_) => connect(),
                            decoration: const InputDecoration(
                              labelText: 'Password',
                            ),
                          ),
                          const SizedBox(height: 8),
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            controlAffinity: ListTileControlAffinity.leading,
                            title: const Text('Stay logged in'),
                            value: widget.stay,
                            onChanged: busy ? null : changeStay,
                          ),
                        ] else if (devices > 1) ...[
                          const Text(
                            'Choose a Pod in the order returned by your account.',
                          ),
                          DropdownButton<int>(
                            value: index,
                            items: [
                              for (var i = 0; i < devices; i++)
                                DropdownMenuItem(
                                  value: i,
                                  child: Text('Pod ${i + 1}'),
                                ),
                            ],
                            onChanged: busy
                                ? null
                                : (i) => setState(() => index = i!),
                          ),
                        ],
                        if (busy)
                          const Padding(
                            padding: EdgeInsets.only(top: 16),
                            child: LinearProgressIndicator(),
                          ),
                        if (error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(
                              error!,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  actions: [
                    if (hasSavedLogin && widget.stay && !widget.idleSignedOut)
                      TextButton(
                        onPressed: busy ? null : retrySavedLogin,
                        child: const Text('Retry saved login'),
                      ),
                    if (devices > 0)
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                devices = 0;
                                index = 0;
                                error = null;
                              }),
                        child: const Text('Back'),
                      ),
                    FilledButton(
                      onPressed: busy ? null : connect,
                      child: Text(devices == 0 ? 'Sign in' : 'Connect'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
}
