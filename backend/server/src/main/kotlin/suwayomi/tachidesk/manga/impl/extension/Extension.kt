package suwayomi.tachidesk.manga.impl.extension

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import android.app.Application
import android.content.Context
import android.content.pm.PackageInfo
import eu.kanade.tachiyomi.network.GET
import eu.kanade.tachiyomi.network.HttpException
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.network.awaitSuccess
import eu.kanade.tachiyomi.source.local.LocalSource
import eu.kanade.tachiyomi.source.online.HttpSource
import io.github.oshai.kotlinlogging.KotlinLogging
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import net.dongliu.apk.parser.ApkFile
import net.dongliu.apk.parser.bean.Icon
import okhttp3.CacheControl
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.apache.commons.compress.archivers.zip.ZipFile
import org.jetbrains.exposed.v1.core.ResultRow
import org.jetbrains.exposed.v1.core.and
import org.jetbrains.exposed.v1.core.dao.id.EntityID
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.core.inList
import org.jetbrains.exposed.v1.core.neq
import org.jetbrains.exposed.v1.core.statements.BatchUpdateStatement
import org.jetbrains.exposed.v1.jdbc.batchInsert
import org.jetbrains.exposed.v1.jdbc.batchUpsert
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.select
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.statements.toExecutable
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.jetbrains.exposed.v1.jdbc.update
import org.jetbrains.exposed.v1.jdbc.upsert
import suwayomi.tachidesk.manga.impl.util.AndroidManifestParser
import suwayomi.tachidesk.manga.impl.util.PackageTools
import suwayomi.tachidesk.manga.impl.util.PackageTools.EXTENSION_FEATURE
import suwayomi.tachidesk.manga.impl.util.PackageTools.LIB_VERSION_MAX
import suwayomi.tachidesk.manga.impl.util.PackageTools.LIB_VERSION_MIN
import suwayomi.tachidesk.manga.impl.util.PackageTools.METADATA_CONTENT_WARNING
import suwayomi.tachidesk.manga.impl.util.PackageTools.METADATA_EXTENSION_LIB
import suwayomi.tachidesk.manga.impl.util.PackageTools.METADATA_NAME
import suwayomi.tachidesk.manga.impl.util.PackageTools.METADATA_NSFW
import suwayomi.tachidesk.manga.impl.util.PackageTools.METADATA_SOURCE_CLASS
import suwayomi.tachidesk.manga.impl.util.PackageTools.getPackageInfo
import suwayomi.tachidesk.manga.impl.util.ResourceArscIconParser
import suwayomi.tachidesk.manga.impl.util.network.await
import suwayomi.tachidesk.manga.impl.util.source.GetSource
import suwayomi.tachidesk.manga.impl.util.storage.ImageResponse.clearCachedImage
import suwayomi.tachidesk.manga.impl.util.storage.ImageResponse.getImageResponse
import suwayomi.tachidesk.manga.impl.util.storage.ImageResponse.saveImage
import suwayomi.tachidesk.manga.model.table.ExtensionTable
import suwayomi.tachidesk.manga.model.table.SourceTable
import suwayomi.tachidesk.manga.model.table.StubSourceTable
import suwayomi.tachidesk.server.ApplicationDirs
import suwayomi.tachidesk.server.database.dbSuspendTransaction
import suwayomi.tachidesk.server.database.dbTransaction
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import uy.kohesive.injekt.injectLazy
import java.io.InputStream
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.REPLACE_EXISTING
import java.util.concurrent.ConcurrentHashMap
import kotlin.io.path.Path
import kotlin.io.path.absolutePathString
import kotlin.io.path.copyTo
import kotlin.io.path.createDirectories
import kotlin.io.path.deleteIfExists
import kotlin.io.path.div
import kotlin.io.path.exists
import kotlin.io.path.isRegularFile
import kotlin.io.path.name
import kotlin.io.path.nameWithoutExtension
import kotlin.io.path.outputStream

