plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

val releaseStoreFile = System.getenv("BRIDGEY_ANDROID_KEYSTORE")
val releaseStorePassword = System.getenv("BRIDGEY_ANDROID_STORE_PASSWORD")
val releaseKeyAlias = System.getenv("BRIDGEY_ANDROID_KEY_ALIAS")
val releaseKeyPassword = System.getenv("BRIDGEY_ANDROID_KEY_PASSWORD")

android {
    namespace = "dev.bridgey.android"
    compileSdk = 36

    defaultConfig {
        applicationId = "dev.bridgey.android"
        minSdk = 26
        targetSdk = 36
        versionCode = 60
        versionName = "0.11.0-alpha.2"
    }

    signingConfigs {
        if (releaseStoreFile != null && releaseStorePassword != null && releaseKeyAlias != null && releaseKeyPassword != null) {
            create("release") {
                storeFile = file(releaseStoreFile)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }
    // Keep every translation available to the in-app picker, including offline.
    bundle { language { enableSplit = false } }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = signingConfigs.findByName("release")
        }
    }

    buildFeatures { compose = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    // Lightweight ML-KEM API only. Leave the system and AndroidKeyStore providers intact.
    implementation("org.bouncycastle:bcprov-jdk18on:1.87")
    implementation("com.google.android.play:app-update:2.1.0")
    // Play Core brings in Fragment 1.0, which predates Activity Result launchers.
    implementation("androidx.fragment:fragment:1.8.9")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
    implementation(project(":core:discovery"))
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.compose.material3:material3:1.3.1")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    testImplementation("junit:junit:4.13.2")
    // The local JVM's android.jar only contains throwing stubs for JSONObject.
    testImplementation("org.json:json:20260814")
}

val macTestPeer = providers.gradleProperty("bridgey.macTestPeer")
tasks.withType<org.gradle.api.tasks.testing.Test>().configureEach {
    systemProperty("bridgey.repoRoot", rootProject.projectDir.parentFile.absolutePath)
    if (macTestPeer.isPresent) {
        inputs.file(macTestPeer.get())
        systemProperty("bridgey.macTestPeer", macTestPeer.get())
        testLogging.events("passed", "failed", "skipped")
    } else {
        exclude("**/MacInteropTest*")
    }
}
