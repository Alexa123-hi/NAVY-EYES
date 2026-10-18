# LiteRT: la librería nativa (libLiteRt.so) busca clases y métodos Java por
# nombre vía JNI (p. ej. com.google.ai.edge.litert.ElementType). Si R8 los
# renombra o elimina en release, la app aborta al cargar los modelos con
# "Failed to find ElementType class".
-keep class com.google.ai.edge.litert.** { *; }
-keep interface com.google.ai.edge.litert.** { *; }
-keep enum com.google.ai.edge.litert.** { *; }
-dontwarn com.google.ai.edge.litert.**
