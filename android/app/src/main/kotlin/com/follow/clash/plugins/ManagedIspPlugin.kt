package com.follow.clash.plugins

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.system.Os
import android.util.AtomicFile
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class ManagedIspPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var context: Context

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(
            binding.binaryMessenger,
            "flclash/managed_isp",
            io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
            binding.binaryMessenger.makeBackgroundTaskQueue(),
        )
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "load" -> result.success(load(profileId(call.arguments)))
                "save" -> {
                    save(
                        profileId(call.argument<Number>("id")),
                        requireNotNull(call.argument<Map<String, Any?>>("data")),
                    )
                    result.success(null)
                }
                "remove" -> {
                    credentialsFile(profileId(call.arguments)).delete()
                    result.success(null)
                }
                "writePrivate" -> {
                    val target = File(context.filesDir, "config.yaml")
                    require(File(requireNotNull(call.argument<String>("path"))).canonicalFile == target.canonicalFile)
                    val config = requireNotNull(call.argument<String>("config"))
                    write(AtomicFile(target), config.toByteArray(Charsets.UTF_8))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            result.error("managed_isp_storage", "Unable to access the fixed ISP configuration", null)
        }
    }

    private fun profileId(value: Any?): Long =
        requireNotNull(value as? Number).toLong().also { require(it > 0) }

    private fun credentialsFile(id: Long) =
        AtomicFile(File(context.noBackupFilesDir, "managed-isp-$id"))

    private fun load(id: Long): Map<String, Any?>? {
        val bytes = try {
            credentialsFile(id).readFully()
        } catch (_: FileNotFoundException) {
            return null
        }
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, IV_SIZE))
        cipher.updateAAD(id.toString().toByteArray())
        val json = JSONObject(cipher.doFinal(bytes, IV_SIZE, bytes.size - IV_SIZE).toString(Charsets.UTF_8))
        return json.toChannelMap()
    }

    private fun save(id: Long, data: Map<String, Any?>) {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key())
        check(cipher.iv.size == IV_SIZE)
        cipher.updateAAD(id.toString().toByteArray())
        val encrypted = cipher.doFinal(JSONObject(data).toString().toByteArray(Charsets.UTF_8))
        write(credentialsFile(id), cipher.iv + encrypted)
    }

    private fun key(): SecretKey {
        val store = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        return (store.getKey(ALIAS, null) as? SecretKey)
            ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE).run {
                init(
                    KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .setKeySize(256)
                        .build(),
                )
                generateKey()
            }
    }

    private fun write(file: AtomicFile, bytes: ByteArray) {
        val output = file.startWrite()
        try {
            Os.fchmod(output.fd, 0x180)
            output.write(bytes)
            file.finishWrite(output)
        } catch (error: Exception) {
            file.failWrite(output)
            throw error
        }
    }

    private fun JSONObject.toChannelMap(): Map<String, Any?> =
        keys().asSequence().associateWith { decode(get(it)) }

    private fun decode(value: Any?): Any? = when (value) {
        JSONObject.NULL -> null
        is JSONObject -> value.toChannelMap()
        is org.json.JSONArray -> List(value.length()) { decode(value.get(it)) }
        else -> value
    }

    private companion object {
        const val ALIAS = "flclash-managed-isp"
        const val KEYSTORE = "AndroidKeyStore"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val IV_SIZE = 12
    }
}
