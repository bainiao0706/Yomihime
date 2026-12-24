package suwayomi.tachidesk.graphql

import io.javalin.Javalin
import io.javalin.apibuilder.ApiBuilder.get
import io.javalin.apibuilder.ApiBuilder.path
import io.javalin.apibuilder.ApiBuilder.post
import io.javalin.json.JavalinJackson3
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.MultipartBody
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.BeforeEach
import suwayomi.tachidesk.graphql.controller.GraphQLController
import suwayomi.tachidesk.manga.controller.ExtensionController
import suwayomi.tachidesk.manga.impl.extension.Extension
import suwayomi.tachidesk.manga.impl.extension.ExtensionJar
import suwayomi.tachidesk.server.ApplicationDirs
import suwayomi.tachidesk.server.JavalinSetup.Attribute
import suwayomi.tachidesk.server.JavalinSetup.defineExceptionHandlers
import suwayomi.tachidesk.server.user.UserPermission
import suwayomi.tachidesk.server.user.UserType
import suwayomi.tachidesk.test.GraphQLTest
import tools.jackson.module.kotlin.jacksonObjectMapper
import tools.jackson.module.kotlin.readValue
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicReference
import java.util.jar.JarFile
import kotlin.io.path.Path
import kotlin.io.path.div
import kotlin.io.path.exists
import kotlin.io.path.writeBytes
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking

class ExtensionJarQueryTest : GraphQLTest() {
    private val pkgName = "eu.kanade.tachiyomi.extension.en.jarquerytest"
    private val client = OkHttpClient()
    private val mapper = jacksonObjectMapper()
    private val currentUser = AtomicReference<UserType>(admin)
    private lateinit var app: Javalin

    @BeforeEach
    fun setUp() {
        currentUser.set(admin)
        app =
            Javalin
                .create { config ->
                    config.jsonMapper(JavalinJackson3())
                    config.routes.defineExceptionHandlers()
                    config.routes.before { ctx ->
                        ctx.attribute(Attribute.TachideskUser.name, currentUser.get())
                    }
                    config.routes.apiBuilder {
                        path("api") {
                            post("graphql", GraphQLController::execute)
                            path("v1/extension") {
                                get("jar/{fileName}", ExtensionController.jar)
                            }
                        }
                    }
                }.start("127.0.0.1", 0)
    }

    @AfterEach
    fun tearDown() {
        if (::app.isInitialized) {
            app.stop()
        }
        runBlocking {
            runCatching { Extension.uninstallExtension(pkgName) }
        }
    }

