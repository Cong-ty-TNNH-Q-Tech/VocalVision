plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.vocalvision.vocal_vision"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.vocalvision.vocal_vision"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // Ký bằng debug keystore: APK release vẫn cài trực tiếp từ file được
            // (mục đích nghiệm thu). Khi lên CH Play thì thay bằng keystore riêng.
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    packaging {
        jniLibs {
            // sherpa_onnx (giọng Piper) và flutter_onnxruntime (YOLO) đều bỏ
            // libonnxruntime.so vào APK: 1.28.2 và 1.28.0, cùng minor nên Java API
            // tương thích. AGP mặc định là *lỗi* khi hai thư viện cùng ghi một
            // đường dẫn, nên cho phép chọn bản đầu tiên.
            pickFirsts += "lib/arm64-v8a/libonnxruntime.so"
            pickFirsts += "lib/armeabi-v7a/libonnxruntime.so"
            pickFirsts += "lib/x86_64/libonnxruntime.so"
            pickFirsts += "lib/x86/libonnxruntime.so"
        }
    }
}

flutter {
    source = "../.."
}
