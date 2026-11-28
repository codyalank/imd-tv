// Pure Kotlin/JVM: sync decisions, clock math and relay protocol. No Android deps, so
// `./gradlew :sync:test` runs on the Mac. org.json is part of the Android platform, so it is
// compileOnly here (bundling it into the APK would clash with the framework copy).
plugins {
    alias(libs.plugins.kotlin.jvm)
}

kotlin {
    jvmToolchain(17)
}

dependencies {
    compileOnly("org.json:json:20240303")
    testImplementation("org.json:json:20240303")
    testImplementation(kotlin("test-junit"))
    testImplementation("junit:junit:4.13.2")
}
