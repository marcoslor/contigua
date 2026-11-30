// The pure Kotlin/JVM core: the protocol codec, pairing and the session and
// server logic, with no Android types (docs/ARCHITECTURE.md "Repo layout").
// There is no Android SDK on this classpath, so an android.* import here does
// not compile; the platform's side of each seam lives in :app.
plugins {
    id("org.jetbrains.kotlin.jvm")
    `java-test-fixtures`
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    // The session harness (SessionFixture, FakePlatform), shared with :app's
    // tests that drive a session over the platform's own classes.
    testFixturesImplementation("junit:junit:4.13.2")

    testImplementation("junit:junit:4.13.2")

    // Android's TLS provider on the JVM: the boot-5 pairing failure only shows
    // on Conscrypt, not on the JVM's SunJSSE (PathTlsJoinTest).
    testImplementation("org.conscrypt:conscrypt-openjdk-uber:2.5.2")
}

tasks.withType<Test>().configureEach {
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

// Runs the C4 harness (see tools/fakephone/deckctl.py) on the JVM with the
// unit tests' classpath. Prints "PORT=<n>" once it is listening.
val c4Harness by tasks.registering(JavaExec::class) {
    group = "verification"
    description = "Start the loopback protocol harness for interop testing with deckctl.py"
    classpath = sourceSets["test"].runtimeClasspath
    mainClass.set("app.contigua.c4.C4Harness")
    // Forward -Pc4args="..." to main().
    (project.findProperty("c4args") as String?)?.let { args = it.split(" ") }
}
