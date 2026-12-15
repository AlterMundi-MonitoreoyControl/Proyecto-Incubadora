import 'dart:async';

import 'package:flutter/material.dart';
import 'package:incubapp_lite/models/ota_model.dart';
import 'package:incubapp_lite/services/api_services.dart';
import 'package:incubapp_lite/views/widgets/incu_app_bar.dart';

/// Actualización remota del firmware: versión instalada, buscar, actualizar y volver atrás.
/// Ver src/embedded/doc/guia-subir-y-actualizar.md.
class FirmwareScreen extends StatefulWidget {
  const FirmwareScreen({super.key});

  @override
  State<FirmwareScreen> createState() => _FirmwareScreenState();
}

class _FirmwareScreenState extends State<FirmwareScreen> {
  final _api = ApiService();
  OtaInfo? _info;
  bool _cargando = true;
  bool _sinOta = false;
  bool _esperandoReinicio = false; // después de actualizar o volver atrás
  String? _mensaje;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _actualizar();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _actualizar() async {
    OtaInfo? info;
    try {
      info = await _api.getOta();
    } on OtaNoDisponible {
      if (!mounted) return;
      setState(() {
        _sinOta = true;
        _cargando = false;
      });
      return;
    }
    if (!mounted) return;
    setState(() {
      _cargando = false;
      if (info != null) {
        _info = info;
        // después de reiniciar la placa arranca en "idle"; "error": no llegó a reiniciar
        if (_esperandoReinicio && (info.estado == 'idle' || info.estado == 'error')) {
          _esperandoReinicio = false;
        }
      }
    });
    _programarConsulta();
  }

  /// Consulta seguido mientras la placa trabaja, reinicia o prueba una versión.
  void _programarConsulta() {
    _timer?.cancel();
    final info = _info;
    if (_esperandoReinicio || (info != null && (info.ocupada || info.enPrueba))) {
      final segundos = (info != null && info.enPrueba && !info.ocupada) ? 15 : 2;
      _timer = Timer(Duration(seconds: segundos), _actualizar);
    }
  }

  Future<void> _accion(Future<String?> Function() pedido, {bool reinicia = false}) async {
    setState(() => _mensaje = null);
    final error = await pedido();
    if (!mounted) return;
    setState(() {
      _mensaje = error;
      if (error == null && reinicia) _esperandoReinicio = true;
    });
    await _actualizar();
  }

