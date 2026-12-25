package suwayomi.tachidesk.graphql

import android.app.Application
import android.content.Context
import androidx.preference.CheckBoxPreference
import androidx.preference.EditTextPreference
import androidx.preference.ListPreference
import androidx.preference.MultiSelectListPreference
import androidx.preference.Preference
import androidx.preference.PreferenceScreen
import androidx.preference.SwitchPreferenceCompat
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.network.PersistentCookieStore
import eu.kanade.tachiyomi.source.ConfigurableSource
import eu.kanade.tachiyomi.source.online.HttpSource
import okhttp3.Cookie
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.insert
import org.jetbrains.exposed.v1.jdbc.insertAndGetId
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.BeforeEach
import suwayomi.tachidesk.manga.impl.Source
import suwayomi.tachidesk.manga.impl.util.PackageTools
import suwayomi.tachidesk.manga.impl.util.source.GetSource
import suwayomi.tachidesk.manga.model.table.ExtensionTable
import suwayomi.tachidesk.manga.model.table.SourceTable
import suwayomi.tachidesk.server.ApplicationDirs
import suwayomi.tachidesk.server.user.UserPermission
import suwayomi.tachidesk.server.user.UserType
import suwayomi.tachidesk.test.GraphQLTest
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import java.nio.file.Files
import java.nio.file.Path
import java.util.concurrent.atomic.AtomicReference
import java.util.jar.JarOutputStream
import kotlin.io.path.Path
import kotlin.io.path.absolutePathString
import kotlin.io.path.div
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking

class SourcePreferencesAndCookiesTest : GraphQLTest() {
    class HardenedConfigurableHttpSource :
        HttpSource(),
        ConfigurableSource {
        override val name: String = "Hardened Login Source"
        override val baseUrl: String = "https://www.copymanga.test"
        override val lang: String = "zh"
        override val supportsLatest: Boolean = true

        override fun getHomeUrl(): String = "https://copymanga.test"

        override fun setupPreferenceScreen(screen: PreferenceScreen) {
            // 0: Plain Preference header with click listener and null key/defaultValue
            val headerPref =
                Preference(screen.context).apply {
                    title = "Account & Mirror Info"
                    summary = "Tap to view instructions"
                    setOnPreferenceClickListener {
                        lastClickedTitle.set(it.title?.toString())
                        true
                    }
                }
            assertEquals("None", headerPref.defaultValueType)
            assertEquals(null, headerPref.currentValue)
            assertNotNull(headerPref.onClickListener)
            screen.addPreference(headerPref)

            // 1: SwitchPreferenceCompat calling setChecked / isChecked / summaryOn / disableDependentsState
            val switchPref =
                SwitchPreferenceCompat(screen.context).apply {
                    key = "use_fast_mirror"
                    title = "Use Fast Mirror"
                    setSummaryOn("Fast mirror active")
                    setSummaryOff("Default mirror active")
                    setDisableDependentsState(true)
                    setChecked(true)
                    setOnPreferenceClickListener { true }
                    setOnPreferenceChangeListener { _, newValue ->
                        lastChangedSwitch.set(newValue as? Boolean)
                        true
                    }
                }
            assertTrue(switchPref.disableDependentsState)
            assertTrue(switchPref.isChecked)
            assertEquals("Fast mirror active", switchPref.summary?.toString())
            screen.addPreference(switchPref)

            // 2: CheckBoxPreference with null defaultValue to verify null-safe boolean handling
            val checkBoxPref =
                CheckBoxPreference(screen.context).apply {
                    key = "show_paid_chapters"
                    title = "Show VIP Chapters"
                    setDefaultValue(null)
                }
            screen.addPreference(checkBoxPref)

            // 3: EditTextPreference
            val editTextPref =
                EditTextPreference(screen.context).apply {
                    key = "custom_api_domain"
                    title = "Custom API Domain"
                    summary = "Override API endpoint"
                    dialogTitle = "Enter API Domain"
                    dialogMessage = "Leave blank for default"
                    setDefaultValue("api.copymanga.test")
                    setOnBindEditTextListener { }
                    setOnPreferenceChangeListener { _, newValue ->
                        lastChangedDomain.set(newValue?.toString())
                        true
                    }
                }
            screen.addPreference(editTextPref)

            // 4: ListPreference exercising setValueIndex / getValue / getEntry / findIndexOfValue
            val listPref =
                ListPreference(screen.context).apply {
                    key = "image_quality"
                    title = "Image Quality"
                    entries = arrayOf("Standard (800w)", "High (1200w)", "Original")
                    entryValues = arrayOf("800", "1200", "orig")
                    setValueIndex(1)
                }
            assertEquals(1, listPref.findIndexOfValue("1200"))
            assertEquals("1200", listPref.value)
            assertEquals("High (1200w)", listPref.entry?.toString())
            screen.addPreference(listPref)

            // 5: ListPreference with null entries/entryValues to verify null-safe GraphQL mapping
            val emptyListPref =
                ListPreference(screen.context).apply {
                    key = "empty_mirror_list"
                    title = "Dynamic Mirror List"
                }
            screen.addPreference(emptyListPref)

            // 6: MultiSelectListPreference exercising setValues / getValues / findIndexOfValue
            val multiPref =
                MultiSelectListPreference(screen.context).apply {
                    key = "enabled_cdns"
                    title = "Enabled CDNs"
                    dialogTitle = "Select CDNs"
                    entries = arrayOf("CDN Global", "CDN Asia", "CDN Backup")
                    entryValues = arrayOf("global", "asia", "backup")
                    values = setOf("global", "asia")
                }
            assertEquals(1, multiPref.findIndexOfValue("asia"))
            assertEquals(setOf("global", "asia"), multiPref.values)
            screen.addPreference(multiPref)
        }

        companion object {
            val lastClickedTitle = AtomicReference<String?>(null)
            val lastChangedSwitch = AtomicReference<Boolean?>(null)
            val lastChangedDomain = AtomicReference<String?>(null)
        }
    }

