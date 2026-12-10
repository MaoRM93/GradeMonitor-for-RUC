package com.grademonitor.app

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * 基于 Android Keystore (AES-256-GCM) 的安全凭据与会话存储。
 *
 * 所有密码、教务会话 Cookie 与命名密钥均经硬件/系统 Keystore 密钥加密后
 * 写入应用私有目录 `filesDir/keystore_secrets/`，避免在 Android 上落入 Base64 明文兜底。
 */
class AndroidKeystoreStore(private val context: Context) {
    companion object {
        private const val ACADEMIC_CACHE_KEY = "secret_academic-cache-key-v1"
        private val academicCacheKeyLock = Any()
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val KEY_ALIAS = "grademonitor_master_aes_v1"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_TAG_BITS = 128
        private const val IV_LENGTH = 12
        // v2 信封魔数：绑定密钥名作为 GCM AAD，防止跨键密文替换，同时向下兼容 v1 旧密文
        private val MAGIC_V2 = byteArrayOf(0x47, 0x4D, 0x4B, 0x53, 0x32) // GMKS2
        private val SAFE_KEY_REGEX = Regex("^[a-zA-Z0-9._-]+$")
    }

    private val lock = Any()

    private fun aadForKey(key: String): ByteArray =
        "grademonitor:keystore:v2:$key".toByteArray(Charsets.UTF_8)

    private fun hasV2Header(blob: ByteArray): Boolean {
        if (blob.size <= MAGIC_V2.size + IV_LENGTH) return false
        for (i in MAGIC_V2.indices) {
            if (blob[i] != MAGIC_V2[i]) return false
        }
        return true
    }

    private fun secretsDir(): File {
        val dir = File(context.filesDir, "keystore_secrets")
        if (!dir.exists()) {
            dir.mkdirs()
        }
        return dir
    }

    private fun secretFile(key: String): File {
        require(key.isNotEmpty() && SAFE_KEY_REGEX.matches(key)) {
            "Invalid secret key: $key"
        }
        return File(secretsDir(), "$key.enc")
    }

    private fun createMasterKey(): SecretKey {
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE_PROVIDER)
        val spec = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    private fun getOrCreateMasterKey(): SecretKey {
        val keyStore = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        val existing = try {
            keyStore.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry
        } catch (_: Exception) {
            null
        }
        if (existing != null) {
            return existing.secretKey
        }
        return createMasterKey()
    }

    /**
     * 华为老 EMUI / 早期 HarmonyOS 在系统更新或修改锁屏密码后偶发 Keystore 密钥槽损坏。
     * 发生不可逆加密异常时主动删除损坏的旧别名并重建新 AES-256-GCM 主密钥，避免永久死锁无法登录。
     */
    private fun recreateMasterKey(): SecretKey {
        try {
            val keyStore = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
            if (keyStore.containsAlias(KEY_ALIAS)) {
                keyStore.deleteEntry(KEY_ALIAS)
            }
        } catch (_: Exception) {
        }
        return createMasterKey()
    }

