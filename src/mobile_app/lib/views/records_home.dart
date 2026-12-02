import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:incubapp_lite/services/tray_stats_service.dart';

const _bg = Color.fromRGBO(65, 65, 65, 1);
const _white = TextStyle(color: Colors.white);
const _dim = TextStyle(color: Colors.white70);

/// Estado de un registro en una línea.
String statusLine(LotRecord r) {
  if (!r.sent) {
    final tries = r.attempts > 0
        ? ' · ${r.attempts} ${r.attempts == 1 ? 'intento' : 'intentos'} · último: ${r.lastError}'
        : '';
    return 'Pendiente de envío$tries';
  }
  final sent = 'Enviado ${formatDateTime(r.sentAt ?? r.updatedAt)}';
  if (r.verifiedAt != null) return '$sent · verificado ✓✓';
  if (r.verifyError != null) return '$sent · ⚠ ${r.verifyError}';
  return '$sent · sin verificar';
}

Widget statusIcon(LotRecord r) {
  if (!r.sent) {
    return r.lastErrorIsServer
        ? const Icon(Icons.error_outline, color: Colors.redAccent)
        : const Icon(Icons.schedule, color: Colors.amberAccent);
  }
  if (r.verifiedAt != null) {
    return const Icon(Icons.verified, color: Colors.lightGreenAccent);
  }
  if (r.verifyError != null) {
    return const Icon(Icons.warning_amber, color: Colors.orangeAccent);
  }
  return const Icon(Icons.cloud_done, color: Colors.lightGreen);
}

void _snack(BuildContext context, String msg) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
}

/// Lista de lotes registrados en el celu con su estado de envío. Funciona sin
/// conexión a la incubadora: todo sale de lo guardado en el teléfono.
class RecordsScreen extends StatefulWidget {
  const RecordsScreen({super.key});

  @override
  State<RecordsScreen> createState() => _RecordsScreenState();
}

