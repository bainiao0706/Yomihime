@file:Suppress("RedundantNullableReturnType", "unused")

package suwayomi.tachidesk.graphql.mutations

import com.expediagroup.graphql.generator.annotations.GraphQLDeprecated
import com.expediagroup.graphql.generator.annotations.GraphQLIgnore
import com.expediagroup.graphql.server.extensions.toGraphQLError
import graphql.execution.DataFetcherResult
import io.github.oshai.kotlinlogging.KotlinLogging
import org.jetbrains.exposed.v1.core.Case
import org.jetbrains.exposed.v1.core.LikePattern
import org.jetbrains.exposed.v1.core.Op
import org.jetbrains.exposed.v1.core.ResultRow
import org.jetbrains.exposed.v1.core.SortOrder
import org.jetbrains.exposed.v1.core.and
import org.jetbrains.exposed.v1.core.eq
import org.jetbrains.exposed.v1.core.inList
import org.jetbrains.exposed.v1.core.like
import org.jetbrains.exposed.v1.core.or
import org.jetbrains.exposed.v1.jdbc.batchInsert
import org.jetbrains.exposed.v1.jdbc.batchUpsert
import org.jetbrains.exposed.v1.jdbc.deleteWhere
import org.jetbrains.exposed.v1.jdbc.select
import org.jetbrains.exposed.v1.jdbc.selectAll
import org.jetbrains.exposed.v1.jdbc.transactions.transaction
import org.jetbrains.exposed.v1.jdbc.update
import org.jetbrains.exposed.v1.jdbc.upsert
import suwayomi.tachidesk.graphql.directives.RequireAuth
import suwayomi.tachidesk.graphql.types.ChapterType
import suwayomi.tachidesk.graphql.types.MangaMetaType
import suwayomi.tachidesk.graphql.types.MangaType
import suwayomi.tachidesk.graphql.types.MetaInput
import suwayomi.tachidesk.manga.impl.Library
import suwayomi.tachidesk.manga.impl.Manga
import suwayomi.tachidesk.manga.impl.update.IUpdater
import suwayomi.tachidesk.manga.model.table.CategoryMangaTable
import suwayomi.tachidesk.manga.model.table.ChapterTable
import suwayomi.tachidesk.manga.model.table.ChapterUserTable
import suwayomi.tachidesk.manga.model.table.MangaMetaTable
import suwayomi.tachidesk.manga.model.table.MangaTable
import suwayomi.tachidesk.manga.model.table.MangaUserTable
import suwayomi.tachidesk.manga.model.table.TrackRecordTable
import suwayomi.tachidesk.manga.model.table.getWithUserData
import suwayomi.tachidesk.manga.model.table.toDataClass
import suwayomi.tachidesk.server.JavalinSetup.future
import uy.kohesive.injekt.injectLazy
import java.math.BigDecimal
import java.math.RoundingMode
import java.time.Instant
import java.util.concurrent.CompletableFuture

/**
 * TODO Mutations
 * - Download x(all = -1) chapters
 * - Delete read/all downloaded chapters
 */
class MangaMutation {
    private val updater: IUpdater by injectLazy()

    data class MigrateMangaInput(
        val clientMutationId: String? = null,
        val sourceMangaId: Int,
        val targetMangaId: Int,
        val copyCategories: Boolean = true,
        val copyNote: Boolean = true,
        val copyReadProgress: Boolean = true,
        val copyBookmarks: Boolean = true,
        val copyTrackRecords: Boolean = true,
        val removeSourceFromLibrary: Boolean = true,
    )

    data class MigrateMangaPayload(
        val clientMutationId: String?,
        val targetManga: MangaType,
        val copiedCategoriesCount: Int,
        val copiedChaptersCount: Int,
        val copiedTrackRecordsCount: Int,
    )

