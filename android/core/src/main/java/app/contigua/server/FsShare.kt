package app.contigua.server

import java.io.File

/** `fs.share` (SHARE-37): one of the phone's own files, for one screen of an app and perhaps one chat of it. */
class FsShare private constructor(
    private val path: String?,
    private val etag: String?,
    val mime: String,
    val target: String,
    /** `package/class` of [target], an `id` of `share.ways`. */
    val way: String,
    /** A [ChatId] of [way]. */
    val chat: String?,
) {
    /** The file as the Mac saw it, or why it is not. */
    fun find(paths: FsPaths): File {
        val file = paths.resolve(path)
        val meta = paths.meta(file) ?: throw FsPaths.notFound()
        if (meta.dir) throw FsPaths.denied("a folder is not shared")
        if (etag != null && etag != paths.etag(meta)) throw FsPaths.stale()
        if (meta.size > DropPolicy.MAX_FILE_BYTES) throw FsFailure("fs_too_large", "at most ${DropPolicy.MAX_FILE_BYTES} bytes")
        return file
    }

    companion object {
        fun parse(obj: Map<String, Any?>): FsShare {
            val target = DropPolicy.packageName(obj["target"] as? String) ?: throw bad("target must be a package name")
            val way = DropPolicy.shareWay(obj["way"] as? String, target) ?: throw bad("way must be a screen of target")
            val mime = (obj["mime"] as? String)?.takeIf { MIME.matches(it) } ?: throw bad("mime must be a type")
            val chat = obj["chat"]?.let { ChatId.parse(it) ?: throw bad("chat must be a chat of way") }
            return FsShare(obj["path"] as? String, obj["etag"] as? String, mime, target, way, chat)
        }

        private fun bad(why: String) = FsFailure("bad_request", why)

        private val MIME = Regex("[A-Za-z0-9][A-Za-z0-9.+-]*/[A-Za-z0-9][A-Za-z0-9.+-]*")
    }
}
