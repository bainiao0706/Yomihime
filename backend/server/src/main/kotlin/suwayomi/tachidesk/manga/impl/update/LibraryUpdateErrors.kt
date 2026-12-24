package suwayomi.tachidesk.manga.impl.update

import org.jetbrains.exposed.v1.core.and
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.core.inList
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.select
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.jetbrains.exposed.v1.jdbc.upsert
import suwayomi.tachidesk.manga.model.table.LibraryUpdateErrorTable
import suwayomi.tachidesk.manga.model.table.MangaUserTable

object LibraryUpdateErrors {
    fun recordFailure(
        mangaId: Int,
        sourceId: Long,
        message: String,
    ) {
        val occurredAt = System.currentTimeMillis()
        transaction {
            MangaUserTable
                .select(MangaUserTable.user)
                .where { (MangaUserTable.manga eq mangaId) and (MangaUserTable.inLibrary eq true) }
                .forEach { owner ->
                    LibraryUpdateErrorTable.upsert(LibraryUpdateErrorTable.user, LibraryUpdateErrorTable.manga) {
                        it[user] = owner[MangaUserTable.user]
                        it[manga] = mangaId
                        it[LibraryUpdateErrorTable.sourceId] = sourceId
                        it[LibraryUpdateErrorTable.message] = message
                        it[LibraryUpdateErrorTable.occurredAt] = occurredAt
                    }
                }
        }
    }

    fun clearForManga(mangaId: Int) {
        transaction {
            LibraryUpdateErrorTable.deleteWhere { manga eq mangaId }
        }
    }

    fun clearForUser(
        userId: Int,
        mangaIds: List<Int>?,
    ): Int =
        transaction {
            LibraryUpdateErrorTable.deleteWhere {
                val caller = user eq userId
                if (mangaIds == null) caller else caller and (manga inList mangaIds)
            }
        }
}