    @RequireAuth
    fun migrateManga(
        @GraphQLIgnore
        userId: Int,
        input: MigrateMangaInput,
    ): MigrateMangaPayload =
        transaction {
            val sourceId = input.sourceMangaId
            val targetId = input.targetMangaId
            require(sourceId != targetId) { "Source and target manga must be different" }
            val mangaIds =
                MangaTable.select(MangaTable.id).where { MangaTable.id inList listOf(sourceId, targetId) }
                    .map { it[MangaTable.id].value }
            require(sourceId in mangaIds) { "Source manga $sourceId does not exist" }
            require(targetId in mangaIds) { "Target manga $targetId does not exist" }

            MangaUserTable.upsert(
                MangaUserTable.user,
                MangaUserTable.manga,
                onUpdate = { update ->
                    update[MangaUserTable.inLibrary] = true
                    update[MangaUserTable.inLibraryAt] =
                        Case()
                            .When(MangaUserTable.inLibraryAt eq 0L, insertValue(MangaUserTable.inLibraryAt))
                            .Else(MangaUserTable.inLibraryAt)
                },
            ) {
                it[user] = userId
                it[manga] = targetId
                it[inLibrary] = true
                it[inLibraryAt] = Instant.now().epochSecond
            }

            val categories = if (input.copyCategories) copyCategories(userId, sourceId, targetId) else 0
            if (input.copyNote) copyMangaNotes(userId, sourceId, targetId)
            val chapters = if (input.copyReadProgress || input.copyBookmarks) copyChapterState(userId, input) else 0
            val tracks = if (input.copyTrackRecords) copyTrackRecords(userId, sourceId, targetId) else 0

            if (input.removeSourceFromLibrary) {
                MangaUserTable.update({ (MangaUserTable.user eq userId) and (MangaUserTable.manga eq sourceId) }) {
                    it[inLibrary] = false
                }
            }

            val target =
                MangaTable.getWithUserData(userId).selectAll().where { MangaTable.id eq targetId }.first()
            MigrateMangaPayload(input.clientMutationId, MangaType(target), categories, chapters, tracks)
        }

    private fun copyCategories(
        userId: Int,
        sourceId: Int,
        targetId: Int,
    ): Int {
        val categories =
            CategoryMangaTable
                .select(CategoryMangaTable.manga, CategoryMangaTable.category)
                .where { (CategoryMangaTable.user eq userId) and (CategoryMangaTable.manga inList listOf(sourceId, targetId)) }
                .groupBy({ it[CategoryMangaTable.manga].value }, { it[CategoryMangaTable.category] })
        val missing = categories[sourceId].orEmpty() - categories[targetId].orEmpty().toSet()
        CategoryMangaTable.batchInsert(missing, shouldReturnGeneratedValues = false) { categoryId ->
            this[CategoryMangaTable.user] = userId
            this[CategoryMangaTable.manga] = targetId
            this[CategoryMangaTable.category] = categoryId
        }
        return missing.size
    }

    private fun copyMangaNotes(
        userId: Int,
        sourceId: Int,
        targetId: Int,
    ) {
        val notes =
            MangaMetaTable
                .select(MangaMetaTable.key, MangaMetaTable.value)
                .where {
                    (MangaMetaTable.user eq userId) and (MangaMetaTable.ref eq sourceId) and
                        (MangaMetaTable.key inList listOf("yomihime.v1.notes", "Yomihime", "notes", "Yomihime/notes"))
                }.toList()
        MangaMetaTable.batchUpsert(notes, MangaMetaTable.user, MangaMetaTable.ref, MangaMetaTable.key) { note ->
            this[MangaMetaTable.user] = userId
            this[MangaMetaTable.ref] = targetId
            this[MangaMetaTable.key] = note[MangaMetaTable.key]
            this[MangaMetaTable.value] = note[MangaMetaTable.value]
        }
    }

    private data class ChapterMatchKey(
        val number: BigDecimal?,
        val sourceOrder: Int?,
    )

    private fun chapterMatchKey(chapter: ResultRow): ChapterMatchKey {
        val number = chapter[ChapterTable.chapter_number]
        return if (number.isFinite() && number >= 0f) {
            ChapterMatchKey(number.toString().toBigDecimal().setScale(3, RoundingMode.HALF_UP), null)
        } else {
            ChapterMatchKey(null, chapter[ChapterTable.sourceOrder])
        }
    }

