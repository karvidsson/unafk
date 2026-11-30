plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "dev.questremote"
    compileSdk = 35

    defaultConfig {
        applicationId = "dev.questremote"
        minSdk = 29
        targetSdk = 34
        versionCode = 3
        versionName = "0.3"
        ndk { abiFilters += "arm64-v8a" }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    // Built by scripts/build-bridge.sh from ../tsbridge.
    implementation(files("libs/tsbridge.aar"))
    implementation("com.google.zxing:core:3.5.3")
}
