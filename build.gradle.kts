plugins {
    id("com.android.application") version "8.9.1" apply false
    id("com.android.library") version "8.9.1" apply false
    id("org.jetbrains.kotlin.android") version "2.1.0" apply false
}

// Release builds are signed with the keystore named by UNAFK_KEYSTORE (with
// UNAFK_KEYSTORE_PASSWORD and, optionally, UNAFK_KEY_ALIAS). The keystore is
// never in this repository. Without it a release build comes out unsigned;
// debug builds are not affected. See scripts/release.sh.
subprojects {
    plugins.withId("com.android.application") {
        extensions.configure<com.android.build.api.dsl.ApplicationExtension> {
            val store = System.getenv("UNAFK_KEYSTORE") ?: return@configure
            val pass = System.getenv("UNAFK_KEYSTORE_PASSWORD")
            signingConfigs.create("release") {
                storeFile = file(store)
                storePassword = pass
                keyAlias = System.getenv("UNAFK_KEY_ALIAS") ?: "unafk"
                keyPassword = pass
            }
            buildTypes.getByName("release").signingConfig = signingConfigs.getByName("release")
        }
    }
}
