package com.aptrue.dropwith

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import java.io.File

/**
 * Copia uma pasta escolhida no selector do sistema (URI de arvore) para a
 * cache, com as subpastas. O lado Dart precisa de ficheiros normais para
 * poder retomar um envio, e o selector so da URIs de conteudo.
 */
object FolderCopy {
    /** Devolve o caminho da copia da pasta, dentro de [dest]. Fora da thread principal. */
    fun copy(context: Context, tree: Uri, dest: File): String {
        val rootId = DocumentsContract.getTreeDocumentId(tree)
        val rootName = name(context, tree, rootId)
            ?: rootId.substringAfterLast(':').substringAfterLast('/').ifBlank { "Pasta" }
        val root = File(dest, clean(rootName))
        root.mkdirs()
        copyChildren(context, tree, rootId, root)
        return root.path
    }

    private fun copyChildren(context: Context, tree: Uri, parentId: String, target: File) {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parentId)
        val entries = ArrayList<Triple<String, String, String?>>()
        context.contentResolver.query(
            children,
            arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE),
            null, null, null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                entries.add(Triple(cursor.getString(0), cursor.getString(1) ?: "", cursor.getString(2)))
            }
        } ?: throw IllegalStateException("folder not readable")

        val used = HashSet<String>()
        for ((id, displayName, mime) in entries) {
            val file = File(target, unique(clean(displayName), used))
            if (mime == Document.MIME_TYPE_DIR) {
                file.mkdirs()
                copyChildren(context, tree, id, file)
            } else {
                val uri = DocumentsContract.buildDocumentUriUsingTree(tree, id)
                // Documentos virtuais (sem conteudo proprio) nao se conseguem abrir: ficam de fora.
                val input = runCatching { context.contentResolver.openInputStream(uri) }.getOrNull()
                    ?: continue
                input.use { source -> file.outputStream().use { source.copyTo(it, 1 shl 16) } }
            }
        }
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