    @Test
    fun convertExportDownloadReinstallJarAndInstallExternalApkEndToEnd() {
        val apkBytes =
            SyntheticExtensionApk.buildApkBytes(
                pkgName = pkgName,
                extensionLabel = "Tachiyomi: Universal Jar Test",
                sourceName = "Universal Jar Source",
                nsfw = 1,
            )

        // 1. Permission checks on convertAndInstallApkAsJar (Visitor -> auth error, unprivileged User -> Forbidden)
        val unprivilegedId = createTestUser("jar-no-perm-user")
        val unprivileged = UserType.User(unprivilegedId, emptyList())
        currentUser.set(unprivileged)
        val forbiddenUpload =
            multipartGraphql(
                query =
                    """
                    mutation Convert(${'$'}file: Upload!) {
                        convertAndInstallApkAsJar(input: { extensionFile: ${'$'}file }) {
                            jarFileName
                        }
                    }
                    """.trimIndent(),
                fileName = "universal-test.apk",
                fileBytes = apkBytes,
            )
        assertTrue(
            (forbiddenUpload["errors"] as? List<*>).orEmpty().any { it.toString().contains("Forbidden") },
            "Expected Forbidden error for user without INSTALL_EXTERNAL_EXTENSIONS, got: $forbiddenUpload",
        )

        // 2. Multipart convertAndInstallApkAsJar using top-level $file: Upload!
        currentUser.set(admin)
        val convertBody =
            multipartGraphql(
                query =
                    """
                    mutation Convert(${'$'}file: Upload!) {
                        convertAndInstallApkAsJar(input: { extensionFile: ${'$'}file }) {
                            extension {
                                pkgName
                                name
                                isNsfw
                                contentWarning
                                source {
                                    nodes {
                                        id
                                        name
                                        lang
                                    }
                                }
                            }
                            jarFileName
                            jarPath
                            sha256
                            sourceCount
                            diagnostics
                        }
                    }
                    """.trimIndent(),
                fileName = "universal-test.apk",
                fileBytes = apkBytes,
            )
        assertEquals(null, convertBody["errors"], "Unexpected GraphQL errors: ${convertBody["errors"]}")
        val convertPayload = convertBody.path("data", "convertAndInstallApkAsJar") as Map<*, *>
        assertEquals("universal-test.jar", convertPayload["jarFileName"])
        assertEquals(1, convertPayload["sourceCount"])
        assertEquals(pkgName, convertPayload.path("extension", "pkgName"))
        assertEquals("Universal Jar Test", convertPayload.path("extension", "name"))
        assertEquals(true, convertPayload.path("extension", "isNsfw"))
        assertEquals("MIXED", convertPayload.path("extension", "contentWarning"))

        val sources = convertPayload.path("extension", "source", "nodes") as List<*>
        assertEquals(1, sources.size)
        assertEquals("Universal Jar Source", sources[0].path("name"))
        assertEquals("en", sources[0].path("lang"))

        val diagnostics = convertPayload["diagnostics"] as List<*>
        assertTrue(diagnostics.any { it.toString().contains("restored 1 inlined constructor calls") })

        val installedJarPath = Path(convertPayload["jarPath"] as String)
        val extensionsRoot = Path(Injekt.get<ApplicationDirs>().extensionsRoot).toAbsolutePath().normalize()
        assertEquals(extensionsRoot / "universal-test.jar", installedJarPath)
        assertTrue(installedJarPath.exists())
        val expectedSha256 = ExtensionJar.sha256(installedJarPath)
        assertEquals(expectedSha256, convertPayload["sha256"])

        // 3. exportExtensionJar mutation + REST GET /api/v1/extension/jar/{fileName}
        graphql(
            """
            mutation Export(${'$'}pkg: String!) {
                exportExtensionJar(input: { pkgName: ${'$'}pkg }) {
                    jarFileName
                }
            }
            """.trimIndent(),
            mapOf("pkg" to pkgName),
            user = unprivileged,
        ).assertHasError()

        val exportRes =
            graphql(
                """
                mutation Export(${'$'}pkg: String!) {
                    exportExtensionJar(input: { pkgName: ${'$'}pkg }) {
                        jarFileName
                        downloadUrl
                        sha256
                    }
                }
                """.trimIndent(),
                mapOf("pkg" to pkgName),
            )
        exportRes.assertNoErrors()
        assertEquals("universal-test.jar", exportRes.dataPath("exportExtensionJar", "jarFileName"))
        val downloadUrl = exportRes.dataPath("exportExtensionJar", "downloadUrl") as String
        assertEquals("/api/v1/extension/jar/universal-test.jar", downloadUrl)
        assertEquals(expectedSha256, exportRes.dataPath("exportExtensionJar", "sha256"))

        // Auth checks on REST download
        currentUser.set(UserType.Visitor)
        assertEquals(401, rawGet(downloadUrl).first)

        currentUser.set(unprivileged)
        assertEquals(403, rawGet(downloadUrl).first)

        currentUser.set(admin)
        val (status, exportedJarBytes, contentType) = rawGetWithType(downloadUrl)
        assertEquals(200, status)
        assertTrue(contentType.orEmpty().startsWith("application/java-archive"))
        val tempExported = Files.createTempFile("exported-ext-", ".jar")
        try {
            tempExported.writeBytes(exportedJarBytes)
            assertEquals(expectedSha256, ExtensionJar.sha256(tempExported))
            JarFile(tempExported.toFile()).use { jar ->
                assertNotNull(jar.getJarEntry("AndroidManifest.xml"))
                assertNotNull(jar.getJarEntry("assets/sample.txt"))
            }
        } finally {
            Files.deleteIfExists(tempExported)
        }

        // 4. Path traversal & missing-file rejection on REST GET /api/v1/extension/jar/{fileName}
        val secretOutside = extensionsRoot.parent.resolve("secret.jar")
        secretOutside.writeBytes("do-not-leak".encodeToByteArray())
        try {
            for (badPath in listOf(
                "/api/v1/extension/jar/..%2Fsecret.jar",
                "/api/v1/extension/jar/..%5Csecret.jar",
                "/api/v1/extension/jar/..%2Fserver.conf",
                "/api/v1/extension/jar/sub%5Cuniversal-test.jar",
                "/api/v1/extension/jar/universal-test.apk",
                "/api/v1/extension/jar/nonexistent.jar",
            )) {
                val (code, body) = rawGet(badPath)
                assertTrue(code in setOf(400, 404), "Expected 400 or 404 for $badPath but got $code")
                assertFalse(body.decodeToString().contains("do-not-leak"))
            }
        } finally {
            Files.deleteIfExists(secretOutside)
        }

        // 5. Uninstall, then re-install the exported standard .jar via installExternalExtension
        graphql(
            """
            mutation Uninstall(${'$'}pkg: String!) {
                updateExtension(input: { id: ${'$'}pkg, patch: { uninstall: true } }) {
                    extension { isInstalled }
                }
            }
            """.trimIndent(),
            mapOf("pkg" to pkgName),
        ).assertNoErrors()
        assertEquals(404, rawGet(downloadUrl).first)

        val jarInstallBody =
            multipartGraphql(
                query =
                    """
                    mutation InstallJar(${'$'}file: Upload!) {
                        installExternalExtension(input: { extensionFile: ${'$'}file }) {
                            extension {
                                pkgName
                                isInstalled
                                source {
                                    nodes {
                                        name
                                    }
                                }
                            }
                        }
                    }
                    """.trimIndent(),
                fileName = "reinstalled-universal.jar",
                fileBytes = exportedJarBytes,
            )
        assertEquals(null, jarInstallBody["errors"], "Expected exported JAR reinstall to succeed: ${jarInstallBody["errors"]}")
        assertEquals(true, jarInstallBody.path("data", "installExternalExtension", "extension", "isInstalled"))
        assertEquals(
            "Universal Jar Source",
            jarInstallBody.path("data", "installExternalExtension", "extension", "source", "nodes", "0", "name"),
        )

        // 6. Uninstall again, then install the R8-inlined .apk via standard installExternalExtension
        //    to prove ConstructorRepairReader runs automatically on installExternalExtension as well.
        runBlocking { Extension.uninstallExtension(pkgName) }
        val apkExternalBody =
            multipartGraphql(
                query =
                    """
                    mutation InstallApk(${'$'}file: Upload!) {
                        installExternalExtension(input: { extensionFile: ${'$'}file }) {
                            extension {
                                pkgName
                                isInstalled
                                source {
                                    nodes {
                                        name
                                    }
                                }
                            }
                        }
                    }
                    """.trimIndent(),
                fileName = "external-direct.apk",
                fileBytes = apkBytes,
            )
        assertEquals(null, apkExternalBody["errors"], "Expected APK installExternalExtension to succeed: ${apkExternalBody["errors"]}")
        assertEquals(true, apkExternalBody.path("data", "installExternalExtension", "extension", "isInstalled"))
        assertEquals(
            "Universal Jar Source",
            apkExternalBody.path("data", "installExternalExtension", "extension", "source", "nodes", "0", "name"),
        )
    }

