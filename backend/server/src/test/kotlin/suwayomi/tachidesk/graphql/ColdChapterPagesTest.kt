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
import io.mockk.mockk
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
import suwayomi.tachidesk.manga.controller.MangaController
import suwayomi.tachidesk.manga.impl.util.source.GetSource
import suwayomi.tachidesk.manga.model.table.ChapterTable
import suwayomi.tachidesk.manga.model.table.MangaTable
import suwayomi.tachidesk.server.JavalinSetup.Attribute
import suwayomi.tachidesk.server.JavalinSetup.defineExceptionHandlers
import suwayomi.tachidesk.test.GraphQLTest
import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import javax.imageio.ImageIO
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertTrue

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
