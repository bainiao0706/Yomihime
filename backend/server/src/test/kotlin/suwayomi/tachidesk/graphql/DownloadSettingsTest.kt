package suwayomi.tachidesk.graphql

import suwayomi.tachidesk.server.serverConfig
import suwayomi.tachidesk.test.GraphQLTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class DownloadSettingsTest : GraphQLTest() {
    @Test
    fun downloadSettingsAcceptOnlyTheirConfiguredRanges() {
        val originalSources = serverConfig.maxSourcesInParallel.value
        val originalThreads = serverConfig.downloadThreads.value
        val mutation =
            """
            mutation(${'$'}input: SetSettingsInput!) {
                setSettings(input: ${'$'}input) { settings { maxSourcesInParallel downloadThreads } }
            }
            """.trimIndent()

        fun setSettings(sources: Int, threads: Int) =
            graphql(
                mutation,
                mapOf("input" to mapOf("settings" to mapOf("maxSourcesInParallel" to sources, "downloadThreads" to threads))),
            )

        try {
            for ((sources, threads) in listOf(1 to 1, 50 to 64)) {
                val result = setSettings(sources, threads)
                result.assertNoErrors()
                assertEquals(sources, (result.dataPath("setSettings", "settings", "maxSourcesInParallel") as Number).toInt())
                assertEquals(threads, (result.dataPath("setSettings", "settings", "downloadThreads") as Number).toInt())
            }

            for ((sources, threads) in listOf(0 to 64, 51 to 64, 50 to 0, 50 to 65)) {
                assertTrue(setSettings(sources, threads).errors.orEmpty().isNotEmpty(), "Accepted $sources sources and $threads threads")
            }

            val settings = graphql("query { settings { maxSourcesInParallel downloadThreads } }")
            settings.assertNoErrors()
            assertEquals(50, (settings.dataPath("settings", "maxSourcesInParallel") as Number).toInt())
            assertEquals(64, (settings.dataPath("settings", "downloadThreads") as Number).toInt())
        } finally {
            serverConfig.maxSourcesInParallel.value = originalSources
            serverConfig.downloadThreads.value = originalThreads
        }
    }
}
