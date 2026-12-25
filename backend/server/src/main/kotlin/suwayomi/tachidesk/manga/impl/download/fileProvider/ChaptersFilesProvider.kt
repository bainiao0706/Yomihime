package suwayomi.tachidesk.manga.impl.download.fileProvider

import eu.kanade.tachiyomi.source.local.metadata.COMIC_INFO_FILE
import io.github.oshai.kotlinlogging.KotlinLogging
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import libcore.net.MimeUtils
import org.apache.commons.compress.archivers.zip.ZipArchiveEntry
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.jetbrains.exposed.v1.jdbc.update
import suwayomi.tachidesk.manga.impl.Page
import suwayomi.tachidesk.manga.impl.chapter.getChapterDownloadReady
import suwayomi.tachidesk.manga.impl.download.DownloadPathSettings
import suwayomi.tachidesk.manga.impl.download.PageDownloadLimiter
import suwayomi.tachidesk.manga.impl.download.model.DownloadQueueItem
import suwayomi.tachidesk.manga.impl.util.KoreaderHelper
import suwayomi.tachidesk.manga.impl.util.createComicInfoFile
import suwayomi.tachidesk.manga.impl.util.getChapterCbzPath
import suwayomi.tachidesk.manga.impl.util.getChapterDownloadPath
import suwayomi.tachidesk.manga.impl.util.getChapterStagingPath
import suwayomi.tachidesk.manga.impl.util.storage.ImageUtil
import suwayomi.tachidesk.manga.model.table.ChapterTable
import suwayomi.tachidesk.manga.model.table.MangaTable
import java.io.File
import java.io.InputStream
import javax.imageio.ImageIO

sealed class FileType {
    data class RegularFile(
        val file: File,
    ) : FileType()

    data class ZipFile(
        val entry: ZipArchiveEntry,
    ) : FileType()

    fun getName(): String =
        when (this) {
            is RegularFile -> {
                this.file.name
            }

            is ZipFile -> {
                this.entry.name
            }
        }

    fun getExtension(): String =
        when (this) {
            is RegularFile -> {
                this.file.extension
            }

            is ZipFile -> {
                this.entry.name.substringAfterLast(".")
            }
        }
}

