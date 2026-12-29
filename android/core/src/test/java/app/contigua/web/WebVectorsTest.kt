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
    private val keys = Json.asList(all["keys"])!!.map(::obj)
    private val qr = WebKey(hex(keys[0]["key"]))
    private fun proof(name: String) = obj(proofs.single { it["name"] == name }["message"])

    @Test
    fun proofsSignTheseBytes() {
        for (p in proofs) {
            assertEquals(p["name"].toString(), p["signed"], Crypto.toHex(WebProof.signed(p["role"] as String, ends, hex(p["to"]))))
        }
    }

    @Test
    fun aBrowsersProofIsGoodForOneConnectionOneReceiverAndOneKey() {
        val new = proof("browser_to_new_phone")
        val known = proof("browser_to_pinned_phone")
        val invited = qr.invitation
        assertArrayEquals(browser, WebProof.check(new, ends, invited, null))
        assertArrayEquals(browser, WebProof.check(known, ends, phone, browser))
        assertNull("one that does not know this phone", WebProof.check(new, ends, phone, browser))
        assertNull("someone in the middle who has not seen the QR", WebProof.check(new, ends, WebKey(ByteArray(16)).invitation, null))
        assertNull("another browser", WebProof.check(known, ends, phone, phone))
        assertNull("another phone", WebProof.check(known, ends, browser, browser))
        assertNull("another connection", WebProof.check(new, WebEnds(ends.browser, ends.browser), invited, null))
        assertNull("the phone's own, sent back", WebProof.check(proof("phone_to_new_browser") - "key", ends, invited, null))
        assertNull(WebProof.check(new + ("more" to 1), ends, invited, null))
        assertNull(WebProof.check(new - "sig", ends, invited, null))
        assertNull(WebProof.check(new + ("sig" to "00".repeat(64)), ends, invited, null))
        assertNull("not on the curve", WebProof.check(new + ("point" to "04" + "11".repeat(64)), ends, invited, null))
        assertNull(WebProof.check(mapOf("t" to "hello"), ends, invited, null))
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
    fun aKeyGivesTheBoxTheNameAndThePasswordThePageHas() {
        for (k in keys) {
            val key = WebKey(hex(k["key"]))
            assertEquals(k["box"], key.box)
            assertEquals(k["writer"], key.writer)
            assertEquals(k["invitation"], Crypto.toHex(key.invitation))
            val name = k["name"] as String
            assertEquals(name, k["nonce"] as String + key.sign(k["nonce"] as String))
            assertEquals(k["pwd"], key.password(name))
            assertTrue(key.named(name))
            assertFalse("another key's", WebKey(ByteArray(32)).named(name))
            for (bad in listOf("", name.dropLast(1), name + "A", "b" + name.drop(1), name.dropLast(1) + if (name.last() == 'A') "B" else "A", name.replaceRange(3, 4, "\n"))) {
                assertFalse(bad, key.named(bad))
            }
        }
    }

    @Test
    fun cardsSealAndOpenToTheByte() {
        for (c in Json.asList(all["cards"])!!.map(::obj)) {
            val name = c["name"] as String
            val key = WebKey(hex(c["key"]))
            val card = key.open(hex(c["sealed"]))
            assertNotNull(name, card)
            assertEquals(name, c["plain"], String(card!!.encode()))
            assertEquals(name, c["sealed"], Crypto.toHex(key.seal(card, hex(c["nonce"]))))
            assertNull(WebKey(ByteArray(16)).open(hex(c["sealed"])))
            assertNull(key.open(hex(c["sealed"]).also { it[20]++ }))
            assertNull(key.open(ByteArray(8)))
        }
    }

    @Test
    fun aCardThatBreaksARuleIsRefused() {
        for (c in Json.asList(all["invalidCards"])!!.map(::obj)) {
            assertThrows(c["name"] as String, WebException::class.java) { WebCard.decode((c["plain"] as String).toByteArray()) }
        }
        assertThrows(WebException::class.java) { WebCard.decode(byteArrayOf(0xff.toByte())) }
        assertThrows("nor is one written", WebException::class.java) { WebCard("phone.local", 1, ByteArray(32)).encode() }
    }

    @Test
    fun anInvitationIsReadFromItsAddressAlone() {
        assertEquals(qr.box, WebInvite.parse("k=UVFRUVFRUVFRUVFRUVFRUQ")!!.box)
        for (bad in listOf(null, "", "k=", "k=short", "k=UVFRUVFRUVFRUVFRUVFRUQ&x=1", "i=UVFRUVFRUVFRUVFRUVFRUQ", "x=1&k=UVFRUVFRUVFRUVFRUVFRUQ")) assertNull(bad, WebInvite.parse(bad))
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
