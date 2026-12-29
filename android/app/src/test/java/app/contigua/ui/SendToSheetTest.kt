package app.contigua.ui

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performSemanticsAction
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.app.ConnectedMac
import app.contigua.ui.theme.ContiguaTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** [SHARE-39] "Send to": one tap, one Mac, and a Mac that leaves loses its row. */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34], qualifiers = "w412dp-h915dp-420dpi")
class SendToSheetTest {

    @get:Rule
    val compose = createComposeRule()

    private val studio = ConnectedMac("c1", "Studio Mac")
    private val book = ConnectedMac("c2", "MacBook")

    private var macs by mutableStateOf(listOf(book, studio))
    private val picked = mutableListOf<ConnectedMac>()
    private var nobody = 0
    private var gone = 0

    private fun show() {
        compose.setContent {
            ContiguaTheme(darkTheme = false, dynamicColor = false) {
                SendToSheet(macs, ready = true, onPick = picked::add, onNobody = { nobody++ }, onGone = { gone++ })
            }
        }
        compose.waitForIdle()
    }

    private fun tap(name: String) = compose.onNodeWithText(name).performSemanticsAction(SemanticsActions.OnClick)

    @Test
    fun `SHARE-39 a tap sends to that Mac once and the sheet goes`() {
        show()
        assertTrue("the Mac used last is on top",
            compose.onNodeWithText("MacBook").getUnclippedBoundsInRoot().top <
                compose.onNodeWithText("Studio Mac").getUnclippedBoundsInRoot().top)
        tap("Studio Mac")
        compose.waitForIdle()
        assertEquals(listOf(studio), picked)
        assertEquals(1, gone)
        assertEquals(0, nobody)
    }

    @Test
    fun `SHARE-39 a Mac that leaves loses its row and the last one still waits for a tap`() {
        show()
        macs = listOf(studio)
        compose.waitForIdle()
        compose.onAllNodesWithText("MacBook").assertCountEquals(0)
        assertTrue(picked.isEmpty())
        assertEquals(0, gone)
        tap("Studio Mac")
        assertEquals(listOf(studio), picked)
    }

    @Test
    fun `SHARE-39 with no Mac left the sheet says so and closes`() {
        show()
        macs = emptyList()
        compose.waitForIdle()
        assertEquals(1, nobody)
        assertEquals(1, gone)
        assertTrue(picked.isEmpty())
    }
}
