# Vosk (detector de «Itan»): JNA llama a sus clases por nombre desde código
# nativo; si R8 las renombra, el detector no carga en release.
-keep class com.sun.jna.** { *; }
-keep class org.vosk.** { *; }
-dontwarn java.awt.**
