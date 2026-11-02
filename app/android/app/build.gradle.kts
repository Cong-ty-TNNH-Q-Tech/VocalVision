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
    // AAR chính thức của Microsoft. Nhắc lại: file core `libonnxruntime.so` KHÔNG
    // chứa JNI (đo ở run CI 41404439343: 28.637.280 byte, `nm -D` = 0 và `strings`
    // = 0 ký hiệu `Java_ai_onnxruntime`). Cầu nối Java<->native của binding nằm ở
    // file RIÊNG `libonnxruntime4j_jni.so` - xem microsoft/onnxruntime issue #6923.
    implementation("com.microsoft.onnxruntime:onnxruntime-android:$ortVersion")
}

// Hai plugin cần hai THỨ khác nhau mang tên "ONNX Runtime":
//  * YOLO đi qua ONNX Runtime *Java*: `FlutterOnnxruntimePlugin.kt` import
//    `ai.onnxruntime.OrtSession`, nên bắt buộc phải có file JNI của binding
//    (`libonnxruntime4j_jni.so`) - không phải file core - và file core cho binding
//    gọi ngược lại.
//  * sherpa-onnx (giọng Piper) chỉ gọi C-API `OrtGetApiBase`; bản .so nó đóng gói
//    (22.249.560 byte arm64, đã đo trong pub cache) là bản C-API thuần.
// Cùng tên `libonnxruntime.so` nhưng khác bản, mà `pickFirsts` ở trên biến xung
// đột merge thành "không lỗi": im lặng đóng gói bản của sherpa thì YOLO chết trên
// máy thật. Nên module app tự đưa bản của AAR vào jniLibs - jniLibs của app có
// ưu tiên cao nhất khi AGP merge.
//
// Không liệt kê đích danh từng file: AAR đặt những file nào trong `jni/<abi>/` là
// chi tiết đóng gói, đổi theo bản. Pattern `libonnxruntime*.so` lấy đủ cả core lẫn
// 4j JNI nếu chúng tồn tại, và KHÔNG đụng `libc++_shared.so` - bắt sherpa dùng
// libc++ của AAR Microsoft là một rủi ro vô ích.
//
// Tuyệt đối không xóa cả thư mục jniLibs của sherpa: làm vậy mất luôn
// `libsherpa-onnx-c-api.so`, tức app còn nhìn mà mất tiếng.
val ortAar = configurations.detachedConfiguration(
    dependencies.create("com.microsoft.onnxruntime:onnxruntime-android:$ortVersion@aar"),
).apply {
    isTransitive = false
    isCanBeResolved = true
}

val extractOrtNativeLibs = tasks.register<Copy>("extractOrtNativeLibs") {
    group = "build"
    description = "Giải các libonnxruntime*.so (core + JNI binding) từ AAR ONNX Runtime ra jniLibs của app"
    inputs.files(ortAar)
    into(layout.buildDirectory.dir("ort-native-libs"))
    includeEmptyDirs = false
    from(ortAar.elements.map { jars -> jars.map { zipTree(it.asFile) } }) {
        // `*.so` chứ không phải `libonnxruntime.so`: xem khối comment ở trên -
        // binding Java cần thêm file JNI riêng, thiếu nó là UnsatisfiedLinkError
        // ngay lần suy luận đầu tiên trên điện thoại.
        include("jni/*/libonnxruntime*.so")
        eachFile {
            // AAR đặt ở jni/<abi>/..., còn jniLibs mong <abi>/...: bỏ một cấp.
            // Cờ "directory" truyền vào là false vì mỗi entry khớp pattern là một file .so
            // (includeEmptyDirs=false nên không có entry thư mục). Không dùng
            // `relativePath.directories`: field đó private trong Gradle 8, script sẽ không
            // biên dịch được.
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
