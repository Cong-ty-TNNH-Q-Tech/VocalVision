# Proguard rules for VocalVision

# Keep all ONNX Runtime classes, interfaces, and native methods
-keep class ai.onnxruntime.** { *; }
-dontwarn ai.onnxruntime.**
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod

# Keep sherpa-onnx classes and JNI bindings
-keep class com.k2fsa.sherpa.onnx.** { *; }
-dontwarn com.k2fsa.sherpa.onnx.**

# Flutter and Native plugins
-keep class io.flutter.** { *; }
-keep class com.vocalvision.** { *; }
