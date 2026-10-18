import groovy.json.JsonSlurper

// Clave de Google Maps desde navi_eyes/secrets.json (ignorado por Git). El
// mismo archivo se pasa a Dart con --dart-define-from-file=secrets.json.
val googleMapsApiKey: String = run {
    val secrets = rootProject.file("../secrets.json")
    if (!secrets.exists()) return@run ""
    @Suppress("UNCHECKED_CAST")
    val values = JsonSlurper().parse(secrets) as Map<String, Any?>
    (values["GOOGLE_MAPS_API_KEY"] as? String)
        ?.takeUnless { it.startsWith("PEGA_AQUI") }
        .orEmpty()
}

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.navieyes.navi_eyes"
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
        applicationId = "com.navieyes.navi_eyes"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["googleMapsApiKey"] = googleMapsApiKey
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
            // Conserva las clases que LiteRT usa desde código nativo (JNI).
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("com.google.ai.edge.litert:litert:2.1.5")
}
