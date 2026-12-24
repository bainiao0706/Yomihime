package suwayomi.tachidesk.graphql

import org.jetbrains.exposed.v1.core.and
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.core.inList
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.insert
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.jetbrains.exposed.v1.jdbc.update
import suwayomi.tachidesk.global.model.table.UserAccountTable
import suwayomi.tachidesk.manga.model.table.ChapterTable
import suwayomi.tachidesk.manga.model.table.ChapterUserTable
import suwayomi.tachidesk.manga.model.table.MangaTable
import suwayomi.tachidesk.server.user.UserType
import suwayomi.tachidesk.test.GraphQLTest
import suwayomi.tachidesk.test.createChapters
import suwayomi.tachidesk.test.createLibraryManga
import kotlin.test.Test
import kotlin.test.assertEquals

class ClearHistoryTest : GraphQLTest() {
    @Test
    fun clearsByChapterThenMangaThenUserWithoutChangingProgress() {
        val ownerId = createTestUser("clear-history-owner")
        val owner = UserType.User(ownerId, emptyList())
        val firstManga = createLibraryManga("Clear history first", ownerId)
        val secondManga = createLibraryManga("Clear history second", ownerId)
        try {
            createChapters(firstManga, 4, read = false)
            createChapters(secondManga, 2, read = false)
            val (first, second, alreadyClear, negative) = chapterIds(firstManga)
            val (third, withoutUserState) = chapterIds(secondManga)
            transaction {
                listOf(first to 11L, second to 22L, alreadyClear to 0L, negative to -1L, third to 33L).forEach { (id, time) ->
                    ChapterUserTable.insert {
                        it[chapter] = id
                        it[user] = ownerId
                        it[lastReadAt] = time
                        it[isRead] = true
                        it[isBookmarked] = true
                        it[lastPageRead] = 7
                    }
                }
                ChapterUserTable.update({ (ChapterUserTable.chapter eq third) and (ChapterUserTable.user eq 1) }) {
                    it[lastReadAt] = 99L
                }
            }

            graphql("mutation { clearHistory(input: {}) { clearedCount } }", user = UserType.Visitor).assertHasError()
            assertEquals(
                mapOf("clientMutationId" to "history", "clearedCount" to 0),
                clear(owner, "{chapterIds: [], mangaId: $firstManga}"),
            )
            assertEquals(
                mapOf("clientMutationId" to "history", "clearedCount" to 1),
                clear(owner, "{chapterIds: [$first, $first, $withoutUserState, 0], mangaId: $secondManga}"),
            )
            assertEquals(mapOf(first to 0L, second to 22L, third to 33L, alreadyClear to 0L, negative to -1L), history(ownerId))

            assertEquals(1, clear(owner, "{mangaId: $firstManga}")["clearedCount"])
            assertEquals(mapOf(first to 0L, second to 0L, third to 33L, alreadyClear to 0L, negative to -1L), history(ownerId))
            assertEquals(1, clear(owner, "{}")["clearedCount"])
            assertEquals(0, clear(owner, "{}")["clearedCount"])
            assertEquals(mapOf(first to 0L, second to 0L, third to 0L, alreadyClear to 0L, negative to -1L), history(ownerId))
            assertEquals(1, clear(owner, "{chapterIds: [$negative]}")["clearedCount"])
            assertEquals(0L, history(ownerId)[negative])
            assertEquals(99L, history(1)[third])
        } finally {
            transaction {
                MangaTable.deleteWhere { id inList listOf(firstManga, secondManga) }
                UserAccountTable.deleteWhere { id eq ownerId }
            }
        }
    }

    private fun chapterIds(mangaId: Int): List<Int> =
        transaction {
            ChapterTable.selectAll().where { ChapterTable.manga eq mangaId }.orderBy(ChapterTable.sourceOrder)
                .map { it[ChapterTable.id].value }
        }

    private fun history(userId: Int): Map<Int, Long> =
        transaction {
            ChapterUserTable.selectAll().where { ChapterUserTable.user eq userId }.associate { row ->
                if (userId != 1) {
                    assertEquals(true, row[ChapterUserTable.isRead])
                    assertEquals(true, row[ChapterUserTable.isBookmarked])
                    assertEquals(7, row[ChapterUserTable.lastPageRead])
                }
                row[ChapterUserTable.chapter].value to row[ChapterUserTable.lastReadAt]
            }
        }

    private fun clear(
        user: UserType,
        input: String,
    ): Map<*, *> {
        val fields = input.removePrefix("{").removeSuffix("}")
        val response =
            graphql(
                """mutation { clearHistory(input: {clientMutationId: "history" $fields}) { clientMutationId clearedCount } }""",
                user = user,
            )
        response.assertNoErrors()
        return response.dataPath("clearHistory") as Map<*, *>
    }
}
