package suwayomi.tachidesk.graphql

import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.model.FilterList
import eu.kanade.tachiyomi.source.model.MangasPage
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.model.SMangaUpdate
import graphql.schema.GraphQLInputObjectType
import graphql.schema.GraphQLTypeUtil
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import org.jetbrains.exposed.v1.core.and
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.core.inList
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.insert
import org.jetbrains.exposed.v1.jdbc.insertAndGetId
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.jetbrains.exposed.v1.jdbc.update
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.BeforeEach
import suwayomi.tachidesk.global.model.table.UserAccountTable
import suwayomi.tachidesk.graphql.server.GraphQLSchemaProvider
import suwayomi.tachidesk.manga.impl.util.source.GetSource
import suwayomi.tachidesk.manga.model.table.CategoryMangaTable
import suwayomi.tachidesk.manga.model.table.CategoryTable
import suwayomi.tachidesk.manga.model.table.ChapterTable
import suwayomi.tachidesk.manga.model.table.ChapterUserTable
import suwayomi.tachidesk.manga.model.table.MangaMetaTable
import suwayomi.tachidesk.manga.model.table.MangaTable
import suwayomi.tachidesk.manga.model.table.MangaUserTable
import suwayomi.tachidesk.manga.model.table.TrackRecordTable
import suwayomi.tachidesk.server.user.UserType
import suwayomi.tachidesk.test.GraphQLTest
import suwayomi.tachidesk.test.createLibraryManga
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class MigrateMangaTest : GraphQLTest() {
    private val coldSourceId = 319242L
    private var ownerId = 0
    private var source = 0
    private var target = 0
    private var fixtureTarget = 0
    private val owner get() = UserType.User(ownerId, emptyList())

    @BeforeEach
    fun setUp() {
        ownerId = createTestUser("migrate-manga-owner")
        source = createLibraryManga("Migration source", ownerId)
        target = createLibraryManga("Migration target")
        fixtureTarget = target
    }

    @AfterEach
    fun tearDown() {
        GetSource.unregisterSource(coldSourceId)
        transaction {
            val mangaIds = listOf(source, target, fixtureTarget)
            MangaTable.deleteWhere { id inList mangaIds }
            CategoryTable.deleteWhere { name eq "Other user's category" }
            UserAccountTable.deleteWhere { id eq ownerId }
        }
    }

    private fun coldTarget(fail: Boolean = false) {
        val remote = mockk<Source>()
        every { remote.getFilterList() } returns FilterList()
        val result = SManga.create().apply {
            title = "Unopened target"
            url = "/unopened"
        }
        coEvery { remote.getSearchManga(1, "Unopened", any()) } returns MangasPage(listOf(result), false)
        coEvery { remote.getMangaUpdate(any(), any(), any(), true) } coAnswers {
            if (fail) error("Chapter fetch failed")
            val chapter = SChapter.create().apply {
                url = "/chapter-1"
                name = "Chapter 1"
                chapter_number = 1f
            }
            SMangaUpdate(firstArg<SManga>().apply { status = SManga.ONGOING }, listOf(chapter))
        }
        GetSource.registerSource(coldSourceId to remote)
        val search = graphql(
            """mutation { fetchSourceManga(input: {source: "$coldSourceId", type: SEARCH, page: 1, query: "Unopened"}) {
                mangas { id }
            } }""",
            user = owner,
        )
        search.assertNoErrors()
        target = search.dataPath("fetchSourceManga", "mangas", "0", "id") as Int
        assertTrue(transaction { ChapterTable.selectAll().where { ChapterTable.manga eq target }.empty() })
        chapterState(chapter(source, 1f, 1), ownerId, read = true, bookmarked = true, page = 6, time = 12L)
    }

    @Test
    fun migratesUnopenedSearchResult() {
        coldTarget()
        assertEquals(payload(0, 1, 0), migrate())
        val id = transaction { ChapterTable.selectAll().where { ChapterTable.manga eq target }.single()[ChapterTable.id].value }
        assertEquals(Progress(true, true, 6, 12L), progress(id, ownerId))
        assertEquals(false to 0L, library(source, ownerId))
    }

    @Test
    fun failedFetchKeepsSource() {
        coldTarget(fail = true)
        migrateResponse().assertHasError()
        assertEquals(true to 0L, library(source, ownerId))
        assertEquals(null, library(target, ownerId))
    }

    @Test
    fun zeroMatchesDoesNotMoveSource() {
        chapterState(chapter(source, 1f, 1), ownerId, read = false, bookmarked = true, page = 0, time = 0L)
        chapter(target, 2f, 2)
        migrateResponse().assertHasError()
        assertEquals(true to 0L, library(source, ownerId))
        assertEquals(null, library(target, ownerId))
    }

    @Test
    fun copiesDefaultsByChapterNumberAndFallbackOrderForTheCaller() {
        val category = category("New category", ownerId, source)
        val sharedCategory = category("Already assigned", ownerId, source, target)
        val otherCategory = category("Other user's category", 1, source)
        val numbered = chapter(target, 5.1234f, 8)
        val unnumbered = chapter(target, -2f, 2)
        val unmatched = chapter(target, 7f, 3)
        val numberedWithoutMatch = chapter(target, -1f, 1)
        val otherOnly = chapter(target, 9f, 9)
        val numberedSource = chapter(source, 5.1233f, 1)
        val unnumberedSource = chapter(source, -1f, 2)
        val otherOnlySource = chapter(source, 9f, 4)
        chapterState(numberedSource, ownerId, read = true, bookmarked = true, page = 6, time = 12L)
        chapterState(unnumberedSource, ownerId, read = false, bookmarked = true, page = 2, time = 15L)
        chapterState(chapter(source, -1f, 3), ownerId, read = true, bookmarked = true, page = 5, time = 16L)
        chapterState(otherOnlySource, 1, read = true, bookmarked = true, page = 8, time = 20L)
        chapterState(numbered, 1, read = false, bookmarked = false, page = 4, time = 21L)
        note(source, ownerId, "notes", "source note")
        note(source, ownerId, "Yomihime/notes", "namespaced note")
        note(source, ownerId, "reader-setting", "source setting")
        note(source, 1, "notes", "admin source note")
        note(target, ownerId, "notes", "old target note")
        note(target, 1, "notes", "admin target note")
        track(source, ownerId, 1, 101L)
        track(source, ownerId, 2, 102L)
        track(source, 1, 3, 103L)
        track(target, ownerId, 1, 201L)
        track(target, 1, 2, 202L)
        transaction {
            MangaUserTable.insert {
                it[manga] = this@MigrateMangaTest.source
                it[user] = 1
                it[inLibrary] = true
            }
        }

        assertEquals(payload(categories = 1, chapters = 2, tracks = 1), migrate())
        val addedAt = requireNotNull(library(target, ownerId)).second
        assertTrue(addedAt > 0L)
        assertEquals(payload(categories = 0, chapters = 2, tracks = 0), migrate())
        assertEquals(true to addedAt, library(target, ownerId))
        // The source's third chapter has no counterpart. Retain the original.
        assertEquals(true to 0L, library(source, ownerId))
        assertEquals(true to 0L, library(source, 1))
        assertEquals(true to 0L, library(target, 1))
        assertEquals(setOf(category, sharedCategory), categories(target, ownerId))
        assertEquals(setOf(otherCategory), categories(source, 1))
        assertEquals(emptySet(), categories(target, 1))
        assertEquals(mapOf("notes" to "source note", "Yomihime/notes" to "namespaced note"), notes(target, ownerId))
        assertEquals(mapOf("notes" to "admin target note"), notes(target, 1))
        assertEquals(Progress(true, true, 6, 12L), progress(numbered, ownerId))
        assertEquals(Progress(false, true, 2, 15L), progress(unnumbered, ownerId))
        assertEquals(Progress(false, false, 4, 21L), progress(numbered, 1))
        assertEquals(null, progress(unmatched, ownerId))
        assertEquals(null, progress(numberedWithoutMatch, ownerId))
        assertEquals(null, progress(otherOnly, ownerId))
        assertEquals(mapOf(1 to 201L, 2 to 102L), tracks(target, ownerId))
        assertEquals(mapOf(1 to 101L, 2 to 102L), tracks(source, ownerId))
        assertEquals(mapOf(2 to 202L), tracks(target, 1))
    }

    @Test
    fun reportsPartialProgressAndKeepsSource() {
        chapterState(chapter(source, 1f, 1), ownerId, read = false, bookmarked = false, page = 4, time = 12L)
        chapterState(chapter(source, 2f, 2), ownerId, read = false, bookmarked = true, page = 0, time = 0L)
        val first = chapter(target, 1f, 1)
        val response = graphql(
            """mutation { migrateManga(input: {sourceMangaId: $source, targetMangaId: $target}) {
                unmatchedChapterNames copiedChaptersCount
            } }""",
            user = owner,
        )
        response.assertNoErrors()
        assertEquals(listOf("Chapter 2"), response.dataPath("migrateManga", "unmatchedChapterNames"))
        assertEquals(1, response.dataPath("migrateManga", "copiedChaptersCount"))
        assertEquals(Progress(false, false, 4, 12L), progress(first, ownerId))
        assertEquals(true to 0L, library(source, ownerId))
    }

    @Test
    fun doesNotFetchForUnselectedState() {
        coldTarget(fail = true)
        assertEquals(payload(0, 0, 0), migrate(mapOf("copyBookmarks" to false, "copyReadProgress" to false)))
        assertEquals(false to 0L, library(source, ownerId))
    }

    @Test
    fun honorsDisabledFlagsAndCopiesProgressAndBookmarksIndependently() {
        val sourceChapter = chapter(source, 0f, 1)
        val targetChapter = chapter(target, 0f, 2)
        chapterState(sourceChapter, ownerId, read = true, bookmarked = true, page = 6, time = 12L)
        chapterState(targetChapter, ownerId, read = false, bookmarked = false, page = 3, time = 9L)
        category("Excluded category", ownerId, source)
        note(source, ownerId, "notes", "excluded note")
        track(source, ownerId, 1, 101L)
        transaction {
            MangaUserTable.insert {
                it[manga] = target
                it[user] = ownerId
                it[inLibraryAt] = 50L
            }
        }
        val disabled =
            mapOf(
                "copyCategories" to false,
                "copyNote" to false,
                "copyReadProgress" to false,
                "copyBookmarks" to false,
                "copyTrackRecords" to false,
                "removeSourceFromLibrary" to false,
            )

        assertEquals(payload(0, 0, 0), migrate(disabled))
        assertEquals(Progress(false, false, 3, 9L), progress(targetChapter, ownerId))
        assertEquals(payload(0, 1, 0), migrate(disabled + ("copyReadProgress" to true)))
        assertEquals(Progress(true, false, 6, 12L), progress(targetChapter, ownerId))
        transaction {
            ChapterUserTable.update({ (ChapterUserTable.chapter eq sourceChapter) and (ChapterUserTable.user eq ownerId) }) {
                it[isRead] = false
                it[lastPageRead] = 2
                it[lastReadAt] = 31L
            }
        }
        assertEquals(payload(0, 1, 0), migrate(disabled + ("copyBookmarks" to true)))
        assertEquals(Progress(true, true, 6, 12L), progress(targetChapter, ownerId))
        assertEquals(true to 50L, library(target, ownerId))
        assertEquals(true to 0L, library(source, ownerId))
        assertTrue(categories(target, ownerId).isEmpty())
        assertTrue(notes(target, ownerId).isEmpty())
        assertTrue(tracks(target, ownerId).isEmpty())
    }

    @Test
    fun rejectsUnauthenticatedEqualAndMissingMangas() {
        migrateResponse(user = UserType.Visitor).assertHasError()
        listOf(
            mapOf("targetMangaId" to source) to "Source and target manga must be different",
            mapOf("sourceMangaId" to 0) to "Source manga 0 does not exist",
            mapOf("targetMangaId" to 0) to "Target manga 0 does not exist",
        ).forEach { (input, message) ->
            val response = migrateResponse(input)
            response.assertHasError()
            assertTrue(response.errors.orEmpty().any { message in it.message })
        }
        assertEquals(true to 0L, library(source, ownerId))
        assertEquals(null, library(target, ownerId))
    }

    @Test
    fun exposesNonNullPayloadsAndBooleanDefaults() {
        val schema = runBlocking { GraphQLSchemaProvider.getSchema() }
        val mutations = requireNotNull(schema.mutationType)
        val clear = mutations.getFieldDefinition("clearHistory")
        val migrate = mutations.getFieldDefinition("migrateManga")
        assertEquals("ClearHistoryPayload!", GraphQLTypeUtil.simplePrint(clear.type))
        assertEquals("ClearHistoryInput!", GraphQLTypeUtil.simplePrint(clear.getArgument("input").type))
        assertEquals("MigrateMangaPayload!", GraphQLTypeUtil.simplePrint(migrate.type))
        assertEquals("MigrateMangaInput!", GraphQLTypeUtil.simplePrint(migrate.getArgument("input").type))
        val input = schema.getType("MigrateMangaInput") as GraphQLInputObjectType
        listOf("copyCategories", "copyNote", "copyReadProgress", "copyBookmarks", "copyTrackRecords", "removeSourceFromLibrary").forEach {
            val field = input.getField(it)
            assertEquals("Boolean!", GraphQLTypeUtil.simplePrint(field.type))
            assertEquals(true, field.inputFieldDefaultValue.value)
        }
    }

    private fun payload(
        categories: Int,
        chapters: Int,
        tracks: Int,
    ) = mapOf(
        "clientMutationId" to "migration",
        "targetManga" to mapOf("id" to target, "inLibrary" to true),
        "copiedCategoriesCount" to categories,
        "copiedChaptersCount" to chapters,
        "copiedTrackRecordsCount" to tracks,
    )

    private fun migrate(overrides: Map<String, Any> = emptyMap()): Any? =
        migrateResponse(overrides).also { it.assertNoErrors() }.dataPath("migrateManga")

    private fun migrateResponse(
        overrides: Map<String, Any> = emptyMap(),
        user: UserType = owner,
    ) = graphql(
        """
        mutation (${'$'}input: MigrateMangaInput!) {
            migrateManga(input: ${'$'}input) {
                clientMutationId
                targetManga { id inLibrary }
                copiedCategoriesCount
                copiedChaptersCount
                copiedTrackRecordsCount
            }
        }
        """.trimIndent(),
        mapOf("input" to (mapOf("sourceMangaId" to source, "targetMangaId" to target, "clientMutationId" to "migration") + overrides)),
        user = user,
    )

    private fun chapter(
        mangaId: Int,
        number: Float,
        order: Int,
    ): Int =
        transaction {
            ChapterTable.insertAndGetId {
                it[manga] = mangaId
                it[name] = "Chapter $order"
                it[url] = "chapter-$order"
                it[chapter_number] = number
                it[sourceOrder] = order
                it[memo] = JsonObject(emptyMap())
            }.value
        }

    private data class Progress(
        val read: Boolean,
        val bookmarked: Boolean,
        val page: Int,
        val time: Long,
    )

    private fun chapterState(
        chapterId: Int,
        userId: Int,
        read: Boolean,
        bookmarked: Boolean,
        page: Int,
        time: Long,
    ) {
        transaction {
            ChapterUserTable.insert {
                it[chapter] = chapterId
                it[user] = userId
                it[isRead] = read
                it[isBookmarked] = bookmarked
                it[lastPageRead] = page
                it[lastReadAt] = time
            }
        }
    }

    private fun progress(chapterId: Int, userId: Int): Progress? =
        transaction {
            ChapterUserTable.selectAll().where { (ChapterUserTable.chapter eq chapterId) and (ChapterUserTable.user eq userId) }
                .singleOrNull()
                ?.let {
                    Progress(
                        it[ChapterUserTable.isRead],
                        it[ChapterUserTable.isBookmarked],
                        it[ChapterUserTable.lastPageRead],
                        it[ChapterUserTable.lastReadAt],
                    )
                }
        }

    private fun category(categoryName: String, userId: Int, vararg mangaIds: Int): Int =
        transaction {
            val categoryId = CategoryTable.insertAndGetId {
                it[name] = categoryName
                it[user] = userId
                it[order] = 100
            }.value
            mangaIds.forEach { mangaId ->
                CategoryMangaTable.insert {
                    it[category] = categoryId
                    it[manga] = mangaId
                    it[user] = userId
                }
            }
            categoryId
        }

    private fun categories(mangaId: Int, userId: Int): Set<Int> =
        transaction {
            CategoryMangaTable.selectAll().where { (CategoryMangaTable.manga eq mangaId) and (CategoryMangaTable.user eq userId) }
                .map { it[CategoryMangaTable.category].value }.toSet()
        }

    private fun note(mangaId: Int, userId: Int, noteKey: String, noteValue: String) {
        transaction {
            MangaMetaTable.insert {
                it[ref] = mangaId
                it[user] = userId
                it[key] = noteKey
                it[value] = noteValue
            }
        }
    }

    private fun notes(mangaId: Int, userId: Int): Map<String, String> =
        transaction {
            MangaMetaTable.selectAll().where { (MangaMetaTable.ref eq mangaId) and (MangaMetaTable.user eq userId) }
                .associate { it[MangaMetaTable.key] to it[MangaMetaTable.value] }
        }

    private fun track(manga: Int, userId: Int, tracker: Int, remote: Long) {
        transaction {
            TrackRecordTable.insert {
                it[mangaId] = manga
                it[user] = userId
                it[trackerId] = tracker
                it[remoteId] = remote
                it[libraryId] = remote + 1000L
                it[title] = "Tracked manga $remote"
                it[lastChapterRead] = 2.5
                it[totalChapters] = 10
                it[status] = 1
                it[score] = 8.0
                it[remoteUrl] = "https://example.org/$remote"
                it[startDate] = 100L
                it[finishDate] = 200L
                it[private] = true
            }
        }
    }

    private fun tracks(mangaId: Int, userId: Int): Map<Int, Long> =
        transaction {
            TrackRecordTable.selectAll().where { (TrackRecordTable.mangaId eq mangaId) and (TrackRecordTable.user eq userId) }
                .associate { it[TrackRecordTable.trackerId] to it[TrackRecordTable.remoteId] }
        }

    private fun library(mangaId: Int, userId: Int): Pair<Boolean, Long>? =
        transaction {
            MangaUserTable.selectAll().where { (MangaUserTable.manga eq mangaId) and (MangaUserTable.user eq userId) }
                .singleOrNull()
                ?.let { it[MangaUserTable.inLibrary] to it[MangaUserTable.inLibraryAt] }
        }
}
