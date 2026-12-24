package dev.orion.vision

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Where the wearer's API keys live: encrypted with a key that the Android
 * Keystore holds and never hands out (AES-256 in GCM mode, made on the
 * device at first use), the ciphertext in the app's private preferences.
 *
 * Nothing here leaves the phone: the preferences file is kept out of cloud
 * backups and device transfers (res/xml/data_extraction_rules.xml and
 * backup_rules.xml), and a copy of it would be useless without the Keystore
 * key of this installation. A value that can no longer be decrypted (the
 * Keystore key was lost, for example after a restore) reads as absent and
 * is removed, so the app asks for the key again.
 *
 * Dart reaches it over "orion/secure": read, write, delete.
 */
object SecureStore {
    private const val KEY_ALIAS = "orion_vision_keys_v1"
    private const val PREFS = "orion_secure_store"
    private const val KEYSTORE = "AndroidKeyStore"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val IV_BYTES = 12
    private const val TAG_BITS = 128

    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "orion/secure").setMethodCallHandler { call, result ->
            val name = call.argument<String>("name")
            if (name.isNullOrEmpty()) {
                result.error("secure", "no name", null)
                return@setMethodCallHandler
            }
            try {
                when (call.method) {
                    "read" -> result.success(read(app, name))
                    "write" -> {
                        write(app, name, call.argument<String>("value") ?: "")
                        result.success(null)
                    }
                    "delete" -> {
                        delete(app, name)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                // The kind of failure only: never the value, never the name.
                result.error("secure", e.javaClass.simpleName, null)
            }
        }
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun secretKey(): SecretKey {
        val store = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        (store.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return generator.generateKey()
    }

    @Synchronized
    fun write(context: Context, name: String, value: String) {
        if (value.isEmpty()) {
            delete(context, name)
            return
        }
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        val sealed = cipher.iv + cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        // Written before the call returns, so a key just typed survives the app being closed at once.
        prefs(context).edit().putString(name, Base64.encodeToString(sealed, Base64.NO_WRAP)).commit()
    }

    @Synchronized
    fun read(context: Context, name: String): String? {
        val stored = prefs(context).getString(name, null) ?: return null
        return try {
            val sealed = Base64.decode(stored, Base64.NO_WRAP)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(TAG_BITS, sealed, 0, IV_BYTES))
            String(cipher.doFinal(sealed, IV_BYTES, sealed.size - IV_BYTES), Charsets.UTF_8)
        } catch (e: Exception) {
            // Sealed with a Keystore key this installation no longer has: gone for good.
            // Any other failure may pass, so the value stays for the next try.
            val lost = e is javax.crypto.AEADBadTagException ||
                e is android.security.keystore.KeyPermanentlyInvalidatedException ||
                e is java.security.UnrecoverableKeyException ||
                e is IllegalArgumentException
            if (lost) prefs(context).edit().remove(name).commit()
            null
        }
    }

    @Synchronized
    fun delete(context: Context, name: String) {
        prefs(context).edit().remove(name).commit()
    }
}
