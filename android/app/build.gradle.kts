plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.goshawk.volleylive.volleylive"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.goshawk.volleylive.volleylive"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // Public package name used as RFC 8252 custom redirect scheme for Chrome Custom Tabs OAuth (PKCE).
        // Zero Google Client IDs or secrets are stored in Android build files.
        manifestPlaceholders["appAuthRedirectScheme"] = "com.goshawk.volleylive.volleylive"
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    // RootEncoder (pedroSG94) for hardware MediaCodec RTMP/RTMPS streaming and OpenGL ES filters
    implementation("com.github.pedroSG94.RootEncoder:library:2.5.4")

    // Kotlin Coroutines & AndroidX Lifecycle
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.7.3")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.6.2")

    // JSON serialization
    implementation("com.google.code.gson:gson:2.10.1")
}

