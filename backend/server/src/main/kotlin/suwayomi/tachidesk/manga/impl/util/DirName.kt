package suwayomi.tachidesk.manga.impl.util

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import eu.kanade.tachiyomi.util.lang.withIOContext
import io.github.oshai.kotlinlogging.KotlinLogging
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.suspendTransaction
import suwayomi.tachidesk.manga.impl.download.DownloadPathSettings
import suwayomi.tachidesk.manga.impl.util.source.GetSource
import suwayomi.tachidesk.manga.model.dataclass.ChapterDataClass
import suwayomi.tachidesk.manga.model.table.ChapterTable
import suwayomi.tachidesk.manga.model.table.MangaTable
import suwayomi.tachidesk.server.ApplicationDirs
import uy.kohesive.injekt.injectLazy
import xyz.nulldev.androidcompat.util.SafePath
import java.util.concurrent.ConcurrentHashMap
import kotlin.io.path.Path
import kotlin.io.path.moveTo
import kotlin.io.path.notExists

private val applicationDirs: ApplicationDirs by injectLazy()

private val logger = KotlinLogging.logger { }

private fun getMangaDir(
    title: String,
    sourceName: String,
    sourceId: String = "",
    mangaId: String = "",
    author: String? = null,
): String =
    DownloadPathSettings.renderRelativeMangaDir(
        DownloadPathSettings.Context(
            sourceName = sourceName,
            sourceId = sourceId,
            mangaTitle = title,
            mangaId = mangaId,
            author = author,
        ),
    )

private suspend fun getMangaDir(mangaId: Int): String =
    suspendTransaction {
        val mangaEntry = MangaTable.selectAll().where { MangaTable.id eq mangaId }.first()
        val sourceId = mangaEntry[MangaTable.sourceReference]
        val source = GetSource.getSourceOrStub(sourceId)

        getMangaDir(
            title = mangaEntry[MangaTable.title],
            sourceName = source.toString(),
            sourceId = sourceId.toString(),
            mangaId = mangaId.toString(),
            author = mangaEntry[MangaTable.author],
        )
    }

private suspend fun getChapterDir(
    mangaId: Int,
    title: String,
    scanlator: String?,
    chapterId: Int? = null,
    chapterNumber: Float? = null,
): String =
    suspendTransaction {
        val mangaEntry = MangaTable.selectAll().where { MangaTable.id eq mangaId }.first()
        val sourceId = mangaEntry[MangaTable.sourceReference]
        val source = GetSource.getSourceOrStub(sourceId)
        DownloadPathSettings.renderRelativeChapterPath(
            DownloadPathSettings.Context(
                sourceName = source.toString(),
                sourceId = sourceId.toString(),
                mangaTitle = mangaEntry[MangaTable.title],
                mangaId = mangaId.toString(),
                author = mangaEntry[MangaTable.author],
                chapterName = title,
                chapterId = chapterId?.toString().orEmpty(),
                chapterNumber = chapterNumber,
                scanlator = scanlator,
            ),
        )
    }

private suspend fun getChapterDir(
    mangaId: Int,
    chapterId: Int,
): String =
    suspendTransaction {
        val chapterEntry = ChapterTable.selectAll().where { ChapterTable.id eq chapterId }.first()

        // Get manga directory and combine with chapter directory
        // Note: This creates a nested transaction, but Exposed handles this with useNestedTransactions=true
        getChapterDir(
            mangaId = mangaId,
            title = chapterEntry[ChapterTable.name],
            scanlator = chapterEntry[ChapterTable.scanlator],
            chapterId = chapterId,
            chapterNumber = chapterEntry[ChapterTable.chapter_number],
        )
    }

private fun joinRelative(
    root: String,
    relative: String,
): String {
    if (relative.isEmpty()) return root
    val rootPath = Path(root).toAbsolutePath().normalize()
    val resolved = rootPath.resolve(relative).normalize()
    require(resolved.startsWith(rootPath)) { "Download path escapes root directory: $relative" }
    return "$root/$relative"
}

fun getThumbnailDownloadPath(mangaId: Int): String = applicationDirs.thumbnailDownloadsRoot + "/$mangaId"

fun getMangaDownloadDir(
    title: String,
    sourceName: String,
): String = joinRelative(applicationDirs.mangaDownloadsRoot, getMangaDir(title, sourceName))

suspend fun getMangaDownloadDir(mangaId: Int): String = joinRelative(applicationDirs.mangaDownloadsRoot, getMangaDir(mangaId))

fun getMangaCacheDir(
    title: String,
    sourceName: String,
): String = joinRelative(applicationDirs.tempMangaCacheRoot, getMangaDir(title, sourceName))

