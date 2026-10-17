import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/color_observation.dart';
import 'package:navi_eyes/services/color/color_analyzer.dart';

void main() {
  const defaultAnalyzer = ColorAnalyzer();
  const fullRegion = NormalizedColorRegion.full();

  final uniformCases = <({String name, List<int> rgb, DetectedColor expected})>[
    (name: 'rojo', rgb: [255, 0, 0], expected: DetectedColor.red),
    (name: 'verde', rgb: [0, 255, 0], expected: DetectedColor.green),
    (name: 'azul', rgb: [0, 0, 255], expected: DetectedColor.blue),
    (name: 'amarillo', rgb: [255, 255, 0], expected: DetectedColor.yellow),
    (name: 'naranja', rgb: [255, 128, 0], expected: DetectedColor.orange),
    (name: 'morado', rgb: [128, 0, 255], expected: DetectedColor.purple),
    (name: 'rosado', rgb: [255, 0, 128], expected: DetectedColor.pink),
    (name: 'marrón', rgb: [120, 70, 30], expected: DetectedColor.brown),
    (name: 'blanco', rgb: [255, 255, 255], expected: DetectedColor.white),
    (name: 'gris claro', rgb: [190, 190, 190], expected: DetectedColor.gray),
    (name: 'gris oscuro', rgb: [75, 75, 75], expected: DetectedColor.gray),
    (name: 'negro', rgb: [0, 0, 0], expected: DetectedColor.black),
  ];

  group('ColorAnalyzer con colores uniformes', () {
    for (final colorCase in uniformCases) {
      test('clasifica ${colorCase.name}', () {
        final observation = defaultAnalyzer.analyze(
          rgbBytes: _uniformImage(20, 20, colorCase.rgb),
          imageWidth: 20,
          imageHeight: 20,
          region: fullRegion,
        );

        expect(observation.color, colorCase.expected);
        expect(
          observation.spanishLabel,
          colorCase.expected == DetectedColor.gray ? 'gris' : colorCase.name,
        );
        expect(observation.confidence, closeTo(1, 1e-9));
        expect(observation.validPixelCount, 196);
        expect(observation.sampledPixelCount, 196);
        expect(observation.ignoredPixelCount, 0);
        expect(observation.topCategories.single.ratio, 1);
        expect(observation.unknownReason, isNull);
        expect(observation.analyzedPixelRatio, closeTo(0.49, 1e-9));
        expect(observation.representativeHue, isNotNull);
        expect(observation.representativeSaturation, isNotNull);
        expect(observation.representativeValue, isNotNull);
      });
    }
  });

  group('histograma dominante', () {
    const analyzer = ColorAnalyzer(
      config: ColorAnalyzerConfig(
        innerMarginFraction: 0,
        minimumValidPixels: 1,
      ),
    );

    test('70 % rojo y 30 % azul produce rojo', () {
      final observation = analyzer.analyze(
        rgbBytes: _mixedImage(
          width: 10,
          height: 10,
          firstRgb: [255, 0, 0],
          firstPixelCount: 70,
          secondRgb: [0, 0, 255],
        ),
        imageWidth: 10,
        imageHeight: 10,
        region: fullRegion,
      );

      expect(observation.color, DetectedColor.red);
      expect(observation.confidence, closeTo(0.625, 1e-9));
    });

    test('70 % azul y 30 % rojo produce azul', () {
      final observation = analyzer.analyze(
        rgbBytes: _mixedImage(
          width: 10,
          height: 10,
          firstRgb: [0, 0, 255],
          firstPixelCount: 70,
          secondRgb: [255, 0, 0],
        ),
        imageWidth: 10,
        imageHeight: 10,
        region: fullRegion,
      );

      expect(observation.color, DetectedColor.blue);
      expect(observation.confidence, closeTo(0.625, 1e-9));
    });

    test('empate 50/50 se mantiene UNKNOWN con confidence baja', () {
      final observation = analyzer.analyze(
        rgbBytes: _mixedImage(
          width: 10,
          height: 10,
          firstRgb: [255, 0, 0],
          firstPixelCount: 50,
          secondRgb: [0, 0, 255],
        ),
        imageWidth: 10,
        imageHeight: 10,
        region: fullRegion,
      );

      expect(observation.color, DetectedColor.unknown);
      expect(observation.confidence, closeTo(0.375, 1e-9));
      expect(observation.spanishLabel, 'desconocido');
      expect(observation.unknownReason, ColorUnknownReason.lowMargin);
    });

    test(
      '52 % dominante y 15 % segundo acepta mayoría claramente separada',
      () {
        final observation = analyzer.analyze(
          rgbBytes: _imageFromRuns([
            (count: 52, rgb: [255, 0, 0]),
            (count: 15, rgb: [0, 0, 255]),
            (count: 11, rgb: [0, 255, 0]),
            (count: 11, rgb: [255, 255, 0]),
            (count: 11, rgb: [0, 0, 0]),
          ]),
          imageWidth: 100,
          imageHeight: 1,
          region: fullRegion,
        );

        expect(observation.color, DetectedColor.red);
        expect(observation.dominantRatio, closeTo(.52, 1e-9));
        expect(observation.secondRatio, closeTo(.15, 1e-9));
        expect(observation.dominanceMargin, closeTo(.37, 1e-9));
        expect(observation.confidence, closeTo(.4825, 1e-9));
        expect(observation.unknownReason, isNull);
      },
    );

    test('49 % dominante y 45 % segundo sigue UNKNOWN por margen bajo', () {
      final observation = analyzer.analyze(
        rgbBytes: _imageFromRuns([
          (count: 49, rgb: [255, 0, 0]),
          (count: 45, rgb: [0, 0, 255]),
          (count: 6, rgb: [0, 255, 0]),
        ]),
        imageWidth: 100,
        imageHeight: 1,
        region: fullRegion,
      );

      expect(observation.color, DetectedColor.unknown);
      expect(observation.dominantRatio, closeTo(.49, 1e-9));
      expect(observation.secondRatio, closeTo(.45, 1e-9));
      expect(observation.dominanceMargin, closeTo(.04, 1e-9));
      expect(observation.unknownReason, ColorUnknownReason.lowMargin);
    });

    test('45 % dominante y 20 % segundo sigue UNKNOWN sin mayoría', () {
      final observation = analyzer.analyze(
        rgbBytes: _imageFromRuns([
          (count: 45, rgb: [255, 0, 0]),
          (count: 20, rgb: [0, 0, 255]),
          (count: 12, rgb: [0, 255, 0]),
          (count: 12, rgb: [255, 255, 0]),
          (count: 11, rgb: [0, 0, 0]),
        ]),
        imageWidth: 100,
        imageHeight: 1,
        region: fullRegion,
      );

      expect(observation.color, DetectedColor.unknown);
      expect(observation.dominantRatio, closeTo(.45, 1e-9));
      expect(observation.secondRatio, closeTo(.20, 1e-9));
      expect(observation.dominanceMargin, closeTo(.25, 1e-9));
      expect(observation.unknownReason, ColorUnknownReason.lowDominance);
    });
  });

  test('recorte interior elimina un borde azul contaminante', () {
    final image = _imageWithBorder(
      width: 20,
      height: 20,
      borderSize: 4,
      borderRgb: [0, 0, 255],
      centerRgb: [255, 0, 0],
    );
    const croppedAnalyzer = ColorAnalyzer(
      config: ColorAnalyzerConfig(
        innerMarginFraction: 0.20,
        minimumValidPixels: 1,
      ),
    );
    const uncroppedAnalyzer = ColorAnalyzer(
      config: ColorAnalyzerConfig(
        innerMarginFraction: 0,
        minimumValidPixels: 1,
      ),
    );

    final cropped = croppedAnalyzer.analyze(
      rgbBytes: image,
      imageWidth: 20,
      imageHeight: 20,
      region: fullRegion,
    );
    final uncropped = uncroppedAnalyzer.analyze(
      rgbBytes: image,
      imageWidth: 20,
      imageHeight: 20,
      region: fullRegion,
    );

    expect(cropped.color, DetectedColor.red);
    expect(cropped.validPixelCount, 144);
    expect(cropped.analyzedPixelRatio, closeTo(0.36, 1e-9));
    expect(uncropped.color, DetectedColor.blue);
  });

  test('región con evidencia insuficiente produce UNKNOWN', () {
    final observation = defaultAnalyzer.analyze(
      rgbBytes: _uniformImage(4, 4, [255, 0, 0]),
      imageWidth: 4,
      imageHeight: 4,
      region: fullRegion,
    );

    expect(observation.color, DetectedColor.unknown);
    expect(observation.confidence, 0);
    expect(observation.validPixelCount, lessThan(25));
    expect(observation.unknownReason, ColorUnknownReason.insufficientPixels);
  });

  test('rechaza un buffer RGB con longitud incorrecta', () {
    expect(
      () => defaultAnalyzer.analyze(
        rgbBytes: Uint8List(10),
        imageWidth: 2,
        imageHeight: 2,
        region: fullRegion,
      ),
      throwsArgumentError,
    );
  });
}

