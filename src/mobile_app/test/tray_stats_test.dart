import 'package:flutter_test/flutter_test.dart';
import 'package:incubapp_lite/models/config_model.dart';
import 'package:incubapp_lite/services/tray_stats_service.dart';

void main() {
  final load = DateTime(2026, 12, 1, 10, 30).millisecondsSinceEpoch;

  final close = CloseInfo(
    fechaNacimiento: DateTime(2026, 12, 22).millisecondsSinceEpoch,
    observaciones: 'corte de luz\nel día 10',
    hallazgos: 'embriones "muertos" día 18',
  );

  Config config() => Config.fromJson({
        'hash': 'incu-441d64394ae8',
        'incubator_name': 'incu norte',
        'tray_two_date': load,
        'tray_two_colocados': 30,
        'tray_two_descartados': 26,
        'tray_two_nacidos': -1,
      });

  test('lee las estadísticas de la config, -1 si faltan', () {
    final c = config();
    expect(c.trayStats[1], [30, 26, -1]);
    expect(c.trayStats[0], [-1, -1, -1]);
    expect(c.toJson()['tray_two_descartados'], 26);
  });

  test('id incubadora-fecha-bandeja', () {
    final lot = TrayLot.fromConfig(config(), 1)!;
    expect(lot.id, 'incu-441d64394ae8-2026-12-01-b2');
    expect(TrayLot.fromConfig(config(), 0), isNull);
  });

  test('línea de Influx parcial: omite datos faltantes, cerrado=false', () {
    final lot = TrayLot.fromConfig(config(), 1)!;
    expect(
        lot.toLineProtocol(),
        'nacimientos,device=incu-441d64394ae8,bandeja=2,'
        'lote=incu-441d64394ae8-2026-12-01-b2 '
        'colocados=30i,descartados=26i,cerrado=false,nombre="incu norte" $load');
  });

  test('cierre: misma serie, 1 ms después del parcial, cerrado=true', () {
    final partial = TrayLot.fromConfig(config(), 1)!.toLineProtocol();
    final closed =
        TrayLot.fromConfig(config(), 1, close: close)!.toLineProtocol();
    expect(closed.split(' ').first, partial.split(' ').first);
    expect(closed.split(' ').last, '${load + 1}');
    expect(closed, contains('cerrado=true'));
  });

  test('round trip json de la cola', () {
    final lot = TrayLot.fromConfig(config(), 1, close: close)!;
    final back = TrayLot.fromJson(lot.toJson());
    expect(back.toLineProtocol(), lot.toLineProtocol());
  });

  test('cierre lleva fecha de nacimiento y las dos notas', () {
    final line =
        TrayLot.fromConfig(config(), 1, close: close)!.toLineProtocol();
    expect(line, contains('fecha_nacimiento="2026-12-22"'));
    expect(line, contains('observaciones="corte de luz el día 10"'));
    expect(line, contains(r'hallazgos="embriones \"muertos\" día 18"'));
    expect(line, isNot(contains('\n')));
  });

  test('cierre sin textos no manda campos vacíos', () {
    final line = TrayLot.fromConfig(config(), 1,
            close: CloseInfo(fechaNacimiento: load))!
        .toLineProtocol();
    expect(line, contains('fecha_nacimiento='));
    expect(line, isNot(contains('observaciones')));
    expect(line, isNot(contains('hallazgos')));
  });

  test('descartados + nacidos no puede superar los cargados', () {
    expect(validateTrayStats([30, 8, 22]), isNull);
    expect(validateTrayStats([30, 8, 23]), isNotNull);
    expect(validateTrayStats([30, -1, 31]), isNotNull);
    expect(validateTrayStats([30, 31, -1]), isNotNull);
    expect(validateTrayStats([-1, 8, 22]), isNull); // sin total no se valida
    expect(validateTrayStats([30, -1, -1]), isNull);
  });

  group('registros', () {
    LotRecord rec(int tray, int updated, {bool sent = true}) => LotRecord(
          lot: TrayLot(
              device: 'incu-x',
              name: 'n',
              tray: tray,
              loadDate: load + tray * 86400000,
              colocados: 30,
              descartados: 4,
              nacidos: 22,
              close: close),
          sent: sent,
          updatedAt: updated,
        );

    test('agrupa fallos iguales seguidos en el historial', () {
      final r = rec(1, 0, sent: false);
      r.addEvent('Ciclo cerrado', now: 1);
      r.addEvent('Sin internet', now: 2, group: true);
      r.addEvent('Sin internet', now: 5, group: true);
      r.addEvent('Sin internet', now: 9, group: true);
      expect(r.events.length, 2);
      expect(r.events.last.count, 3);
      expect(r.events.last.firstT, 2);
      expect(r.events.last.t, 9);
      final back = LotRecord.fromJson(r.toJson());
      expect(back.events.last.count, 3);
      expect(back.lot.toLineProtocol(), r.lot.toLineProtocol());
    });

    test('depuración: nunca borra pendientes, enviados hasta 1 año y 100', () {
      const day = 86400000;
      final now = 400 * day;
      final records = {
        for (final r in [
          rec(1, 0, sent: false), // pendiente viejísimo: se queda
          rec(2, 10 * day), // enviado hace más de un año: se va
          rec(3, 399 * day),
        ])
          r.id: r
      };
      final out = pruneRecords(records, now: now);
      expect(out.keys, containsAll([records.keys.first, records.keys.last]));
      expect(out.length, 2);

      final many = <String, LotRecord>{};
      for (var i = 0; i < 120; i++) {
        final r = rec(1, now - i)
          ..lot = TrayLot(
              device: 'incu-x',
              name: 'n',
              tray: 1,
              loadDate: load - i * day,
              colocados: 1,
              descartados: -1,
              nacidos: -1);
        many[r.id] = r;
      }
      many['p'] = rec(3, 0, sent: false);
      final pruned = pruneRecords(many, now: now, maxRecords: 100);
      expect(many.length, 121);
      expect(pruned.length, 101); // 100 enviados más nuevos + el pendiente
      expect(pruned.values.where((r) => !r.sent).length, 1);
      expect(pruned.containsKey(many.keys.first), isTrue); // el más nuevo
    });

    test('CSV con columnas de la planilla y comillas escapadas', () {
      final csv = recordsToCsv([rec(2, 0), rec(1, 0, sent: false)]);
      final lines = csv.trim().split('\r\n');
      expect(lines.first, startsWith('Bandeja número,Fecha del nacimiento,'));
      expect(lines.length, 3);
      expect(lines[1], startsWith('1,22/12/2026,30,4,22,'));
      expect(lines[1], contains('pendiente'));
      expect(lines[2], contains('"embriones ""muertos"" día 18"'));
      expect(lines[2], contains('enviado'));
    });

    test('compara lo enviado con lo que devuelve Influx', () {
      final lot = rec(1, 0).lot;
      expect(compareWithInflux(lot, null), 'No está en Grafana');
      expect(
          compareWithInflux(lot, {
            'colocados': 30,
            'descartados': 4,
            'nacidos': 22,
            'cerrado': true
          }),
          isNull);
      expect(
          compareWithInflux(lot, {
            'colocados': 30,
            'descartados': null,
            'nacidos': 22,
            'cerrado': false
          }),
          'En Grafana difiere: descartados, cerrado');
    });
  });
}
