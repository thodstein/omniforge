import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Необязательная стабильная подпись release: android/key.properties (в репозиторий не коммитится).
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

android {
    namespace = "com.thodstein.omniforge"
    // Android API 37 (Android 16) — требование актуальных плагинов; целевые устройства API 26+.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.thodstein.omniforge"
        // ТЗ: Android API 26+ (Android 8.0+).
        minSdk = 26
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            // Если android/key.properties отсутствует (локальная сборка без ключа),
            // release подписывается debug-ключом; в CI ключ задаётся секретами репозитория.
            signingConfig =
                if (hasReleaseKeystore) {
                    signingConfigs.getByName("release")
                } else {
                    signingConfigs.getByName("debug")
                }
        }
    }

    testOptions {
        // JVM-юнит-тесты PDFBox-Android: android.util.Log и прочие заглушки Android SDK
        // возвращают значения по умолчанию вместо исключения «not mocked».
        unitTests.isReturnDefaultValues = true
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // FileProvider для установки APK-обновлений и выдачи файлов Share Intent.
    implementation("androidx.core:core:1.20.0")
    // AppCompat-темы для BiometricPrompt (local_auth) на Android 8.
    implementation("androidx.appcompat:appcompat:1.7.1")
    // CameraX для мобильного сканера документов: предпросмотр, анализ кадров, захват.
    implementation("androidx.camera:camera-core:1.6.2")
    implementation("androidx.camera:camera-camera2:1.6.2")
    implementation("androidx.camera:camera-lifecycle:1.6.2")
    implementation("androidx.camera:camera-view:1.6.2")
    // Чтение EXIF-ориентации кадров камеры.
    implementation("androidx.exifinterface:exifinterface:1.4.2")
    // Нативный PDF-движок (PDFBox-Android): структура, текст, рендеринг, формы, шифрование, PDF/A.
    implementation("com.tom-roush:pdfbox-android:2.0.27.0")
    // Нативный OCR (ONNX Runtime Android): детекция/классификатор/распознавание PP-OCR моделей.
    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.32.0")
    // JVM-юнит-тесты нативного слоя (алгоритм детекции границ документа, геометрия PDF, OCR-хелперы).
    testImplementation("junit:junit:4.13.2")
}

flutter {
    source = "../.."
}
