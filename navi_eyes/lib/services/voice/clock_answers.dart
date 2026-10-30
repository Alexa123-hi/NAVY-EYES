/// La hora y la fecha dichas como en Colombia, con el reloj del teléfono:
/// sin Internet y sin esperar a Gemini.
library;

/// «Son las 3 y cuarto de la tarde.» / «Es la una en punto de la
/// madrugada.»
String spokenTime(DateTime now) {
  final hour = now.hour, minute = now.minute;
  final h12 = hour % 12 == 0 ? 12 : hour % 12;
  final start = h12 == 1 ? 'Es la una' : 'Son las $h12';
  final minutes = switch (minute) {
    0 => ' en punto',
    15 => ' y cuarto',
    30 => ' y media',
    _ => ' y $minute',
  };
  final period = hour == 12
      ? 'del mediodía'
      : hour < 6
      ? 'de la madrugada'
      : hour < 12
      ? 'de la mañana'
      : hour < 19
      ? 'de la tarde'
      : 'de la noche';
  return '$start$minutes $period.';
}

/// «Hoy es lunes 26 de octubre de 2026.»
String spokenDate(DateTime now) {
  const days = [
    'lunes',
    'martes',
    'miércoles',
    'jueves',
    'viernes',
    'sábado',
    'domingo',
  ];
  const months = [
    'enero',
    'febrero',
    'marzo',
    'abril',
    'mayo',
    'junio',
    'julio',
    'agosto',
    'septiembre',
    'octubre',
    'noviembre',
    'diciembre',
  ];
  return 'Hoy es ${days[now.weekday - 1]} ${now.day} de '
      '${months[now.month - 1]} de ${now.year}.';
}
