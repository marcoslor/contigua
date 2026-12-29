package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Test

/** [PAIR-43], [PAIR-45], [PATH-11] who gets in: every row of pairing.md's table. */
class AdmissionTest {

    private fun slots(vararg macs: Pair<String, SlotUse>) = AdmissionState(slots = mapOf(*macs))
    private val two = slots("a" to SlotUse.LIVE, "b" to SlotUse.LIVE)
    private val three = slots("a" to SlotUse.LIVE, "b" to SlotUse.LIVE, "c" to SlotUse.HANDING)

    private fun pinned(mac: String, join: Boolean = false) = AdmissionEvent.Connect(mac, pinned = true, join = join)
    private fun stranger(mac: String? = "z", join: Boolean = false) = AdmissionEvent.Connect(mac, pinned = false, join = join)

    private fun expect(answer: AdmissionAnswer, state: AdmissionState, event: AdmissionEvent) =
        assertEquals("$event", answer, Admission.decide(state, event))

    @Test
    fun `PAIR-43 a Mac with a slot is that slot's business, whatever the slot does`() {
        for (use in SlotUse.entries) for (join in listOf(false, true)) {
            expect(AdmissionAnswer.OwnSlot, slots("a" to use), pinned("a", join))
            expect(AdmissionAnswer.OwnSlot, three.copy(slots = three.slots + ("a" to use)), pinned("a", join))
        }
    }

    @Test
    fun `PAIR-43 up to three Macs get a slot and the next hears full`() {
        assertEquals(3, Admission.MAX_MACS)
        expect(AdmissionAnswer.NewSlot, AdmissionState(), pinned("d"))
        expect(AdmissionAnswer.NewSlot, slots("a" to SlotUse.LIVE), pinned("d"))
        expect(AdmissionAnswer.NewSlot, two, pinned("d"))
        expect(AdmissionAnswer.Full, three, pinned("d"))
        expect(AdmissionAnswer.NewSlot, two.copy(pairing = true), pinned("d"))
    }

    @Test
    fun `PAIR-43 with one ending the next Mac waits for it, one Mac for each`() {
        val ending = slots("a" to SlotUse.LIVE, "b" to SlotUse.DRAINING, "c" to SlotUse.DRAINING)
        expect(AdmissionAnswer.Await("b"), ending, pinned("d"))
        expect(AdmissionAnswer.Await("c"), ending.copy(awaited = setOf("b")), pinned("e"))
        expect(AdmissionAnswer.Full, ending.copy(awaited = setOf("b", "c")), pinned("f"))
        expect(AdmissionAnswer.NewSlot, slots("b" to SlotUse.DRAINING), pinned("d"))
    }

    @Test
    fun `PATH-11 a join needs a session of its own`() {
        expect(AdmissionAnswer.NoSession, AdmissionState(), pinned("d", join = true))
        expect(AdmissionAnswer.NoSession, three, pinned("d", join = true))
        for (state in listOf(AdmissionState(), two, three)) expect(AdmissionAnswer.Busy, state, stranger(join = true))
    }

    @Test
    fun `PAIR-45 one pairing at a time, in a place that is no slot`() {
        for (mac in listOf("z", null, "a")) {
            expect(AdmissionAnswer.PairingPlace, two, stranger(mac))
            expect(AdmissionAnswer.Busy, two.copy(pairing = true), stranger(mac))
            expect(AdmissionAnswer.Full, three, stranger(mac))
            expect(AdmissionAnswer.Full, three.copy(pairing = true), stranger(mac))
        }
        expect(AdmissionAnswer.PairingPlace, AdmissionState(), AdmissionEvent.Connect(null, pinned = true))
    }

    @Test
    fun `PAIR-45 an allowed pairing gets a slot, or a late full`() {
        expect(AdmissionAnswer.NewSlot, two.copy(pairing = true), AdmissionEvent.Paired("z"))
        expect(AdmissionAnswer.Full, three.copy(pairing = true), AdmissionEvent.Paired("z"))
        expect(AdmissionAnswer.Busy, two.copy(pairing = true), AdmissionEvent.Paired("a"))
    }

    @Test
    fun `PAIR-43 the log names no Mac`() {
        val answers = listOf(
            AdmissionAnswer.OwnSlot, AdmissionAnswer.NewSlot, AdmissionAnswer.PairingPlace, AdmissionAnswer.Await("secret"),
            AdmissionAnswer.Full, AdmissionAnswer.Busy, AdmissionAnswer.NoSession,
        )
        assertEquals(answers.size, answers.map(Admission::describe).toSet().size)
        assertEquals("wait", Admission.describe(AdmissionAnswer.Await("secret")))
    }
}
