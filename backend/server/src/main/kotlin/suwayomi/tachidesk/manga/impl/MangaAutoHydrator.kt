package suwayomi.tachidesk.manga.impl

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import io.github.oshai.kotlinlogging.KotlinLogging
import io.github.reactivecircus.cache4k.Cache
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.jetbrains.exposed.v1.core.and
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.core.or
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import suwayomi.tachidesk.manga.model.table.MangaTable
import suwayomi.tachidesk.server.serverConfig
import kotlin.time.Duration.Companion.seconds

internal object MangaAutoHydrator {
    private val logger = KotlinLogging.logger {}
    private val failures = Cache.Builder<Int, Unit>().expireAfterWrite(45.seconds).build()

    suspend fun hydrateIfNeeded(mangaId: Int) {
        if (!serverConfig.autoFetchMangaDetailsOnQuery.value || findColdManga(mangaId) == null) return

        Manga.mangaInfoMutex.get(mangaId) { Mutex() }.withLock {
            if (failures.get(mangaId) != null) return
            val manga = findColdManga(mangaId) ?: return
            try {
                Manga.fetchAndStoreMangaUpdate(
                    manga,
                    updateManga = !manga[MangaTable.initialized],
                    updateChapters = manga[MangaTable.chaptersLastFetchedAt] == 0L,
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                failures.put(mangaId, Unit)
                logger.warn(e) {
                    "Could not hydrate manga $mangaId from source ${manga[MangaTable.sourceReference]}. " +
                        "Serving cached data and pausing automatic retries for 45 seconds."
                }
            }
        }
    }

    private fun findColdManga(mangaId: Int) =
        transaction {
            MangaTable
                .selectAll()
                .where {
                    (MangaTable.id eq mangaId) and
                        ((MangaTable.initialized eq false) or (MangaTable.chaptersLastFetchedAt eq 0L))
                }.firstOrNull()
        }
}
