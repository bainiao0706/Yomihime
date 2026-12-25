package suwayomi.tachidesk.manga.impl.download

/*
 * Copyright (C) Contributors to the Suwayomi project
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

import io.github.oshai.kotlinlogging.KotlinLogging
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import suwayomi.tachidesk.server.ApplicationDirs
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import xyz.nulldev.androidcompat.util.SafePath
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.Paths
import java.nio.file.StandardCopyOption
import java.util.Properties
import java.util.regex.Pattern

/**
 * Configures download folder hierarchy, custom naming/path templates, and optional ComicInfo.xml output.
 *
 * All segments produced from switches or templates are sanitized with [SafePath.buildValidFilename]
 * and checked to never escape the downloads root.
 */
object DownloadPathSettings {
    private val logger = KotlinLogging.logger {}

    internal const val SETTINGS_FILE = "download-path-settings.properties"
    private const val PROP_CREATE_SOURCE_FOLDER = "createSourceFolder"
    private const val PROP_CREATE_MANGA_FOLDER = "createMangaFolder"
    private const val PROP_PATH_TEMPLATE = "pathTemplate"
    private const val PROP_INCLUDE_COMIC_INFO = "includeComicInfo"

    private val PLACEHOLDER_REGEX = Pattern.compile("\\{([a-zA-Z0-9_]+)\\}")
    private val WINDOWS_DRIVE_PREFIX = Regex("^[a-zA-Z]:")

    data class Policy(
        val createSourceFolder: Boolean = true,
        val createMangaFolder: Boolean = true,
        val pathTemplate: String = "",
        val includeComicInfo: Boolean = true,
    )

    data class Context(
        val sourceName: String,
        val sourceId: String = "",
        val mangaTitle: String,
        val mangaId: String = "",
        val author: String? = null,
        val chapterName: String = "",
        val chapterId: String = "",
        val chapterNumber: Float? = null,
        val scanlator: String? = null,
    )

    private val policyState = MutableStateFlow(Policy())
    val policyFlow = policyState.asStateFlow()

    @Volatile
    private var storageFileOverride: Path? = null

    fun currentPolicy(): Policy = policyState.value

    fun isCreateSourceFolder(): Boolean = policyState.value.createSourceFolder

    fun isCreateMangaFolder(): Boolean = policyState.value.createMangaFolder

    fun getPathTemplate(): String = policyState.value.pathTemplate

    fun isIncludeComicInfo(): Boolean = policyState.value.includeComicInfo

    fun configureStorageFile(path: Path?) {
        storageFileOverride = path
    }

    private fun resolveStorageFile(): Path? {
        storageFileOverride?.let { return it }
        val dataRoot = runCatching { Injekt.get<ApplicationDirs>().dataRoot }.getOrNull() ?: return null
        if (dataRoot.isBlank()) return null
        return Paths.get(dataRoot, SETTINGS_FILE)
    }

    fun updatePolicy(
        createSourceFolder: Boolean? = null,
        createMangaFolder: Boolean? = null,
        pathTemplate: String? = null,
        includeComicInfo: Boolean? = null,
    ): Policy {
        val current = policyState.value
        val next =
            Policy(
                createSourceFolder = createSourceFolder ?: current.createSourceFolder,
                createMangaFolder = createMangaFolder ?: current.createMangaFolder,
                pathTemplate = pathTemplate?.trim() ?: current.pathTemplate,
                includeComicInfo = includeComicInfo ?: current.includeComicInfo,
            )
        policyState.value = next
        saveSettings(next)
        return next
    }

    fun loadSettings() {
        val file = resolveStorageFile() ?: return
        if (!Files.exists(file)) return
        runCatching {
            val props = Properties()
            Files.newBufferedReader(file, StandardCharsets.UTF_8).use { props.load(it) }
            policyState.value =
                Policy(
                    createSourceFolder =
                        props.getProperty(PROP_CREATE_SOURCE_FOLDER)?.trim()?.toBooleanStrictOrNull() ?: true,
                    createMangaFolder =
                        props.getProperty(PROP_CREATE_MANGA_FOLDER)?.trim()?.toBooleanStrictOrNull() ?: true,
                    pathTemplate = props.getProperty(PROP_PATH_TEMPLATE)?.trim().orEmpty(),
                    includeComicInfo =
                        props.getProperty(PROP_INCLUDE_COMIC_INFO)?.trim()?.toBooleanStrictOrNull() ?: true,
                )
        }.onFailure { e ->
            logger.warn(e) { "Failed to load persisted download path settings from $file" }
        }
    }

    fun resetForTest() {
        storageFileOverride = null
        policyState.value = Policy()
    }

