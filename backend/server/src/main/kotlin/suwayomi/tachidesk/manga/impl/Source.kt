package suwayomi.tachidesk.manga.impl

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import androidx.preference.Preference
import androidx.preference.PreferenceScreen
import eu.kanade.tachiyomi.source.ConfigurableSource
import eu.kanade.tachiyomi.source.online.HttpSource
import eu.kanade.tachiyomi.source.sourcePreferences
import io.github.oshai.kotlinlogging.KotlinLogging
import io.javalin.json.JsonMapper
import io.javalin.json.fromJsonString
import org.jetbrains.exposed.v1.core.and
import org.jetbrains.exposed.v1.core.dao.id.EntityID
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.core.inList
import org.jetbrains.exposed.v1.core.statements.BatchUpdateStatement
import org.jetbrains.exposed.v1.jdbc.batchInsert
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.statements.toExecutable
import org.jetbrains.exposed.v1.jdbc.transactions.suspendTransaction
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import suwayomi.tachidesk.manga.impl.extension.Extension.proxyExtensionIconUrl
import suwayomi.tachidesk.manga.impl.util.source.GetSource.getSourceOrNull
import suwayomi.tachidesk.manga.impl.util.source.GetSource.getSourceOrStub
import suwayomi.tachidesk.manga.impl.util.source.GetSource.unregisterSource
import suwayomi.tachidesk.manga.model.dataclass.ContentWarning
import suwayomi.tachidesk.manga.model.dataclass.SourceDataClass
import suwayomi.tachidesk.manga.model.table.ExtensionTable
import suwayomi.tachidesk.manga.model.table.SourceMetaTable
import suwayomi.tachidesk.manga.model.table.SourceTable
import uy.kohesive.injekt.injectLazy
import xyz.nulldev.androidcompat.androidimpl.CustomContext
import java.util.concurrent.ConcurrentHashMap

object Source {
    private val logger = KotlinLogging.logger {}

    suspend fun getSourceList(): List<SourceDataClass> {
        return suspendTransaction {
            SourceTable.selectAll().mapNotNull {
                val sourceId = it[SourceTable.id].value
                val catalogueSource = getSourceOrNull(sourceId) ?: return@mapNotNull null
                val sourceExtension = ExtensionTable.selectAll().where { ExtensionTable.id eq it[SourceTable.extension] }.first()

                try {
                    SourceDataClass(
                        id = sourceId.toString(),
                        name = it[SourceTable.name],
                        lang = it[SourceTable.lang],
                        iconUrl = proxyExtensionIconUrl(sourceExtension[ExtensionTable.pkgName]),
                        supportsLatest = catalogueSource.supportsLatest,
                        isConfigurable = catalogueSource is ConfigurableSource,
                        isNsfw = it[SourceTable.contentWarning] >= ContentWarning.MIXED.ordinal,
                        displayName = catalogueSource.toString(),
                        baseUrl = runCatching { (catalogueSource as? HttpSource)?.baseUrl }.getOrNull(),
                    )
                } catch (e: LinkageError) {
                    logger.warn(e) {
                        "Skipping source $sourceId (${sourceExtension[ExtensionTable.pkgName]}) due to linkage error: ${e::class.java.simpleName}: ${e.message}"
                    }
                    null
                }
            }
        }
    }

    suspend fun getSource(sourceId: Long): SourceDataClass? { // all the data extracted fresh form the source instance
        return suspendTransaction {
            val source = SourceTable.selectAll().where { SourceTable.id eq sourceId }.firstOrNull() ?: return@suspendTransaction null
            val catalogueSource = getSourceOrNull(sourceId) ?: return@suspendTransaction null
            val extension = ExtensionTable.selectAll().where { ExtensionTable.id eq source[SourceTable.extension] }.first()

            SourceDataClass(
                id = sourceId.toString(),
                name = source[SourceTable.name],
                lang = source[SourceTable.lang],
                iconUrl = proxyExtensionIconUrl(extension[ExtensionTable.pkgName]),
                supportsLatest = catalogueSource.supportsLatest,
                isConfigurable = catalogueSource is ConfigurableSource,
                isNsfw = source[SourceTable.contentWarning] >= ContentWarning.MIXED.ordinal,
                displayName = catalogueSource.toString(),
                baseUrl = runCatching { (catalogueSource as? HttpSource)?.baseUrl }.getOrNull(),
            )
        }
    }

    private val context: CustomContext by injectLazy()

    /**
     * (2021-11) Clients should support these types for extensions to work properly
     * - EditTextPreference
     * - SwitchPreferenceCompat
     * - ListPreference
     * - CheckBoxPreference
     * - MultiSelectListPreference
     */
    data class PreferenceObject(
        val type: String,
        val props: Any,
    )

