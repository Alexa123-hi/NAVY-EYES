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