suspend fun getChapterDownloadPath(
    mangaId: Int,
    title: String,
    scanlator: String?,
): String = joinRelative(applicationDirs.mangaDownloadsRoot, getChapterDir(mangaId, title, scanlator))

suspend fun getChapterDownloadPath(
    mangaId: Int,
    chapterId: Int,
): String = joinRelative(applicationDirs.mangaDownloadsRoot, getChapterDir(mangaId, chapterId))

suspend fun getChapterCbzPath(
    mangaId: Int,
    title: String,
    scanlator: String?,
): String = getChapterDownloadPath(mangaId, title, scanlator) + ".cbz"

suspend fun getChapterCbzPath(
    mangaId: Int,
    chapterId: Int,
): String = getChapterDownloadPath(mangaId, chapterId) + ".cbz"

suspend fun getChapterCachePath(
    mangaId: Int,
    title: String,
    scanlator: String?,
): String = applicationDirs.tempMangaCacheRoot + "/" + getChapterDir(mangaId, title, scanlator)

suspend fun getChapterCachePath(
    mangaId: Int,
    chapterId: Int,
): String = applicationDirs.tempMangaCacheRoot + "/" + getChapterDir(mangaId, chapterId)

internal suspend fun getChapterStagingPath(
    mangaId: Int,
    chapterId: Int,
    pageCount: Int,
): String {
    val chapter = "${applicationDirs.dataRoot}/${getChapterDir(mangaId, chapterId)}"
    return "${applicationDirs.tempRoot}/download-staging/${chapter.hashCode()}-$mangaId-$chapterId-$pageCount"
}

private fun updateDir(
    currentDir: String,
    newDir: String,
): Boolean {
    val currentDirPath = Path(currentDir)
    val newDirPath = Path(newDir)

    if (currentDirPath.notExists()) {
        return true
    }

    return try {
        currentDirPath.moveTo(newDirPath)

        if (newDirPath.notExists()) {
            return false
        }

        return true
    } catch (e: Exception) {
        logger.error(e) { "updateDownloadDir: failed to rename download folder from \"$currentDir\" to \"$newDir\"" }
        false
    }
}

private fun updateDownloadDir(
    currentDownloadDir: String,
    newDownloadDir: String,
    currentCacheDir: String,
    newCacheDir: String,
): Boolean {
    val renamed = updateDir(currentDownloadDir, newDownloadDir)

    val tryToKeepCachedFilesUsable = renamed
    if (tryToKeepCachedFilesUsable) {
        updateDir(currentCacheDir, newCacheDir)
    }

    return renamed
}

private val mutexByManga = ConcurrentHashMap<Int, Mutex>()

suspend fun updateChapterDownloadDir(
    oldChapter: ChapterDataClass,
    newChapter: ChapterDataClass,
): Boolean {
    if (oldChapter.mangaId != newChapter.mangaId) {
        return false
    }

    return mutexByManga.getOrPut(oldChapter.mangaId) { Mutex() }.withLock {
        val currentDownloadDir = getChapterDownloadPath(oldChapter.mangaId, oldChapter.name, oldChapter.scanlator)
        val newDownloadDir = getChapterDownloadPath(oldChapter.mangaId, newChapter.name, newChapter.scanlator)
        val currentDownloadCbz = getChapterCbzPath(oldChapter.mangaId, oldChapter.name, oldChapter.scanlator)
        val newDownloadCbz = getChapterCbzPath(oldChapter.mangaId, newChapter.name, newChapter.scanlator)

        val currentCacheDir = getChapterCachePath(oldChapter.mangaId, oldChapter.name, oldChapter.scanlator)
        val newCacheDir = getChapterCachePath(oldChapter.mangaId, newChapter.name, newChapter.scanlator)

        withIOContext {
            val dirRename = updateDownloadDir(currentDownloadDir, newDownloadDir, currentCacheDir, newCacheDir)
            val cbzRename = updateDownloadDir(currentDownloadCbz, newDownloadCbz, currentCacheDir, newCacheDir)

            dirRename && cbzRename
        }
    }
}

/** return value says if rename/move was successful */
suspend fun updateMangaDownloadDir(
    mangaId: Int,
    title: String,
    sourceName: String,
    newTitle: String,
): Boolean =
    mutexByManga.getOrPut(mangaId) { Mutex() }.withLock {
        val currentDownloadDir = getMangaDownloadDir(title, sourceName)
        val newDownloadDir = getMangaDownloadDir(newTitle, sourceName)

        val currentCacheDir = getMangaCacheDir(title, sourceName)
        val newCacheDir = getMangaCacheDir(newTitle, sourceName)

        withIOContext {
            updateDownloadDir(currentDownloadDir, newDownloadDir, currentCacheDir, newCacheDir)
        }
    }
