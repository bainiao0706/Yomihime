package suwayomi.tachidesk.manga.impl

import android.app.Application
import android.content.Context
import androidx.preference.EditTextPreference
import androidx.preference.Preference
import androidx.preference.PreferenceScreen
import androidx.preference.SwitchPreferenceCompat
import eu.kanade.tachiyomi.source.ConfigurableSource
import eu.kanade.tachiyomi.source.model.FilterList
import eu.kanade.tachiyomi.source.model.MangasPage
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.online.HttpSource
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import okhttp3.Request
import okhttp3.Response
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.insert
import org.jetbrains.exposed.v1.jdbc.insertAndGetId
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.BeforeEach
import org.objectweb.asm.ClassWriter
import org.objectweb.asm.Opcodes
import org.objectweb.asm.Type
import suwayomi.tachidesk.manga.impl.util.PackageTools
import suwayomi.tachidesk.manga.impl.util.source.GetSource
import suwayomi.tachidesk.manga.model.table.ExtensionTable
import suwayomi.tachidesk.manga.model.table.SourceTable
import suwayomi.tachidesk.server.ApplicationDirs
import suwayomi.tachidesk.test.GraphQLTest
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import java.io.ByteArrayOutputStream
import java.lang.ref.WeakReference
import java.net.URL
import java.net.URLClassLoader
import java.nio.file.Files
import java.nio.file.Path
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.jar.JarOutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.io.path.Path
import kotlin.io.path.absolutePathString
import kotlin.io.path.deleteIfExists
import kotlin.io.path.div
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue

