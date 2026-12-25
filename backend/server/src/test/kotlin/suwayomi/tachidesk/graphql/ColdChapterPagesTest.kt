package suwayomi.tachidesk.graphql

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import eu.kanade.tachiyomi.network.HttpException
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.online.HttpSource
import io.javalin.Javalin
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.unmockkObject
import kotlinx.coroutines.cancel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.Job
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.insertAndGetId
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.io.TempDir
import suwayomi.tachidesk.manga.controller.MangaController
import suwayomi.tachidesk.manga.impl.chapter.getChapterDownloadReadyById
import suwayomi.tachidesk.manga.impl.download.fileProvider.impl.ArchiveProvider
import suwayomi.tachidesk.manga.impl.download.model.DownloadQueueItem
import suwayomi.tachidesk.manga.impl.download.PageDownloadLimiter
import suwayomi.tachidesk.manga.impl.sync.KoreaderSyncService
import suwayomi.tachidesk.manga.impl.util.getChapterCbzPath
import suwayomi.tachidesk.manga.impl.util.getChapterStagingPath
import suwayomi.tachidesk.manga.impl.util.source.GetSource
import suwayomi.tachidesk.manga.model.table.ChapterTable
import suwayomi.tachidesk.manga.model.table.MangaTable
import suwayomi.tachidesk.server.ApplicationDirs
import suwayomi.tachidesk.server.JavalinSetup.Attribute
import suwayomi.tachidesk.server.JavalinSetup.defineExceptionHandlers
import suwayomi.tachidesk.test.GraphQLTest
import uy.kohesive.injekt.api.get
import uy.kohesive.injekt.Injekt
import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.ZipFile
import javax.imageio.ImageIO
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue
import kotlin.test.Test

class ColdChapterPagesTest : GraphQLTest() {
    private val sourceId = 319242L
    private val client = OkHttpClient()
    private lateinit var source: HttpSource
    private lateinit var app: Javalin
    private var mangaId = 0
    private var chapterId = 0

    @BeforeEach
    fun setUp() {
        source = mockk()
        GetSource.registerSource(sourceId to source)
        transaction {
            mangaId =
                MangaTable
                    .insertAndGetId {
                        it[title] = "Cold pages"
                        it[url] = "/manga"
                        it[sourceReference] = sourceId
                    }.value
            chapterId =
                ChapterTable
                    .insertAndGetId {
                        it[name] = "Chapter 1"
                        it[url] = "/chapter-1"
                        it[sourceOrder] = 1
                        it[manga] = mangaId
                    }.value
        }
        app =
            Javalin
                .create { config ->
                    config.routes.defineExceptionHandlers()
                    config.routes.before { it.attribute(Attribute.TachideskUser.name, admin) }
                    config.routes.get("/api/v1/manga/{mangaId}/chapter/{chapterIndex}/page/{index}", MangaController.pageRetrieve)
                }.start("127.0.0.1", 0)
    }

    @AfterEach
    fun cleanUp() {
        if (::app.isInitialized) app.stop()
        GetSource.unregisterSource(sourceId)
        transaction { MangaTable.deleteWhere { sourceReference eq sourceId } }
    }

    @Test
    fun clearingPageCacheHalfwayKeepsEveryDownloadPage(@TempDir root: File) {
        verifyDownload(root, damage = false)
    }

    @Test
    fun missingAndCorruptPagesBlockPublicationUntilRetry(@TempDir root: File) {
        verifyDownload(root, damage = true)
    }

