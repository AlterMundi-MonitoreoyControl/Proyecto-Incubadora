import 'dart:async';
import 'dart:io' show HttpException, Platform;

import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/material.dart';
import 'package:incubapp_lite/models/ota_model.dart';
import 'package:incubapp_lite/services/api_services.dart';
import 'package:incubapp_lite/services/firmware_local.dart';
import 'package:incubapp_lite/utils/constants.dart';
import 'package:incubapp_lite/views/widgets/incu_app_bar.dart';

/// Actualización del firmware desde el teléfono, en cuatro pasos:
/// 1. bajar un release de GitHub al teléfono (con internet),
/// 2. conectar el teléfono al WiFi de la incubadora,
/// 3. instalar: la placa reinicia en modo actualización, baja los archivos del teléfono y
///    reinicia con la versión nueva,
/// 4. prueba: a los 10 minutos la versión nueva se confirma o vuelve a la anterior.
///
/// Cada reinicio apaga el WiFi de la placa y el teléfono se pasa a otra red: la pantalla pide
/// volver a conectarlo y sigue sola cuando la placa responde. En modo actualización la app repite
/// POST /ota/check con la IP que tenga el teléfono entonces, y después pide el apply.
/// Ver src/embedded/doc/actualizacion-remota.md.
class FirmwareScreen extends StatefulWidget {
  const FirmwareScreen({super.key});

  @override
  State<FirmwareScreen> createState() => _FirmwareScreenState();
}

/// En qué parte de la instalación está la app (la placa no lo sabe: se reinicia en el medio).
enum _Flujo {
  ninguno,
  enviado, // pidió el check: esperando el modo actualización y que encuentre la versión
  instalando, // pidió el apply: esperando que baje, verifique y reinicie en prueba
  probando, // la versión nueva está en prueba: esperando que se confirme o vuelva atrás
}

class _FirmwareScreenState extends State<FirmwareScreen> with WidgetsBindingObserver {
  final _api = ApiService();
  final _local = FirmwareLocal();

  // incubadora
  OtaInfo? _info; // última respuesta de GET /ota (vieja si ahora no responde)
  bool _conectada = false;
  bool _cargando = true;
  bool _sinOta = false;
  DateTime? _sinRespuestaDesde;
  String? _ipTelefono; // IP del teléfono en la red de la incubadora, null si no está ahí
  Timer? _timer;
  bool _consultando = false;

  // versión guardada en el teléfono, que la app sirve a la placa (services/firmware_local.dart)
  ReleaseLocal? _guardado;
  String? _descarga; // progreso de la descarga desde GitHub
  bool _otraVersion = false; // bajar una versión puntual (pre-release) en vez de la última
  bool _cambiarVersion = false; // abrir el paso 1 aunque ya haya una versión guardada
  final _versionCtrl = TextEditingController();
  ServidorFirmware? _servidor;
  StreamSubscription<String>? _pedidos;
  String? _ultimoPedido;

  // instalación en curso
  _Flujo _flujo = _Flujo.ninguno;
  String? _objetivo; // versión que se está instalando
  bool _sinHardware = false;
  bool _enviando = false;
  String? _mensaje; // error
  String? _nota; // aviso
  String? _exito; // resultado: quedó instalada
  String? _fallo; // resultado: volvió a la anterior

  String get _host => Uri.parse(ApiConstants.baseUrl).host;
  bool get _enCurso => _flujo != _Flujo.ninguno;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _local.guardado().then((r) {
      if (mounted) setState(() => _guardado = r);
    });
    _actualizar();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // al volver de la configuración de WiFi, consultar enseguida
    if (state == AppLifecycleState.resumed) _actualizar();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _pedidos?.cancel();
    _servidor?.detener();
    _versionCtrl.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------ consulta y avance

