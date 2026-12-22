# Keep JNI bridge & native callbacks
-keep class ren.onekb.openuu.OpenUUNativeBridge { *; }
-keep class ren.onekb.openuu.NativeCallbackListener { *; }
-keep class * implements ren.onekb.openuu.NativeCallbackListener { *; }

# Keep rustls-platform-verifier JNI classes called by Rust core
-keep class org.rustls.platformverifier.** { *; }
-dontwarn org.rustls.platformverifier.**

# Keep kotlinx.serialization runtime & generated serializers
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod
-keepclassmembers class kotlin.Metadata { *; }
-keep class app.dingpin.remote.core.protocol.** { *; }
-keepclassmembers class app.dingpin.remote.core.protocol.** {
    *;
}
-keep,includedescriptorclasses class app.dingpin.remote.core.protocol.**$$serializer { *; }
-keep class app.dingpin.remote.core.cloud.** { *; }
-keepclassmembers class app.dingpin.remote.core.cloud.** {
    *;
}
-keep,includedescriptorclasses class app.dingpin.remote.core.cloud.**$$serializer { *; }
-keepclassmembers class app.dingpin.remote.core.protocol.** {
    *** Companion;
}
-keep class ren.onekb.openuu.** { *; }
-keep,includedescriptorclasses class ren.onekb.openuu.**$$serializer { *; }
-keepclassmembers class ren.onekb.openuu.** {
    *** Companion;
}

# Keep ZXing QR scanner views & classes
-keep class com.journeyapps.barcodescanner.** { *; }
-keep class com.google.zxing.** { *; }
-dontwarn com.google.zxing.**
