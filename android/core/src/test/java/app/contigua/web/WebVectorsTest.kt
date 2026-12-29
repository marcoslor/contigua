package app.contigua.web

import app.contigua.e2ee.KeyPin
import app.contigua.e2ee.PairingCodeV2
import app.contigua.proto.Crypto
import app.contigua.proto.Json
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.security.KeyPairGenerator
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec

/** WEB-3, WEB-4, WEB-6, WEB-8: the phone against protocol/vectors/web.json, which the page is held to as well. */
class WebVectorsTest {
    private val root = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "protocol/vectors").isDirectory }
    private val all = Json.parseObject(File(root, "protocol/vectors/web.json").readText())
    private fun obj(v: Any?) = Json.asObject(v)!!
    private fun hex(v: Any?) = unhex(v as String)
    private val ends = obj(all["ends"]).let { WebEnds(hex(it["browser"]), hex(it["phone"])) }
    private val ids = obj(all["identities"])
    private val browser = hex(ids["browser"])
    private val phone = hex(ids["phone"])
    private val proofs = Json.asList(all["proofs"])!!.map(::obj)
    private fun proof(name: String) = obj(proofs.single { it["name"] == name }["message"])

    @Test
    fun proofsSignTheseBytes() {
        for (p in proofs) {
            assertEquals(p["name"].toString(), p["signed"], Crypto.toHex(WebProof.signed(p["role"] as String, ends, (p["receiver"] as String?)?.let(::unhex))))
        }
    }

    @Test
    fun aBrowsersProofIsGoodForOneConnectionOneReceiverAndOneKey() {
        val new = proof("browser_to_new_phone")
        val known = proof("browser_to_pinned_phone")
        assertArrayEquals(browser, WebProof.check(new, ends, phone, null))
        assertArrayEquals(browser, WebProof.check(known, ends, phone, browser))
        assertArrayEquals(browser, WebProof.check(known, ends, phone, null))
        assertNull("one that does not know this phone", WebProof.check(new, ends, phone, browser))
        assertNull("another browser", WebProof.check(known, ends, phone, phone))
        assertNull("another phone", WebProof.check(known, ends, browser, browser))
        assertNull("another connection", WebProof.check(new, WebEnds(ends.browser, ends.browser), phone, null))
        assertNull("the phone's own, sent back", WebProof.check(proof("phone_to_new_browser") - "note" - "phone", ends, phone, null))
        assertNull(WebProof.check(new + ("more" to 1), ends, phone, null))
        assertNull(WebProof.check(new - "sig", ends, phone, null))
        assertNull(WebProof.check(new + ("sig" to "00".repeat(64)), ends, phone, null))
        assertNull("not on the curve", WebProof.check(new + ("point" to "04" + "11".repeat(64)), ends, phone, null))
        assertNull(WebProof.check(mapOf("t" to "hello"), ends, phone, null))
    }

    @Test
    fun thePhonesOwnProofChecks() {
        val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        val me = WebIdentity(pair.private, pair.public as ECPublicKey)
        // Many, because a short r or s is rare and has its own encoding.
        repeat(300) {
            val sig = me.sign(byteArrayOf(it.toByte()))
            assertEquals(64, sig.size)
        }
        val made = WebProof.prove(me, ends, browser)
        assertEquals(setOf("t", "point", "sig"), made.keys)
        val key = java.security.KeyFactory.getInstance("EC").generatePublic(java.security.spec.ECPublicKeySpec((pair.public as ECPublicKey).w, (pair.public as ECPublicKey).params))
        val verifier = java.security.Signature.getInstance("SHA256withECDSAinP1363Format").apply { initVerify(key) }
        verifier.update(WebProof.signed(WebProof.PHONE, ends, browser))
        assertTrue(verifier.verify(hex(made["sig"])))
        assertArrayEquals(KeyPin.digest(hex(made["point"])), me.fingerprint)
    }

    @Test
    fun theSixDigitsAreThePagesToo() {
        assertEquals(all["binding"], Crypto.toHex(ends.binding()))
        val p = obj(all["pairing"])
        assertEquals(p["code"], PairingCodeV2.codeHex(PairingCodeV2.code(ends.binding(), browser, phone, hex(p["computerNonce"]), hex(p["phoneNonce"]))))
    }

    @Test
    fun notesSealAndOpenToTheByte() {
        for (n in Json.asList(all["notes"])!!.map(::obj)) {
            val name = n["name"] as String
            val note = WebSeal.open(hex(n["key"]), n["direction"] as String, n["address"] as String, hex(n["sealed"]))
            assertNotNull(name, note)
            assertEquals(name, n["plain"], String(note!!.encode()))
            assertEquals(name, n["sealed"], Crypto.toHex(WebSeal.seal(hex(n["key"]), n["direction"] as String, n["address"] as String, note, hex(n["nonce"]))))
            val other = if (n["direction"] == "offer") "answer" else "offer"
            assertNull(WebSeal.open(hex(n["key"]), other, n["address"] as String, hex(n["sealed"])))
            assertNull(WebSeal.open(hex(n["key"]), n["direction"] as String, "elsewhere", hex(n["sealed"])))
            assertNull(WebSeal.open(ByteArray(16), n["direction"] as String, n["address"] as String, hex(n["sealed"])))
            assertNull(WebSeal.open(hex(n["key"]), n["direction"] as String, n["address"] as String, hex(n["sealed"]).also { it[20]++ }))
        }
        assertNull(WebSeal.open(ByteArray(16), "offer", "invitation", ByteArray(8)))
        assertNull(WebSeal.open(ByteArray(16), "offer", "invitation", ByteArray(WebSeal.MAX_SEALED + 1)))
    }

    @Test
    fun aNoteThatBreaksARuleIsRefused() {
        for (n in Json.asList(all["invalidNotes"])!!.map(::obj)) {
            assertThrows(n["name"] as String, WebException::class.java) { WebNote.decode((n["plain"] as String).toByteArray()) }
        }
        assertThrows(WebException::class.java) { WebNote.decode(byteArrayOf(0xff.toByte())) }
    }

    @Test
    fun sdpIsWrittenHereAndReadStrictly() {
        val sdp = """
            v=0
            a=ice-ufrag:aB3+
            a=ice-pwd:abcdefghijklmnopqrstuv
            a=fingerprint:sha-256 ${List(32) { "AB" }.joinToString(":")}
            a=candidate:1 1 UDP 100 192.168.1.5 4000 typ host
            a=candidate:2 1 UDP 300 10.9.9.9 4001 typ host
            a=candidate:3 1 UDP 200 fd00::5 4002 typ host
            a=candidate:4 1 UDP 400 203.0.113.5 4003 typ srflx raddr 0.0.0.0 rport 0
            a=candidate:5 1 TCP 500 192.168.1.5 9 typ host tcptype active
        """.trimIndent().replace("\n", "\r\n")
        val note = WebNote.fromSdp(sdp) { it != "10.9.9.9" }
        assertEquals(listOf(WebCandidate("fd00::5", 4002, 200), WebCandidate("192.168.1.5", 4000, 100)), note.candidates)
        assertThrows(WebException::class.java) { WebNote.fromSdp(sdp.replace("a=candidate:1", "a=ice-ufrag:else\r\na=x")) { true } }
        assertThrows(WebException::class.java) { WebNote.fromSdp(sdp.replace("sha-256", "sha-1")) { true } }
        val offer = WebNote("aB3+", "p".repeat(22), ByteArray(32), listOf(WebCandidate("6f1c2a9e-3b4d-4e5f-8a6b-7c8d9e0f1a2b.local", 1, 2), WebCandidate("10.0.0.1", 3, 4))).toOffer()
        assertFalse(".local" in offer || "end-of-candidates" in offer)
        assertTrue("a=candidate:1 1 udp 4 10.0.0.1 3 typ host\r\n" in offer && "a=setup:actpass\r\n" in offer)
    }

    @Test
    fun anInvitationIsReadFromItsAddressAlone() {
        val id = "a".repeat(21) + "A"
        val invite = WebInvite.parse("i=$id&k=UVFRUVFRUVFRUVFRUVFRUQ")!!
        assertEquals(id, invite.id)
        assertArrayEquals(ByteArray(16) { 0x51 }, invite.key)
        for (bad in listOf(null, "", "i=$id", "k=$id&i=$id", "i=$id&k=short", "i=$id&k=$id&x=1", "i=../../x&k=$id")) assertNull(bad, WebInvite.parse(bad))
    }

    @Test
    fun onlyTheNetworksOwnRangeIsLocal() {
        fun ip(s: String) = java.net.InetAddress.getByName(s).address
        val nets = listOf(ip("192.168.4.20") to 22, ip("fd00:1::2") to 64)
        for (yes in listOf("192.168.4.1", "192.168.7.255", "fd00:1::ffff")) assertTrue(yes, onLink(ip(yes), nets))
        for (no in listOf("192.168.8.1", "10.0.0.1", "fd00:2::2", "2001:db8::1")) assertFalse(no, onLink(ip(no), nets))
        assertFalse(onLink(ip("10.0.0.1"), emptyList()))
        assertFalse("a network of everything is none", onLink(ip("8.8.8.8"), listOf(ip("192.168.4.7") to 0)))
    }
}
