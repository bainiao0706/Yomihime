package suwayomi.tachidesk.manga.impl.extension

import ch.qos.logback.classic.Logger
import ch.qos.logback.classic.spi.ILoggingEvent
import ch.qos.logback.core.read.ListAppender
import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import eu.kanade.tachiyomi.source.model.FilterList
import eu.kanade.tachiyomi.source.model.MangasPage
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.online.HttpSource
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Request
import okhttp3.Response
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.insert
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.suspendTransaction
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.objectweb.asm.ClassWriter
import org.objectweb.asm.Label
import org.objectweb.asm.Opcodes
import org.objectweb.asm.Type
import org.slf4j.LoggerFactory
import suwayomi.tachidesk.graphql.TestHttpSourceBase
import suwayomi.tachidesk.graphql.types.SourceType
import suwayomi.tachidesk.manga.impl.Source as SourceImpl
import suwayomi.tachidesk.manga.impl.util.PackageTools
import suwayomi.tachidesk.manga.impl.util.source.GetSource
import suwayomi.tachidesk.manga.impl.util.source.StubSource
import suwayomi.tachidesk.manga.model.table.ExtensionTable
import suwayomi.tachidesk.manga.model.table.SourceTable
import suwayomi.tachidesk.test.ApplicationTest
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.net.InetSocketAddress
import java.nio.file.Files
import java.nio.file.Path
import java.util.Base64
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.io.path.absolutePathString
import kotlin.io.path.deleteIfExists
import kotlin.io.path.readBytes
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

open class LocalTestHttpSourceBase(
    name: String,
    lang: String,
    baseUrl: String,
) : TestHttpSourceBase(name, lang, baseUrl) {
    override fun searchMangaRequest(page: Int, query: String, filters: FilterList): Request =
        Request.Builder()
            .url("$baseUrl/search?q=$query&page=$page")
            .build()

    override fun searchMangaParse(response: Response): MangasPage {
        val body = response.body.string().trim()
        val mangas =
            body.lines()
                .filter { it.isNotBlank() }
                .map { line ->
                    val parts = line.split('|', limit = 3)
                    SManga.create().apply {
                        url = parts[0]
                        title = parts[1]
                        thumbnail_url = parts.getOrNull(2)
                    }
                }
        return MangasPage(mangas, false)
    }

    override fun imageRequest(page: Page): Request =
        Request.Builder()
            .url(requireNotNull(page.imageUrl) { "Page imageUrl must not be null" })
            .build()
}

open class RuntimeAwareHttpSourceBase(
    name: String,
    lang: String,
    baseUrl: String,
) : TestHttpSourceBase(name, lang, baseUrl) {
    private fun runtimeVersion(): String {
        val registry = System.getProperties()["keiyoushi.runtime.v1"] as? Map<*, *>
        val entries = registry?.get("entries") as? Map<*, *>
        require(entries?.containsKey("mod") == true) { "keiyoushi.runtime.v1 entries['mod'] is missing" }
        val version = registry["version"] as? String
        return requireNotNull(version) { "keiyoushi.runtime.v1 registry is not initialized" }
    }

    override fun searchMangaRequest(page: Int, query: String, filters: FilterList): Request {
        val version = runtimeVersion()
        return Request.Builder()
            .url("$baseUrl/search?q=$query&page=$page&rt=$version")
            .header("X-Runtime-Version", version)
            .build()
    }

    override fun searchMangaParse(response: Response): MangasPage {
        val body = response.body.string().trim()
        val mangas =
            body.lines()
                .filter { it.isNotBlank() }
                .map { line ->
                    val parts = line.split('|', limit = 3)
                    SManga.create().apply {
                        url = parts[0]
                        title = parts[1]
                        thumbnail_url = parts.getOrNull(2)
                    }
                }
        return MangasPage(mangas, false)
    }

    override fun imageRequest(page: Page): Request {
        val version = runtimeVersion()
        val rawUrl = requireNotNull(page.imageUrl) { "Page imageUrl must not be null" }
        val separator = if (rawUrl.contains('?')) '&' else '?'
        return Request.Builder()
            .url("$rawUrl${separator}rt=$version")
            .header("X-Runtime-Version", version)
            .build()
    }
}

private data class RecordedHttpRequest(
    val path: String,
    val query: String?,
    val runtimeHeader: String?,
)

private val TEST_PNG_BYTES: ByteArray =
    Base64.getDecoder().decode(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==",
    )

private object RegressionJarBuilder {
    private const val RUNTIME_PACKAGE = "keiyoushi.runtime"
    private const val RUNTIME_FACTORY = "keiyoushi.runtime.host.RuntimeFactory"
    private const val RUNTIME_REGISTRY = "keiyoushi.runtime.v1"

    fun buildRuntimeJar(
        versionName: String,
        versionCode: Int,
        registryVersion: String,
        alwaysFailMessage: String? = null,
        failIfPropertyTrue: String? = null,
    ): ByteArray {
        val classBytes =
            generateRuntimeFactory(
                registryVersion = registryVersion,
                alwaysFailMessage = alwaysFailMessage,
                failIfPropertyTrue = failIfPropertyTrue,
            )
        return packJar(
            pkgName = RUNTIME_PACKAGE,
            entryClass = RUNTIME_FACTORY,
            versionName = versionName,
            versionCode = versionCode,
            classes = mapOf(RUNTIME_FACTORY to classBytes),
        )
    }

