package suwayomi.tachidesk.manga.impl

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import eu.kanade.tachiyomi.source.local.LocalSource
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.online.HttpSource
import io.github.oshai.kotlinlogging.KotlinLogging
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import libcore.net.MimeUtils
import org.jetbrains.exposed.v1.core.and
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.jetbrains.exposed.v1.jdbc.update
import suwayomi.tachidesk.graphql.types.DownloadConversion
import suwayomi.tachidesk.manga.impl.chapter.refreshChapterPageList
import suwayomi.tachidesk.manga.impl.util.getChapterCachePath
import suwayomi.tachidesk.manga.impl.util.source.GetSource.getSourceOrNull
import suwayomi.tachidesk.manga.impl.util.storage.ImageResponse.getImageResponse
import suwayomi.tachidesk.manga.impl.util.storage.ImageUtil
import suwayomi.tachidesk.manga.model.table.ChapterTable
import suwayomi.tachidesk.manga.model.table.MangaTable
import suwayomi.tachidesk.manga.model.table.PageTable
import suwayomi.tachidesk.server.serverConfig
import suwayomi.tachidesk.server.settings.userConfig
import suwayomi.tachidesk.server.settings.value
import suwayomi.tachidesk.util.ConversionUtil
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import javax.imageio.IIOImage
import javax.imageio.ImageIO
import javax.imageio.ImageWriteParam
import javax.imageio.ImageWriter

object Page {
    private val logger = KotlinLogging.logger {}
    private val conversionPermits = Semaphore(2)

    /**
     * A page might have a imageUrl ready from the get go, or we might need to
     * go an extra step and call fetchImageUrl to get it.
     */
    suspend fun getTrueImageUrl(
        page: Page,
        source: HttpSource,
    ): String {
        if (page.imageUrl == null) {
            page.imageUrl = source.getImageUrl(page)
        }
        return page.imageUrl!!
    }

    suspend fun getPageImage(
        mangaId: Int,
        chapterId: Int? = null,
        chapterIndex: Int? = null,
        index: Int,
    ): Pair<InputStream, String> = getPageImage(mangaId, chapterId, chapterIndex, index, downloadFolder = null)

    private suspend fun getPageImage(
        mangaId: Int,
        chapterId: Int?,
        chapterIndex: Int?,
        index: Int,
        downloadFolder: File?,
    ): Pair<InputStream, String> {
        require(index >= 0) { "Page index must be non-negative" }
        val mangaEntry = transaction { MangaTable.selectAll().where { MangaTable.id eq mangaId }.first() }
        val chapterEntry =
            transaction {
                if (chapterId != null) {
                    ChapterTable
                        .selectAll()
                        .where { ChapterTable.id eq chapterId }
                        .first()
                } else {
                    ChapterTable
                        .selectAll()
                        .where { ChapterTable.manga eq mangaId and (ChapterTable.sourceOrder eq chapterIndex!!) }
                        .first()
                }
            }
        val chapterId = chapterEntry[ChapterTable.id].value

        try {
            if (chapterEntry[ChapterTable.isDownloaded]) {
                return ChapterDownloadHelper.getImage(mangaId, chapterId, index)
            }
        } catch (_: Exception) {
            // ignore and fetch again
        }

        var pageCount = chapterEntry[ChapterTable.pageCount]
        var cachedPage = findPage(chapterId, index)
        if (cachedPage == null && chapterIndex != null) {
            pageCount = refreshChapterPageList(mangaId, chapterId, reuseCachedPages = true)
            cachedPage = findPage(chapterId, index)
        }
        val pageEntry = cachedPage ?: throw NoSuchElementException("Page $index not found for chapter $chapterId")
        val tachiyomiPage =
            Page(
                pageEntry[PageTable.index],
                pageEntry[PageTable.url],
                pageEntry[PageTable.imageUrl],
            )

        // we treat Local source differently
        if (mangaEntry[MangaTable.sourceReference] == LocalSource.ID) {
            // is of archive format
            if (LocalSource.pageCache.containsKey(chapterEntry[ChapterTable.url])) {
                val pageStream = LocalSource.pageCache[chapterEntry[ChapterTable.url]]!![index]
                return pageStream() to (ImageUtil.findImageType { pageStream() }?.mime ?: "image/jpeg")
            }

            // is of directory format
            val imageFile = File(tachiyomiPage.imageUrl!!)
            return imageFile.inputStream() to (ImageUtil.findImageType { imageFile.inputStream() }?.mime ?: "image/jpeg")
        }

        val source =
            getSourceOrNull(mangaEntry[MangaTable.sourceReference]) as? HttpSource
                ?: throw NoSuchElementException("Image source ${mangaEntry[MangaTable.sourceReference]} is unavailable")

        if (pageEntry[PageTable.imageUrl] == null) {
            val trueImageUrl = getTrueImageUrl(tachiyomiPage, source)
            transaction {
                PageTable.update({ (PageTable.chapter eq chapterId) and (PageTable.index eq index) }) {
                    it[imageUrl] = trueImageUrl
                }
            }
        }

        val fileName = getPageName(index, pageCount)

        val cacheSaveDir = downloadFolder?.path ?: getChapterCachePath(mangaId, chapterId)

        // Note: don't care about invalidating cache because OS cache is not permanent
        return getImageResponse(cacheSaveDir, fileName) {
            if (downloadFolder != null) source.getImageForDownload(tachiyomiPage) else source.getImage(tachiyomiPage)
        }
    }

    private fun findPage(chapterId: Int, index: Int) =
        transaction {
            PageTable
                .selectAll()
                .where { (PageTable.chapter eq chapterId) and (PageTable.index eq index) }
                .firstOrNull()
        }

