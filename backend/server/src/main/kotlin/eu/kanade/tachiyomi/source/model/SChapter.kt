@file:Suppress("ktlint:standard:property-naming")

package eu.kanade.tachiyomi.source.model

import kotlinx.serialization.json.JsonObject
import java.io.Serializable

interface SChapter : Serializable {
    sealed interface ContentAccess : Serializable {
        data object Open : ContentAccess
        data object Locked : ContentAccess
        data object Unlocked : ContentAccess
        data class Scheduled(val unlockAt: kotlin.time.Instant) : ContentAccess
    }

    data class Stats(val views: Long?, val likes: Long?) : Serializable
    data class Thumbnail(val url: String, val aspectRatio: Double) : Serializable

    var contentAccess: ContentAccess
    var stats: Stats
    var thumbnail: Thumbnail?
    var language: String?
    var number: String?
    var volume: String?
    var note: String?
    var hasMusic: Boolean
    var scanlators: List<String>

    var url: String

    var name: String

    var chapter_number: Float

    var scanlator: String?

    var date_upload: Long

    /**
     * Extra metadata associated with the chapter.
     *
     * The JSON object is not visible to users and intended for internal or source-specific
     * purposes. Apps may define their own namespaced keys (e.g., `"mihon.*"`) for sources to populate.
     *
     * This allows apps to attach and ask for custom information without affecting the visible
     * chapter data.
     *
     * @since tachiyomix 1.6
     */
    var memo: JsonObject

    fun copyFrom(other: SChapter) {
        contentAccess = other.contentAccess
        stats = other.stats
        thumbnail = other.thumbnail
        language = other.language
        number = other.number
        volume = other.volume
        note = other.note
        hasMusic = other.hasMusic
        scanlators = other.scanlators
        name = other.name
        url = other.url
        date_upload = other.date_upload
        chapter_number = other.chapter_number
        scanlator = other.scanlator
    }

    companion object {
        fun create(): SChapter = SChapterImpl()
    }
}
