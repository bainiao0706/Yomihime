package suwayomi.tachidesk.manga.model.table

import org.jetbrains.exposed.v1.core.ReferenceOption
import org.jetbrains.exposed.v1.core.dao.id.IntIdTable
import suwayomi.tachidesk.global.model.table.UserAccountTable

object LibraryUpdateErrorTable : IntIdTable() {
    val user = reference("user_id", UserAccountTable, ReferenceOption.CASCADE)
    val manga = reference("manga_id", MangaTable, ReferenceOption.CASCADE).index()
    val sourceId = long("source_id")
    val message = text("message")
    val occurredAt = long("occurred_at")

    init {
        uniqueIndex(user, manga)
    }
}
