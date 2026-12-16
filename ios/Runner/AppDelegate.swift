import CryptoKit
import Security
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "D8SleepSession") else { return }
    let channel = FlutterMethodChannel(name: "d8sleep/session", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, reply in
      do {
        if call.method == "folder" {
          let url = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
          reply(url.path)
          return
        }
        guard let input = call.arguments as? FlutterStandardTypedData else {
          reply(FlutterMethodNotImplemented)
          return
        }
        let key = try Self.sessionKey(create: call.method == "seal")
        let data: Data
        if call.method == "seal" {
          guard let sealed = try AES.GCM.seal(input.data, using: key).combined else {
            throw CocoaError(.fileWriteUnknown)
          }
          data = sealed
        } else if call.method == "open" {
          data = try AES.GCM.open(AES.GCM.SealedBox(combined: input.data), using: key)
        } else {
          reply(FlutterMethodNotImplemented)
          return
        }
        reply(FlutterStandardTypedData(bytes: data))
      } catch {
        reply(FlutterError(code: "session", message: "Session protection unavailable.", details: nil))
      }
    }
  }

  private static func sessionKey(create: Bool) throws -> SymmetricKey {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.d73.d8sleep.session",
      kSecAttrAccount as String: "v1",
      kSecReturnData as String: true,
    ]
    var value: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &value)
    if status == errSecSuccess, let bytes = value as? Data { return SymmetricKey(data: bytes) }
    guard create && status == errSecItemNotFound else { throw CocoaError(.fileReadUnknown) }
    let key = SymmetricKey(size: .bits256)
    query.removeValue(forKey: kSecReturnData as String)
    query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    query[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
    guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
    return key
  }
}