    private fun copyChapterState(
        userId: Int,
        input: MigrateMangaInput,
    ): Int {
        val sourceByMatchKey =
            ChapterTable
                .getWithUserData(userId)
                .selectAll()
                .where { (ChapterTable.manga eq input.sourceMangaId) and (ChapterUserTable.user eq userId) }
                .orderBy(ChapterTable.sourceOrder to SortOrder.ASC, ChapterTable.id to SortOrder.ASC)
                .distinctBy(::chapterMatchKey)
                .associateBy(::chapterMatchKey)
        val matches =
            ChapterTable
                .select(ChapterTable.id, ChapterTable.chapter_number, ChapterTable.sourceOrder)
                .where { ChapterTable.manga eq input.targetMangaId }
                .mapNotNull { target ->
                    sourceByMatchKey[chapterMatchKey(target)]?.let { target[ChapterTable.id] to it }
                }
        ChapterUserTable.batchUpsert(
            matches,
            ChapterUserTable.chapter,
            ChapterUserTable.user,
            shouldReturnGeneratedValues = false,
        ) { (id, source) ->
            this[ChapterUserTable.chapter] = id
            this[ChapterUserTable.user] = userId
            if (input.copyReadProgress) {
                this[ChapterUserTable.isRead] = source[ChapterUserTable.isRead]
                this[ChapterUserTable.lastPageRead] = source[ChapterUserTable.lastPageRead]
                this[ChapterUserTable.lastReadAt] = source[ChapterUserTable.lastReadAt]
            }
            if (input.copyBookmarks) {
                this[ChapterUserTable.isBookmarked] = source[ChapterUserTable.isBookmarked]
            }
        }
        return matches.size
    }

    private fun copyTrackRecords(
        userId: Int,
        sourceId: Int,
        targetId: Int,
    ): Int {
        val records =
            TrackRecordTable
                .selectAll()
                .where { (TrackRecordTable.user eq userId) and (TrackRecordTable.mangaId inList listOf(sourceId, targetId)) }
                .groupBy { it[TrackRecordTable.mangaId].value }
        val targetTrackers = records[targetId].orEmpty().map { it[TrackRecordTable.trackerId] }.toSet()
        val missing = records[sourceId].orEmpty().filterNot { it[TrackRecordTable.trackerId] in targetTrackers }
        TrackRecordTable.batchInsert(missing, shouldReturnGeneratedValues = false) { record ->
            this[TrackRecordTable.user] = userId
            this[TrackRecordTable.mangaId] = targetId
            this[TrackRecordTable.trackerId] = record[TrackRecordTable.trackerId]
            this[TrackRecordTable.remoteId] = record[TrackRecordTable.remoteId]
            this[TrackRecordTable.libraryId] = record[TrackRecordTable.libraryId]
            this[TrackRecordTable.title] = record[TrackRecordTable.title]
            this[TrackRecordTable.lastChapterRead] = record[TrackRecordTable.lastChapterRead]
            this[TrackRecordTable.totalChapters] = record[TrackRecordTable.totalChapters]
            this[TrackRecordTable.status] = record[TrackRecordTable.status]
            this[TrackRecordTable.score] = record[TrackRecordTable.score]
            this[TrackRecordTable.remoteUrl] = record[TrackRecordTable.remoteUrl]
            this[TrackRecordTable.startDate] = record[TrackRecordTable.startDate]
            this[TrackRecordTable.finishDate] = record[TrackRecordTable.finishDate]
            this[TrackRecordTable.private] = record[TrackRecordTable.private]
        }
        return missing.size
    }

    data class UpdateMangaPatch(
        val inLibrary: Boolean? = null,
    )

    data class UpdateMangaPayload(
        val clientMutationId: String?,
        val manga: MangaType,
    )

    data class UpdateMangaInput(
        val clientMutationId: String? = null,
        val id: Int,
        val patch: UpdateMangaPatch,
    )

