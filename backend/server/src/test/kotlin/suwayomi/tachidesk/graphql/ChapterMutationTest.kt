package suwayomi.tachidesk.graphql

import org.jetbrains.exposed.v1.core.and
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.jetbrains.exposed.v1.jdbc.update
import org.junit.jupiter.api.AfterEach
import suwayomi.tachidesk.graphql.mutations.ChapterMutation
import suwayomi.tachidesk.manga.model.dataclass.ChapterDataClass
import suwayomi.tachidesk.manga.model.table.CategoryMangaTable
import suwayomi.tachidesk.manga.model.table.CategoryTable
import suwayomi.tachidesk.manga.model.table.ChapterMetaTable
import suwayomi.tachidesk.manga.model.table.ChapterTable
import suwayomi.tachidesk.manga.model.table.ChapterUserTable
import suwayomi.tachidesk.manga.model.table.MangaTable
import suwayomi.tachidesk.manga.model.table.MangaUserTable
import suwayomi.tachidesk.test.GraphQLTest
import suwayomi.tachidesk.test.clearTables
import suwayomi.tachidesk.test.createChapters
import suwayomi.tachidesk.test.createLibraryManga
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

class ChapterMutationTest : GraphQLTest() {
    private fun firstChapterId(mangaId: Int): Int =
        transaction {
            ChapterTable
                .selectAll()
                .where { ChapterTable.manga eq mangaId }
                .first()[ChapterTable.id]
                .value
        }

    private fun lastPageReadOf(chapterId: Int): Int =
        transaction {
            ChapterUserTable
                .selectAll()
                .where { (ChapterUserTable.chapter eq chapterId) and (ChapterUserTable.user eq 1) }
                .first()[ChapterUserTable.lastPageRead]
        }

    private fun setChapterPageCount(
        chapterId: Int,
        pageCount: Int,
    ) {
        transaction {
            ChapterTable
                .update({ ChapterTable.id eq chapterId }) {
                    it[ChapterTable.pageCount] = pageCount
                }
        }
    }

    @Test
    fun updateChapter() {
        val mangaId = createLibraryManga("Manga")
        createChapters(mangaId, 3, read = false)
        val chapterId = firstChapterId(mangaId)

        val response =
            graphql(
                """
                mutation(${'$'}input: UpdateChapterInput!) {
                    updateChapter(input: ${'$'}input) {
                        chapter {
                            id
                        }
                    }
                }
                """.trimIndent(),
                mapOf("input" to mapOf("id" to chapterId, "patch" to mapOf("isRead" to true))),
            )

        response.assertNoErrors()
        assertEquals(chapterId, response.dataPath("updateChapter", "chapter", "id"))
    }

    @Test
    fun updateChapters() {
        val mangaId = createLibraryManga("Manga")
        createChapters(mangaId, 3, read = false)
        val chapterIds =
            transaction {
                ChapterTable.selectAll().where { ChapterTable.manga eq mangaId }.map { it[ChapterTable.id].value }
            }

        val response =
            graphql(
                """
                mutation(${'$'}input: UpdateChaptersInput!) {
                    updateChapters(input: ${'$'}input) {
                        chapters {
                            id
                        }
                    }
                }
                """.trimIndent(),
                mapOf("input" to mapOf("ids" to chapterIds, "patch" to mapOf("isRead" to true))),
            )

        response.assertNoErrors()
        assertEquals(3, (response.dataPath("updateChapters", "chapters") as List<*>).size)
    }