    private fun verifyDownload(root: File, damage: Boolean) {
        val dirs = Injekt.get<ApplicationDirs>()
        mockkObject(dirs)
        try {
            every { dirs.tempRoot } returns root.path
            every { dirs.tempMangaCacheRoot } returns root.resolve("manga-cache").path
            every { dirs.mangaDownloadsRoot } returns root.resolve("downloads").path
            val sentinel = File(dirs.tempMangaCacheRoot, "ordinary.png")
            sentinel.parentFile.mkdirs()
            sentinel.writeText("cache")
            val image = ByteArrayOutputStream()
            ImageIO.write(BufferedImage(2, 2, BufferedImage.TYPE_INT_RGB), "png", image)
            coEvery { source.getPageList(any()) } returns List(20) { Page(it, "/$it", "https://source.invalid/$it.png") }
            coEvery { source.getImageForDownload(any()) } answers {
                Response.Builder()
                    .request(Request.Builder().url("https://source.invalid/image").build())
                    .protocol(Protocol.HTTP_1_1)
                    .code(200)
                    .message("OK")
                    .header("Content-Type", "image/png")
                    .body(image.toByteArray().toResponseBody())
                    .build()
            }
            runBlocking {
                val count = getChapterDownloadReadyById(0, chapterId).pageCount
                assertEquals(20, count)
                val item = DownloadQueueItem(chapterId, 1, mangaId, sourceId, count)
                val scope = CoroutineScope(Job())
                try {
                    val limiter = PageDownloadLimiter(scope, MutableStateFlow(1))
                    val provider = ArchiveProvider(mangaId, chapterId)
                    if (damage) {
                        val stage = File(getChapterStagingPath(mangaId, chapterId, count))
                        val cbz = File(getChapterCbzPath(mangaId, chapterId))
                        for (missing in listOf(true, false)) {
                            val failure = assertFailsWith<IllegalStateException> {
                                provider.download().execute(item, limiter) {
                                    if (it.progress == 1f) {
                                        val first = stage.listFiles()!!.single { file -> file.nameWithoutExtension == "001" }
                                        if (missing) check(first.delete()) else first.writeBytes(image.toByteArray().copyOf(16))
                                    }
                                }
                            }
                            assertTrue(failure.message.orEmpty().contains("001"))
                            assertTrue(!cbz.exists())
                        }
                    }
                    assertTrue(provider.download().execute(item, limiter) {
                        if (it.progress == 0.5f) {
                            graphql("mutation { clearCachedImages(input: {cachedPages:true, cachedThumbnails:false}) { cachedPages } }").assertNoErrors()
                        }
                    })
                    assertTrue(!sentinel.exists())
                    ZipFile(getChapterCbzPath(mangaId, chapterId)).use { zip ->
                        val pages = zip.entries().toList().filter { it.name != "ComicInfo.xml" }
                        assertEquals(20, pages.size)
                        assertEquals((1..20).map { it.toString().padStart(3, '0') }, pages.map { it.name.substringBefore('.') })
                        pages.forEach { page -> zip.getInputStream(page).use { assertEquals(2, ImageIO.read(it).width) } }
                    }
                } finally {
                    scope.cancel()
                }
            }
        } finally {
            unmockkObject(dirs)
        }
    }

    @Test
    fun readerReceivesConflictWithoutSavingAndReopensAtSyncedPage() {
        coEvery { source.getPageList(any()) } returns List(40) { Page(it, "/$it", "https://source.invalid/$it.png") }
        val query =
            """
            mutation {
                fetchChapterPages(input: {chapterId: $chapterId}) {
                    pages
                    chapter { id url name uploadDate chapterNumber scanlator mangaId sourceOrder fetchedAt pageCount isDownloaded
                        user { isRead isBookmarked lastPageRead lastReadAt isDownloaded } }
                    syncConflict { remotePage deviceName }
                }
            }
            """.trimIndent()
        mockkObject(KoreaderSyncService)
        try {
            coEvery { KoreaderSyncService.checkAndPullProgress(any(), chapterId) } returns
                KoreaderSyncService.SyncResult(29, 123456L, "Reader", isConflict = true)
            val prompt = graphql(query)
            prompt.assertNoErrors()
            assertEquals(29, prompt.dataPath("fetchChapterPages", "syncConflict", "remotePage"))
            coEvery { KoreaderSyncService.checkAndPullProgress(any(), chapterId) } returns null
            val local = graphql(query)
            local.assertNoErrors()
            assertEquals(0, local.dataPath("fetchChapterPages", "chapter", "user", "lastPageRead"))
            coEvery { KoreaderSyncService.checkAndPullProgress(any(), chapterId) } returns
                KoreaderSyncService.SyncResult(29, 123456L, "Reader", shouldUpdate = true)
            val remote = graphql(query)
            remote.assertNoErrors()
            assertEquals(29, remote.dataPath("fetchChapterPages", "chapter", "user", "lastPageRead"))
            coEvery { KoreaderSyncService.checkAndPullProgress(any(), chapterId) } returns null
            val reopened = graphql(query)
            reopened.assertNoErrors()
            assertEquals(29, reopened.dataPath("fetchChapterPages", "chapter", "user", "lastPageRead"))
        } finally {
            unmockkObject(KoreaderSyncService)
        }
    }

