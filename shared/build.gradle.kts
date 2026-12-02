// Code both apps use: Tailscale sign-in and the device list, and the
// connection to a host (video, input, sound).
plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "dev.unafk.shared"
    compileSdk = 35
    defaultConfig { minSdk = 29 }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    // Each app packages the bridge itself; a library cannot embed another .aar.
    compileOnly(files("../app/libs/tsbridge.aar"))
    implementation("com.google.zxing:core:3.5.3")
}