    @Test
    fun `updateChapter does not crash when the chapter page count is unknown`() {
        // Regression test for the coerceIn crash in updateChapters.
        //
        // A chapter's pageCount defaults to -1 ("unknown") until its pages are fetched. The old
        // code clamped lastPageRead with `it.coerceIn(0, pageCount ?: 0)`, which throws
        // IllegalArgumentException when pageCount is -1 (minimum 0 > maximum -1). The fix uses
        // coerceAtMost(...).coerceAtLeast(0), which never throws and clamps to 0 when the page
        // count is unknown.
        val mangaId = createLibraryManga("Manga")
        createChapters(mangaId, 1, read = false) // pageCount stays at its -1 default
        val chapterId = firstChapterId(mangaId)

        val response =
            graphql(
                """
                mutation(${'$'}input: UpdateChapterInput!) {
                    updateChapter(input: ${'$'}input) {
                        chapter {
                            id
                        }
                    }
                }
                """.trimIndent(),
                mapOf("input" to mapOf("id" to chapterId, "patch" to mapOf("lastPageRead" to 5))),
            )

        response.assertNoErrors()
        assertEquals(chapterId, response.dataPath("updateChapter", "chapter", "id"))
        assertEquals(0, lastPageReadOf(chapterId), "lastPageRead should clamp to 0 when the page count is unknown")
    }

    @Test
    fun `updateChapter clamps lastPageRead to the chapter page count`() {
        val mangaId = createLibraryManga("Manga")
        createChapters(mangaId, 1, read = false)
        val chapterId = firstChapterId(mangaId)
        setChapterPageCount(chapterId, 10)

        val response =
            graphql(
                """
                mutation(${'$'}input: UpdateChapterInput!) {
                    updateChapter(input: ${'$'}input) {
                        chapter {
                            id
                        }
                    }
                }
                """.trimIndent(),
                mapOf("input" to mapOf("id" to chapterId, "patch" to mapOf("lastPageRead" to 15))),
            )

        response.assertNoErrors()
        assertEquals(10, lastPageReadOf(chapterId), "lastPageRead should clamp to the chapter page count")
    }

    @Test
    fun setChapterMeta() {
        val mangaId = createLibraryManga("Manga")
        createChapters(mangaId, 1, read = false)
        val chapterId = firstChapterId(mangaId)

        val response =
            graphql(
                """
                mutation(${'$'}input: SetChapterMetaInput!) {
                    setChapterMeta(input: ${'$'}input) {
                        meta {
                            key
                            value
                            chapterId
                        }
                    }
                }
                """.trimIndent(),
                mapOf("input" to mapOf("meta" to mapOf("key" to "cKey", "value" to "cValue", "chapterId" to chapterId))),
            )

        response.assertNoErrors()
        assertEquals("cKey", response.dataPath("setChapterMeta", "meta", "key"))
        assertEquals(chapterId, response.dataPath("setChapterMeta", "meta", "chapterId"))
    }

    @Test
    fun deleteChapterMeta() {
        val mangaId = createLibraryManga("Manga")
        createChapters(mangaId, 1, read = false)
        val chapterId = firstChapterId(mangaId)
        graphql(
            """
            mutation(${'$'}input: SetChapterMetaInput!) {
                setChapterMeta(input: ${'$'}input) {
                    meta {
                        key
                    }
                }
            }
            """.trimIndent(),
            mapOf("input" to mapOf("meta" to mapOf("key" to "cKey", "value" to "cValue", "chapterId" to chapterId))),
        )

        val response =
            graphql(
                """
                mutation(${'$'}input: DeleteChapterMetaInput!) {
                    deleteChapterMeta(input: ${'$'}input) {
                        meta {
                            key
                        }
                    }
                }
                """.trimIndent(),
                mapOf("input" to mapOf("chapterId" to chapterId, "key" to "cKey")),
            )

        response.assertNoErrors()
        assertEquals("cKey", response.dataPath("deleteChapterMeta", "meta", "key"))
    }

    @Test
    fun setChapterMetas() {
        val mangaId = createLibraryManga("Manga")
        createChapters(mangaId, 2, read = false)
        val chapterIds =
            transaction {
                ChapterTable.selectAll().where { ChapterTable.manga eq mangaId }.map { it[ChapterTable.id].value }
            }

        val response =
            graphql(
                """
                mutation(${'$'}input: SetChapterMetasInput!) {
                    setChapterMetas(input: ${'$'}input) {
                        metas {
                            key
                        }
                    }
                }
                """.trimIndent(),
                mapOf(
                    "input" to
                        mapOf(
                            "items" to
                                listOf(
                                    mapOf(
                                        "chapterIds" to chapterIds,
                                        "metas" to
                                            listOf(
                                                mapOf("key" to "ck1", "value" to "cv1"),
                                                mapOf("key" to "ck2", "value" to "cv2"),
                                            ),
                                    ),
                                ),
                        ),
                ),
            )

        response.assertNoErrors()
        assertEquals(4, (response.dataPath("setChapterMetas", "metas") as List<*>).size)
    }

