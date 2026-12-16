import 'package:flutter/widgets.dart';
import 'app.dart';
import 'services/storage.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(SleepApp(storage: await Storage.open()));
}
