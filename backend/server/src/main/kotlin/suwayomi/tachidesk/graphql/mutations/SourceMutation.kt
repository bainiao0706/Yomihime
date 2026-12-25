@file:Suppress("RedundantNullableReturnType", "unused")

package suwayomi.tachidesk.graphql.mutations

import androidx.preference.CheckBoxPreference
import androidx.preference.EditTextPreference
import androidx.preference.ListPreference
import androidx.preference.MultiSelectListPreference
import androidx.preference.SwitchPreferenceCompat
import com.expediagroup.graphql.generator.annotations.GraphQLIgnore
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.source.online.HttpSource
import okhttp3.Cookie
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import org.jetbrains.exposed.v1.core.LikePattern
import org.jetbrains.exposed.v1.core.Op
import org.jetbrains.exposed.v1.core.and
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.core.inList
import org.jetbrains.exposed.v1.core.like
import org.jetbrains.exposed.v1.core.or
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.suspendTransaction
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import suwayomi.tachidesk.graphql.directives.RequireAuth
import suwayomi.tachidesk.graphql.directives.RequirePermissions
import suwayomi.tachidesk.graphql.types.FilterChange
import suwayomi.tachidesk.graphql.types.MangaType
import suwayomi.tachidesk.graphql.types.MetaInput
import suwayomi.tachidesk.graphql.types.Preference
import suwayomi.tachidesk.graphql.types.SourceCookieType
import suwayomi.tachidesk.graphql.types.SourceMetaType
import suwayomi.tachidesk.graphql.types.SourceType
import suwayomi.tachidesk.graphql.types.collectSourceCookiesFromUrls
import suwayomi.tachidesk.graphql.types.preferenceOf
import suwayomi.tachidesk.graphql.types.sourceCandidateHttpUrls
import suwayomi.tachidesk.graphql.types.updateFilterList
import suwayomi.tachidesk.manga.impl.MangaList.insertOrUpdate
import suwayomi.tachidesk.manga.impl.Source
import suwayomi.tachidesk.manga.impl.download.DownloadPathSettings
import suwayomi.tachidesk.manga.impl.util.source.GetSource
import suwayomi.tachidesk.manga.model.dataclass.ContentWarning
import suwayomi.tachidesk.manga.model.table.MangaTable
import suwayomi.tachidesk.manga.model.table.SourceMetaTable
import suwayomi.tachidesk.manga.model.table.SourceTable
import suwayomi.tachidesk.manga.model.table.getWithUserData
import suwayomi.tachidesk.server.JavalinSetup.future
import suwayomi.tachidesk.server.user.UserPermission
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import java.util.concurrent.CompletableFuture

class SourceMutation {
    data class SetSourceMetaInput(
        val clientMutationId: String? = null,
        val meta: SourceMetaType,
    )

    data class SetSourceMetaPayload(
        val clientMutationId: String?,
        val meta: SourceMetaType,
    )

    @RequireAuth
    fun setSourceMeta(
        @GraphQLIgnore
        userId: Int,
        input: SetSourceMetaInput,
    ): SetSourceMetaPayload? {
        val (clientMutationId, meta) = input

        Source.modifyMeta(userId, meta.sourceId, meta.key, meta.value)

        return SetSourceMetaPayload(clientMutationId, meta)
    }

    data class DeleteSourceMetaInput(
        val clientMutationId: String? = null,
        val sourceId: Long,
        val key: String,
    )

    data class DeleteSourceMetaPayload(
        val clientMutationId: String?,
        val meta: SourceMetaType?,
        val source: SourceType?,
    )

