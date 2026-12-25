package suwayomi.tachidesk.manga.impl.util.source

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.SourceFactory
import eu.kanade.tachiyomi.source.online.HttpSource
import io.github.oshai.kotlinlogging.KotlinLogging
import kotlinx.coroutines.CancellationException
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import suwayomi.tachidesk.manga.impl.Source as SourceImpl
import suwayomi.tachidesk.manga.impl.extension.Extension
import suwayomi.tachidesk.manga.impl.util.PackageTools
import suwayomi.tachidesk.manga.model.table.ExtensionTable
import suwayomi.tachidesk.manga.model.table.SourceTable
import suwayomi.tachidesk.manga.model.table.StubSourceTable
import java.net.URLClassLoader
import java.nio.file.Path
import java.util.concurrent.ConcurrentHashMap
import kotlin.io.path.absolutePathString

object GetSource {
    private val logger = KotlinLogging.logger { }

    private val sourceCache = ConcurrentHashMap<Long, Source>()
    private val cacheLock = Any()
    private var globalEpoch = 0L
    private val sourceEpochs = HashMap<Long, Long>()
    private val jarEpochs = HashMap<String, Long>()

    @Volatile
    internal var beforeCachePublishHook: (suspend (sourceId: Long, jarPath: Path) -> Unit)? = null

    private data class InstalledSourceInfo(
        val apkName: String,
        val className: String,
        val jarPath: Path,
    )

    private data class LoadedJarAttempt(
        val jarPath: Path,
        val instance: Any,
        val expectedLoader: URLClassLoader,
        val startGlobalEpoch: Long,
        val startSourceEpoch: Long,
        val startJarEpoch: Long,
    )

    fun validateHttpSources(main: Any): List<HttpSource> =
        when (main) {
            is HttpSource -> listOf(main)
            is SourceFactory -> {
                val created = main.createSources()
                val invalid = created.filterNot { it is HttpSource }
                if (invalid.isNotEmpty()) {
                    val details =
                        invalid.joinToString(", ") { source ->
                            formatIncompatibleSource(source)
                        }
                    throw IllegalArgumentException(
                        "Extension SourceFactory ${main.javaClass.name} returned non-HttpSource source(s): $details",
                    )
                }
                created.map { it as HttpSource }
            }
            is Source -> {
                throw IllegalArgumentException(
                    "Unsupported non-HttpSource extension entry point: ${formatIncompatibleSource(main)}",
                )
            }
            else -> {
                throw IllegalArgumentException("Unknown extension entry point: ${main.javaClass.name}")
            }
        }

    private fun formatIncompatibleSource(source: Source): String {
        val idPart = runCatching { source.id }.getOrNull()?.let { "id=$it" }
        val namePart = runCatching { source.name }.getOrNull()?.let { "name=\"$it\"" }
        val meta = listOfNotNull(idPart, namePart).joinToString(", ")
        return if (meta.isEmpty()) source.javaClass.name else "${source.javaClass.name} ($meta)"
    }

    private fun readInstalledSourceInfo(sourceId: Long): InstalledSourceInfo? =
        transaction {
            val sourceRecord =
                SourceTable.selectAll().where { SourceTable.id eq sourceId }.firstOrNull()
                    ?: return@transaction null
            val extensionId = sourceRecord[SourceTable.extension]
            val extensionRecord =
                ExtensionTable.selectAll().where { ExtensionTable.id eq extensionId }.firstOrNull()
                    ?: return@transaction null
            if (!extensionRecord[ExtensionTable.isInstalled]) {
                return@transaction null
            }
            val apkName = extensionRecord[ExtensionTable.apkName] ?: return@transaction null
            val className = extensionRecord[ExtensionTable.classFQName]
            InstalledSourceInfo(
                apkName = apkName,
                className = className,
                jarPath = Extension.getJarPath(apkName),
            )
        }

