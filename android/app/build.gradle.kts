plugins { id("com.android.application") }

dependencies {
    implementation("com.google.zxing:core:3.5.3")
    implementation("io.github.webrtc-sdk:android:150.7871.10")
    implementation("io.socket:socket.io-client:2.1.1")
}

android {
    namespace = "com.hackerixy.nyxianremote"
    compileSdk = 35
    ndkVersion = "27.2.12479018"

    defaultConfig {
        applicationId = "com.hackerixy.nyxianremote"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "1.0"
        ndk { abiFilters += listOf("arm64-v8a") }
        externalNativeBuild {
            cmake {
                cppFlags += listOf("-std=c++23", "-Wall", "-Wextra")
                arguments += listOf(
                    "-DVCPKG_TARGET_TRIPLET=arm64-android",
                    "-DVCPKG_MANIFEST_DIR=" + rootProject.projectDir.absolutePath,
                    "-DCMAKE_PROJECT_TOP_LEVEL_INCLUDES=" + System.getenv("VCPKG_ROOT") + "/scripts/buildsystems/vcpkg.cmake"
                )
            }
        }
    }

    externalNativeBuild {
        cmake { path = file("src/main/cpp/CMakeLists.txt"); version = "3.31.0" }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