Uint8List _uniformImage(int width, int height, List<int> rgb) => _mixedImage(
  width: width,
  height: height,
  firstRgb: rgb,
  firstPixelCount: width * height,
  secondRgb: rgb,
);

Uint8List _mixedImage({
  required int width,
  required int height,
  required List<int> firstRgb,
  required int firstPixelCount,
  required List<int> secondRgb,
}) {
  final pixelCount = width * height;
  final bytes = Uint8List(pixelCount * 3);
  for (var pixel = 0; pixel < pixelCount; pixel++) {
    final rgb = pixel < firstPixelCount ? firstRgb : secondRgb;
    bytes[pixel * 3] = rgb[0];
    bytes[pixel * 3 + 1] = rgb[1];
    bytes[pixel * 3 + 2] = rgb[2];
  }
  return bytes;
}

Uint8List _imageFromRuns(List<({int count, List<int> rgb})> runs) {
  final pixelCount = runs.fold<int>(0, (sum, run) => sum + run.count);
  final bytes = Uint8List(pixelCount * 3);
  var pixel = 0;
  for (final run in runs) {
    for (var index = 0; index < run.count; index++, pixel++) {
      bytes[pixel * 3] = run.rgb[0];
      bytes[pixel * 3 + 1] = run.rgb[1];
      bytes[pixel * 3 + 2] = run.rgb[2];
    }
  }
  return bytes;
}

Uint8List _imageWithBorder({
  required int width,
  required int height,
  required int borderSize,
  required List<int> borderRgb,
  required List<int> centerRgb,
}) {
  final bytes = Uint8List(width * height * 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final isBorder =
          x < borderSize ||
          y < borderSize ||
          x >= width - borderSize ||
          y >= height - borderSize;
      final rgb = isBorder ? borderRgb : centerRgb;
      final offset = (y * width + x) * 3;
      bytes[offset] = rgb[0];
      bytes[offset + 1] = rgb[1];
      bytes[offset + 2] = rgb[2];
    }
  }
  return bytes;
}
