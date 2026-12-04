# Keep sherpa-onnx JNI classes and config structs
-keep class com.k2fsa.sherpa.onnx.** { *; }

# Keep Sotto native JNI bridges
-keep class dev.chauveau.sotto.cleanup.LlamaNativeBridge { *; }
-keep class dev.chauveau.sotto.storage.NativeBzip2InputStream { *; }

# Keep kotlinx.serialization models & serializers
-keep class dev.chauveau.sotto.storage.** { *; }
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt

# Keep Apache Commons Compress archive classes used by offline SAF importer
-keep class org.apache.commons.compress.** { *; }
-dontwarn org.apache.commons.compress.**
-dontwarn org.tukaani.xz.**
-dontwarn com.github.luben.zstd.**
-dontwarn org.brotli.**
