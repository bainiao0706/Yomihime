package suwayomi.tachidesk.graphql

import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.model.SMangaUpdate
import io.mockk.coEvery
import io.mockk.mockk
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.core.inList
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.insert
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.jetbrains.exposed.v1.jdbc.update
import suwayomi.tachidesk.global.model.table.UserAccountTable
import suwayomi.tachidesk.manga.impl.Manga
import suwayomi.tachidesk.manga.impl.MangaList
import suwayomi.tachidesk.manga.impl.update.IUpdater
import suwayomi.tachidesk.manga.impl.update.JobStatus
import suwayomi.tachidesk.manga.impl.util.source.GetSource
import suwayomi.tachidesk.manga.model.table.MangaTable
import suwayomi.tachidesk.manga.model.table.MangaUserTable
import suwayomi.tachidesk.server.user.UserType
import suwayomi.tachidesk.test.GraphQLTest
import suwayomi.tachidesk.test.createLibraryManga
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class LibraryUpdateErrorsTest : GraphQLTest() {
    private val query = "{ libraryUpdateErrors { id manga { id title thumbnailUrl sourceId } message occurredAt } }"

    @Test
    fun recordsLatestFailurePerOwnerAndClearsItAfterSuccess() {
        val updater = Injekt.get<IUpdater>()
        val sourceId = 999_070L
        val source = mockk<Source>()
        val otherId = createTestUser("library-update-errors-owner")
        val other = UserType.User(otherId, emptyList())
        val shared = createLibraryManga("Shared update")
        val otherOnly = createLibraryManga("Private update", otherId)
        val mangaIds = listOf(shared, otherOnly)

        fun update(
            mangaId: Int,
            userId: Int?,
            expected: JobStatus,
        ) = runBlocking {
            updater.addMangasToQueue(listOf(Manga.getManga(mangaId)), userId)
            withTimeout(10_000) {
                while (updater.getStatus().mangaUpdates.none { it.manga.id == mangaId && it.status == expected }) {
                    delay(10)
                }
            }
        }

        try {
            transaction {
                MangaTable.update({ MangaTable.id inList mangaIds }) {
                    it[initialized] = true
                    it[sourceReference] = sourceId
                    it[thumbnail_url] = "https://example.org/cover.jpg"
                }
                MangaUserTable.insert {
                    it[manga] = shared
                    it[user] = otherId
                    it[inLibrary] = true
                }
            }
            GetSource.registerSource(sourceId to source)
            coEvery { source.getMangaUpdate(any(), any(), any(), any()) } throws IllegalStateException("Source offline")
            update(shared, 1, JobStatus.FAILED)
            update(otherOnly, null, JobStatus.FAILED)

            graphql(query, user = UserType.Visitor).assertHasError()
            graphql("mutation { clearLibraryUpdateErrors(input: {}) { clearedCount } }", user = UserType.Visitor).assertHasError()
            val first = errors(admin).single()
            assertEquals("Source offline", first.path("message"))
            assertTrue(first.path("occurredAt").toString().toLong() > 0)
            assertEquals(
                mapOf("id" to shared, "title" to "Shared update", "thumbnailUrl" to MangaList.proxyThumbnailUrl(shared), "sourceId" to "$sourceId"),
                first.path("manga"),
            )
            assertEquals(setOf(shared, otherOnly), errors(other).map { it.path("manga", "id") }.toSet())

            coEvery { source.getMangaUpdate(any(), any(), any(), any()) } throws IllegalStateException("Verification required")
            update(shared, null, JobStatus.FAILED)
            val latest = errors(admin).single()
            assertEquals(first.path("id"), latest.path("id"))
            assertEquals("Verification required", latest.path("message"))
            assertTrue(latest.path("occurredAt").toString().toLong() >= first.path("occurredAt").toString().toLong())
            assertEquals(0, clear(admin, "{ mangaIds: [] }"))
            assertEquals(1, clear(admin, "{ mangaIds: [$shared, $otherOnly] }"))
            assertTrue(errors(admin).isEmpty())
            assertEquals(setOf(shared, otherOnly), errors(other).map { it.path("manga", "id") }.toSet())

            update(shared, 1, JobStatus.FAILED)
            val chapter =
                SChapter.create().apply {
                    url = "chapter-1"
                    name = "Chapter 1"
                    chapter_number = 1f
                }
            coEvery { source.getMangaUpdate(any(), any(), any(), any()) } answers {
                SMangaUpdate(firstArg<SManga>(), listOf(chapter))
            }
            update(shared, 1, JobStatus.COMPLETE)
            assertTrue(errors(admin).isEmpty())
            assertEquals(otherOnly, errors(other).single().path("manga", "id"))
            assertEquals(0, clear(admin))
            assertEquals(1, clear(other))
            assertTrue(errors(other).isEmpty())
        } finally {
            updater.reset()
            GetSource.unregisterSource(sourceId)
            transaction {
                MangaTable.deleteWhere { id inList mangaIds }
                UserAccountTable.deleteWhere { id eq otherId }
            }
        }
    }

    private fun errors(user: UserType): List<*> =
        graphql(query, user = user)
            .also { it.assertNoErrors() }
            .dataPath("libraryUpdateErrors") as List<*>

    private fun clear(
        user: UserType,
        input: String = "{}",
    ): Any? =
        graphql("mutation { clearLibraryUpdateErrors(input: $input) { clearedCount } }", user = user)
            .also { it.assertNoErrors() }
            .dataPath("clearLibraryUpdateErrors", "clearedCount")
}
