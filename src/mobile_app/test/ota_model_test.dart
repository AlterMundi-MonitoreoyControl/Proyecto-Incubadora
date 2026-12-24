import 'package:flutter_test/flutter_test.dart';
import 'package:incubapp_lite/models/ota_model.dart';

void main() {
  test('lee GET /ota con una versión disponible', () {
    final info = OtaInfo.parse('{"estado":"available","activo":"A","modo":"normal",'
        '"instalada":{"version":"v2","sha":"abc"},"anterior":{},'
        '"disponible":{"version":"v3","sha":"def"},"cambios":["incubator.lua","ota.lua"],'
        '"ultimo":"ok"}');
    expect(info.instalada, 'v2');
    expect(info.anterior, isNull); // la otra copia no tiene firmware
    expect(info.disponible, 'v3');
    expect(info.cambios, ['incubator.lua', 'ota.lua']);
    expect(info.hayDisponible, isTrue);
    expect(info.puedeVolver, isFalse);
    expect(info.ocupada, isFalse);
    expect(info.disponibleRechazada, isFalse);
  });

  test('lista vacía codificada como {} por la placa', () {
    final info = OtaInfo.parse('{"estado":"up_to_date","cambios":{}}');
    expect(info.cambios, isEmpty);
    expect(info.estadoTexto, 'Está actualizada');
  });

  test('versión subida por cable muestra el commit', () {
    final info = OtaInfo.parse('{"estado":"idle",'
        '"instalada":{"version":"cable","sha":"1c7966d-modificado"},"anterior":{"version":"cable"}}');
    expect(info.instalada, 'por cable (1c7966d-modificado)');
    expect(info.anterior, 'por cable');
  });

  test('progreso de la descarga', () {
    final info = OtaInfo.parse('{"estado":"downloading","progreso":'
        '{"archivo":"incubator.lua","hechos":3,"total":12}}');
    expect(info.ocupada, isTrue);
    expect(info.fraccion, 0.25);
    expect(info.progresoArchivo, 'incubator.lua');
  });

  test('en prueba y versión rechazada', () {
    final info = OtaInfo.parse('{"estado":"available","modo":"prueba",'
        '"anterior":{"version":"v2"},"disponible":{"version":"v3"},"rechazada":"v3"}');
    expect(info.enPrueba, isTrue);
    expect(info.sinHardware, isFalse);
    expect(OtaInfo.parse('{"modo":"prueba","sin_hardware":true}').sinHardware, isTrue);
    expect(info.disponibleRechazada, isTrue);
    expect(info.puedeVolver, isTrue);
  });

  test('motivos de la vuelta atrás', () {
    expect(OtaInfo.motivoTexto(null), isNull);
    expect(OtaInfo.motivoTexto('manual'), 'Se volvió a la versión anterior a pedido.');
    expect(OtaInfo.motivoTexto('timeout: faltan temperatura_ok,rotacion_ok'),
        'La versión nueva no confirmó a tiempo que funciona (faltó: temperatura, rotación).');
    expect(OtaInfo.motivoTexto('rotation: [R] rotation error ----- sensors not activated'),
        'Falla de la rotación: [R] rotation error ----- sensors not activated');
    expect(OtaInfo.motivoTexto('error_carga: main.lua:3: boom'),
        'La versión nueva no pudo arrancar.');
    expect(OtaInfo.motivoTexto('reinicio_en_prueba'), contains('corte de luz'));
    expect(OtaInfo.motivoTexto('otra cosa'), 'otra cosa');
  });
}