class SourcePreferenceCacheTest : GraphQLTest() {
    private class ConfigurableTestSource(
        override val id: Long,
        override val name: String,
        private val setup: (PreferenceScreen) -> Unit,
    ) : HttpSource(),
        ConfigurableSource {
        override val lang: String = "en"
        override val baseUrl: String = "https://example.test"
        override val supportsLatest: Boolean = false

        override fun setupPreferenceScreen(screen: PreferenceScreen) = setup(screen)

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

    class VersionedConfigurableSource :
        HttpSource(),
        ConfigurableSource {
        override val name: String = "Versioned Pref Cache Source"
        override val lang: String = "en"
        override val baseUrl: String = "https://versioned.example.test"
        override val supportsLatest: Boolean = false

        override fun setupPreferenceScreen(screen: PreferenceScreen) {
            if (!useV2Order.get()) {
                // v1: [0: api_url (EditText), 1: use_proxy (Switch)]
                screen.addPreference(
                    EditTextPreference(screen.context).apply {
                        key = "api_url"
                        title = "API URL"
                        setDefaultValue("https://default.example")
                    },
                )
                screen.addPreference(
                    SwitchPreferenceCompat(screen.context).apply {
                        key = "use_proxy"
                        title = "Use Proxy"
                        setDefaultValue(false)
                    },
                )
            } else {
                // v2 swaps preference order: [0: use_proxy (Switch), 1: api_url (EditText), 2: disabled_info (EditText)]
                screen.addPreference(
                    SwitchPreferenceCompat(screen.context).apply {
                        key = "use_proxy"
                        title = "Use Proxy"
                        setDefaultValue(false)
                    },
                )
                screen.addPreference(
                    EditTextPreference(screen.context).apply {
                        key = "api_url"
                        title = "API URL"
                        setDefaultValue("https://default.example")
                    },
                )
                screen.addPreference(
                    EditTextPreference(screen.context).apply {
                        key = "disabled_info"
                        title = "Info"
                        isEnabled = false
                        setDefaultValue("readonly")
                    },
                )
            }
        }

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

        companion object {
            val useV2Order = AtomicBoolean(false)
        }
    }

    private val testSourceId = 9_100_000_001L
    private val secondSourceId = 9_100_000_002L
    private val versionedSourceId = VersionedConfigurableSource().id
    private val testJarFileName = "pref-cache-test.jar"
    private val testPkgName = "eu.kanade.tachiyomi.extension.en.prefcachetest"
    private var extensionId: Int? = null
    private var versionedJarPath: Path? = null
    private val tempFiles = mutableListOf<Path>()

    @BeforeEach
    fun setUp() {
        VersionedConfigurableSource.useV2Order.set(false)
        Source.clearAllSourcePreferences()
        GetSource.unregisterSource(testSourceId)
        GetSource.unregisterSource(secondSourceId)
        GetSource.unregisterSource(versionedSourceId)
        clearPrefs(testSourceId)
        clearPrefs(secondSourceId)
        clearPrefs(versionedSourceId)
    }

    @AfterEach
    fun tearDown() {
        VersionedConfigurableSource.useV2Order.set(false)
        Source.clearAllSourcePreferences()
        GetSource.unregisterSource(testSourceId)
        GetSource.unregisterSource(secondSourceId)
        GetSource.unregisterSource(versionedSourceId)
        versionedJarPath?.let { jar ->
            PackageTools.jarLoaderMap.remove(jar.absolutePathString())?.close()
            runCatching { jar.deleteIfExists() }
            versionedJarPath = null
        }
        extensionId?.let { extId ->
            transaction {
                SourceTable.deleteWhere { SourceTable.id eq versionedSourceId }
                ExtensionTable.deleteWhere { ExtensionTable.id eq extId }
            }
            extensionId = null
        }
        tempFiles.forEach { runCatching { it.deleteIfExists() } }
        tempFiles.clear()
        clearPrefs(testSourceId)
        clearPrefs(secondSourceId)
        clearPrefs(versionedSourceId)
    }

    private fun clearPrefs(sourceId: Long) {
        Injekt
            .get<Application>()
            .getSharedPreferences("source_$sourceId", Context.MODE_PRIVATE)
            .edit()
            .clear()
            .commit()
    }

    private fun insertVersionedDbSource() {
        val extensionsRoot = Path(Injekt.get<ApplicationDirs>().extensionsRoot)
        Files.createDirectories(extensionsRoot)
        val jarPath = extensionsRoot / testJarFileName
        JarOutputStream(Files.newOutputStream(jarPath)).close()
        versionedJarPath = jarPath

        extensionId =
            transaction {
                val extId =
                    ExtensionTable
                        .insertAndGetId {
                            it[ExtensionTable.apkName] = testJarFileName
                            it[ExtensionTable.name] = "Pref Cache Test Ext"
                            it[ExtensionTable.pkgName] = testPkgName
                            it[ExtensionTable.extensionLib] = "1.4"
                            it[ExtensionTable.versionName] = "1.4.1"
                            it[ExtensionTable.versionCode] = 1
                            it[ExtensionTable.lang] = "en"
                            it[ExtensionTable.contentWarning] = 0
                            it[ExtensionTable.isInstalled] = true
                            it[ExtensionTable.classFQName] = VersionedConfigurableSource::class.java.name
                        }.value
                SourceTable.insert {
                    it[SourceTable.id] = versionedSourceId
                    it[SourceTable.name] = "Versioned Pref Cache Source"
                    it[SourceTable.lang] = "en"
                    it[SourceTable.extension] = extId
                    it[SourceTable.contentWarning] = 0
                }
                extId
            }
    }

    private fun buildListenerClassBytes(internalName: String): ByteArray {
        val cw = ClassWriter(ClassWriter.COMPUTE_FRAMES or ClassWriter.COMPUTE_MAXS)
        val listenerIface = Type.getInternalName(Preference.OnPreferenceChangeListener::class.java)
        cw.visit(
            Opcodes.V1_8,
            Opcodes.ACC_PUBLIC or Opcodes.ACC_SUPER,
            internalName,
            null,
            "java/lang/Object",
            arrayOf(listenerIface),
        )
        val init = cw.visitMethod(Opcodes.ACC_PUBLIC, "<init>", "()V", null, null)
        init.visitCode()
        init.visitVarInsn(Opcodes.ALOAD, 0)
        init.visitMethodInsn(Opcodes.INVOKESPECIAL, "java/lang/Object", "<init>", "()V", false)
        init.visitInsn(Opcodes.RETURN)
        init.visitMaxs(0, 0)
        init.visitEnd()

        val onChange =
            cw.visitMethod(
                Opcodes.ACC_PUBLIC,
                "onPreferenceChange",
                "(Landroidx/preference/Preference;Ljava/lang/Object;)Z",
                null,
                null,
            )
        onChange.visitCode()
        onChange.visitInsn(Opcodes.ICONST_1)
        onChange.visitInsn(Opcodes.IRETURN)
        onChange.visitMaxs(0, 0)
        onChange.visitEnd()

        cw.visitEnd()
        return cw.toByteArray()
    }

    private fun createIsolatedListener(classSimpleName: String): Triple<Path, URLClassLoader, Preference.OnPreferenceChangeListener> {
        val internalName = "test/prefcache/$classSimpleName"
        val classBytes = buildListenerClassBytes(internalName)
        val jarPath = Files.createTempFile("pref-cache-loader-", ".jar")
        tempFiles.add(jarPath)

        val baos = ByteArrayOutputStream()
        ZipOutputStream(baos).use { zos ->
            zos.putNextEntry(ZipEntry("$internalName.class"))
            zos.write(classBytes)
            zos.closeEntry()
        }
        Files.write(jarPath, baos.toByteArray())

        val loader = URLClassLoader(arrayOf<URL>(jarPath.toUri().toURL()), this::class.java.classLoader)
        val listener =
            loader
                .loadClass(internalName.replace('/', '.'))
                .getDeclaredConstructor()
                .newInstance() as Preference.OnPreferenceChangeListener
        return Triple(jarPath, loader, listener)
    }

    private fun awaitGc(ref: WeakReference<*>, timeoutMs: Long = 5_000L): Boolean {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (ref.get() == null) return true
            System.gc()
            System.runFinalization()
            // Allocate brief pressure so HotSpot collects softly/weakly reachable objects promptly.
            val ballast = ArrayList<ByteArray>(16)
            repeat(16) { ballast.add(ByteArray(256 * 1024)) }
            ballast.clear()
            Thread.sleep(25)
        }
        return ref.get() == null
    }