    data class UpdateMangasPayload(
        val clientMutationId: String?,
        val mangas: List<MangaType>,
    )

    data class UpdateMangasInput(
        val clientMutationId: String? = null,
        val ids: List<Int>,
        val patch: UpdateMangaPatch,
    )

    private suspend fun updateMangas(
        @GraphQLIgnore
        userId: Int,
        ids: List<Int>,
        patch: UpdateMangaPatch,
    ) {
        transaction {
            if (patch.inLibrary != null) {
                val now = Instant.now().epochSecond
                MangaUserTable.batchUpsert(ids, MangaUserTable.user, MangaUserTable.manga) { mangaId ->
                    this[MangaUserTable.manga] = mangaId
                    this[MangaUserTable.user] = userId
                    patch.inLibrary.also {
                        this[MangaUserTable.inLibrary] = it
                        if (it) this[MangaUserTable.inLibraryAt] = now
                    }
                }
            }
        }.apply {
            if (patch.inLibrary != null) {
                transaction {
                    // try to initialize uninitialized in library manga to ensure that the expected data is available (chapter list, metadata, ...)
                    val mangas =
                        transaction {
                            MangaTable
                                .selectAll()
                                .where { (MangaTable.id inList ids) and (MangaTable.initialized eq false) }
                                .map { MangaTable.toDataClass(it) }
                        }

                    updater.addMangasToQueue(mangas, userId)
                }

                ids.forEach {
                    Library.handleMangaThumbnail(it)
                }
            }
        }
    }

    @RequireAuth
    fun updateManga(
        @GraphQLIgnore
        userId: Int,
        input: UpdateMangaInput,
    ): CompletableFuture<UpdateMangaPayload?> {
        val (clientMutationId, id, patch) = input

        return future {
            updateMangas(userId, listOf(id), patch)

            val manga =
                transaction {
                    MangaType(
                        MangaTable
                            .getWithUserData(userId)
                            .selectAll()
                            .where { MangaTable.id eq id }
                            .first(),
                    )
                }

            UpdateMangaPayload(
                clientMutationId = clientMutationId,
                manga = manga,
            )
        }
    }

    @RequireAuth
    fun updateMangas(
        @GraphQLIgnore
        userId: Int,
        input: UpdateMangasInput,
    ): CompletableFuture<UpdateMangasPayload?> {
        val (clientMutationId, ids, patch) = input

        return future {
            updateMangas(userId, ids, patch)

            val mangas =
                transaction {
                    MangaTable
                        .getWithUserData(userId)
                        .selectAll()
                        .where { MangaTable.id inList ids }
                        .map { MangaType(it) }
                }

            UpdateMangasPayload(
                clientMutationId = clientMutationId,
                mangas = mangas,
            )
        }
    }

    data class FetchMangaInput(
        val clientMutationId: String? = null,
        val id: Int,
    )

    data class FetchMangaPayload(
        val clientMutationId: String?,
        val manga: MangaType,
    )

    @RequireAuth
    @GraphQLDeprecated("Deprecated in Tachiyomix 1.6", ReplaceWith("fetchMangaAndChapters"))
    fun fetchManga(
        @GraphQLIgnore
        userId: Int,
        input: FetchMangaInput,
    ): CompletableFuture<FetchMangaPayload?> {
        val (clientMutationId, id) = input

        return future {
            Manga.updateMangaAndChapters(id, updateChapters = false)

            val manga =
                transaction {
                    MangaTable
                        .getWithUserData(userId)
                        .selectAll()
                        .where { MangaTable.id eq id }
                        .first()
                }
            FetchMangaPayload(
                clientMutationId = clientMutationId,
                manga = MangaType(manga),
            )
        }
    }

    data class FetchMangaAndChaptersInput(
        val clientMutationId: String? = null,
        val id: Int,
        val fetchManga: Boolean,
        val fetchChapters: Boolean,
    )

    data class FetchMangaAndChaptersPayload(
        val clientMutationId: String?,
        val manga: MangaType,
        val chapters: List<ChapterType>,
    )