    @RequireAuth
    fun deleteSourceMeta(
        @GraphQLIgnore
        userId: Int,
        input: DeleteSourceMetaInput,
    ): CompletableFuture<DeleteSourceMetaPayload?> {
        val (clientMutationId, sourceId, key) = input

        return future {
            val (meta, source) =
                suspendTransaction {
                    val meta =
                        SourceMetaTable
                            .selectAll()
                            .where {
                                (SourceMetaTable.user eq userId) and
                                    (SourceMetaTable.ref eq sourceId) and
                                    (SourceMetaTable.key eq key)
                            }.firstOrNull()

                    SourceMetaTable.deleteWhere {
                        (SourceMetaTable.user eq userId) and
                            (SourceMetaTable.ref eq sourceId) and
                            (SourceMetaTable.key eq key)
                    }

                    val source =
                        SourceTable
                            .selectAll()
                            .where { SourceTable.id eq sourceId }
                            .firstOrNull()
                            ?.let { SourceType(it) }

                    if (meta != null) {
                        SourceMetaType(meta)
                    } else {
                        null
                    } to source
                }

            DeleteSourceMetaPayload(clientMutationId, meta, source)
        }
    }

    data class SetSourceMetasItem(
        val sourceIds: List<Long>,
        val metas: List<MetaInput>,
    )

    data class SetSourceMetasInput(
        val clientMutationId: String? = null,
        val items: List<SetSourceMetasItem>,
    )

    data class SetSourceMetasPayload(
        val clientMutationId: String?,
        val metas: List<SourceMetaType>,
        val sources: List<SourceType>,
    )

    @RequireAuth
    fun setSourceMetas(
        @GraphQLIgnore
        userId: Int,
        input: SetSourceMetasInput,
    ): CompletableFuture<SetSourceMetasPayload?> {
        val (clientMutationId, items) = input

        return future {
            val metaBySourceId =
                items
                    .flatMap { item ->
                        val metaMap = item.metas.associate { it.key to it.value }
                        item.sourceIds.map { sourceId -> sourceId to metaMap }
                    }.groupBy({ it.first }, { it.second })
                    .mapValues { (_, maps) -> maps.reduce { acc, map -> acc + map } }

            Source.modifySourceMetas(userId, metaBySourceId)

            val allSourceIds = metaBySourceId.keys
            val allMetaKeys = metaBySourceId.values.flatMap { it.keys }.distinct()

            val (updatedMetas, sources) =
                suspendTransaction {
                    val updatedMetas =
                        SourceMetaTable
                            .selectAll()
                            .where {
                                (SourceMetaTable.user eq userId) and (SourceMetaTable.ref inList allSourceIds) and
                                    (SourceMetaTable.key inList allMetaKeys)
                            }.map { SourceMetaType(it) }

                    val sources =
                        SourceTable
                            .selectAll()
                            .where { SourceTable.id inList allSourceIds }
                            .mapNotNull { SourceType(it) }
                            .distinctBy { it.id }

                    updatedMetas to sources
                }

            SetSourceMetasPayload(clientMutationId, updatedMetas, sources)
        }
    }

    data class DeleteSourceMetasItem(
        val sourceIds: List<Long>,
        val keys: List<String>? = null,
        val prefixes: List<String>? = null,
    )

    data class DeleteSourceMetasInput(
        val clientMutationId: String? = null,
        val items: List<DeleteSourceMetasItem>,
    )

    data class DeleteSourceMetasPayload(
        val clientMutationId: String?,
        val metas: List<SourceMetaType>,
        val sources: List<SourceType>,
    )