class _RecordsScreenState extends State<RecordsScreen> {
  final _svc = TrayStatsService.instance;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _svc.flush(); // carga los registros y, si hay internet, envía lo pendiente
  }

  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await job();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendNow() => _run(() async {
        final before = _svc.pendingCount;
        final sent = await _svc.flush();
        if (!mounted) return;
        if (before == 0) {
          _snack(context, 'No hay nada pendiente');
        } else if (sent == 0) {
          _snack(context,
              'Sin internet: se enviará al desconectarse de la incubadora');
        } else {
          _snack(context, 'Enviados $sent de $before');
        }
      });

  Future<void> _verifyAll() => _run(() async {
        final res = await _svc.verifyAll();
        if (!mounted) return;
        if (res == null) {
          _snack(context, 'Sin internet: no se pudo consultar Grafana');
        } else if (res.$1 + res.$2 == 0) {
          _snack(context, 'Todo lo enviado ya está verificado');
        } else {
          _snack(context,
              'Verificados: ${res.$1}${res.$2 > 0 ? ' · con problemas: ${res.$2}' : ''}');
        }
      });

  Future<void> _shareCsv() => _run(() async {
        final csv = await _svc.csv();
        final d = DateTime.now();
        String two(int n) => n.toString().padLeft(2, '0');
        final name = 'nacimientos_${d.year}-${two(d.month)}-${two(d.day)}.csv';
        // BOM para que Excel lea bien los acentos
        final bytes = Uint8List.fromList(utf8.encode('﻿$csv'));
        await SharePlus.instance.share(ShareParams(
          files: [XFile.fromData(bytes, mimeType: 'text/csv', name: name)],
          fileNameOverrides: [name],
          subject: 'Registros de nacimientos',
        ));
      });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        title: const Text('Registros'),
        actions: [
          IconButton(
            tooltip: 'Verificar en Grafana',
            icon: const Icon(Icons.fact_check),
            onPressed: _busy ? null : _verifyAll,
          ),
          IconButton(
            tooltip: 'Exportar CSV',
            icon: const Icon(Icons.share),
            onPressed: _busy ? null : _shareCsv,
          ),
        ],
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator())
            : null,
      ),
      body: ValueListenableBuilder<List<LotRecord>>(
        valueListenable: _svc.records,
        builder: (context, records, _) {
          if (records.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'Todavía no hay registros.\nSe crean al cargar datos de las bandejas en Contador.',
                  textAlign: TextAlign.center,
                  style: _dim,
                ),
              ),
            );
          }
          final pending = records.where((r) => !r.sent).length;
          final verified = records.where((r) => r.verifiedAt != null).length;
          return ListView(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
            children: [
              Card(
                color: Colors.white10,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '$pending pendientes · ${records.length - pending} enviados · $verified verificados',
                          style: _white,
                        ),
                      ),
                      TextButton(
                        onPressed: _busy ? null : _sendNow,
                        child: const Text('Enviar ahora'),
                      ),
                    ],
                  ),
                ),
              ),
              for (final r in records)
                Card(
                  color: Colors.white10,
                  child: ListTile(
                    leading: statusIcon(r),
                    title: Text(
                      'Bandeja ${r.lot.tray} · cargada ${formatDate(r.lot.loadDate)}'
                      '${r.lot.cerrado ? ' · CERRADO' : ' · en curso'}',
                      style: _white,
                    ),
                    subtitle: Text(
                      '${statsSummary(r.lot)}\n${statusLine(r)}',
                      style: _dim,
                    ),
                    isThreeLine: true,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => RecordDetailScreen(id: r.id)),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Detalle de un lote: datos, notas, estado, historial de eventos y la línea
/// exacta que se envía a Influx.
class RecordDetailScreen extends StatefulWidget {
  final String id;
  const RecordDetailScreen({super.key, required this.id});

  @override
  State<RecordDetailScreen> createState() => _RecordDetailScreenState();
}

class _RecordDetailScreenState extends State<RecordDetailScreen> {
  final _svc = TrayStatsService.instance;
  bool _busy = false;

  Future<void> _run(Future<String?> Function() job, String okMsg) async {
    setState(() => _busy = true);
    try {
      final problem = await job();
      if (mounted) _snack(context, problem ?? okMsg);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<LotRecord>>(
      valueListenable: _svc.records,
      builder: (context, records, _) {
        final matches = records.where((r) => r.id == widget.id);
        if (matches.isEmpty) {
          return Scaffold(
            backgroundColor: _bg,
            appBar: AppBar(title: const Text('Registro')),
            body: const Center(child: Text('Registro no encontrado', style: _dim)),
          );
        }
        final r = matches.first;
        final l = r.lot;
        final c = l.close;
        String n(int v) => v >= 0 ? '$v' : '—';
        return Scaffold(
          backgroundColor: _bg,
          appBar: AppBar(
            title: Text('Bandeja ${l.tray} · ${formatDate(l.loadDate)}'),
            bottom: _busy
                ? const PreferredSize(
                    preferredSize: Size.fromHeight(4),
                    child: LinearProgressIndicator())
                : null,
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Row(children: [
                statusIcon(r),
                const SizedBox(width: 8),
                Expanded(child: Text(statusLine(r), style: _white)),
              ]),
              const SizedBox(height: 12),
              Wrap(spacing: 8, children: [
                if (!r.sent)
                  FilledButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _run(() async {
                              final sent = await _svc.flush();
                              return sent > 0 ? null : 'Sin internet';
                            }, 'Enviado'),
                    icon: const Icon(Icons.cloud_upload),
                    label: const Text('Enviar ahora'),
                  ),
                if (r.sent)
                  FilledButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _run(() => _svc.verify(r.id),
                            'Verificado en Grafana ✓✓'),
                    icon: const Icon(Icons.fact_check),
                    label: const Text('Verificar'),
                  ),
                if (r.sent)
                  OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _run(() async {
                              await _svc.resend(r.id);
                              return null;
                            }, 'Reenvío en curso'),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Reenviar'),
                  ),
              ]),
              _section('Datos'),
              _row('Incubadora', l.name),
              _row('Lote', l.id),
              _row('Ciclo', l.cerrado ? 'cerrado' : 'en curso'),
              _row('Fecha de carga', formatDateTime(l.loadDate)),
              _row('Fecha del nacimiento',
                  c != null ? formatDate(c.fechaNacimiento) : '—'),
              _row('🥚 Huevos cargados', n(l.colocados)),
              _row('🔦❌ Descartados por ovoscopio', n(l.descartados)),
              _row('🐣 Nacidos vivos', n(l.nacidos)),
              if (c != null) ...[
                _section('Notas'),
                _note('📝 Observaciones / comentarios', c.observaciones),
                _note('🔍 ¿Pudieron abrir los que no nacieron? ¿Qué encontraron?',
                    c.hallazgos),
              ],
              _section('Historial'),
              for (final e in r.events.reversed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    '${formatDateTime(e.t)}  ${e.msg}'
                    '${e.count > 1 ? '  (×${e.count} desde ${formatDateTime(e.firstT ?? e.t)})' : ''}',
                    style: _dim,
                  ),
                ),
              _section('Línea enviada a Influx'),
              GestureDetector(
                onLongPress: () {
                  Clipboard.setData(ClipboardData(text: l.toLineProtocol()));
                  _snack(context, 'Copiada');
                },
                child: SelectableText(
                  l.toLineProtocol(),
                  style: const TextStyle(
                      color: Colors.white70,
                      fontFamily: 'monospace',
                      fontSize: 12),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _section(String title) => Padding(
        padding: const EdgeInsets.only(top: 24, bottom: 8),
        child: Text(title,
            style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.bold)),
      );

  Widget _row(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 3, child: Text(k, style: _dim)),
            Expanded(flex: 4, child: Text(v, style: _white)),
          ],
        ),
      );

  Widget _note(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(k, style: _dim),
            const SizedBox(height: 2),
            Text(v.trim().isEmpty ? '—' : v.trim(), style: _white),
          ],
        ),
      );
}
