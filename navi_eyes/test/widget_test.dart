import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/app/app.dart';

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

  testWidgets('abre la vista de cámara desde reconocer entorno', (
    tester,
  ) async {
    await tester.pumpWidget(const NaviEyesApp());

    await tester.tap(find.text('Reconocer entorno'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Vista previa de cámara'), findsOneWidget);
  });
}
