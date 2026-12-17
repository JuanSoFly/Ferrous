# Flutter ProGuard Rules
-keep class io.flutter.** { *; }
-dontwarn io.flutter.**

# Generated Flutter plugins, native bubble overlay, & Rust FFI bridge
-keep class com.juansofly.ferrous.** { *; }
-keep class com.juansofly.ferrous.bubble.** { *; }
-keep class androidx.documentfile.** { *; }
-dontwarn androidx.documentfile.**
-keep class androidx.dynamicanimation.** { *; }
-dontwarn androidx.dynamicanimation.**

# JNI native methods (libpdfium.so and librust_lib_ferrous.so)
-keepclasseswithmembernames class * {
    native <methods>;
}
