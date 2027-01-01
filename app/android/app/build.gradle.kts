import java.io.FileInputStream
import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
}

// Release signing key. key.properties (next to this folder, in android/) and
// the .jks file stay on the developer's PC and are never committed.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

// Google Play build: `flutter build appbundle --dart-define=STORE=play`
// (release-play.ps1). Flutter hands dart-defines to Gradle as base64 entries.
// Play builds get FCM everywhere, so they leave out the always-on
// connection service (specialUse) and the battery-exemption permission,
// which Google Play reviews strictly. The website APK keeps both.
val isPlayBuild: Boolean = (project.findProperty("dart-defines") as String?)
    ?.split(",")
    ?.any {
        try {
            String(Base64.getDecoder().decode(it.trim())) == "STORE=play"
        } catch (_: IllegalArgumentException) {
            false
        }
    } ?: false

android {
    // Kotlin package of the code; the app's identity is applicationId below.
    namespace = "com.example.zymo_call"
    // 37: flutter_local_notifications and androidx.core 1.19 need it (compile only;
    // targetSdk and minSdk stay as they are).
    compileSdk = 37
    ndkVersion = "30.0.16248370"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // Needed by flutter_local_notifications (message notifications).
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        // The app's identity on Android. Changed from the template's
        // com.example.zymo_call in 2.8.0: Play Protect flagged that build.
        applicationId = "com.zymoweb.zymocall"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // flutter_webrtc requires minSdk >= 24
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    if (isPlayBuild) {
        // Merged over src/main/AndroidManifest.xml for release builds only.
        sourceSets.getByName("release").manifest.srcFile("src/play/AndroidManifest.xml")
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            // The real release key when key.properties is there; otherwise
            // the debug key, only so `flutter run --release` still works.
            signingConfig = if (keystorePropertiesFile.exists())
                signingConfigs.getByName("release")
            else
                signingConfigs.getByName("debug")
        }
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

// Release APKs ship 64-bit ARM only (about 58 MB smaller). The Flutter plugin
// sets its own ABI list, which overrides ndk.abiFilters, so the other ABI
// folders are dropped here at packaging time, after Flutter has configured the
// build. This also keeps the APK whole when it is built with
// --target-platform android-arm64: flutter_webrtc ships WebRTC for every ABI,
// so an x86_64 or 32-bit ARM folder would otherwise hold WebRTC without
// libflutter.so and crash at launch. Debug builds keep every ABI so the x86_64
// emulator still works.
// The Google Play bundle also keeps 32-bit ARM (armeabi-v7a): many older and
// low-cost phones run a 32-bit Android and could not install an arm64-only
// build. Play sends each phone only its own ABI, so the download size for
// 64-bit phones does not change.
androidComponents {
    onVariants(selector().withBuildType("release")) { variant ->
        val dropped = mutableListOf("lib/x86_64/**", "lib/x86/**")
        if (!isPlayBuild) dropped.add("lib/armeabi-v7a/**")
        variant.packaging.jniLibs.excludes.addAll(dropped)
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
