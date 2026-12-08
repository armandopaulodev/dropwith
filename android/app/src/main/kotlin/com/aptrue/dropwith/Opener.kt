package com.aptrue.dropwith

import android.app.DownloadManager
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.Settings
import java.util.concurrent.ConcurrentHashMap

/** Abre ficheiros recebidos (ou a pasta deles) nas apps do sistema. */
object Opener {
    const val EXTRA_OPEN = "com.aptrue.dropwith.OPEN"

    /** "Download/Dropwith/..." -> URI, para os ficheiros guardados nesta sessao. */
    val saved = ConcurrentHashMap<String, Uri>()

    private fun lookup(context: Context, location: String): Uri? {
        saved[location]?.let { return it }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val cut = location.lastIndexOf('/')
        if (cut <= 0) return null
        return runCatching {
            context.contentResolver.query(
                MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                arrayOf(MediaStore.Downloads._ID),
                "${MediaStore.Downloads.RELATIVE_PATH} = ? AND ${MediaStore.Downloads.DISPLAY_NAME} = ?",
                arrayOf(location.substring(0, cut) + "/", location.substring(cut + 1)),
                "${MediaStore.Downloads.DATE_ADDED} DESC",
            )?.use { cursor ->
                if (!cursor.moveToFirst()) null
                else ContentUris.withAppendedId(MediaStore.Downloads.EXTERNAL_CONTENT_URI, cursor.getLong(0))
            }
        }.getOrNull()
    }

    private fun start(context: Context, intent: Intent): Boolean = try {
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        true
    } catch (e: Exception) {
        false
    }

    private fun openFile(context: Context, uri: Uri): Boolean {
        val type = context.contentResolver.getType(uri) ?: "*/*"
        return start(
            context,
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, type)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
        )
    }

    /** A pasta Downloads/Dropwith na app de ficheiros; senao, as transferencias do sistema. */
    private fun openFolder(context: Context): Boolean {
        val folder = DocumentsContract.buildDocumentUri(
            "com.android.externalstorage.documents",
            "primary:Download/Dropwith",
        )
        return start(
            context,
            Intent(Intent.ACTION_VIEW).setDataAndType(folder, DocumentsContract.Document.MIME_TYPE_DIR),
        ) || start(context, Intent(DownloadManager.ACTION_VIEW_DOWNLOADS))
    }

    /** Um ficheiro abre-se; varios (ou um que nenhuma app abre) mostram a pasta. */
    fun open(context: Context, locations: List<String>): Boolean {
        if (locations.size == 1) {
            val uri = lookup(context, locations[0])
            if (uri != null && openFile(context, uri)) return true
        }
        return openFolder(context)
    }

    /** As definicoes de notificacoes desta app (som, notificacoes flutuantes...). */
    fun notificationSettings(context: Context): Boolean {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}"))
        }
        return start(context, intent)
    }
}
