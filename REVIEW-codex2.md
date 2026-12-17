# d8sleep review · 17 December 2026

Reviewed through 10239ce on Windows. Reviewed 5698a62. Dart analysis passed and all 43 Flutter tests passed with fake services. Native plugin linking reported a Windows symlink restriction. No running Flutter app was attached. Android and iOS were not tested.

## 1. Layout and architecture

- **Important · d8sleep · lib/controllers/dashboard_controller.dart:44,57.** A view can dispatch a delayed Apply after selection changes. Keep the invariant in the controller for every caller. Fixed.

## 2. Repetition and reuse

- **Nit · d8sleep · lib/controllers/dashboard_controller.dart:45,87,118.** Selection, polling and disconnect can each invalidate a preview. Keep cancellation before the existing notification to avoid reentrant updates.

## 3. Object-oriented design

- **Important · d8sleep · lib/controllers/dashboard_controller.dart:32,50.** Public pending state let callers bypass notifications. Replaced it with a private field and read-only getter. Late previews after sign-out are ignored.

## 4. Overall quality

- **Pre-existing · d8sleep · test/controller_test.dart:43.** Matching the number alone does not establish side ownership. Added a two-side fake Pod assertion with zero writes.

## 5. Risk checks

- **Important · d8sleep · lib/controllers/dashboard_controller.dart:44,86.** An explicit side switch or changed reading could carry a command across sides. Clear the pending value in both cases. Fixed. PodSession still checks membership and disposal at lib/services/pod_session.dart:100.

## 6. Bugs, legacy paths and coverage

- **Pre-existing · d8sleep · pubspec.yaml:10.** Windows plugin linking requires symlink capability. Use the existing lockfile for analysis and tests. Validate native builds separately before release.

## 7. Prioritized hardening

- **Important · d8sleep · lib/controllers/dashboard_controller.dart:57.** Keep the wrong-side test in CI. Without it, delayed callbacks could dispatch a device command to the wrong side. Fixed.
