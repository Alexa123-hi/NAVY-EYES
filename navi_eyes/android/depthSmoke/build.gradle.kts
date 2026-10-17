plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.navieyes.depthsmoke"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.navieyes.depthsmoke"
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
            "yolo26n_w8a32.tflite:segformer_b0_ade20k_float.tflite"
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
