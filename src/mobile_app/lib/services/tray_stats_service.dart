import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:incubapp_lite/models/config_model.dart';
import 'package:incubapp_lite/utils/constants.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Datos que se cargan al cerrar el ciclo (solo en el celu, no en la incubadora).
class CloseInfo {
  final int fechaNacimiento; // ms
  final String observaciones;
  final String hallazgos; // ¿pudieron abrir los que no nacieron? ¿qué encontraron?

  const CloseInfo({
    required this.fechaNacimiento,
    this.observaciones = '',
    this.hallazgos = '',
  });

  factory CloseInfo.fromJson(Map<String, dynamic> j) => CloseInfo(
        fechaNacimiento: j['fecha_nacimiento'],
        observaciones: j['observaciones'] ?? '',
        hallazgos: j['hallazgos'] ?? '',
      );

  Map<String, dynamic> toJson() => {
        'fecha_nacimiento': fechaNacimiento,
        'observaciones': observaciones,
        'hallazgos': hallazgos,
      };
}

/// Valida los contadores [colocados, descartados, nacidos] (-1 = sin dato).
/// Devuelve el mensaje de error, o null si están bien.
String? validateTrayStats(List<int> stats) {
  final colocados = stats[0];
  final descartados = stats[1] < 0 ? 0 : stats[1];
  final nacidos = stats[2] < 0 ? 0 : stats[2];
  if (colocados >= 0 && descartados + nacidos > colocados) {
    return 'Descartados ($descartados) + nacidos ($nacidos) no puede superar '
        'los huevos cargados ($colocados)';
  }
  return null;
}

/// Estadísticas de un lote (un ciclo de una bandeja).
/// -1 en un contador = todavía sin dato.
class TrayLot {
  final String device; // hash de la incubadora, igual que en "mediciones"
  final String name; // incubator_name, solo informativo
  final int tray; // 1..3
  final int loadDate; // ms, día 0
  final int colocados; // huevos cargados en total
  final int descartados; // descartados por ovoscopio
  final int nacidos; // nacidos vivos
  final CloseInfo? close; // != null => ciclo cerrado

  TrayLot({
    required this.device,
    required this.name,
    required this.tray,
    required this.loadDate,
    required this.colocados,
    required this.descartados,
    required this.nacidos,
    this.close,
  });

  bool get cerrado => close != null;

  /// incubadora-fecha-bandeja, p. ej. incu-441d64394ae8-2026-12-01-b2
  String get id => '$device-${_ymd(loadDate)}-b$tray';

  bool get hasData => colocados >= 0 || descartados >= 0 || nacidos >= 0;

