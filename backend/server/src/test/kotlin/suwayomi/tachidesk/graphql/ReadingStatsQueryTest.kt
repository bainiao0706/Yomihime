/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, you can obtain one at https://mozilla.org/MPL/2.0/. */

package suwayomi.tachidesk.graphql

import graphql.ExecutionInput
import graphql.GraphQL
import graphql.schema.GraphQLArgument
import kotlinx.coroutines.runBlocking
import org.jetbrains.exposed.v1.jdbc.Database
import org.jetbrains.exposed.v1.jdbc.transactions.TransactionManager
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import suwayomi.tachidesk.graphql.queries.DailyReadingActivity
import suwayomi.tachidesk.graphql.queries.ReadingProgress
import suwayomi.tachidesk.graphql.queries.summarizeReadingProgress
import suwayomi.tachidesk.graphql.server.GraphQLSchemaProvider
import suwayomi.tachidesk.server.JavalinSetup
import suwayomi.tachidesk.server.ServerConfig
import suwayomi.tachidesk.server.user.UserType
import suwayomi.tachidesk.server.util.ConfigTypeRegistration
import xyz.nulldev.ts.config.GlobalConfigManager
import java.time.LocalDate
import java.time.ZoneId
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class ReadingStatsQueryTest {
    private val today = LocalDate.parse("2026-03-09")
    private val zone = ZoneId.of("America/New_York")

    @Test
    fun `groups local dates across daylight saving and counts streaks outside the window`() {
        val progress = listOf(-1L, -16L, -2L, -15L, -14L, -1L, 1L).map { offset ->
            ReadingProgress(false, 0, today.plusDays(offset).atStartOfDay(zone).toEpochSecond(), -1)
        }
        val summary = summarizeReadingProgress(0, progress.asSequence(), 2, today, zone)

        assertEquals(2, summary.currentStreakDays)
        assertEquals(3, summary.longestStreakDays)
        assertEquals(
            listOf(0, 0, 0, 0, 1, 2, 0).mapIndexed { index, count ->
                DailyReadingActivity(today.minusDays(6L - index).toString(), count)
            },
            summary.dailyActivity,
        )
        assertEquals(2, summarizeReadingProgress(0, progress.asSequence(), 7, today.minusDays(1), zone).currentStreakDays)
        assertEquals(0, summarizeReadingProgress(0, progress.asSequence(), 7, today.plusDays(3), zone).currentStreakDays)
    }

    @Test
    fun `fills an empty window and caps its length`() {
        val summary = summarizeReadingProgress(0, emptySequence(), 500, today, zone)

        assertEquals(0, summary.currentStreakDays)
        assertEquals(0, summary.longestStreakDays)
        assertEquals(365, summary.dailyActivity.size)
        assertEquals(today.minusDays(364).toString(), summary.dailyActivity.first().date)
        assertEquals(today.toString(), summary.dailyActivity.last().date)
        assertTrue(summary.dailyActivity.all { it.chaptersRead == 0 })
    }

    @Test
    fun `query defaults to 30 days and uses only the authenticated user's progress`() {
        ConfigTypeRegistration.registerCustomTypes()
        if (ServerConfig::class.java !in GlobalConfigManager.loadedModules) {
            GlobalConfigManager.registerModule(ServerConfig.register { GlobalConfigManager.config })
        }
        val schema = runBlocking { GraphQLSchemaProvider.getSchema() }
        val argument = schema.queryType.getFieldDefinition("readingStatsSummary").arguments.single()
        assertEquals("days", argument.name)
        assertEquals(30, GraphQLArgument.getArgumentDefaultValue<Int>(argument))

        val database = Database.connect("jdbc:h2:mem:reading-stats", "org.h2.Driver")
        try {
            transaction(database) {
                exec("CREATE TABLE mangauser (id INT PRIMARY KEY, user_id INT, in_library BOOLEAN)")
                exec("CREATE TABLE chapter (id INT PRIMARY KEY, page_count INT)")
                exec(
                    """
                    CREATE TABLE chapteruser (
                        chapter INT REFERENCES chapter(id), user_id INT, "read" BOOLEAN, bookmark BOOLEAN,
                        last_page_read INT, last_read_at BIGINT, PRIMARY KEY (chapter, user_id)
                    )
                    """.trimIndent(),
                )
                exec("INSERT INTO mangauser VALUES (1, 1, TRUE), (2, 2, TRUE), (3, 1, FALSE)")
                exec("INSERT INTO chapter VALUES (1, 20), (2, 20), (3, 20)")
                exec(
                    """
                    INSERT INTO chapteruser (chapter, user_id, "read", bookmark, last_page_read, last_read_at) VALUES
                        (1, 1, TRUE, FALSE, 0, 0), (2, 1, FALSE, FALSE, 4, 0),
                        (3, 1, FALSE, TRUE, 0, 0), (3, 2, TRUE, FALSE, 0, 0)
                    """.trimIndent(),
                )

                val query =
                    """
                    {
                        readingStatsSummary {
                            totalLibraryMangas
                            totalChaptersRead
                            totalPagesReadEstimate
                            dailyActivity { date }
                        }
                    }
                    """.trimIndent()
                val result =
                    GraphQL.newGraphQL(schema).build().execute(
                        ExecutionInput.newExecutionInput()
                            .query(query)
                            .graphQLContext(mapOf(JavalinSetup.Attribute.TachideskUser to UserType.User(1, emptyList())))
                            .build(),
                    )
                assertTrue(result.errors.isEmpty(), result.errors.toString())
                val summary = assertNotNull(result.getData<Map<String, Map<String, Any>>>()).getValue("readingStatsSummary")
                assertEquals(1, summary["totalLibraryMangas"])
                assertEquals(1, summary["totalChaptersRead"])
                assertEquals(25, summary["totalPagesReadEstimate"])
                assertEquals(30, (summary["dailyActivity"] as List<*>).size)
            }
        } finally {
            TransactionManager.closeAndUnregister(database)
        }
    }
}