    @RequireAuth
    fun fetchMangaAndChapters(
        @GraphQLIgnore
        userId: Int,
        input: FetchMangaAndChaptersInput,
    ): CompletableFuture<DataFetcherResult<FetchMangaAndChaptersPayload?>> {
        val (clientMutationId, id, fetchManga, fetchChapters) = input

        return future {
            val error =
                try {
                    Manga.updateMangaAndChapters(
                        mangaId = id,
                        updateManga = fetchManga,
                        updateChapters = fetchChapters,
                    )
                    null
                } catch (e: Exception) {
                    KotlinLogging.logger { }.error(e) { "Error updating manga and chapters" }
                    e
                }

            val (manga, chapters) =
                transaction {
                    Pair(
                        MangaTable
                            .getWithUserData(userId)
                            .selectAll()
                            .where { MangaTable.id eq id }
                            .first(),
                        ChapterTable
                            .getWithUserData(userId)
                            .selectAll()
                            .where { ChapterTable.manga eq id }
                            .orderBy(ChapterTable.sourceOrder)
                            .map { ChapterType(it) },
                    )
                }
            @Suppress("UNCHECKED_CAST")
            DataFetcherResult
                .newResult<FetchMangaAndChaptersPayload>()
                .data(
                    FetchMangaAndChaptersPayload(
                        clientMutationId = clientMutationId,
                        manga = MangaType(manga),
                        chapters = chapters,
                    ),
                ).also {
                    if (error != null) {
                        it.error(error.toGraphQLError())
                    }
                }.build() as DataFetcherResult<FetchMangaAndChaptersPayload?>
        }
    }

    data class SetMangaMetaInput(
        val clientMutationId: String? = null,
        val meta: MangaMetaType,
    )

    data class SetMangaMetaPayload(
        val clientMutationId: String?,
        val meta: MangaMetaType,
    )

    @RequireAuth
    fun setMangaMeta(
        @GraphQLIgnore
        userId: Int,
        input: SetMangaMetaInput,
    ): SetMangaMetaPayload? {
        val (clientMutationId, meta) = input

        Manga.modifyMangaMeta(userId, meta.mangaId, meta.key, meta.value)

        return SetMangaMetaPayload(clientMutationId, meta)
    }

    data class DeleteMangaMetaInput(
        val clientMutationId: String? = null,
        val mangaId: Int,
        val key: String,
    )

    data class DeleteMangaMetaPayload(
        val clientMutationId: String?,
        val meta: MangaMetaType?,
        val manga: MangaType,
    )

    @RequireAuth
    fun deleteMangaMeta(
        @GraphQLIgnore
        userId: Int,
        input: DeleteMangaMetaInput,
    ): DeleteMangaMetaPayload? {
        val (clientMutationId, mangaId, key) = input

        val (meta, manga) =
            transaction {
                val meta =
                    MangaMetaTable
                        .selectAll()
                        .where {
                            MangaMetaTable.user eq userId and
                                (MangaMetaTable.ref eq mangaId) and
                                (MangaMetaTable.key eq key)
                        }.firstOrNull()

                MangaMetaTable.deleteWhere {
                    MangaMetaTable.user eq userId and
                        (MangaMetaTable.ref eq mangaId) and
                        (MangaMetaTable.key eq key)
                }

                val manga =
                    transaction {
                        MangaType(
                            MangaTable
                                .getWithUserData(userId)
                                .selectAll()
                                .where { MangaTable.id eq mangaId }
                                .first(),
                        )
                    }

                if (meta != null) {
                    MangaMetaType(meta)
                } else {
                    null
                } to manga
            }

        return DeleteMangaMetaPayload(clientMutationId, meta, manga)
    }

    data class SetMangaMetasItem(
        val mangaIds: List<Int>,
        val metas: List<MetaInput>,
    )

    data class SetMangaMetasInput(
        val clientMutationId: String? = null,
        val items: List<SetMangaMetasItem>,
    )

    data class SetMangaMetasPayload(
        val clientMutationId: String?,
        val metas: List<MangaMetaType>,
        val mangas: List<MangaType>,
    )