  static String _ymd(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  /// Lote en curso de la bandeja [index] (0..2) según la config, o null si está vacía.
  static TrayLot? fromConfig(Config c, int index, {CloseInfo? close}) {
    final date = c.trayDate(index);
    if (date <= 0) return null;
    return TrayLot(
      device: c.hash,
      name: c.incubatorName,
      tray: index + 1,
      loadDate: date,
      colocados: c.trayStat(index, 0),
      descartados: c.trayStat(index, 1),
      nacidos: c.trayStat(index, 2),
      close: close,
    );
  }

  factory TrayLot.fromJson(Map<String, dynamic> j) => TrayLot(
        device: j['device'],
        name: j['name'] ?? '',
        tray: j['tray'],
        loadDate: j['load_date'],
        colocados: j['colocados'] ?? -1,
        descartados: j['descartados'] ?? -1,
        nacidos: j['nacidos'] ?? -1,
        close: j['close'] == null ? null : CloseInfo.fromJson(j['close']),
      );

  Map<String, dynamic> toJson() => {
        'device': device,
        'name': name,
        'tray': tray,
        'load_date': loadDate,
        'colocados': colocados,
        'descartados': descartados,
        'nacidos': nacidos,
        'close': close?.toJson(),
      };

  /// Línea de Influx (precision=ms). El timestamp es el día de carga, así un
  /// reenvío pisa el punto anterior en lugar de duplicarlo. El cierre va 1 ms
  /// después: un parcial atrasado (de otro celu) no puede pisar al cerrado.
  /// "cerrado" es un campo y no un tag para no partir la serie.
  String toLineProtocol() {
    String tag(String s) =>
        s.replaceAllMapped(RegExp(r'[ ,=\\]'), (m) => '\\${m[0]}');
    // Line protocol no admite saltos de línea en los valores
    String str(String s) => '"${s.replaceAll(RegExp(r'[\r\n]+'), ' ').replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';
    final c = close;
    final fields = <String>[
      if (colocados >= 0) 'colocados=${colocados}i',
      if (descartados >= 0) 'descartados=${descartados}i',
      if (nacidos >= 0) 'nacidos=${nacidos}i',
      'cerrado=$cerrado',
      'nombre=${str(name)}',
      if (c != null) ...[
        'fecha_nacimiento=${str(_ymd(c.fechaNacimiento))}',
        if (c.observaciones.trim().isNotEmpty)
          'observaciones=${str(c.observaciones.trim())}',
        if (c.hallazgos.trim().isNotEmpty)
          'hallazgos=${str(c.hallazgos.trim())}',
      ],
    ];
    return 'nacimientos,device=${tag(device)},bandeja=$tray,lote=${tag(id)} '
        '${fields.join(',')} ${cerrado ? loadDate + 1 : loadDate}';
  }
}

String _two(int n) => n.toString().padLeft(2, '0');

/// dd/mm/aaaa
String formatDate(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${_two(d.day)}/${_two(d.month)}/${d.year}';
}

/// dd/mm/aaaa hh:mm
String formatDateTime(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${formatDate(ms)} ${_two(d.hour)}:${_two(d.minute)}';
}

/// Resumen corto de los contadores: 🥚30 🔦❌4 🐣—
String statsSummary(TrayLot l) {
  String v(int n) => n >= 0 ? '$n' : '—';
  return '🥚${v(l.colocados)} 🔦❌${v(l.descartados)} 🐣${v(l.nacidos)}';
}

/// Un evento del historial de un lote. [count] > 1 cuando se agrupan
/// intentos fallidos iguales seguidos.
class LotEvent {
  final int t; // ms
  final String msg;
  final int count;
  final int? firstT; // primer intento del grupo

  const LotEvent(this.t, this.msg, {this.count = 1, this.firstT});

  factory LotEvent.fromJson(Map<String, dynamic> j) =>
      LotEvent(j['t'], j['m'], count: j['n'] ?? 1, firstT: j['f']);

  Map<String, dynamic> toJson() =>
      {'t': t, 'm': msg, if (count > 1) 'n': count, if (firstT != null) 'f': firstT};
}

/// Registro de un lote en el celu: últimos datos, estado de envío, verificación
/// en Grafana e historial de eventos.
class LotRecord {
  TrayLot lot;
  bool sent; // false = pendiente de envío
  int? sentAt;
  int attempts; // intentos fallidos desde el último guardado
  String? lastError;
  bool lastErrorIsServer; // true = respondió el servidor con error (no falta de internet)
  int? verifiedAt;
  String? verifyError;
  int updatedAt;
  List<LotEvent> events;

  LotRecord({
    required this.lot,
    this.sent = false,
    this.sentAt,
    this.attempts = 0,
    this.lastError,
    this.lastErrorIsServer = false,
    this.verifiedAt,
    this.verifyError,
    required this.updatedAt,
    List<LotEvent>? events,
  }) : events = events ?? [];

  String get id => lot.id;

  factory LotRecord.fromJson(Map<String, dynamic> j) => LotRecord(
        lot: TrayLot.fromJson(j['lot']),
        sent: j['sent'] ?? false,
        sentAt: j['sent_at'],
        attempts: j['attempts'] ?? 0,
        lastError: j['last_error'],
        lastErrorIsServer: j['last_error_server'] ?? false,
        verifiedAt: j['verified_at'],
        verifyError: j['verify_error'],
        updatedAt: j['updated_at'] ?? 0,
        events: [
          for (final e in (j['events'] as List? ?? [])) LotEvent.fromJson(e)
        ],
      );

