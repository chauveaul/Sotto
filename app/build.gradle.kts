plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.accrescent.bundletool)
}

android {
    namespace = "dev.chauveau.sotto"
    compileSdk = 35
    ndkVersion = "27.1.12297006"

    defaultConfig {
        applicationId = "dev.chauveau.sotto"
        minSdk = 29
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"

        ndk {
            abiFilters += listOf("arm64-v8a")
        }
    }

    signingConfigs {
        create("release") {
            val keystorePath = System.getenv("SOTTO_KEYSTORE_PATH")
            if (!keystorePath.isNullOrBlank() && file(keystorePath).exists()) {
                storeFile = file(keystorePath)
                storePassword = System.getenv("SOTTO_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("SOTTO_KEY_ALIAS")
                keyPassword = System.getenv("SOTTO_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            val hasReleaseKey = !System.getenv("SOTTO_KEYSTORE_PATH").isNullOrBlank()
            signingConfig = if (hasReleaseKey) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
        debug {
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }

    // Omit Google's encrypted DependencyInfoBlock for F-Droid / IzzyOnDroid reproducible builds
    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }

    // Keep ONNX/ORT model assets uncompressed so native memory mapping works cleanly
    androidResources {
        noCompress += listOf("onnx", "ort", "gguf", "txt")
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

bundletool {
    val keystorePath = System.getenv("SOTTO_KEYSTORE_PATH")
    if (!keystorePath.isNullOrBlank() && file(keystorePath).exists()) {
        signingConfig {
            storeFile = file(keystorePath)
            storePassword = System.getenv("SOTTO_KEYSTORE_PASSWORD")
            keyAlias = System.getenv("SOTTO_KEY_ALIAS")
            keyPassword = System.getenv("SOTTO_KEY_PASSWORD")
        }
    }
}

dependencies {
    implementation(project(":core-audio"))
    implementation(project(":core-asr"))
    implementation(project(":core-cleanup"))
    implementation(project(":core-storage"))

    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.viewmodel.ktx)
    implementation(libs.androidx.lifecycle.service)
    implementation(libs.androidx.activity.compose)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.ui)
    implementation(libs.androidx.ui.graphics)
    implementation(libs.androidx.ui.tooling.preview)
    implementation(libs.androidx.material3)
    implementation(libs.androidx.material.icons.extended)
    implementation(libs.kotlinx.coroutines.android)

    debugImplementation(libs.androidx.ui.tooling)

    testImplementation(libs.junit)
    androidTestImplementation(libs.androidx.junit)
    androidTestImplementation(libs.androidx.espresso.core)
}
