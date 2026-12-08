plugins {
    id("com.android.application") version "9.5.3"
}

android {
    namespace = "dev.questwindows"
    compileSdk {
        version = release(37) { minorApiLevel = 2 }
    }
    buildToolsVersion = "37.0.0"
    defaultConfig {
        applicationId = "dev.questwindows"
        minSdk = 34
        targetSdk = 34
        versionCode = 2
        versionName = "0.2"
    }
    packaging { resources.excludes.add("META-INF/LICENSE") }
}

dependencies {
    val spatial = "0.15.0"
    implementation("com.meta.spatial:meta-spatial-sdk:$spatial")
    implementation("com.meta.spatial:meta-spatial-sdk-toolkit:$spatial")
    implementation("com.meta.spatial:meta-spatial-sdk-vr:$spatial")
    implementation("com.meta.spatial:meta-spatial-sdk-isdk:$spatial")
}
