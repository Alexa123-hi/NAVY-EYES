plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.navieyes.segmentationsmoke"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.navieyes.segmentationsmoke"
        minSdk = 23
        targetSdk = 36
        versionCode = 1
        versionName = "1.0"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    sourceSets {
        getByName("main").assets.srcDir("../../assets/models")
    }

    androidResources {
        ignoreAssetsPattern =
            "yolo26n_w8a32.tflite:depth_anything_v2_small_wi8_afp32.tflite:deeplabv3_mnv2_ade20k_float.tflite"
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation("com.google.ai.edge.litert:litert:2.1.5")
}
