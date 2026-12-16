import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';

/// Never include response bodies, credentials or exception messages in logs.
void reportUnexpected(String operation, Object error, StackTrace stack) {
  if (kDebugMode) {
    debugPrintStack(
      label: '$operation failed (${error.runtimeType})',
      stackTrace: stack,
    );
  }
  developer.log(
    '$operation failed (${error.runtimeType})',
    name: 'd8sleep',
    level: 1000,
    stackTrace: stack,
  );
}