    @Test
    fun privateReadingSkipsProgressSyncWhileNormalReadingStillPulls() {
        coEvery { source.getPageList(any()) } returns listOf(Page(0, "/page", "https://source.invalid/page.png"))
        mockkObject(KoreaderSyncService)
        try {
            coEvery { KoreaderSyncService.checkAndPullProgress(any(), chapterId) } returns null
            graphql(
                "mutation { fetchChapterPages(input: {chapterId: $chapterId, skipProgressSync: true}) { pages } }",
            ).assertNoErrors()
            coVerify(exactly = 0) { KoreaderSyncService.checkAndPullProgress(any(), chapterId) }
            graphql("mutation { fetchChapterPages(input: {chapterId: $chapterId}) { pages } }").assertNoErrors()
            coVerify(exactly = 1) { KoreaderSyncService.checkAndPullProgress(any(), chapterId) }
        } finally {
            unmockkObject(KoreaderSyncService)
        }
    }

    @Test
    fun directImageRequestFetchesAndReusesColdPageList() {
        val image = ByteArrayOutputStream()
        ImageIO.write(BufferedImage(1, 1, BufferedImage.TYPE_INT_RGB), "png", image)
        val imageBytes = image.toByteArray()
        val imageUrl = "https://source.invalid/page.png"
        coEvery { source.getPageList(any()) } returns listOf(Page(0, "/page", imageUrl))
        coEvery { source.getImage(any()) } answers {
            Response
                .Builder()
                .request(Request.Builder().url(imageUrl).build())
                .protocol(Protocol.HTTP_1_1)
                .code(200)
                .message("OK")
                .header("Content-Type", "image/png")
                .body(imageBytes.toResponseBody())
                .build()
        }

        repeat(2) {
            getPage().use {
                assertEquals(200, it.code)
                assertEquals("image/png", it.header("Content-Type"))
                assertContentEquals(imageBytes, it.body.bytes())
            }
        }
        coVerify(exactly = 1) { source.getPageList(any()) }
    }

    @Test
    fun emptyListsAndSourceHttpErrorsHaveClearMessages() {
        coEvery { source.getPageList(any()) } returns emptyList()
        getPage().use {
            assertEquals(424, it.code)
            assertEquals("Source returned no pages for chapter $chapterId", it.body.string())
        }
        val mutation =
            graphql(
                "mutation { fetchChapterPages(input: { chapterId: $chapterId }) { pages } }",
            )
        mutation.assertHasError()
        assertTrue(mutation.errors.orEmpty().any { it.message.contains("Source returned no pages for chapter $chapterId") })

        coEvery { source.getPageList(any()) } throws HttpException(503)
        getPage().use {
            assertEquals(424, it.code)
            assertEquals("HTTP error 503", it.body.string())
        }
    }

    private fun getPage(): Response =
        client
            .newCall(Request.Builder().url("http://127.0.0.1:${app.port()}/api/v1/manga/$mangaId/chapter/1/page/0").build())
            .execute()
}
