import org.gradle.api.file.RelativePath
import org.gradle.api.tasks.Copy

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// ONNX Runtime mà flutter_onnxruntime 1.9.0 cần. **Đừng "nâng" số này tùy tiện**:
// 1.28.2 KHÔNG tồn tại trên Maven Central (đã kiểm maven-metadata.xml ngày 2/11 -
// chỉ có 1.28.0), khai báo sai là build chết ngay lúc giải dependencies. sherpa_onnx
// 1.13.8 cũng đóng gói nhánh 1.28.x nên C-API vẫn khớp.
val ortVersion = "1.28.0"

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
    // Bản AAR chính thức của Microsoft: file .so vừa có C-API vừa có JNI.
    implementation("com.microsoft.onnxruntime:onnxruntime-android:$ortVersion")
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
    dependencies.create("com.microsoft.onnxruntime:onnxruntime-android:$ortVersion@aar"),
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
            // Cờ "directory" truyền vào là false vì pattern include chỉ khớp
            // đúng MỘT file .so mỗi abi (includeEmptyDirs=false nên không có
            // entry thư mục). Không dùng `relativePath.directories`: field đó
            // private trong Gradle 8, script sẽ không biên dịch được.
            relativePath = RelativePath(false, *relativePath.segments.drop(1).toTypedArray())
        }
    }
}

android.sourceSets.getByName("main").jniLibs.srcDir(extractOrtNativeLibs)

// `srcDir(TaskProvider)` chỉ tự sinh task dependency nếu AGP tiêu thụ source set
// lười (ConfigurableFileCollection). Chỗ nào gọi getSrcDirs() trả Set<File> sẽ
// mất dependency, và khi đó merge đọc thư mục rỗng -> KHÔNG lỗi gì cả vì
// pickFirsts ở trên đã nuốt xung đột, app âm thầm đóng gói bản .so của sherpa.
// Nên khai báo phụ thuộc tường minh cho mọi task merge jni/lib của mọi variant.
//
// `t.name != "extractOrtNativeLibs"` KHÔNG phải thừa: chính cái tên đó chứa
// "NativeLib", nên khớp điều kiện bên cạnh và task tự dependsOn chính nó. Gradle
// báo "Circular dependency between the following tasks: :app:extractOrtNativeLibs
// --- :app:extractOrtNativeLibs (*)" - một lỗi trông như hỏng hóc kiến trúc Gradle
// trong khi chỉ là cái filter quá rộng.
tasks.matching { t ->
    t.name != "extractOrtNativeLibs" &&
        (t.name.contains("JniLib") || t.name.contains("NativeLib"))
}.configureEach { dependsOn(extractOrtNativeLibs) }

flutter {
    source = "../.."
}