    private val testJarFileName = "hardened-pref-cookie-test.jar"
    private val testPkgName = "eu.kanade.tachiyomi.extension.zh.hardenedprefcookietest"
    private var sourceId: Long = 0L
    private var extensionId: Int = 0
    private lateinit var jarPath: Path
    private lateinit var originalUserAgent: String

    @BeforeEach
    fun setUp() {
        val networkHelper = Injekt.get<NetworkHelper>()
        originalUserAgent = networkHelper.defaultUserAgentProvider()
        networkHelper.cookieStore.removeAll()

        val probe = HardenedConfigurableHttpSource()
        sourceId = probe.id
        Injekt
            .get<Application>()
            .getSharedPreferences("source_$sourceId", Context.MODE_PRIVATE)
            .edit()
            .clear()
            .commit()

        val extensionsRoot = Path(Injekt.get<ApplicationDirs>().extensionsRoot)
        Files.createDirectories(extensionsRoot)
        jarPath = extensionsRoot / testJarFileName
        JarOutputStream(Files.newOutputStream(jarPath)).close()

        extensionId =
            transaction {
                val extId =
                    ExtensionTable
                        .insertAndGetId {
                            it[ExtensionTable.apkName] = testJarFileName
                            it[ExtensionTable.name] = "Hardened Test Extension"
                            it[ExtensionTable.pkgName] = testPkgName
                            it[ExtensionTable.extensionLib] = "1.4"
                            it[ExtensionTable.versionName] = "1.4.1"
                            it[ExtensionTable.versionCode] = 1
                            it[ExtensionTable.lang] = "zh"
                            it[ExtensionTable.contentWarning] = 0
                            it[ExtensionTable.isInstalled] = true
                            it[ExtensionTable.classFQName] = HardenedConfigurableHttpSource::class.java.name
                        }.value

                SourceTable.insert {
                    it[SourceTable.id] = sourceId
                    it[SourceTable.name] = probe.name
                    it[SourceTable.lang] = probe.lang
                    it[SourceTable.extension] = extId
                    it[SourceTable.contentWarning] = 0
                }
                extId
            }

        Source.preferenceScreenMap.remove(sourceId)
        GetSource.unregisterSource(sourceId)
        HardenedConfigurableHttpSource.lastChangedSwitch.set(null)
        HardenedConfigurableHttpSource.lastChangedDomain.set(null)
    }