    private suspend fun runCacheEvictionCycle(cycle: Int): Pair<WeakReference<PreferenceScreen>, WeakReference<ClassLoader>> {
        val (jarPath, loader, listener) = createIsolatedListener("CycleListener$cycle")
        val src =
            ConfigurableTestSource(testSourceId, "Cycle $cycle") { screen ->
                screen.addPreference(
                    EditTextPreference(screen.context).apply {
                        key = "api_url"
                        title = "API URL"
                        setDefaultValue("https://v$cycle.example")
                        setOnPreferenceChangeListener(listener)
                    },
                )
            }
        GetSource.registerSource(testSourceId to src)
        Source.getSourcePreferencesRaw(testSourceId)
        assertEquals(1, Source.preferenceCacheSize())

        val cachedScreenRef = WeakReference(Source.preferenceScreenMap[testSourceId]!!)
        val cachedLoaderRef = WeakReference<ClassLoader>(loader)

        GetSource.invalidateJar(jarPath, sourceIds = listOf(testSourceId), loader = loader)
        loader.close()

        assertEquals(0, Source.preferenceCacheSize())
        assertNull(Source.preferenceScreenMap[testSourceId])
        return cachedScreenRef to cachedLoaderRef
    }

    @Test
    fun repeatedUnregisterClearsCacheAndReleasesScreenAndClassLoader() =
        runBlocking {
            val screenRefs = mutableListOf<WeakReference<PreferenceScreen>>()
            val loaderRefs = mutableListOf<WeakReference<ClassLoader>>()

            repeat(5) { cycle ->
                val (screenRef, loaderRef) = runCacheEvictionCycle(cycle)
                screenRefs.add(screenRef)
                loaderRefs.add(loaderRef)
            }

            assertTrue(
                screenRefs.all { awaitGc(it) },
                "Expected all evicted PreferenceScreen instances to be GC'd, alive=${screenRefs.count { it.get() != null }}",
            )
            assertTrue(
                loaderRefs.all { awaitGc(it) },
                "Expected all evicted extension ClassLoaders to be GC'd, alive=${loaderRefs.count { it.get() != null }}",
            )
        }

