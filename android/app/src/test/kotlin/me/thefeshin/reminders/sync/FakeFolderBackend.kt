package me.thefeshin.reminders.sync

import kotlinx.coroutines.delay
import java.nio.charset.StandardCharsets
import java.util.concurrent.atomic.AtomicInteger

/**
 * In-memory [FolderBackend] for deterministic JVM tests with fault injection:
 * - forced conflicts (with optional concurrent external edits)
 * - offline/transient read or write failures
 * - hard write failures on specific files
 * - permission-revoked failures
 * - configurable write latency (slow writes)
 */
class FakeFolderBackend(
    override val displayName: String = "SharedReminders",
    override val providerKind: SyncProviderKind = SyncProviderKind.DEVICE_FOLDER
) : FolderBackend {

    private data class StoredFile(
        val bytes: ByteArray,
        val version: String
    )

    private val versionCounter = AtomicInteger(0)
    private val files = linkedMapOf<String, StoredFile>()
    private val subfolders = linkedMapOf<String, LinkedHashMap<String, StoredFile>>()

    var offline: Boolean = false
    var permissionRevoked: Boolean = false
    var writeDelayMs: Long = 0L

    /** If set, called right before every write; returning non-null overrides the write result. */
    var writeInterceptor: ((name: String, bytes: ByteArray, expectedVersion: String?) -> WriteResult?)? = null

    /** If set, called right before every read; returning non-null overrides the read (or may throw). */
    var readInterceptor: ((name: String) -> FileSnapshot?)? = null

    /**
     * If set, transforms the bytes actually stored on disk for a write (e.g. to simulate a
     * truncated / short SAF write while returning `WriteResult.Ok`).
     */
    var writeBytesMutator: ((name: String, bytes: ByteArray) -> ByteArray)? = null

    /** Counts successful writes per file for assertions. */
    val writeCounts = mutableMapOf<String, Int>()
    val writeHistory = mutableListOf<String>()

    fun putText(name: String, text: String): String {
        val version = "v${versionCounter.incrementAndGet()}"
        files[name] = StoredFile(text.toByteArray(StandardCharsets.UTF_8), version)
        return version
    }

    fun getText(name: String): String? =
        files[name]?.bytes?.toString(StandardCharsets.UTF_8)

    fun getSubfolderText(subfolder: String, name: String): String? =
        subfolders[subfolder]?.get(name)?.bytes?.toString(StandardCharsets.UTF_8)

    fun listSubfolderNames(subfolder: String): List<String> =
        subfolders[subfolder]?.keys?.sorted().orEmpty()

    override suspend fun read(name: String): FileSnapshot? {
        if (permissionRevoked) {
            throw BackendException("Permission revoked", isOfflineOrTransient = false, isPermissionRevoked = true)
        }
        if (offline) {
            throw BackendException("Backend offline", isOfflineOrTransient = true)
        }
        readInterceptor?.invoke(name)?.let { return it }
        val entry = files[name] ?: return null
        return FileSnapshot(entry.bytes.copyOf(), entry.version)
    }

    override suspend fun write(name: String, bytes: ByteArray, expectedVersion: String?): WriteResult {
        if (writeDelayMs > 0L) {
            delay(writeDelayMs)
        }
        if (permissionRevoked) {
            return WriteResult.Error("Permission revoked", isOfflineOrTransient = false, isPermissionRevoked = true)
        }
        if (offline) {
            return WriteResult.Error("Backend offline", isOfflineOrTransient = true)
        }
        writeInterceptor?.invoke(name, bytes, expectedVersion)?.let { return it }

        val existing = files[name]
        if (expectedVersion == null) {
            if (existing != null) return WriteResult.Conflict
        } else {
            if (existing == null || existing.version != expectedVersion) {
                return WriteResult.Conflict
            }
        }

        val storedBytes = writeBytesMutator?.invoke(name, bytes) ?: bytes
        val newVersion = "v${versionCounter.incrementAndGet()}"
        files[name] = StoredFile(storedBytes.copyOf(), newVersion)
        writeCounts[name] = (writeCounts[name] ?: 0) + 1
        writeHistory.add("$name:$newVersion")
        return WriteResult.Ok(newVersion)
    }

    override suspend fun exists(name: String): Boolean {
        if (permissionRevoked) {
            throw BackendException("Permission revoked", isOfflineOrTransient = false, isPermissionRevoked = true)
        }
        if (offline) {
            throw BackendException("Backend offline", isOfflineOrTransient = true)
        }
        return name in files
    }

    override suspend fun listNames(): List<String> {
        if (permissionRevoked) {
            throw BackendException("Permission revoked", isOfflineOrTransient = false, isPermissionRevoked = true)
        }
        if (offline) {
            throw BackendException("Backend offline", isOfflineOrTransient = true)
        }
        return files.keys.sorted()
    }

    override suspend fun moveToSubfolder(
        fileName: String,
        subfolderName: String,
        destinationName: String
    ): WriteResult {
        if (permissionRevoked) {
            return WriteResult.Error("Permission revoked", isOfflineOrTransient = false, isPermissionRevoked = true)
        }
        if (offline) {
            return WriteResult.Error("Backend offline", isOfflineOrTransient = true)
        }
        val source = files[fileName] ?: return WriteResult.Error("File $fileName not found")
        val targetMap = subfolders.getOrPut(subfolderName) { linkedMapOf() }
        val finalName = ConflictCopyDetector.nonCollidingName(destinationName, targetMap.keys)
        val newVersion = "v${versionCounter.incrementAndGet()}"
        targetMap[finalName] = StoredFile(source.bytes.copyOf(), newVersion)
        files.remove(fileName)
        return WriteResult.Ok(newVersion)
    }
}
