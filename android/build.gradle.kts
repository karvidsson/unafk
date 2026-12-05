// unafk: the same remote desktop for a phone or tablet with a monitor,
// keyboard and mouse plugged in.
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "dev.unafk.android"
    compileSdk = 36

    defaultConfig {
        applicationId = "dev.unafk.android"
        minSdk = 29
        targetSdk = 36
        versionCode = 13
        versionName = "0.1.1"
        ndk { abiFilters += "arm64-v8a" }
    }
    flavorDimensions += "distribution"
    productFlavors {
        create("direct") { dimension = "distribution" }
        create("play") { dimension = "distribution" }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    implementation(project(":shared"))
    // Built by scripts/build-bridge.sh from ../tsbridge.
    implementation(files("../app/libs/tsbridge.aar"))
}
