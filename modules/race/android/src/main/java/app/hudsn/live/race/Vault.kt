package app.hudsn.live.race

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.ProviderException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Keeps the phone's key encrypted with one that never leaves the Android Keystore. */
object Vault {
  private const val STORE = "AndroidKeyStore"
  private const val ALIAS = "race"
  private const val IV_BYTES = 12

  fun lock(text: String): String {
    val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, secret()) }
    return Base64.encodeToString(cipher.iv + cipher.doFinal(text.toByteArray()), Base64.NO_WRAP)
  }

  /** Null when it cannot be read any more: then the phone has to be linked again. */
  fun open(locked: String): String? = try {
    val bytes = Base64.decode(locked, Base64.NO_WRAP)
    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
      .apply { init(Cipher.DECRYPT_MODE, secret(), GCMParameterSpec(128, bytes, 0, IV_BYTES)) }
    String(cipher.doFinal(bytes, IV_BYTES, bytes.size - IV_BYTES))
  } catch (_: GeneralSecurityException) {
    null
  } catch (_: ProviderException) {
    null
  } catch (_: IllegalArgumentException) {
    null
  }

  private fun secret(): SecretKey {
    val store = KeyStore.getInstance(STORE).apply { load(null) }
    (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
    return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE).run {
      init(
        KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
          .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
          .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
          .build(),
      )
      generateKey()
    }
  }
}
