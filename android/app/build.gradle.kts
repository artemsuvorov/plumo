plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "io.github.artemsuvorov.plumo"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.artemsuvorov.plumo"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // git2dart_binaries ships prebuilt libgit2, OpenSSL, and libssh2 for four
    // ABIs, and abiFilters does not remove a plugin's prebuilt libraries
    // (ADR-014, section 8). Flutter has no 32-bit x86 engine, so its copies
    // are never packaged. PLUMO_ABI=<abi> packages that ABI only, for the
    // ARM64-only release build run under the emulator's translation.
    packaging {
        jniLibs {
            val abis = listOf("arm64-v8a", "armeabi-v7a", "x86", "x86_64")
            val keep = System.getenv("PLUMO_ABI")
            require(keep == null || keep in abis) { "PLUMO_ABI must be one of $abis" }
            abis.filter { if (keep == null) it == "x86" else it != keep }
                .forEach { excludes += "lib/$it/**" }
        }
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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