    @Test
    fun invalidateJarByLoaderAndUnregisterAllClearMatchingPreferences() =
        runBlocking {
            val (jarPath, loader, listener) = createIsolatedListener("LoaderOnlyListener")
            try {
                val srcWithLoader =
                    ConfigurableTestSource(testSourceId, "Loader Source") { screen ->
                        screen.addPreference(
                            EditTextPreference(screen.context).apply {
                                key = "token"
                                setDefaultValue("abc")
                                setOnPreferenceChangeListener(listener)
                            },
                        )
                    }
                val unrelatedSrc =
                    ConfigurableTestSource(secondSourceId, "Unrelated Source") { screen ->
                        screen.addPreference(
                            SwitchPreferenceCompat(screen.context).apply {
                                key = "flag"
                                setDefaultValue(false)
                            },
                        )
                    }
                GetSource.registerSource(testSourceId to srcWithLoader)
                GetSource.registerSource(secondSourceId to unrelatedSrc)
                Source.getSourcePreferencesRaw(testSourceId)
                Source.getSourcePreferencesRaw(secondSourceId)
                assertEquals(2, Source.preferenceCacheSize())

                // Simulate source already absent from sourceCache while PreferenceScreen still retains listener's loader.
                GetSource.invalidateJar(jarPath, sourceIds = emptyList(), loader = loader)
                assertEquals(1, Source.preferenceCacheSize())
                assertNull(Source.preferenceScreenMap[testSourceId])
                assertTrue(Source.preferenceScreenMap.containsKey(secondSourceId))

                GetSource.unregisterAllSources()
                assertEquals(0, Source.preferenceCacheSize())
            } finally {
                loader.close()
            }
        }

    @Test
    fun swappedPreferenceOrderRejectsStaleSubmissionsAndAcceptsMatchingIdentity() =
        runBlocking {
            insertVersionedDbSource()
            val prefs = Injekt.get<Application>().getSharedPreferences("source_$versionedSourceId", Context.MODE_PRIVATE)
            prefs.edit().putString("api_url", "https://v1.example").putBoolean("use_proxy", false).commit()

            // v1: [0: api_url (EditText), 1: use_proxy (Switch)]
            VersionedConfigurableSource.useV2Order.set(false)
            assertEquals("api_url", Source.getSourcePreferencesRaw(versionedSourceId)[0].key)

            // v2 swaps preference order: [0: use_proxy (Switch), 1: api_url (EditText), 2: disabled_info (EditText)]
            VersionedConfigurableSource.useV2Order.set(true)
            GetSource.unregisterSource(versionedSourceId)
            assertEquals(0, Source.preferenceCacheSize())
            assertEquals("use_proxy", Source.getSourcePreferencesRaw(versionedSourceId)[0].key)

            // Direct API: mismatched key rejected before mutation
            assertFailsWith<IllegalArgumentException> {
                Source.setSourcePreference(
                    sourceId = versionedSourceId,
                    position = 0,
                    value = "https://evil.example",
                    expectedKey = "api_url",
                )
            }
            // Direct API: mismatched preferenceType rejected before mutation
            assertFailsWith<IllegalArgumentException> {
                Source.setSourcePreference(
                    sourceId = versionedSourceId,
                    position = 0,
                    value = "true",
                    expectedType = "EditTextPreference",
                )
            }
            // Direct API: blank preferenceType rejected
            assertFailsWith<IllegalArgumentException> {
                Source.setSourcePreference(
                    sourceId = versionedSourceId,
                    position = 0,
                    value = "true",
                    expectedType = "   ",
                )
            }
            // Direct API: mismatched key on disabled preference still rejected (checked before isEnabled)
            assertFailsWith<IllegalArgumentException> {
                Source.setSourcePreference(
                    sourceId = versionedSourceId,
                    position = 2,
                    value = "ignored",
                    expectedKey = "api_url",
                )
            }
            assertEquals(false, prefs.getBoolean("use_proxy", true))
            assertEquals("https://v1.example", prefs.getString("api_url", null))

            val mutation =
                """
                mutation UpdatePref(${'$'}input: UpdateSourcePreferenceInput!) {
                    updateSourcePreference(input: ${'$'}input) {
                        preferences {
                            __typename
                            ... on SwitchPreference { key switchValue: currentValue }
                            ... on EditTextPreference { key editTextValue: currentValue }
                        }
                    }
                }
                """.trimIndent()

            // GraphQL: stale key rejected
            val badKeyRes =
                graphql(
                    mutation,
                    mapOf(
                        "input" to
                            mapOf(
                                "source" to versionedSourceId.toString(),
                                "change" to mapOf("position" to 0, "key" to "api_url", "switchState" to true),
                            ),
                    ),
                )
            badKeyRes.assertHasError()
            assertTrue(badKeyRes.errors.toString().contains("key mismatch"))

            // GraphQL: stale preferenceType rejected
            val badTypeRes =
                graphql(
                    mutation,
                    mapOf(
                        "input" to
                            mapOf(
                                "source" to versionedSourceId.toString(),
                                "change" to mapOf("position" to 0, "preferenceType" to "EditTextPreference", "switchState" to true),
                            ),
                    ),
                )
            badTypeRes.assertHasError()
            assertTrue(badTypeRes.errors.toString().contains("type mismatch"))

            // GraphQL: legacy client without key/preferenceType sending wrong value type is rejected
            val legacyMismatchRes =
                graphql(
                    mutation,
                    mapOf(
                        "input" to
                            mapOf(
                                "source" to versionedSourceId.toString(),
                                "change" to mapOf("position" to 0, "editTextState" to "https://evil.example"),
                            ),
                    ),
                )
            legacyMismatchRes.assertHasError()
            assertEquals(false, prefs.getBoolean("use_proxy", true))
            assertEquals("https://v1.example", prefs.getString("api_url", null))

            // GraphQL: matching key + canonical GraphQL type ("SwitchPreference") succeeds
            val goodSwitchRes =
                graphql(
                    mutation,
                    mapOf(
                        "input" to
                            mapOf(
                                "source" to versionedSourceId.toString(),
                                "change" to
                                    mapOf(
                                        "position" to 0,
                                        "key" to "use_proxy",
                                        "preferenceType" to "SwitchPreference",
                                        "switchState" to true,
                                    ),
                            ),
                    ),
                )
            goodSwitchRes.assertNoErrors()
            assertEquals(true, prefs.getBoolean("use_proxy", false))

            // GraphQL: matching EditTextPreference update cleanly reloads source from invalidated cache
            val goodEditRes =
                graphql(
                    mutation,
                    mapOf(
                        "input" to
                            mapOf(
                                "source" to versionedSourceId.toString(),
                                "change" to
                                    mapOf(
                                        "position" to 1,
                                        "key" to "api_url",
                                        "preferenceType" to "EditTextPreference",
                                        "editTextState" to "https://v2.example",
                                    ),
                            ),
                    ),
                )
            goodEditRes.assertNoErrors()
            assertEquals("https://v2.example", prefs.getString("api_url", null))

            // Direct API: matching Java simpleName ("SwitchPreferenceCompat") succeeds
            Source.setSourcePreference(
                sourceId = versionedSourceId,
                position = 0,
                value = "false",
                expectedKey = "use_proxy",
                expectedType = "SwitchPreferenceCompat",
            )
            assertEquals(false, prefs.getBoolean("use_proxy", true))
        }

