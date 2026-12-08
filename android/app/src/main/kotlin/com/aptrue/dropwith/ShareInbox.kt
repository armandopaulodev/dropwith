package com.aptrue.dropwith

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import java.io.File
import kotlin.concurrent.thread

/**
 * Ficheiros recebidos pelo menu "Partilhar" de outra app. Cada um e copiado
 * para a cache (o lado Dart precisa de ficheiros normais para poder retomar
 * um envio) e depois entregue ao lado Dart, que pergunta para quem enviar.
 */
object ShareInbox {
    const val DIR = "shared"
    private var counter = 0

    fun accept(activity: Activity, intent: Intent?) {
        if (intent == null) return
        // Reaberta a partir dos "recentes": a partilha original ja foi tratada.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val uris: List<Uri> = when (intent.action) {
            Intent.ACTION_SEND -> listOfNotNull(stream(intent))
            Intent.ACTION_SEND_MULTIPLE -> streams(intent)
            else -> return
        }
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        if (uris.isEmpty() && text.isNullOrBlank()) return
        val app = activity.applicationContext
        val batch = File(app.cacheDir, "$DIR/${System.currentTimeMillis()}-${counter++}")
        // A permissao de leitura dos URIs dura enquanto a janela existir; a
        // copia comeca ja, fora da thread principal.
        thread {
            val items = ArrayList<Map<String, String>>()
            uris.forEachIndexed { index, uri ->
                runCatching {
                    val name = displayName(activity, uri) ?: "ficheiro-${index + 1}"
                    // Uma pasta por ficheiro: nomes repetidos nao se substituem.
                    val target = File(batch, "$index/${name.replace('/', '_')}")
                    target.parentFile!!.mkdirs()
                    app.contentResolver.openInputStream(uri)!!.use { input ->
                        target.outputStream().use { input.copyTo(it, 1 shl 16) }
                    }
                    items.add(mapOf("path" to target.path, "name" to name, "batch" to batch.path))
                }
            }
            if (uris.isEmpty() && !text.isNullOrBlank()) {
                runCatching {
                    val target = File(batch, "t/Texto partilhado.txt")
                    target.parentFile!!.mkdirs()
                    target.writeText(text)
                    items.add(mapOf("path" to target.path, "name" to target.name, "batch" to batch.path))
                }
            }
            // Lista vazia: nada se conseguiu ler; o lado Dart avisa o utilizador.
            DropwithEngine.addShared(
                items.ifEmpty { listOf(mapOf("path" to "", "name" to "", "batch" to batch.path)) },
            )
        }
    }

    @Suppress("DEPRECATION")
    private fun stream(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableExtra(Intent.EXTRA_STREAM)
        }

    @Suppress("DEPRECATION")
    private fun streams(intent: Intent): List<Uri> =
        (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
        }) ?: emptyList()

    private fun displayName(activity: Activity, uri: Uri): String? {
        if (uri.scheme == "file") return uri.lastPathSegment
        val name = runCatching {
            activity.contentResolver
                .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
        }.getOrNull()
        return name?.takeIf { it.isNotBlank() } ?: uri.lastPathSegment?.substringAfterLast('/')
    }
}
