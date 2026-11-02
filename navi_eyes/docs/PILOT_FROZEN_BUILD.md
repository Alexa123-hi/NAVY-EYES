# Build congelado del piloto

Una ronda de recolección = un build congelado (ver
`FUSION_DATASET_PIPELINE.md` §7). Este documento registra el de la primera
ronda. Durante la ronda no se instala otro APK; si hay que cambiar algo de la
lista del §7, se cierra la ronda y la siguiente tiene su propio registro aquí.

## Ronda 1 — CONGELADO (02-11-2026)

Reemplaza a dos builds retirados:

- `00a2bc5` (APK `5de63aba…`): capturaba 0,61 filas/s por el mínimo de 1 s entre
  filas. Solo hubo sesiones `prueba_frecuencia_*`, que nunca entran al dataset.
- `7d51f24` (APK `0579f192…`): corregía la frecuencia y pausaba la escucha de
  Ethan, pero Depth fallaba en el teléfono desde la primera inferencia («Cannot
  modify an unmodifiable list»: la salida nativa llega de solo lectura y el
  resumen la reordenaba). Sin Depth tampoco había avisos de proximidad, de
  vehículos ni de desniveles. Las 10 sesiones de casa grabadas con él se conservan
  en el teléfono y en `pilot_work/casa_ronda1/`, pero el pipeline las excluye por
  `app_build_id`.

Este build copia el mapa de profundidad antes de resumirlo. Cambia la huella de
`depth`; los modelos y el contrato de 308 entradas no cambian.

Compilado desde el commit exacto, con el árbol limpio:

```powershell
flutter build apk --debug --dart-define-from-file=secrets.json --dart-define=NAVI_BUILD_ID=bad774e5b783810303aa0c2fdb96ee27dafe8d3e
```

| Campo | Valor |
|---|---|
| App | `navi_eyes` 1.0.0+1 (`pubspec.yaml`), APK debug |
| Commit | `bad774e5b783810303aa0c2fdb96ee27dafe8d3e` (rama `fase1-semaforo`) |
| APK | `build/app/outputs/flutter-apk/app-debug.apk` |
| SHA-256 del APK | `d9e51997c9dc63f5b52a84f15749b6321f09fb0b803ca1f9f1d7e8b07fca0cc2` |
| Esquema / protocolos | `navi_eyes_fusion` 2.0.0-draft1 · captura `navi_research_capture_v2` · anotación `navi_fusion_human_5level_v2` · adjudicación `navi_fusion_adjudication_v2` · segmentos `navi_segment_proposal_v1` · marcadores `navi_research_events_v1` |

Hashes protegidos (SHA-256 de cada archivo):

| Archivo | SHA-256 |
|---|---|
| `docs/FUSION_FEATURE_MANIFEST.json` | `1757db5f214fe787667e68ab5ea5c15f10158ab9c43d3df3acd5fef2c43e3eab` |
| `lib/services/fusion/fusion_schema.dart` | `9730398eebcaee62f3fb567686daea0593724e0b08f070c742f533c5d7fcf480` |
| `lib/services/fusion/fusion_feature_extractor.dart` | `61b95f3583928b74780c473b760df04de206fa00044f35d8b2b85f25e8b18ae4` |
| `lib/config/detection_class_filter.dart` | `31f61f92cf6dc11fd676fc1b67ee3a3f09e36f1ad3f69fc83266167d2a1adc25` |
| `lib/services/research/research_provenance.dart` | `d366add2b69f023aa60da25c7f6d593a4437094e2d5d0b1f4bab1ba266e716ea` |
| `assets/models/yolo26n_w8a32.tflite` | `d9cef07ce652ccfa9ce58e4ac8a4df98ff037739a9dad20a8afcae21b545df73` |
| `assets/models/depth_anything_v2_small_wi8_afp32.tflite` | `f74509422e4a9270a354b249a9193abdd4903354be63701262238a7f4b869611` |
| `assets/models/segformer_b0_ade20k_float.tflite` | `b4b970adf77e79f3ee8a082237fd97472e47712fe679992fe7678f15fda797cd` |
| `assets/models/semaforo_colombia.json` | `4feb08ef50622dea4a2adade9ef00acf67f0d6e6a9f6078176493745415f7da5` |
| `lib/services/traffic_light/traffic_light_classifier.dart` | `6c8600ec47c27c16202a9459ae0b853723ab7c6e9524892f5493e2b9a4852107` |

## Referencia para el pipeline

`tool/pilot_pipeline.py` lee este bloque. Una exportación entra al dataset solo
si coincide con él; si no, se excluye y se avisa.

- `app_build_id`: el commit grabado en cada captura. Las capturas de cualquier
  otro build se excluyen, aunque sus huellas coincidan.
- `excluded_scenarios`: sesiones que nunca entran aunque coincidan.
  `pilot_corridor_01` se grabó con un build anterior; no se borra y sirve para
  practicar la anotación.

```json
{
  "app_build_id": "bad774e5b783810303aa0c2fdb96ee27dafe8d3e",
  "feature_manifest_hash": "0efbad4d6b33d8e7e63f61f431515ff59fbb1f898fe0a3cf59b65fd06a443c01",
  "feature_manifest_file_sha256": "1757db5f214fe787667e68ab5ea5c15f10158ab9c43d3df3acd5fef2c43e3eab",
  "extractor_sha256": "fab8427743943da3b0835af2570659a83866243e5f3cf0b1a75e9fe0e61efae2",
  "model_versions": {
    "yolo": "e6fa575ec748028527561db8ad70fcc8923bed0993e54641ad88429074383ed2",
    "color": "f16830644547d874a07082de72a0226bca42641203cb79f7aa365dd37e423631",
    "depth": "f6a9f300ec5289406c9a503e88529fce1064683379fff12e373104a53c8838e1",
    "segmentation": "1f2c6a6d607df46f0a64369333289ba75f4bc586db47385e9d3ca5ef5c648dbc",
    "navigation": "95234ada6b7852ced162e4cf436c226ad6edec6aa7baea8b3e434b7d7c253eeb"
  },
  "excluded_scenarios": ["pilot_corridor_01"]
}
```

## Instalar en el S24 FE

```powershell
adb devices
adb -s R5CY3216FAL install -r navi_eyes\build\app\outputs\flutter-apk\app-debug.apk
```

`-r` conserva los datos de la app, incluidas las sesiones ya grabadas.