    private fun saveSettings(policy: Policy) {
        val file = resolveStorageFile() ?: return
        runCatching {
            file.parent?.let { Files.createDirectories(it) }
            val props =
                Properties().apply {
                    setProperty(PROP_CREATE_SOURCE_FOLDER, policy.createSourceFolder.toString())
                    setProperty(PROP_CREATE_MANGA_FOLDER, policy.createMangaFolder.toString())
                    setProperty(PROP_PATH_TEMPLATE, policy.pathTemplate)
                    setProperty(PROP_INCLUDE_COMIC_INFO, policy.includeComicInfo.toString())
                }
            val tmpFile = file.resolveSibling("${file.fileName}.tmp")
            Files.newBufferedWriter(tmpFile, StandardCharsets.UTF_8).use { writer ->
                props.store(writer, "Suwayomi download path and naming policy")
            }
            try {
                Files.move(tmpFile, file, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
            } catch (_: Exception) {
                Files.move(tmpFile, file, StandardCopyOption.REPLACE_EXISTING)
            }
        }.onFailure { e ->
            logger.warn(e) { "Failed to persist download path settings to $file" }
        }
    }

    fun renderRelativeMangaDir(
        context: Context,
        policy: Policy = currentPolicy(),
    ): String {
        val template = policy.pathTemplate.trim()
        if (template.isNotEmpty()) {
            val chapterSegments = renderTemplateSegments(template, context)
            if (chapterSegments.size >= 2) {
                return chapterSegments.dropLast(1).joinToString("/")
            }
            // Flat template: place archives/temp files directly under downloads root
            return ""
        }
        return buildDefaultMangaSegments(context, policy).joinToString("/")
    }

    fun renderRelativeChapterPath(
        context: Context,
        policy: Policy = currentPolicy(),
    ): String {
        val template = policy.pathTemplate.trim()
        if (template.isNotEmpty()) {
            val rendered = renderTemplateSegments(template, context)
            if (rendered.isNotEmpty()) {
                return rendered.joinToString("/")
            }
            logger.warn { "Download path template '$template' produced empty path; falling back to default naming" }
        }
        val segments = buildDefaultMangaSegments(context, policy).toMutableList()
        val chapterName = defaultChapterSegment(context, policy)
        segments.add(chapterName)
        return segments.joinToString("/")
    }

    fun previewSamplePath(policy: Policy = currentPolicy()): String =
        renderRelativeChapterPath(
            context =
                Context(
                    sourceName = "ExampleSource",
                    sourceId = "123456",
                    mangaTitle = "示例漫画",
                    mangaId = "42",
                    author = "示例作者",
                    chapterName = "第12话",
                    chapterId = "108",
                    chapterNumber = 12f,
                    scanlator = "汉化组",
                ),
            policy = policy,
        )

    private fun buildDefaultMangaSegments(
        context: Context,
        policy: Policy,
    ): List<String> {
        val segments = mutableListOf<String>()
        if (policy.createSourceFolder) {
            sanitizeSegment(context.sourceName)?.let(segments::add)
        }
        if (policy.createMangaFolder) {
            sanitizeSegment(context.mangaTitle)?.let(segments::add)
        }
        return segments
    }

    private fun defaultChapterSegment(
        context: Context,
        policy: Policy,
    ): String {
        val scanlator = context.scanlator?.trim().orEmpty()
        val baseTitle =
            if (scanlator.isNotEmpty()) {
                "${scanlator}_${context.chapterName}"
            } else {
                context.chapterName
            }
        // Avoid collisions across different manga when manga subfolder is disabled.
        val combined =
            if (!policy.createMangaFolder && context.mangaTitle.isNotBlank()) {
                "${context.mangaTitle} - $baseTitle"
            } else {
                baseTitle
            }
        return sanitizeSegment(combined)
            ?: sanitizeSegment("chapter_${context.chapterId.ifBlank { "unknown" }}")
            ?: "chapter"
    }

    private fun renderTemplateSegments(
        template: String,
        context: Context,
    ): List<String> {
        val normalizedTemplate = template.replace('\\', '/')
        val rawSegments = normalizedTemplate.split('/')
        val values = placeholderValues(context)
        val result = mutableListOf<String>()
        for (raw in rawSegments) {
            val trimmed = raw.trim()
            if (trimmed.isEmpty() || trimmed == "." || trimmed == "..") continue
            val substituted = substitutePlaceholders(trimmed, values)
            val withoutDrive = WINDOWS_DRIVE_PREFIX.replace(substituted, "")
            val sanitized = sanitizeSegment(withoutDrive) ?: continue
            result.add(sanitized)
        }
        return result
    }

    private fun substitutePlaceholders(
        segment: String,
        values: Map<String, String>,
    ): String {
        val matcher = PLACEHOLDER_REGEX.matcher(segment)
        val sb = StringBuffer()
        while (matcher.find()) {
            val key = matcher.group(1)
            val replacement = values[key] ?: ""
            matcher.appendReplacement(sb, java.util.regex.Matcher.quoteReplacement(replacement))
        }
        matcher.appendTail(sb)
        return sb.toString()
    }

    private fun placeholderValues(context: Context): Map<String, String> {
        val scanlator = context.scanlator?.trim().orEmpty()
        val chapterNumber =
            context.chapterNumber?.takeIf { it >= 0f }?.let { num ->
                if (num == num.toLong().toFloat()) num.toLong().toString() else num.toString()
            }.orEmpty()
        return mapOf(
            "source" to context.sourceName.trim(),
            "sourceId" to context.sourceId.trim(),
            "manga" to context.mangaTitle.trim(),
            "mangaId" to context.mangaId.trim(),
            "author" to context.author?.trim().orEmpty(),
            "chapter" to context.chapterName.trim(),
            "chapterId" to context.chapterId.trim(),
            "chapterNumber" to chapterNumber,
            "scanlator" to scanlator,
            "scanlatorPrefix" to if (scanlator.isNotEmpty()) "${scanlator}_" else "",
        )
    }

    private fun sanitizeSegment(raw: String): String? {
        val cleaned =
            SafePath
                .buildValidFilename(raw.replace('/', '_').replace('\\', '_'))
                .trim()
                .trim('.')
                .trim()
        if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") {
            return null
        }
        return cleaned
    }
}
