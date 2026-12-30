package cn.youzifeile.chirp.data

import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class AttachmentCacheTest {
    @Test fun emptyCacheIsDistinctFromZeroByteTransfersAndLeftovers() = runBlocking {
        val dir = Files.createTempDirectory("chirp-usage-").toFile()
        try {
            val cache = AttachmentCache(dir)
            val empty = AttachmentCache.Usage(0L, false)
            val reserved = AttachmentCache.Usage(0L, true)
            assertEquals(empty, cache.usage())
            val lease = cache.lease()
            assertEquals(reserved, cache.usage())
            cache.prepare(lease)
            assertEquals(reserved, cache.usage())
            cache.clean(lease, Job().apply { complete() })
            cache.clearIdle()
            assertEquals(empty, cache.usage())
            File(dir, LocalStorage.ATTACHMENTS + "/partial").createNewFile()
            assertEquals(reserved, cache.usage())
            cache.clearIdle()
            assertEquals(empty, cache.usage())
        } finally { dir.deleteRecursively() }
    }

    @Test fun cleanupStaysInsideTheCacheAndSkipsLinkedFilesWhenCounting() = runBlocking {
        val dir = Files.createTempDirectory("chirp-files-").toFile()
        try {
            val root = File(dir, LocalStorage.ATTACHMENTS)
            val library = File(dir, "library").apply { mkdir() }
            val saved = File(library, "export").apply { writeBytes(ByteArray(40)) }
            Files.createSymbolicLink(root.toPath(), library.toPath())
            val cache = AttachmentCache(dir)
            val lease = cache.lease()
            cache.prepare(lease)
            assertTrue(saved.isFile)
            assertFalse(Files.isSymbolicLink(root.toPath()))
            Files.createSymbolicLink(File(lease.directory, "link").toPath(), library.toPath())
            File(lease.directory, "partial").writeBytes(ByteArray(12))
            assertEquals(12L, cache.bytes())
            cache.clean(lease, Job().apply { complete() })
            cache.clearIdle()
            assertEquals(0L, cache.bytes())
            assertEquals(40L, saved.length())
        } finally { dir.deleteRecursively() }
    }

    @Test fun clearingWaitsForWritersAndLeavesANewLeaseAlone() = runBlocking {
        val dir = Files.createTempDirectory("chirp-cache-").toFile()
        try {
            val old = File(dir, LocalStorage.ATTACHMENTS + "/previous/unfinished")
            old.parentFile!!.mkdirs()
            old.writeBytes(byteArrayOf(1))
            val cache = AttachmentCache(dir)
            val previous = cache.lease()
            cache.prepare(previous)
            assertFalse(old.exists())
            val part = File(previous.directory, "partial").apply { writeBytes(byteArrayOf(1)) }
            val writer = Job()
            cache.clean(previous, writer)
            assertTrue(runCatching { cache.prepare(previous) }.isFailure)
            val live = cache.lease()
            cache.prepare(live)
            val next = File(live.directory, "file").apply { writeBytes(ByteArray(17)) }
            val clearing = async(start = CoroutineStart.UNDISPATCHED) { cache.clearIdle() }
            assertTrue(part.exists())
            assertFalse(clearing.isCompleted)
            writer.complete()
            clearing.await()
            assertFalse(part.exists())
            assertTrue(next.exists())
            assertEquals(17L, cache.bytes())
            assertTrue(runCatching { cache.prepare(previous) }.isFailure)
            cache.clean(live, writer)
            cache.clearIdle()
            assertEquals(0L, cache.bytes())
        } finally { dir.deleteRecursively() }
    }
}
