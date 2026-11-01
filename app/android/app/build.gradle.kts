import org.gradle.api.file.RelativePath
import org.gradle.api.tasks.Copy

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

    packaging {
        jniLibs {
            // sherpa_onnx (giọng Piper) và flutter_onnxruntime (YOLO) đều bỏ
            // libonnxruntime.so vào APK cùng một đường dẫn. AGP mặc định là *lỗi*
            // khi trùng, nên vẫn phải để pickFirsts làm lưới an toàn; bản nào thắng
            // được quyết định bằng việc module app tự đưa file của mình vào merge
            // (xem extractOrtNativeLibs bên dưới), không trông chờ thứ tự may mắn.
            pickFirsts += "lib/arm64-v8a/libonnxruntime.so"
            pickFirsts += "lib/armeabi-v7a/libonnxruntime.so"
            pickFirsts += "lib/x86_64/libonnxruntime.so"
            pickFirsts += "lib/x86/libonnxruntime.so"
        }
    }

    buildTypes {
        release {
            // Ký bằng debug keystore: APK release vẫn cài trực tiếp từ file được
            // (mục đích nghiệm thu). Khi lên CH Play thì thay bằng keystore riêng.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

dependencies {
    // Bản 1.28.2 == bản sherpa_onnx 1.13.8 đóng gói. Gradle chọn bản cao nhất khi
    // xung đột version nên dòng này thắng ràng buộc 1.28.0 của flutter_onnxruntime.
    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.28.2")
}

// Hai plugin cần bản ONNX Runtime KHÁC NHAU của cùng một file tên:
//  * YOLO đi qua ONNX Runtime *Java* (flutter_onnxruntime dùng AAR
//    com.microsoft.onnxruntime) -> bắt buộc file .so phải xuất khẩu
//    Java_ai_onnxruntime_*.
//  * sherpa-onnx chỉ gọi C-API `OrtGetApiBase`, và bản .so nó đóng gói KHÔNG có
//    JNI (đã đo: 0 ký hiệu Java_ai_onnxruntime trong file 21 MB của
//    sherpa_onnx_android_arm64). Một file .so duy nhất được nạp cho cả hai, nên
//    phải là bản của AAR - bản đó có cả C-API lẫn JNI.
//
// jniLibs của module app có độ ưu tiên cao nhất khi AGP merge, nên cách an toàn
// là TRÍCH file từ AAR về bỏ vào thư mục jniLibs của app. Tuyệt đối không xóa cả
// thư mục jniLibs của sherpa: làm vậy mất luôn libsherpa-onnx-c-api.so, tức app
// còn nhìn mà mất tiếng.
val ortAar = configurations.detachedConfiguration(
    // 1.28.2 == bản sherpa_onnx 1.13.8 liên kết; ghim lại để C-API khớp từng bản.
    dependencies.create("com.microsoft.onnxruntime:onnxruntime-android:1.28.2@aar"),
).apply {
    isTransitive = false
    isCanBeResolved = true
}

val extractOrtNativeLibs = tasks.register<Copy>("extractOrtNativeLibs") {
    group = "build"
    description = "Giải libonnxruntime.so (bản có JNI) từ AAR ONNX Runtime ra jniLibs của app"
    inputs.files(ortAar)
    into(layout.buildDirectory.dir("ort-native-libs"))
    includeEmptyDirs = false
    from(ortAar.elements.map { jars -> jars.map { zipTree(it.asFile) } }) {
        include("jni/*/libonnxruntime.so")
        eachFile {
            // AAR đặt ở jni/<abi>/..., còn jniLibs mong <abi>/...: bỏ một cấp.
            // Giữ nguyên cờ `directories` của đường vào (file thì false) để không
            // vô tình biến tên .so thành thư mục.
            relativePath = RelativePath(relativePath.directories, *relativePath.segments.drop(1).toTypedArray())
        }
    }
}

android.sourceSets.getByName("main").jniLibs.srcDir(extractOrtNativeLibs)

flutter {
    source = "../.."
}