  Future<bool> _confirmar(String titulo, String texto, String boton) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(titulo),
        content: Text(texto),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(boton)),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _buscar() => _accion(() => _api.otaCheck());

  Future<void> _buscarVersion() async {
    final controller = TextEditingController();
    final version = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Buscar una versión'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'por ejemplo v3',
            helperText: 'Para probar una versión de prueba (pre-release)',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
          TextButton(
              onPressed: () => Navigator.pop(context, controller.text.trim()),
              child: const Text('Buscar')),
        ],
      ),
    );
    if (version == null || version.isEmpty) return;
    await _accion(() => _api.otaCheck(version: version));
  }

  Future<void> _aplicar() async {
    final info = _info!;
    final ok = await _confirmar(
      'Actualizar a ${info.disponible}',
      '${info.disponibleRechazada ? 'Esta versión ya se probó antes y volvió atrás.\n\n' : ''}'
          'La incubadora baja ${info.cambios.length} archivo(s), se reinicia y prueba la versión '
          'nueva durante 10 a 25 minutos, sin dejar de controlar la temperatura. '
          'Si algo falla, vuelve sola a la versión actual.',
      'Actualizar',
    );
    if (ok) await _accion(_api.otaApply, reinicia: true);
  }

  Future<void> _volver() async {
    final info = _info!;
    final ok = await _confirmar(
      'Volver a la versión ${info.anterior}',
      'Se restaura la configuración que tenía la incubadora antes de actualizar: los cambios '
          'hechos después (temperaturas, etc.) se pierden. Las fechas y estadísticas de las '
          'bandejas se conservan.\n\nLa incubadora se reinicia.',
      'Volver atrás',
    );
    if (ok) await _accion(_api.otaRollback, reinicia: true);
  }

  // ------------------------------------------------------------ vista

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Firmware'),
        actions: incuAppBarActions(context),
      ),
      body: RefreshIndicator(
        onRefresh: _actualizar,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: _contenido(),
        ),
      ),
    );
  }

  List<Widget> _contenido() {
    if (_cargando) return [const Center(child: CircularProgressIndicator())];
    if (_sinOta) {
      return [
        _aviso(Icons.info_outline, Colors.blueGrey,
            'Esta incubadora tiene un firmware sin actualización remota. '
            'Hay que actualizarla una vez por cable.'),
      ];
    }
    final info = _info;
    if (info == null) {
      return [
        _aviso(Icons.wifi_off, Colors.red, 'No hay conexión con la incubadora.'),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: _actualizar, child: const Text('Reintentar')),
      ];
    }
    final ocupada = info.ocupada || _esperandoReinicio;
    final motivo = OtaInfo.motivoTexto(info.motivo);
    return [
      _fila('Versión instalada', info.instalada ?? 'sin dato'),
      _fila('Versión anterior', info.anterior ?? 'no hay'),
      if (info.enPrueba)
        _aviso(Icons.hourglass_top, Colors.orange,
            'Probando la versión nueva. Se confirma sola en 10 a 25 minutos si todo funciona; '
            'si no, vuelve a la anterior.'),
      if (!info.enPrueba && info.ultimo == 'ok' && !ocupada)
        _aviso(Icons.check_circle, Colors.green, 'La última actualización se confirmó.'),
      if (info.ultimo == 'rollback' && motivo != null && !ocupada)
        _aviso(Icons.undo, Colors.orange,
            'Se volvió a la versión anterior${info.rechazada != null ? ' (se descartó ${info.rechazada})' : ''}.\n$motivo'),
      const Divider(height: 32),
      if (ocupada) ...[
        Text(info.ocupada && info.estado != 'restarting'
            ? info.estadoTexto
            : 'Reiniciando… la incubadora vuelve en unos segundos.'),
        const SizedBox(height: 8),
        LinearProgressIndicator(value: info.ocupada ? info.fraccion : null),
        if (info.progresoArchivo != null && info.ocupada)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('${info.progresoArchivo} (${info.progresoHechos}/${info.progresoTotal})',
                style: Theme.of(context).textTheme.bodySmall),
          ),
      ] else if (info.estado == 'error')
        _aviso(Icons.error_outline, Colors.red, 'Error: ${info.error ?? 'desconocido'}')
      else if (info.estado == 'up_to_date')
        _aviso(Icons.check, Colors.green, 'Está actualizada.')
      else if (info.hayDisponible) ...[
        Text('Versión nueva: ${info.disponible}', style: Theme.of(context).textTheme.titleMedium),
        Text(info.cambios.isEmpty
            ? 'Mismos archivos, otra versión.'
            : 'Cambian ${info.cambios.length} archivo(s): ${info.cambios.join(', ')}'),
        if (info.disponibleRechazada)
          _aviso(Icons.warning_amber, Colors.orange, 'Esta versión ya se probó y volvió atrás.'),
      ],
      if (_mensaje != null) _aviso(Icons.error_outline, Colors.red, _mensaje!),
      const SizedBox(height: 16),
      ElevatedButton.icon(
        onPressed: ocupada || info.enPrueba ? null : _buscar,
        icon: const Icon(Icons.search),
        label: const Text('Buscar actualización'),
      ),
      if (info.hayDisponible && !ocupada)
        ElevatedButton.icon(
          onPressed: info.enPrueba ? null : _aplicar,
          icon: const Icon(Icons.system_update),
          label: Text('Actualizar a ${info.disponible}'),
        ),
      OutlinedButton.icon(
        onPressed: info.puedeVolver && !ocupada ? _volver : null,
        icon: const Icon(Icons.undo),
        label: Text(info.enPrueba ? 'Cancelar la prueba y volver' : 'Volver a la versión anterior'),
      ),
      TextButton(
        onPressed: ocupada || info.enPrueba ? null : _buscarVersion,
        child: const Text('Buscar una versión específica…'),
      ),
    ];
  }

  Widget _fila(String titulo, String valor) => ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(titulo),
        trailing: Text(valor, style: Theme.of(context).textTheme.titleMedium),
      );

  Widget _aviso(IconData icono, Color color, String texto) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icono, color: color),
            const SizedBox(width: 8),
            Expanded(child: Text(texto)),
          ],
        ),
      );
}
