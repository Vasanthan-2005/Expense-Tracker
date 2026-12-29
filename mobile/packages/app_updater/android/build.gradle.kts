group = "com.myverse.app_updater"
version = "1.0"

plugins {
    id("com.android.library")
}

android {
    namespace = "com.myverse.app_updater"
    compileSdk = 36

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        minSdk = 24
    }
}
