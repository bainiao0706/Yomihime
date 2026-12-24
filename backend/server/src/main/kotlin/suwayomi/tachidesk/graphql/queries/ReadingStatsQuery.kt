/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, you can obtain one at https://mozilla.org/MPL/2.0/. */

package suwayomi.tachidesk.graphql.queries

import com.expediagroup.graphql.generator.annotations.GraphQLIgnore
import org.jetbrains.exposed.v1.core.and
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.core.greater
import org.jetbrains.exposed.v1.core.or
import org.jetbrains.exposed.v1.jdbc.select
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import suwayomi.tachidesk.graphql.directives.RequireAuth
import suwayomi.tachidesk.manga.model.table.ChapterTable
import suwayomi.tachidesk.manga.model.table.ChapterUserTable
import suwayomi.tachidesk.manga.model.table.MangaUserTable
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

data class DailyReadingActivity(
    val date: String,
    val chaptersRead: Int,
)

data class ReadingStatsSummary(
    val totalLibraryMangas: Int,
    val totalChaptersRead: Int,
    val totalPagesReadEstimate: Int,
    val currentStreakDays: Int,
    val longestStreakDays: Int,
    val dailyActivity: List<DailyReadingActivity>,
)

class ReadingStatsQuery {
    companion object {
        internal const val DEFAULT_DAYS = 30
    }

    @RequireAuth
    fun readingStatsSummary(
        @GraphQLIgnore
        userId: Int,
        days: Int? = DEFAULT_DAYS,
    ): ReadingStatsSummary {
        val zone = ZoneId.systemDefault()
        val today = LocalDate.now(zone)
        return transaction {
            val libraryCount =
                MangaUserTable.select(MangaUserTable.id)
                    .where { (MangaUserTable.user eq userId) and (MangaUserTable.inLibrary eq true) }
                    .count()
            val progress =
                ChapterUserTable.innerJoin(ChapterTable)
                    .select(ChapterUserTable.isRead, ChapterUserTable.lastPageRead, ChapterUserTable.lastReadAt, ChapterTable.pageCount)
                    .where {
                        (ChapterUserTable.user eq userId) and
                            ((ChapterUserTable.isRead eq true) or
                                (ChapterUserTable.lastPageRead greater 0) or
                                (ChapterUserTable.lastReadAt greater 0L))
                    }.asSequence().map {
                        ReadingProgress(
                            isRead = it[ChapterUserTable.isRead],
                            lastPageRead = it[ChapterUserTable.lastPageRead],
                            lastReadAt = it[ChapterUserTable.lastReadAt],
                            pageCount = it[ChapterTable.pageCount],
                        )
                    }
            summarizeReadingProgress(libraryCount.toInt(), progress, days ?: DEFAULT_DAYS, today, zone)
        }
    }
}

internal data class ReadingProgress(
    val isRead: Boolean,
    val lastPageRead: Int,
    val lastReadAt: Long,
    val pageCount: Int,
)

internal fun summarizeReadingProgress(
    libraryCount: Int,
    progress: Sequence<ReadingProgress>,
    days: Int,
    today: LocalDate,
    zone: ZoneId,
): ReadingStatsSummary {
    var chaptersRead = 0
    var pagesRead = 0L
    val activity = mutableMapOf<LocalDate, Int>()
    val tomorrowStartsAt = today.plusDays(1).atStartOfDay(zone).toEpochSecond()

    for (chapter in progress) {
        if (chapter.isRead) chaptersRead++
        pagesRead +=
            if (chapter.isRead && chapter.pageCount > 0) {
                chapter.pageCount.toLong()
            } else {
                (chapter.lastPageRead.toLong() + 1).coerceAtLeast(0)
            }

        if (chapter.lastReadAt in 1 until tomorrowStartsAt) {
            val date = Instant.ofEpochSecond(chapter.lastReadAt).atZone(zone).toLocalDate()
            activity.merge(date, 1, Int::plus)
        }
    }

    var previousDate: LocalDate? = null
    var streak = 0
    var longestStreak = 0
    for (date in activity.keys.sorted()) {
        streak = if (previousDate == date.minusDays(1)) streak + 1 else 1
        longestStreak = maxOf(longestStreak, streak)
        previousDate = date
    }
    val currentStreak = if (previousDate == today || previousDate == today.minusDays(1)) streak else 0
    val windowDays = days.coerceIn(7, 365)
    val startDate = today.minusDays(windowDays.toLong() - 1)

    return ReadingStatsSummary(
        totalLibraryMangas = libraryCount,
        totalChaptersRead = chaptersRead,
        totalPagesReadEstimate = pagesRead.coerceAtMost(Int.MAX_VALUE.toLong()).toInt(),
        currentStreakDays = currentStreak,
        longestStreakDays = longestStreak,
        dailyActivity =
            List(windowDays) { offset ->
                val date = startDate.plusDays(offset.toLong())
                DailyReadingActivity(date.toString(), activity.getOrDefault(date, 0))
            },
    )
}
