import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/fusion/fusion_schema.dart';
import 'package:navi_eyes/services/fusion/fusion_timeline.dart';

const manifestPath = 'docs/FUSION_FEATURE_MANIFEST.json';

/// JSON canónico de docs/FUSION_DATA_COLLECTION.md: UTF-8, claves ordenadas
/// en todos los niveles, separadores compactos y sin salto final (igual que
/// `json.dumps(m, sort_keys=True, separators=(",", ":"), ensure_ascii=False)`).
String canonicalJson(Object? value) {
  Object? sorted(Object? v) => switch (v) {
    final Map<String, dynamic> map => {
      for (final key in map.keys.toList()..sort()) key: sorted(map[key]),
    },
    final List<dynamic> list => [for (final item in list) sorted(item)],
    _ => v,
  };
  return jsonEncode(sorted(value));
}

String manifestSha256(Object? manifest) =>
    sha256.convert(utf8.encode(canonicalJson(manifest))).toString();

Map<String, dynamic> loadManifest() =>
    jsonDecode(File(manifestPath).readAsStringSync()) as Map<String, dynamic>;

void main() {
  test('el SHA-256 del manifest canónico real es fusionManifestSha256', () {
    final actual = manifestSha256(loadManifest());
    expect(
      actual,
      fusionManifestSha256,
      reason:
          '$manifestPath cambió (SHA-256 canónico $actual). Un cambio del '
          'manifest cambia el contrato: revisa el esquema, sube '
          'fusionSchemaVersion y actualiza fusionManifestSha256 a propósito.',
    );
  });

  test('cualquier cambio del manifest cambia el hash (y haría fallar)', () {
    final changed = loadManifest();
    (changed['constants'] as Map<String, dynamic>)['yolo_count'] = 6;
    expect(manifestSha256(changed), isNot(fusionManifestSha256));
    final renamed = loadManifest();
    ((renamed['features'] as List)[0] as Map<String, dynamic>)['name'] = 'x';
    expect(manifestSha256(renamed), isNot(fusionManifestSha256));
  });

  test('el orden de las claves del archivo no altera el hash canónico', () {
    final manifest = loadManifest();
    final reversed = {
      for (final key in manifest.keys.toList().reversed) key: manifest[key],
    };
    expect(manifestSha256(reversed), fusionManifestSha256);
  });

  test('las constantes del código coinciden con el manifest', () {
    final m = loadManifest();
    expect(m['schema_id'], fusionSchemaId);
    expect(m['schema_version'], fusionSchemaVersion);
    expect((m['features'] as List).length, fusionFeatureCount);
    expect(fusionFeatureCount * 2 + fusionStatusCount, fusionInputCount);
    expect(fusionInputCount, 308);
    expect(m['source_order'], [for (final s in FusionSource.values) s.name]);
    expect(m['status_order'], fusionStatusNames);
    expect(m['segmentation_ids'], fusionSegmentationIds);
    expect(
      (m['yolo_groups'] as List).map((g) => (g as List).toSet()).toList(),
      fusionYoloGroups,
    );
    final c = m['constants'] as Map<String, dynamic>;
    expect([
      c['yolo_ttl_us'],
      c['yolo_ttl_us'], // El color hereda el reloj de YOLO.
      c['depth_ttl_us'],
      c['segmentation_ttl_us'],
      c['gps_ttl_us'],
      c['navigation_ttl_us'],
    ], fusionMaximumAgeUs);
  });
}