    fun buildHttpSourceJar(
        pkgName: String,
        classSimpleName: String,
        sourceName: String,
        lang: String = "en",
        baseUrl: String = "https://example.invalid",
        versionName: String = "1.5.1",
        versionCode: Int = 1,
        superClass: Class<*> = TestHttpSourceBase::class.java,
    ): ByteArray {
        val fqName = "$pkgName.$classSimpleName"
        val classBytes = generateHttpSourceSubclass(fqName, sourceName, lang, baseUrl, superClass)
        return packJar(
            pkgName = pkgName,
            entryClass = ".$classSimpleName",
            versionName = versionName,
            versionCode = versionCode,
            classes = mapOf(fqName to classBytes),
        )
    }

    fun buildMissingClassHttpSourceJar(
        pkgName: String,
        classSimpleName: String,
        missingInternalName: String = "android/nonexistent/MissingAndroidApi",
    ): ByteArray {
        val fqName = "$pkgName.$classSimpleName"
        val internalName = fqName.replace('.', '/')
        val superInternal = Type.getInternalName(TestHttpSourceBase::class.java)
        val cw = ClassWriter(ClassWriter.COMPUTE_FRAMES or ClassWriter.COMPUTE_MAXS)
        cw.visit(Opcodes.V17, Opcodes.ACC_PUBLIC, internalName, null, superInternal, null)
        val mv = cw.visitMethod(Opcodes.ACC_PUBLIC, "<init>", "()V", null, null)
        mv.visitCode()
        mv.visitVarInsn(Opcodes.ALOAD, 0)
        mv.visitLdcInsn("Missing Class Source")
        mv.visitLdcInsn("en")
        mv.visitLdcInsn("https://missing.invalid")
        mv.visitMethodInsn(
            Opcodes.INVOKESPECIAL,
            superInternal,
            "<init>",
            "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)V",
            false,
        )
        mv.visitTypeInsn(Opcodes.NEW, missingInternalName)
        mv.visitInsn(Opcodes.DUP)
        mv.visitMethodInsn(Opcodes.INVOKESPECIAL, missingInternalName, "<init>", "()V", false)
        mv.visitInsn(Opcodes.POP)
        mv.visitInsn(Opcodes.RETURN)
        mv.visitMaxs(0, 0)
        mv.visitEnd()
        cw.visitEnd()
        return packJar(pkgName, ".$classSimpleName", "1.5.1", 1, mapOf(fqName to cw.toByteArray()))
    }

    fun buildNoSuchMethodOnSupportsLatestJar(
        pkgName: String,
        classSimpleName: String,
        errorMessage: String = "android.missing.Method()V",
    ): ByteArray {
        val fqName = "$pkgName.$classSimpleName"
        val internalName = fqName.replace('.', '/')
        val superInternal = Type.getInternalName(TestHttpSourceBase::class.java)
        val cw = ClassWriter(ClassWriter.COMPUTE_FRAMES or ClassWriter.COMPUTE_MAXS)
        cw.visit(Opcodes.V17, Opcodes.ACC_PUBLIC, internalName, null, superInternal, null)

        val init = cw.visitMethod(Opcodes.ACC_PUBLIC, "<init>", "()V", null, null)
        init.visitCode()
        init.visitVarInsn(Opcodes.ALOAD, 0)
        init.visitLdcInsn("NoSuchMethod Source")
        init.visitLdcInsn("en")
        init.visitLdcInsn("https://nosuchmethod.invalid")
        init.visitMethodInsn(
            Opcodes.INVOKESPECIAL,
            superInternal,
            "<init>",
            "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)V",
            false,
        )
        init.visitInsn(Opcodes.RETURN)
        init.visitMaxs(0, 0)
        init.visitEnd()

        val supportsLatest = cw.visitMethod(Opcodes.ACC_PUBLIC, "getSupportsLatest", "()Z", null, null)
        supportsLatest.visitCode()
        supportsLatest.visitTypeInsn(Opcodes.NEW, "java/lang/NoSuchMethodError")
        supportsLatest.visitInsn(Opcodes.DUP)
        supportsLatest.visitLdcInsn(errorMessage)
        supportsLatest.visitMethodInsn(
            Opcodes.INVOKESPECIAL,
            "java/lang/NoSuchMethodError",
            "<init>",
            "(Ljava/lang/String;)V",
            false,
        )
        supportsLatest.visitInsn(Opcodes.ATHROW)
        supportsLatest.visitMaxs(0, 0)
        supportsLatest.visitEnd()

        cw.visitEnd()
        return packJar(pkgName, ".$classSimpleName", "1.5.1", 1, mapOf(fqName to cw.toByteArray()))
    }

