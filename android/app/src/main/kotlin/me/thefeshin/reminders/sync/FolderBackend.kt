package me.thefeshin.reminders.sync

import java.io.IOException
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import java.util.zip.CRC32

/**
 * Storage provider kind for reminders sync.
 *
 * Phase 1d-1 implements [LOCAL] and [DEVICE_FOLDER] (Android SAF).
 * [ONEDRIVE] (1d-2) and [GOOGLE_DRIVE] (1d-3) plug into the same [FolderBackend] interface.
 */
enum class SyncProviderKind(
    val wireValue: String,
    val displayName: String,
    val requiresNetwork: Boolean
) {
    LOCAL("local", "This phone", requiresNetwork = false),
    DEVICE_FOLDER("device_folder", "Folder on this phone", requiresNetwork = false),
    ONEDRIVE("onedrive", "OneDrive", requiresNetwork = true),
    GOOGLE_DRIVE("google_drive", "Google Drive", requiresNetwork = true);

    val isRemote: Boolean get() = this != LOCAL

    companion object {
        fun fromWireValue(raw: String?): SyncProviderKind? =
            entries.firstOrNull { it.wireValue.equals(raw, ignoreCase = true) }
    }
}

/**
 * Snapshot of a file read from a [FolderBackend].
 *
 * [version] is opaque to callers (SAF uses lastModified + size + CRC32; OneDrive uses eTag;
 * Google Drive uses version/modifiedTime).
 */
data class FileSnapshot(
    val bytes: ByteArray,
    val version: String
) {
    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is FileSnapshot) return false
        return version == other.version && bytes.contentEquals(other.bytes)
    }

    override fun hashCode(): Int {
        var result = bytes.contentHashCode()
        result = 31 * result + version.hashCode()
        return result
    }
}

sealed interface WriteResult {
    data class Ok(val newVersion: String) : WriteResult
    data object Conflict : WriteResult
    data class Error(
        val message: String,
        val isOfflineOrTransient: Boolean = false,
        val isPermissionRevoked: Boolean = false,
        val isUnverifiedWrite: Boolean = false,
        val cause: Throwable? = null
    ) : WriteResult
}

/**
 * Exception thrown by [FolderBackend.read], [FolderBackend.exists], [FolderBackend.listNames],
 * or surfaced from failed writes.
 */
open class BackendException(
    override val message: String,
    val isOfflineOrTransient: Boolean = false,
    val isPermissionRevoked: Boolean = false,
    val isUnverifiedWrite: Boolean = false,
    cause: Throwable? = null
) : IOException(message, cause)

/**
 * File-level, backend-neutral storage contract shared by local app storage, Android SAF folders,
 * and future OneDrive / Google Drive backends.
 */
interface FolderBackend {
    val displayName: String
    val providerKind: SyncProviderKind

    /**
     * `true` when the backend saves pre-write backups itself right before in-place overwrites
     * (e.g. [SafTreeBackend]). Otherwise [SyncingReminderRepository] saves the pre-write backup.
     */
    val handlesPreWriteBackup: Boolean get() = false

    /**
     * `true` when the backend performs its own post-write read-back verification and single retry
     * (e.g. [SafTreeBackend]). Otherwise [SyncingReminderRepository] verifies read-back itself.
     */
    val handlesWriteVerification: Boolean get() = false

    /**
     * Reads [name] from the folder. Returns `null` if the file does not exist.
     * Throws [BackendException] on I/O, network, or permission failures.
     */
    suspend fun read(name: String): FileSnapshot?

    /**
     * Writes [bytes] to [name] conditional on [expectedVersion]:
     * - `expectedVersion == null` expects the file not to exist yet (returns [WriteResult.Conflict] if it exists).
     * - `expectedVersion != null` expects the current version to match (returns [WriteResult.Conflict] on mismatch or missing file).
     */
    suspend fun write(name: String, bytes: ByteArray, expectedVersion: String?): WriteResult

    suspend fun exists(name: String): Boolean

    /**
     * Lists direct child file names in the folder (excluding subdirectories).
     */
    suspend fun listNames(): List<String>

    /**
     * Moves [fileName] into [subfolderName] (creating [subfolderName] if needed) under [destinationName].
     * Implementations must never delete [fileName] without ensuring the destination copy exists.
     */
    suspend fun moveToSubfolder(
        fileName: String,
        subfolderName: String,
        destinationName: String = fileName
    ): WriteResult
}

/**
 * Strict UTF-8 codec (`docs/FORMAT.md` §1.2) and version fingerprinting helpers.
 */
object Utf8Strict {
    fun decode(bytes: ByteArray, fileName: String): String {
        val decoder = StandardCharsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
        return try {
            decoder.decode(ByteBuffer.wrap(bytes)).toString()
        } catch (e: CharacterCodingException) {
            throw BackendException(
                message = "Invalid UTF-8 in $fileName",
                isOfflineOrTransient = false,
                cause = e
            )
        }
    }

    fun encode(text: String): ByteArray = text.toByteArray(StandardCharsets.UTF_8)

    fun crc32Hex(bytes: ByteArray): String {
        val crc = CRC32()
        crc.update(bytes)
        return java.lang.Long.toHexString(crc.value)
    }

    fun versionToken(lastModified: Long, bytes: ByteArray): String =
        "$lastModified:${bytes.size}:${crc32Hex(bytes)}"
}
