import 'package:material_ui/material_ui.dart';
import '../controllers/auth_controller.dart';
import '../services/auth_service.dart';
import '../services/pod_session.dart';
import '../services/storage.dart';
import '../version.dart';

class SignInPage extends StatefulWidget {
  const SignInPage({
    super.key,
    required this.createAuth,
    required this.restore,
    required this.storage,
    required this.stay,
    required this.idleSignedOut,
    required this.onStay,
    required this.onConnected,
  });
  final AuthService Function() createAuth;
  final Storage storage;
  final bool restore, stay;
  final bool idleSignedOut;
  final ValueChanged<bool> onStay;
  final ValueChanged<PodSession> onConnected;
  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  final email = TextEditingController();
  final password = TextEditingController();
  late final AuthController controller;

  @override
  void initState() {
    super.initState();
    controller = AuthController(
      widget.createAuth(),
      onStay: widget.onStay,
      onConnected: widget.onConnected,
      onSaveFailure: () {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not save this login. You will need to sign in next time.',
            ),
          ),
        );
      },
    );
    if (widget.restore) controller.restore(widget.stay);
    controller.addListener(_refresh);
  }

  void _refresh() => setState(() {});

  void retrySavedLogin() {
    password.clear();
    controller.restore(widget.stay);
  }

  void connect() {
    if (controller.busy || ModalRoute.of(context)?.isCurrent != true) return;
    controller.connect(email.text, password.text, widget.stay);
    password.clear();
  }

  @override
  void dispose() {
    controller.dispose();
    email.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => controller.loading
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
                        if (controller.devices == 0) ...[
                          const Text(
                            'Sign in directly to Eight Sleep. Your password is not saved.',
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: email,
                            enabled: !controller.busy,
                            autocorrect: false,
                            keyboardType: TextInputType.emailAddress,
                            textInputAction: TextInputAction.next,
                            decoration: const InputDecoration(
                              labelText: 'Email',
                            ),
                          ),
                          TextField(
                            controller: password,
                            enabled: !controller.busy,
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
                            onChanged: controller.busy
                                ? null
                                : controller.changeStay,
                          ),
                        ] else if (controller.devices > 1) ...[
                          const Text(
                            'Choose a Pod in the order returned by your account.',
                          ),
                          DropdownButton<int>(
                            value: controller.index,
                            items: [
                              for (var i = 0; i < controller.devices; i++)
                                DropdownMenuItem(
                                  value: i,
                                  child: Text('Pod ${i + 1}'),
                                ),
                            ],
                            onChanged: controller.busy
                                ? null
                                : (i) => controller.select(i!),
                          ),
                        ],
                        if (controller.busy)
                          const Padding(
                            padding: EdgeInsets.only(top: 16),
                            child: LinearProgressIndicator(),
                          ),
                        if (controller.error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(
                              controller.error!,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  actions: [
                    if (controller.hasSavedLogin && widget.stay)
                      TextButton(
                        onPressed: controller.busy ? null : retrySavedLogin,
                        child: const Text('Retry saved login'),
                      ),
                    if (controller.devices > 0)
                      TextButton(
                        onPressed: controller.busy ? null : controller.back,
                        child: const Text('Back'),
                      ),
                    FilledButton(
                      onPressed: controller.busy ? null : connect,
                      child: Text(
                        controller.devices == 0 ? 'Sign in' : 'Connect',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
}
