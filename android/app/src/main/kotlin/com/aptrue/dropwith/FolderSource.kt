package com.aptrue.dropwith

import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import java.io.FileInputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

/**
 * Pasta escolhida no selector do sistema (URI de arvore). Os ficheiros sao
 * listados e depois lidos directamente da origem durante o envio, sem copia
 * previa: o lado Dart pede os bytes aos bocados por [open], [read] e [close].
 *
 * Nada aqui pode correr na thread principal.
 */
object FolderSource {
    private val nextHandle = AtomicInteger(1)
    private val open = ConcurrentHashMap<Int, Reader>()

    private class Reader(val descriptor: ParcelFileDescriptor, val stream: FileInputStream)

    /** Todos os ficheiros da pasta, com o caminho relativo a comecar pelo nome dela. */
    fun list(context: Context, tree: Uri): List<Map<String, Any>> {
        val rootId = DocumentsContract.getTreeDocumentId(tree)
        val rootName = name(context, tree, rootId)
            ?: rootId.substringAfterLast(':').substringAfterLast('/').ifBlank { "Pasta" }
        val found = ArrayList<Map<String, Any>>()
        walk(context, tree, rootId, clean(rootName), found)
        return found
    }

    private fun walk(
        context: Context,
        tree: Uri,
        parentId: String,
        prefix: String,
        found: MutableList<Map<String, Any>>,
    ) {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parentId)
        class Entry(val id: String, val name: String, val mime: String?, val size: Long?, val flags: Int)
        val entries = ArrayList<Entry>()
        context.contentResolver.query(
            children,
            arrayOf(
                Document.COLUMN_DOCUMENT_ID,
                Document.COLUMN_DISPLAY_NAME,
                Document.COLUMN_MIME_TYPE,
                Document.COLUMN_SIZE,
                Document.COLUMN_FLAGS,
            ),
            null, null, null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                entries.add(
                    Entry(
                        cursor.getString(0),
                        cursor.getString(1) ?: "",
                        cursor.getString(2),
                        if (cursor.isNull(3)) null else cursor.getLong(3),
                        if (cursor.isNull(4)) 0 else cursor.getInt(4),
                    ),
                )
            }
        } ?: throw IllegalStateException("folder not readable")

        val used = HashSet<String>()
        for (entry in entries) {
            val path = "$prefix/${unique(clean(entry.name), used)}"
            if (entry.mime == Document.MIME_TYPE_DIR) {
                walk(context, tree, entry.id, path, found)
                continue
            }
            // Documentos virtuais (sem conteudo proprio) nao se conseguem ler: ficam de fora.
            if (entry.flags and Document.FLAG_VIRTUAL_DOCUMENT != 0) continue
            val uri = DocumentsContract.buildDocumentUriUsingTree(tree, entry.id)
            val size = entry.size ?: measure(context, uri) ?: continue
            found.add(mapOf("uri" to uri.toString(), "name" to path, "size" to size))
        }
    }

    /** Tamanho real, para fornecedores que nao o indicam na listagem. */
    private fun measure(context: Context, uri: Uri): Long? = runCatching {
        context.contentResolver.openFileDescriptor(uri, "r")?.use { it.statSize.takeIf { size -> size >= 0 } }
    }.getOrNull()

    /** Abre um ficheiro para leitura a partir de [offset]. Devolve o identificador. */
    fun open(context: Context, uri: Uri, offset: Long): Int {
        val descriptor = context.contentResolver.openFileDescriptor(uri, "r")
            ?: throw IllegalStateException("file not readable")
        try {
            val stream = FileInputStream(descriptor.fileDescriptor)
            if (offset > 0) {
                // Retoma: ficheiros normais saltam directamente; os outros leem e descartam.
                val moved = runCatching { stream.channel.position(offset) }.isSuccess
                if (!moved) {
                    var left = offset
                    val scratch = ByteArray(1 shl 16)
                    while (left > 0) {
                        val n = stream.read(scratch, 0, minOf(left, scratch.size.toLong()).toInt())
                        if (n < 0) throw IllegalStateException("file shorter than offset")
                        left -= n
                    }
                }
            }
            val handle = nextHandle.getAndIncrement()
            open[handle] = Reader(descriptor, stream)
            return handle
        } catch (e: Exception) {
            runCatching { descriptor.close() }
            throw e
        }
    }

    /** Le ate [count] bytes. Vazio quer dizer fim do ficheiro. */
    fun read(handle: Int, count: Int): ByteArray {
        val reader = open[handle] ?: throw IllegalStateException("not open")
        val buffer = ByteArray(count)
        var filled = 0
        while (filled < count) {
            val n = reader.stream.read(buffer, filled, count - filled)
            if (n < 0) break
            filled += n
        }
        return if (filled == count) buffer else buffer.copyOf(filled)
    }

    fun close(handle: Int) {
        val reader = open.remove(handle) ?: return
        runCatching { reader.stream.close() }
        runCatching { reader.descriptor.close() }
    }

    private fun name(context: Context, tree: Uri, id: String): String? = runCatching {
        context.contentResolver.query(
            DocumentsContract.buildDocumentUriUsingTree(tree, id),
            arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null,
        )?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
    }.getOrNull()?.takeIf { it.isNotBlank() }

    private fun clean(name: String): String =
        name.replace('/', '_').replace('\\', '_').trim().let {
            if (it.isEmpty() || it == "." || it == "..") "_" else it
        }

    /** Alguns fornecedores permitem nomes repetidos na mesma pasta. */
    private fun unique(name: String, used: MutableSet<String>): String {
        var candidate = name
        var n = 2
        while (!used.add(candidate.lowercase())) {
            val dot = name.lastIndexOf('.')
            candidate = if (dot > 0) "${name.substring(0, dot)} ($n)${name.substring(dot)}" else "$name ($n)"
            n++
        }
        return candidate
    }
}