    suspend fun getPageImageServe(
        userId: Int,
        mangaId: Int,
        chapterIndex: Int,
        index: Int,
        format: String? = null,
    ): Pair<InputStream, String> {
        val (inputStream, mime) =
            getPageImage(
                mangaId = mangaId,
                chapterIndex = chapterIndex,
                index = index,
            )
        val conversions = userConfig.serveConversions.value(userId)
        val defaultConversion = conversions["default"]
        val formatConversion = format?.let { DownloadConversion(target = it) }
        val conversion =
            formatConversion
                ?: conversions[mime]
                ?: defaultConversion
                ?: return inputStream to mime

        val converted =
            try {
                convertImageResponse(
                    image = inputStream,
                    mime = mime,
                    conversion = conversion,
                )
            } catch (e: Exception) {
                logger.error(e) { "Error while post-processing image" }
                // re-open cached image in case of an error, since conversion likely (partially) consumed the input stream
                // so it's likely not possible to serve it
                getPageImage(mangaId = mangaId, chapterIndex = chapterIndex, index = index)
            }
        return converted?.also { inputStream.close() } ?: (inputStream to mime)
    }

    suspend fun getPageImageDownload(
        mangaId: Int,
        chapterId: Int,
        index: Int,
        downloadCacheFolder: File,
        fileName: String,
    ) {
        val (inputStream, mime) = getPageImage(mangaId, chapterId, null, index, downloadCacheFolder)
        var temporaryPage: File? = null
        try {
            val convertedMime = inputStream.use { input ->
                val conversions = serverConfig.downloadConversions.value
                val conversion = conversions[mime] ?: conversions["default"] ?: return
                conversionPermits.withPermit {
                    val (converted, outputMime) = convertImageResponse(input, mime, conversion) ?: return
                    converted.use { stream ->
                        val temp = Files.createTempFile(downloadCacheFolder.toPath().parent, "converted-", ".tmp").toFile()
                        temporaryPage = temp
                        temp.outputStream().use { stream.copyTo(it) }
                    }
                    outputMime
                }
            }

            val convertedExtension = MimeUtils.guessExtensionFromMimeType(convertedMime) ?: convertedMime.substringAfter('/')
            val originalExtension = MimeUtils.guessExtensionFromMimeType(mime) ?: mime.substringAfter('/')
            val convertedPage = File(downloadCacheFolder, "$fileName.$convertedExtension")
            Files.move(checkNotNull(temporaryPage).toPath(), convertedPage.toPath(), StandardCopyOption.REPLACE_EXISTING)
            if (originalExtension != convertedExtension) {
                File(downloadCacheFolder, "$fileName.$originalExtension").delete()
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logger.warn(e) { "Error while post-processing image" }
        } finally {
            temporaryPage?.delete()
        }
    }

    private suspend fun convertImageResponse(
        image: InputStream,
        mime: String,
        conversion: DownloadConversion,
    ): Pair<InputStream, String>? {
        // Apply HTTP post-process if configured (complementary with format conversion)
        if (ConversionUtil.isHttpPostProcess(conversion)) {
            try {
                val processedStream =
                    ConversionUtil
                        .imageHttpPostProcess(
                            inputStream = image,
                            mimeType = mime,
                            conversion = conversion,
                        )?.buffered()
                if (processedStream != null) {
                    try {
                        val mime = ImageUtil.findImageType(processedStream)?.mime ?: "image/jpeg"
                        return processedStream to mime
                    } catch (e: Exception) {
                        processedStream.close()
                        throw e
                    }
                }
                throw Exception("HTTP-service did not return a usable stream")
            } catch (e: Exception) {
                // HTTP post-processing failed, continue with original image
                logger.warn(e) { "Error while post-processing image" }
                throw e
            }
        } else {
            if (mime == conversion.target) {
                return null
            }

            return convertToFormat(image, mime, conversion)
        }
    }

    private fun convertToFormat(
        inputStream: InputStream,
        sourceMimeType: String,
        target: DownloadConversion,
    ): Pair<InputStream, String>? {
        val outStream = ByteArrayOutputStream()
        val conversionWriter =
            getConversionWriter(
                target.target,
                target.compressionLevel,
            )
        if (conversionWriter == null) {
            logger.warn { "Conversion aborted: No reader for target format ${target.target}" }
            return null
        }

        val (writer, writerParams) = conversionWriter
        try {
            ImageIO.createImageOutputStream(outStream).use { o ->
                writer.setOutput(o)

                val inImage =
                    ConversionUtil.readImage(inputStream, sourceMimeType)
                        ?: throw NoSuchElementException("No conversion to ${target.target} possible")
                writer.write(null, IIOImage(inImage, null, null), writerParams)
            }
        } catch (e: Exception) {
            logger.warn(e) { "Conversion aborted ($sourceMimeType -> ${target.target})" }
            throw e
        } finally {
            writer.dispose()
        }
        val inStream = ByteArrayInputStream(outStream.toByteArray())
        return inStream.buffered() to target.target
    }

    private fun getConversionWriter(
        targetMime: String,
        compressionLevel: Double?,
    ): Pair<ImageWriter, ImageWriteParam>? {
        val writers = ImageIO.getImageWritersByMIMEType(targetMime)
        val writer =
            try {
                writers.next()
            } catch (_: NoSuchElementException) {
                return null
            }

        val writerParams = writer.defaultWriteParam
        compressionLevel?.let {
            writerParams.compressionMode = ImageWriteParam.MODE_EXPLICIT
            writerParams.compressionQuality = it.toFloat()
        }

        return writer to writerParams
    }

    /** converts 0 to "001" */
    fun getPageName(
        index: Int,
        pageCount: Int,
    ): String = String.format("%0${pageCount.toString().length.coerceAtLeast(3)}d", index + 1)
}