object Extension {
    private val logger = KotlinLogging.logger {}
    private val applicationDirs: ApplicationDirs by injectLazy()
    private val changes = Mutex()
    private const val RUNTIME_PACKAGE = "keiyoushi.runtime"
    private const val RUNTIME_FACTORY = "keiyoushi.runtime.host.RuntimeFactory"
    private const val RUNTIME_REGISTRY = "keiyoushi.runtime.v1"

    // This factory registers modules in System properties and deliberately exposes no manga sources.
    // Normal lazy loading by source ID can therefore never initialize it after a restart.
    internal suspend fun loadInstalledRuntime() {
        val name = transaction {
            ExtensionTable.select(ExtensionTable.apkName)
                .where {
                    (ExtensionTable.pkgName eq RUNTIME_PACKAGE) and
                        (ExtensionTable.classFQName eq RUNTIME_FACTORY) and (ExtensionTable.isInstalled eq true)
                }.firstOrNull()?.get(ExtensionTable.apkName)
        } ?: return
        try {
            PackageTools.loadExtensionSources(getJarPath(name), RUNTIME_FACTORY)
        } catch (e: Exception) {
            if (e is kotlin.coroutines.cancellation.CancellationException) throw e
            logger.warn(e) { "Could not initialize $RUNTIME_PACKAGE" }
        } catch (e: LinkageError) {
            logger.warn(e) {
                "Incompatible $RUNTIME_PACKAGE (jar='$name', class='$RUNTIME_FACTORY'): ${e::class.java.simpleName}: ${e.message}"
            }
        }
    }

    suspend fun installExtension(
        pkgName: String,
        isUpdate: Boolean = false,
    ): String {
        logger.debug { "Installing $pkgName" }
        val extension =
            transaction {
                ExtensionTable
                    .select(ExtensionTable.apkUrl, ExtensionTable.jarUrl)
                    .where { ExtensionTable.pkgName eq pkgName }
                    .firstOrNull()
            } ?: throw NullPointerException("Could not find extension for $pkgName")
        val jarUrl = extension[ExtensionTable.jarUrl]?.takeIf { it.isNotBlank() }
        val apkUrl = extension[ExtensionTable.apkUrl]?.takeIf { it.isNotBlank() }

        suspend fun fetch(url: String) = network.client.newCall(GET(url, cache = CacheControl.FORCE_NETWORK)).awaitSuccess()

        val jarResponse = jarUrl?.let {
            try {
                fetch(it)
            } catch (error: HttpException) {
                if (apkUrl == null || (error.code != 404 && error.code != 410)) throw error
                logger.debug { "JAR unavailable for $pkgName, converting APK instead" }
                null
            }
        }
        val downloadUrl = if (jarResponse != null) checkNotNull(jarUrl) else requireNotNull(apkUrl) { "Missing extension URL for $pkgName" }
        return (jarResponse ?: fetch(downloadUrl)).use { response ->
            val suffix = if (jarResponse == null) ".apk" else ".jar"
            val name = downloadUrl.toHttpUrl().pathSegments.last()
                .takeIf { it.endsWith(suffix, ignoreCase = true) && ExtensionJar.isFileName(it) }
                ?: "$pkgName$suffix"
            installStream(response.body.byteStream(), name, expectedPackage = pkgName, isUpdate = isUpdate) { it.pkgName }
        }
    }

    suspend fun installExternalExtension(
        inputStream: InputStream,
        extensionName: String,
    ): String = installStream(inputStream, extensionName) { it.pkgName }

    internal suspend fun <T> convertAndInstallApkAsJar(
        inputStream: InputStream,
        extensionName: String,
        result: (InstalledJar) -> T,
    ): T = installStream(inputStream, extensionName, apkOnly = true, result = result)