    val preferenceScreenMap: MutableMap<Long, PreferenceScreen> = ConcurrentHashMap()
    private val preferenceCacheLock = Any()
    private var globalPreferenceEpoch = 0L
    private val preferenceEpochs = HashMap<Long, Long>()

    fun clearSourcePreferences(sourceId: Long) {
        synchronized(preferenceCacheLock) {
            preferenceScreenMap.remove(sourceId)
            preferenceEpochs[sourceId] = (preferenceEpochs[sourceId] ?: 0L) + 1L
        }
    }

    fun clearAllSourcePreferences() {
        synchronized(preferenceCacheLock) {
            globalPreferenceEpoch += 1L
            preferenceScreenMap.clear()
            preferenceEpochs.clear()
        }
    }

    internal fun preferenceCacheSize(): Int = preferenceScreenMap.size

    internal fun clearPreferencesForClassLoader(loader: ClassLoader) {
        synchronized(preferenceCacheLock) {
            val matchingIds =
                preferenceScreenMap.entries
                    .filter { (_, screen) -> screenReferencesClassLoader(screen, loader) }
                    .map { it.key }
            matchingIds.forEach { sourceId ->
                preferenceScreenMap.remove(sourceId)
                preferenceEpochs[sourceId] = (preferenceEpochs[sourceId] ?: 0L) + 1L
            }
        }
    }

    private fun screenReferencesClassLoader(
        screen: PreferenceScreen,
        loader: ClassLoader,
    ): Boolean {
        if (screen.javaClass.classLoader === loader) return true
        if (screen.sharedPreferences?.javaClass?.classLoader === loader) return true
        if (screen.onChangeListener?.javaClass?.classLoader === loader) return true
        if (screen.onClickListener?.javaClass?.classLoader === loader) return true
        return screen.preferences.any { pref ->
            pref.javaClass.classLoader === loader ||
                pref.sharedPreferences?.javaClass?.classLoader === loader ||
                pref.onChangeListener?.javaClass?.classLoader === loader ||
                pref.onClickListener?.javaClass?.classLoader === loader
        }
    }

    private fun capturePreferenceEpoch(sourceId: Long): Pair<Long, Long> =
        synchronized(preferenceCacheLock) {
            globalPreferenceEpoch to (preferenceEpochs[sourceId] ?: 0L)
        }

    private fun publishPreferenceScreen(
        sourceId: Long,
        screen: PreferenceScreen,
        startEpoch: Pair<Long, Long>,
    ): Boolean =
        synchronized(preferenceCacheLock) {
            val currentGlobal = globalPreferenceEpoch
            val currentSource = preferenceEpochs[sourceId] ?: 0L
            if (currentGlobal != startEpoch.first || currentSource != startEpoch.second) {
                return@synchronized false
            }
            preferenceScreenMap[sourceId] = screen
            true
        }

    /**
     *  Gets a source's PreferenceScreen, puts the result into [preferenceScreenMap]
     */
    suspend fun getSourcePreferences(sourceId: Long): List<PreferenceObject> =
        getSourcePreferencesRaw(sourceId).map {
            PreferenceObject(it::class.java.simpleName, it)
        }

    private suspend fun loadPreferenceScreen(sourceId: Long): PreferenceScreen? {
        val startEpoch = capturePreferenceEpoch(sourceId)
        val source = getSourceOrStub(sourceId)

        if (source is ConfigurableSource) {
            val sourceShardPreferences = source.sourcePreferences()

            val screen = PreferenceScreen(context)
            screen.sharedPreferences = sourceShardPreferences

            source.setupPreferenceScreen(screen)

            publishPreferenceScreen(sourceId, screen, startEpoch)

            return screen
        }
        return null
    }

    suspend fun getSourcePreferencesRaw(sourceId: Long): List<Preference> =
        loadPreferenceScreen(sourceId)?.preferences?.toList() ?: emptyList()

    data class SourcePreferenceChange(
        val position: Int,
        val value: String,
        val key: String? = null,
        val preferenceType: String? = null,
    )

    internal fun preferenceTypeMatches(
        preference: Preference,
        expectedType: String,
    ): Boolean {
        val trimmed = expectedType.trim()
        if (trimmed.isEmpty()) return false
        val actualSimpleName = preference::class.java.simpleName
        val actualCanonical =
            when (actualSimpleName) {
                "SwitchPreferenceCompat" -> "SwitchPreference"
                else -> actualSimpleName
            }
        return trimmed.equals(actualSimpleName, ignoreCase = true) ||
            trimmed.equals(actualCanonical, ignoreCase = true)
    }

    private val jsonMapper: JsonMapper by injectLazy()

