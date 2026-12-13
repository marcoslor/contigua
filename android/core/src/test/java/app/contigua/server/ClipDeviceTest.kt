package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * SHARE-19 (#472): the device a clipboard read names. Contigua's window device
 * while it shares the phone's clipboard, else the phone's own device.
 */
class ClipDeviceTest {

    private fun device(id: Int, name: String? = WINDOW_DEVICE_NAME, shares: Boolean = true) =
        ClipDeviceCandidate(id, name, shares)

    @Test
    fun `SHARE-19 no virtual device reads as the phone's own device`() {
        assertEquals(DEVICE_ID_DEFAULT, clipReadDevice(emptyList()))
    }

    @Test
    fun `SHARE-19 Contigua's window device with a shared clipboard is the read device`() {
        assertEquals(8, clipReadDevice(listOf(device(8))))
    }

    @Test
    fun `SHARE-19 a window device with its own clipboard is never read`() {
        assertEquals(DEVICE_ID_DEFAULT, clipReadDevice(listOf(device(8, shares = false))))
    }

    @Test
    fun `SHARE-19 another app's virtual device is never read`() {
        assertEquals(DEVICE_ID_DEFAULT, clipReadDevice(listOf(device(3, name = "Other"), device(4, name = null))))
    }

    @Test
    fun `SHARE-19 Contigua's device is found among others`() {
        assertEquals(9, clipReadDevice(listOf(device(3, name = "Other"), device(9))))
    }

    @Test
    fun `SHARE-19 the phone's own id is never taken for a window device`() {
        assertEquals(DEVICE_ID_DEFAULT, clipReadDevice(listOf(device(DEVICE_ID_DEFAULT))))
    }
}
