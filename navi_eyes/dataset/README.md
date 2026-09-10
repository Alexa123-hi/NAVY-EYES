# Dataset futuro de NAVI-EYES

Esta carpeta prepara la futura recopilación de imágenes reales capturadas con
teléfonos móviles. **No contiene todavía imágenes de entrenamiento, no inicia
entrenamiento y no implica fine-tuning.**

Las primeras capturas se reservarán para evaluación del modelo preentrenado y
deberán mantenerse separadas de cualquier partición futura de entrenamiento,
validación y prueba. Una imagen usada para evaluar no debe reutilizarse para
entrenar.

## A. Clases ya cubiertas por COCO

Entre las 80 clases disponibles y relevantes para movilidad están: persona,
bicicleta, automóvil, motocicleta, bus, camión, semáforo, señal de pare, banca,
silla y maceta. También pueden evaluarse animales y objetos transportados cuando
sean obstáculos.

## B. Posibles clases personalizadas

Postes, bolardos, escalones, huecos, bordillos, obras, ramas bajas, obstáculos
específicos de andenes y otros elementos de movilidad no cuentan con clases COCO
equivalentes fiables. Los resultados de evaluación decidirán si alguna merece
anotación y fine-tuning posterior.

## Estructura prevista (no crear aún las imágenes)

```text
dataset/
  evaluation/       # Capturas congeladas solo para medir el modelo base
  future_training/  # Datos distintos, solo si se aprueba fine-tuning
  annotations/      # Anotaciones versionadas y definición de clases
```

Al recopilar se documentarán dispositivo, resolución, orientación, iluminación,
entorno, consentimiento/privacidad y reglas de anonimización. Se buscará variedad
de clima, hora, interiores/exteriores y ángulos normales de uso del teléfono.