    private fun generateRuntimeFactory(
        registryVersion: String,
        alwaysFailMessage: String?,
        failIfPropertyTrue: String?,
    ): ByteArray {
        val internalName = RUNTIME_FACTORY.replace('.', '/')
        val cw = ClassWriter(ClassWriter.COMPUTE_FRAMES or ClassWriter.COMPUTE_MAXS)
        cw.visit(
            Opcodes.V17,
            Opcodes.ACC_PUBLIC,
            internalName,
            null,
            "java/lang/Object",
            arrayOf("eu/kanade/tachiyomi/source/SourceFactory"),
        )

        val init = cw.visitMethod(Opcodes.ACC_PUBLIC, "<init>", "()V", null, null)
        init.visitCode()
        init.visitVarInsn(Opcodes.ALOAD, 0)
        init.visitMethodInsn(Opcodes.INVOKESPECIAL, "java/lang/Object", "<init>", "()V", false)

        if (alwaysFailMessage != null) {
            init.visitTypeInsn(Opcodes.NEW, "java/lang/IllegalStateException")
            init.visitInsn(Opcodes.DUP)
            init.visitLdcInsn(alwaysFailMessage)
            init.visitMethodInsn(
                Opcodes.INVOKESPECIAL,
                "java/lang/IllegalStateException",
                "<init>",
                "(Ljava/lang/String;)V",
                false,
            )
            init.visitInsn(Opcodes.ATHROW)
        } else {
            if (failIfPropertyTrue != null) {
                val continueLabel = Label()
                init.visitLdcInsn("true")
                init.visitLdcInsn(failIfPropertyTrue)
                init.visitMethodInsn(
                    Opcodes.INVOKESTATIC,
                    "java/lang/System",
                    "getProperty",
                    "(Ljava/lang/String;)Ljava/lang/String;",
                    false,
                )
                init.visitMethodInsn(
                    Opcodes.INVOKEVIRTUAL,
                    "java/lang/String",
                    "equals",
                    "(Ljava/lang/Object;)Z",
                    false,
                )
                init.visitJumpInsn(Opcodes.IFEQ, continueLabel)
                init.visitTypeInsn(Opcodes.NEW, "java/lang/IllegalStateException")
                init.visitInsn(Opcodes.DUP)
                init.visitLdcInsn("reinit boom")
                init.visitMethodInsn(
                    Opcodes.INVOKESPECIAL,
                    "java/lang/IllegalStateException",
                    "<init>",
                    "(Ljava/lang/String;)V",
                    false,
                )
                init.visitInsn(Opcodes.ATHROW)
                init.visitLabel(continueLabel)
            }

            // entries = new HashMap(); entries.put("mod", this);
            init.visitTypeInsn(Opcodes.NEW, "java/util/HashMap")
            init.visitInsn(Opcodes.DUP)
            init.visitMethodInsn(Opcodes.INVOKESPECIAL, "java/util/HashMap", "<init>", "()V", false)
            init.visitVarInsn(Opcodes.ASTORE, 1)
            init.visitVarInsn(Opcodes.ALOAD, 1)
            init.visitLdcInsn("mod")
            init.visitVarInsn(Opcodes.ALOAD, 0)
            init.visitMethodInsn(
                Opcodes.INVOKEVIRTUAL,
                "java/util/HashMap",
                "put",
                "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;",
                false,
            )
            init.visitInsn(Opcodes.POP)

            // registry = new HashMap(); registry.put("version", registryVersion); registry.put("entries", entries);
            init.visitTypeInsn(Opcodes.NEW, "java/util/HashMap")
            init.visitInsn(Opcodes.DUP)
            init.visitMethodInsn(Opcodes.INVOKESPECIAL, "java/util/HashMap", "<init>", "()V", false)
            init.visitVarInsn(Opcodes.ASTORE, 2)
            init.visitVarInsn(Opcodes.ALOAD, 2)
            init.visitLdcInsn("version")
            init.visitLdcInsn(registryVersion)
            init.visitMethodInsn(
                Opcodes.INVOKEVIRTUAL,
                "java/util/HashMap",
                "put",
                "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;",
                false,
            )
            init.visitInsn(Opcodes.POP)
            init.visitVarInsn(Opcodes.ALOAD, 2)
            init.visitLdcInsn("entries")
            init.visitVarInsn(Opcodes.ALOAD, 1)
            init.visitMethodInsn(
                Opcodes.INVOKEVIRTUAL,
                "java/util/HashMap",
                "put",
                "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;",
                false,
            )
            init.visitInsn(Opcodes.POP)

            // System.getProperties().put("keiyoushi.runtime.v1", registry);
            init.visitMethodInsn(
                Opcodes.INVOKESTATIC,
                "java/lang/System",
                "getProperties",
                "()Ljava/util/Properties;",
                false,
            )
            init.visitLdcInsn(RUNTIME_REGISTRY)
            init.visitVarInsn(Opcodes.ALOAD, 2)
            init.visitMethodInsn(
                Opcodes.INVOKEVIRTUAL,
                "java/util/Properties",
                "put",
                "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;",
                false,
            )
            init.visitInsn(Opcodes.POP)
            init.visitInsn(Opcodes.RETURN)
        }
        init.visitMaxs(0, 0)
        init.visitEnd()

        val createSources = cw.visitMethod(Opcodes.ACC_PUBLIC, "createSources", "()Ljava/util/List;", null, null)
        createSources.visitCode()
        createSources.visitMethodInsn(
            Opcodes.INVOKESTATIC,
            "java/util/Collections",
            "emptyList",
            "()Ljava/util/List;",
            false,
        )
        createSources.visitInsn(Opcodes.ARETURN)
        createSources.visitMaxs(0, 0)
        createSources.visitEnd()

        cw.visitEnd()
        return cw.toByteArray()
    }

