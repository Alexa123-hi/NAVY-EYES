/// Cosas por las que se puede preguntar a la cámara («¿hay una persona en
/// frente?»): cómo las dice la persona (sin tildes, en minúscula) y qué clase
/// del detector son.
const objectWords = <String, String>{
  'persona': 'person',
  'alguien': 'person',
  'gente': 'person',
  'hombre': 'person',
  'mujer': 'person',
  'senor': 'person',
  'senora': 'person',
  'nino': 'person',
  'nina': 'person',
  'silla': 'chair',
  'mesa': 'dining table',
  'sofa': 'couch',
  'sillon': 'couch',
  'cama': 'bed',
  'banca': 'bench',
  'banco': 'bench',
  'carro': 'car',
  'auto': 'car',
  'automovil': 'car',
  'coche': 'car',
  'vehiculo': 'car',
  'taxi': 'car',
  'moto': 'motorcycle',
  'motocicleta': 'motorcycle',
  'bicicleta': 'bicycle',
  'bici': 'bicycle',
  'cicla': 'bicycle',
  'bus': 'bus',
  'buseta': 'bus',
  'autobus': 'bus',
  'camion': 'truck',
  'tren': 'train',
  'perro': 'dog',
  'gato': 'cat',
  'pajaro': 'bird',
  'ave': 'bird',
  'caballo': 'horse',
  'vaca': 'cow',
  'semaforo': 'traffic light',
  'pare': 'stop sign',
  'hidrante': 'fire hydrant',
  'botella': 'bottle',
  'taza': 'cup',
  'vaso': 'cup',
  'celular': 'cell phone',
  'telefono': 'cell phone',
  'computador': 'laptop',
  'computadora': 'laptop',
  'portatil': 'laptop',
  'televisor': 'tv',
  'television': 'tv',
  'tele': 'tv',
  'mochila': 'backpack',
  'maleta': 'suitcase',
  'bolso': 'handbag',
  'cartera': 'handbag',
  'paraguas': 'umbrella',
  'sombrilla': 'umbrella',
  'planta': 'potted plant',
  'matera': 'potted plant',
  'inodoro': 'toilet',
  'sanitario': 'toilet',
  'nevera': 'refrigerator',
  'refrigerador': 'refrigerator',
  'libro': 'book',
  'reloj': 'clock',
};

/// Cómo se nombra cada clase en la respuesta: una, ninguna y varias.
typedef ObjectNames = ({String one, String none, String many});

const objectNames = <String, ObjectNames>{
  'person': (one: 'una persona', none: 'ninguna persona', many: 'personas'),
  'chair': (one: 'una silla', none: 'ninguna silla', many: 'sillas'),
  'dining table': (one: 'una mesa', none: 'ninguna mesa', many: 'mesas'),
  'couch': (one: 'un sofá', none: 'ningún sofá', many: 'sofás'),
  'bed': (one: 'una cama', none: 'ninguna cama', many: 'camas'),
  'bench': (one: 'una banca', none: 'ninguna banca', many: 'bancas'),
  'car': (one: 'un carro', none: 'ningún carro', many: 'carros'),
  'motorcycle': (one: 'una moto', none: 'ninguna moto', many: 'motos'),
  'bicycle': (
    one: 'una bicicleta',
    none: 'ninguna bicicleta',
    many: 'bicicletas',
  ),
  'bus': (one: 'un bus', none: 'ningún bus', many: 'buses'),
  'truck': (one: 'un camión', none: 'ningún camión', many: 'camiones'),
  'train': (one: 'un tren', none: 'ningún tren', many: 'trenes'),
  'dog': (one: 'un perro', none: 'ningún perro', many: 'perros'),
  'cat': (one: 'un gato', none: 'ningún gato', many: 'gatos'),
  'bird': (one: 'un pájaro', none: 'ningún pájaro', many: 'pájaros'),
  'horse': (one: 'un caballo', none: 'ningún caballo', many: 'caballos'),
  'cow': (one: 'una vaca', none: 'ninguna vaca', many: 'vacas'),
  'traffic light': (
    one: 'un semáforo',
    none: 'ningún semáforo',
    many: 'semáforos',
  ),
  'stop sign': (
    one: 'una señal de pare',
    none: 'ninguna señal de pare',
    many: 'señales de pare',
  ),
  'fire hydrant': (
    one: 'un hidrante',
    none: 'ningún hidrante',
    many: 'hidrantes',
  ),
  'bottle': (one: 'una botella', none: 'ninguna botella', many: 'botellas'),
  'cup': (one: 'una taza', none: 'ninguna taza', many: 'tazas'),
  'cell phone': (one: 'un celular', none: 'ningún celular', many: 'celulares'),
  'laptop': (
    one: 'un computador',
    none: 'ningún computador',
    many: 'computadores',
  ),
  'tv': (one: 'un televisor', none: 'ningún televisor', many: 'televisores'),
  'backpack': (one: 'una mochila', none: 'ninguna mochila', many: 'mochilas'),
  'suitcase': (one: 'una maleta', none: 'ninguna maleta', many: 'maletas'),
  'handbag': (one: 'un bolso', none: 'ningún bolso', many: 'bolsos'),
  'umbrella': (
    one: 'una sombrilla',
    none: 'ninguna sombrilla',
    many: 'sombrillas',
  ),
  'potted plant': (one: 'una planta', none: 'ninguna planta', many: 'plantas'),
  'toilet': (one: 'un inodoro', none: 'ningún inodoro', many: 'inodoros'),
  'refrigerator': (one: 'una nevera', none: 'ninguna nevera', many: 'neveras'),
  'book': (one: 'un libro', none: 'ningún libro', many: 'libros'),
  'clock': (one: 'un reloj', none: 'ningún reloj', many: 'relojes'),
};

/// La clase del detector para una palabra dicha («personas» → `person`), o
/// `null` si la cámara no la reconoce.
String? objectLabelFor(String word) {
  final w = word.trim().toLowerCase();
  if (w.isEmpty) return null;
  final direct = objectWords[w];
  if (direct != null) return direct;
  // Plurales: «personas», «camiones», «relojes».
  if (w.endsWith('es')) {
    final singular = objectWords[w.substring(0, w.length - 2)];
    if (singular != null) return singular;
  }
  if (w.endsWith('s')) return objectWords[w.substring(0, w.length - 1)];
  return null;
}
