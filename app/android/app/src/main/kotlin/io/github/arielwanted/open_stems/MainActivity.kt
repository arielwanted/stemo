package io.github.arielwanted.open_stems

import android.app.Activity
import android.app.ActivityManager
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * Canal "open_stems/platform": lo poco que Flutter no da sin paquetes externos.
 *  - pickAudio: selector del sistema (no pide permisos); copia el archivo a la caché y devuelve
 *    {path, name}, o null si se cancela. El motor lee una ruta normal.
 *  - sha256: huella de un archivo (modelos descargados), en un hilo aparte.
 *  - info: carpetas de la app, RAM total y núcleos.
 *  - keepScreenOn: pantalla siempre encendida (directo).
 *  - createDocument/copyToUri/deleteDocument: «guardar como» de la mezcla, sin permisos.
 *  - exportFiles: copia varios archivos a la carpeta que elija el usuario.
 *  - pickFolder/copyFromUri: abrir una canción ya separada que esté en una carpeta.
 */
class MainActivity : FlutterActivity() {
    private var pending: MethodChannel.Result? = null
    private var pendingExport: MethodChannel.Result? = null
    private var pendingFolder: MethodChannel.Result? = null
    private var exportList: List<Map<String, String>> = emptyList()
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "open_stems/platform")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickAudio" -> pickAudio(result)
                    "info" -> result.success(info())
                    "pickFolder" -> pickFolder(result)
                    "copyFromUri" ->
                        copyFromUri(call.argument<String>("uri"), call.argument<String>("path"), result)
                    "createDocument" -> createDocument(call.argument<String>("name"), result)
                    "exportFiles" -> exportFiles(call.argument("files"), result)
                    "copyToUri" ->
                        copyToUri(call.argument<String>("path"), call.argument<String>("uri"), result)
                    "deleteDocument" -> {
                        deleteQuietly(call.argument<String>("uri")?.let(Uri::parse))
                        result.success(null)
                    }
                    "freeSpace" -> result.success(
                        StatFs((getExternalFilesDir(null) ?: filesDir).absolutePath).availableBytes
                    )
                    "keepScreenOn" -> {
                        val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                        if (call.argument<Boolean>("on") == true) window.addFlags(flag)
                        else window.clearFlags(flag)
                        result.success(null)
                    }
                    "sha256" -> sha256(call.argument<String>("path"), result)
                    "openUrl" -> {
                        val u = call.argument<String>("url")
                        if (u != null && u.startsWith("https://")) {
                            try {
                                startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse(u)))
                                result.success(null)
                            } catch (e: android.content.ActivityNotFoundException) {
                                result.error("url", "no hay navegador", null)
                            }
                        } else result.error("url", "solo https", null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun sha256(path: String?, result: MethodChannel.Result) {
        if (path == null) {
            result.error("args", "falta la ruta", null)
            return
        }
        io.execute {
            try {
                val md = java.security.MessageDigest.getInstance("SHA-256")
                File(path).inputStream().use { input ->
                    val buf = ByteArray(1 shl 16)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        md.update(buf, 0, n)
                    }
                }
                val hex = md.digest().joinToString("") { "%02x".format(it) }
                main.post { result.success(hex) }
            } catch (e: Exception) {
                main.post { result.error("sha256", e.message ?: "no se pudo leer el archivo", null) }
            }
        }
    }

    private fun info(): Map<String, Any?> {
        val mem = ActivityManager.MemoryInfo()
        (getSystemService(ACTIVITY_SERVICE) as ActivityManager).getMemoryInfo(mem)
        return mapOf(
            "filesDir" to (getExternalFilesDir(null) ?: filesDir).absolutePath,
            "cacheDir" to cacheDir.absolutePath,
            "totalRam" to mem.totalMem,
            "cores" to Runtime.getRuntime().availableProcessors(),
        )
    }

    private fun pickAudio(result: MethodChannel.Result) {
        if (pending != null) {
            result.error("busy", "ya hay un selector abierto", null)
            return
        }
        pending = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "audio/*"
        }
        startActivityForResult(intent, PICK_AUDIO)
    }

    private fun pickFolder(result: MethodChannel.Result) {
        if (pendingFolder != null) {
            result.error("busy", "ya hay un selector abierto", null)
            return
        }
        pendingFolder = result
        try {
            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), PICK_FOLDER)
        } catch (e: android.content.ActivityNotFoundException) {
            pendingFolder = null
            result.error("folder", "no hay selector de archivos", null)
        }
    }

    /** Nombre de la carpeta y de sus archivos: {name, files: {nombre: uri}}. */
    private fun listFolder(tree: Uri, result: MethodChannel.Result) {
        io.execute {
            try {
                val id = DocumentsContract.getTreeDocumentId(tree)
                var folder = id.substringAfterLast('/').substringAfterLast(':')
                val doc = DocumentsContract.buildDocumentUriUsingTree(tree, id)
                contentResolver.query(doc, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                    if (it.moveToFirst() && !it.isNull(0)) folder = it.getString(0)
                }
                val files = HashMap<String, String>()
                contentResolver.query(
                    DocumentsContract.buildChildDocumentsUriUsingTree(tree, id),
                    arrayOf(
                        DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                        DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    ),
                    null, null, null,
                )?.use {
                    while (it.moveToNext()) {
                        files[it.getString(1)] =
                            DocumentsContract.buildDocumentUriUsingTree(tree, it.getString(0)).toString()
                    }
                }
                main.post { result.success(mapOf("name" to folder, "files" to files)) }
            } catch (e: Exception) {
                main.post { result.error("folder", e.message ?: "no se pudo leer la carpeta", null) }
            }
        }
    }

    private fun copyFromUri(uri: String?, path: String?, result: MethodChannel.Result) {
        if (uri == null || path == null) {
            result.error("args", "faltan datos", null)
            return
        }
        io.execute {
            try {
                contentResolver.openInputStream(Uri.parse(uri)).use { input ->
                    requireNotNull(input) { "no se pudo abrir el archivo" }
                    File(path).outputStream().use { input.copyTo(it, 1 shl 16) }
                }
                main.post { result.success(null) }
            } catch (e: Exception) {
                main.post { result.error("copy", e.message ?: "no se pudo leer el archivo", null) }
            }
        }
    }

    private fun createDocument(name: String?, result: MethodChannel.Result) {
        if (name == null) {
            result.error("args", "falta el nombre", null)
            return
        }
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = WAV_MIME
            putExtra(Intent.EXTRA_TITLE, name)
        }
        startExport(intent, CREATE_DOCUMENT, result)
    }

    private fun exportFiles(files: List<Map<String, String>>?, result: MethodChannel.Result) {
        if (files.isNullOrEmpty()) {
            result.error("args", "no hay archivos", null)
            return
        }
        if (startExport(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), PICK_TREE, result)) {
            exportList = files
        }
    }

    private fun startExport(intent: Intent, code: Int, result: MethodChannel.Result): Boolean {
        if (pendingExport != null) {
            result.error("busy", "ya hay un selector abierto", null)
            return false
        }
        pendingExport = result
        try {
            startActivityForResult(intent, code)
        } catch (e: android.content.ActivityNotFoundException) {
            pendingExport = null
            result.error("export", "no hay selector de archivos", null)
            return false
        }
        return true
    }

    private fun copyToUri(path: String?, uri: String?, result: MethodChannel.Result) {
        if (path == null || uri == null) {
            result.error("args", "faltan datos", null)
            return
        }
        io.execute {
            try {
                write(File(path), Uri.parse(uri))
                main.post { result.success(null) }
            } catch (e: Exception) {
                main.post { result.error("export", e.message ?: "no se pudo guardar", null) }
            }
        }
    }

    private fun write(from: File, to: Uri) {
        contentResolver.openOutputStream(to).use { output ->
            requireNotNull(output) { "no se pudo abrir el destino" }
            from.inputStream().use { it.copyTo(output, 1 shl 16) }
        }
    }

    private fun deleteQuietly(uri: Uri?) {
        if (uri == null) return
        try {
            DocumentsContract.deleteDocument(contentResolver, uri)
        } catch (e: Exception) {
            // Si el proveedor no deja borrar, queda el archivo vacío.
        }
    }

    private fun copyToTree(tree: Uri, files: List<Map<String, String>>, result: MethodChannel.Result) {
        io.execute {
            try {
                val parent = DocumentsContract.buildDocumentUriUsingTree(
                    tree, DocumentsContract.getTreeDocumentId(tree)
                )
                for (f in files) {
                    val doc = requireNotNull(
                        DocumentsContract.createDocument(
                            contentResolver, parent, WAV_MIME, f.getValue("name")
                        )
                    ) { "no se pudo crear ${f["name"]}" }
                    try {
                        write(File(f.getValue("path")), doc)
                    } catch (e: Exception) {
                        deleteQuietly(doc)
                        throw e
                    }
                }
                main.post { result.success(files.size) }
            } catch (e: Exception) {
                main.post { result.error("export", e.message ?: "no se pudo guardar", null) }
            }
        }
    }

    private fun onExportResult(requestCode: Int, uri: Uri?) {
        val result = pendingExport ?: return
        pendingExport = null
        val files = exportList
        exportList = emptyList()
        when {
            uri == null -> result.success(null)
            requestCode == CREATE_DOCUMENT -> result.success(uri.toString())
            else -> copyToTree(uri, files, result)
        }
    }

    @Deprecated("FlutterActivity aún entrega los resultados por aquí")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == CREATE_DOCUMENT || requestCode == PICK_TREE) {
            onExportResult(requestCode, data?.data.takeIf { resultCode == Activity.RESULT_OK })
            return
        }
        if (requestCode == PICK_FOLDER) {
            val result = pendingFolder ?: return
            pendingFolder = null
            val tree = data?.data
            if (resultCode != Activity.RESULT_OK || tree == null) result.success(null)
            else listFolder(tree, result)
            return
        }
        if (requestCode != PICK_AUDIO) return
        val result = pending ?: return
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return
        }
        io.execute {
            try {
                val (path, name) = copyToCache(uri)
                main.post { result.success(mapOf("path" to path, "name" to name)) }
            } catch (e: Exception) {
                main.post { result.error("copy", e.message ?: "no se pudo leer el archivo", null) }
            }
        }
    }

    private fun copyToCache(uri: Uri): Pair<String, String> {
        var name = "cancion"
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst() && !it.isNull(0)) name = it.getString(0)
        }
        val dir = File(cacheDir, "import").apply { deleteRecursively(); mkdirs() }  // solo la última
        val safe = name.replace(Regex("[/\\\\:*?\"<>|]"), "_")
        val out = File(dir, safe)
        contentResolver.openInputStream(uri).use { input ->
            requireNotNull(input) { "no se pudo abrir el archivo" }
            out.outputStream().use { input.copyTo(it, 1 shl 16) }
        }
        return out.absolutePath to name
    }

    companion object {
        private const val PICK_AUDIO = 4242
        private const val CREATE_DOCUMENT = 4243
        private const val PICK_TREE = 4244
        private const val PICK_FOLDER = 4245
        private const val WAV_MIME = "audio/x-wav"
    }
}
