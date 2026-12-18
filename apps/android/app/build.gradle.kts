import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

android {
    namespace = "app.dingpin.remote"
    compileSdk = 35
    ndkVersion = "28.2.13676358"

    defaultConfig {
        applicationId = "app.tally.remote"
        minSdk = 26
        targetSdk = 35
        versionCode = 10002
        versionName = "1.0.2"

        ndk {
            abiFilters += listOf("arm64-v8a")
        }

        externalNativeBuild {
            cmake {
                cppFlags += listOf("-std=c++17", "-O2")
                arguments += listOf("-DANDROID_STL=c++_shared")
            }
        }

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    val keystorePropsFile = rootProject.file("keystore.properties")
    val keystoreProps = Properties()
    if (keystorePropsFile.exists()) {
        keystorePropsFile.inputStream().use { keystoreProps.load(it) }
    }
    val relStoreFilePath = System.getenv("TALLY_KEYSTORE_FILE")
        ?: keystoreProps.getProperty("storeFile")
    val relStorePass = System.getenv("TALLY_KEYSTORE_PASSWORD")
        ?: keystoreProps.getProperty("storePassword")
    val relKeyAlias = System.getenv("TALLY_KEY_ALIAS")
        ?: keystoreProps.getProperty("keyAlias")
    val relKeyPass = System.getenv("TALLY_KEY_PASSWORD")
        ?: keystoreProps.getProperty("keyPassword")
    val hasReleaseSigning = !relStoreFilePath.isNullOrBlank() &&
        !relStorePass.isNullOrBlank() &&
        !relKeyAlias.isNullOrBlank() &&
        !relKeyPass.isNullOrBlank() &&
        file(relStoreFilePath).exists()

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(relStoreFilePath!!)
                storePassword = relStorePass
                keyAlias = relKeyAlias
                keyPassword = relKeyPass
            }
        }
    }

    buildTypes {
        create("diagnostics") {
            initWith(getByName("debug"))
            applicationIdSuffix = ".diagnostics"
            matchingFallbacks += "debug"
            resValue("string", "app_name", "Tally 调试版")
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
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

    packaging {
        jniLibs {
            useLegacyPackaging = false
        }
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.10.01")
    implementation(composeBom)

    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")

    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")

    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")
    implementation("org.rustls:rustls-platform-verifier:0.2.0")

    // 100% offline QR code scanner (no Google Play Services required on HyperOS)
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.9.0")
}
