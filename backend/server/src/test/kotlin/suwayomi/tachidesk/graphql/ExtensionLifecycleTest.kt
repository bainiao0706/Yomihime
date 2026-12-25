package suwayomi.tachidesk.graphql

import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.SourceFactory
import eu.kanade.tachiyomi.source.model.FilterList
import eu.kanade.tachiyomi.source.model.MangasPage
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.model.SMangaUpdate
import eu.kanade.tachiyomi.source.online.HttpSource
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.Request
import okhttp3.Response
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.insert
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.objectweb.asm.ClassWriter
import org.objectweb.asm.Opcodes
import org.objectweb.asm.Type
import suwayomi.tachidesk.manga.impl.extension.Extension
import suwayomi.tachidesk.manga.impl.util.PackageTools
import suwayomi.tachidesk.manga.impl.util.source.GetSource
import suwayomi.tachidesk.manga.model.table.ExtensionTable
import suwayomi.tachidesk.manga.model.table.SourceTable
import suwayomi.tachidesk.test.ApplicationTest
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.nio.file.Files
import java.nio.file.Path
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.io.path.absolutePathString
import kotlin.io.path.deleteIfExists
import kotlin.io.path.exists
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

open class TestHttpSourceBase(
    override val name: String,
    override val lang: String,
    override val baseUrl: String,
) : HttpSource() {
    override val supportsLatest: Boolean = false

    override fun popularMangaRequest(page: Int): Request = throw UnsupportedOperationException()

    override fun popularMangaParse(response: Response): MangasPage = throw UnsupportedOperationException()

    override fun latestUpdatesRequest(page: Int): Request = throw UnsupportedOperationException()

    override fun latestUpdatesParse(response: Response): MangasPage = throw UnsupportedOperationException()

    override fun searchMangaRequest(page: Int, query: String, filters: FilterList): Request =
        throw UnsupportedOperationException()

    override fun searchMangaParse(response: Response): MangasPage = throw UnsupportedOperationException()

    override fun mangaDetailsParse(response: Response): SManga = throw UnsupportedOperationException()

    override fun chapterListParse(response: Response): List<SChapter> = throw UnsupportedOperationException()

    override fun pageListParse(response: Response): List<Page> = throw UnsupportedOperationException()

    override fun imageUrlParse(response: Response): String = throw UnsupportedOperationException()
}

open class TestPlainSourceBase(
    override val id: Long,
    override val name: String,
    override val lang: String,
) : Source {
    override val supportsLatest: Boolean = false

    override suspend fun getPopularManga(page: Int): MangasPage = throw UnsupportedOperationException()

    override suspend fun getLatestUpdates(page: Int): MangasPage = throw UnsupportedOperationException()

    override suspend fun getSearchManga(page: Int, query: String, filters: FilterList): MangasPage =
        throw UnsupportedOperationException()

    override suspend fun getMangaUpdate(
        manga: SManga,
        chapters: List<SChapter>,
        fetchDetails: Boolean,
        fetchChapters: Boolean,
    ): SMangaUpdate = throw UnsupportedOperationException()

    override suspend fun getPageList(chapter: SChapter): List<Page> = throw UnsupportedOperationException()
}

open class TestFactoryBase(
    private val key: String,
) : SourceFactory {
    override fun createSources(): List<Source> = factoryRegistry[key]?.invoke() ?: emptyList()

    companion object {
        val factoryRegistry = java.util.concurrent.ConcurrentHashMap<String, () -> List<Source>>()
    }
}

private object SyntheticJarBuilder {
    fun buildHttpSourceJar(
        pkgName: String,
        classSimpleName: String,
        sourceName: String,
        lang: String = "en",
        baseUrl: String = "https://example.invalid",
        versionName: String = "1.5.1",
        versionCode: Int = 1,
    ): ByteArray {
        val fqName = "$pkgName.$classSimpleName"
        val classBytes = generateHttpSourceSubclass(fqName, sourceName, lang, baseUrl)
        return packJar(
            pkgName = pkgName,
            entryClass = ".$classSimpleName",
            versionName = versionName,
            versionCode = versionCode,
            classes = mapOf(fqName to classBytes),
        )
    }

