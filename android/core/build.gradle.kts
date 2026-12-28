import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.serialization)
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
        freeCompilerArgs.add("-Xjsr305=strict")
    }
}

dependencies {
    implementation(libs.kotlinx.serialization.json)

    testImplementation(platform(libs.junit.bom))
    testImplementation(libs.junit.jupiter)
    testRuntimeOnly(libs.junit.platform.launcher)
}

tasks.withType<Test>().configureEach {
    useJUnitPlatform()
    testLogging {
        showStandardStreams = true
        events("failed", "skipped")
    }

    val gradleFixturesProp = providers.gradleProperty("wrFixtures").orNull
    val envFixtures = providers.environmentVariable("WR_FIXTURES").orNull
    val defaultFixturesDir = rootProject.projectDir.resolve("../spec/fixtures").canonicalPath

    inputs.property("wrFixturesProperty", gradleFixturesProp ?: "")
    inputs.property("wrFixturesEnv", envFixtures ?: "")
    outputs.upToDateWhen { false }
    outputs.cacheIf { false }

    if (gradleFixturesProp != null) {
        systemProperty("WR_FIXTURES", gradleFixturesProp)
    } else {
        System.getProperty("WR_FIXTURES")?.let { systemProperty("WR_FIXTURES", it) }
        System.getProperty("wr.fixtures")?.let { systemProperty("wr.fixtures", it) }
    }
    systemProperty("wr.fixtures.default", defaultFixturesDir)
}
