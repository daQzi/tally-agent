package app.dingpin.remote.core.security

import android.content.Context
import android.content.pm.PackageManager
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.core.content.ContextCompat
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Local-only hardware-backed credential vault for UU-style biometric (fingerprint / face) unlock.
 *
 * Security model:
 * - Passwords NEVER leave the user's phone except directly over the end-to-end encrypted P2P channel
 *   when the user explicitly confirms unlock.
 * - Stored blobs are encrypted with an AndroidKeyStore AES-256-GCM key and only decrypted immediately
 *   after live OS BiometricPrompt authentication succeeds.
 */
object BiometricHostVault {
    private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
    private const val KEY_ALIAS = "tally_host_unlock_aes_v1"
    private const val PREFS_NAME = "tally_biometric_unlock_vault"
    private const val GCM_TAG_BITS = 128

    private fun prefKey(hostKey: String): String =
        "pwd_" + Base64.encodeToString(
            hostKey.trim().lowercase().toByteArray(StandardCharsets.UTF_8),
            Base64.NO_WRAP or Base64.URL_SAFE
        )

    fun isBiometricAvailable(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return false
        return runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val bm = context.getSystemService(BiometricManager::class.java) ?: return false
                val res = bm.canAuthenticate(
                    BiometricManager.Authenticators.BIOMETRIC_STRONG or
                        BiometricManager.Authenticators.BIOMETRIC_WEAK
                )
                res == BiometricManager.BIOMETRIC_SUCCESS
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val bm = context.getSystemService(BiometricManager::class.java) ?: return false
                @Suppress("DEPRECATION")
                bm.canAuthenticate() == BiometricManager.BIOMETRIC_SUCCESS
            } else {
                context.packageManager.hasSystemFeature(PackageManager.FEATURE_FINGERPRINT)
            }
        }.getOrDefault(false)
    }

    fun hasSavedPassword(context: Context, hostKey: String): Boolean {
        if (hostKey.isBlank()) return false
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return !prefs.getString(prefKey(hostKey), null).isNullOrBlank()
    }

    fun savePassword(context: Context, hostKey: String, password: String): Boolean {
        if (hostKey.isBlank() || password.isEmpty()) return false
        return runCatching {
            val key = getOrCreateSecretKey()
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key)
            val iv = cipher.iv
            val ciphertext = cipher.doFinal(password.toByteArray(StandardCharsets.UTF_8))
            val encoded = Base64.encodeToString(iv, Base64.NO_WRAP) + ":" +
                Base64.encodeToString(ciphertext, Base64.NO_WRAP)
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(prefKey(hostKey), encoded)
                .apply()
            true
        }.getOrDefault(false)
    }

    fun clearPassword(context: Context, hostKey: String) {
        if (hostKey.isBlank()) return
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .remove(prefKey(hostKey))
            .apply()
    }

    fun clearAll(context: Context) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .clear()
            .apply()
    }

    fun authenticateAndLoadPassword(
        context: Context,
        hostKey: String,
        hostLabel: String,
        onSuccess: (String) -> Unit,
        onError: (String) -> Unit
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            onError("当前 Android 版本不支持指纹解锁，请手动输入密码")
            return
        }
        if (!hasSavedPassword(context, hostKey)) {
            onError("尚未为该电脑保存指纹解锁凭据，请先输入一次密码")
            return
        }
        if (!isBiometricAvailable(context)) {
            onError("请先在手机系统设置中开启指纹或面容解锁")
            return
        }
        runCatching {
            val executor = ContextCompat.getMainExecutor(context)
            val cancellation = CancellationSignal()
            val builder = BiometricPrompt.Builder(context)
                .setTitle("指纹 / 面容解锁电脑")
                .setSubtitle(hostLabel.ifBlank { "已配对电脑" })
                .setDescription("验证通过后将通过端到端加密通道解锁电脑")

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                builder.setAllowedAuthenticators(
                    BiometricManager.Authenticators.BIOMETRIC_STRONG or
                        BiometricManager.Authenticators.BIOMETRIC_WEAK
                )
            }
            builder.setNegativeButton("改用密码", executor) { _, _ ->
                onError("canceled")
            }

            val prompt = builder.build()
            prompt.authenticate(
                cancellation,
                executor,
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) {
                        val decrypted = decryptSavedPassword(context, hostKey)
                        if (decrypted.isNullOrEmpty()) {
                            clearPassword(context, hostKey)
                            onError("本地加密凭据已失效，请重新输入电脑密码保存")
                        } else {
                            onSuccess(decrypted)
                        }
                    }

                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                        if (errorCode == BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED ||
                            errorCode == BiometricPrompt.BIOMETRIC_ERROR_CANCELED
                        ) {
                            onError("canceled")
                        } else {
                            onError(errString?.toString()?.ifBlank { "生物识别验证未通过" } ?: "生物识别验证未通过")
                        }
                    }

                    override fun onAuthenticationFailed() {
                        // Let the system sheet prompt the user to retry naturally.
                    }
                }
            )
        }.onFailure {
            onError("无法调起系统指纹/面容验证，请手动输入密码")
        }
    }

    private fun decryptSavedPassword(context: Context, hostKey: String): String? {
        val raw = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(prefKey(hostKey), null)
            ?: return null
        val parts = raw.split(':', limit = 2)
        if (parts.size != 2) return null
        return runCatching {
            val iv = Base64.decode(parts[0], Base64.NO_WRAP)
            val ciphertext = Base64.decode(parts[1], Base64.NO_WRAP)
            val key = getOrCreateSecretKey()
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
            String(cipher.doFinal(ciphertext), StandardCharsets.UTF_8)
        }.getOrNull()
    }

    private fun getOrCreateSecretKey(): SecretKey {
        val ks = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        (ks.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE_PROVIDER)
        val spec = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build()
        gen.init(spec)
        return gen.generateKey()
    }
}