  Future<void> _actualizar() async {
    if (_consultando) return;
    _consultando = true;
    _timer?.cancel();
    OtaInfo? info;
    var sinOta = false;
    try {
      info = await _api.getOta();
    } on OtaNoDisponible {
      sinOta = true;
    }
    String? ip;
    try {
      ip = await ipEnLaRedDe(_host);
    } catch (_) {}
    _consultando = false;
    if (!mounted) return;
    Future<bool> Function()? pedido;
    setState(() {
      _cargando = false;
      _sinOta = sinOta;
      _ipTelefono = ip;
      _conectada = info != null || sinOta;
      if (info != null) {
        _info = info;
        _sinRespuestaDesde = null;
        pedido = _avanzar(info);
      } else if (!sinOta) {
        _sinRespuestaDesde ??= DateTime.now();
      }
    });
    if (pedido != null) await pedido!();
    _programarConsulta();
  }

  /// Sigue la instalación según lo que responde la placa. Devuelve el pedido a hacerle, si toca.
  Future<bool> Function()? _avanzar(OtaInfo info) {
    switch (_flujo) {
      case _Flujo.ninguno:
        // la pantalla se abrió durante una prueba: mostrar cómo termina
        if (info.enPrueba) {
          _flujo = _Flujo.probando;
          _objetivo = info.instalada;
        }
        return null;
      case _Flujo.enviado:
        if (info.enActualizacion) {
          if (_enviando) return null;
          // recién reiniciada: espera que el teléfono le repita el check (con su IP de ahora)
          if (info.estado == 'idle') return _enviarCheck;
          if (info.hayDisponible && info.disponible == _objetivo) return _instalar;
          if (info.estado == 'up_to_date') {
            _flujo = _Flujo.ninguno;
            _nota = 'La incubadora ya tiene la versión $_objetivo. '
                'Vuelve sola al modo normal en un minuto.';
          }
          return null; // checking, o error: se muestra con "Reintentar"
        }
        if (info.estado == 'restarting') return null; // todavía no reinició
        // volvió a modo incubadora sin instalar
        _flujo = _Flujo.ninguno;
        if (info.estado == 'error') {
          _mensaje = 'No se instaló $_objetivo: ${info.error}';
        } else if (info.instalada == _objetivo) {
          _nota = 'La incubadora ya tiene la versión $_objetivo.';
        } else {
          _mensaje = 'La incubadora volvió al modo normal sin instalar $_objetivo.';
        }
        return null;
      case _Flujo.instalando:
        if (info.enActualizacion) return null; // bajando, verificando, reiniciando o error
        if (info.estado == 'error') {
          _flujo = _Flujo.ninguno;
          _mensaje = 'La instalación falló: ${info.error}. '
              'La incubadora sigue con la versión que tenía.';
          return null;
        }
        _flujo = _Flujo.probando;
        _verPrueba(info);
        return null;
      case _Flujo.probando:
        _verPrueba(info);
        return null;
    }
  }

  /// Termina el flujo cuando la prueba se confirma o vuelve atrás.
  void _verPrueba(OtaInfo info) {
    if (info.enPrueba) return;
    _flujo = _Flujo.ninguno;
    _detenerServidor();
    if (info.ultimo == 'ok' && info.instalada == _objetivo) {
      _exito = 'Quedó instalada la versión $_objetivo.';
    } else {
      final motivo = OtaInfo.motivoTexto(info.motivo);
      _fallo = 'No se confirmó $_objetivo: volvió a la versión ${info.instalada ?? 'anterior'}.'
          '${motivo != null ? '\n$motivo' : ''}';
    }
  }

  /// Seguido mientras se instala o se espera que la placa vuelva; más espaciado en la prueba.
  void _programarConsulta() {
    _timer?.cancel();
    if (!mounted || _sinOta) return;
    final info = _info;
    final int segundos;
    if (!_conectada) {
      segundos = _enCurso ? 3 : 5;
    } else if (_enCurso && _flujo != _Flujo.probando) {
      segundos = 3;
    } else if (info != null && (info.ocupada || info.enActualizacion)) {
      segundos = 3;
    } else {
      segundos = 15;
    }
    _timer = Timer(Duration(seconds: segundos), _actualizar);
  }

  // ------------------------------------------------------------ pedidos a la placa

