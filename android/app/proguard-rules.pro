# Правила R8 для release-сборки OmniForge.
#
# PDFBox-Android 2.0.27.0 в JPXFilter ссылается на опциональный JPEG2000-декодер
# com.gemalto.jp2 (JP2Decoder/JP2Encoder), который не входит в зависимости
# приложения. Без этих правил R8 падает на minifyReleaseWithR8 с Missing class.
# PDF с JPEG2000-изображениями (JPX) на Android не поддерживаются (осознанное
# ограничение, см. ARCHITECTURE.md §10.6).
-dontwarn com.gemalto.jp2.**

# ONNX Runtime Android (com.microsoft.onnxruntime:onnxruntime-android): Java-классы
# вызывают нативные методы JNI по именам, а фабрики/провайдеры находятся рефлексией;
# R8 не должен удалять и переименовывать классы ai.onnxruntime.**.
-keep class ai.onnxruntime.** { *; }
-keepclasseswithmembernames class ai.onnxruntime.** {
    native <methods>;
}
