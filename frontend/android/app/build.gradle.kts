import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 读取 Android 版本号配置（与桌面端 pubspec.yaml 保持同版同发）
val androidVersionProperties = Properties()
val androidVersionPropertiesFile = rootProject.file("android_version.properties")
if (androidVersionPropertiesFile.exists()) {
    FileInputStream(androidVersionPropertiesFile).use { androidVersionProperties.load(it) }
}
val gmMajor = (androidVersionProperties.getProperty("versionMajor") ?: "0").trim()
val gmMinor = (androidVersionProperties.getProperty("versionMinor") ?: "0").trim()
val gmPatch = (androidVersionProperties.getProperty("versionPatch") ?: "0").trim()
val gmBuild = (androidVersionProperties.getProperty("versionBuild") ?: "100").trim().toInt()
val gmVersionName = "$gmMajor.$gmMinor.$gmPatch.$gmBuild"
val gmVersionCode = gmBuild

// 读取签名配置（key.properties 已被 .gitignore 忽略，keystore 存放在仓库外）
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

android {
    namespace = "com.grademonitor.app"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.grademonitor.app"
        minSdk = 24
        targetSdk = 35
        versionCode = gmVersionCode
        versionName = gmVersionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                val storeFilePath = keystoreProperties.getProperty("storeFile")
                    ?: error("key.properties missing storeFile")
                storeFile = file(storeFilePath)
                storePassword = keystoreProperties.getProperty("storePassword")
                    ?: error("key.properties missing storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                    ?: error("key.properties missing keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                    ?: error("key.properties missing keyPassword")
                // 同时启用 v1 (JAR) 与 v2 (APK Signature Scheme v2) 双签，
                // 兼容 Android 8.0/8.1 (API 26/27) 及老 EMUI 安装器与 getPackageArchiveInfo 证书解析
                enableV1Signing = true
                enableV2Signing = true
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.work:work-runtime-ktx:2.10.0")
}

flutter {
    source = "../.."
}