    private fun multipartGraphql(
        query: String,
        fileName: String,
        fileBytes: ByteArray,
    ): Map<String, Any?> {
        val operations = mapper.writeValueAsString(mapOf("query" to query, "variables" to mapOf("file" to null)))
        val mapJson = mapper.writeValueAsString(mapOf("0" to listOf("variables.file")))
        val multipart =
            MultipartBody
                .Builder()
                .setType(MultipartBody.FORM)
                .addFormDataPart("operations", operations)
                .addFormDataPart("map", mapJson)
                .addFormDataPart("0", fileName, fileBytes.toRequestBody("application/octet-stream".toMediaType()))
                .build()
        val request =
            Request
                .Builder()
                .url("http://127.0.0.1:${app.port()}/api/graphql")
                .post(multipart)
                .build()
        return client.newCall(request).execute().use { response ->
            assertEquals(200, response.code, "Multipart GraphQL HTTP error: ${response.code}")
            mapper.readValue<Map<String, Any?>>(response.body.string())
        }
    }

    private fun rawGet(path: String): Pair<Int, ByteArray> {
        val (code, bytes, _) = rawGetWithType(path)
        return code to bytes
    }

    private fun rawGetWithType(path: String): Triple<Int, ByteArray, String?> =
        client
            .newCall(Request.Builder().url("http://127.0.0.1:${app.port()}$path").build())
            .execute()
            .use { Triple(it.code, it.body.bytes(), it.header("Content-Type")) }
}