    @RequireAuth
    fun deleteSourceMetas(
        @GraphQLIgnore
        userId: Int,
        input: DeleteSourceMetasInput,
    ): CompletableFuture<DeleteSourceMetasPayload?> {
        val (clientMutationId, items) = input

        return future {
            items.forEach { item ->
                require(!item.keys.isNullOrEmpty() || !item.prefixes.isNullOrEmpty()) {
                    "Either 'keys' or 'prefixes' must be provided for each item"
                }
            }

            val (allDeletedMetas, allSourceIds) =
                transaction {
                    val deletedMetas = mutableListOf<SourceMetaType>()
                    val sourceIds = mutableSetOf<Long>()

                    items.forEach { item ->
                        val keyCondition: Op<Boolean>? =
                            item.keys?.takeIf { it.isNotEmpty() }?.let { SourceMetaTable.key inList it }

                        val prefixCondition: Op<Boolean>? =
                            item.prefixes
                                ?.filter { it.isNotEmpty() }
                                ?.map { (SourceMetaTable.key like LikePattern("$it%")) as Op<Boolean> }
                                ?.reduceOrNull { acc, op -> acc or op }

                        val metaKeyCondition =
                            if (keyCondition != null && prefixCondition != null) {
                                keyCondition or prefixCondition
                            } else {
                                keyCondition ?: prefixCondition!!
                            }

                        val condition =
                            (SourceMetaTable.user eq userId) and (SourceMetaTable.ref inList item.sourceIds) and metaKeyCondition

                        deletedMetas +=
                            SourceMetaTable
                                .selectAll()
                                .where { condition }
                                .map { SourceMetaType(it) }

                        SourceMetaTable.deleteWhere { condition }
                        sourceIds += item.sourceIds
                    }

                    deletedMetas to sourceIds
                }

            val sources =
                suspendTransaction {
                    SourceTable
                        .selectAll()
                        .where { SourceTable.id inList allSourceIds }
                        .mapNotNull { SourceType(it) }
                        .distinctBy { it.id }
                }

            DeleteSourceMetasPayload(clientMutationId, allDeletedMetas, sources)
        }
    }

    enum class FetchSourceMangaType {
        SEARCH,
        POPULAR,
        LATEST,
    }

    data class FetchSourceMangaInput(
        val clientMutationId: String? = null,
        val source: Long,
        val type: FetchSourceMangaType,
        val page: Int,
        val query: String? = null,
        val filters: List<FilterChange>? = null,
    )

    data class FetchSourceMangaPayload(
        val clientMutationId: String?,
        val mangas: List<MangaType>,
        val hasNextPage: Boolean,
    )

    @RequireAuth
    fun fetchSourceManga(
        @GraphQLIgnore
        userId: Int,
        @GraphQLIgnore
        permissions: List<UserPermission>,
        input: FetchSourceMangaInput,
    ): CompletableFuture<FetchSourceMangaPayload?> {
        val (clientMutationId, sourceId, type, page, query, filters) = input

        return future {
            val isSourceNsfw =
                transaction {
                    SourceTable
                        .selectAll()
                        .where { SourceTable.id eq sourceId }
                        .firstOrNull()
                        ?.let { it[SourceTable.contentWarning] >= ContentWarning.MIXED.ordinal }
                        ?: false
                }

            // if (isSourceNsfw && !permissions.hasPermission(UserPermission.ACCESS_NSFW)) {
            //     throw ForbiddenException()
            // }

            val source = GetSource.getSourceOrNull(sourceId)!!
            val mangasPage =
                when (type) {
                    FetchSourceMangaType.SEARCH -> {
                        source.getSearchManga(
                            page = page,
                            query = query.orEmpty(),
                            filters = updateFilterList(source, filters),
                        )
                    }

                    FetchSourceMangaType.POPULAR -> {
                        source.getPopularManga(page)
                    }

                    FetchSourceMangaType.LATEST -> {
                        if (!source.supportsLatest) throw Exception("Source does not support latest")
                        source.getLatestUpdates(page)
                    }
                }

            val mangaIds = mangasPage.insertOrUpdate(sourceId)

            val mangas =
                transaction {
                    MangaTable
                        .getWithUserData(userId)
                        .selectAll()
                        .where { MangaTable.id inList mangaIds }
                        .map { MangaType(it) }
                }.sortedBy {
                    mangaIds.indexOf(it.id)
                }

            FetchSourceMangaPayload(
                clientMutationId = clientMutationId,
                mangas = mangas,
                hasNextPage = mangasPage.hasNextPage,
            )
        }
    }

    data class SourcePreferenceChange(
        val position: Int,
        val switchState: Boolean? = null,
        val checkBoxState: Boolean? = null,
        val editTextState: String? = null,
        val listState: String? = null,
        val multiSelectState: List<String>? = null,
        val key: String? = null,
        val preferenceType: String? = null,
    )

