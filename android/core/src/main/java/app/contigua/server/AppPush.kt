package app.contigua.server

import app.contigua.e2ee.IdentityPin
import app.contigua.proto.Json

/**
 * The app's `setPairedClients` payload, read once for both of its readers: the
 * shell service and the app's own listener (PAIR-39). The declared fingerprint
 * counts only when it matches the certificate it came with; otherwise [linked]
 * carries no identity, which [AppLink] treats as the app being gone.
 */
class AppPush private constructor(
    val deviceId: String?,
    val deviceName: String?,
    val linked: AppLink.Event.AppPushed,
    /** Records without a 64-hex pin: not Macs that can be verified, so left out. */
    val skipped: Int,
    /** PHONE-24: Forget all also removes the companion association. */
    val forgetAssociation: Boolean,
    /** NOTIFY-2: this phone has given Contigua notification access before. */
    val notifyHeld: Boolean,
) {
    companion object {
        /** Null when [json] is not an object: the push says nothing. */
        fun parse(json: String): AppPush? {
            val obj = runCatching { Json.parseObject(json) }.getOrNull() ?: return null
            val self = Json.asObject(obj["self"])
            val certPem = self?.let { Json.str(it["certPem"]) }.orEmpty()
            val keyP8 = self?.let { Json.str(it["keyP8"]) }.orEmpty()
            val declared = Json.str(obj["identityFp"]).orEmpty()
            val records = Json.asList(obj["clients"]).orEmpty().mapNotNull { entry ->
                val m = Json.asObject(entry) ?: return@mapNotNull null
                val id = Json.str(m["clientId"]) ?: return@mapNotNull null
                val pin = Json.str(m["macFp"]) ?: return@mapNotNull null
                PairedClient(id, Json.str(m["name"]) ?: "Mac", pin.lowercase())
            }
            val pairs = records.filter { it.macFpHex.length == 64 }
            return AppPush(
                deviceId = Json.str(obj["deviceId"])?.takeIf { it.isNotEmpty() },
                deviceName = Json.str(obj["deviceName"])?.takeIf { it.isNotEmpty() },
                linked = AppLink.Event.AppPushed(IdentityPin.verified(declared, certPem), certPem, keyP8, pairs),
                skipped = records.size - pairs.size,
                forgetAssociation = Json.bool(obj["forgetAssociation"]) == true,
                notifyHeld = Json.bool(obj["notifyHeld"]) == true,
            )
        }
    }
}
