import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/fusion/fusion_record.dart';
import 'package:navi_eyes/services/fusion/fusion_schema.dart';
import 'package:navi_eyes/services/research/research_provenance.dart';

import 'fusion_infrastructure_test.dart' as fixtures;

/// Cada versión publicada del extractor con la huella exacta de su código.
/// Cambiar el código del extractor sin subir fusionExtractorVersion (y sin
/// añadir aquí su nueva huella) hace fallar estas pruebas: así no se puede
/// recolectar con una versión mal identificada.
const extractorVersionPins = <String, String>{
  '1.0.0': 'fab8427743943da3b0835af2570659a83866243e5f3cf0b1a75e9fe0e61efae2',
};

/// La misma regla de tool/update_research_provenance.py: ruta + NUL + bytes,
/// con CRLF -> LF para que un checkout de Windows dé la huella de Git.
String sourcesSha256(List<String> paths) {
  final bytes = <int>[];
  for (final path in paths) {
    bytes
      ..addAll(utf8.encode(path))
      ..add(0);
    final file = File(path).readAsBytesSync();
    for (var i = 0; i < file.length; i++) {
      if (file[i] == 13 && i + 1 < file.length && file[i + 1] == 10) continue;
      bytes.add(file[i]);
    }
  }
  return sha256.convert(bytes).toString();
}

void main() {
  test('la huella generada corresponde al código actual del extractor', () {
    expect(
      sourcesSha256(researchExtractorSources),
      researchExtractorSha256,
      reason:
          'El código del extractor cambió: ejecuta '
          'python tool/update_research_provenance.py.',
    );
  });

  test('la huella se generó con la versión actual del extractor', () {
    expect(researchExtractorFingerprintVersion, fusionExtractorVersion);
  });

  test('versión y huella están fijadas juntas (sube la versión si cambia)', () {
    expect(
      extractorVersionPins[fusionExtractorVersion],
      researchExtractorSha256,
      reason:
          'El extractor cambió sin una versión nueva: sube '
          'fusionExtractorVersion y añade su huella a extractorVersionPins.',
    );
    // Una huella pertenece a una sola versión.
    expect(
      extractorVersionPins.values.toSet().length,
      extractorVersionPins.length,
    );
  });

  test('la huella cubre extractor, esquema, estados, colector y filtro', () {
    expect(researchExtractorSources, [
      'lib/services/fusion/fusion_feature_extractor.dart',
      'lib/services/fusion/fusion_schema.dart',
      'lib/services/fusion/fusion_timeline.dart',
      'lib/services/fusion/fusion_trace_collector.dart',
      'lib/config/detection_class_filter.dart',
    ]);
  });

  test('cada registro lleva la versión y la huella exacta del extractor', () {
    final r = FusionRecord.fromJsonLine(
      fixtures.record().toJsonLine().replaceAll(
        'e' * 64,
        researchExtractorSha256,
      ),
    );
    final j = r.toJson();
    expect(j['extractor_version'], fusionExtractorVersion);
    expect(j['extractor_sha256'], researchExtractorSha256);
    // Las 308 entradas no cambian.
    expect(
      (j['features'] as List).length +
          (j['availability_masks'] as List).length +
          (j['component_status_masks'] as List).length,
      308,
    );
  });

  test('un registro sin huella válida del extractor se rechaza', () {
    final j = fixtures.record().toJson();
    for (final bad in [null, '', 'abc', 'E' * 64, 'e' * 63]) {
      final line = jsonEncode({...j, 'extractor_sha256': bad});
      expect(() => FusionRecord.fromJsonLine(line), throwsA(anything));
    }
    final missing = Map.of(j)..remove('extractor_sha256');
    expect(
      () => FusionRecord.fromJsonLine(jsonEncode(missing)),
      throwsA(anything),
    );
  });
}
