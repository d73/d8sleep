// Flutter supplies the build name from pubspec.yaml.
const buildName = String.fromEnvironment('FLUTTER_BUILD_NAME');
final versionLabel = 'Version ${buildName.replaceFirst(RegExp(r'\.0$'), '')}';
