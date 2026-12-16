#include <windows.h>
#include <wincrypt.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

// Protect the refresh file for the current Windows user, never machine-wide.
void RegisterSessionCrypto(flutter::BinaryMessenger* messenger) {
  using Value = flutter::EncodableValue;
  using Bytes = std::vector<uint8_t>;
  flutter::MethodChannel<Value> channel(
      messenger, "d8sleep/session", &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([](const auto& call, auto result) {
    const bool seal = call.method_name() == "seal";
    if (!seal && call.method_name() != "open") {
      result->NotImplemented();
      return;
    }
    const auto* bytes = std::get_if<Bytes>(call.arguments());
    if (!bytes || bytes->empty() || bytes->size() > 1048576) {
      result->Error("invalid", "Invalid session data.");
      return;
    }
    DATA_BLOB input{static_cast<DWORD>(bytes->size()), const_cast<BYTE*>(bytes->data())};
    DATA_BLOB output{};
    const BOOL ok = seal
        ? CryptProtectData(&input, L"d8sleep", nullptr, nullptr, nullptr,
                           CRYPTPROTECT_UI_FORBIDDEN, &output)
        : CryptUnprotectData(&input, nullptr, nullptr, nullptr, nullptr,
                             CRYPTPROTECT_UI_FORBIDDEN, &output);
    if (!ok) {
      result->Error("session", "Session protection unavailable.");
      return;
    }
    result->Success(Value(Bytes(output.pbData, output.pbData + output.cbData)));
    SecureZeroMemory(output.pbData, output.cbData);
    LocalFree(output.pbData);
  });
}