    fun setSourcePreference(
        sourceId: Long,
        position: Int,
        value: String,
        expectedKey: String? = null,
        expectedType: String? = null,
        getValue: (Preference) -> Any = { pref ->
            when (pref.defaultValueType) {
                "String" -> value
                "Boolean" -> value.toBoolean()
                "Set<String>" -> jsonMapper.fromJsonString<List<String>>(value).toSet()
                else -> throw RuntimeException("Unsupported type conversion")
            }
        },
    ) {
        val screen =
            preferenceScreenMap[sourceId]
                ?: kotlinx.coroutines.runBlocking { loadPreferenceScreen(sourceId) }
                ?: throw IllegalArgumentException("Source $sourceId is not configurable")

        val preferences = screen.preferences.toList()
        if (position !in preferences.indices) {
            throw IllegalArgumentException(
                "Preference position $position is out of bounds (0..${preferences.lastIndex}) for source $sourceId",
            )
        }

        val pref = preferences[position]

        if (expectedKey != null && pref.key != expectedKey) {
            throw IllegalArgumentException(
                "Preference key mismatch at position $position for source $sourceId: expected '$expectedKey' but found '${pref.key}'",
            )
        }

        if (expectedType != null && !preferenceTypeMatches(pref, expectedType)) {
            throw IllegalArgumentException(
                "Preference type mismatch at position $position for source $sourceId: expected '$expectedType' but found '${pref::class.java.simpleName}'",
            )
        }

        if (!pref.isEnabled) {
            return
        }

        val newValue = getValue(pref)

        // Match AndroidX Preference contract: invoke listener before persisting;
        // if it returns false (e.g. validation failure, "reset" shortcut, or
        // credential login that clears plaintext password), do not overwrite storage.
        val shouldSave = pref.callChangeListener(newValue)
        if (shouldSave) {
            pref.saveNewValue(newValue)
        }

        // must reload the source because a preference was changed
        unregisterSource(sourceId)
    }

    fun getSourcesMetaMaps(
        userId: Int,
        ids: List<Long>,
    ): Map<Long, Map<String, String>> =
        transaction {
            SourceMetaTable
                .selectAll()
                .where { SourceMetaTable.user eq userId and (SourceMetaTable.ref inList ids) }
                .groupBy { it[SourceMetaTable.ref] }
                .mapValues { it.value.associate { it[SourceMetaTable.key] to it[SourceMetaTable.value] } }
                .withDefault { emptyMap() }
        }

    fun modifyMeta(
        userId: Int,
        sourceId: Long,
        key: String,
        value: String,
    ) {
        modifySourceMetas(userId, mapOf(sourceId to mapOf(key to value)))
    }

    fun modifySourceMetas(
        userId: Int,
        metaBySourceIds: Map<Long, Map<String, String>>,
    ) {
        transaction {
            val sourceIds = metaBySourceIds.keys
            val metaKeys = metaBySourceIds.flatMap { it.value.keys }

            val dbMetaBySourceId =
                SourceMetaTable
                    .selectAll()
                    .where {
                        (SourceMetaTable.ref inList sourceIds) and (SourceMetaTable.key inList metaKeys) and
                            (SourceMetaTable.user eq userId)
                    }.groupBy { it[SourceMetaTable.ref] }

            val existingMetaByMetaId =
                sourceIds.flatMap { sourceId ->
                    val metaByKey = dbMetaBySourceId[sourceId].orEmpty().associateBy { it[SourceMetaTable.key] }
                    val existingMetas = metaBySourceIds[sourceId].orEmpty().filter { (key) -> key in metaByKey.keys }

                    existingMetas.map { entry ->
                        val metaId = metaByKey[entry.key]!![SourceMetaTable.id].value

                        metaId to entry
                    }
                }

            val newMetaBySourceId =
                sourceIds.flatMap { sourceId ->
                    val metaByKey = dbMetaBySourceId[sourceId].orEmpty().associateBy { it[SourceMetaTable.key] }

                    metaBySourceIds[sourceId]
                        .orEmpty()
                        .filter { entry -> entry.key !in metaByKey.keys }
                        .map { entry -> sourceId to entry }
                }

            if (existingMetaByMetaId.isNotEmpty()) {
                BatchUpdateStatement(SourceMetaTable)
                    .apply {
                        existingMetaByMetaId.forEach { (metaId, entry) ->
                            addBatch(EntityID(metaId, SourceMetaTable))
                            this[SourceMetaTable.value] = entry.value
                        }
                    }.toExecutable()
                    .execute(this@transaction)
            }

            if (newMetaBySourceId.isNotEmpty()) {
                SourceMetaTable.batchInsert(newMetaBySourceId) { (sourceId, entry) ->
                    this[SourceMetaTable.ref] = sourceId
                    this[SourceMetaTable.key] = entry.key
                    this[SourceMetaTable.value] = entry.value
                    this[SourceMetaTable.user] = userId
                }
            }
        }
    }
}
