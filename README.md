# 👁️ NAVI-EYES — Asistente de movilidad con visión artificial y GPS

Aplicación móvil que ayuda a **personas con discapacidad visual** a desplazarse con más seguridad: analiza la cámara en tiempo real, detecta obstáculos y semáforos, estima distancias y guía al usuario por voz hasta su destino.

> NAVI-EYES es una **tecnología asistiva complementaria**: no reemplaza el bastón, el perro guía ni el entrenamiento en orientación y movilidad.

---

## ✨ Funcionalidades

| Módulo | Qué hace |
|---|---|
| 🚧 **Detección de objetos** | Identifica personas, vehículos, bicicletas y otros obstáculos con **YOLO**, ejecutado directamente en el celular. |
| 📏 **Estimación de profundidad** | Calcula qué tan cerca está cada obstáculo con **Depth Anything V2**. |
| 🛣️ **Segmentación de escena** | Reconoce andén, calle, paredes y escaleras con **SegFormer**. |
| 🚦 **Reconocimiento de semáforos** | Modelo propio entrenado con semáforos **colombianos** (vehiculares y peatonales). |
| ⚠️ **Alertas de peligro** | Fusiona detección, profundidad y segmentación para decidir **qué avisar y cuándo**. |
| 🗺️ **Navegación GPS** | Búsqueda de destinos y rutas peatonales con **Google Maps** y **OpenRouteService**. |
| 🗣️ **Interacción por voz** | Comandos por voz, palabra de activación y respuestas habladas (TTS). |
| 🔤 **Lectura de texto (OCR)** | Lee letreros y textos del entorno con ML Kit. |

## 📊 Resultados del modelo de semáforos

Dataset propio de **~3.400 imágenes** de semáforos colombianos en 6 clases (rojo, amarillo, verde, peatonal rojo, peatonal verde y apagado).

| Métrica (conjunto de prueba) | Valor |
|---|---|
| Accuracy | **95,1 %** (IC 95 %: 93,1 – 96,9 %) |
| Macro-F1 | **0,95** |
| Color correcto | 97,9 % |

## 🛠️ Tecnologías

- **App:** Flutter / Dart · Kotlin (integración nativa Android)
- **IA en el dispositivo:** LiteRT / TensorFlow Lite · YOLO · Depth Anything V2 · SegFormer · Google ML Kit
- **Voz:** Vosk (reconocimiento offline) · speech_to_text · flutter_tts
- **Ubicación y mapas:** Geolocator · Google Maps · OpenRouteService (proxy en Cloudflare Workers)
- **Entrenamiento y evaluación:** Python · validación por grupos · intervalos de confianza por bootstrap
- **Metodología:** CRISP-ML(Q)

## 🏗️ Arquitectura

```
Cámara ──► Detección (YOLO) ─────┐
       ├─► Profundidad ──────────┤
       ├─► Segmentación ─────────┼─► Fusión + Reglas de seguridad ─► Alertas por voz
       └─► Semáforos (modelo propio) ┘
GPS ──► Rutas peatonales ──► Instrucciones de navegación por voz
```

La documentación técnica completa (39 documentos: protocolos de anotación, validación, integración de modelos, etc.) está en [`navi_eyes/docs`](navi_eyes/docs).

## 🚀 Cómo ejecutarlo

```bash
cd navi_eyes
flutter pub get
# Copia secrets.example.json y agrega tus propias claves (Google Maps)
flutter run
```

## 📸 Demo

<!-- Agrega aquí capturas o el enlace al video demo -->
_Próximamente: video demostrativo._

## 👥 Equipo

Proyecto académico desarrollado en equipo en la **Universidad Cooperativa de Colombia**, campus Villavicencio.
**Nikol Alexandra Velandia Ortiz:** líder de desarrollo.
