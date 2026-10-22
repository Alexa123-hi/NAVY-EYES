import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';

void main() {
  test('envía el JSON en UTF-8 (tildes y ñ intactas)', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final received = <int>[];
    server.listen((request) async {
      await for (final chunk in request) {
        received.addAll(chunk);
      }
      request.response
        ..statusCode = 200
        ..write('{}');
      await request.response.close();
    });

    await const HttpRoutingTransport().postJson(
      Uri.parse('http://127.0.0.1:${server.port}/'),
      headers: {HttpHeaders.contentTypeHeader: 'application/json'},
      body: {'text': 'Un momento, busco tu ubicación en Bogotá, Nariño.'},
    );

    expect(
      received,
      utf8.encode(
        '{"text":"Un momento, busco tu ubicación en Bogotá, Nariño."}',
      ),
    );
  });
}