  Map<String, dynamic> toJson() => {
        'lot': lot.toJson(),
        'sent': sent,
        'sent_at': sentAt,
        'attempts': attempts,
        'last_error': lastError,
        'last_error_server': lastErrorIsServer,
        'verified_at': verifiedAt,
        'verify_error': verifyError,
        'updated_at': updatedAt,
        'events': [for (final e in events) e.toJson()],
      };

  static const _maxEvents = 30;

  /// Agrega un evento; si es igual al último, los agrupa.
  void addEvent(String msg, {int? now, bool group = false}) {
    final t = now ?? DateTime.now().millisecondsSinceEpoch;
    if (group && events.isNotEmpty && events.last.msg == msg) {
      final last = events.removeLast();
      events.add(LotEvent(t, msg,
          count: last.count + 1, firstT: last.firstT ?? last.t));
    } else {
      events.add(LotEvent(t, msg));
    }
    if (events.length > _maxEvents) {
      events.removeRange(0, events.length - _maxEvents);
    }
  }
}

/// Mantiene solo lo útil: nunca borra pendientes; de los enviados conserva
/// los de menos de un año y como máximo [maxRecords] en total.
Map<String, LotRecord> pruneRecords(Map<String, LotRecord> records,
    {int? now, int maxRecords = 100}) {
  final t = now ?? DateTime.now().millisecondsSinceEpoch;
  const year = 365 * 24 * 3600 * 1000;
  final keep = records.values
      .where((r) => !r.sent || t - r.updatedAt < year)
      .toList()
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  final out = <String, LotRecord>{};
  for (final r in keep) {
    if (!r.sent || out.length < maxRecords) out[r.id] = r;
  }
  return out;
}

/// CSV con las columnas de la planilla y el estado de cada registro.
/// Orden cronológico por fecha de carga.
String recordsToCsv(Iterable<LotRecord> records) {
  String cell(Object? v) {
    final s = (v ?? '').toString();
    return RegExp(r'[",\n\r]').hasMatch(s) ? '"${s.replaceAll('"', '""')}"' : s;
  }

  String n(int v) => v >= 0 ? '$v' : '';
  final rows = <List<Object?>>[
    [
      'Bandeja número',
      'Fecha del nacimiento',
      'Cantidad de huevos cargados en total en la bandeja',
      'Cantidad descartados por ovoscopio',
      'Cantidad nacidos vivos',
      'Observaciones / comentarios',
      '¿Pudieron abrir los que no nacieron? ¿Qué encontraron?',
      'Fecha de carga',
      'Incubadora',
      'Lote',
      'Ciclo',
      'Envío',
      'Verificado en Grafana',
    ],
  ];
  final sorted = records.toList()
    ..sort((a, b) => a.lot.loadDate.compareTo(b.lot.loadDate));
  for (final r in sorted) {
    final l = r.lot;
    final c = l.close;
    rows.add([
      l.tray,
      c != null ? formatDate(c.fechaNacimiento) : '',
      n(l.colocados),
      n(l.descartados),
      n(l.nacidos),
      c?.observaciones.trim() ?? '',
      c?.hallazgos.trim() ?? '',
      formatDate(l.loadDate),
      l.name,
      l.id,
      l.cerrado ? 'cerrado' : 'en curso',
      r.sent ? 'enviado ${formatDateTime(r.sentAt ?? r.updatedAt)}' : 'pendiente',
      r.verifiedAt != null ? formatDateTime(r.verifiedAt!) : (r.verifyError ?? ''),
    ]);
  }
  return rows.map((row) => row.map(cell).join(',')).join('\r\n') + '\r\n';
}

/// Resultado de comparar lo que hay en Influx con lo enviado. null = coincide.
String? compareWithInflux(TrayLot lot, Map<String, dynamic>? row) {
  if (row == null) return 'No está en Grafana';
  int f(String k) => (row[k] as num?)?.toInt() ?? -1;
  final diffs = <String>[
    if (f('colocados') != lot.colocados) 'cargados',
    if (f('descartados') != lot.descartados) 'descartados',
    if (f('nacidos') != lot.nacidos) 'nacidos',
    if ((row['cerrado'] ?? false) != lot.cerrado) 'cerrado',
  ];
  return diffs.isEmpty ? null : 'En Grafana difiere: ${diffs.join(', ')}';
}

/// Registro de lotes en el celu y su envío a Influx. Mientras estamos
/// conectados a la incubadora no hay internet: lo pendiente se reintenta al
/// abrir la app, al volver a primer plano y periódicamente. Un lote deja de
/// estar pendiente solo cuando Influx confirma que lo recibió.
class TrayStatsService with WidgetsBindingObserver {
  TrayStatsService._();
  static final TrayStatsService instance = TrayStatsService._();