/*
* Base class for downloaded chapter files provider, example: Folder, Archive
*/
abstract class ChaptersFilesProvider<Type : FileType>(
    val mangaId: Int,
    val chapterId: Int,
) : DownloadedFilesProvider {
    protected val logger = KotlinLogging.logger {}

    protected abstract suspend fun getImageFiles(): List<Type>

    protected abstract suspend fun getImageInputStream(image: Type): InputStream

    suspend fun getImageImpl(index: Int): Pair<InputStream, String> {
        val images = getImageFiles().filter { it.getName() != COMIC_INFO_FILE }.sortedBy { it.getName() }

        if (images.isEmpty()) {
            throw NoSuchElementException("no downloaded images found")
        }

        val image = images[index]
        val imageFileType = image.getExtension()

        return Pair(getImageInputStream(image).buffered(), MimeUtils.guessMimeTypeFromExtension(imageFileType) ?: "image/$imageFileType")
    }

    suspend fun getImageCount(): Int = getImageFiles().filter { it.getName() != COMIC_INFO_FILE }.size

    override suspend fun getImage(): RetrieveFile1Args<Int> = RetrieveFile1Args(::getImageImpl)

    /**
     * Extract the existing download to the base download folder (see [getChapterDownloadPath])
     */
    protected abstract suspend fun extractExistingDownload()

    protected abstract suspend fun handleSuccessfulDownload(files: List<File>)

    private fun verifiedPages(folder: File, pageCount: Int): List<File> {
        val pages = folder.listFiles().orEmpty()
            .filter { it.isFile && it.name != COMIC_INFO_FILE && it.extension != "tmp" }
            .groupBy { it.nameWithoutExtension }
        return (0 until pageCount).map { index ->
            val name = Page.getPageName(index, pageCount)
            val candidates = pages[name] ?: error("Missing page $name in chapter $chapterId")
            try {
                val page = candidates.single()
                val type = ImageUtil.findImageType { page.inputStream() }
                // Some formats are decoded only by the client on JVMs without a matching ImageIO plugin.
                val clientOnly = type == ImageUtil.ImageType.AVIF || type == ImageUtil.ImageType.HEIF || type == ImageUtil.ImageType.JXL
                if (clientOnly && !ImageIO.getImageReadersByMIMEType(type.mime).hasNext()) {
                    check(page.length() > 12)
                } else {
                    checkNotNull(ImageIO.read(page)).flush()
                }
                page
            } catch (e: Exception) {
                // Invalidate only generated staging files so a retry fetches this page again.
                candidates.forEach { it.delete() }
                throw IllegalStateException("Invalid page $name in chapter $chapterId", e)
            }
        }
    }

    private suspend fun downloadImpl(
        download: DownloadQueueItem,
        limiter: PageDownloadLimiter,
        step: suspend (DownloadQueueItem) -> Unit,
    ): Boolean {
        val existingDownloadPageCount =
            try {
                getImageCount()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                0
            }
        val pageCount = download.pageCount

        check(pageCount > 0) { "pageCount must be greater than 0 - ChapterForDownload#getChapterDownloadReady not called" }
        check(existingDownloadPageCount == 0 || existingDownloadPageCount == pageCount) {
            "existingDownloadPageCount must be 0 or equal to pageCount - ChapterForDownload#getChapterDownloadReady not called"
        }

        val doesUnrecognizedDownloadExist = existingDownloadPageCount == pageCount
        if (doesUnrecognizedDownloadExist) {
            download.progress = 1f
            step(download)

            return true
        }

        extractExistingDownload()

        val cacheChapterDir = getChapterStagingPath(mangaId, chapterId, pageCount)
        val downloadCacheFolder = File(cacheChapterDir)
        downloadCacheFolder.mkdirs()

        val completedFiles =
            downloadCacheFolder.listFiles().orEmpty().asSequence()
                .filter { it.isFile && it.extension.isNotEmpty() && it.extension != "tmp" }
                .map { it.nameWithoutExtension }
                .toSet()

        var completedPages = 0
        val progressMutex = Mutex()
        suspend fun completePage() {
            progressMutex.withLock {
                completedPages++
                download.progress = completedPages.toFloat() / pageCount
                step(download)
            }
        }

        coroutineScope {
            for (pageNum in 0 until pageCount) {
                val fileName = Page.getPageName(pageNum, pageCount)
                if (fileName in completedFiles) {
                    completePage()
                    continue
                }

                limiter.launchPage(this) {
                    downloadPage(download, pageNum, downloadCacheFolder, fileName)
                    completePage()
                }
            }
        }

        val includeComicInfo = DownloadPathSettings.isIncludeComicInfo()
        val extraFiles =
            if (includeComicInfo) {
                createComicInfoFile(
                    downloadCacheFolder.toPath(),
                    transaction {
                        MangaTable.selectAll().where { MangaTable.id eq mangaId }.first()
                    },
                    transaction {
                        ChapterTable.selectAll().where { ChapterTable.id eq chapterId }.first()
                    },
                )
                listOf(File(downloadCacheFolder, COMIC_INFO_FILE))
            } else {
                emptyList()
            }

        val pages = withContext(Dispatchers.IO) { verifiedPages(downloadCacheFolder, pageCount) }
        handleSuccessfulDownload(pages + extraFiles)

        // Calculate and save Koreader hash for CBZ files
        val chapterFile = File(getChapterCbzPath(mangaId, chapterId))
        if (chapterFile.exists()) {
            val koreaderHash = KoreaderHelper.hashContents(chapterFile.inputStream())
            if (koreaderHash != null) {
                transaction {
                    ChapterTable.update({ ChapterTable.id eq chapterId }) {
                        it[ChapterTable.koreaderHash] = koreaderHash
                    }
                }
            }
        }

        File(cacheChapterDir).deleteRecursively()

        return true
    }

    private suspend fun downloadPage(
        download: DownloadQueueItem,
        pageNum: Int,
        cacheFolder: File,
        fileName: String,
    ) {
        for (attempt in 1..3) {
            try {
                withContext(Dispatchers.IO) {
                    Page.getPageImageDownload(download.mangaId, download.chapterId, pageNum, cacheFolder, fileName)
                }
                return
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (attempt == 3) throw e
                logger.debug(e) { "Retrying page $pageNum of chapter ${download.chapterId}" }
                delay(500L * attempt)
            }
        }
    }

    /**
     * This function should never be called without calling [getChapterDownloadReady] beforehand.
     */
    override fun download(): FileDownload3Args<DownloadQueueItem, PageDownloadLimiter, suspend (DownloadQueueItem) -> Unit> =
        FileDownload3Args(::downloadImpl)

    abstract override suspend fun delete(): Boolean

    abstract suspend fun getAsArchiveStream(): Pair<InputStream, Long>

    abstract suspend fun getArchiveSize(): Long
}
