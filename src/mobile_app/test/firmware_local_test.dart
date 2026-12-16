import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:incubapp_lite/services/firmware_local.dart';

/// Release falso con la estructura de GitHub: /download/<versión>/<archivo>.
Map<String, List<int>> release(String version, Map<String, String> archivos) {
  final files = [
    for (final e in archivos.entries)
      {'name': e.key, 'size': utf8.encode(e.value).length, 'crc32': Crc32.hex(utf8.encode(e.value))}
  ];
  return {
    '/download/$version/manifest.json':
        utf8.encode(jsonEncode({'version': version, 'files': files})),
    for (final e in archivos.entries) '/download/$version/${e.key}': utf8.encode(e.value),
  };
}

void main() {
  late Directory base;
  setUp(() => base = Directory.systemTemp.createTempSync('fw'));
  tearDown(() => base.deleteSync(recursive: true));

  FirmwareLocal con(Map<String, List<int>> servidor) => FirmwareLocal(
      base: base,
      cliente: MockClient((req) async {
        final p = req.url.path.replaceFirst(RegExp(r'^.*/releases'), '');
        final latest = p.startsWith('/latest/') ? servidor.keys.first : p;
        final datos = servidor[latest];
        return datos == null ? http.Response('', 404) : http.Response.bytes(datos, 200);
      }));

  test('CRC32 igual al de zlib', () {
    expect(Crc32.hex(utf8.encode('123456789')), 'cbf43926');
    expect(Crc32.hex([]), '00000000');
  });

  test('manifiesto: mismas reglas que la placa', () {
    expect(
        () => Manifiesto.parse(
            '{"version":"3.0","files":[{"name":"../init.lua","size":1,"crc32":"00000000"}]}'),
        throwsFormatException);
    expect(
        () => Manifiesto.parse(
            '{"version":"3.0","files":[{"name":"x.lua","size":1,"crc32":"00000000"}]}'),
        throwsFormatException); // sin main.lua
    expect(Manifiesto.versionValida('3.0'), isTrue);
    expect(Manifiesto.versionValida('a b'), isFalse);
  });

  test('descarga, guarda y sirve un release como GitHub', () async {
    final fw = con(release('3.0', {'main.lua': 'main', 'deque.lua': 'deque'}));
    final r = await fw.descargar(version: '3.0');
    expect(r.version, '3.0');
    expect((await fw.guardado())?.version, '3.0');

    final srv = ServidorFirmware(r);
    await srv.iniciar(puerto: 0);
    final u = 'http://127.0.0.1:${srv.puerto}/download/3.0';
    expect((await http.get(Uri.parse('$u/deque.lua'))).body, 'deque');
    expect(
        Manifiesto.parse((await http.get(Uri.parse('$u/manifest.json'))).body).archivos.length, 2);
    expect((await http.get(Uri.parse('$u/credentials.lua'))).statusCode, 404);
    await srv.detener();
  });

  test('un archivo dañado no reemplaza el release guardado', () async {
    await con(release('3.0', {'main.lua': 'main'})).descargar(version: '3.0');
    final roto = release('3.1', {'main.lua': 'main nuevo'});
    roto['/download/3.1/main.lua'] = utf8.encode('dañado');
    await expectLater(con(roto).descargar(version: '3.1'), throwsFormatException);
    expect((await FirmwareLocal(base: base).guardado())?.version, '3.0');
  });

  test('404 si la versión no existe', () async {
    await expectLater(con({}).descargar(version: '9.9'), throwsA(isA<HttpException>()));
  });
}