  static const _recordsKey = 'tray_stats_records';
  static const _retryEvery = Duration(minutes: 3);

  /// Registros, del más reciente al más viejo. La UI escucha este valor.
  final ValueNotifier<List<LotRecord>> records =
      ValueNotifier<List<LotRecord>>(const []);

  Map<String, LotRecord> _records = {};
  Future<void>? _loading;
  Timer? _timer;
  bool _flushing = false;

  int get pendingCount => records.value.where((r) => !r.sent).length;
  bool get hasServerError =>
      records.value.any((r) => !r.sent && r.lastErrorIsServer);

  void start() {
    WidgetsBinding.instance.addObserver(this);
    _timer ??= Timer.periodic(_retryEvery, (_) => flush());
    flush();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) flush();
  }

  Future<void> _ensureLoaded() => _loading ??= _load();

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final m = jsonDecode(prefs.getString(_recordsKey) ?? '{}')
          as Map<String, dynamic>;
      _records = m.map((k, v) => MapEntry(k, LotRecord.fromJson(v)));
    } catch (e) {
      debugPrint('Registros ilegibles: $e');
      _records = {};
    }
    _publish();
  }

  void _publish() {
    final list = _records.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    records.value = list;
  }

  Future<void> _save() async {
    _records = pruneRecords(_records);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_recordsKey,
        jsonEncode(_records.map((k, v) => MapEntry(k, v.toJson()))));
    _publish();
  }

  /// Guarda el estado de un lote para enviar. Ignora lo que no cambió, y un
  /// parcial nunca pisa un cierre.
  Future<void> enqueue(TrayLot lot) async {
    await _ensureLoaded();
    final prev = _records[lot.id];
    if (prev != null) {
      if (prev.lot.cerrado && !lot.cerrado) return;
      if (prev.lot.toLineProtocol() == lot.toLineProtocol()) return;
    }
    if (!lot.hasData && !lot.cerrado) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final r = prev ?? LotRecord(lot: lot, updatedAt: now);
    r
      ..lot = lot
      ..sent = false
      ..attempts = 0
      ..lastError = null
      ..lastErrorIsServer = false
      ..verifiedAt = null
      ..verifyError = null
      ..updatedAt = now
      ..addEvent(lot.cerrado
          ? 'Ciclo cerrado: ${statsSummary(lot)}'
          : 'Datos guardados: ${statsSummary(lot)}');
    _records[lot.id] = r;
    await _save();
  }

  /// Guarda el estado parcial de las bandejas en ciclo leídas de la incubadora,
  /// así cualquier celu que lea la config termina enviando lo cargado por otro.
  Future<void> snapshotFromConfig(Config c) async {
    for (var i = 0; i < 3; i++) {
      final lot = TrayLot.fromConfig(c, i);
      if (lot != null) await enqueue(lot);
    }
  }

  /// Vuelve a poner un lote como pendiente y lo envía.
  Future<void> resend(String id) async {
    await _ensureLoaded();
    final r = _records[id];
    if (r == null) return;
    r
      ..sent = false
      ..attempts = 0
      ..verifiedAt = null
      ..verifyError = null
      ..addEvent('Reenvío solicitado');
    await _save();
    await flush();
  }

  /// Intenta enviar todo lo pendiente y verifica lo enviado.
  /// Devuelve cuántos lotes se enviaron.
  Future<int> flush() async {
    await _ensureLoaded();
    if (_flushing) return 0;
    _flushing = true;
    var ok = 0;
    final sentIds = <String>[];
    try {
      for (final r in _records.values.where((r) => !r.sent).toList()) {
        final line = r.lot.toLineProtocol();
        final now = DateTime.now().millisecondsSinceEpoch;
        try {
          final res = await http
              .post(Uri.parse(InfluxConstants.writeUrl),
                  headers: InfluxConstants.headers, body: line)
              .timeout(const Duration(seconds: 10));
          if (res.statusCode >= 200 && res.statusCode < 300) {
            // Si el lote cambió mientras se enviaba, queda pendiente
            if (r.lot.toLineProtocol() == line) {
              r
                ..sent = true
                ..sentAt = now
                ..lastError = null
                ..lastErrorIsServer = false
                ..addEvent('Enviado a Grafana ✓');
              sentIds.add(r.id);
              ok++;
            }
          } else {
            final body = res.body.length > 120
                ? '${res.body.substring(0, 120)}…'
                : res.body;
            r
              ..attempts += 1
              ..lastError = 'Error del servidor ${res.statusCode} $body'.trim()
              ..lastErrorIsServer = true
              ..addEvent(r.lastError!, group: true);
          }
        } catch (e) {
          // Sin internet (p. ej. conectados al AP de la incubadora)
          r
            ..attempts += 1
            ..lastError = 'Sin internet'
            ..lastErrorIsServer = false
            ..addEvent('Sin internet, se reintentará', group: true);
          await _save();
          return ok;
        }
      }
      await _save();
    } finally {
      _flushing = false;
    }
    for (final id in sentIds) {
      await verify(id, quiet: true);
    }
    return ok;
  }

  /// Consulta Influx y compara con lo enviado. Devuelve null si coincide, o el
  /// problema encontrado. Con [quiet], la falta de internet no se registra.
  Future<String?> verify(String id, {bool quiet = false}) async {
    await _ensureLoaded();
    final r = _records[id];
    if (r == null) return 'Registro inexistente';
    if (!r.sent) return 'Todavía no se envió';
    final lote = id.replaceAll(r"\", r"\\").replaceAll("'", r"\'");
    final uri = Uri.parse(InfluxConstants.queryUrl).replace(queryParameters: {
      'db': InfluxConstants.db,
      'epoch': 'ms',
      'q': "SELECT * FROM nacimientos WHERE \"lote\" = '$lote' "
          'ORDER BY time DESC LIMIT 1',
    });
    Map<String, dynamic>? row;
    try {
      final res = await http
          .get(uri, headers: InfluxConstants.headers)
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) {
        return 'Error del servidor ${res.statusCode}';
      }
      final results = (jsonDecode(res.body)['results'] as List?) ?? [];
      final series = results.isEmpty ? null : results.first['series'] as List?;
      if (series != null && series.isNotEmpty) {
        final cols = (series.first['columns'] as List).cast<String>();
        final vals = (series.first['values'] as List).first as List;
        row = {for (var i = 0; i < cols.length; i++) cols[i]: vals[i]};
      }
    } catch (e) {
      return quiet ? null : 'Sin internet';
    }
    final problem = compareWithInflux(r.lot, row);
    if (problem == null) {
      r
        ..verifiedAt = DateTime.now().millisecondsSinceEpoch
        ..verifyError = null
        ..addEvent('Verificado en Grafana ✓✓');
    } else {
      r
        ..verifiedAt = null
        ..verifyError = problem
        ..addEvent(problem);
    }
    await _save();
    return problem;
  }

  /// Verifica todos los enviados que todavía no se verificaron.
  /// Devuelve (verificados, con problemas), o null si no hay internet.
  Future<(int, int)?> verifyAll() async {
    await _ensureLoaded();
    var ok = 0, bad = 0;
    for (final r in _records.values
        .where((r) => r.sent && r.verifiedAt == null)
        .toList()) {
      final res = await verify(r.id);
      if (res == 'Sin internet') return null;
      res == null ? ok++ : bad++;
    }
    return (ok, bad);
  }

  Future<String> csv() async {
    await _ensureLoaded();
    return recordsToCsv(_records.values);
  }
}
