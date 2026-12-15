# R8 rules for Kroma. Libraries (Media3, OkHttp, Coil, Compose) bring their own.

# Keep names: crash logs (kroma-log) stay readable. Optimization and shrinking still run.
-dontobfuscate

# Media3 creates the FFmpeg audio renderer by reflection, and FFmpeg calls back from native code.
-keep class androidx.media3.decoder.ffmpeg.** { *; }

# OkHttp's optional TLS providers aren't in the app.
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**