  /// Pide a la incubadora que busque [_objetivo] en el teléfono. En modo incubadora guarda el
  /// pedido y reinicia en modo actualización; en modo actualización compara los archivos.
  Future<bool> _enviarCheck() async {
    final release = _guardado;
    if (release == null || _enviando) return false;
    setState(() {
      _enviando = true;
      _mensaje = null;
    });
    String? error;
    final ip = await ipEnLaRedDe(_host);
    if (ip == null) {
      error = 'El teléfono no está en el WiFi de la incubadora.';
    } else {
      error = await _servir(release);
      error ??= await _api.otaCheck(
          version: release.version, url: 'http://$ip:${_servidor!.puerto}');
    }
    if (!mounted) return false;
    setState(() {
      _enviando = false;
      _mensaje = error;
    });
    return error == null;
  }

  Future<bool> _instalar() async {
    if (_enviando) return false;
    setState(() {
      _enviando = true;
      _mensaje = null;
    });
    final error = await _api.otaApply(sinHardware: _sinHardware);
    if (!mounted) return false;
    setState(() {
      _enviando = false;
      if (error == null) {
        _flujo = _Flujo.instalando;
      } else {
        _mensaje = error;
      }
    });
    return error == null;
  }

  /// Sirve la versión guardada por HTTP, para que la placa la baje del teléfono.
  Future<String?> _servir(ReleaseLocal release) async {
    if (_servidor?.release == release) return null;
    await _detenerServidor();
    final servidor = ServidorFirmware(release);
    try {
      await servidor.iniciar();
    } catch (e) {
      return 'No se pudo abrir el servidor en el teléfono: $e';
    }
    _servidor = servidor;
    _pedidos = servidor.pedidos.stream.listen((archivo) {
      if (mounted) setState(() => _ultimoPedido = archivo);
    });
    return null;
  }

  Future<void> _detenerServidor() async {
    await _pedidos?.cancel();
    _pedidos = null;
    await _servidor?.detener();
    _servidor = null;
    _ultimoPedido = null;
  }

