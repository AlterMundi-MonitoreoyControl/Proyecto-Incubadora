import 'dart:convert';

/// Estado de la actualización remota de la incubadora (GET /ota, src/embedded/app/ota.lua).
class OtaInfo {
  /// idle, checking, available, up_to_date, downloading, verifying, restarting, error
  final String estado;
  final String? activo; // copia que corre: "A" o "B"
  final String? modo; // "normal" o "prueba"
  final bool sinHardware; // la prueba en curso no exige temperatura ni rotación
  final String? instalada;
  final String? anterior;
  final String? disponible;
  final List<String> cambios;
  final String? progresoArchivo;
  final int? progresoHechos;
  final int? progresoTotal;
  final String? error;
  final String? ultimo; // "ok", "rollback", "cable"
  final String? motivo;
  final String? rechazada;

  OtaInfo({
    required this.estado,
    this.activo,
    this.modo,
    this.sinHardware = false,
    this.instalada,
    this.anterior,
    this.disponible,
    this.cambios = const [],
    this.progresoArchivo,
    this.progresoHechos,
    this.progresoTotal,
    this.error,
    this.ultimo,
    this.motivo,
    this.rechazada,
  });

  static String? _version(dynamic v) =>
      v is Map ? v['version']?.toString() : null;

  /// Versión para mostrar. Lo subido por cable (subir_placa.py) no tiene versión de release,
  /// solo el commit: "por cable (1c7966d)".
  static String? _instalada(dynamic v) {
    final version = _version(v);
    if (version != 'cable') return version;
    final sha = (v as Map)['sha']?.toString();
    return sha == null || sha.isEmpty ? 'por cable' : 'por cable ($sha)';
  }

  factory OtaInfo.fromJson(Map<String, dynamic> json) {
    final progreso = json['progreso'];
    final cambios = json['cambios'];
    return OtaInfo(
      estado: json['estado']?.toString() ?? 'idle',
      activo: json['activo']?.toString(),
      modo: json['modo']?.toString(),
      sinHardware: json['sin_hardware'] == true,
      instalada: _instalada(json['instalada']),
      anterior: _instalada(json['anterior']),
      disponible: _version(json['disponible']),
      // la placa codifica una lista vacía como {}
      cambios: cambios is List ? cambios.map((e) => e.toString()).toList() : const [],
      progresoArchivo: progreso is Map ? progreso['archivo']?.toString() : null,
      progresoHechos: progreso is Map ? (progreso['hechos'] as num?)?.toInt() : null,
      progresoTotal: progreso is Map ? (progreso['total'] as num?)?.toInt() : null,
      error: json['error']?.toString(),
      ultimo: json['ultimo']?.toString(),
      motivo: json['motivo']?.toString(),
      rechazada: json['rechazada']?.toString(),
    );
  }

  static OtaInfo parse(String body) => OtaInfo.fromJson(json.decode(body));

  bool get enPrueba => modo == 'prueba';

  /// Modo actualización (src/embedded/app/modo_update.lua): no controla la temperatura y espera
  /// el check y el apply.
  bool get enActualizacion => modo == 'actualizacion';

  /// La placa está trabajando: hay que seguir consultando.
  bool get ocupada =>
      const ['checking', 'downloading', 'verifying', 'restarting'].contains(estado);

  bool get hayDisponible => estado == 'available' && disponible != null;

  /// La versión disponible ya se probó y se descartó antes.
  bool get disponibleRechazada => disponible != null && disponible == rechazada;

  bool get puedeVolver => anterior != null && !ocupada;

  double? get fraccion => (progresoHechos != null && (progresoTotal ?? 0) > 0)
      ? progresoHechos! / progresoTotal!
      : null;

  String get estadoTexto {
    switch (estado) {
      case 'checking':
        return 'Buscando actualización…';
      case 'available':
        return 'Hay una versión nueva';
      case 'up_to_date':
        return 'Está actualizada';
      case 'downloading':
        return 'Descargando…';
      case 'verifying':
        return 'Verificando los archivos…';
      case 'restarting':
        return 'Reiniciando…';
      case 'error':
        return 'Error';
      default:
        return '';
    }
  }

  static const _hitos = {
    'api_ok': 'servidor',
    'ota_ok': 'actualización',
    'temperatura_ok': 'temperatura',
    'rotacion_ok': 'rotación',
  };

  static const _categorias = {
    'temperature': 'Falla de temperatura',
    'rotation': 'Falla de la rotación',
    'sensors': 'Falla del sensor de temperatura y humedad',
  };

  /// Motivo de la última vuelta atrás, para mostrar al usuario.
  static String? motivoTexto(String? motivo) {
    if (motivo == null || motivo.isEmpty) return null;
    if (motivo == 'manual') return 'Se volvió a la versión anterior a pedido.';
    if (motivo == 'reinicio_en_prueba') {
      return 'La incubadora se reinició durante la prueba (por ejemplo, por un corte de luz).';
    }
    if (motivo == 'sin_main') return 'La versión nueva estaba incompleta.';
    if (motivo.startsWith('error_carga')) return 'La versión nueva no pudo arrancar.';
    if (motivo.startsWith('timeout')) {
      final faltan = motivo.contains('faltan ')
          ? motivo
              .split('faltan ')
              .last
              .split(',')
              .where((h) => h.trim().isNotEmpty)
              .map((h) => _hitos[h.trim()] ?? h.trim())
              .join(', ')
          : '';
      return 'La versión nueva no confirmó a tiempo que funciona'
          '${faltan.isEmpty ? '' : ' (faltó: $faltan)'}.';
    }
    final i = motivo.indexOf(':');
    if (i > 0 && _categorias.containsKey(motivo.substring(0, i))) {
      return '${_categorias[motivo.substring(0, i)]}: ${motivo.substring(i + 1).trim()}';
    }
    return motivo;
  }
}
