plugins {
    id("com.android.application") version "9.1.1" apply false
    // :app uses AGP 9's built-in Kotlin (no kotlin-android plugin); this
    // version is the Kotlin Gradle plugin that AGP and :core compile with.
    id("org.jetbrains.kotlin.jvm") version "2.2.20" apply false
    id("org.jetbrains.kotlin.plugin.compose") version "2.2.20" apply false
}
