@file:Suppress("ktlint:standard:property-naming")

package eu.kanade.tachiyomi.source.model

import kotlinx.serialization.json.JsonObject
import java.io.Serializable

interface SManga : Serializable {
    enum class ContentRating { Everyone, Teen, Mature, Adults }
    enum class ReadingMode { RightToLeft, LeftToRight, LongStrip }
    enum class Tracker { AniList, AnimePlanet, Bangumi, Comick, Hikka, Kitsu, MangaBaka, MangaUpdates, MyAnimeList, NovelUpdates, Shikimori }

    data class Rating(val score: Int, val votes: Int?) : Serializable
    data class Stats(val views: Long?, val likes: Long?, val followers: Long?) : Serializable
    data class ExternalLink(val label: String, val url: String, val language: String?) : Serializable
    data class ExtraInfo(val label: String, val value: String) : Serializable

    fun setGenres(genres: List<String>?) {
        genre = genres?.joinToString(", ")
    }

    var contentRating: ContentRating?
    var readingMode: ReadingMode?
    var rating: Rating?
    var stats: Stats
    var language: String?
    var originalLanguage: String?
    var banner: String?
    var altTitles: List<String>
    var externalLinks: List<ExternalLink>
    var extraInfo: List<ExtraInfo>
    var trackers: Map<Tracker, String>

    var url: String

    var title: String

    var thumbnail_url: String?

    var artist: String?

    var author: String?

    var status: Int

    var description: String?

    var genre: String?

    var update_strategy: UpdateStrategy

    var initialized: Boolean

    /**
     * Extra metadata associated with the manga.
     *
     * The JSON object is not visible to users and intended for internal or source-specific
     * purposes. Apps may define their own namespaced keys (e.g., `"mihon.*"`) for sources to populate.
     *
     * This allows apps to attach and ask for custom information without affecting the visible
     * manga data.
     *
     * @since tachiyomix 1.6
     */
    var memo: JsonObject

    fun getGenres(): List<String> =
        genre.orEmpty().split(", ").map { it.trim() }.filter { it.isNotBlank() }.distinct()

    fun copy() =
        create().also {
            it.contentRating = contentRating
            it.readingMode = readingMode
            it.rating = rating
            it.stats = stats
            it.language = language
            it.originalLanguage = originalLanguage
            it.banner = banner
            it.altTitles = altTitles
            it.externalLinks = externalLinks
            it.extraInfo = extraInfo
            it.trackers = trackers
            it.url = url
            it.title = title
            it.artist = artist
            it.author = author
            it.description = description
            it.genre = genre
            it.status = status
            it.thumbnail_url = thumbnail_url
            it.update_strategy = update_strategy
            it.initialized = initialized
        }

    companion object {
        const val UNKNOWN = 0
        const val ONGOING = 1
        const val COMPLETED = 2
        const val LICENSED = 3
        const val PUBLISHING_FINISHED = 4
        const val CANCELLED = 5
        const val ON_HIATUS = 6

        fun create(): SManga = SMangaImpl()
    }
}
