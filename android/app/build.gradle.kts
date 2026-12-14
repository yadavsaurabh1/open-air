import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing key, from android/key.properties (storeFile, storePassword, keyAlias, keyPassword).
val keys = Properties().apply {
    rootProject.file("key.properties").takeIf { it.exists() }?.inputStream()?.use { load(it) }
}

android {
    namespace = "app.openair.openair"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "app.openair.openair"
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // ciadpi, xray and usque run as programs, so they must be unpacked onto disk.
    packaging {
        jniLibs {
            useLegacyPackaging = true
            // a plugin ships a 32-bit library on its own; without Flutter's beside it, Play would offer
            // the app to 32-bit phones it can't run on
            excludes += setOf("lib/armeabi-v7a/**", "lib/x86/**")
        }
    }

    signingConfigs {
        if (keys.isNotEmpty()) {
            create("release") {
                storeFile = rootProject.file(keys.getProperty("storeFile"))
                storePassword = keys.getProperty("storePassword")
                keyAlias = keys.getProperty("keyAlias")
                keyPassword = keys.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// The first build downloads xray and usque and builds ciadpi and hev-socks5-tunnel into jniLibs.
val fetchHelpers by tasks.registering(Exec::class) {
    val libs = file("src/main/jniLibs/arm64-v8a")
    onlyIf { listOf("libxray.so", "libciadpi.so", "libusque.so", "libhev-socks5-tunnel.so").any { !File(libs, it).exists() } }
    workingDir = rootProject.projectDir.parentFile
    commandLine("sh", "tools/fetch_helpers.sh", "android")
    doFirst { environment("ANDROID_NDK_HOME", android.ndkDirectory.path) }
}

tasks.named("preBuild") { dependsOn(fetchHelpers) }
