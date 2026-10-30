# Build congelado del piloto

Una ronda de recolección = un build congelado (ver
`FUSION_DATASET_PIPELINE.md` §7). Este documento registra el de la primera
ronda.

## Estado: PROVISIONAL (30-10-2026)

El APK se compiló desde el commit `3174999` (rama `fase1-semaforo`) **más los
cambios de la Fase 2 sin commit**. Para congelarlo de verdad: hacer commit de
la Fase 2, recompilar desde ese commit con el árbol limpio y actualizar esta
tabla. Hasta entonces no se debe grabar ninguna sesión del piloto.

| Campo | Valor |
|---|---|
| App | `navi_eyes` 1.0.0+1 (`pubspec.yaml`), APK debug |
| Commit base | `3174999c8b57fae7e0b098ddb7b25989acaa7623` + cambios de Fase 2 sin commit |
| APK | `build/app/outputs/flutter-apk/app-debug.apk` |
| SHA-256 del APK (provisional) | `af393eb0edb467f80a9d2a49ee85ff8cf4d4948098883a50a22e92b7adf89673` |
| `fusionManifestSha256` (JSON canónico del manifest) | `0efbad4d6b33d8e7e63f61f431515ff59fbb1f898fe0a3cf59b65fd06a443c01` |
| SHA-256 del archivo `docs/FUSION_FEATURE_MANIFEST.json` | `1757db5f214fe787667e68ab5ea5c15f10158ab9c43d3df3acd5fef2c43e3eab` |
| `researchExtractorSha256` | `fab8427743943da3b0835af2570659a83866243e5f3cf0b1a75e9fe0e61efae2` (extractor 1.0.0) |
| `researchModelVersions` | yolo `e6fa575e…`, color `f1683064…`, depth `db65c903…`, segmentation `1f2c6a6d…`, navigation `95234ada…` |
| Esquema / protocolos | `navi_eyes_fusion` 2.0.0-draft1 · captura `navi_research_capture_v2` · anotación `navi_fusion_human_5level_v2` · adjudicación `navi_fusion_adjudication_v2` · propuesta de segmentos `navi_segment_proposal_v1` |
| Semáforo | `assets/models/semaforo_colombia.json` `4feb08ef…f7da5` |

La Fase 2 no cambió ninguno de esos hashes de entrada (verificado antes y
después): el manifest, `fusion_schema.dart`, `fusion_feature_extractor.dart`,
`detection_class_filter.dart`, `research_provenance.dart`, los tres `.tflite`,
el JSON del semáforo y `traffic_light_classifier.dart`.

## Instalar en el S24 FE

```powershell
adb devices
adb -s R5CY3216FAL install -r navi_eyes\build\app\outputs\flutter-apk\app-debug.apk
```

`-r` conserva los datos de la app (sesiones ya grabadas). Durante la ronda no
se instala otro APK; si hay que cambiar algo de la lista del §7, se cierra la
ronda y la siguiente usa un build nuevo con su propio registro aquí.

## Comprobar el build en una exportación

Cada exportación lleva `extractor_sha256` y `model_versions`; con el builder:

```powershell
python -m navi_dataset build --require-extractor-sha256 fab8427743943da3b0835af2570659a83866243e5f3cf0b1a75e9fe0e61efae2 ...
```