    @RequireAuth
    fun setMangaMetas(
        @GraphQLIgnore
        userId: Int,
        input: SetMangaMetasInput,
    ): SetMangaMetasPayload? {
        val (clientMutationId, items) = input

        val metaByMangaId =
            items
                .flatMap { item ->
                    val metaMap = item.metas.associate { it.key to it.value }
                    item.mangaIds.map { mangaId -> mangaId to metaMap }
                }.groupBy({ it.first }, { it.second })
                .mapValues { (_, maps) -> maps.reduce { acc, map -> acc + map } }

        Manga.modifyMangasMetas(userId, metaByMangaId)

        val allMangaIds = metaByMangaId.keys
        val allMetaKeys = metaByMangaId.values.flatMap { it.keys }.distinct()

        val (updatedMetas, mangas) =
            transaction {
                val updatedMetas =
                    MangaMetaTable
                        .selectAll()
                        .where {
                            (MangaMetaTable.user eq userId) and (MangaMetaTable.ref inList allMangaIds) and
                                (MangaMetaTable.key inList allMetaKeys)
                        }.map { MangaMetaType(it) }

                val mangas =
                    MangaTable
                        .getWithUserData(userId)
                        .selectAll()
                        .where { MangaTable.id inList allMangaIds }
                        .map { MangaType(it) }
                        .distinctBy { it.id }

                updatedMetas to mangas
            }

        return SetMangaMetasPayload(clientMutationId, updatedMetas, mangas)
    }

    data class DeleteMangaMetasItem(
        val mangaIds: List<Int>,
        val keys: List<String>? = null,
        val prefixes: List<String>? = null,
    )

    data class DeleteMangaMetasInput(
        val clientMutationId: String? = null,
        val items: List<DeleteMangaMetasItem>,
    )

    data class DeleteMangaMetasPayload(
        val clientMutationId: String?,
        val metas: List<MangaMetaType>,
        val mangas: List<MangaType>,
    )

    @RequireAuth
    fun deleteMangaMetas(
        @GraphQLIgnore
        userId: Int,
        input: DeleteMangaMetasInput,
    ): DeleteMangaMetasPayload? {
        val (clientMutationId, items) = input

        items.forEach { item ->
            require(!item.keys.isNullOrEmpty() || !item.prefixes.isNullOrEmpty()) {
                "Either 'keys' or 'prefixes' must be provided for each item"
            }
        }

        val (allDeletedMetas, allMangaIds) =
            transaction {
                val deletedMetas = mutableListOf<MangaMetaType>()
                val mangaIds = mutableSetOf<Int>()

                items.forEach { item ->
                    val keyCondition: Op<Boolean>? =
                        item.keys?.takeIf { it.isNotEmpty() }?.let { MangaMetaTable.key inList it }

                    val prefixCondition: Op<Boolean>? =
                        item.prefixes
                            ?.filter { it.isNotEmpty() }
                            ?.map { (MangaMetaTable.key like LikePattern("$it%")) as Op<Boolean> }
                            ?.reduceOrNull { acc, op -> acc or op }

                    val metaKeyCondition =
                        if (keyCondition != null && prefixCondition != null) {
                            keyCondition or prefixCondition
                        } else {
                            keyCondition ?: prefixCondition!!
                        }

                    val condition = (MangaMetaTable.user eq userId) and (MangaMetaTable.ref inList item.mangaIds) and metaKeyCondition

                    deletedMetas +=
                        MangaMetaTable
                            .selectAll()
                            .where { condition }
                            .map { MangaMetaType(it) }

                    MangaMetaTable.deleteWhere { condition }
                    mangaIds += item.mangaIds
                }

                deletedMetas to mangaIds
            }

        val mangas =
            transaction {
                MangaTable
                    .getWithUserData(userId)
                    .selectAll()
                    .where { MangaTable.id inList allMangaIds }
                    .map { MangaType(it) }
                    .distinctBy { it.id }
            }

        return DeleteMangaMetasPayload(clientMutationId, allDeletedMetas, mangas)
    }
}
