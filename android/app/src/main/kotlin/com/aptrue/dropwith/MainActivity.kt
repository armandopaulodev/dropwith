package com.aptrue.dropwith

import android.content.ContentValues
import android.content.Context
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import android.webkit.MimeTypeMap
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dropwith/platform")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "acquireMulticastLock" -> {
                        acquireMulticastLock()
                        result.success(true)
                    }
                    "deviceName" -> result.success(deviceName())
                    "saveToDownloads" -> {
                        val path = call.argument<String>("path")
                        val name = call.argument<String>("name")
                        if (path == null || name == null) {
                            result.error("bad_args", "path and name are required", null)
                        } else {
                            // Copiar um ficheiro grande demora: fora da thread principal.
                            thread {
                                val saved = runCatching { saveToDownloads(path, name) }
                                mainHandler.post {
                                    saved.fold(
                                        { result.success(it) },
                                        { result.error("save_failed", it.message, null) },
                                    )
                                }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** Sem este lock, o Android descarta os pacotes multicast da descoberta. */
    private fun acquireMulticastLock() {
        if (multicastLock?.isHeld == true) return
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        multicastLock = wifi.createMulticastLock("dropwith-discovery").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun deviceName(): String {
        val custom = runCatching {
            Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
        }.getOrNull()
        if (!custom.isNullOrBlank()) return custom
        return listOfNotNull(Build.MANUFACTURER, Build.MODEL)
            .joinToString(" ")
            .ifBlank { "Android" }
    }

    /**
     * Move um ficheiro recebido para Downloads/Dropwith (visivel nas outras
     * apps). Devolve a descricao do local, ou null em Android anterior ao 10,
     * onde o ficheiro fica na pasta da aplicacao.
     */
    private fun saveToDownloads(path: String, relativeName: String): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val source = File(path)
        val parts = relativeName.split('/').filter { it.isNotEmpty() }
        val fileName = parts.lastOrNull() ?: source.name
        val folder = (listOf(Environment.DIRECTORY_DOWNLOADS, "Dropwith") + parts.dropLast(1))
            .joinToString("/")
        val extension = fileName.substringAfterLast('.', "").lowercase()
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
            ?: "application/octet-stream"
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, fileName)
            put(MediaStore.Downloads.MIME_TYPE, mime)
            put(MediaStore.Downloads.RELATIVE_PATH, folder)
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("MediaStore insert failed")
        try {
            contentResolver.openOutputStream(uri)!!.use { output ->
                source.inputStream().use { it.copyTo(output, 1 shl 16) }
            }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            contentResolver.update(uri, values, null, null)
        } catch (e: Exception) {
            contentResolver.delete(uri, null, null)
            throw e
        }
        source.delete()
        return "$folder/$fileName"
    }

    override fun onDestroy() {
        multicastLock?.takeIf { it.isHeld }?.release()
        super.onDestroy()
    }
}
