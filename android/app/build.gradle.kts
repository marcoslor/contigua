plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "app.contigua"
    compileSdk = 36

    defaultConfig {
        applicationId = "app.contigua"
        minSdk = 34
        targetSdk = 36
        // Shizuku user-service version: it is the daemon's version marker, so it
        // must be bumped on every install or the previously-bound service keeps
        // running instead of being replaced.
        versionCode = 149
        versionName = rootProject.file("../VERSION").readText().trim()
    }

    buildFeatures {
        aidl = true
        buildConfig = true
        compose = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    // Release signing comes from the environment, never from the repository
    // (docs/CONTRIBUTING.md, "Versions and releases"). Without it the release
    // APK is left unsigned and debug builds are unaffected.
    val releaseKeystore = System.getenv("CONTIGUA_KEYSTORE")
    signingConfigs {
        if (releaseKeystore != null) {
            create("release") {
                storeFile = file(releaseKeystore)
                storePassword = System.getenv("CONTIGUA_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("CONTIGUA_KEY_ALIAS")
                keyPassword = System.getenv("CONTIGUA_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            if (releaseKeystore != null) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    testOptions {
        unitTests {
            // Robolectric needs the merged resources and manifest.
            isIncludeAndroidResources = true
        }
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

dependencies {
    // Shizuku: run server/ as shell (UID 2000) with no hidden-API restrictions.
    implementation("dev.rikka.shizuku:api:13.1.5")
    implementation("dev.rikka.shizuku:provider:13.1.5")
    implementation("androidx.core:core-ktx:1.13.1")

    // Compose + Material 3 (versions from the BOM).
    val composeBom = platform("androidx.compose:compose-bom:2024.10.01")
    implementation(composeBom)
    androidTestImplementation(composeBom)
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")

    // QR scanning (the pair flow's consent step).
    implementation("com.google.android.gms:play-services-code-scanner:16.1.0")

    testImplementation("junit:junit:4.13.2")

    // Android's TLS provider on the JVM: the boot-5 pairing failure only shows
    // on Conscrypt, not on the JVM's SunJSSE (PathTlsJoinTest).
    testImplementation("org.conscrypt:conscrypt-openjdk-uber:2.5.2")

    // JVM screenshot tests: Robolectric + Roborazzi.
    testImplementation("org.robolectric:robolectric:4.14.1")
    testImplementation("androidx.test:core-ktx:1.6.1")
    testImplementation("androidx.test.ext:junit:1.2.1")
    testImplementation("androidx.compose.ui:ui-test-junit4")
    testImplementation("io.github.takahirom.roborazzi:roborazzi:1.32.2")
    testImplementation("io.github.takahirom.roborazzi:roborazzi-compose:1.32.2")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}

// Screenshot tests verify against the PNGs in app/src/test/screenshots: a changed
// pixel fails the test (the diff lands in build/outputs/roborazzi).
// -Proborazzi.record=true rewrites the PNGs (commit-ready);
// -Proborazzi.compare=true writes the diffs without failing.
val roborazziRecord = providers.gradleProperty("roborazzi.record").orNull == "true"
val roborazziCompare = providers.gradleProperty("roborazzi.compare").orNull == "true"
tasks.withType<Test>().configureEach {
    systemProperty("roborazzi.test.record", roborazziRecord.toString())
    systemProperty("roborazzi.test.compare", (roborazziCompare && !roborazziRecord).toString())
    systemProperty("roborazzi.test.verify", (!roborazziRecord && !roborazziCompare).toString())
    // The reference PNGs are an input: changing one reruns the tests.
    inputs.dir("src/test/screenshots")
        .withPropertyName("roborazziScreenshots")
        .withPathSensitivity(PathSensitivity.RELATIVE)
    if (roborazziRecord || roborazziCompare) outputs.upToDateWhen { false }
    // A failure names its class, test and message in the log, so it survives
    // the report artifact's expiry. Set for both levels: CI runs Gradle with -q.
    testLogging {
        listOf(quiet, lifecycle).forEach {
            it.events(org.gradle.api.tasks.testing.logging.TestLogEvent.FAILED)
            it.exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
            it.showStackTraces = true
        }
    }
}

// Runs the C4 harness (see tools/fakephone/deckctl.py) on the JVM with the same
// classpath as the unit tests. Prints "PORT=<n>" once it is listening.
val c4Harness by tasks.registering(JavaExec::class) {
    group = "verification"
    description = "Start the loopback protocol harness for interop testing with deckctl.py"
    dependsOn("compileDebugUnitTestKotlin")
    val ownClasses = files(
        layout.buildDirectory.dir("tmp/kotlin-classes/debug"),
        layout.buildDirectory.dir("tmp/kotlin-classes/debugUnitTest"),
        layout.buildDirectory.dir("intermediates/javac/debug/compileDebugJavaWithJavac/classes"),
    )
    classpath = configurations.getByName("debugUnitTestRuntimeClasspath") + ownClasses
    mainClass.set("app.contigua.c4.C4Harness")
    // Forward -Pc4args="..." to main().
    (project.findProperty("c4args") as String?)?.let { args = it.split(" ") }
}