    @Test
    fun sameTypeSwappedPreferenceOrderRejectsStaleKeyAndKeepsLegacyPositionalCompat() =
        runBlocking {
            val prefs = Injekt.get<Application>().getSharedPreferences("source_$testSourceId", Context.MODE_PRIVATE)
            prefs.edit().putBoolean("pref_a", false).putBoolean("pref_b", false).commit()

            val v1Source =
                ConfigurableTestSource(testSourceId, "SameType v1") { screen ->
                    screen.addPreference(
                        SwitchPreferenceCompat(screen.context).apply {
                            key = "pref_a"
                            title = "Pref A"
                            setDefaultValue(false)
                        },
                    )
                    screen.addPreference(
                        SwitchPreferenceCompat(screen.context).apply {
                            key = "pref_b"
                            title = "Pref B"
                            setDefaultValue(false)
                        },
                    )
                }
            val v2Source =
                ConfigurableTestSource(testSourceId, "SameType v2") { screen ->
                    screen.addPreference(
                        SwitchPreferenceCompat(screen.context).apply {
                            key = "pref_b"
                            title = "Pref B"
                            setDefaultValue(false)
                        },
                    )
                    screen.addPreference(
                        SwitchPreferenceCompat(screen.context).apply {
                            key = "pref_a"
                            title = "Pref A"
                            setDefaultValue(false)
                        },
                    )
                }

            // v1: [0: pref_a (Switch), 1: pref_b (Switch)]
            GetSource.registerSource(testSourceId to v1Source)
            val v1Prefs = Source.getSourcePreferencesRaw(testSourceId)
            assertEquals("pref_a", v1Prefs[0].key)
            assertEquals("pref_b", v1Prefs[1].key)

            // v2 swaps same-type preferences: [0: pref_b (Switch), 1: pref_a (Switch)]
            GetSource.unregisterSource(testSourceId)
            GetSource.registerSource(testSourceId to v2Source)
            val v2Prefs = Source.getSourcePreferencesRaw(testSourceId)
            assertEquals("pref_b", v2Prefs[0].key)
            assertEquals("pref_a", v2Prefs[1].key)

            // 1. Stale submission targeting v1 position=0 (pref_a) with same type must be rejected without mutating either key
            val mismatchError =
                assertFailsWith<IllegalArgumentException> {
                    Source.setSourcePreference(
                        sourceId = testSourceId,
                        position = 0,
                        value = "true",
                        expectedKey = "pref_a",
                        expectedType = "SwitchPreference",
                    )
                }
            assertTrue(mismatchError.message?.contains("key mismatch") == true)
            assertEquals(false, prefs.getBoolean("pref_a", true))
            assertEquals(false, prefs.getBoolean("pref_b", true))

            // 2. Matching submission targeting v2 position=0 (pref_b) succeeds and updates only pref_b
            Source.setSourcePreference(
                sourceId = testSourceId,
                position = 0,
                value = "true",
                expectedKey = "pref_b",
                expectedType = "SwitchPreference",
            )
            assertEquals(false, prefs.getBoolean("pref_a", true))
            assertEquals(true, prefs.getBoolean("pref_b", false))

            // 3. Legacy caller omitting key and preferenceType remains backward-compatible (writes by position)
            GetSource.registerSource(testSourceId to v2Source)
            Source.getSourcePreferencesRaw(testSourceId)
            Source.setSourcePreference(
                sourceId = testSourceId,
                position = 0,
                value = "false",
            )
            assertEquals(false, prefs.getBoolean("pref_a", true))
            assertEquals(false, prefs.getBoolean("pref_b", true))

            GetSource.registerSource(testSourceId to v2Source)
            Source.getSourcePreferencesRaw(testSourceId)
            Source.setSourcePreference(
                sourceId = testSourceId,
                position = 1,
                value = "true",
            )
            assertEquals(true, prefs.getBoolean("pref_a", false))
            assertEquals(false, prefs.getBoolean("pref_b", true))
        }

