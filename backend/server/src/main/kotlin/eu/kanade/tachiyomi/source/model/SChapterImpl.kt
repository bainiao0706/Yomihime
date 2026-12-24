@file:Suppress("ktlint:standard:property-naming")

package eu.kanade.tachiyomi.source.model

import kotlinx.serialization.json.JsonObject
import suwayomi.tachidesk.manga.impl.util.lang.EMPTY

class SChapterImpl : SChapter {
    override var contentAccess: SChapter.ContentAccess = SChapter.ContentAccess.Open
    override var stats: SChapter.Stats = SChapter.Stats(null, null)
    override var thumbnail: SChapter.Thumbnail? = null
    override var language: String? = null
    override var number: String? = null
    override var volume: String? = null
    override var note: String? = null
    override var hasMusic: Boolean = false
    override var scanlators: List<String> = emptyList()

    override lateinit var url: String

    override lateinit var name: String

    override var chapter_number: Float = -1f

    override var scanlator: String? = null

    override var date_upload: Long = 0

    override var memo: JsonObject = JsonObject.EMPTY
}