    data class UpdateSourcePreferenceInput(
        val clientMutationId: String? = null,
        val source: Long,
        val change: SourcePreferenceChange,
    )

    data class UpdateSourcePreferencePayload(
        val clientMutationId: String?,
        val preferences: List<Preference>,
        val source: SourceType,
    )

    @RequireAuth
    @RequirePermissions(UserPermission.MANAGE_SOURCE_PREFERENCES)
    fun updateSourcePreference(input: UpdateSourcePreferenceInput): CompletableFuture<UpdateSourcePreferencePayload?> {
        val (clientMutationId, sourceId, change) = input

        return future {
            Source.setSourcePreference(
                sourceId = sourceId,
                position = change.position,
                value = "",
                expectedKey = change.key,
                expectedType = change.preferenceType,
            ) { preference ->
                when (preference) {
                    is SwitchPreferenceCompat -> change.switchState
                    is CheckBoxPreference -> change.checkBoxState
                    is EditTextPreference -> change.editTextState
                    is ListPreference -> change.listState
                    is MultiSelectListPreference -> change.multiSelectState?.toSet()
                    else -> throw IllegalArgumentException(
                        "Preference at position ${change.position} (${preference::class.simpleName}) is read-only",
                    )
                } ?: throw IllegalArgumentException(
                    "Expected change to ${preference::class.simpleName} at position ${change.position}",
                )
            }

            UpdateSourcePreferencePayload(
                clientMutationId = clientMutationId,
                preferences = Source.getSourcePreferencesRaw(sourceId).map { preferenceOf(it) },
                source =
                    suspendTransaction {
                        SourceType(SourceTable.selectAll().where { SourceTable.id eq sourceId }.first())!!
                    },
            )
        }
    }

    data class SourceCookieInput(
        val name: String,
        val value: String,
        val domain: String? = null,
        val path: String? = "/",
        val secure: Boolean? = null,
        val httpOnly: Boolean? = null,
    )

    data class SetSourceCookiesInput(
        val clientMutationId: String? = null,
        val sourceId: Long,
        val url: String? = null,
        val cookieHeader: String? = null,
        val cookies: List<SourceCookieInput>? = null,
        val userAgent: String? = null,
    )

    data class SetSourceCookiesPayload(
        val clientMutationId: String?,
        val cookieCount: Int,
        val cookies: List<SourceCookieType>,
    )

    @RequireAuth
    @RequirePermissions(UserPermission.MANAGE_SOURCE_PREFERENCES)
    fun setSourceCookies(input: SetSourceCookiesInput): CompletableFuture<SetSourceCookiesPayload> =
        future {
            val networkHelper = Injekt.get<NetworkHelper>()
            val httpSource = GetSource.getSourceOrNull(input.sourceId) as? HttpSource
            val resolvedUrlString =
                input.url?.trim()?.takeIf { it.isNotEmpty() }
                    ?: httpSource?.let { src ->
                        runCatching { src.getHomeUrl() }.getOrNull()?.trim()?.takeIf { it.isNotEmpty() }
                            ?: runCatching { src.baseUrl }.getOrNull()?.trim()?.takeIf { it.isNotEmpty() }
                    }
                    ?: throw IllegalArgumentException(
                        "Cannot resolve target URL for source ${input.sourceId}; provide 'url' explicitly",
                    )

            val targetHttpUrl =
                resolvedUrlString.toHttpUrlOrNull()
                    ?: throw IllegalArgumentException("Invalid target URL '$resolvedUrlString' for source ${input.sourceId}")

            val builtCookies = mutableListOf<Cookie>()
            if (!input.cookieHeader.isNullOrBlank()) {
                builtCookies += parseCookieHeader(input.cookieHeader, targetHttpUrl)
            }
            if (!input.cookies.isNullOrEmpty()) {
                builtCookies += input.cookies.map { buildPersistentCookie(it, targetHttpUrl) }
            }

            val hasUserAgentUpdate = !input.userAgent.isNullOrBlank()
            if (builtCookies.isEmpty() && !hasUserAgentUpdate) {
                throw IllegalArgumentException("No valid cookies provided in 'cookieHeader' or 'cookies'")
            }

            if (hasUserAgentUpdate) {
                networkHelper.setUserAgent(input.userAgent)
            }
            if (builtCookies.isNotEmpty()) {
                networkHelper.cookieStore.addAll(targetHttpUrl, builtCookies)
            }

            val candidateUrls = sourceCandidateHttpUrls(httpSource, extraUrl = targetHttpUrl)
            GetSource.unregisterSource(input.sourceId)

            val currentCookies = collectSourceCookiesFromUrls(candidateUrls)
            SetSourceCookiesPayload(
                clientMutationId = input.clientMutationId,
                cookieCount = currentCookies.size,
                cookies = currentCookies,
            )
        }

