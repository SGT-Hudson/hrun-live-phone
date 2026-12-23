package app.hudsn.live.race

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.GeneralSecurityException
import java.security.InvalidKeyException
import java.security.KeyStore
import java.security.ProviderException
import java.security.UnrecoverableKeyException
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Keeps the phone's key encrypted with one that never leaves the Android Keystore. */
object Vault {
  private const val STORE = "AndroidKeyStore"
  private const val ALIAS = "race"
  private const val IV_BYTES = 12

  sealed interface Opened {
    class Text(val text: String) : Opened

    /** It will never be read again: the phone has to be linked anew. */
    data object Lost : Opened

    /** The Keystore, which is another process, did not answer as it should. It may the next time. */
    data object NotNow : Opened
  }

  fun lock(text: String): String = try {
    lock(text, secret() ?: newSecret())
  } catch (_: InvalidKeyException) {
    lock(text, newSecret())
  } catch (_: UnrecoverableKeyException) {
    // The one that is there is of no use, and without another this phone could never be linked again.
    lock(text, newSecret())
  }

  private fun lock(text: String, secret: SecretKey): String {
    val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, secret) }
    return Base64.encodeToString(cipher.iv + cipher.doFinal(text.toByteArray()), Base64.NO_WRAP)
  }

  fun open(locked: String): Opened = try {
    val bytes = Base64.decode(locked, Base64.NO_WRAP)
    val secret = secret()
    if (secret == null || bytes.size <= IV_BYTES) {
      Opened.Lost
    } else {
      val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        .apply { init(Cipher.DECRYPT_MODE, secret, GCMParameterSpec(128, bytes, 0, IV_BYTES)) }
      Opened.Text(String(cipher.doFinal(bytes, IV_BYTES, bytes.size - IV_BYTES)))
    }
  } catch (_: KeyPermanentlyInvalidatedException) {
    Opened.Lost
  } catch (_: AEADBadTagException) {
    // Locked with another key than the one that is here.
    Opened.Lost
  } catch (_: IllegalArgumentException) {
    Opened.Lost
  } catch (_: GeneralSecurityException) {
    Opened.NotNow
  } catch (_: ProviderException) {
    Opened.NotNow
  }

  /** Null only when there is none: a Keystore that fails throws. */
  private fun secret(): SecretKey? = KeyStore.getInstance(STORE).apply { load(null) }.getKey(ALIAS, null) as? SecretKey

  private fun newSecret(): SecretKey =
    KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE).run {
      init(
        KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
          .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
          .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
          .build(),
      )
      generateKey()
    }
}
