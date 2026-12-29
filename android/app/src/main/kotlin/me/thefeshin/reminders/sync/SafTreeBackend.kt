package me.thefeshin.reminders.sync

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.FileNotFoundException
import java.io.IOException

/**
 * [FolderBackend] backed by an Android Storage Access Framework (SAF) document tree URI
 * obtained from `ACTION_OPEN_DOCUMENT_TREE` with persisted read/write URI permissions.
 *
 * Uses [DocumentsContract] directly for low-overhead listing, conditional writes, and
 * `moveDocument` into `Conflicts/`.
 */
class SafTreeBackend(
    private val context: Context,
    val treeUri: Uri,
    override val displayName: String = resolveDisplayName(context, treeUri),
    override val providerKind: SyncProviderKind = SyncProviderKind.DEVICE_FOLDER,
    private val backupManager: BackupManager? = null,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO
) : FolderBackend {

    override val handlesPreWriteBackup: Boolean get() = backupManager != null
    override val handlesWriteVerification: Boolean get() = true

    private val contentResolver: ContentResolver = context.applicationContext.contentResolver
    private val mutex = Mutex()

    private val treeDocumentId: String
        get() = DocumentsContract.getTreeDocumentId(treeUri)

    private val rootDocumentUri: Uri
        get() = DocumentsContract.buildDocumentUriUsingTree(treeUri, treeDocumentId)

    private data class DocEntry(
        val documentId: String,
        val uri: Uri,
        val displayName: String,
        val mimeType: String,
        val lastModified: Long,
        val size: Long,
        val flags: Int
    ) {
        val isDirectory: Boolean get() = mimeType == DocumentsContract.Document.MIME_TYPE_DIR
    }

    override suspend fun read(name: String): FileSnapshot? = withContext(ioDispatcher) {
        mutex.withLock {
            try {
                val entry = findChildLocked(treeDocumentId, name, wantDirectory = false)
                    ?: return@withLock null
                val bytes = readBytesLocked(entry.uri, name)
                val version = Utf8Strict.versionToken(entry.lastModified, bytes)
                FileSnapshot(bytes = bytes, version = version)
            } catch (e: BackendException) {
                throw e
            } catch (e: SecurityException) {
                throw permissionRevokedException(e)
            } catch (e: FileNotFoundException) {
                null
            } catch (e: Throwable) {
                throw BackendException(
                    message = "Could not read $name from “$displayName”: ${e.message ?: "I/O error"}",
                    isOfflineOrTransient = true,
                    cause = e
                )
            }
        }
    }

    override suspend fun write(
        name: String,
        bytes: ByteArray,
        expectedVersion: String?
    ): WriteResult = withContext(ioDispatcher) {
        mutex.withLock {
            try {
                val existing = findChildLocked(treeDocumentId, name, wantDirectory = false)
                val targetUri: Uri
                val targetDocId: String

                if (expectedVersion == null) {
                    if (existing != null) {
                        return@withLock WriteResult.Conflict
                    }
                    val created = DocumentsContract.createDocument(
                        contentResolver,
                        rootDocumentUri,
                        mimeTypeFor(name),
                        name
                    ) ?: return@withLock WriteResult.Error(
                        message = "Could not create $name in “$displayName”.",
                        isOfflineOrTransient = true
                    )
                    targetUri = created
                    targetDocId = DocumentsContract.getDocumentId(created)
                } else {
                    if (existing == null) {
                        return@withLock WriteResult.Conflict
                    }
                    val currentBytes = readBytesLocked(existing.uri, name)
                    val currentVersion = Utf8Strict.versionToken(existing.lastModified, currentBytes)
                    if (currentVersion != expectedVersion) {
                        return@withLock WriteResult.Conflict
                    }
                    // Save a rolling pre-write backup before overwriting in place (SAF has no atomic replace).
                    if (currentBytes.isNotEmpty()) {
                        backupManager?.preWriteBackup(name, currentBytes)
                    }
                    targetUri = existing.uri
                    targetDocId = existing.documentId
                }

                writeBytesTruncatingLocked(targetUri, bytes, name)
                val verified = verifyWrittenBytesLocked(targetUri, bytes, name) || run {
                    // Read-back mismatched or failed: retry the write once from memory.
                    try {
                        writeBytesTruncatingLocked(targetUri, bytes, name)
                        verifyWrittenBytesLocked(targetUri, bytes, name)
                    } catch (_: Throwable) {
                        false
                    }
                }
                if (!verified) {
                    return@withLock WriteResult.Error(
                        message = unverifiedWriteMessage(displayName),
                        isOfflineOrTransient = false,
                        isUnverifiedWrite = true
                    )
                }

                val refreshed = querySingleDocumentLocked(targetUri, targetDocId)
                val newLastModified = refreshed?.lastModified ?: System.currentTimeMillis()
                WriteResult.Ok(Utf8Strict.versionToken(newLastModified, bytes))
            } catch (e: BackendException) {
                WriteResult.Error(
                    message = e.message,
                    isOfflineOrTransient = e.isOfflineOrTransient,
                    isPermissionRevoked = e.isPermissionRevoked,
                    cause = e
                )
            } catch (e: SecurityException) {
                val ex = permissionRevokedException(e)
                WriteResult.Error(
                    message = ex.message,
                    isOfflineOrTransient = false,
                    isPermissionRevoked = true,
                    cause = e
                )
            } catch (e: Throwable) {
                WriteResult.Error(
                    message = "Could not write $name to “$displayName”: ${e.message ?: "I/O error"}",
                    isOfflineOrTransient = true,
                    cause = e
                )
            }
        }
    }

    override suspend fun exists(name: String): Boolean = withContext(ioDispatcher) {
        mutex.withLock {
            try {
                findChildLocked(treeDocumentId, name, wantDirectory = false) != null
            } catch (e: SecurityException) {
                throw permissionRevokedException(e)
            } catch (e: Throwable) {
                throw BackendException(
                    message = "Could not access “$displayName”: ${e.message ?: "I/O error"}",
                    isOfflineOrTransient = true,
                    cause = e
                )
            }
        }
    }

    override suspend fun listNames(): List<String> = withContext(ioDispatcher) {
        mutex.withLock {
            try {
                queryChildrenLocked(treeDocumentId)
                    .filter { !it.isDirectory }
                    .map { it.displayName }
                    .sorted()
            } catch (e: SecurityException) {
                throw permissionRevokedException(e)
            } catch (e: Throwable) {
                throw BackendException(
                    message = "Could not list “$displayName”: ${e.message ?: "I/O error"}",
                    isOfflineOrTransient = true,
                    cause = e
                )
            }
        }
    }

    override suspend fun moveToSubfolder(
        fileName: String,
        subfolderName: String,
        destinationName: String
    ): WriteResult = withContext(ioDispatcher) {
        mutex.withLock {
            try {
                val source = findChildLocked(treeDocumentId, fileName, wantDirectory = false)
                    ?: return@withLock WriteResult.Error("File $fileName not found in “$displayName”.")

                val subfolder = findOrCreateSubfolderLocked(subfolderName)
                    ?: return@withLock WriteResult.Error(
                        message = "Could not create $subfolderName folder in “$displayName”.",
                        isOfflineOrTransient = true
                    )

                val existingDestNames = queryChildrenLocked(subfolder.documentId)
                    .mapTo(mutableSetOf()) { it.displayName }
                val finalName = ConflictCopyDetector.nonCollidingName(destinationName, existingDestNames)

                val supportsMove = (source.flags and DocumentsContract.Document.FLAG_SUPPORTS_MOVE) != 0
                if (supportsMove && finalName == fileName) {
                    val movedUri = runCatching {
                        DocumentsContract.moveDocument(
                            contentResolver,
                            source.uri,
                            rootDocumentUri,
                            subfolder.uri
                        )
                    }.getOrNull()
                    if (movedUri != null) {
                        return@withLock WriteResult.Ok("moved:${System.currentTimeMillis()}")
                    }
                }

                // Fallback when provider doesn't support moveDocument or rename is needed:
                // copy into subfolder, verify byte-for-byte, and only then remove original.
                val sourceBytes = readBytesLocked(source.uri, fileName)
                val destUri = DocumentsContract.createDocument(
                    contentResolver,
                    subfolder.uri,
                    mimeTypeFor(finalName),
                    finalName
                ) ?: return@withLock WriteResult.Error(
                    message = "Could not create $finalName in $subfolderName/.",
                    isOfflineOrTransient = true
                )

                writeBytesTruncatingLocked(destUri, sourceBytes, finalName)
                val verifiedBytes = readBytesLocked(destUri, finalName)
                if (!verifiedBytes.contentEquals(sourceBytes)) {
                    return@withLock WriteResult.Error(
                        message = "Verification failed while moving $fileName to $subfolderName/.",
                        isOfflineOrTransient = true
                    )
                }

                DocumentsContract.deleteDocument(contentResolver, source.uri)
                WriteResult.Ok(Utf8Strict.versionToken(System.currentTimeMillis(), verifiedBytes))
            } catch (e: SecurityException) {
                val ex = permissionRevokedException(e)
                WriteResult.Error(
                    message = ex.message,
                    isOfflineOrTransient = false,
                    isPermissionRevoked = true,
                    cause = e
                )
            } catch (e: Throwable) {
                WriteResult.Error(
                    message = "Could not move $fileName to $subfolderName/: ${e.message ?: "I/O error"}",
                    isOfflineOrTransient = true,
                    cause = e
                )
            }
        }
    }

    private fun findOrCreateSubfolderLocked(subfolderName: String): DocEntry? {
        findChildLocked(treeDocumentId, subfolderName, wantDirectory = true)?.let { return it }
        val created = DocumentsContract.createDocument(
            contentResolver,
            rootDocumentUri,
            DocumentsContract.Document.MIME_TYPE_DIR,
            subfolderName
        ) ?: return null
        val docId = DocumentsContract.getDocumentId(created)
        return querySingleDocumentLocked(created, docId)
            ?: DocEntry(
                documentId = docId,
                uri = created,
                displayName = subfolderName,
                mimeType = DocumentsContract.Document.MIME_TYPE_DIR,
                lastModified = System.currentTimeMillis(),
                size = 0L,
                flags = 0
            )
    }

    private fun findChildLocked(
        parentDocumentId: String,
        name: String,
        wantDirectory: Boolean
    ): DocEntry? = queryChildrenLocked(parentDocumentId).firstOrNull { entry ->
        entry.displayName == name && entry.isDirectory == wantDirectory
    }

    private fun queryChildrenLocked(parentDocumentId: String): List<DocEntry> {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocumentId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_FLAGS
        )
        val result = mutableListOf<DocEntry>()
        contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
            val idIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            val mimeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
            val modIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
            val sizeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
            val flagsIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_FLAGS)
            while (cursor.moveToNext()) {
                val docId = if (idIdx >= 0 && !cursor.isNull(idIdx)) cursor.getString(idIdx) else continue
                val displayName = if (nameIdx >= 0 && !cursor.isNull(nameIdx)) cursor.getString(nameIdx) else continue
                val mime = if (mimeIdx >= 0 && !cursor.isNull(mimeIdx)) cursor.getString(mimeIdx) else ""
                val lastMod = if (modIdx >= 0 && !cursor.isNull(modIdx)) cursor.getLong(modIdx) else 0L
                val size = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) cursor.getLong(sizeIdx) else -1L
                val flags = if (flagsIdx >= 0 && !cursor.isNull(flagsIdx)) cursor.getInt(flagsIdx) else 0
                result.add(
                    DocEntry(
                        documentId = docId,
                        uri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId),
                        displayName = displayName,
                        mimeType = mime,
                        lastModified = lastMod,
                        size = size,
                        flags = flags
                    )
                )
            }
        } ?: throw IOException("ContentProvider returned null cursor for $displayName")
        return result
    }

    private fun querySingleDocumentLocked(uri: Uri, documentId: String): DocEntry? {
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_FLAGS
        )
        return try {
            contentResolver.query(uri, projection, null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return null
                val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val mimeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                val modIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                val sizeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
                val flagsIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_FLAGS)
                DocEntry(
                    documentId = documentId,
                    uri = uri,
                    displayName = if (nameIdx >= 0 && !cursor.isNull(nameIdx)) cursor.getString(nameIdx) else "",
                    mimeType = if (mimeIdx >= 0 && !cursor.isNull(mimeIdx)) cursor.getString(mimeIdx) else "",
                    lastModified = if (modIdx >= 0 && !cursor.isNull(modIdx)) cursor.getLong(modIdx) else 0L,
                    size = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) cursor.getLong(sizeIdx) else -1L,
                    flags = if (flagsIdx >= 0 && !cursor.isNull(flagsIdx)) cursor.getInt(flagsIdx) else 0
                )
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun readBytesLocked(uri: Uri, fileName: String): ByteArray {
        val stream = contentResolver.openInputStream(uri)
            ?: throw IOException("Could not open input stream for $fileName")
        return stream.use { it.readBytes() }
    }

    private fun verifyWrittenBytesLocked(uri: Uri, intendedBytes: ByteArray, fileName: String): Boolean {
        return try {
            readBytesLocked(uri, fileName).contentEquals(intendedBytes)
        } catch (_: Throwable) {
            false
        }
    }

    private fun writeBytesTruncatingLocked(uri: Uri, bytes: ByteArray, fileName: String) {
        val modes = listOf("wt", "rwt", "w")
        var lastError: Throwable? = null
        for (mode in modes) {
            try {
                val stream = contentResolver.openOutputStream(uri, mode)
                if (stream != null) {
                    stream.use { out ->
                        out.write(bytes)
                        out.flush()
                    }
                    return
                }
            } catch (e: IllegalArgumentException) {
                lastError = e
            }
        }
        throw IOException("Could not open output stream for $fileName", lastError)
    }

    private fun mimeTypeFor(fileName: String): String =
        if (fileName.endsWith(".tsv", ignoreCase = true)) {
            "text/tab-separated-values"
        } else {
            "text/plain"
        }

    private fun permissionRevokedException(cause: SecurityException): BackendException =
        BackendException(
            message = "Access to “$displayName” was lost. Reconnect the folder in Settings.",
            isOfflineOrTransient = false,
            isPermissionRevoked = true,
            cause = cause
        )

    companion object {
        fun unverifiedWriteMessage(folderName: String): String =
            "Couldn't verify the save to “$folderName”; your reminders are safe on this phone"

        fun resolveDisplayName(context: Context, treeUri: Uri): String {
            return try {
                val docId = DocumentsContract.getTreeDocumentId(treeUri)
                val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                val queried = context.applicationContext.contentResolver.query(
                    docUri,
                    arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                    null,
                    null,
                    null
                )?.use { cursor ->
                    if (cursor.moveToFirst() && !cursor.isNull(0)) {
                        cursor.getString(0)?.takeIf { it.isNotBlank() }
                    } else {
                        null
                    }
                }
                if (queried != null) return queried

                val afterColon = docId.substringAfter(':', docId).trim('/')
                val lastSegment = afterColon.substringAfterLast('/').trim()
                lastSegment.ifEmpty { "Selected Folder" }
            } catch (_: Throwable) {
                treeUri.lastPathSegment?.substringAfterLast(':')?.substringAfterLast('/')
                    ?.takeIf { it.isNotBlank() }
                    ?: "Selected Folder"
            }
        }
    }
}