    fun buildPlainSourceJar(
        pkgName: String,
        classSimpleName: String,
        sourceId: Long,
        sourceName: String,
        lang: String = "en",
        versionName: String = "1.5.1",
        versionCode: Int = 1,
    ): ByteArray {
        val fqName = "$pkgName.$classSimpleName"
        val classBytes = generatePlainSourceSubclass(fqName, sourceId, sourceName, lang)
        return packJar(
            pkgName = pkgName,
            entryClass = ".$classSimpleName",
            versionName = versionName,
            versionCode = versionCode,
            classes = mapOf(fqName to classBytes),
        )
    }

    fun buildFactoryJar(
        pkgName: String,
        entryClass: String,
        registryKey: String,
        versionName: String = "1.5.1",
        versionCode: Int = 1,
    ): ByteArray {
        val fqName = if (entryClass.startsWith(".")) pkgName + entryClass else entryClass
        val classBytes = generateFactorySubclass(fqName, registryKey)
        return packJar(
            pkgName = pkgName,
            entryClass = entryClass,
            versionName = versionName,
            versionCode = versionCode,
            classes = mapOf(fqName to classBytes),
        )
    }

    fun buildUnknownEntryJar(
        pkgName: String,
        classSimpleName: String,
        versionName: String = "1.5.1",
        versionCode: Int = 1,
    ): ByteArray {
        val fqName = "$pkgName.$classSimpleName"
        val classBytes = generatePlainObjectClass(fqName)
        return packJar(
            pkgName = pkgName,
            entryClass = ".$classSimpleName",
            versionName = versionName,
            versionCode = versionCode,
            classes = mapOf(fqName to classBytes),
        )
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

    private fun generateHttpSourceSubclass(
        fqName: String,
        sourceName: String,
        lang: String,
        baseUrl: String,
    ): ByteArray {
        val internalName = fqName.replace('.', '/')
        val superInternal = Type.getInternalName(TestHttpSourceBase::class.java)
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

    private fun generatePlainSourceSubclass(
        fqName: String,
        sourceId: Long,
        sourceName: String,
        lang: String,
    ): ByteArray {
        val internalName = fqName.replace('.', '/')
        val superInternal = Type.getInternalName(TestPlainSourceBase::class.java)
        val cw = ClassWriter(ClassWriter.COMPUTE_FRAMES or ClassWriter.COMPUTE_MAXS)
        cw.visit(Opcodes.V17, Opcodes.ACC_PUBLIC, internalName, null, superInternal, null)
        val mv = cw.visitMethod(Opcodes.ACC_PUBLIC, "<init>", "()V", null, null)
        mv.visitCode()
        mv.visitVarInsn(Opcodes.ALOAD, 0)
        mv.visitLdcInsn(sourceId)
        mv.visitLdcInsn(sourceName)
        mv.visitLdcInsn(lang)
        mv.visitMethodInsn(
            Opcodes.INVOKESPECIAL,
            superInternal,
            "<init>",
            "(JLjava/lang/String;Ljava/lang/String;)V",
            false,
        )
        mv.visitInsn(Opcodes.RETURN)
        mv.visitMaxs(0, 0)
        mv.visitEnd()
        cw.visitEnd()
        return cw.toByteArray()
    }

    private fun generateFactorySubclass(
        fqName: String,
        registryKey: String,
    ): ByteArray {
        val internalName = fqName.replace('.', '/')
        val superInternal = Type.getInternalName(TestFactoryBase::class.java)
        val cw = ClassWriter(ClassWriter.COMPUTE_FRAMES or ClassWriter.COMPUTE_MAXS)
        cw.visit(Opcodes.V17, Opcodes.ACC_PUBLIC, internalName, null, superInternal, null)
        val mv = cw.visitMethod(Opcodes.ACC_PUBLIC, "<init>", "()V", null, null)
        mv.visitCode()
        mv.visitVarInsn(Opcodes.ALOAD, 0)
        mv.visitLdcInsn(registryKey)
        mv.visitMethodInsn(
            Opcodes.INVOKESPECIAL,
            superInternal,
            "<init>",
            "(Ljava/lang/String;)V",
            false,
        )
        mv.visitInsn(Opcodes.RETURN)
        mv.visitMaxs(0, 0)
        mv.visitEnd()
        cw.visitEnd()
        return cw.toByteArray()
    }

    private fun generatePlainObjectClass(fqName: String): ByteArray {
        val internalName = fqName.replace('.', '/')
        val cw = ClassWriter(ClassWriter.COMPUTE_FRAMES or ClassWriter.COMPUTE_MAXS)
        cw.visit(Opcodes.V17, Opcodes.ACC_PUBLIC, internalName, null, "java/lang/Object", null)
        val mv = cw.visitMethod(Opcodes.ACC_PUBLIC, "<init>", "()V", null, null)
        mv.visitCode()
        mv.visitVarInsn(Opcodes.ALOAD, 0)
        mv.visitMethodInsn(Opcodes.INVOKESPECIAL, "java/lang/Object", "<init>", "()V", false)
        mv.visitInsn(Opcodes.RETURN)
        mv.visitMaxs(0, 0)
        mv.visitEnd()
        cw.visitEnd()
        return cw.toByteArray()
    }
}

class ExtensionLifecycleTest : ApplicationTest() {
    private val createdPackages = mutableListOf<String>()
    private val createdJars = mutableListOf<Path>()

    @AfterTest
    fun cleanup() = runBlocking {
        GetSource.beforeCachePublishHook = null
        TestFactoryBase.factoryRegistry.clear()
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

    // ==================== H-07 Tests ====================

    @Test
    fun h07_plainNonHttpSourceRejectedAtInstallAndRuntime() = runBlocking {
        val pkg = "test.h07.plain"
        val fileName = "h07-plain.jar"
        val sourceId = 907001L
        createdPackages += pkg
        val jarBytes = SyntheticJarBuilder.buildPlainSourceJar(pkg, "PlainOnlySource", sourceId, "Plain Only")

        assertFailsWith<IllegalArgumentException> {
            Extension.installExternalExtension(ByteArrayInputStream(jarBytes), fileName)
        }

        // DB and cache and JAR must remain clean
        assertNull(GetSource.getSourceOrNull(sourceId))
        transaction {
            assertTrue(ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkg }.empty())
            assertTrue(SourceTable.selectAll().where { SourceTable.id eq sourceId }.empty())
        }
        val expectedJar = Extension.getJarPath("h07-plain.apk")
        assertFalse(expectedJar.exists(), "Failed install must not leave JAR behind")

        // Also test runtime GetSource rejection if a legacy DB row exists
        Files.write(expectedJar, jarBytes)
        createdJars.add(expectedJar)
        transaction {
            val extId =
                ExtensionTable.insert {
                    it[pkgName] = pkg
                    it[name] = "Plain Only"
                    it[apkName] = "h07-plain.apk"
                    it[versionName] = "1.5.1"
                    it[versionCode] = 1
                    it[extensionLib] = "1.5"
                    it[lang] = "en"
                    it[contentWarning] = 0
                    it[isInstalled] = true
                    it[classFQName] = "$pkg.PlainOnlySource"
                }[ExtensionTable.id].value
            SourceTable.insert {
                it[id] = sourceId
                it[name] = "Plain Only"
                it[lang] = "en"
                it[extension] = extId
                it[contentWarning] = 0
            }
        }
        assertNull(GetSource.getSourceOrNull(sourceId))
    }

    @Test
    fun h07_pureHttpSourceFactoryAccepted() = runBlocking {
        val pkg = "test.h07.purefactory"
        val fileName = "h07-pure-factory.jar"
        val key = "h07.pure"
        createdPackages += pkg

        val s1 = TestHttpSourceBase("H07 Pure One", "en", "https://one.invalid")
        val s2 = TestHttpSourceBase("H07 Pure Two", "en", "https://two.invalid")
        TestFactoryBase.factoryRegistry[key] = { listOf(s1, s2) }

        val jarBytes = SyntheticJarBuilder.buildFactoryJar(pkg, ".PureFactory", key)
        assertEquals(pkg, Extension.installExternalExtension(ByteArrayInputStream(jarBytes), fileName))

        val loaded1 = assertIs<HttpSource>(GetSource.getSourceOrNull(s1.id))
        val loaded2 = assertIs<HttpSource>(GetSource.getSourceOrNull(s2.id))
        assertEquals("H07 Pure One", loaded1.name)
        assertEquals("H07 Pure Two", loaded2.name)
    }

    @Test
    fun h07_mixedFactoryRejectedAtInstallAndRuntimeWithoutPartialCache() = runBlocking {
        val pkg = "test.h07.mixedfactory"
        val fileName = "h07-mixed-factory.jar"
        val key = "h07.mixed"
        createdPackages += pkg

        val validHttp = TestHttpSourceBase("H07 Mixed Valid", "en", "https://valid.invalid")
        val invalidPlain = TestPlainSourceBase(907002L, "H07 Mixed Plain", "en")
        TestFactoryBase.factoryRegistry[key] = { listOf(validHttp, invalidPlain) }

        val jarBytes = SyntheticJarBuilder.buildFactoryJar(pkg, ".MixedFactory", key)
        assertFailsWith<IllegalArgumentException> {
            Extension.installExternalExtension(ByteArrayInputStream(jarBytes), fileName)
        }

        // Neither validHttp nor invalidPlain should be in DB or cache
        assertNull(GetSource.getSourceOrNull(validHttp.id))
        assertNull(GetSource.getSourceOrNull(invalidPlain.id))
        transaction {
            assertTrue(ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkg }.empty())
            assertTrue(SourceTable.selectAll().where { SourceTable.id eq validHttp.id }.empty())
            assertTrue(SourceTable.selectAll().where { SourceTable.id eq invalidPlain.id }.empty())
        }

        // Simulate legacy DB rows pointing to mixed factory and verify runtime GetSource does NOT partially cache validHttp
        val jarPath = Extension.getJarPath("h07-mixed-factory.apk")
        Files.write(jarPath, jarBytes)
        createdJars.add(jarPath)
        transaction {
            val extId =
                ExtensionTable.insert {
                    it[pkgName] = pkg
                    it[name] = "Mixed Factory"
                    it[apkName] = "h07-mixed-factory.apk"
                    it[versionName] = "1.5.1"
                    it[versionCode] = 1
                    it[extensionLib] = "1.5"
                    it[lang] = "en"
                    it[contentWarning] = 0
                    it[isInstalled] = true
                    it[classFQName] = "$pkg.MixedFactory"
                }[ExtensionTable.id].value
            SourceTable.insert {
                it[id] = validHttp.id
                it[name] = validHttp.name
                it[lang] = validHttp.lang
                it[extension] = extId
                it[contentWarning] = 0
            }
            SourceTable.insert {
                it[id] = invalidPlain.id
                it[name] = invalidPlain.name
                it[lang] = invalidPlain.lang
                it[extension] = extId
                it[contentWarning] = 0
            }
        }
        assertNull(GetSource.getSourceOrNull(validHttp.id))
        // Verify validHttp was NOT partially cached before invalidPlain failed
        transaction { SourceTable.deleteWhere { SourceTable.id eq validHttp.id } }
        assertNull(GetSource.getSourceOrNull(validHttp.id))
    }

    @Test
    fun h07_zeroSourceKeiyoushiRuntimeStillAccepted() = runBlocking {
        val pkg = "keiyoushi.runtime"
        val entryClass = "keiyoushi.runtime.host.RuntimeFactory"
        val fileName = "keiyoushi-runtime.jar"
        val key = "h07.runtime.empty"
        createdPackages += pkg

        TestFactoryBase.factoryRegistry[key] = { emptyList() }
        val jarBytes = SyntheticJarBuilder.buildFactoryJar(pkg, entryClass, key)
        assertEquals(pkg, Extension.installExternalExtension(ByteArrayInputStream(jarBytes), fileName))

        transaction {
            val row = ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkg }.firstOrNull()
            assertNotNull(row)
            assertTrue(row[ExtensionTable.isInstalled])
        }
    }