    @AfterEach
    fun tearDown() {
        val networkHelper = Injekt.get<NetworkHelper>()
        networkHelper.cookieStore.removeAll()
        networkHelper.setUserAgent(originalUserAgent)

        Source.preferenceScreenMap.remove(sourceId)
        GetSource.unregisterSource(sourceId)

        if (::jarPath.isInitialized) {
            PackageTools.jarLoaderMap.remove(jarPath.absolutePathString())?.close()
            Files.deleteIfExists(jarPath)
        }

        transaction {
            SourceTable.deleteWhere { SourceTable.id eq sourceId }
            ExtensionTable.deleteWhere { ExtensionTable.id eq extensionId }
        }
    }

    @Test
    fun hardenedPreferencesAndColdUpdateSourcePreferenceWorkEndToEnd() {
        // 1. Base Preference without setDefaultValue can infer and persist String/Boolean/Set values safely
        val app = Injekt.get<Application>()
        val rawPrefs = app.getSharedPreferences("raw_pref_unit_test", Context.MODE_PRIVATE)
        rawPrefs.edit().clear().commit()
        val uninitializedPref =
            Preference(app).apply {
                key = "dynamic_token"
                sharedPreferences = rawPrefs
            }
        assertEquals("None", uninitializedPref.defaultValueType)
        assertEquals(null, uninitializedPref.currentValue)
        uninitializedPref.saveNewValue("abc-token")
        assertEquals("abc-token", rawPrefs.getString("dynamic_token", null))
        assertEquals("abc-token", uninitializedPref.currentValue)

        // 2. Cold updateSourcePreference BEFORE preferences query (preferenceScreenMap is empty!)
        Source.preferenceScreenMap.clear()
        val coldUpdate =
            graphql(
                """
                mutation ColdUpdate(${'$'}sourceId: LongString!) {
                    updateSourcePreference(
                        input: {
                            source: ${'$'}sourceId
                            change: { position: 3, editTextState: "mirror-api.copymanga.test" }
                        }
                    ) {
                        source {
                            id
                            isConfigurable
                            baseUrl
                            homeUrl
                        }
                        preferences {
                            __typename
                            ... on EditTextPreference {
                                key
                                title
                                enabled
                                editTextValue: currentValue
                                editTextDefault: default
                            }
                            ... on SwitchPreference {
                                key
                                title
                                summary
                                switchValue: currentValue
                                switchDefault: default
                            }
                            ... on CheckBoxPreference {
                                key
                                checkBoxValue: currentValue
                                checkBoxDefault: default
                            }
                            ... on ListPreference {
                                key
                                listValue: currentValue
                                entries
                                entryValues
                            }
                            ... on MultiSelectListPreference {
                                key
                                multiValue: currentValue
                                entries
                                entryValues
                            }
                        }
                    }
                }
                """.trimIndent(),
                mapOf("sourceId" to sourceId.toString()),
            )
        coldUpdate.assertNoErrors()
        assertEquals("mirror-api.copymanga.test", HardenedConfigurableHttpSource.lastChangedDomain.get())
        assertEquals(true, coldUpdate.dataPath("updateSourcePreference", "source", "isConfigurable"))
        assertEquals("https://www.copymanga.test", coldUpdate.dataPath("updateSourcePreference", "source", "baseUrl"))
        assertEquals("https://copymanga.test", coldUpdate.dataPath("updateSourcePreference", "source", "homeUrl"))

        val prefs = coldUpdate.dataPath("updateSourcePreference", "preferences") as List<*>
        assertEquals(7, prefs.size)

        // Position 0: plain Preference mapped to read-only EditTextPreference (enabled = false)
        assertEquals("EditTextPreference", prefs[0].path("__typename"))
        assertEquals("Account & Mirror Info", prefs[0].path("title"))
        assertEquals(false, prefs[0].path("enabled"))

        // Position 1: SwitchPreferenceCompat with setChecked(true)
        assertEquals("SwitchPreference", prefs[1].path("__typename"))
        assertEquals("use_fast_mirror", prefs[1].path("key"))
        assertEquals(true, prefs[1].path("switchValue"))
        assertEquals("Fast mirror active", prefs[1].path("summary"))

        // Position 2: CheckBoxPreference with null defaultValue safely defaults to false
        assertEquals("CheckBoxPreference", prefs[2].path("__typename"))
        assertEquals(false, prefs[2].path("checkBoxValue"))
        assertEquals(false, prefs[2].path("checkBoxDefault"))

        // Position 3: EditTextPreference updated on cold start
        assertEquals("EditTextPreference", prefs[3].path("__typename"))
        assertEquals("mirror-api.copymanga.test", prefs[3].path("editTextValue"))

        // Position 4: ListPreference initialized via setValueIndex(1)
        assertEquals("ListPreference", prefs[4].path("__typename"))
        assertEquals("1200", prefs[4].path("listValue"))
        assertEquals(listOf("800", "1200", "orig"), prefs[4].path("entryValues"))

        // Position 5: ListPreference with null entries/entryValues safely returns empty lists
        assertEquals("ListPreference", prefs[5].path("__typename"))
        assertEquals(emptyList<String>(), prefs[5].path("entries"))
        assertEquals(emptyList<String>(), prefs[5].path("entryValues"))

        // Position 6: MultiSelectListPreference initialized via setValues(...)
        assertEquals("MultiSelectListPreference", prefs[6].path("__typename"))
        assertEquals(
            setOf("global", "asia"),
            (prefs[6].path("multiValue") as List<*>).map { it.toString() }.toSet(),
        )

        // 3. Update Switch, CheckBox, List, and MultiSelect via GraphQL
        graphql(
            """
            mutation ToggleSwitch(${'$'}sourceId: LongString!) {
                updateSourcePreference(input: { source: ${'$'}sourceId, change: { position: 1, switchState: false } }) {
                    preferences {
                        ... on SwitchPreference { key currentValue summary }
                    }
                }
            }
            """.trimIndent(),
            mapOf("sourceId" to sourceId.toString()),
        ).also { res ->
            res.assertNoErrors()
            assertEquals(false, HardenedConfigurableHttpSource.lastChangedSwitch.get())
            assertEquals(false, res.dataPath("updateSourcePreference", "preferences", "1", "currentValue"))
            assertEquals("Default mirror active", res.dataPath("updateSourcePreference", "preferences", "1", "summary"))
        }

        graphql(
            """
            mutation UpdateMulti(${'$'}sourceId: LongString!) {
                updateSourcePreference(
                    input: {
                        source: ${'$'}sourceId
                        change: { position: 6, multiSelectState: ["asia", "backup"] }
                    }
                ) {
                    preferences {
                        ... on MultiSelectListPreference { key currentValue }
                    }
                }
            }
            """.trimIndent(),
            mapOf("sourceId" to sourceId.toString()),
        ).also { res ->
            res.assertNoErrors()
            val updated = res.dataPath("updateSourcePreference", "preferences", "6", "currentValue") as List<*>
            assertEquals(setOf("asia", "backup"), updated.map { it.toString() }.toSet())
        }

        // 4. Out-of-bounds position fails cleanly with IllegalArgumentException message
        val outOfBounds =
            graphql(
                """
                mutation BadPos(${'$'}sourceId: LongString!) {
                    updateSourcePreference(input: { source: ${'$'}sourceId, change: { position: 99, switchState: true } }) {
                        source { id }
                    }
                }
                """.trimIndent(),
                mapOf("sourceId" to sourceId.toString()),
            )
        outOfBounds.assertHasError()
        assertTrue(outOfBounds.errors.toString().contains("out of bounds"))
    }