    data class ClearSourceCookiesInput(
        val clientMutationId: String? = null,
        val sourceId: Long,
    )

    data class ClearSourceCookiesPayload(
        val clientMutationId: String?,
        val clearedCount: Int,
    )

    @RequireAuth
    @RequirePermissions(UserPermission.MANAGE_SOURCE_PREFERENCES)
    fun clearSourceCookies(input: ClearSourceCookiesInput): CompletableFuture<ClearSourceCookiesPayload> =
        future {
            val networkHelper = Injekt.get<NetworkHelper>()
            val httpSource = GetSource.getSourceOrNull(input.sourceId) as? HttpSource
            val candidateUrls = sourceCandidateHttpUrls(httpSource)
            val clearedCount = candidateUrls.sumOf { url -> networkHelper.cookieStore.removeMatching(url) }

            GetSource.unregisterSource(input.sourceId)

            ClearSourceCookiesPayload(
                clientMutationId = input.clientMutationId,
                clearedCount = clearedCount,
            )
        }

    data class SetDefaultUserAgentInput(
        val clientMutationId: String? = null,
        val userAgent: String,
        val forceOverride: Boolean? = null,
    )

    data class SetDefaultUserAgentPayload(
        val clientMutationId: String?,
        val userAgent: String,
        val customUserAgent: String,
        val forceOverride: Boolean,
    )

    @RequireAuth
    @RequirePermissions(UserPermission.MANAGE_SOURCE_PREFERENCES)
    fun setDefaultUserAgent(input: SetDefaultUserAgentInput): SetDefaultUserAgentPayload {
        val networkHelper = Injekt.get<NetworkHelper>()
        networkHelper.setDefaultUserAgent(
            newUserAgent = input.userAgent,
            forceOverride = input.forceOverride,
        )
        return SetDefaultUserAgentPayload(
            clientMutationId = input.clientMutationId,
            userAgent = networkHelper.defaultUserAgentProvider(),
            customUserAgent = networkHelper.customUserAgentProvider(),
            forceOverride = networkHelper.isForceOverrideUserAgent(),
        )
    }

    data class SetCloudflarePolicyInput(
        val clientMutationId: String? = null,
        val conservativeMode: Boolean,
        val minIntervalMs: Int? = null,
        val throttleImages: Boolean? = null,
    )

    data class SetCloudflarePolicyPayload(
        val clientMutationId: String?,
        val conservativeMode: Boolean,
        val minIntervalMs: Int,
        val throttleImages: Boolean,
    )

    @RequireAuth
    @RequirePermissions(UserPermission.MANAGE_SOURCE_PREFERENCES)
    fun setCloudflarePolicy(input: SetCloudflarePolicyInput): SetCloudflarePolicyPayload {
        val networkHelper = Injekt.get<NetworkHelper>()
        networkHelper.setCloudflarePolicy(
            conservativeMode = input.conservativeMode,
            minIntervalMs = input.minIntervalMs?.toLong() ?: networkHelper.getCloudflareMinIntervalMs(),
            throttleImages = input.throttleImages ?: networkHelper.isCloudflareThrottleImages(),
        )
        return SetCloudflarePolicyPayload(
            clientMutationId = input.clientMutationId,
            conservativeMode = networkHelper.isCloudflareConservativeMode(),
            minIntervalMs = networkHelper.getCloudflareMinIntervalMs().toInt(),
            throttleImages = networkHelper.isCloudflareThrottleImages(),
        )
    }

