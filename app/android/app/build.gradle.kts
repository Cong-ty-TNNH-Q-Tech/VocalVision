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
        applicationId = "com.vocalvision.vocal_vision"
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

    signingConfigs {
        create("vocalvision") {
            val envPath = System.getenv("KEYSTORE_PATH")
            val propPath = project.findProperty("KEYSTORE_PATH") as? String
            val storeFilePath = envPath ?: propPath ?: "vocalvision-release.p12"
            val kFile = file(storeFilePath)
            if (envPath != null && envPath.isNotBlank() && !kFile.exists()) {
                throw GradleException("KEYSTORE_PATH='$envPath' nhung khong tim thay file keystore")
            }
            if (kFile.exists()) {
                storeFile = kFile
                storePassword = System.getenv("KEYSTORE_PASSWORD")
                    ?: (project.findProperty("KEYSTORE_PASSWORD") as? String)
                    ?: ""
                keyAlias = System.getenv("KEY_ALIAS")
                    ?: (project.findProperty("KEY_ALIAS") as? String)
                    ?: "vocalvision"
                keyPassword = System.getenv("KEY_PASSWORD")
                    ?: (project.findProperty("KEY_PASSWORD") as? String)
                    ?: storePassword
                storeType = "PKCS12"
                enableV1Signing = true
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    buildTypes {
        debug {
            val sc = signingConfigs.getByName("vocalvision")
            signingConfig = if (sc.storeFile?.exists() == true) sc else signingConfigs.getByName("debug")
        }
        release {
            val sc = signingConfigs.getByName("vocalvision")
            signingConfig = if (sc.storeFile?.exists() == true) sc else signingConfigs.getByName("debug")
            isMinifyEnabled = false
            isShrinkResources = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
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
//    (`libonnxruntime4j_jni.so`) và file core `libonnxruntime.so`.
//  * sherpa-onnx (giọng Piper) chỉ gọi C-API `OrtGetApiBase`; nhưng bản
//    `libsherpa-onnx-c-api.so` trong sherpa_onnx 1.13.8 gắn nhãn phiên bản ký hiệu
//    ELF (`.gnu.version_r`) là `OrtGetApiBase@VERS_1.28.2` (ELF hash 0x027bfe82),
//    trong khi AAR Microsoft 1.28.0 gắn nhãn `.gnu.version_d` là `VERS_1.28.0`
//    (ELF hash 0x027bfe80). Bionic linker của Android so cả chuỗi lẫn mã băm 4 byte
//    trong bảng version: lệch `1.28.0` vs `1.28.2` là `dlopen("libsherpa-onnx-c-api.so")`
//    nổ lỗi `cannot locate symbol "OrtGetApiBase"` dù C-API giống hệt 100%!
//
// Giải pháp triệt để ngay tại bước `extractOrtNativeLibs`:
//  Đồng bộ nhãn phiên bản ELF trong cả `libonnxruntime.so` lẫn `libonnxruntime4j_jni.so`
//  từ `VERS_1.28.0` (hash LE `80 fe 7b 02`) sang `VERS_1.28.2` (hash LE `82 fe 7b 02`).
//  Dung lượng file giữ nguyên từng byte, và cả `libonnxruntime4j_jni.so` (YOLO) lẫn
//  `libsherpa-onnx-c-api.so` (TTS) đều khớp 100% với `libonnxruntime.so`!
val ortAar = configurations.detachedConfiguration(
    dependencies.create("com.microsoft.onnxruntime:onnxruntime-android:$ortVersion@aar"),
).apply {
    isTransitive = false
    isCanBeResolved = true
}

fun replaceBytesInPlace(data: ByteArray, needle: ByteArray, replacement: ByteArray): Int {
    require(needle.size == replacement.size)
    var count = 0
    var i = 0
    outer@ while (i <= data.size - needle.size) {
        for (j in needle.indices) {
            if (data[i + j] != needle[j]) {
                i++
                continue@outer
            }
        }
        System.arraycopy(replacement, 0, data, i, replacement.size)
        count++
        i += needle.size
    }
    return count
}

val extractOrtNativeLibs = tasks.register<Copy>("extractOrtNativeLibs") {
    group = "build"
    description = "Giải các libonnxruntime*.so (core + JNI binding) từ AAR ONNX Runtime ra jniLibs của app và đồng bộ nhãn VERS_1.28.2"
    inputs.files(ortAar)
    into(layout.buildDirectory.dir("ort-native-libs"))
    includeEmptyDirs = false
    from(ortAar.elements.map { jars -> jars.map { zipTree(it.asFile) } }) {
        include("jni/*/libonnxruntime*.so")
        eachFile {
            relativePath = RelativePath(false, *relativePath.segments.drop(1).toTypedArray())
        }
    }
    doLast {
        // Chuỗi phiên bản ELF (.dynstr) và mã băm 4-byte little-endian (.gnu.version_d / .gnu.version_r)
        val verOld = "VERS_1.28.0\u0000".toByteArray(Charsets.US_ASCII)
        val verNew = "VERS_1.28.2\u0000".toByteArray(Charsets.US_ASCII)
        val hashOld = byteArrayOf(0x80.toByte(), 0xFE.toByte(), 0x7B.toByte(), 0x02.toByte())
        val hashNew = byteArrayOf(0x82.toByte(), 0xFE.toByte(), 0x7B.toByte(), 0x02.toByte())

        destinationDir.walkTopDown()
            .filter { it.isFile && it.name.endsWith(".so") }
            .forEach { soFile ->
                val bytes = soFile.readBytes()
                val sCount = replaceBytesInPlace(bytes, verOld, verNew)
                val hCount = replaceBytesInPlace(bytes, hashOld, hashNew)
                if (sCount > 0 || hCount > 0) {
                    soFile.writeBytes(bytes)
                    logger.lifecycle("Patched ELF version VERS_1.28.0 -> VERS_1.28.2 in ${soFile.relativeTo(destinationDir)} (str=$sCount, hash=$hCount)")
                }
            }
    }
}

android.sourceSets.getByName("main").jniLibs.srcDir(extractOrtNativeLibs)

tasks.matching { t ->
    t.name != "extractOrtNativeLibs" &&
        (t.name.contains("JniLib") || t.name.contains("NativeLib"))
}.configureEach { dependsOn(extractOrtNativeLibs) }

flutter {
    source = "../.."
}