    @Test
    fun sourceCookiesInspectionInjectionPersistenceAndClearWorkEndToEnd() {
        val networkHelper = Injekt.get<NetworkHelper>()
        val unprivilegedId = createTestUser("cookie-unpriv-user")
        val unprivilegedUser = UserType.User(unprivilegedId, emptyList())
        val permittedId = createTestUser("cookie-perm-user")
        val permittedUser = UserType.User(permittedId, listOf(UserPermission.MANAGE_SOURCE_PREFERENCES))

        // 1. Permission checks on source.cookies, setSourceCookies, and clearSourceCookies
        val cookiesQuery =
            """
            query InspectSource(${'$'}id: LongString!) {
                source(id: ${'$'}id) {
                    id
                    isConfigurable
                    baseUrl
                    homeUrl
                    cookies {
                        name
                        value
                        domain
                        path
                        httpOnly
                        secure
                    }
                }
            }
            """.trimIndent()

        graphql(cookiesQuery, mapOf("id" to sourceId.toString()), user = UserType.Visitor).assertHasError()
        graphql(cookiesQuery, mapOf("id" to sourceId.toString()), user = unprivilegedUser).also { res ->
            res.assertHasError()
            assertTrue(res.errors.toString().contains("Forbidden"))
        }

        val initialRes = graphql(cookiesQuery, mapOf("id" to sourceId.toString()), user = permittedUser)
        initialRes.assertNoErrors()
        assertEquals(emptyList<Any>(), initialRes.dataPath("source", "cookies"))

        val setMutation =
            """
            mutation SetCookies(${'$'}input: SetSourceCookiesInput!) {
                setSourceCookies(input: ${'$'}input) {
                    clientMutationId
                    cookieCount
                    cookies {
                        name
                        value
                        domain
                        path
                        httpOnly
                        secure
                    }
                }
            }
            """.trimIndent()

        graphql(
            setMutation,
            mapOf("input" to mapOf("sourceId" to sourceId.toString(), "cookieHeader" to "sid=blocked")),
            user = unprivilegedUser,
        ).also { res ->
            res.assertHasError()
            assertTrue(res.errors.toString().contains("Forbidden"))
        }

        // 2. Inject raw "Cookie: sid=abc; token=xyz=123" + custom userAgent
        val customUa = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) YomihimeLogin/1.0"
        val rawHeaderRes =
            graphql(
                setMutation,
                mapOf(
                    "input" to
                        mapOf(
                            "clientMutationId" to "mut-1",
                            "sourceId" to sourceId.toString(),
                            "cookieHeader" to "Cookie: sid=abc; token=xyz=123",
                            "userAgent" to customUa,
                        ),
                ),
                user = permittedUser,
            )
        rawHeaderRes.assertNoErrors()
        assertEquals("mut-1", rawHeaderRes.dataPath("setSourceCookies", "clientMutationId"))
        assertEquals(2, rawHeaderRes.dataPath("setSourceCookies", "cookieCount"))
        assertEquals(customUa, networkHelper.defaultUserAgentProvider())

