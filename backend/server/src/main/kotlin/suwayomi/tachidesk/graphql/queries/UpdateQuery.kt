package suwayomi.tachidesk.graphql.queries

import com.expediagroup.graphql.generator.annotations.GraphQLDeprecated
import com.expediagroup.graphql.generator.annotations.GraphQLIgnore
import kotlinx.coroutines.flow.first
import org.jetbrains.exposed.v1.core.SortOrder
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import suwayomi.tachidesk.graphql.directives.RequireAuth
import suwayomi.tachidesk.graphql.types.LibraryUpdateStatus
import suwayomi.tachidesk.graphql.types.MangaType
import suwayomi.tachidesk.graphql.types.UpdateStatus
import suwayomi.tachidesk.manga.impl.update.IUpdater
import suwayomi.tachidesk.manga.model.table.LibraryUpdateErrorTable
import suwayomi.tachidesk.manga.model.table.MangaTable
import suwayomi.tachidesk.manga.model.table.getWithUserData
import suwayomi.tachidesk.server.JavalinSetup.future
import uy.kohesive.injekt.injectLazy
import java.util.concurrent.CompletableFuture

class UpdateQuery {
    private val updater: IUpdater by injectLazy()

    @GraphQLDeprecated("Replaced with libraryUpdateStatus", ReplaceWith("libraryUpdateStatus"))
    @RequireAuth
    fun updateStatus(): CompletableFuture<UpdateStatus> =
        future {
            UpdateStatus(updater.status.first())
        }

    @RequireAuth
    fun libraryUpdateStatus(): CompletableFuture<LibraryUpdateStatus> =
        future {
            LibraryUpdateStatus(updater.getStatus())
        }

    data class LibraryUpdateError(
        val id: Int,
        val manga: MangaType,
        val message: String,
        val occurredAt: Long,
    )

    @RequireAuth
    fun libraryUpdateErrors(
        @GraphQLIgnore
        userId: Int,
    ): List<LibraryUpdateError> =
        transaction {
            LibraryUpdateErrorTable
                .innerJoin(MangaTable.getWithUserData(userId))
                .selectAll()
                .where { LibraryUpdateErrorTable.user eq userId }
                .orderBy(LibraryUpdateErrorTable.occurredAt to SortOrder.DESC, LibraryUpdateErrorTable.id to SortOrder.DESC)
                .map {
                    LibraryUpdateError(
                        id = it[LibraryUpdateErrorTable.id].value,
                        manga = MangaType(it),
                        message = it[LibraryUpdateErrorTable.message],
                        occurredAt = it[LibraryUpdateErrorTable.occurredAt],
                    )
                }
        }

    data class LastUpdateTimestampPayload(
        val timestamp: Long,
    )

    @RequireAuth
    fun lastUpdateTimestamp(): LastUpdateTimestampPayload = LastUpdateTimestampPayload(updater.getLastUpdateTimestamp())
}