    @Test
    fun h07_unknownEntryPointRejectedCleanly() = runBlocking {
        val pkg = "test.h07.unknown"
        val fileName = "h07-unknown.jar"
        createdPackages += pkg

        val jarBytes = SyntheticJarBuilder.buildUnknownEntryJar(pkg, "NotASource")
        assertFailsWith<IllegalArgumentException> {
            Extension.installExternalExtension(ByteArrayInputStream(jarBytes), fileName)
        }
        transaction {
            assertTrue(ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkg }.empty())
        }
    }

    // ==================== H-08 Tests ====================

    @Test
    fun h08_uninstallInterleavedWithLazyLoadDoesNotResurrectStaleSource() = runBlocking {
        val pkg = "test.h08.uninstall"
        val fileName = "h08-uninstall-v1.jar"
        createdPackages += pkg

        val jarBytes =
            SyntheticJarBuilder.buildHttpSourceJar(
                pkgName = pkg,
                classSimpleName = "H08Source",
                sourceName = "H08 Uninstall Source",
                baseUrl = "https://v1.invalid",
            )
        assertEquals(pkg, Extension.installExternalExtension(ByteArrayInputStream(jarBytes), fileName))

        val sourceId =
            transaction {
                val extId = ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkg }.first()[ExtensionTable.id].value
                SourceTable.selectAll().where { SourceTable.extension eq extId }.first()[SourceTable.id].value
            }
        val jarPath = Extension.getJarPath("h08-uninstall-v1.apk")
        assertTrue(jarPath.exists())

        val pausedBeforePublish = CompletableDeferred<Unit>()
        val allowResume = CompletableDeferred<Unit>()
        GetSource.beforeCachePublishHook = { id, _ ->
            if (id == sourceId) {
                pausedBeforePublish.complete(Unit)
                allowResume.await()
            }
        }

        val lazyLoad = async(Dispatchers.Default) { GetSource.getSourceOrNull(sourceId) }
        withTimeout(5_000) { pausedBeforePublish.await() }

        // While lazyLoad is paused after createSources() and before cache publish, uninstall runs
        Extension.uninstallExtension(pkg)

        // Old JAR loader must be removed and JAR deleted
        assertNull(PackageTools.jarLoaderMap[jarPath.absolutePathString()])
        assertFalse(jarPath.exists(), "Uninstalled JAR must be deleted cleanly on Windows")

        // Resume paused old load
        allowResume.complete(Unit)
        val oldResult = withTimeout(5_000) { lazyLoad.await() }

        assertNull(oldResult, "Stale load resumed after uninstall must not return or publish old instance")
        GetSource.beforeCachePublishHook = null
        assertNull(GetSource.getSourceOrNull(sourceId), "Old source must not resurrect in sourceCache after uninstall")
    }

    @Test
    fun h08_updateInterleavedWithLazyLoadDoesNotResurrectV1AndLoadsOnlyV2() = runBlocking {
        val pkg = "test.h08.update"
        val fileNameV1 = "h08-update-v1.jar"
        val fileNameV2 = "h08-update-v2.jar"
        createdPackages += pkg

        val jarBytesV1 =
            SyntheticJarBuilder.buildHttpSourceJar(
                pkgName = pkg,
                classSimpleName = "H08UpdateSource",
                sourceName = "H08 Update Source",
                baseUrl = "https://v1.invalid",
                versionName = "1.5.1",
                versionCode = 1,
            )
        val jarBytesV2 =
            SyntheticJarBuilder.buildHttpSourceJar(
                pkgName = pkg,
                classSimpleName = "H08UpdateSource",
                sourceName = "H08 Update Source",
                baseUrl = "https://v2.invalid",
                versionName = "1.5.2",
                versionCode = 2,
            )

        assertEquals(pkg, Extension.installExternalExtension(ByteArrayInputStream(jarBytesV1), fileNameV1))
        val sourceId =
            transaction {
                val extId = ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkg }.first()[ExtensionTable.id].value
                SourceTable.selectAll().where { SourceTable.extension eq extId }.first()[SourceTable.id].value
            }
        val jarPathV1 = Extension.getJarPath("h08-update-v1.apk")
        val jarPathV2 = Extension.getJarPath("h08-update-v2.apk")
        assertTrue(jarPathV1.exists())

        val pausedBeforePublish = CompletableDeferred<Unit>()
        val allowResume = CompletableDeferred<Unit>()
        GetSource.beforeCachePublishHook = { id, path ->
            if (id == sourceId && path == jarPathV1) {
                pausedBeforePublish.complete(Unit)
                allowResume.await()
            }
        }

        val staleLoad = async(Dispatchers.Default) { GetSource.getSourceOrNull(sourceId) }
        withTimeout(5_000) { pausedBeforePublish.await() }

        // While staleLoad (v1) is paused, update to v2
        assertEquals(pkg, Extension.installExternalExtension(ByteArrayInputStream(jarBytesV2), fileNameV2))

        // Old v1 JAR loader must be removed and v1 JAR deleted
        assertNull(PackageTools.jarLoaderMap[jarPathV1.absolutePathString()])
        assertFalse(jarPathV1.exists(), "Old v1 JAR must be deleted after update")
        assertTrue(jarPathV2.exists())

        // Resume paused v1 load
        allowResume.complete(Unit)
        val oldResult = withTimeout(5_000) { staleLoad.await() }
        assertNull(oldResult, "Stale v1 load resumed after update must not return or publish v1")

        // Subsequent getSourceOrNull must load ONLY v2
        GetSource.beforeCachePublishHook = null
        val loadedV2 = assertIs<HttpSource>(GetSource.getSourceOrNull(sourceId))
        assertEquals("https://v2.invalid", loadedV2.baseUrl)
    }

    @Test
    fun h08_concurrentGetSourceOrNullCompletesWithoutDeadlock() = runBlocking {
        val pkg = "test.h08.concurrent"
        val fileName = "h08-concurrent.jar"
        createdPackages += pkg

        val jarBytes =
            SyntheticJarBuilder.buildHttpSourceJar(
                pkgName = pkg,
                classSimpleName = "H08ConcurrentSource",
                sourceName = "H08 Concurrent Source",
                baseUrl = "https://concurrent.invalid",
            )
        assertEquals(pkg, Extension.installExternalExtension(ByteArrayInputStream(jarBytes), fileName))
        val sourceId =
            transaction {
                val extId = ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkg }.first()[ExtensionTable.id].value
                SourceTable.selectAll().where { SourceTable.extension eq extId }.first()[SourceTable.id].value
            }

        val results =
            withTimeout(10_000) {
                (1..8).map {
                    async(Dispatchers.Default) {
                        GetSource.getSourceOrNull(sourceId)
                    }
                }.awaitAll()
            }
        assertTrue(results.all { it is HttpSource && it.baseUrl == "https://concurrent.invalid" })
        // All concurrent callers should converge to a single cached instance
        val cached = assertIs<HttpSource>(GetSource.getSourceOrNull(sourceId))
        assertEquals("https://concurrent.invalid", cached.baseUrl)
    }
}