    private suspend fun <T> installStream(
        inputStream: InputStream,
        extensionName: String,
        apkOnly: Boolean = false,
        expectedPackage: String? = null,
        isUpdate: Boolean = false,
        result: (InstalledJar) -> T,
    ): T = inputStream.use { input ->
        val isApk = extensionName.endsWith(".apk", ignoreCase = true)
        require(ExtensionJar.isFileName(extensionName) && (isApk || (!apkOnly && extensionName.endsWith(".jar", ignoreCase = true)))) {
            if (apkOnly) "Expected an APK upload" else "Expected an APK or JAR upload"
        }
        val dir = Files.createTempDirectory(Path(applicationDirs.tempRoot).createDirectories(), "extension-")
        val file = dir / extensionName
        try {
            file.outputStream().buffered().use { input.copyTo(it) }
            val pkg = if (isApk) {
                ExtensionPackage.Apk(file, getPackageInfo(file))
            } else {
                ExtensionPackage.Jar(file, extractAndParseAndroidManifest(file))
            }
            require(expectedPackage == null || pkg.metadata.packageName == expectedPackage) {
                "Downloaded package does not match $expectedPackage"
            }
            changes.withLock { result(installLocked(pkg, isExternal = expectedPackage == null, isUpdate = isUpdate)) }
        } finally {
            file.deleteIfExists()
            dir.deleteIfExists()
        }
    }

    internal data class InstalledJar(
        val pkgName: String,
        val jar: Path,
        val sourceCount: Int,
        val diagnostics: List<String>,
    )

    sealed class ExtensionPackage {
        abstract val file: Path
        abstract val metadata: PackageMetadata

        class Apk(
            override val file: Path,
            val packageInfo: PackageInfo,
        ) : ExtensionPackage() {
            override val metadata =
                PackageMetadata(
                    packageName = packageInfo.packageName,
                    versionName = packageInfo.versionName,
                    versionCode = packageInfo.versionCode,
                    reqFeatures = packageInfo.reqFeatures.orEmpty().map { it.name },
                    metaData = MetadataProvider.FromPackageInfo(packageInfo.applicationInfo.metaData),
                    label = packageInfo.applicationInfo.nonLocalizedLabel?.toString(),
                )
        }

        class Jar(
            override val file: Path,
            val manifest: AndroidManifestParser.AndroidManifest,
        ) : ExtensionPackage() {
            override val metadata =
                PackageMetadata(
                    packageName = manifest.packageName,
                    versionName = requireNotNull(manifest.versionName) { "Missing android:versionName in AndroidManifest.xml" },
                    versionCode = requireNotNull(manifest.versionCode) { "Missing android:versionCode in AndroidManifest.xml" },
                    reqFeatures = manifest.usesFeatures.mapNotNull { it.name },
                    metaData = MetadataProvider.FromManifest(manifest.application?.metaData.orEmpty()),
                    label = manifest.application?.label,
                )
        }
    }

    data class PackageMetadata(
        val packageName: String,
        val versionName: String,
        val versionCode: Int,
        val reqFeatures: List<String>,
        val metaData: MetadataProvider,
        val label: String?,
    )

    sealed interface MetadataProvider {
        fun getString(key: String): String?

        fun getInt(key: String): Int

        class FromPackageInfo(
            private val bundle: android.os.Bundle,
        ) : MetadataProvider {
            override fun getString(key: String): String? = bundle.getString(key)

            override fun getInt(key: String): Int =
                when (val value = bundle.get(key)) {
                    is Int -> value
                    is String -> value.toIntOrNull() ?: 0
                    else -> 0
                }
        }

        class FromManifest(
            private val list: List<AndroidManifestParser.MetaData>,
        ) : MetadataProvider {
            override fun getString(key: String): String? =
                list.find { it.name == key }?.value?.let(PackageTools::decodeValue)

            override fun getInt(key: String): Int = getString(key)?.toIntOrNull() ?: 0
        }
    }