        // Verify newly reloaded HttpSource instance picks up updated User-Agent
        val reloadedSource = runBlocking { GetSource.getSourceOrNull(sourceId) as HttpSource }
        assertEquals(customUa, reloadedSource.headers["User-Agent"])

        // 3. Inject Set-Cookie header + structured subdomain cookies
        val structuredRes =
            graphql(
                setMutation,
                mapOf(
                    "input" to
                        mapOf(
                            "sourceId" to sourceId.toString(),
                            "cookieHeader" to "Set-Cookie: cf_clearance=cf999; Domain=.copymanga.test; Path=/; Secure; HttpOnly",
                            "cookies" to
                                listOf(
                                    mapOf(
                                        "name" to "api_jwt",
                                        "value" to "jwt_secret",
                                        "domain" to "api.copymanga.test",
                                        "path" to "/api",
                                        "secure" to true,
                                        "httpOnly" to true,
                                    ),
                                ),
                        ),
                ),
            )
        structuredRes.assertNoErrors()
        assertEquals(4, structuredRes.dataPath("setSourceCookies", "cookieCount"))

        // Query via source(id) { cookies { ... } }
        val inspectAfterSet = graphql(cookiesQuery, mapOf("id" to sourceId.toString()))
        inspectAfterSet.assertNoErrors()
        val queriedCookies = inspectAfterSet.dataPath("source", "cookies") as List<*>
        assertEquals(4, queriedCookies.size)
        val byName =
            queriedCookies.associateBy { it.path("name") as String }
        assertEquals("abc", byName["sid"].path("value"))
        assertEquals("xyz=123", byName["token"].path("value"))
        assertEquals("cf999", byName["cf_clearance"].path("value"))
        assertEquals("copymanga.test", byName["cf_clearance"].path("domain"))
        assertEquals(true, byName["cf_clearance"].path("httpOnly"))
        assertEquals(true, byName["cf_clearance"].path("secure"))
        assertEquals("jwt_secret", byName["api_jwt"].path("value"))
        assertEquals("api.copymanga.test", byName["api_jwt"].path("domain"))
        assertEquals("/api", byName["api_jwt"].path("path"))

