package app.contigua.ui.theme

import androidx.compose.material3.MotionScheme

/**
 * Motion (docs/DESIGN.md §2 Motion): Material 3 Expressive's spring scheme.
 * Screens read `MaterialTheme.motionScheme` (spatial specs for anything that
 * moves or grows, effects specs for fades and colour) and keep no easing or
 * duration of their own.
 *
 * Springs and the indeterminate indicator follow the system's animator
 * duration scale through Compose's `MotionDurationScale`: at 0 ("Remove
 * animations") a spring lands on its end value at once and an infinite
 * animation holds still.
 */
val ContiguaMotionScheme: MotionScheme = MotionScheme.expressive()