    internal fun getJarPath(apkName: String): Path {
        require(ExtensionJar.isFileName(apkName)) { "Invalid extension filename" }
        val root = Path(applicationDirs.extensionsRoot).toAbsolutePath().normalize()
        val jar = root.resolve(apkName.substringBeforeLast('.') + ".jar").normalize()
        require(jar.parent == root) { "Extension path escapes extensions root" }
        return jar
    }

    private fun getJarPath(extension: ResultRow): Path {
        val apkName =
            extension[ExtensionTable.apkName] ?: throw NullPointerException("Missing ${extension[ExtensionTable.pkgName]} apkName")
        return getJarPath(apkName)
    }

    internal suspend fun <T> withInstalledJar(pkgName: String, block: (Path) -> T): T = changes.withLock {
        val apkName = transaction {
            ExtensionTable
                .select(ExtensionTable.apkName)
                .where { (ExtensionTable.pkgName eq pkgName) and (ExtensionTable.isInstalled eq true) }
                .firstOrNull()
                ?.get(ExtensionTable.apkName)
        }
        val path = getJarPath(requireNotNull(apkName) { "Extension is not installed" })
        require(path.isRegularFile(NOFOLLOW_LINKS)) { "Installed extension JAR is missing" }
        block(path)
    }

    internal suspend fun jarDownload(fileName: String): InputStream = changes.withLock {
        require(fileName.endsWith(".jar") && ExtensionJar.isFileName(fileName)) { "Invalid extension JAR filename" }
        val stem = fileName.removeSuffix(".jar")
        val isInstalled = transaction {
            ExtensionTable
                .select(ExtensionTable.id)
                .where {
                    (ExtensionTable.isInstalled eq true) and
                        (ExtensionTable.apkName inList listOf("$stem.apk", "$stem.jar"))
                }.any()
        }
        val path = getJarPath(fileName)
        if (!isInstalled || !path.isRegularFile(NOFOLLOW_LINKS)) {
            throw NoSuchElementException("Installed extension JAR is missing")
        }
        Files.newInputStream(path, NOFOLLOW_LINKS)
    }

    private fun unload(
        apkName: String,
        sources: List<Long> = emptyList(),
    ) {
        val jarPath = getJarPath(apkName)

        // invalidate JAR epoch and clear all loaded sources
        GetSource.invalidateJar(jarPath, sources)

        release(jarPath)
    }

    private fun release(jarPath: Path): Boolean {
        val loader = PackageTools.jarLoaderMap.remove(jarPath.absolutePathString())
        GetSource.invalidateJar(jarPath, loader = loader)
        if (loader == null) return false
        var removedRuntime = false
        val properties = System.getProperties()
        synchronized(properties) {
            val registry = properties[RUNTIME_REGISTRY] as? Map<*, *>
            val entries = registry?.get("entries") as? Map<*, *>
            if (entries?.values?.any { it?.javaClass?.classLoader === loader } == true) {
                properties.remove(RUNTIME_REGISTRY)
                removedRuntime = true
            }
        }
        loader.close()
        return removedRuntime
    }

    private fun unload(
        extension: ResultRow,
        sources: List<Long>,
    ) {
        val pkgName = extension[ExtensionTable.pkgName]
        val apkName = extension[ExtensionTable.apkName] ?: throw NullPointerException("Missing $pkgName apkName")

        unload(apkName, sources)
    }

    private suspend fun installLocked(
        extPackage: ExtensionPackage,
        isExternal: Boolean,
        isUpdate: Boolean,
    ): InstalledJar {
        val metadata = extPackage.metadata
        val pkgName = metadata.packageName
        require(ExtensionJar.isFileName(pkgName)) { "Invalid extension package name" }
        val data = metadata.metaData

        val extension = transaction {
            ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkgName }.firstOrNull()
        }
        val oldJar = extension?.get(ExtensionTable.apkName)?.let(::getJarPath)
        val isInstalled = extension?.get(ExtensionTable.isInstalled) == true
        val isExternalUpdate = isExternal && metadata.versionCode > (extension?.get(ExtensionTable.versionCode) ?: -1)
        val isMissingJar = oldJar?.exists(NOFOLLOW_LINKS) != true
        check(!isInstalled || isExternalUpdate || isUpdate || isMissingJar) {
            "Extension \"$pkgName (v${metadata.versionName})\" already installed"
        }

