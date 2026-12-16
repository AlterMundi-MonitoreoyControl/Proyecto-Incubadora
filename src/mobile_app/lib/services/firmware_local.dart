import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Actualización del firmware a través del teléfono.
///
/// La placa no puede bajar de GitHub (HTTPS no entra en su memoria). La app baja el release con
/// internet, lo guarda, y cuando está conectada a la incubadora lo sirve por HTTP con la misma
/// estructura que GitHub (/download/<versión>/<archivo>). La placa lo baja de ahí con
/// POST /ota/check {"version", "url"} (src/embedded/app/ota.lua).

/// CRC32 igual al de zlib (el que usa el CI en manifest.json y la placa al verificar).
class Crc32 {
  static final List<int> _tabla = List<int>.generate(256, (i) {
    var c = i;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1);
    }
    return c;
  });

  static String hex(List<int> datos) {
    var crc = 0xFFFFFFFF;
    for (final b in datos) {
      crc = _tabla[(crc ^ b) & 0xFF] ^ (crc >> 8);
    }
    return ((crc ^ 0xFFFFFFFF) & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
  }
}

class ArchivoFirmware {
  final String nombre;
  final int tamano;
  final String crc32;

  ArchivoFirmware(this.nombre, this.tamano, this.crc32);
}

/// manifest.json de un release, validado con las mismas reglas que la placa.
class Manifiesto {
  final String version;
  final String? sha;
  final List<ArchivoFirmware> archivos;
  final String texto; // tal cual se bajó: se sirve igual a la placa

  Manifiesto._(this.version, this.sha, this.archivos, this.texto);

  static final _nombre = RegExp(r'^[A-Za-z0-9_\-]+\.lua$');
  static final _version = RegExp(r'^[A-Za-z0-9_.\-]+$');
  static final _crc = RegExp(r'^[0-9a-f]{8}$');

  static bool versionValida(String v) => _version.hasMatch(v);

  /// Lanza [FormatException] si no es un manifiesto que la placa aceptaría.
  factory Manifiesto.parse(String texto) {
    final m = jsonDecode(texto);
    if (m is! Map || m['version'] is! String || !_version.hasMatch(m['version'])) {
      throw const FormatException('manifiesto sin versión válida');
    }
    final files = m['files'];
    if (files is! List || files.isEmpty) throw const FormatException('manifiesto sin archivos');
    final archivos = <ArchivoFirmware>[];
    for (final f in files) {
      if (f is! Map ||
          f['name'] is! String ||
          !_nombre.hasMatch(f['name']) ||
          f['size'] is! int ||
          f['crc32'] is! String ||
          !_crc.hasMatch(f['crc32'])) {
        throw FormatException('archivo inválido en el manifiesto: $f');
      }
      archivos.add(ArchivoFirmware(f['name'], f['size'], f['crc32']));
    }
    if (!archivos.any((a) => a.nombre == 'main.lua')) {
      throw const FormatException('el manifiesto no tiene main.lua');
    }
    return Manifiesto._(m['version'], m['sha']?.toString(), archivos, texto);
  }

  int get tamanoTotal => archivos.fold(0, (s, a) => s + a.tamano);
}

/// Release guardado en el teléfono: carpeta con manifest.json y los .lua.
class ReleaseLocal {
  final Directory dir;
  final Manifiesto manifiesto;

  ReleaseLocal(this.dir, this.manifiesto);

  String get version => manifiesto.version;
}

class FirmwareLocal {
  static const repo =
      'https://github.com/AlterMundi-MonitoreoyControl/Proyecto-Incubadora/releases';

  /// Carpeta donde se guarda el release. La caché de la app: Android puede borrarla si le falta
  /// espacio, y en ese caso hay que volver a descargar.
  final Directory base;
  final http.Client _cliente;

  FirmwareLocal({Directory? base, http.Client? cliente})
      : base = base ?? Directory('${Directory.systemTemp.path}/firmware'),
        _cliente = cliente ?? http.Client();

  Directory get _actual => Directory('${base.path}/actual');