        // Verify subdomain & root domain matching in PersistentCookieStore.get(HttpUrl)
        val wwwCookies = networkHelper.cookieStore.get("https://www.copymanga.test/".toHttpUrl()).map { it.name }.toSet()
        assertTrue(setOf("sid", "token", "cf_clearance").all { it in wwwCookies }, "Expected root cookies on www, got: $wwwCookies")
        assertFalse("api_jwt" in wwwCookies, "api.copymanga.test cookie must not leak to www.copymanga.test")

        val apiCookies = networkHelper.cookieStore.get("https://api.copymanga.test/api/v3".toHttpUrl()).map { it.name }.toSet()
        assertTrue(
            setOf("sid", "token", "cf_clearance", "api_jwt").all { it in apiCookies },
            "Expected root + api cookies on api.copymanga.test, got: $apiCookies",
        )

        // 4. Verify persistence across a fresh PersistentCookieStore reload from SharedPreferences
        val reloadedStore = PersistentCookieStore(Injekt.get<Application>())
        val reloadedNames = reloadedStore.getMatching("https://www.copymanga.test".toHttpUrl()).map { it.name }.toSet()
        assertEquals(setOf("sid", "token", "cf_clearance", "api_jwt"), reloadedNames)

        // 5. Add an unrelated site's cookie to prove clearSourceCookies only removes matching source domains
        val unrelatedUrl = "https://unrelated-manga.test".toHttpUrl()
        networkHelper.cookieStore.addAll(
            unrelatedUrl,
            listOf(
                Cookie
                    .Builder()
                    .name("keep_me")
                    .value("alive")
                    .domain("unrelated-manga.test")
                    .path("/")
                    .expiresAt(System.currentTimeMillis() + 86_400_000L)
                    .build(),
            ),
        )

        // Permission check + clearSourceCookies execution
        val clearMutation =
            """
            mutation ClearCookies(${'$'}sourceId: LongString!) {
                clearSourceCookies(input: { clientMutationId: "clr-1", sourceId: ${'$'}sourceId }) {
                    clientMutationId
                    clearedCount
                }
            }
            """.trimIndent()
        graphql(clearMutation, mapOf("sourceId" to sourceId.toString()), user = unprivilegedUser).assertHasError()

        val clearRes = graphql(clearMutation, mapOf("sourceId" to sourceId.toString()), user = permittedUser)
        clearRes.assertNoErrors()
        assertEquals("clr-1", clearRes.dataPath("clearSourceCookies", "clientMutationId"))
        assertEquals(4, clearRes.dataPath("clearSourceCookies", "clearedCount"))

