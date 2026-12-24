package suwayomi.tachidesk.graphql

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import eu.kanade.tachiyomi.network.HttpException
import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.model.SMangaUpdate
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.mockk
import kotlinx.coroutines.delay
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.insertAndGetId
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.BeforeEach
import suwayomi.tachidesk.manga.impl.util.source.GetSource
import suwayomi.tachidesk.manga.model.table.MangaStatus
import suwayomi.tachidesk.manga.model.table.MangaTable
import suwayomi.tachidesk.server.serverConfig
import suwayomi.tachidesk.test.GraphQLTest
import kotlin.test.Test
import kotlin.test.assertEquals

class MangaAutoHydrationTest : GraphQLTest() {
    private val sourceId = 319241L
    private lateinit var source: Source
    private var mangaCount = 0

    @BeforeEach
    fun setUp() {
        mangaCount = 0
        source = mockk()
        coEvery { source.getMangaUpdate(any(), any(), any(), any()) } coAnswers {
            delay(50)
            val manga = firstArg<SManga>().apply { status = SManga.ONGOING }
            val chapter =
                SChapter.create().apply {
                    url = "/chapter-1"
                    name = "Chapter 1"
                    chapter_number = 1f
                }
            SMangaUpdate(manga, listOf(chapter))
        }
        GetSource.registerSource(sourceId to source)
    }

    @AfterEach
    fun cleanUp() {
        GetSource.unregisterSource(sourceId)
        transaction { MangaTable.deleteWhere { sourceReference eq sourceId } }
    }

    @Test
    fun mangaAndChapterResolversShareOneFetch() {
        val id = createManga()
        val response = openManga(id)

        response.assertNoErrors()
        assertEquals(true, response.dataPath("manga", "initialized"))
        assertEquals("ONGOING", response.dataPath("manga", "status"))
        assertEquals(1, response.dataPath("manga", "chapters", "totalCount"))
        assertEquals(1, response.dataPath("chapters", "totalCount"))
        assertEquals("Chapter 1", response.dataPath("chapters", "nodes", "0", "name"))
        coVerify(exactly = 1) { source.getMangaUpdate(any(), any(), true, true) }
    }

    @Test
    fun initializedMangaWithFetchedChaptersDoesNotFetchAgain() {
        val id = createManga(initialized = true, chaptersLastFetchedAt = 1L)

        openManga(id).assertNoErrors()
        coVerify(exactly = 0) { source.getMangaUpdate(any(), any(), any(), any()) }
    }

    @Test
    fun exactChapterFilterFetchesMissingChaptersForInitializedManga() {
        val id = createManga(initialized = true)
        val response = graphql("{ chapters(filter: { mangaId: { equalTo: $id } }) { totalCount } }")

        response.assertNoErrors()
        assertEquals(1, response.dataPath("chapters", "totalCount"))
        coVerify(exactly = 1) { source.getMangaUpdate(any(), any(), false, true) }
    }

    @Test
    fun mangaQueryAloneHydratesTheChapterList() {
        val id = createManga()
        val response = graphql("{ manga(id: $id) { status chapters { totalCount } } }")

        response.assertNoErrors()
        assertEquals("ONGOING", response.dataPath("manga", "status"))
        assertEquals(1, response.dataPath("manga", "chapters", "totalCount"))
        coVerify(exactly = 1) { source.getMangaUpdate(any(), any(), true, true) }
    }

    @Test
    fun bulkQueriesDoNotHydrate() {
        val first = createManga()
        val second = createManga()
        val response =
            graphql(
                """
                {
                    mangas { nodes { initialized chapters { totalCount } } }
                    chapters { totalCount }
                    many: chapters(filter: { mangaId: { in: [$first, $second] } }) { totalCount }
                    either: chapters(filter: { mangaId: { equalTo: $first },
                                               or: [{ mangaId: { equalTo: $second } }] }) { totalCount }
                }
                """.trimIndent(),
            )

        response.assertNoErrors()
        coVerify(exactly = 0) { source.getMangaUpdate(any(), any(), any(), any()) }
    }

    @Test
    fun sourceFailureServesCachedDataAndSuppressesRetriesForThatManga() {
        val id = createManga()
        coEvery { source.getMangaUpdate(match { it.url == "Hydration 1" }, any(), any(), any()) } throws HttpException(503)

        repeat(2) {
            val response = openManga(id)
            response.assertNoErrors()
            assertEquals(false, response.dataPath("manga", "initialized"))
            assertEquals(0, response.dataPath("chapters", "totalCount"))
        }

        val other = openManga(createManga())
        other.assertNoErrors()
        assertEquals(1, other.dataPath("chapters", "totalCount"))
        coVerify(exactly = 1) { source.getMangaUpdate(match { it.url == "Hydration 1" }, any(), true, true) }
    }

    @Test
    fun autoHydrationCanBeDisabled() {
        val id = createManga()
        val setting = serverConfig.autoFetchMangaDetailsOnQuery
        val previous = setting.value
        try {
            setting.value = false
            val response = openManga(id)
            response.assertNoErrors()
            assertEquals(false, response.dataPath("manga", "initialized"))
            assertEquals(0, response.dataPath("chapters", "totalCount"))
            coVerify(exactly = 0) { source.getMangaUpdate(any(), any(), any(), any()) }
        } finally {
            setting.value = previous
        }
    }

    private fun openManga(id: Int) =
        graphql(
            """
            {
                manga(id: $id) { initialized status chapters { totalCount } }
                chapters(condition: { mangaId: $id }) { totalCount nodes { name } }
            }
            """.trimIndent(),
        )

    private fun createManga(initialized: Boolean = false, chaptersLastFetchedAt: Long = 0L): Int {
        val title = "Hydration ${++mangaCount}"
        return transaction {
            MangaTable
                .insertAndGetId {
                    it[MangaTable.title] = title
                    it[MangaTable.url] = title
                    it[MangaTable.sourceReference] = sourceId
                    it[MangaTable.initialized] = initialized
                    it[MangaTable.status] = (if (initialized) MangaStatus.ONGOING else MangaStatus.UNKNOWN).value
                    it[MangaTable.chaptersLastFetchedAt] = chaptersLastFetchedAt
                }.value
        }
    }
}
