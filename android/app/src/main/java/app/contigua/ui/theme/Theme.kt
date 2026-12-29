package app.contigua.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialExpressiveTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext

/**
 * Contigua's Material 3 Expressive theme (docs/DESIGN.md §2). Dynamic color on
 * API 31+, the seeded Tonal Spot scheme below it, dark from the system, and the
 * expressive spring motion scheme ([ContiguaMotionScheme]). Colour, shapes and
 * type are passed explicitly, so the expressive theme changes motion only.
 */
@Composable
fun ContiguaTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    dynamicColor: Boolean = true,
    content: @Composable () -> Unit,
) {
    val context = LocalContext.current
    val hand = remember(context) { Motor(context.applicationContext) }
    val colorScheme = when {
        dynamicColor ->
            if (darkTheme) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        darkTheme -> DarkScheme
        else -> LightScheme
    }
    MaterialExpressiveTheme(
        colorScheme = colorScheme,
        motionScheme = ContiguaMotionScheme,
        shapes = Shapes(),
        typography = Typography(),
    ) { CompositionLocalProvider(LocalHand provides hand, content = content) }
}