    private fun generateHttpSourceSubclass(
        fqName: String,
        sourceName: String,
        lang: String,
        baseUrl: String,
        superClass: Class<*> = TestHttpSourceBase::class.java,
    ): ByteArray {
        val internalName = fqName.replace('.', '/')
        val superInternal = Type.getInternalName(superClass)
        val cw = ClassWriter(ClassWriter.COMPUTE_FRAMES or ClassWriter.COMPUTE_MAXS)
        cw.visit(Opcodes.V17, Opcodes.ACC_PUBLIC, internalName, null, superInternal, null)
        val mv = cw.visitMethod(Opcodes.ACC_PUBLIC, "<init>", "()V", null, null)
        mv.visitCode()
        mv.visitVarInsn(Opcodes.ALOAD, 0)
        mv.visitLdcInsn(sourceName)
        mv.visitLdcInsn(lang)
        mv.visitLdcInsn(baseUrl)
        mv.visitMethodInsn(
            Opcodes.INVOKESPECIAL,
            superInternal,
            "<init>",
            "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)V",
            false,
        )
        mv.visitInsn(Opcodes.RETURN)
        mv.visitMaxs(0, 0)
        mv.visitEnd()
        cw.visitEnd()
        return cw.toByteArray()
    }

    private fun packJar(
        pkgName: String,
        entryClass: String,
        versionName: String,
        versionCode: Int,
        classes: Map<String, ByteArray>,
    ): ByteArray {
        val manifest =
            """
            <?xml version="1.0" encoding="utf-8"?>
            <manifest xmlns:android="http://schemas.android.com/apk/res/android"
                package="$pkgName"
                android:versionCode="$versionCode"
                android:versionName="$versionName">
                <uses-feature android:name="${PackageTools.EXTENSION_FEATURE}" />
                <application android:label="Tachiyomi: Test $pkgName">
                    <meta-data android:name="${PackageTools.METADATA_SOURCE_CLASS}" android:value="$entryClass" />
                    <meta-data android:name="${PackageTools.METADATA_EXTENSION_LIB}" android:value="1.5" />
                    <meta-data android:name="${PackageTools.METADATA_NSFW}" android:value="0" />
                </application>
            </manifest>
            """.trimIndent()
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).use { zip ->
            zip.putNextEntry(ZipEntry("AndroidManifest.xml"))
            zip.write(manifest.encodeToByteArray())
            zip.closeEntry()
            classes.forEach { (fqName, bytes) ->
                zip.putNextEntry(ZipEntry(fqName.replace('.', '/') + ".class"))
                zip.write(bytes)
                zip.closeEntry()
            }
        }
        return out.toByteArray()
    }
}

class JarLockAndRuntimeRollbackTest : ApplicationTest() {
    private val createdPackages = mutableListOf<String>()
    private val createdJars = mutableListOf<Path>()

