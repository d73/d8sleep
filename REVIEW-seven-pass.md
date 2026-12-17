# Seven-pass review of ff89293

## 1. Layout
- Pre-existing · lib/screens/dashboard.dart:253,264,300. Slider and confirmation callbacks both dispatch changes. Keep validation in the controller so neither callback bypasses it.

## 2. Reuse
- Nit · lib/controllers/dashboard_controller.dart:49,55. Clearing a preview in two places could diverge. Keep using preview(null) for cancellation and successful apply.

## 3. Object design
- Pre-existing · lib/controllers/dashboard_controller.dart:32. A public pending field allows updates without notification. Prefer controller-owned mutations and a read-only getter.

## 4. Quality
- Important · lib/controllers/dashboard_controller.dart:54. A late completion for level 1 clears a newer preview of 3. Require equality with the pending level.

## 5. Risk
- Important · lib/controllers/dashboard_controller.dart:54. A stale callback could dispatch a different device command. Fixed before any preview clear or write. Reproduced at controller level with a fake Pod.

## 6. Bugs and coverage
- Pre-existing · test/controller_test.dart:43. Added assertions for retained preview and zero writes. The widget normally prevents side selection during preview. No device or account used.

## 7. Hardening
- Important · lib/controllers/dashboard_controller.dart:54. Reject stale device changes first (fixed). Retain fake-Pod coverage, then run Flutter analysis and device-free tests in CI. All 43 tests and analysis passed here. Offline pub setup reported missing Windows symlink support. Native builds, Android, iOS and hardware validation remain open. pubspec.lock tracks app dependencies.

### Combined verification
- Important · lib/controllers/dashboard_controller.dart:45,86. Codex2 also cleared previews on explicit or implicit side changes and made pending read-only. Verified the combined controller at d9647a8 with all 43 tests passing and clean Flutter analysis.