  /// Botón "Instalar": confirma y arranca el flujo. Después la app sigue sola.
  Future<void> _empezar() async {
    final release = _guardado;
    if (release == null) return;
    final rechazada = _info?.rechazada == release.version;
    var sinHardware = false;
    final ok = await _confirmar(
      'Instalar ${release.version}',
      'La incubadora se reinicia dos veces:\n\n'
          '1. En modo actualización: deja de calentar y de girar mientras baja los archivos del '
          'teléfono (unos minutos).\n\n'
          '2. Con la versión nueva, que se prueba 10 minutos controlando la temperatura. '
          'Si algo falla, vuelve sola a la versión actual.\n\n'
          'En cada reinicio el teléfono puede pasarse a otra red: esta pantalla te avisa para que '
          'lo vuelvas a conectar al WiFi de la incubadora. No cierres la app hasta que termine.'
          '${rechazada ? '\n\nEsta versión ya se probó antes y volvió atrás.' : ''}',
      'Instalar',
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
    if (!ok || !mounted) return;
    setState(() {
      _flujo = _Flujo.enviado;
      _objetivo = release.version;
      _sinHardware = sinHardware;
      _nota = _exito = _fallo = null;
    });
    if (!await _enviarCheck() && mounted) setState(() => _flujo = _Flujo.ninguno);
    await _actualizar();
  }

  /// Después de un error en modo actualización: otro check, sin reiniciar.
  Future<void> _reintentar() async {
    if (_objetivo == null) return _empezar();
    setState(() => _flujo = _Flujo.enviado);
    await _enviarCheck();
    await _actualizar();
  }

  Future<void> _volver() async {
    final info = _info!;
    final ok = await _confirmar(
      'Volver a la versión ${info.anterior}',
      'Se restaura la configuración que tenía la incubadora antes de actualizar: los cambios '
          'hechos después (temperaturas, etc.) se pierden. Las fechas y estadísticas de las '
          'bandejas se conservan.\n\nLa incubadora se reinicia: si el teléfono se pasa a otra red, '
          'volvé a conectarlo a su WiFi.',
      'Volver atrás',
    );
    if (!ok || !mounted) return;
    setState(() => _mensaje = null);
    final error = await _api.otaRollback();
    if (!mounted) return;
    setState(() {
      _mensaje = error;
      if (error == null && _flujo != _Flujo.probando) {
        _nota = 'La incubadora vuelve a la versión ${info.anterior} y se reinicia.';
      }
    });
    await _actualizar();
  }

  Future<void> _abrirWifi() async {
    if (!Platform.isAndroid) return;
    try {
      await const AndroidIntent(action: 'android.settings.WIFI_SETTINGS').launch();
    } catch (e) {
      if (mounted) setState(() => _mensaje = 'No se pudo abrir la configuración de WiFi: $e');
    }
  }

  // ------------------------------------------------------------ versión en el teléfono

  /// Baja un release de GitHub al teléfono: el último, o la versión escrita en el paso 1 (las
  /// pre-releases no cuentan como "la última"). Necesita internet (datos o un WiFi con internet).
  Future<void> _descargar() async {
    String? version;
    if (_otraVersion) {
      version = _versionCtrl.text.trim();
      if (!Manifiesto.versionValida(version)) {
        setState(() => _mensaje = version!.isEmpty
            ? 'Escribí la versión que querés bajar.'
            : 'Versión inválida: $version');
        return;
      }
    }
    setState(() {
      _mensaje = _nota = _exito = _fallo = null;
      _descarga = 'Descargando…';
    });
    try {
      final r = await _local.descargar(
        version: version,
        progreso: (hechos, total) {
          if (mounted) setState(() => _descarga = 'Descargando… $hechos/$total archivos');
        },
      );
      await _detenerServidor(); // servía la versión anterior
      if (!mounted) return;
      setState(() {
        _guardado = r;
        _cambiarVersion = false;
      });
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
            'El WiFi de la incubadora no tiene: descargá con datos o con otro WiFi.');
      }
    } finally {
      if (mounted) setState(() => _descarga = null);
    }
  }

  // ------------------------------------------------------------ vista

  /// Paso que se está haciendo: 1 a 4, o 5 si la instalación terminó (bien o mal).
  int get _pasoActivo {
    final info = _conectada ? _info : null;
    if (_exito != null || _fallo != null) return 5;
    if (_flujo == _Flujo.probando || (info?.enPrueba ?? false)) return 4;
    // pidió el apply y la vio reiniciar: lo que sigue es la prueba
    if (_flujo == _Flujo.instalando && !_conectada && _info?.estado == 'restarting') return 4;
    if (_enCurso) return 3;
    if (info != null && (info.enActualizacion || info.estado == 'restarting')) return 3;
    if (_guardado == null) return 1;
    if (!_conectada) return 2;
    return 3;
  }

  @override
  Widget build(BuildContext context) {
    final activo = _pasoActivo;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Actualizar firmware'),
        actions: incuAppBarActions(context, firmware: false),
      ),
      body: RefreshIndicator(
        onRefresh: _actualizar,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _estadoActual(activo),
            if (_mensaje != null) _aviso(Icons.error_outline, Colors.red, _mensaje!),
            if (_nota != null) _aviso(Icons.info_outline, Colors.blue, _nota!),
            const SizedBox(height: 8),
            _paso(1, activo, 'Bajar la versión al teléfono',
                resumen: _resumenTelefono(),
                cuerpo: _cuerpoDescargar(),
                abierto: _cambiarVersion && !_enCurso,
                pie: [
                  if (_guardado != null && !_enCurso && _descarga == null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setState(() => _cambiarVersion = true),
                        icon: const Icon(Icons.swap_horiz),
                        label: const Text('Bajar otra versión'),
                      ),
                    ),
                ]),
            _paso(2, activo, 'Conectar el teléfono al WiFi de la incubadora',
                resumen: _conectada
                    ? 'Conectado.'
                    : 'Ese WiFi no tiene internet: conectalo después de bajar la versión.',
                cuerpo: _cuerpoConectar()),
            _paso(3, activo, 'Instalar en la incubadora',
                resumen: activo > 3
                    ? 'Archivos instalados.'
                    : 'La incubadora se reinicia y baja los archivos del teléfono.',
                cuerpo: _cuerpoInstalar()),
            _paso(4, activo, 'Prueba de la versión nueva',
                resumen: 'A los 10 minutos se confirma sola, o vuelve a la versión anterior.',
                cuerpo: _cuerpoPrueba(),
                fallo: _fallo != null),
            const SizedBox(height: 8),
            _masOpciones(),
          ],
        ),
      ),
    );
  }

  Widget _estadoActual(int activo) {
    final info = _info;
    final g = _guardado;
    final String conexion;
    if (_cargando) {
      conexion = 'buscando…';
    } else if (_conectada) {
      conexion = 'conectada';
    } else {
      conexion = info == null ? 'sin conexión' : 'sin conexión (datos de antes)';
    }
    final motivo = OtaInfo.motivoTexto(info?.motivo);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _fila('Incubadora', conexion),
            if (_cargando) const LinearProgressIndicator(),
            if (_sinOta)
              _aviso(Icons.info_outline, Colors.blueGrey,
                  'Tiene un firmware sin actualización remota: hay que actualizarla una vez por cable.'),
            if (info != null) ...[
              _fila('Versión instalada', info.instalada ?? 'sin dato'),
              _fila('Versión anterior', info.anterior ?? 'no hay'),
              _fila(
                  'Modo',
                  info.enActualizacion
                      ? 'actualización (no calienta)'
                      : info.enPrueba
                          ? 'probando versión nueva'
                          : 'normal'),
              if (_conectada && !_enCurso && activo < 4) ...[
                if (!info.enPrueba && info.ultimo == 'ok')
                  _aviso(Icons.check_circle, Colors.green, 'La última actualización se confirmó.'),
                if (info.ultimo == 'rollback' && motivo != null)
                  _aviso(Icons.undo, Colors.orange,
                      'La última actualización volvió atrás${info.rechazada != null ? ' (${info.rechazada})' : ''}.\n$motivo'),
              ],
            ],
            const Divider(height: 16),
            _fila('Versión en el teléfono', g?.version ?? 'ninguna'),
          ],
        ),
      ),
    );
  }

  String _resumenTelefono() {
    final g = _guardado;
    if (_descarga != null) return _descarga!;
    if (g == null) return 'Necesita internet: datos móviles o un WiFi con internet.';
    return '${g.version} guardada: ${g.manifiesto.archivos.length} archivos, '
        '${(g.manifiesto.tamanoTotal / 1024).round()} KB.';
  }

  List<Widget> _cuerpoDescargar() {
    final descargando = _descarga != null;
    final g = _guardado;
    return [
      if (g != null) Text('En el teléfono: ${g.version}. Si bajás otra, la reemplaza.'),
      const Text('Con internet: datos móviles o un WiFi que no sea el de la incubadora. '
          'Queda guardada en el teléfono para instalarla después.'),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: _otraVersion,
        onChanged: descargando ? null : (v) => setState(() => _otraVersion = v ?? false),
        title: const Text('No quiero la última versión'),
        subtitle: const Text('Para bajar una versión de prueba (pre-release) u otra anterior.'),
      ),
      if (_otraVersion)
        TextField(
          controller: _versionCtrl,
          enabled: !descargando,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: 'Versión',
            hintText: 'por ejemplo 3.0',
            helperText: 'El nombre (tag) del release en GitHub',
          ),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _descargar(),
        ),
      if (descargando) ...[
        const SizedBox(height: 8),
        Text(_descarga!),
        const LinearProgressIndicator(),
      ],
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        children: [
          ElevatedButton.icon(
            onPressed: descargando || (_otraVersion && _versionCtrl.text.trim().isEmpty)
                ? null
                : _descargar,
            icon: const Icon(Icons.download),
            label: Text(_otraVersion && _versionCtrl.text.trim().isNotEmpty
                ? 'Descargar ${_versionCtrl.text.trim()}'
                : 'Descargar la última versión'),
          ),
          if (_cambiarVersion && g != null)
            TextButton(
              onPressed: descargando ? null : () => setState(() => _cambiarVersion = false),
              child: const Text('Cancelar'),
            ),
        ],
      ),
    ];
  }

  List<Widget> _cuerpoConectar() => [
        const Text('Abrí la configuración de WiFi y elegí la red de la incubadora. Si Android '
            'avisa que esa red no tiene internet, elegí mantenerte conectado.'),
        const SizedBox(height: 4),
        _lineaRed(),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            ElevatedButton.icon(
              onPressed: _abrirWifi,
              icon: const Icon(Icons.wifi),
              label: const Text('Abrir configuración de WiFi'),
            ),
            TextButton(onPressed: _actualizar, child: const Text('Reintentar')),
          ],
        ),
      ];

  List<Widget> _cuerpoInstalar() {
    final g = _guardado;
    final info = _conectada ? _info : null;
    if (_sinOta) {
      return [
        const Text('Esta incubadora no tiene actualización remota: hay que actualizarla una vez '
            'por cable.')
      ];
    }
    if (_enCurso && !_conectada) {
      return [
        _reconectar(_flujo == _Flujo.enviado
            ? 'La incubadora se reinició en modo actualización: espera los archivos del teléfono.'
            : 'Se cortó la conexión con la incubadora mientras instalaba.'),
        if (_flujo == _Flujo.enviado)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Tenés 10 minutos. Si no, vuelve sola al modo normal sin instalar.'),
          ),
      ];
    }
    if (info != null && info.enActualizacion) return _enModoActualizacion(info);
    if (info != null && info.estado == 'restarting') {
      return [_progreso('La incubadora se reinicia en modo actualización…')];
    }
    if (_enviando) return [_progreso('Enviando el pedido a la incubadora…')];
    if (g == null) return [const Text('Primero bajá una versión al teléfono (paso 1).')];
    if (info != null && info.instalada == g.version) {
      return [_aviso(Icons.check, Colors.green, 'La incubadora ya tiene la versión ${g.version}.')];
    }
    final anterior = info?.estado == 'error' ? info?.error : null;
    return [
      if (anterior != null)
        _aviso(Icons.warning_amber, Colors.orange, 'El intento anterior no terminó: $anterior'),
      Text('${info?.instalada != null ? 'De ${info!.instalada} a ${g.version}. ' : ''}'
          'La incubadora deja de calentar unos minutos mientras baja los archivos, y se reinicia '
          'dos veces: cada vez vas a tener que volver a conectar el teléfono a su WiFi.'),
      const SizedBox(height: 8),
      ElevatedButton.icon(
        onPressed: info == null ? null : _empezar,
        icon: const Icon(Icons.system_update),
        label: Text('Instalar ${g.version}'),
      ),
    ];
  }

  List<Widget> _enModoActualizacion(OtaInfo info) {
    final g = _guardado;
    switch (info.estado) {
      case 'idle':
        if (_enCurso) {
          return [
            _progreso('Conectado. Pidiéndole a la incubadora que busque la versión en el teléfono…')
          ];
        }
        // la pantalla se abrió con la placa ya en modo actualización
        return [
          _aviso(Icons.info_outline, Colors.blue,
              'La incubadora está en modo actualización: no calienta y espera los archivos del '
              'teléfono. Si nadie sigue, vuelve sola al modo normal en 10 minutos.'),
          if (g != null)
            ElevatedButton.icon(
              onPressed: _enviando ? null : _empezar,
              icon: const Icon(Icons.system_update),
              label: Text('Instalar ${g.version}'),
            )
          else
            const Text('El teléfono no tiene ninguna versión guardada.'),
        ];
      case 'checking':
        return [_progreso('La incubadora compara sus archivos con la versión del teléfono…')];
      case 'available':
        if (_enCurso) {
          return [
            _progreso('Encontró ${info.disponible}: cambian ${info.cambios.length} archivo(s). '
                'Empieza la instalación…')
          ];
        }
        return [
          Text('La incubadora encontró ${info.disponible}: '
              'cambian ${info.cambios.length} archivo(s).'),
          const SizedBox(height: 8),
          if (g != null && g.version == info.disponible)
            ElevatedButton.icon(
              onPressed: _enviando ? null : _empezar,
              icon: const Icon(Icons.system_update),
              label: Text('Instalar ${g.version}'),
            ),
        ];
      case 'downloading':
      case 'verifying':
        return [
          Text(info.estado == 'downloading'
              ? 'Bajando los archivos del teléfono…'
              : 'Verificando los archivos…'),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: info.fraccion),
          if (info.progresoArchivo != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('${info.progresoArchivo} (${info.progresoHechos}/${info.progresoTotal})',
                  style: Theme.of(context).textTheme.bodySmall),
            ),
          _aviso(Icons.warning_amber, Colors.orange,
              'No cierres la app ni cambies de red: la incubadora baja los archivos del teléfono.'),
        ];
      case 'restarting':
        return [_progreso('Archivos verificados. La incubadora se reinicia con la versión nueva…')];
      case 'up_to_date':
        return [
          _aviso(Icons.check, Colors.green,
              'La incubadora ya tiene esta versión. Vuelve sola al modo normal en un minuto.')
        ];
      case 'error':
        return [
          _aviso(Icons.error_outline, Colors.red, 'Error: ${info.error ?? 'desconocido'}'),
          const Text('Si no reintentás, en un minuto vuelve sola al modo normal con la versión '
              'que tenía.'),
          const SizedBox(height: 8),
          if (g != null)
            ElevatedButton.icon(
              onPressed: _enviando ? null : _reintentar,
              icon: const Icon(Icons.refresh),
              label: const Text('Reintentar'),
            ),
        ];
    }
    return [Text(info.estadoTexto)];
  }

  List<Widget> _cuerpoPrueba() {
    if (_exito != null || _fallo != null) {
      return [
        _exito != null
            ? _aviso(Icons.check_circle, Colors.green, _exito!)
            : _aviso(Icons.undo, Colors.orange, _fallo!),
        TextButton(
          onPressed: () => setState(() => _exito = _fallo = null),
          child: const Text('Listo'),
        ),
      ];
    }
    final info = _conectada ? _info : null;
    if (info == null || !info.enPrueba) {
      return [
        _reconectar(_info?.enPrueba ?? false
            ? 'La incubadora se reinició: puede que haya vuelto a la versión anterior.'
            : 'La incubadora se reinició con la versión nueva para probarla.'),
      ];
    }
    return [
      _aviso(
          Icons.hourglass_top,
          Colors.orange,
          'Probando la versión ${info.instalada}. A los 10 minutos se confirma sola si funciona; '
          'si algo falla, vuelve sola a la anterior.'
          '${info.sinHardware ? '\nNo se tienen en cuenta las fallas de sensores, temperatura ni rotación.' : ''}'),
      const Text('No hace falta que el teléfono siga conectado. Para ver el resultado dejá esta '
          'pantalla abierta: si vuelve atrás se reinicia, y vas a tener que volver a conectarlo.'),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: info.puedeVolver ? _volver : null,
        icon: const Icon(Icons.undo),
        label: Text('Cancelar la prueba y volver a ${info.anterior ?? 'la anterior'}'),
      ),
    ];
  }

  Widget _masOpciones() {
    final info = _conectada ? _info : null;
    final ocupada = _enCurso || (info?.ocupada ?? false) || (info?.enActualizacion ?? false);
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: const Text('Más opciones'),
      children: [
        ListTile(
          leading: const Icon(Icons.undo),
          title: Text('Volver a la versión ${info?.anterior ?? 'anterior'}'),
          subtitle: const Text('La incubadora se reinicia'),
          enabled: info != null && info.puedeVolver && !ocupada,
          onTap: _volver,
        ),
      ],
    );
  }

  // ------------------------------------------------------------ piezas

  /// Un paso del asistente: número (o tilde si ya pasó), título, y el detalle si es el actual
  /// (o si [abierto]); si no, el resumen y el [pie]. Con [activo] 5 la instalación terminó: el
  /// paso 4 muestra el resultado.
  Widget _paso(int n, int activo, String titulo,
      {required String resumen,
      List<Widget> cuerpo = const [],
      List<Widget> pie = const [],
      bool abierto = false,
      bool fallo = false}) {
    final hecho = n < activo;
    final esActivo = n == activo || (n == 4 && activo == 5) || abierto;
    final tema = Theme.of(context);
    final color = fallo
        ? Colors.orange
        : hecho
            ? Colors.green
            : esActivo
                ? tema.colorScheme.primary
                : Colors.grey;
    return Card(
      elevation: esActivo ? 3 : 0,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              radius: 14,
              backgroundColor: color,
              child: fallo
                  ? const Icon(Icons.undo, size: 16, color: Colors.white)
                  : hecho
                      ? const Icon(Icons.check, size: 16, color: Colors.white)
                      : Text('$n', style: const TextStyle(color: Colors.white)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(titulo,
                      style: tema.textTheme.titleMedium?.copyWith(
                        fontWeight: esActivo ? FontWeight.bold : FontWeight.normal,
                        color: hecho || esActivo ? null : Colors.grey,
                      )),
                  if (!esActivo) ...[Text(resumen, style: tema.textTheme.bodySmall), ...pie],
                  if (esActivo) ...[const SizedBox(height: 8), ...cuerpo],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Aviso para volver a conectar el teléfono al WiFi de la incubadora después de un reinicio.
  /// La pantalla sigue sola cuando la placa responde.
  Widget _reconectar(String motivo) {
    final desde = _sinRespuestaDesde;
    final segundos = desde == null ? 0 : DateTime.now().difference(desde).inSeconds;
    final tema = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.orange.shade50,
        border: Border.all(color: Colors.orange.shade300),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.wifi_find, color: Colors.orange.shade800),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Volvé a conectar el teléfono al WiFi de la incubadora',
                    style: tema.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text('$motivo Al reiniciarse apaga su WiFi unos segundos y el teléfono seguramente se '
              'pasó a otra red. Elegí de nuevo la red de la incubadora; si Android avisa que no '
              'tiene internet, elegí mantenerte conectado. Esta pantalla sigue sola cuando la '
              'encuentre.'),
          const SizedBox(height: 4),
          _lineaRed(),
          if (segundos >= 5)
            Text('Sin respuesta hace ${_duracion(segundos)}.', style: tema.textTheme.bodySmall),
          const SizedBox(height: 8),
          ElevatedButton.icon(
            onPressed: _abrirWifi,
            icon: const Icon(Icons.wifi),
            label: const Text('Abrir configuración de WiFi'),
          ),
          if (_ultimoPedido != null && _servidor != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('Último archivo que bajó del teléfono: $_ultimoPedido',
                  style: tema.textTheme.bodySmall),
            ),
        ],
      ),
    );
  }

  Widget _lineaRed() {
    final ip = _ipTelefono;
    if (ip == null) {
      return _aviso(Icons.wifi_off, Colors.grey, 'El teléfono no está en la red de la incubadora.');
    }
    return _aviso(
        Icons.wifi,
        Colors.green,
        'El teléfono está en la red de la incubadora ($ip)'
        '${_conectada ? '.' : '; esperando que la incubadora responda…'}');
  }

  static String _duracion(int segundos) =>
      segundos < 60 ? '$segundos s' : '${segundos ~/ 60} min ${segundos % 60} s';

  Widget _progreso(String texto) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(texto),
          const SizedBox(height: 8),
          const LinearProgressIndicator(),
        ],
      );

  Widget _fila(String titulo, String valor) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(child: Text(titulo)),
            Flexible(
              child: Text(valor,
                  textAlign: TextAlign.right, style: Theme.of(context).textTheme.titleSmall),
            ),
          ],
        ),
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
}