    data class SetDownloadPathPolicyInput(
        val clientMutationId: String? = null,
        val createSourceFolder: Boolean? = null,
        val createMangaFolder: Boolean? = null,
        val pathTemplate: String? = null,
        val includeComicInfo: Boolean? = null,
    )

    data class SetDownloadPathPolicyPayload(
        val clientMutationId: String?,
        val createSourceFolder: Boolean,
        val createMangaFolder: Boolean,
        val pathTemplate: String,
        val includeComicInfo: Boolean,
        val previewPath: String,
    )

    @RequireAuth
    @RequirePermissions(UserPermission.MANAGE_SOURCE_PREFERENCES)
    fun setDownloadPathPolicy(input: SetDownloadPathPolicyInput): SetDownloadPathPolicyPayload {
        val policy =
            DownloadPathSettings.updatePolicy(
                createSourceFolder = input.createSourceFolder,
                createMangaFolder = input.createMangaFolder,
                pathTemplate = input.pathTemplate,
                includeComicInfo = input.includeComicInfo,
            )
        return SetDownloadPathPolicyPayload(
            clientMutationId = input.clientMutationId,
            createSourceFolder = policy.createSourceFolder,
            createMangaFolder = policy.createMangaFolder,
            pathTemplate = policy.pathTemplate,
            includeComicInfo = policy.includeComicInfo,
            previewPath = DownloadPathSettings.previewSamplePath(policy),
        )
    }

