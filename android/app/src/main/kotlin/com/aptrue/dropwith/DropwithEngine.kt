package com.aptrue.dropwith

import android.Manifest
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.Settings
import android.webkit.MimeTypeMap
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.lang.ref.WeakReference
import kotlin.concurrent.thread

/**
 * O motor Flutter da aplicacao. Pertence ao processo e nao a janela: assim o
 * dispositivo Dropwith (codigo Dart) continua a receber ficheiros depois de
 * a janela ser fechada, enquanto o [DropwithService] mantiver o processo vivo.
 *
 * Tudo aqui corre na thread principal, salvo indicacao em contrario.
 */
object DropwithEngine {
    private const val ENGINE_ID = "dropwith"
    private const val CHANNEL = "dropwith/platform"
    private const val PREFS = "dropwith"
    private const val PREF_BACKGROUND = "background"
    const val REQUEST_NOTIFICATIONS = 4801

    private val mainHandler = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private val shared = ArrayList<Map<String, String>>()
    private val io = java.util.concurrent.Executors.newCachedThreadPool()

    /** A janela, enquanto existir (para pedir permissoes). */
    var activity: WeakReference<MainActivity>? = null

    fun ensure(context: Context): FlutterEngine {
        FlutterEngineCache.getInstance().get(ENGINE_ID)?.let { return it }
        val app = context.applicationContext
        // Copias de partilhas de uma execucao anterior.
        File(app.cacheDir, ShareInbox.DIR).deleteRecursively()
        val engine = FlutterEngine(app)
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).apply {
            setMethodCallHandler { call, result -> handle(app, call, result) }
        }
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        return engine
    }

    /** Chama um metodo do lado Dart. Pode ser chamado de qualquer thread. */
    fun send(method: String, arguments: Any? = null, done: (() -> Unit)? = null) {
        mainHandler.post {
            val target = channel
            if (target == null) {
                done?.invoke()
                return@post
            }
            target.invokeMethod(method, arguments, object : MethodChannel.Result {
                override fun success(result: Any?) { done?.invoke() }
                override fun error(code: String, message: String?, details: Any?) { done?.invoke() }
                override fun notImplemented() { done?.invoke() }
            })
        }
    }

    fun backgroundEnabled(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(PREF_BACKGROUND, true)

    /** Ficheiros partilhados por outra app, ja copiados. Qualquer thread. */
    fun addShared(items: List<Map<String, String>>) {
        mainHandler.post {
            shared.addAll(items)
            channel?.invokeMethod("shared", null)
        }
    }

    private fun handle(app: Context, call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "acquireMulticastLock" -> {
                acquireMulticastLock(app)
                result.success(true)
            }
            "deviceName" -> result.success(deviceName(app))
            "saveToDownloads" -> {
                val path = call.argument<String>("path")
                val name = call.argument<String>("name")
                if (path == null || name == null) {
                    result.error("bad_args", "path and name are required", null)
                } else {
                    // Copiar um ficheiro grande demora: fora da thread principal.
                    thread {
                        val saved = runCatching { saveToDownloads(app, path, name) }
                        mainHandler.post {
                            saved.fold(
                                { result.success(it) },
                                { result.error("save_failed", it.message, null) },
                            )
                        }
                    }
                }
            }
            "getBackground" -> result.success(backgroundEnabled(app))
            "setBackground" -> {
                val enabled = call.argument<Boolean>("enabled") == true
                app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                    .edit().putBoolean(PREF_BACKGROUND, enabled).apply()
                result.success(applyBackground(app))
            }
            "applyBackground" -> result.success(applyBackground(app))
            "requestNotifications" -> {
                requestNotifications(app)
                result.success(null)
            }
            "setBusy" -> {
                setBusy(app, call.argument<Boolean>("busy") == true)
                result.success(null)
            }
            "notifyOffer" -> {
                Notifier.offer(
                    app,
                    call.argument<Int>("id")!!,
                    call.argument<String>("tid")!!,
                    call.argument<String>("title")!!,
                    call.argument<String>("text")!!,
                )
                result.success(null)
            }
            "notifyInfo" -> {
                Notifier.info(
                    app,
                    call.argument<Int>("id")!!,
                    call.argument<String>("title")!!,
                    call.argument<String>("text")!!,
                    call.argument<Boolean>("urgent") == true,
                    call.argument<List<String>>("open") ?: emptyList(),
                )
                result.success(null)
            }
            "notifyProgress" -> {
                Notifier.progress(
                    app,
                    call.argument<Int>("id")!!,
                    call.argument<String>("title")!!,
                    call.argument<String>("text")!!,
                    call.argument<Int>("percent") ?: 0,
                )
                result.success(null)
            }
            "openReceived" -> result.success(
                Opener.open(activity?.get() ?: app, call.argument<List<String>>("paths") ?: emptyList()),
            )
            "openNotificationSettings" -> result.success(
                Opener.notificationSettings(activity?.get() ?: app),
            )
            "cancelNotification" -> {
                Notifier.cancel(app, call.argument<Int>("id")!!)
                result.success(null)
            }
            "openUrl" -> {
                val url = call.argument<String>("url")
                try {
                    app.startActivity(
                        Intent(Intent.ACTION_VIEW, Uri.parse(url))
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    )
                    result.success(true)
                } catch (e: Exception) {
                    // Sem navegador instalado.
                    result.success(false)
                }
            }
            "listFolder" -> {
                val uri = call.argument<String>("uri")
                background(result, "list_failed") { FolderSource.list(app, Uri.parse(uri)) }
            }
            "sourceOpen" -> {
                val uri = call.argument<String>("uri")
                val offset = call.argument<Number>("offset")?.toLong() ?: 0L
                background(result, "read_failed") { FolderSource.open(app, Uri.parse(uri), offset) }
            }
            "sourceRead" -> {
                val handle = call.argument<Int>("handle") ?: 0
                val count = (call.argument<Int>("count") ?: 0).coerceIn(1, 4 shl 20)
                background(result, "read_failed") { FolderSource.read(handle, count) }
            }
            "sourceClose" -> {
                val handle = call.argument<Int>("handle") ?: 0
                background(result, "read_failed") { FolderSource.close(handle); null }
            }
            "takeShared" -> {
                result.success(ArrayList(shared))
                shared.clear()
            }
            else -> result.notImplemented()
        }
    }

    /** Corre [work] fora da thread principal e responde ao lado Dart. */
    private fun <T> background(result: MethodChannel.Result, error: String, work: () -> T) {
        io.execute {
            val outcome = runCatching(work)
            mainHandler.post {
                outcome.fold(
                    { result.success(it) },
                    { result.error(error, it.message, null) },
                )
            }
        }
    }

    /**
     * Liga ou desliga o servico conforme a preferencia. Devolve false se o
     * sistema nao deixou arrancar o servico (app em segundo plano).
     */
    private fun applyBackground(app: Context): Boolean {
        val intent = Intent(app, DropwithService::class.java)
        if (!backgroundEnabled(app)) {
            app.stopService(intent)
            return true
        }
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                app.startForegroundService(intent)
            } else {
                app.startService(intent)
            }
            true
        } catch (e: IllegalStateException) {
            false
        }
    }

    private fun requestNotifications(app: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (app.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
            == PackageManager.PERMISSION_GRANTED
        ) return
        activity?.get()?.requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS,
        )
    }

    /** Sem este lock, o Android descarta os pacotes multicast da descoberta. */
    private fun acquireMulticastLock(app: Context) {
        if (multicastLock?.isHeld == true) return
        val wifi = app.getSystemService(Context.WIFI_SERVICE) as WifiManager
        multicastLock = wifi.createMulticastLock("dropwith-discovery").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    /** Durante uma transferencia o processador nao pode adormecer com o ecra desligado. */
    private fun setBusy(app: Context, busy: Boolean) {
        if (busy) {
            if (wakeLock?.isHeld == true) return
            val power = app.getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "dropwith:transfer").apply {
                setReferenceCounted(false)
                // Limite de seguranca: o lado Dart renova enquanto houver transferencias.
                acquire(30 * 60 * 1000L)
            }
        } else {
            wakeLock?.takeIf { it.isHeld }?.release()
            wakeLock = null
        }
    }

    /** O utilizador escolheu "Sair": para o dispositivo e termina o processo. */
    fun quit(app: Context) {
        send("quit") {
            activity?.get()?.finishAndRemoveTask()
            app.stopService(Intent(app, DropwithService::class.java))
            multicastLock?.takeIf { it.isHeld }?.release()
            setBusy(app, false)
            mainHandler.postDelayed({ android.os.Process.killProcess(android.os.Process.myPid()) }, 300)
        }
    }

    private fun deviceName(app: Context): String {
        val custom = runCatching {
            Settings.Global.getString(app.contentResolver, Settings.Global.DEVICE_NAME)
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
    private fun saveToDownloads(app: Context, path: String, relativeName: String): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val resolver = app.contentResolver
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
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("MediaStore insert failed")
        try {
            resolver.openOutputStream(uri)!!.use { output ->
                source.inputStream().use { it.copyTo(output, 1 shl 16) }
            }
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
        source.delete()
        Opener.saved["$folder/$fileName"] = uri
        return "$folder/$fileName"
    }
}