  /// El release guardado, si está completo y sus archivos coinciden con el manifiesto.
  Future<ReleaseLocal?> guardado() async {
    try {
      final f = File('${_actual.path}/manifest.json');
      if (!await f.exists()) return null;
      final m = Manifiesto.parse(await f.readAsString());
      for (final a in m.archivos) {
        final datos = await File('${_actual.path}/${a.nombre}').readAsBytes();
        if (datos.length != a.tamano || Crc32.hex(datos) != a.crc32) return null;
      }
      return ReleaseLocal(_actual, m);
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List> _bajar(String url) async {
    final r = await _cliente.get(Uri.parse(url)).timeout(const Duration(seconds: 30));
    if (r.statusCode != 200) throw HttpException('HTTP ${r.statusCode}', uri: Uri.parse(url));
    return r.bodyBytes;
  }

  /// Baja de GitHub el último release, o [version] (por ejemplo una pre-release), lo verifica y
  /// reemplaza al guardado. [progreso] recibe (hechos, total).
  Future<ReleaseLocal> descargar({String? version, void Function(int, int)? progreso}) async {
    final urlManifiesto = version == null
        ? '$repo/latest/download/manifest.json'
        : '$repo/download/$version/manifest.json';
    final m = Manifiesto.parse(utf8.decode(await _bajar(urlManifiesto)));
    final nueva = Directory('${base.path}/descargando');
    if (await nueva.exists()) await nueva.delete(recursive: true);
    await nueva.create(recursive: true);
    var hechos = 0;
    for (final a in m.archivos) {
      progreso?.call(hechos, m.archivos.length);
      final datos = await _bajar('$repo/download/${m.version}/${a.nombre}');
      if (datos.length != a.tamano || Crc32.hex(datos) != a.crc32) {
        throw FormatException('${a.nombre} llegó distinto al manifiesto');
      }
      await File('${nueva.path}/${a.nombre}').writeAsBytes(datos, flush: true);
      hechos++;
    }
    await File('${nueva.path}/manifest.json').writeAsString(m.texto, flush: true);
    progreso?.call(hechos, m.archivos.length);
    // completo: recién ahora reemplaza al anterior
    if (await _actual.exists()) await _actual.delete(recursive: true);
    await nueva.rename(_actual.path);
    return ReleaseLocal(_actual, m);
  }
}

/// IP del teléfono en la red de la incubadora: la interfaz que está en la misma /24 que la placa
/// (por ejemplo 192.168.16.x si la placa es 192.168.16.10). Null si el teléfono no está ahí.
Future<String?> ipEnLaRedDe(String hostPlaca) async {
  final partes = hostPlaca.split('.');
  if (partes.length != 4) return null;
  final prefijo = '${partes.take(3).join('.')}.';
  for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
    for (final d in i.addresses) {
      if (d.address.startsWith(prefijo) && d.address != hostPlaca) return d.address;
    }
  }
  return null;
}

/// Servidor HTTP que entrega un [ReleaseLocal] a la placa, con la estructura de GitHub.
class ServidorFirmware {
  final ReleaseLocal release;
  HttpServer? _servidor;

  /// Archivos que pidió la placa (para mostrar el avance en la pantalla).
  final pedidos = StreamController<String>.broadcast();

  ServidorFirmware(this.release);

  int? get puerto => _servidor?.port;

  Future<void> iniciar({int puerto = 8080}) async {
    if (_servidor != null) return;
    try {
      _servidor = await HttpServer.bind(InternetAddress.anyIPv4, puerto);
    } on SocketException {
      _servidor = await HttpServer.bind(InternetAddress.anyIPv4, 0); // puerto ocupado: cualquiera
    }
    _servidor!.listen(_atender);
  }

  Future<void> _atender(HttpRequest req) async {
    final s = req.uri.pathSegments;
    final valido = req.method == 'GET' &&
        s.length == 3 &&
        s[0] == 'download' &&
        s[1] == release.version &&
        (s[2] == 'manifest.json' || release.manifiesto.archivos.any((a) => a.nombre == s[2]));
    if (!valido) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }
    final datos = await File('${release.dir.path}/${s[2]}').readAsBytes();
    pedidos.add(s[2]);
    req.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = s[2].endsWith('.json') ? ContentType.json : ContentType.text
      ..contentLength = datos.length
      ..add(datos);
    await req.response.close();
  }

  Future<void> detener() async {
    await _servidor?.close(force: true);
    _servidor = null;
  }
}