        require(EXTENSION_FEATURE in metadata.reqFeatures) { "This file is not a Tachiyomi extension" }
        val extensionLibVersion = data.getString(METADATA_EXTENSION_LIB)?.takeUnless { it == "0" }
            ?: metadata.versionName.substringBeforeLast('.')
        require(extensionLibVersion.toDouble() in LIB_VERSION_MIN..LIB_VERSION_MAX) {
            "Lib version is $extensionLibVersion, while only versions $LIB_VERSION_MIN to $LIB_VERSION_MAX are allowed"
        }
        val contentWarning = data.getInt(METADATA_CONTENT_WARNING).takeUnless { it == 0 }
            ?: data.getInt(METADATA_NSFW)
        val entry = requireNotNull(data.getString(METADATA_SOURCE_CLASS) ?: data.getString(PackageTools.METADATA_SOURCE_FACTORY)) {
            "Missing extension entry point"
        }.trim()
        val className = if (entry.startsWith(".")) pkgName + entry else entry
        val extensionName = data.getString(METADATA_NAME)
            ?: metadata.label?.substringAfter("Tachiyomi: ")
            ?: error("Could not resolve extension name")

        val stem = extPackage.file.nameWithoutExtension
        val apkName = if (isExternal || stem.contains(metadata.versionName)) {
            "$stem.apk"
        } else {
            "$stem-v${metadata.versionName}.apk"
        }
        val jar = getJarPath(apkName)
        val nameInUse = transaction {
            ExtensionTable
                .select(ExtensionTable.apkName)
                .where { (ExtensionTable.isInstalled eq true) and (ExtensionTable.pkgName neq pkgName) }
                .any { it[ExtensionTable.apkName].equals(apkName, ignoreCase = true) }
        }
        check(!nameInUse) { "Extension filename is already in use: ${jar.name}" }

