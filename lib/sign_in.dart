import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import 'eight_api.dart';
import 'pod_session.dart';

class SignInPage extends StatefulWidget {
  const SignInPage({
    super.key,
    required this.clientFactory,
    required this.onConnected,
  });
  final http.Client Function()? clientFactory;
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
  bool transferred = false;
  String? error;

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    if (!transferred) api.close();
    super.dispose();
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
        final auth = api.signIn(email.text, password.text);
        password.clear();
        devices = await auth;
        if (!mounted || devices > 1) return;
      }
      final pod = await api.read(index);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      transferred = true;
      widget.onConnected(PodSession(api, index + 1, pod));
    } on PodError catch (e) {
      error = e.message;
    } catch (_) {
      error = 'Could not connect to your Pod.';
    } finally {
      if (mounted && !transferred) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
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
                      decoration: const InputDecoration(labelText: 'Email'),
                    ),
                    TextField(
                      controller: password,
                      enabled: !busy,
                      autocorrect: false,
                      enableSuggestions: false,
                      obscureText: true,
                      onSubmitted: (_) => connect(),
                      decoration: const InputDecoration(labelText: 'Password'),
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
