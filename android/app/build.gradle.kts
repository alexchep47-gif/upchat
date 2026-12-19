plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing: the keystore file and its passwords are injected by
// GitHub Actions from repository secrets; nothing secret lives in git.
val releaseKeystore = file("release-keystore.jks")

android {
    namespace = "com.upchat.app"
    // Plugins (androidx.core 1.19, notifications, permissions) compile against 37.
    compileSdk = 37
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // Needed by flutter_local_notifications on older Android versions.
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "com.upchat.app"
        // Android 9 (API 28) is the supported compatibility floor.
        minSdk = 28
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (releaseKeystore.exists()) {
                storeFile = releaseKeystore
                storePassword = (System.getenv("UPCHAT_KEYSTORE_PASSWORD") ?: "").trim()
                keyAlias = (System.getenv("UPCHAT_KEY_ALIAS") ?: "upchat").trim()
                val keyPass = (System.getenv("UPCHAT_KEY_PASSWORD") ?: "").trim()
                keyPassword = keyPass.ifEmpty { storePassword }
            }
        }
    }

    buildTypes {
        debug {
            // Same key as release when CI provides it, so a debug APK can be
            // replaced by the release one without uninstalling.
            signingConfig = if (releaseKeystore.exists()) signingConfigs.getByName("release") else signingConfigs.getByName("debug")
        }
        release {
            signingConfig = if (releaseKeystore.exists()) signingConfigs.getByName("release") else signingConfigs.getByName("debug")
            isMinifyEnabled = false
            isShrinkResources = false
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

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
    // FileProvider: hands a verified update to Android's installer.
    implementation("androidx.core:core:1.13.1")
    // Day/night launch and window themes (res/values*/styles.xml).
    implementation("androidx.appcompat:appcompat:1.7.0")
}
