import 'dart:async';
import 'dart:io' show HttpException;

import 'package:flutter/material.dart';
import 'package:incubapp_lite/models/ota_model.dart';
import 'package:incubapp_lite/services/api_services.dart';
import 'package:incubapp_lite/services/firmware_local.dart';
import 'package:incubapp_lite/utils/constants.dart';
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

  // versión guardada en el teléfono, que la app sirve a la placa (services/firmware_local.dart)
  final _local = FirmwareLocal();
  ReleaseLocal? _guardado;
  String? _descarga; // progreso de la descarga desde GitHub
  ServidorFirmware? _servidor;
  StreamSubscription<String>? _pedidos;
  String? _ultimoPedido;

  @override
  void initState() {
    super.initState();
    _actualizar();
    _local.guardado().then((r) {
      if (mounted) setState(() => _guardado = r);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pedidos?.cancel();
    _servidor?.detener();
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
      } else if (!_esperandoReinicio && !(_info?.ocupada ?? false)) {
        // el teléfono dejó el WiFi de la incubadora: no mostrar datos viejos. Mientras reinicia
        // o trabaja es normal que no responda un momento.
        _info = null;
      }
    });
    _programarConsulta();
  }

  /// Consulta seguido mientras la placa trabaja, reinicia o prueba una versión.
  void _programarConsulta() {
    _timer?.cancel();
    final info = _info;
    if (info == null && !_sinOta) {
      // sin conexión: reintenta sola, para cuando el teléfono pase al WiFi de la incubadora
      _timer = Timer(const Duration(seconds: 5), _actualizar);
      return;
    }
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

  Future<bool> _confirmar(String titulo, String texto, String boton, {Widget? extra}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(titulo),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [Text(texto), if (extra != null) extra],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(boton)),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _buscar() => _accion(() => _api.otaCheck());

  Future<String?> _pedirVersion(String titulo, String boton) async {
    final controller = TextEditingController();
    final version = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(titulo),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'por ejemplo 3.0',
            helperText: 'Para probar una versión de prueba (pre-release)',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
          TextButton(
              onPressed: () => Navigator.pop(context, controller.text.trim()), child: Text(boton)),
        ],
      ),
    );
    if (version == null || version.isEmpty || !mounted) return null;
    if (!Manifiesto.versionValida(version)) {
      setState(() => _mensaje = 'Versión inválida: $version');
      return null;
    }
    return version;
  }

  Future<void> _buscarVersion() async {
    final version = await _pedirVersion('Buscar una versión', 'Buscar');
    if (version == null) return;
    await _accion(() => _api.otaCheck(version: version));
  }

  // ------------------------------------------------------------ versión en el teléfono

  /// Baja un release de GitHub al teléfono. Necesita internet (datos o un WiFi con internet).
  Future<void> _descargar({bool otra = false}) async {
    String? version;
    if (otra) {
      version = await _pedirVersion('Descargar una versión', 'Descargar');
      if (version == null) return;
    }
    setState(() {
      _mensaje = null;
      _descarga = 'Descargando…';
    });
    try {
      final r = await _local.descargar(
        version: version,
        progreso: (hechos, total) {
          if (mounted) setState(() => _descarga = 'Descargando… $hechos/$total');
        },
      );
      await _detenerServidor(); // servía la versión anterior
      if (!mounted) return;
      setState(() => _guardado = r);
    } on HttpException catch (e) {
      if (mounted) {
        setState(() => _mensaje = e.message.contains('404')
            ? 'No se encontró la versión ${version ?? 'publicada'} en GitHub.'
            : 'Error al descargar: ${e.message}');
      }
    } on FormatException catch (e) {
      if (mounted) setState(() => _mensaje = 'La versión descargada no es válida: ${e.message}');
    } catch (e) {
      if (mounted) {
        setState(() => _mensaje = 'No se pudo descargar. ¿Tiene internet el teléfono? '
            'Si está conectado al WiFi de la incubadora, descargá antes con datos o con otro WiFi.');
      }
    } finally {
      if (mounted) setState(() => _descarga = null);
    }
  }

  /// Sirve la versión guardada y le pide a la incubadora que la busque en el teléfono.
  Future<void> _instalarDesdeTelefono() async {
    final release = _guardado!;
    setState(() => _mensaje = null);
    final ip = await ipEnLaRedDe(Uri.parse(ApiConstants.baseUrl).host);
    if (!mounted) return;
    if (ip == null) {
      setState(() => _mensaje = 'Conectá el teléfono al WiFi de la incubadora.');
      return;
    }
    if (_servidor?.release != release) {
      await _detenerServidor();
      final servidor = ServidorFirmware(release);
      try {
        await servidor.iniciar();
      } catch (e) {
        if (!mounted) return;
        setState(() => _mensaje = 'No se pudo abrir el servidor en el teléfono: $e');
        return;
      }
      _servidor = servidor;
      _pedidos = servidor.pedidos.stream.listen((archivo) {
        if (mounted) setState(() => _ultimoPedido = archivo);
      });
    }
    await _accion(
        () => _api.otaCheck(version: release.version, url: 'http://$ip:${_servidor!.puerto}'));
  }

  Future<void> _detenerServidor() async {
    await _pedidos?.cancel();
    _pedidos = null;
    await _servidor?.detener();
    _servidor = null;
    _ultimoPedido = null;
  }

  Future<void> _aplicar() async {
    final info = _info!;
    var sinHardware = false;
    final ok = await _confirmar(
      'Actualizar a ${info.disponible}',
      '${info.disponibleRechazada ? 'Esta versión ya se probó antes y volvió atrás.\n\n' : ''}'
          'La incubadora baja ${info.cambios.length} archivo(s), se reinicia y prueba la versión '
          'nueva durante 10 a 25 minutos, sin dejar de controlar la temperatura. '
          'Si algo falla, vuelve sola a la versión actual.'
          '${_servidor != null ? '\n\nNo cierres esta pantalla hasta que la incubadora se reinicie: '
              'baja los archivos del teléfono.' : ''}',
      'Actualizar',
      extra: StatefulBuilder(
        builder: (context, setDialogo) => CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: sinHardware,
          onChanged: (v) => setDialogo(() => sinHardware = v ?? false),
          title: const Text('Confirmar aunque fallen los sensores'),
          subtitle: const Text('Para una placa sin sensores o con uno roto. No detecta si la '
              'versión nueva controla mal la temperatura o la rotación.'),
        ),
      ),
    );
    if (ok) await _accion(() => _api.otaApply(sinHardware: sinHardware), reinicia: true);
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
        actions: incuAppBarActions(context, firmware: false),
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
    if (_cargando) {
      return [
        const Text('Buscando la incubadora…'),
        const SizedBox(height: 8),
        const LinearProgressIndicator(),
        const Divider(height: 32),
        ..._telefono(true),
      ];
    }
    // Sin incubadora (por ejemplo, el teléfono está en un WiFi con internet) igual se puede
    // descargar una versión al teléfono, para instalarla después.
    if (_sinOta) {
      return [
        _aviso(
            Icons.info_outline,
            Colors.blueGrey,
            'Esta incubadora tiene un firmware sin actualización remota. '
            'Hay que actualizarla una vez por cable.'),
        const Divider(height: 32),
        ..._telefono(true),
      ];
    }
    final info = _info;
    if (info == null) {
      return [
        _aviso(Icons.wifi_off, Colors.red,
            'No hay conexión con la incubadora. Para instalar, conectá el teléfono a su WiFi.'),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: _actualizar, child: const Text('Reintentar')),
        if (_mensaje != null) _aviso(Icons.error_outline, Colors.red, _mensaje!),
        const Divider(height: 32),
        ..._telefono(true),
      ];
    }
    final ocupada = info.ocupada || _esperandoReinicio;
    final motivo = OtaInfo.motivoTexto(info.motivo);
    return [
      _fila('Versión instalada', info.instalada ?? 'sin dato'),
      _fila('Versión anterior', info.anterior ?? 'no hay'),
      if (info.enPrueba)
        _aviso(
            Icons.hourglass_top,
            Colors.orange,
            'Probando la versión nueva. Se confirma sola en 10 a 25 minutos si todo funciona; '
            'si no, vuelve a la anterior.'
            '${info.sinHardware ? '\nNo se tienen en cuenta las fallas de sensores, temperatura ni rotación.' : ''}'),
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
      ..._telefono(ocupada || info.enPrueba),
      const Divider(height: 32),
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
      const Divider(height: 32),
      Text('La incubadora busca en internet', style: Theme.of(context).textTheme.titleSmall),
      const Text('Solo si la incubadora tiene internet y le alcanza la memoria para HTTPS.'),
      OutlinedButton.icon(
        onPressed: ocupada || info.enPrueba ? null : _buscar,
        icon: const Icon(Icons.search),
        label: const Text('Buscar actualización'),
      ),
      TextButton(
        onPressed: ocupada || info.enPrueba ? null : _buscarVersion,
        child: const Text('Buscar una versión específica…'),
      ),
    ];
  }

  /// Versión guardada en el teléfono: descargarla de GitHub e instalarla en la incubadora.
  List<Widget> _telefono(bool bloqueado) {
    final g = _guardado;
    final descargando = _descarga != null;
    return [
      Text('Versión en el teléfono', style: Theme.of(context).textTheme.titleSmall),
      Text(g == null
          ? 'No hay ninguna guardada. Descargala con internet y después instalala conectado '
              'a la incubadora.'
          : '${g.version}: ${g.manifiesto.archivos.length} archivos, '
              '${(g.manifiesto.tamanoTotal / 1024).round()} KB.'),
      if (descargando) ...[
        const SizedBox(height: 8),
        Text(_descarga!),
        const LinearProgressIndicator(),
      ],
      if (_servidor != null)
        _aviso(
            Icons.wifi_tethering,
            Colors.blue,
            'El teléfono le ofrece la versión ${_servidor!.release.version} a la incubadora.'
            '${_ultimoPedido != null ? ' Último archivo pedido: $_ultimoPedido.' : ''}'),
      const SizedBox(height: 8),
      if (g != null)
        ElevatedButton.icon(
          onPressed: bloqueado || descargando ? null : _instalarDesdeTelefono,
          icon: const Icon(Icons.system_update),
          label: Text('Instalar ${g.version} desde el teléfono'),
        ),
      OutlinedButton.icon(
        onPressed: descargando ? null : () => _descargar(),
        icon: const Icon(Icons.download),
        label: const Text('Descargar la última versión'),
      ),
      TextButton(
        onPressed: descargando ? null : () => _descargar(otra: true),
        child: const Text('Descargar una versión específica…'),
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
