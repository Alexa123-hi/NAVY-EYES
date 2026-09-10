import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/app/navi_eyes_app.dart';

void main() {
  testWidgets('muestra la pantalla principal accesible', (tester) async {
    await tester.pumpWidget(const NaviEyesApp());

    expect(find.text('NAVI-EYES'), findsOneWidget);
    expect(find.text('Iniciar asistencia'), findsOneWidget);
    expect(find.text('Navegar a un destino'), findsOneWidget);
    expect(find.text('Reconocer entorno'), findsOneWidget);
    expect(find.text('Reconocer color'), findsOneWidget);
    expect(find.text('Configuración'), findsOneWidget);
  });

  testWidgets('informa que una función pertenece a una fase posterior', (
    tester,
  ) async {
    await tester.pumpWidget(const NaviEyesApp());
    await tester.tap(find.text('Iniciar asistencia'));
    await tester.pump();

    expect(
      find.text('Iniciar asistencia estará disponible en una fase posterior.'),
      findsOneWidget,
    );
  });
}
