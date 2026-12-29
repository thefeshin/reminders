package me.thefeshin.reminders.sync

import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * [FolderBackend] backed by a plain local filesystem directory (app-private `filesDir` by default).
 */
class LocalAppBackend(
    val directory: File,
    override val displayName: String = "This phone",
    override val providerKind: SyncProviderKind = SyncProviderKind.LOCAL,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO
) : FolderBackend {

    private val mutex = Mutex()

    override suspend fun read(name: String): FileSnapshot? = withContext(ioDispatcher) {
        mutex.withLock {
            val file = File(directory, name)
            if (!file.exists() || !file.isFile) return@withLock null
            try {
                val bytes = file.readBytes()
                val version = Utf8Strict.versionToken(file.lastModified(), bytes)
                FileSnapshot(bytes = bytes, version = version)
            } catch (e: IOException) {
                throw BackendException("Could not read $name: ${e.message}", isOfflineOrTransient = false, cause = e)
            }
        }
    }

    override suspend fun write(
        name: String,
        bytes: ByteArray,
        expectedVersion: String?
    ): WriteResult = withContext(ioDispatcher) {
        mutex.withLock {
            val file = File(directory, name)
            val exists = file.exists() && file.isFile
            if (expectedVersion == null) {
                if (exists) return@withLock WriteResult.Conflict
            } else {
                if (!exists) return@withLock WriteResult.Conflict
                val currentBytes = try {
                    file.readBytes()
                } catch (e: IOException) {
                    return@withLock WriteResult.Error("Could not read $name: ${e.message}", cause = e)
                }
                val currentVersion = Utf8Strict.versionToken(file.lastModified(), currentBytes)
                if (currentVersion != expectedVersion) {
                    return@withLock WriteResult.Conflict
                }
            }

            try {
                atomicWriteBytes(file, bytes)
                val newVersion = Utf8Strict.versionToken(file.lastModified(), bytes)
                WriteResult.Ok(newVersion)
            } catch (e: IOException) {
                WriteResult.Error("Could not write $name: ${e.message}", cause = e)
            }
        }
    }

    override suspend fun exists(name: String): Boolean = withContext(ioDispatcher) {
        mutex.withLock {
            val file = File(directory, name)
            file.exists() && file.isFile
        }
    }

    override suspend fun listNames(): List<String> = withContext(ioDispatcher) {
        mutex.withLock {
            if (!directory.exists() || !directory.isDirectory) return@withLock emptyList()
            directory.listFiles()
                ?.filter { it.isFile }
                ?.map { it.name }
                ?.sorted()
                .orEmpty()
        }
    }

    override suspend fun moveToSubfolder(
        fileName: String,
        subfolderName: String,
        destinationName: String
    ): WriteResult = withContext(ioDispatcher) {
        mutex.withLock {
            val source = File(directory, fileName)
            if (!source.exists() || !source.isFile) {
                return@withLock WriteResult.Error("File $fileName not found")
            }
            val subfolder = File(directory, subfolderName)
            if (!subfolder.exists() && !subfolder.mkdirs()) {
                return@withLock WriteResult.Error("Could not create $subfolderName folder")
            }
            val existingNames = subfolder.listFiles()?.mapTo(mutableSetOf()) { it.name }.orEmpty()
            val finalName = ConflictCopyDetector.nonCollidingName(destinationName, existingNames)
            val dest = File(subfolder, finalName)
            try {
                try {
                    Files.move(source.toPath(), dest.toPath(), StandardCopyOption.ATOMIC_MOVE)
                } catch (_: UnsupportedOperationException) {
                    Files.move(source.toPath(), dest.toPath())
                }
                val bytes = dest.readBytes()
                WriteResult.Ok(Utf8Strict.versionToken(dest.lastModified(), bytes))
            } catch (e: IOException) {
                WriteResult.Error("Could not move $fileName to $subfolderName: ${e.message}", cause = e)
            }
        }
    }

    companion object {
        fun atomicWriteBytes(target: File, bytes: ByteArray) {
            val parent = target.parentFile
            if (parent != null && !parent.exists() && !parent.mkdirs()) {
                throw IOException("Could not create directory: $parent")
            }
            val tempFile = File.createTempFile(".${target.name}.", ".tmp", parent)
            try {
                FileOutputStream(tempFile).use { fos ->
                    fos.write(bytes)
                    fos.flush()
                    try {
                        fos.fd.sync()
                    } catch (_: Throwable) {
                        // Ignore fsync failure on filesystems that don't support it.
                    }
                }
                try {
                    Files.move(
                        tempFile.toPath(),
                        target.toPath(),
                        StandardCopyOption.ATOMIC_MOVE,
                        StandardCopyOption.REPLACE_EXISTING
                    )
                } catch (_: UnsupportedOperationException) {
                    Files.move(
                        tempFile.toPath(),
                        target.toPath(),
                        StandardCopyOption.REPLACE_EXISTING
                    )
                }
            } catch (t: Throwable) {
                tempFile.delete()
                throw t
            }
        }
    }
}
