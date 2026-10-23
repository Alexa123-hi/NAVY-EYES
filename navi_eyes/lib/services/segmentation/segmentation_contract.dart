const segmentationInputShape = <int>[1, 512, 512, 3];
const segmentationOutputShape = <int>[1, 128, 128, 150];
const segmentationInputWidth = 512;
const segmentationInputHeight = 512;
const segmentationMapWidth = 128;
const segmentationMapHeight = 128;
const segmentationClassCount = 150;
const segmentationInputElementCount = 1 * 512 * 512 * 3;
const segmentationOutputElementCount = 1 * 128 * 128 * 150;
const segmentationInputByteCount = segmentationInputElementCount * 4;
const segmentationOutputByteCount = segmentationOutputElementCount * 4;

const segmentationKeepClasses = <int, String>{
  0: 'wall',
  3: 'floor',
  6: 'road',
  11: 'sidewalk',
  14: 'door',
  32: 'fence',
  38: 'railing',
  53: 'stairs',
  59: 'stairway',
  95: 'bannister',
  96: 'escalator',
};

/// Clases ADE20K que solo van al mapa de etiquetas (no al resumen KEEP ni a la
/// fusión de 308 entradas): obstáculos y desniveles para el corredor de marcha.
/// En `labelMap` ocupan los índices siguientes a las KEEP, en este orden.
const segmentationObstacleClasses = <int, String>{
  93: 'pole',
  42: 'column',
  87: 'streetlight',
  4: 'tree',
  43: 'signboard',
  138: 'ashcan',
  41: 'box',
  111: 'barrel',
  17: 'plant',
  121: 'step',
  // Muebles de interior que YOLO (COCO) no reconoce y referencias para
  // orientarse. Al final para no mover los índices anteriores.
  33: 'desk',
  15: 'table',
  10: 'cabinet',
  35: 'wardrobe',
  44: 'chest of drawers',
  24: 'shelf',
  62: 'bookcase',
  45: 'counter',
  8: 'windowpane',
};

/// Nombre de cada índice de `labelMap`: primero KEEP, después obstáculos.
final segmentationLabelNames = List<String>.unmodifiable([
  ...segmentationKeepClasses.values,
  ...segmentationObstacleClasses.values,
]);