    companion object {
        private const val ONE_YEAR_MILLIS = 365L * 86_400_000L
        private val SET_COOKIE_ATTR_KEYS = setOf("domain", "path", "expires", "max-age", "samesite")
        private val SET_COOKIE_ATTR_FLAGS = setOf("httponly", "secure", "partitioned")

        internal fun parseCookieHeader(
            rawCookieHeader: String,
            defaultUrl: HttpUrl,
        ): List<Cookie> {
            val results = mutableListOf<Cookie>()
            val lines =
                rawCookieHeader
                    .lines()
                    .map { it.trim() }
                    .filter { it.isNotEmpty() }

            for (rawLine in lines) {
                when {
                    rawLine.startsWith("Set-Cookie:", ignoreCase = true) -> {
                        parseSetCookieLine(rawLine.substringAfter(':').trim(), defaultUrl)?.let(results::add)
                    }

                    rawLine.startsWith("Cookie:", ignoreCase = true) -> {
                        results += parseRawCookiePairs(rawLine.substringAfter(':').trim(), defaultUrl)
                    }

                    looksLikeSetCookieLine(rawLine) -> {
                        parseSetCookieLine(rawLine, defaultUrl)?.let(results::add)
                    }

                    else -> {
                        results += parseRawCookiePairs(rawLine, defaultUrl)
                    }
                }
            }
            return results
        }

        private fun looksLikeSetCookieLine(line: String): Boolean {
            val segments = line.split(';').map { it.trim() }.filter { it.isNotEmpty() }
            if (segments.size <= 1) return false
            return segments.drop(1).any { seg ->
                val eqIndex = seg.indexOf('=')
                if (eqIndex < 0) {
                    seg.lowercase() in SET_COOKIE_ATTR_FLAGS
                } else {
                    seg.substring(0, eqIndex).trim().lowercase() in SET_COOKIE_ATTR_KEYS
                }
            }
        }

        private fun parseRawCookiePairs(
            headerValue: String,
            defaultUrl: HttpUrl,
        ): List<Cookie> {
            val now = System.currentTimeMillis()
            val cleanDomain = defaultUrl.host.removePrefix(".").lowercase()
            return headerValue
                .split(';')
                .mapNotNull { segment ->
                    val trimmed = segment.trim()
                    if (trimmed.isEmpty()) return@mapNotNull null
                    val eqIndex = trimmed.indexOf('=')
                    if (eqIndex <= 0) return@mapNotNull null
                    val name = trimmed.substring(0, eqIndex).trim()
                    val value = trimmed.substring(eqIndex + 1).trim()
                    if (name.isEmpty()) return@mapNotNull null
                    Cookie
                        .Builder()
                        .name(name)
                        .value(value)
                        .domain(cleanDomain)
                        .path("/")
                        .expiresAt(now + ONE_YEAR_MILLIS)
                        .apply {
                            if (defaultUrl.isHttps) secure()
                        }.build()
                }
        }

        private fun parseSetCookieLine(
            setCookieValue: String,
            defaultUrl: HttpUrl,
        ): Cookie? {
            val segments = setCookieValue.split(';').map { it.trim() }.filter { it.isNotEmpty() }
            if (segments.isEmpty()) return null
            val first = segments.first()
            val firstEq = first.indexOf('=')
            if (firstEq <= 0) return null
            val name = first.substring(0, firstEq).trim()
            if (name.isEmpty()) return null
            val value = first.substring(firstEq + 1).trim()

            var domain: String? = null
            var path = "/"
            var secure = false
            var httpOnly = false
            var maxAgeSeconds: Long? = null

            for (attr in segments.drop(1)) {
                val eqIndex = attr.indexOf('=')
                if (eqIndex < 0) {
                    when (attr.lowercase()) {
                        "secure" -> secure = true
                        "httponly" -> httpOnly = true
                    }
                } else {
                    val attrKey = attr.substring(0, eqIndex).trim().lowercase()
                    val attrVal = attr.substring(eqIndex + 1).trim()
                    when (attrKey) {
                        "domain" -> domain = attrVal
                        "path" -> if (attrVal.isNotEmpty()) path = attrVal
                        "max-age" -> maxAgeSeconds = attrVal.toLongOrNull()
                    }
                }
            }

            val now = System.currentTimeMillis()
            val expiresAt =
                when {
                    maxAgeSeconds == null -> now + ONE_YEAR_MILLIS
                    maxAgeSeconds <= 0L -> 0L
                    else -> now + maxAgeSeconds * 1000L
                }
            val cleanDomain = (domain?.takeIf { it.isNotBlank() } ?: defaultUrl.host).trim().removePrefix(".").lowercase()
            val normalizedPath = if (path.startsWith("/")) path else "/$path"

            return Cookie
                .Builder()
                .name(name)
                .value(value)
                .domain(cleanDomain)
                .path(normalizedPath)
                .expiresAt(expiresAt)
                .apply {
                    if (secure) secure()
                    if (httpOnly) httpOnly()
                }.build()
        }

        private fun buildPersistentCookie(
            input: SourceCookieInput,
            defaultUrl: HttpUrl,
        ): Cookie {
            val name = input.name.trim()
            require(name.isNotEmpty()) { "Cookie name must not be blank" }
            val cleanDomain =
                (input.domain?.trim()?.takeIf { it.isNotEmpty() } ?: defaultUrl.host)
                    .removePrefix(".")
                    .lowercase()
            val rawPath = input.path?.trim()?.takeIf { it.isNotEmpty() } ?: "/"
            val normalizedPath = if (rawPath.startsWith("/")) rawPath else "/$rawPath"
            val isSecure = input.secure ?: defaultUrl.isHttps
            val isHttpOnly = input.httpOnly ?: false

            return Cookie
                .Builder()
                .name(name)
                .value(input.value)
                .domain(cleanDomain)
                .path(normalizedPath)
                .expiresAt(System.currentTimeMillis() + ONE_YEAR_MILLIS)
                .apply {
                    if (isSecure) secure()
                    if (isHttpOnly) httpOnly()
                }.build()
        }
    }
}