    @Test
    fun deleteChapterMetas() {
        val mangaId = createLibraryManga("Manga")
        createChapters(mangaId, 1, read = false)
        val chapterId = firstChapterId(mangaId)
        graphql(
            """
            mutation(${'$'}input: SetChapterMetasInput!) {
                setChapterMetas(input: ${'$'}input) {
                    metas {
                        key
                    }
                }
            }
            """.trimIndent(),
            mapOf(
                "input" to
                    mapOf(
                        "items" to
                            listOf(
                                mapOf(
                                    "chapterIds" to listOf(chapterId),
                                    "metas" to
                                        listOf(
                                            mapOf("key" to "ck1", "value" to "cv1"),
                                            mapOf("key" to "ck2", "value" to "cv2"),
                                        ),
                                ),
                            ),
                    ),
            ),
        )

        val response =
            graphql(
                """
                mutation(${'$'}input: DeleteChapterMetasInput!) {
                    deleteChapterMetas(input: ${'$'}input) {
                        metas {
                            key
                        }
                    }
                }
                """.trimIndent(),
                mapOf("input" to mapOf("items" to listOf(mapOf("chapterIds" to listOf(chapterId), "keys" to listOf("ck1", "ck2"))))),
            )

        response.assertNoErrors()
        assertEquals(2, (response.dataPath("deleteChapterMetas", "metas") as List<*>).size)
    }

    @Test
    fun `fetchChapterPages URLs include stable chapterId and content version marker`() {
        val chapterA =
            ChapterDataClass(
                id = 101,
                url = "/manga/10/chapter-a",
                name = "Chapter A",
                uploadDate = 1000L,
                chapterNumber = 1f,
                scanlator = null,
                mangaId = 10,
                index = 1,
                fetchedAt = 1000L,
                downloaded = false,
                pageCount = 2,
                lastModifiedAt = 1000L,
            )
        val chapterBReordered = chapterA.copy(id = 202, url = "/manga/10/chapter-b", name = "Chapter B", fetchedAt = 2000L)
        val chapterAProgressOnly = chapterA.copy(lastPageRead = 1, read = true, lastModifiedAt = 9999L)
        val chapterAContentUpdated = chapterA.copy(fetchedAt = 3000L, pageCount = 3)

        fun buildUrls(ch: ChapterDataClass): List<String> {
            val params = ChapterMutation.buildChapterPageParams(mapOf("format" to "webp"), ch)
            val suffix = "?" + params.entries.joinToString("&") { "${it.key}=${it.value}" }
            return ChapterMutation.buildChapterPageUrls(ch, suffix)
        }

        val urlsA = buildUrls(chapterA)
        val urlsB = buildUrls(chapterBReordered)
        val urlsAProgress = buildUrls(chapterAProgressOnly)
        val urlsAUpdated = buildUrls(chapterAContentUpdated)

        assertEquals(2, urlsA.size)
        assertTrue(urlsA[0].startsWith("/api/v1/manga/10/chapter/1/page/0?"))
        assertTrue(urlsA[0].contains("chapterId=101"))
        assertTrue(urlsA[0].contains("format=webp"))
        assertTrue(urlsA[0].contains("v="))
        assertNotEquals(urlsA[0], urlsB[0])
        assertEquals(urlsA[0], urlsAProgress[0])
        assertNotEquals(urlsA[0], urlsAUpdated[0])
    }

    @AfterEach
    internal fun tearDown() {
        clearTables(
            ChapterMetaTable,
            ChapterUserTable,
            ChapterTable,
            MangaUserTable,
            MangaTable,
            CategoryMangaTable,
        )
        transaction {
            CategoryTable.deleteWhere { CategoryTable.isDefaultCategory eq false }
        }
    }
}
