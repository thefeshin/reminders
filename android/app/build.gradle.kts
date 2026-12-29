import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

val versionPropsFile = rootProject.file("version.properties")
if (!versionPropsFile.isFile) {
    throw GradleException("Missing version file: ${versionPropsFile.absolutePath}")
}
val versionProps = Properties().apply {
    versionPropsFile.inputStream().use { load(it) }
}
val appVersionName = versionProps.getProperty("versionName")?.trim()?.takeIf { it.isNotEmpty() }
    ?: throw GradleException("versionName is missing in ${versionPropsFile.absolutePath}")
val appVersionCode = versionProps.getProperty("versionCode")?.trim()?.toIntOrNull()
    ?: throw GradleException("versionCode must be an integer in ${versionPropsFile.absolutePath}")

fun resolveSigningValue(name: String): String? =
    providers.gradleProperty(name).orNull?.trim()?.takeIf { it.isNotEmpty() }
        ?: providers.environmentVariable(name).orNull?.trim()?.takeIf { it.isNotEmpty() }

val wrKeystoreFilePath = resolveSigningValue("WR_KEYSTORE_FILE")
val wrKeystorePassword = resolveSigningValue("WR_KEYSTORE_PASSWORD")
val wrKeyAlias = resolveSigningValue("WR_KEY_ALIAS")
val wrKeyPassword = resolveSigningValue("WR_KEY_PASSWORD") ?: wrKeystorePassword

val wrKeystoreFile = wrKeystoreFilePath?.let { file(it) }
val hasCompleteReleaseSigning =
    wrKeystoreFile != null &&
        wrKeystoreFile.isFile &&
        wrKeystorePassword != null &&
        wrKeyAlias != null &&
        wrKeyPassword != null

android {
    namespace = "me.thefeshin.reminders"
    compileSdk = 37
    buildToolsVersion = "37.0.0"

    defaultConfig {
        applicationId = "me.thefeshin.reminders"
        minSdk = 28
        targetSdk = 37
        versionCode = appVersionCode
        versionName = appVersionName
    }

    signingConfigs {
        if (hasCompleteReleaseSigning) {
            create("release") {
                storeFile = wrKeystoreFile
                storePassword = wrKeystorePassword
                keyAlias = wrKeyAlias
                keyPassword = wrKeyPassword
            }
        }
    }

    buildTypes {
        release {
            isDebuggable = false
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            if (hasCompleteReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }

    lint {
        warningsAsErrors = false
        abortOnError = true
    }
}

dependencies {
    implementation(project(":core"))

    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.datastore.preferences)
    implementation(libs.androidx.work.runtime.ktx)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.kotlinx.serialization.json)

    val composeBom = platform(libs.androidx.compose.bom)
    implementation(composeBom)
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material.icons.extended)

    debugImplementation(libs.androidx.compose.ui.tooling)

    testImplementation(libs.junit4)
    testImplementation(libs.kotlinx.coroutines.test)
}

val verifyReleaseSigningConfig = tasks.register("verifyReleaseSigningConfig") {
    val keystorePath = wrKeystoreFilePath
    val keystoreExists = wrKeystoreFile?.isFile == true
    val hasStorePassword = wrKeystorePassword != null
    val hasKeyAlias = wrKeyAlias != null

    doLast {
        val missing = buildList {
            if (keystorePath == null) add("WR_KEYSTORE_FILE")
            if (!hasStorePassword) add("WR_KEYSTORE_PASSWORD")
            if (!hasKeyAlias) add("WR_KEY_ALIAS")
        }
        if (missing.isNotEmpty()) {
            throw GradleException(
                "Release signing configuration is missing: ${missing.joinToString(", ")}. " +
                    "Set WR_KEYSTORE_FILE, WR_KEYSTORE_PASSWORD, and WR_KEY_ALIAS " +
                    "(and optionally WR_KEY_PASSWORD) via Gradle properties or environment variables. " +
                    "Release builds will not fall back to the debug key."
            )
        }
        if (!keystoreExists) {
            throw GradleException(
                "Release keystore file not found at WR_KEYSTORE_FILE=$keystorePath."
            )
        }
    }
}

tasks.matching {
    it.name in setOf(
        "assembleRelease",
        "bundleRelease",
        "packageRelease",
        "validateSigningRelease",
        "signReleaseBundle"
    )
}.configureEach {
    dependsOn(verifyReleaseSigningConfig)
}