    private suspend fun getSource(sourceId: Long): Source? {
        sourceCache[sourceId]?.let { return it }

        val initialInfo = readInstalledSourceInfo(sourceId) ?: return null

        val attempt =
            PackageTools.blockJarUsageWhile(listOf(initialInfo.jarPath)) {
                sourceCache[sourceId]?.let { return@blockJarUsageWhile null }
                val verifiedInfo = readInstalledSourceInfo(sourceId) ?: return@blockJarUsageWhile null
                if (verifiedInfo.apkName != initialInfo.apkName || verifiedInfo.className != initialInfo.className) {
                    return@blockJarUsageWhile null
                }

                val jarKey = verifiedInfo.jarPath.absolutePathString()
                val (startGlobalEpoch, startSourceEpoch, startJarEpoch) =
                    synchronized(cacheLock) {
                        Triple(
                            globalEpoch,
                            sourceEpochs[sourceId] ?: 0L,
                            jarEpochs[jarKey] ?: 0L,
                        )
                    }
                val (instance, expectedLoader) =
                    PackageTools.loadExtensionSourcesWithLoaderHeld(
                        verifiedInfo.jarPath,
                        verifiedInfo.className,
                    )
                LoadedJarAttempt(
                    jarPath = verifiedInfo.jarPath,
                    instance = instance,
                    expectedLoader = expectedLoader,
                    startGlobalEpoch = startGlobalEpoch,
                    startSourceEpoch = startSourceEpoch,
                    startJarEpoch = startJarEpoch,
                )
            } ?: return sourceCache[sourceId]

        val validatedSources = validateHttpSources(attempt.instance)
        beforeCachePublishHook?.invoke(sourceId, attempt.jarPath)

        val jarKey = attempt.jarPath.absolutePathString()
        return synchronized(cacheLock) {
            val stillValid =
                globalEpoch == attempt.startGlobalEpoch &&
                    (jarEpochs[jarKey] ?: 0L) == attempt.startJarEpoch &&
                    PackageTools.jarLoaderMap[jarKey] === attempt.expectedLoader &&
                    (sourceEpochs[sourceId] ?: 0L) == attempt.startSourceEpoch
            if (!stillValid) {
                return@synchronized null
            }
            validatedSources.forEach { src ->
                sourceCache.putIfAbsent(src.id, src)
            }
            sourceCache[sourceId]
        }
    }

    suspend fun getSourceOrNull(sourceId: Long): Source? =
        try {
            getSource(sourceId)
        } catch (e: CancellationException) {
            throw e
        } catch (e: LinkageError) {
            val info = runCatching { readInstalledSourceInfo(sourceId) }.getOrNull()
            logger.warn(e) {
                if (info != null) {
                    "getCatalogueSource($sourceId) failed to link class '${info.className}' from jar '${info.jarPath.fileName}' (${info.jarPath}): ${e::class.java.simpleName}: ${e.message}"
                } else {
                    "getCatalogueSource($sourceId) failed due to linkage error: ${e::class.java.simpleName}: ${e.message}"
                }
            }
            null
        } catch (e: Exception) {
            logger.warn(e) { "getCatalogueSource($sourceId) failed" }
            null
        }

    suspend fun getSourceOrStub(sourceId: Long): Source {
        getSourceOrNull(sourceId)?.let { return it }
        val stubRecord =
            transaction {
                StubSourceTable.selectAll().where { StubSourceTable.id eq sourceId }.firstOrNull()
            } ?: return StubSource(sourceId)
        return StubSource(sourceId, stubRecord[StubSourceTable.name], stubRecord[StubSourceTable.lang])
    }

    fun registerSource(sourcePair: Pair<Long, Source>) {
        synchronized(cacheLock) {
            sourceCache[sourcePair.first] = sourcePair.second
        }
    }

    fun unregisterSource(sourceId: Long) {
        synchronized(cacheLock) {
            sourceCache.remove(sourceId)
            sourceEpochs[sourceId] = (sourceEpochs[sourceId] ?: 0L) + 1L
        }
        SourceImpl.clearSourcePreferences(sourceId)
    }

    fun unregisterAllSources() {
        synchronized(cacheLock) {
            globalEpoch += 1L
            sourceCache.keys.filter { it != 0L }.forEach { id ->
                sourceCache.remove(id)
                sourceEpochs[id] = (sourceEpochs[id] ?: 0L) + 1L
            }
        }
        SourceImpl.clearAllSourcePreferences()
    }

    internal fun invalidateJar(
        jarPath: Path,
        sourceIds: Collection<Long> = emptyList(),
        loader: ClassLoader? = null,
    ) {
        val jarKey = jarPath.absolutePathString()
        val invalidatedIds = LinkedHashSet<Long>(sourceIds)
        synchronized(cacheLock) {
            jarEpochs[jarKey] = (jarEpochs[jarKey] ?: 0L) + 1L
            sourceIds.forEach { sourceId ->
                sourceCache.remove(sourceId)
                sourceEpochs[sourceId] = (sourceEpochs[sourceId] ?: 0L) + 1L
            }
            if (loader != null) {
                val matchingIds =
                    sourceCache.entries
                        .filter { (id, source) -> id != 0L && source.javaClass.classLoader === loader }
                        .map { it.key }
                matchingIds.forEach { sourceId ->
                    sourceCache.remove(sourceId)
                    sourceEpochs[sourceId] = (sourceEpochs[sourceId] ?: 0L) + 1L
                    invalidatedIds.add(sourceId)
                }
            }
        }
        invalidatedIds.forEach(SourceImpl::clearSourcePreferences)
        if (loader != null) {
            SourceImpl.clearPreferencesForClassLoader(loader)
        }
    }
}