        // Source cookies are now empty both via GraphQL and on fresh disk reload, while unrelated site cookie remains
        val afterClear = graphql(cookiesQuery, mapOf("id" to sourceId.toString()))
        afterClear.assertNoErrors()
        assertEquals(emptyList<Any>(), afterClear.dataPath("source", "cookies"))
        assertEquals(0, PersistentCookieStore(Injekt.get<Application>()).getMatching("https://www.copymanga.test".toHttpUrl()).size)
        assertEquals(
            listOf("keep_me"),
            networkHelper.cookieStore.get(unrelatedUrl).map { it.name },
        )
    }

    @Test
    fun defaultUserAgentQueryAndSetDefaultUserAgentMutationWorkEndToEnd() {
        val networkHelper = Injekt.get<NetworkHelper>()
        val tempFile = Files.createTempFile("yomihime-gql-ua-", ".properties")
        val unprivilegedId = createTestUser("ua-unpriv-user")
        val unprivilegedUser = UserType.User(unprivilegedId, emptyList())
        val permittedId = createTestUser("ua-perm-user")
        val permittedUser = UserType.User(permittedId, listOf(UserPermission.MANAGE_SOURCE_PREFERENCES))

        try {
            networkHelper.configureUserAgentStorage(tempFile)
            networkHelper.setDefaultUserAgent("", forceOverride = false)

            val query =
                """
                query DefaultUA {
                    defaultUserAgent {
                        userAgent
                        customUserAgent
                        forceOverride
                    }
                }
                """.trimIndent()
            val mutation =
                """
                mutation SetDefaultUA(${'$'}input: SetDefaultUserAgentInput!) {
                    setDefaultUserAgent(input: ${'$'}input) {
                        clientMutationId
                        userAgent
                        customUserAgent
                        forceOverride
                    }
                }
                """.trimIndent()

            val initial = graphql(query, user = unprivilegedUser)
            initial.assertNoErrors()
            assertEquals(NetworkHelper.DEFAULT_USER_AGENT, initial.dataPath("defaultUserAgent", "userAgent"))
            assertEquals("", initial.dataPath("defaultUserAgent", "customUserAgent"))
            assertEquals(false, initial.dataPath("defaultUserAgent", "forceOverride"))

            graphql(
                mutation,
                mapOf("input" to mapOf("userAgent" to "BlockedUA/1.0", "forceOverride" to true)),
                user = unprivilegedUser,
            ).also { res ->
                res.assertHasError()
                assertTrue(res.errors.toString().contains("Forbidden"))
            }

            val customUa = "YomihimeDesktop/2.0"
            val updated =
                graphql(
                    mutation,
                    mapOf(
                        "input" to
                            mapOf(
                                "clientMutationId" to "ua-1",
                                "userAgent" to customUa,
                                "forceOverride" to true,
                            ),
                    ),
                    user = permittedUser,
                )
            updated.assertNoErrors()
            assertEquals("ua-1", updated.dataPath("setDefaultUserAgent", "clientMutationId"))
            assertEquals(customUa, updated.dataPath("setDefaultUserAgent", "userAgent"))
            assertEquals(customUa, updated.dataPath("setDefaultUserAgent", "customUserAgent"))
            assertEquals(true, updated.dataPath("setDefaultUserAgent", "forceOverride"))

            val reloadedSource = runBlocking { GetSource.getSourceOrNull(sourceId) as HttpSource }
            assertEquals(customUa, reloadedSource.headers["User-Agent"])

            val reset =
                graphql(
                    mutation,
                    mapOf("input" to mapOf("userAgent" to "   ", "forceOverride" to false)),
                    user = permittedUser,
                )
            reset.assertNoErrors()
            assertEquals(NetworkHelper.DEFAULT_USER_AGENT, reset.dataPath("setDefaultUserAgent", "userAgent"))
            assertEquals("", reset.dataPath("setDefaultUserAgent", "customUserAgent"))
            assertEquals(false, reset.dataPath("setDefaultUserAgent", "forceOverride"))
        } finally {
            networkHelper.setDefaultUserAgent("", forceOverride = false)
            networkHelper.setUserAgent(originalUserAgent)
            networkHelper.configureUserAgentStorage(null)
            Files.deleteIfExists(tempFile)
        }
    }
}
