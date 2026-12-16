package com.d73.d8sleep

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    private fun sessionKey(create: Boolean): SecretKey {
        val alias = "com.d73.d8sleep.session.v1"
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        check(create)
        val spec = KeyGenParameterSpec.Builder(alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            .apply { init(spec) }.generateKey()
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "d8sleep/session")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "folder" -> result.success(noBackupFilesDir.absolutePath)
                        "seal" -> {
                            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                            cipher.init(Cipher.ENCRYPT_MODE, sessionKey(true))
                            check(cipher.iv.size == 12)
                            result.success(cipher.iv + cipher.doFinal(call.arguments as ByteArray))
                        }
                        "open" -> {
                            val data = call.arguments as ByteArray
                            require(data.size >= 28)
                            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                            cipher.init(Cipher.DECRYPT_MODE, sessionKey(false), GCMParameterSpec(128, data, 0, 12))
                            result.success(cipher.doFinal(data, 12, data.size - 12))
                        }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) {
                    result.error("session", "Session protection unavailable.", null)
                }
            }
    }
}