    @Test
    fun concurrentReadsWritesAndUnregistersDoNotThrowOrRetainStaleEntries() =
        runBlocking {
            val errors = CopyOnWriteArrayList<Throwable>()
            val counter = AtomicInteger(0)
            val src =
                ConfigurableTestSource(testSourceId, "Concurrent Source") { screen ->
                    screen.addPreference(
                        EditTextPreference(screen.context).apply {
                            key = "mirror"
                            setDefaultValue("https://init.example")
                        },
                    )
                }

            coroutineScope {
                repeat(4) {
                    launch(Dispatchers.Default) {
                        repeat(60) {
                            runCatching {
                                Source.getSourcePreferencesRaw(testSourceId)
                            }.onFailure { errors.add(it) }
                        }
                    }
                }
                repeat(3) {
                    launch(Dispatchers.Default) {
                        repeat(40) {
                            runCatching {
                                GetSource.registerSource(testSourceId to src)
                                Source.setSourcePreference(
                                    sourceId = testSourceId,
                                    position = 0,
                                    value = "https://m${counter.incrementAndGet()}.example",
                                    expectedKey = "mirror",
                                    expectedType = "EditTextPreference",
                                )
                            }.onFailure { e ->
                                // During concurrent unregistration the source temporarily resolves as a StubSource.
                                if (e !is IllegalArgumentException || e.message?.contains("not configurable") != true) {
                                    errors.add(e)
                                }
                            }
                        }
                    }
                }
                repeat(3) {
                    launch(Dispatchers.Default) {
                        repeat(60) {
                            runCatching {
                                GetSource.unregisterSource(testSourceId)
                            }.onFailure { errors.add(it) }
                        }
                    }
                }
            }

            assertTrue(errors.isEmpty(), "Unexpected concurrent errors: $errors")

            GetSource.unregisterSource(testSourceId)
            assertEquals(0, Source.preferenceCacheSize())
            assertNull(Source.preferenceScreenMap[testSourceId])
        }
}