        val staged = Files.createTempFile(jar.parent, "extension-", ".jar")
        try {
            val diagnostics = when (extPackage) {
                is ExtensionPackage.Apk -> {
                    PackageTools.dex2jar(extPackage.file, staged).also {
                        ExtensionJar.copyApkResources(extPackage.file, staged)
                    }
                }

                is ExtensionPackage.Jar -> {
                    extPackage.file.copyTo(staged, overwrite = true)
                    emptyList()
                }
            }

            return PackageTools.blockJarUsageWhile(listOfNotNull(oldJar, jar).distinct()) { loadSources ->
                val backup = if (jar.exists(NOFOLLOW_LINKS)) {
                    Files.createTempFile(jar.parent, "extension-backup-", ".tmp").also {
                        try {
                            Files.copy(jar, it, java.nio.file.StandardCopyOption.REPLACE_EXISTING, NOFOLLOW_LINKS)
                        } catch (e: Throwable) {
                            it.deleteIfExists()
                            throw e
                        }
                    }
                } else {
                    null
                }
                val wasInstalledRuntime =
                    isInstalled &&
                        pkgName == RUNTIME_PACKAGE &&
                        extension[ExtensionTable.classFQName] == RUNTIME_FACTORY
                val releasedRuntime = release(jar)
                val installed = try {
                    moveReplacing(staged, jar)
                    val loadedSources = sources(loadSources(jar, className))
                    require(loadedSources.isNotEmpty() || (pkgName == RUNTIME_PACKAGE && className == RUNTIME_FACTORY)) {
                        "Extension did not load any sources"
                    }
                    dbSuspendTransaction {
                        setupJar(
                            httpSources = loadedSources,
                            className = className,
                            extensionName = extensionName,
                            extensionLibVersion = extensionLibVersion,
                            apkName = apkName,
                            pkgName = pkgName,
                            versionName = metadata.versionName,
                            versionCode = metadata.versionCode,
                            contentWarning = contentWarning,
                        )
                    }
                    InstalledJar(pkgName, jar, loadedSources.size, diagnostics)
                } catch (e: Throwable) {
                    val failedReleaseRemovedRuntime = release(jar)
                    var restoredFile = false
                    if (backup != null) {
                        moveReplacing(backup, jar)
                        restoredFile = true
                    } else if (!staged.exists()) {
                        jar.deleteIfExists()
                    }
                    val restoreTarget =
                        when {
                            restoredFile && (releasedRuntime || (wasInstalledRuntime && oldJar == jar && className == RUNTIME_FACTORY)) -> jar
                            failedReleaseRemovedRuntime && wasInstalledRuntime && oldJar != null && oldJar != jar && oldJar.exists(NOFOLLOW_LINKS) -> oldJar
                            else -> null
                        }
                    if (restoreTarget != null) {
                        try {
                            loadSources(restoreTarget, RUNTIME_FACTORY)
                        } catch (restoreError: Throwable) {
                            if (restoreError is CancellationException || restoreError is VirtualMachineError) throw restoreError
                            logger.error(restoreError) {
                                "Failed to re-initialize rolled-back $RUNTIME_PACKAGE from $restoreTarget; server restart is required"
                            }
                            e.addSuppressed(
                                IllegalStateException(
                                    "Failed to re-initialize rolled-back $RUNTIME_PACKAGE from ${restoreTarget.name}; server restart is required",
                                    restoreError,
                                ),
                            )
                        }
                    }
                    throw e
                }
                backup?.let(::tryToDeleteFile)
                if (isInstalled && oldJar != null && oldJar != jar) {
                    release(oldJar)
                    tryToDeleteFile(oldJar)
                }
                removeDeletionOnStartupRequest(jar)
                cacheInstalledIcon(extPackage, jar)
                installed
            }
        } finally {
            staged.deleteIfExists()
        }
    }

    private fun cacheInstalledIcon(pkg: ExtensionPackage, jar: Path) {
        val pkgName = pkg.metadata.packageName
        try {
            val apkIcon = if (pkg is ExtensionPackage.Apk) apkIcon(pkg.file) else null
            if (apkIcon != null) {
                cacheIcon(pkgName, apkIcon.inputStream())
            } else {
                ZipFile.builder().setPath(jar).get().use { zip ->
                    if (zip.getEntry("resources.arsc") != null) {
                        ResourceArscIconParser.extractIcon(zip).use { cacheIcon(pkgName, it) }
                    }
                }
            }
        } catch (e: Exception) {
            logger.warn(e) { "Failed to extract icon for $pkgName" }
        }
    }

    private fun sources(main: Any): List<HttpSource> = GetSource.validateHttpSources(main)

    private fun setupJar(
        httpSources: List<HttpSource>,
        className: String,
        extensionName: String,
        extensionLibVersion: String,
        apkName: String,
        pkgName: String,
        versionName: String,
        versionCode: Int,
        contentWarning: Int,
    ) {
        val langs = httpSources.map { it.lang }.toSet()
        val extensionLang =
            when (langs.size) {
                0 -> ""
                1 -> langs.first()
                else -> "all"
            }

        dbTransaction {
            ExtensionTable.upsert(keys = arrayOf(ExtensionTable.pkgName)) {
                it[this.apkName] = apkName
                it[name] = extensionName
                it[this.pkgName] = pkgName
                it[this.versionName] = versionName
                it[this.versionCode] = versionCode.toLong()
                it[extensionLib] = extensionLibVersion
                it[lang] = extensionLang
                it[this.contentWarning] = contentWarning
                it[this.isInstalled] = true
                it[this.hasUpdate] = false
                it[this.classFQName] = className
            }

            val extensionId =
                ExtensionTable
                    .select(
                        ExtensionTable.id,
                    ).where { ExtensionTable.pkgName eq pkgName }
                    .first()[ExtensionTable.id]
                    .value

            val dbSourceIds =
                SourceTable
                    .select(
                        SourceTable.id,
                    ).where { SourceTable.extension eq extensionId }
                    .map { it[SourceTable.id].value }
            dbSourceIds.forEach(GetSource::unregisterSource)
            val httpSourceIds = httpSources.map { it.id }.toSet()

            val (sourceIdsToUpdate, sourceIdsToDelete) = dbSourceIds.partition { it in httpSourceIds }
            val sourcesToInsert = httpSources.filterNot { sourceIdsToUpdate.contains(it.id) }

            SourceTable.deleteWhere { SourceTable.id inList sourceIdsToDelete }

            SourceTable.batchInsert(sourcesToInsert) {
                this[SourceTable.id] = it.id
                this[SourceTable.name] = it.name
                this[SourceTable.lang] = it.lang
                this[SourceTable.extension] = extensionId
                this[SourceTable.contentWarning] = contentWarning
            }

            if (sourceIdsToUpdate.isNotEmpty()) {
                BatchUpdateStatement(SourceTable)
                    .apply {
                        sourceIdsToUpdate.forEach { sourceId ->
                            addBatch(EntityID(sourceId, SourceTable))

                            val httpSource = httpSources.find { it.id == sourceId }!!

                            this[SourceTable.name] = httpSource.name
                            this[SourceTable.lang] = httpSource.lang
                            this[SourceTable.extension] = extensionId
                            this[SourceTable.contentWarning] = contentWarning
                        }
                    }.toExecutable()
                    .execute(this@dbTransaction)
            }

            StubSourceTable.batchUpsert(httpSources, StubSourceTable.id) {
                this[StubSourceTable.id] = it.id
                this[StubSourceTable.name] = it.name
                this[StubSourceTable.lang] = it.lang
            }
        }
    }

    private fun apkIcon(apkFile: Path): ByteArray? =
        runCatching {
            ApkFile(apkFile.toFile()).use { apk ->
                apk.allIcons.filterIsInstance<Icon>().maxByOrNull { it.density }?.data
            }
        }.onFailure { logger.warn(it) { "Could not extract APK icon" } }.getOrNull()

    private fun cacheIcon(
        pkgName: String,
        inputStream: InputStream,
    ) {
        val iconCacheDir = Path(applicationDirs.extensionsRoot) / "icon"
        iconCacheDir.createDirectories()
        clearCachedImage(iconCacheDir.absolutePathString(), pkgName)
        saveImage("$iconCacheDir/$pkgName", inputStream, null)
    }

    private fun moveReplacing(
        source: Path,
        target: Path,
    ) {
        try {
            Files.move(source, target, ATOMIC_MOVE)
        } catch (_: AtomicMoveNotSupportedException) {
            Files.move(source, target, REPLACE_EXISTING)
        }
    }

    private fun extractAndParseAndroidManifest(jar: Path): AndroidManifestParser.AndroidManifest =
        ZipFile.builder().setPath(jar).get().use { jarZip ->
            val entry = requireNotNull(jarZip.getEntry("AndroidManifest.xml")) { "JAR is missing AndroidManifest.xml" }
            jarZip.getInputStream(entry).use {
                AndroidManifestParser.parse(it)
            }
        }

    private val network: NetworkHelper by injectLazy()

    private val filesToDeleteOnStartup = ConcurrentHashMap.newKeySet<String>()
    private val preferences = Injekt.get<Application>().getSharedPreferences(Extension.javaClass.name, Context.MODE_PRIVATE)
    private const val FILES_TO_DELETE = "files_to_delete"

    fun cleanupExtensionFiles() {
        logger.debug { "Cleanup extension files that could not be deleted during extension update/deinstallation" }
        val failedFileDeletions =
            preferences
                .getStringSet(FILES_TO_DELETE, emptySet())
                ?.filterNot {
                    runCatching { Path(it).deleteIfExists() }.getOrDefault(false)
                }.orEmpty()
        preferences.edit().putStringSet(FILES_TO_DELETE, failedFileDeletions.toSet()).apply()
    }

    private fun tryToDeleteFile(file: Path) {
        try {
            file.deleteIfExists()
        } catch (e: Exception) {
            logger.warn(e) { "Could not delete file $file, requesting deletion on startup" }
            filesToDeleteOnStartup.add(file.toRealPath().absolutePathString())
            preferences.edit().putStringSet(FILES_TO_DELETE, filesToDeleteOnStartup).apply()
        }
    }

    private fun removeDeletionOnStartupRequest(file: Path) {
        filesToDeleteOnStartup.remove(file.toRealPath().absolutePathString())
        preferences.edit().putStringSet(FILES_TO_DELETE, filesToDeleteOnStartup).apply()
    }

    suspend fun uninstallExtension(pkgName: String) = changes.withLock {
        logger.debug { "Uninstalling $pkgName" }

        val (installedApkName, sources) =
            transaction {
                val extensionRecord = ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkgName }.first()
                val extensionId = extensionRecord[ExtensionTable.id].value
                val installedApkName =
                    extensionRecord[ExtensionTable.apkName]
                        ?: throw NullPointerException("Missing $pkgName apkName")

                val sources = SourceTable.selectAll().where { SourceTable.extension eq extensionId }.map { it[SourceTable.id].value }

                SourceTable.deleteWhere { SourceTable.extension eq extensionId }

                if (
                    extensionRecord[ExtensionTable.isObsolete] ||
                    (extensionRecord[ExtensionTable.apkUrl] == null && extensionRecord[ExtensionTable.jarUrl] == null)
                ) {
                    ExtensionTable.deleteWhere { ExtensionTable.pkgName eq pkgName }
                } else {
                    ExtensionTable.update({ ExtensionTable.pkgName eq pkgName }) {
                        it[isInstalled] = false
                        it[hasUpdate] = false
                        it[apkName] = null
                    }
                }

                installedApkName to sources
            }

        val jarPath = getJarPath(installedApkName)
        PackageTools.blockJarUsageWhile(listOf(jarPath)) {
            unload(installedApkName, sources)
            tryToDeleteFile(jarPath)
        }
    }

    suspend fun updateExtension(pkgName: String): String {
        val targetExtension =
            checkNotNull(ExtensionsList.updateMap[pkgName]) {
                "Extension update information for \"$pkgName\" missing. Refetch the extensions"
            }

        logger.debug { "Updating $pkgName to ${targetExtension.versionName}" }

        val result = installExtension(pkgName, true)

        ExtensionsList.updateMap.remove(pkgName)

        return result
    }

    suspend fun getExtensionIcon(pkgName: String): Pair<InputStream, String> {
        val cacheSaveDir = "${applicationDirs.extensionsRoot}/icon"

        if (pkgName == LocalSource::class.java.`package`.name) {
            return getImageResponse(cacheSaveDir, "localSource") {
                network.client
                    .newCall(GET("", cache = CacheControl.FORCE_NETWORK))
                    .await()
            }
        }

        val iconUrl =
            transaction { ExtensionTable.selectAll().where { ExtensionTable.pkgName eq pkgName }.first() }[ExtensionTable.iconUrl]

        return getImageResponse(cacheSaveDir, pkgName) {
            network.client
                .newCall(
                    GET(iconUrl, cache = CacheControl.FORCE_NETWORK),
                ).await()
        }
    }

    fun proxyExtensionIconUrl(pkgName: String): String = "/api/v1/extension/icon/$pkgName"
}
