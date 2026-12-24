package suwayomi.tachidesk.graphql

import com.sun.net.httpserver.HttpServer
import suwayomi.tachidesk.test.GraphQLTest
import java.net.InetSocketAddress
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.test.Test
import kotlin.test.assertEquals

class ExtensionRefreshMutationTest : GraphQLTest() {
    @Test
    fun refreshReportsStoreFailuresAndKeepsLastKnownCatalog() {
        val unavailable = AtomicBoolean(false)
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        val baseUrl = "http://127.0.0.1:${server.address.port}"
        val metadataUrl = "$baseUrl/metadata/repo.json"
        val catalogUrl = "$baseUrl/catalog/repo.json"
        server.createContext("/") { exchange ->
            val path = exchange.requestURI.path
            val store = path.split('/')[1]
            val body =
                when (path) {
                    "/metadata/repo.json", "/catalog/repo.json" ->
                        if (store == "metadata" && unavailable.get()) {
                            null
                        } else {
                            """{"meta":{"name":"$store","website":"https://example.org","signingKeyFingerprint":"test"}}"""
                        }

                    "/metadata/index.min.json", "/catalog/index.min.json" ->
                        if (store == "catalog" && unavailable.get()) {
                            null
                        } else {
                            """[{"name":"Refresh test","pkg":"test.extension.refresh.$store","apk":"test.apk","lang":"en","version":"1.4.1","code":1,"nsfw":0}]"""
                        }

                    else -> null
                }
            exchange.use {
                if (body == null) {
                    it.sendResponseHeaders(404, -1)
                } else {
                    val bytes = body.encodeToByteArray()
                    it.sendResponseHeaders(200, bytes.size.toLong())
                    it.responseBody.write(bytes)
                }
            }
        }
        server.start()

        fun refresh() =
            graphql(
                "mutation { fetchExtensions(input: {}) { extensions { pkgName } storeErrors { indexUrl stage message } } }",
            ).also { it.assertNoErrors() }

        try {
            for (url in listOf("$baseUrl/metadata/index.min.json", catalogUrl)) {
                graphql(
                    "mutation { addExtensionStore(input: { indexUrl: \"$url\" }) { extensionStore { indexUrl } } }",
                ).assertNoErrors()
            }
            val initial = refresh()
            assertEquals(emptyList<Any>(), initial.dataPath("fetchExtensions", "storeErrors"))
            val initialCatalog = initial.dataPath("fetchExtensions", "extensions")
            val fixtureExtensions = (initialCatalog as List<*>).map { it.path("pkgName") }.filter { "$it".startsWith("test.extension.refresh.") }
            assertEquals(setOf("test.extension.refresh.metadata", "test.extension.refresh.catalog"), fixtureExtensions.toSet())

            unavailable.set(true)
            val failed = refresh()
            assertEquals(initialCatalog, failed.dataPath("fetchExtensions", "extensions"))
            assertEquals(
                setOf(
                    mapOf("indexUrl" to metadataUrl, "stage" to "METADATA", "message" to "HTTP error 404"),
                    mapOf("indexUrl" to catalogUrl, "stage" to "EXTENSION_LIST", "message" to "HTTP error 404"),
                ),
                (failed.dataPath("fetchExtensions", "storeErrors") as List<*>).toSet(),
            )

            unavailable.set(false)
            assertEquals(emptyList<Any>(), refresh().dataPath("fetchExtensions", "storeErrors"))
        } finally {
            for (url in listOf(metadataUrl, catalogUrl)) {
                graphql(
                    "mutation { removeExtensionStore(input: { indexUrl: \"$url\" }) { extensionStore { indexUrl } } }",
                )
            }
            server.stop(0)
        }
        val afterRemoval = refresh().dataPath("fetchExtensions", "extensions") as List<*>
        assertEquals(emptyList(), afterRemoval.map { it.path("pkgName") }.filter { "$it".startsWith("test.extension.refresh.") })
    }
}