    @AfterTest
    fun cleanup() = runBlocking {
        GetSource.beforeCachePublishHook = null
        System.clearProperty("test.m08.failReinit")
        System.getProperties().remove("keiyoushi.runtime.v1")
        createdPackages.forEach { pkg ->
            runCatching { Extension.uninstallExtension(pkg) }
            transaction {
                val extId = ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkg }.firstOrNull()?.get(ExtensionTable.id)?.value
                if (extId != null) {
                    val srcIds = SourceTable.selectAll().where { SourceTable.extension eq extId }.map { it[SourceTable.id].value }
                    srcIds.forEach(GetSource::unregisterSource)
                    SourceTable.deleteWhere { SourceTable.extension eq extId }
                }
                ExtensionTable.deleteWhere { ExtensionTable.pkgName eq pkg }
            }
        }
        createdPackages.clear()
        createdJars.forEach { jar ->
            PackageTools.jarLoaderMap.remove(jar.absolutePathString())?.close()
            runCatching { jar.deleteIfExists() }
        }
        createdJars.clear()
    }

    // ==================== M-10 Tests ====================

    @Test
    fun m10_cancelWaitingForSecondJarLockReleasesFirstAndPreservesSecond_forwardOrder() = runBlocking {
        assertCancelReleasesFirstLock(reversedInput = false)
    }

    @Test
    fun m10_cancelWaitingForSecondJarLockReleasesFirstAndPreservesSecond_reversedOrder() = runBlocking {
        assertCancelReleasesFirstLock(reversedInput = true)
    }

    private suspend fun assertCancelReleasesFirstLock(reversedInput: Boolean) = runBlocking {
        val jarA = Extension.getJarPath("m10-lock-a-${System.nanoTime()}.jar")
        val jarB = Extension.getJarPath("m10-lock-b-${System.nanoTime()}.jar")
        val (firstKeyJar, secondKeyJar) =
            if (jarA.absolutePathString() <= jarB.absolutePathString()) jarA to jarB else jarB to jarA
        val inputOrder = if (reversedInput) listOf(secondKeyJar, firstKeyJar) else listOf(firstKeyJar, secondKeyJar)

        val releaseA = CompletableDeferred<Unit>()
        val jobA =
            launch(start = CoroutineStart.UNDISPATCHED) {
                PackageTools.blockJarUsageWhile(listOf(secondKeyJar)) {
                    releaseA.await()
                }
            }

        val jobBEnteredBlock = AtomicBoolean(false)
        val jobB =
            launch(start = CoroutineStart.UNDISPATCHED) {
                PackageTools.blockJarUsageWhile(inputOrder) {
                    jobBEnteredBlock.set(true)
                }
            }

        assertTrue(!jobBEnteredBlock.get(), "Coroutine B must stay blocked waiting on 2nd JAR lock")
        assertTrue(jobB.isActive, "Coroutine B must be suspended waiting on 2nd JAR lock")

        withTimeout(2_000) { jobB.cancelAndJoin() }
        assertTrue(!jobBEnteredBlock.get(), "Cancelled coroutine B must never enter block")

        // Coroutine C must be able to acquire the 1st lock promptly
        val acquiredFirst =
            withTimeout(2_000) {
                PackageTools.blockJarUsageWhile(listOf(firstKeyJar)) { true }
            }
        assertTrue(acquiredFirst, "1st JAR lock must be released when coroutine B is cancelled")

        // Coroutine D must NOT be able to acquire the 2nd lock while coroutine A still holds it
        val acquiredSecondWhileHeld =
            withTimeoutOrNull(250) {
                PackageTools.blockJarUsageWhile(listOf(secondKeyJar)) { true }
            }
        assertNull(acquiredSecondWhileHeld, "2nd JAR lock must remain exclusively held by coroutine A")

        releaseA.complete(Unit)
        withTimeout(2_000) { jobA.join() }

        val acquiredSecondAfterRelease =
            withTimeout(2_000) {
                PackageTools.blockJarUsageWhile(listOf(secondKeyJar)) { true }
            }
        assertTrue(acquiredSecondAfterRelease, "2nd JAR lock must be acquirable once coroutine A finishes")
    }

    // ==================== M-08 Tests ====================

    private suspend fun withIsolatedHttpServer(
        block: suspend (baseUrl: String, recorded: MutableList<RecordedHttpRequest>) -> Unit,
    ) {
        val recorded = CopyOnWriteArrayList<RecordedHttpRequest>()
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        val baseUrl = "http://127.0.0.1:${server.address.port}"

        fun record(exchange: HttpExchange): String? {
            val rtHeader = exchange.requestHeaders.getFirst("X-Runtime-Version")
            recorded.add(
                RecordedHttpRequest(
                    path = exchange.requestURI.path,
                    query = exchange.requestURI.rawQuery,
                    runtimeHeader = rtHeader,
                ),
            )
            return rtHeader
        }

        server.createContext("/search") { exchange ->
            val rt = record(exchange) ?: "none"
            val body = "/manga/1|Manga-$rt|$baseUrl/image\n".encodeToByteArray()
            exchange.responseHeaders.add("Content-Type", "text/plain; charset=utf-8")
            exchange.responseHeaders.add("X-Echo-Runtime", rt)
            exchange.sendResponseHeaders(200, body.size.toLong())
            exchange.responseBody.use { it.write(body) }
        }
        server.createContext("/image") { exchange ->
            val rt = record(exchange) ?: "none"
            exchange.responseHeaders.add("Content-Type", "image/png")
            exchange.responseHeaders.add("X-Echo-Runtime", rt)
            exchange.sendResponseHeaders(200, TEST_PNG_BYTES.size.toLong())
            exchange.responseBody.use { it.write(TEST_PNG_BYTES) }
        }
        server.start()
        try {
            block(baseUrl, recorded)
        } finally {
            server.stop(0)
        }
    }

    private suspend fun assertSearchAndImage(
        source: HttpSource,
        baseUrl: String,
        recorded: MutableList<RecordedHttpRequest>,
        expectedRuntime: String?,
        expectedTitle: String,
    ) {
        recorded.clear()
        val searchResult = source.getSearchManga(1, "probe", FilterList())
        assertEquals(1, searchResult.mangas.size)
        assertEquals(expectedTitle, searchResult.mangas.first().title)

        val imageUrl = assertNotNull(searchResult.mangas.first().thumbnail_url)
        source.getImage(Page(0, "", imageUrl)).use { response ->
            assertEquals(200, response.code)
            if (expectedRuntime != null) {
                assertEquals(expectedRuntime, response.header("X-Echo-Runtime"))
            }
            assertContentEquals(TEST_PNG_BYTES, response.body.bytes())
        }

        val searchReq = assertNotNull(recorded.find { it.path == "/search" }, "Expected /search request on local server")
        val imageReq = assertNotNull(recorded.find { it.path == "/image" }, "Expected /image request on local server")
        assertTrue(searchReq.query?.contains("q=probe") == true, "Expected query param q=probe, got ${searchReq.query}")
        if (expectedRuntime != null) {
            assertTrue(
                searchReq.query.contains("rt=$expectedRuntime"),
                "Expected query param rt=$expectedRuntime on /search, got ${searchReq.query}",
            )
            assertEquals(expectedRuntime, searchReq.runtimeHeader, "Expected X-Runtime-Version=$expectedRuntime on /search")
            assertTrue(
                imageReq.query?.contains("rt=$expectedRuntime") == true,
                "Expected query param rt=$expectedRuntime on /image, got ${imageReq.query}",
            )
            assertEquals(expectedRuntime, imageReq.runtimeHeader, "Expected X-Runtime-Version=$expectedRuntime on /image")
        }
    }

    @Test
    fun m08_sameNameRuntimeUpdateRollbackRestoresFileAndRegistryInMemory() = runBlocking {
        withIsolatedHttpServer { baseUrl, recorded ->
            val pkg = "keiyoushi.runtime"
            val fileName = "keiyoushi-runtime-m08.jar"
            val depPkg = "test.m08.dependent"
            val depFileName = "m08-dependent.jar"
            createdPackages += listOf(pkg, depPkg)

            val v1Bytes = RegressionJarBuilder.buildRuntimeJar("1.5.1", 1, registryVersion = "v1")
            val v2Bytes = RegressionJarBuilder.buildRuntimeJar("1.5.2", 2, registryVersion = "v2", alwaysFailMessage = "v2 boom")

            assertEquals(pkg, Extension.installExternalExtension(ByteArrayInputStream(v1Bytes), fileName))
            val jarPath = Extension.getJarPath(fileName)
            assertContentEquals(v1Bytes, jarPath.readBytes())
            val initialRegistry = assertIs<Map<*, *>>(System.getProperties()["keiyoushi.runtime.v1"])
            assertEquals("v1", initialRegistry["version"])

            val depBytes =
                RegressionJarBuilder.buildHttpSourceJar(
                    pkgName = depPkg,
                    classSimpleName = "DependentM08Source",
                    sourceName = "Dependent M08",
                    baseUrl = baseUrl,
                    superClass = RuntimeAwareHttpSourceBase::class.java,
                )
            assertEquals(depPkg, Extension.installExternalExtension(ByteArrayInputStream(depBytes), depFileName))
            val depSourceId =
                transaction {
                    val extId = ExtensionTable.selectAll().where { ExtensionTable.pkgName eq depPkg }.single()[ExtensionTable.id].value
                    SourceTable.selectAll().where { SourceTable.extension eq extId }.single()[SourceTable.id].value
                }

            val depBeforeUpdate = assertIs<HttpSource>(GetSource.getSourceOrNull(depSourceId))
            assertSearchAndImage(depBeforeUpdate, baseUrl, recorded, expectedRuntime = "v1", expectedTitle = "Manga-v1")

            val error =
                assertFailsWith<IllegalStateException> {
                    Extension.installExternalExtension(ByteArrayInputStream(v2Bytes), fileName)
                }
            assertTrue(error.message?.contains("v2 boom") == true)
            assertTrue(error.suppressed.isEmpty(), "Rollback re-initialization should succeed cleanly")

            // Both JAR file on disk AND keiyoushi.runtime.v1 registry in memory must be restored
            assertContentEquals(v1Bytes, jarPath.readBytes())
            val restoredRegistry = assertIs<Map<*, *>>(System.getProperties()["keiyoushi.runtime.v1"])
            assertEquals("v1", restoredRegistry["version"])
            val entries = assertIs<Map<*, *>>(restoredRegistry["entries"])
            val mod = assertNotNull(entries["mod"])
            val activeLoader = assertNotNull(PackageTools.jarLoaderMap[jarPath.absolutePathString()])
            assertTrue(mod.javaClass.classLoader === activeLoader, "Restored runtime entry must belong to active loader")

            transaction {
                val row = ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkg }.single()
                assertEquals(1L, row[ExtensionTable.versionCode])
                assertEquals("1.5.1", row[ExtensionTable.versionName])
            }

            // 1. WITHOUT restarting: dependent HttpSource performs real search + image read against restored v1 runtime
            assertSearchAndImage(depBeforeUpdate, baseUrl, recorded, expectedRuntime = "v1", expectedTitle = "Manga-v1")

            // 2. Simulate server restart reload
            val loaderKeys = PackageTools.jarLoaderMap.keys.toList()
            loaderKeys.forEach { key -> PackageTools.jarLoaderMap.remove(key)?.close() }
            GetSource.unregisterAllSources()
            System.getProperties().remove("keiyoushi.runtime.v1")
            assertNull(System.getProperties()["keiyoushi.runtime.v1"], "Runtime registry must be cleared before simulated restart")

            Extension.loadInstalledRuntime()

            // Verify DB version, disk JAR, and in-memory registry are consistent after simulated restart
            assertContentEquals(v1Bytes, jarPath.readBytes())
            val reloadedRegistry = assertIs<Map<*, *>>(System.getProperties()["keiyoushi.runtime.v1"])
            assertEquals("v1", reloadedRegistry["version"])
            val reloadedEntries = assertIs<Map<*, *>>(reloadedRegistry["entries"])
            val reloadedMod = assertNotNull(reloadedEntries["mod"])
            val reloadedLoader = assertNotNull(PackageTools.jarLoaderMap[jarPath.absolutePathString()])
            assertTrue(reloadedMod.javaClass.classLoader === reloadedLoader, "Reloaded runtime entry must belong to reloaded loader")
            transaction {
                val row = ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkg }.single()
                assertEquals(1L, row[ExtensionTable.versionCode])
                assertEquals("1.5.1", row[ExtensionTable.versionName])
            }

            // Dependent HttpSource reloaded after restart must still search and read image bytes cleanly with v1 runtime
            val depAfterRestart = assertIs<HttpSource>(GetSource.getSourceOrNull(depSourceId))
            assertSearchAndImage(depAfterRestart, baseUrl, recorded, expectedRuntime = "v1", expectedTitle = "Manga-v1")
        }
    }

    @Test
    fun m08_sameNameRuntimeUpdateRollbackReinitFailureAttachesRestartNotice() = runBlocking {
        val pkg = "keiyoushi.runtime"
        val fileName = "keiyoushi-runtime-m08-failreinit.jar"
        val failProp = "test.m08.failReinit"
        createdPackages += pkg
        System.clearProperty(failProp)

        val v1Bytes =
            RegressionJarBuilder.buildRuntimeJar(
                versionName = "1.5.1",
                versionCode = 1,
                registryVersion = "v1",
                failIfPropertyTrue = failProp,
            )
        val v2Bytes =
            RegressionJarBuilder.buildRuntimeJar(
                versionName = "1.5.2",
                versionCode = 2,
                registryVersion = "v2",
                alwaysFailMessage = "v2 boom",
            )

        assertEquals(pkg, Extension.installExternalExtension(ByteArrayInputStream(v1Bytes), fileName))
        val jarPath = Extension.getJarPath(fileName)
        assertEquals("v1", assertIs<Map<*, *>>(System.getProperties()["keiyoushi.runtime.v1"])["version"])

        System.setProperty(failProp, "true")
        val error =
            assertFailsWith<IllegalStateException> {
                Extension.installExternalExtension(ByteArrayInputStream(v2Bytes), fileName)
            }
        assertTrue(error.message?.contains("v2 boom") == true, "Primary failure must be preserved")
        val restartNotice =
            error.suppressed.firstOrNull {
                it.message?.contains("restart", ignoreCase = true) == true
            }
        assertNotNull(restartNotice, "Suppressed exception must clearly indicate server restart is required")
        assertTrue(restartNotice.cause?.message?.contains("reinit boom") == true)
        assertContentEquals(v1Bytes, jarPath.readBytes(), "Backup JAR file must still be restored on disk")
    }

    // ==================== M-09 Tests ====================

    @Test
    fun m09_linkageErrorInExtensionDoesNotBreakHealthySources() = runBlocking {
        withIsolatedHttpServer { baseUrl, recorded ->
            val healthyPkg = "test.m09.healthy"
            val missingClassPkg = "test.m09.missingclass"
            val noSuchMethodPkg = "test.m09.nosuchmethod"
            val missingClassSourceId = 909001L
            val noSuchMethodSourceId = 909002L
            createdPackages += listOf(healthyPkg, missingClassPkg, noSuchMethodPkg)

            // Attach log capture appenders to verify diagnostic context
            val packageToolsLogger = LoggerFactory.getLogger(PackageTools::class.java.name) as Logger
            val getSourceLogger = LoggerFactory.getLogger(GetSource::class.java.name) as Logger
            val appender = ListAppender<ILoggingEvent>().apply { start() }
            packageToolsLogger.addAppender(appender)
            getSourceLogger.addAppender(appender)

            try {
                val healthyBytes =
                    RegressionJarBuilder.buildHttpSourceJar(
                        pkgName = healthyPkg,
                        classSimpleName = "HealthyM09Source",
                        sourceName = "Healthy M09",
                        baseUrl = baseUrl,
                        superClass = LocalTestHttpSourceBase::class.java,
                    )
                assertEquals(healthyPkg, Extension.installExternalExtension(ByteArrayInputStream(healthyBytes), "m09-healthy.jar"))
                val (healthySourceId, healthyRow) =
                    transaction {
                        val extId = ExtensionTable.selectAll().where { ExtensionTable.pkgName eq healthyPkg }.single()[ExtensionTable.id].value
                        val row = SourceTable.selectAll().where { SourceTable.extension eq extId }.single()
                        row[SourceTable.id].value to row
                    }

                val missingClassBytes = RegressionJarBuilder.buildMissingClassHttpSourceJar(missingClassPkg, "MissingClassSource")
                val missingClassJar = Extension.getJarPath("m09-missing-class.apk")
                Files.write(missingClassJar, missingClassBytes)
                createdJars.add(missingClassJar)

                val noSuchMethodBytes = RegressionJarBuilder.buildNoSuchMethodOnSupportsLatestJar(noSuchMethodPkg, "NoSuchMethodSource")
                val noSuchMethodJar = Extension.getJarPath("m09-nosuchmethod.apk")
                Files.write(noSuchMethodJar, noSuchMethodBytes)
                createdJars.add(noSuchMethodJar)

                val noSuchMethodRow =
                    transaction {
                        val missingExtId =
                            ExtensionTable.insert {
                                it[pkgName] = missingClassPkg
                                it[name] = "Missing Class Ext"
                                it[apkName] = "m09-missing-class.apk"
                                it[versionName] = "1.5.1"
                                it[versionCode] = 1
                                it[extensionLib] = "1.5"
                                it[lang] = "en"
                                it[contentWarning] = 0
                                it[isInstalled] = true
                                it[classFQName] = "$missingClassPkg.MissingClassSource"
                            }[ExtensionTable.id].value
                        SourceTable.insert {
                            it[id] = missingClassSourceId
                            it[name] = "Missing Class Source"
                            it[lang] = "en"
                            it[extension] = missingExtId
                            it[contentWarning] = 0
                        }

                        val nsmExtId =
                            ExtensionTable.insert {
                                it[pkgName] = noSuchMethodPkg
                                it[name] = "NoSuchMethod Ext"
                                it[apkName] = "m09-nosuchmethod.apk"
                                it[versionName] = "1.5.1"
                                it[versionCode] = 1
                                it[extensionLib] = "1.5"
                                it[lang] = "en"
                                it[contentWarning] = 0
                                it[isInstalled] = true
                                it[classFQName] = "$noSuchMethodPkg.NoSuchMethodSource"
                            }[ExtensionTable.id].value
                        SourceTable.insert {
                            it[id] = noSuchMethodSourceId
                            it[name] = "NoSuchMethod Source"
                            it[lang] = "en"
                            it[extension] = nsmExtId
                            it[contentWarning] = 0
                        }
                        SourceTable.selectAll().where { SourceTable.id eq noSuchMethodSourceId }.single()
                    }

                // Direct PackageTools call still throws LinkageError, with full diagnostic log
                assertFailsWith<NoClassDefFoundError> {
                    PackageTools.loadExtensionSourcesWithLoaderHeld(missingClassJar, "$missingClassPkg.MissingClassSource")
                }

                // GetSource isolates LinkageError and returns null / StubSource
                assertNull(GetSource.getSourceOrNull(missingClassSourceId))
                assertIs<StubSource>(GetSource.getSourceOrStub(missingClassSourceId))

                // 1. Batch source listing & GraphQL SourceType conversion skip broken sources and keep healthy source
                val sources = SourceImpl.getSourceList()
                assertTrue(sources.any { it.id == healthySourceId.toString() }, "Healthy source must remain listable")
                assertTrue(sources.none { it.id == missingClassSourceId.toString() })
                assertTrue(sources.none { it.id == noSuchMethodSourceId.toString() })
                val (healthySourceType, noSuchMethodSourceType) =
                    suspendTransaction {
                        SourceType(healthyRow) to SourceType(noSuchMethodRow)
                    }
                assertNotNull(healthySourceType, "GraphQL SourceType must include healthy source")
                assertNull(noSuchMethodSourceType, "GraphQL SourceType must isolate LinkageError on source properties")

                // 2. Healthy source searches against isolated local HTTP server & 3. reads real image bytes
                val healthy = assertIs<HttpSource>(GetSource.getSourceOrNull(healthySourceId))
                assertEquals(baseUrl, healthy.baseUrl)
                assertSearchAndImage(healthy, baseUrl, recorded, expectedRuntime = null, expectedTitle = "Manga-none")

                // Verify diagnostic logs include JAR name, class name, and linkage error type
                val messages = appender.list.map { it.formattedMessage }
                assertTrue(
                    messages.any {
                        it.contains("m09-missing-class.jar") &&
                            it.contains("$missingClassPkg.MissingClassSource") &&
                            it.contains("NoClassDefFoundError")
                    },
                    "Diagnostic log must include jar name, class name, and linkage error type; got: $messages",
                )
            } finally {
                packageToolsLogger.detachAppender(appender)
                getSourceLogger.detachAppender(appender)
                appender.stop()
            }
        }
    }

    @Test
    fun m09_getSourceOrNullPropagatesCancellationException() {
        runBlocking {
            val pkg = "test.m09.cancel"
            createdPackages += pkg
            val jarBytes =
                RegressionJarBuilder.buildHttpSourceJar(
                    pkgName = pkg,
                    classSimpleName = "CancelM09Source",
                    sourceName = "Cancel M09",
                    baseUrl = "https://cancel.invalid",
                )
            assertEquals(pkg, Extension.installExternalExtension(ByteArrayInputStream(jarBytes), "m09-cancel.jar"))
            val sourceId =
                transaction {
                    val extId = ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkg }.single()[ExtensionTable.id].value
                    SourceTable.selectAll().where { SourceTable.extension eq extId }.single()[SourceTable.id].value
                }

            GetSource.beforeCachePublishHook = { id, _ ->
                if (id == sourceId) {
                    throw CancellationException("simulated cancellation")
                }
            }
            assertFailsWith<CancellationException> {
                GetSource.getSourceOrNull(sourceId)
            }
        }
    }
}