    private fun encryptWithKey(secretKey: SecretKey, key: String, plainText: String): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, secretKey)
        cipher.updateAAD(aadForKey(key))
        val iv = cipher.iv
        val encrypted = cipher.doFinal(plainText.toByteArray(Charsets.UTF_8))
        return ByteArray(MAGIC_V2.size + iv.size + encrypted.size).apply {
            System.arraycopy(MAGIC_V2, 0, this, 0, MAGIC_V2.size)
            System.arraycopy(iv, 0, this, MAGIC_V2.size, iv.size)
            System.arraycopy(encrypted, 0, this, MAGIC_V2.size + iv.size, encrypted.size)
        }
    }

    private fun encrypt(key: String, plainText: String): ByteArray {
        return try {
            encryptWithKey(getOrCreateMasterKey(), key, plainText)
        } catch (_: Exception) {
            // 自愈重试一次：重建损坏的 Keystore 主密钥后再加密（仍为硬件/系统 Keystore AES-256-GCM）
            encryptWithKey(recreateMasterKey(), key, plainText)
        }
    }

    private fun decrypt(key: String, blob: ByteArray): String? {
        if (blob.size <= IV_LENGTH) return null
        return try {
            if (hasV2Header(blob)) {
                val offset = MAGIC_V2.size
                val iv = blob.copyOfRange(offset, offset + IV_LENGTH)
                val ciphertext = blob.copyOfRange(offset + IV_LENGTH, blob.size)
                val cipher = Cipher.getInstance(TRANSFORMATION)
                cipher.init(
                    Cipher.DECRYPT_MODE,
                    getOrCreateMasterKey(),
                    GCMParameterSpec(GCM_TAG_BITS, iv)
                )
                cipher.updateAAD(aadForKey(key))
                String(cipher.doFinal(ciphertext), Charsets.UTF_8)
            } else {
                // 向下兼容旧版 v1 密文（无魔数头、无 AAD）
                val iv = blob.copyOfRange(0, IV_LENGTH)
                val ciphertext = blob.copyOfRange(IV_LENGTH, blob.size)
                val cipher = Cipher.getInstance(TRANSFORMATION)
                cipher.init(
                    Cipher.DECRYPT_MODE,
                    getOrCreateMasterKey(),
                    GCMParameterSpec(GCM_TAG_BITS, iv)
                )
                String(cipher.doFinal(ciphertext), Charsets.UTF_8)
            }
        } catch (_: Exception) {
            null
        }
    }

    fun put(key: String, value: String): Boolean = synchronized(lock) {
        return try {
            val file = secretFile(key)
            val tmp = File(file.parentFile, ".${file.name}.tmp")
            tmp.writeBytes(encrypt(key, value))
            if (!tmp.renameTo(file)) {
                file.writeBytes(tmp.readBytes())
                tmp.delete()
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    fun get(key: String): String? = synchronized(lock) {
        return try {
            val file = secretFile(key)
            if (!file.exists()) return null
            decrypt(key, file.readBytes())
        } catch (_: Exception) {
            null
        }
    }

    fun getOrCreateAcademicCacheKey(allowCreate: Boolean): String? =
        synchronized(academicCacheKeyLock) {
            val file = secretFile(ACADEMIC_CACHE_KEY)
            if (file.exists() || !allowCreate) return@synchronized get(ACADEMIC_CACHE_KEY)
            val bytes = ByteArray(32).also { java.security.SecureRandom().nextBytes(it) }
            val encoded = android.util.Base64.encodeToString(bytes, android.util.Base64.NO_WRAP)
            try {
                val tmp = File(file.parentFile, ".${file.name}.tmp")
                try {
                    val ciphertext = encryptWithKey(getOrCreateMasterKey(), ACADEMIC_CACHE_KEY, encoded)
                    tmp.outputStream().use { output ->
                        output.write(ciphertext)
                        output.fd.sync()
                    }
                    if (tmp.renameTo(file)) get(ACADEMIC_CACHE_KEY) else null
                } finally {
                    tmp.delete()
                }
            } catch (_: Exception) {
                null
            }
        }

    fun readAll(): Map<String, String> = synchronized(lock) {
        val dir = secretsDir()
        val files = dir.listFiles { f -> f.isFile && f.name.endsWith(".enc") } ?: return emptyMap()
        val result = HashMap<String, String>()
        for (file in files) {
            val key = file.name.removeSuffix(".enc")
            if (SAFE_KEY_REGEX.matches(key)) {
                val plain = try {
                    decrypt(key, file.readBytes())
                } catch (_: Exception) {
                    null
                }
                if (plain != null) {
                    result[key] = plain
                }
            }
        }
        return result
    }

    fun delete(key: String): Boolean = synchronized(lock) {
        return try {
            val file = secretFile(key)
            if (file.exists()) file.delete() else true
        } catch (_: Exception) {
            false
        }
    }

    fun clearAll(): Boolean = synchronized(lock) {
        return try {
            val dir = secretsDir()
            dir.listFiles()?.forEach { it.delete() }
            true
        } catch (_: Exception) {
            false
        }
    }
}
