package suwayomi.tachidesk.server.database.migration

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import de.neonew.exposed.migrations.helpers.AddTableMigration
import org.jetbrains.exposed.v1.core.ReferenceOption
import org.jetbrains.exposed.v1.core.Table
import org.jetbrains.exposed.v1.core.dao.id.IntIdTable

@Suppress("ClassName", "unused")
class M0070_AddLibraryUpdateErrors : AddTableMigration() {
    private object UserAccountTable : IntIdTable()

    private object MangaTable : IntIdTable()

    private object LibraryUpdateErrorTable : IntIdTable() {
        val user = reference("user_id", UserAccountTable, ReferenceOption.CASCADE)
        val manga = reference("manga_id", MangaTable, ReferenceOption.CASCADE).index()
        val sourceId = long("source_id")
        val message = text("message")
        val occurredAt = long("occurred_at")

        init {
            uniqueIndex(user, manga)
        }
    }

    override val tables: Array<Table>
        get() = arrayOf(LibraryUpdateErrorTable)
}
