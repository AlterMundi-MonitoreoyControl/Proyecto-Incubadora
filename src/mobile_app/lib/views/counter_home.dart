import 'package:flutter/material.dart';
import 'package:incubapp_lite/views/widgets/incu_app_bar.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart' hide Config;
import 'package:incubapp_lite/views/home.dart';
import 'package:incubapp_lite/views/wifi_home.dart';
import 'package:incubapp_lite/views/initial_home.dart';
import 'package:incubapp_lite/services/api_services.dart';
import 'package:incubapp_lite/services/tray_stats_service.dart';
import 'package:incubapp_lite/views/graf_home.dart';
import 'package:incubapp_lite/models/config_model.dart';
import 'package:incubapp_lite/views/rotation_home.dart';
import 'package:incubapp_lite/views/records_home.dart';

const _green = Color.fromARGB(255, 138, 201, 140);
const _red = Color.fromARGB(255, 179, 65, 65);

/// Etiquetas de las tres estadísticas de un lote (mismo orden que Config.statNames).
const _statLabels = [
  'Huevos cargados en total (día 0)',
  'Descartados por ovoscopio (día 18)',
  'Nacidos vivos (día ~21)',
];
const _statIcons = ['🥚', '🔦❌', '🐣'];
const _ovoscopioDay = 18;
const _nacimientoDay = 21;

class CHome extends StatefulWidget {
  @override
  _CHomeState createState() => _CHomeState();
}

class _CHomeState extends State<CHome> {
  Config? _configModel;
  int _selectedIndex = 0;
  bool _showConnectionError = false;

  @override
  void initState() {
    super.initState();
    _getData();
    _startConnectionTimer();
  }

  void _startConnectionTimer() {
    Future.delayed(const Duration(seconds: 5), () {
      if (_configModel == null && mounted) {
        setState(() {
          _showConnectionError = true;
        });
      }
    });
  }

  Future<void> _getData() async {
    final config = await ApiService().getConfig();
    if (mounted) {
      setState(() {
        _configModel = config;
      });
    }
  }

  void _retryConnection() {
    setState(() {
      _showConnectionError = false;
    });
    _getData();
    _startConnectionTimer();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  /// Día del ciclo (0 = día de carga) de la bandeja, o -1 si está vacía.
  int _cycleDay(int tray) {
    final date = _configModel!.trayDate(tray);
    if (date <= 0) return -1;
    final loaded = DateTime.fromMillisecondsSinceEpoch(date);
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day)
        .difference(DateTime(loaded.year, loaded.month, loaded.day))
        .inDays;
  }

  void _setTrayLocal(int tray, int date, List<int> stats) {
    setState(() {
      if (tray == 0) _configModel!.trayOneDate = date;
      if (tray == 1) _configModel!.trayTwoDate = date;
      if (tray == 2) _configModel!.trayThreeDate = date;
      _configModel!.trayStats[tray] = List.of(stats);
    });
  }

  Map<String, dynamic> _statsPayload(int tray, List<int> stats) => {
        for (var s = 0; s < 3; s++) Config.trayStatKey(tray, s): stats[s],
      };

  @override
  Widget build(BuildContext context) {
    if (_configModel == null) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Contador de Días'),
        actions: incuAppBarActions(context),
        ),
        backgroundColor: const Color.fromRGBO(65, 65, 65, 1),
        body: Center(
          child: _showConnectionError
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      'Verifique conexión con incubadora',
                      style: GoogleFonts.questrial(
                        color: Colors.white,
                        fontSize: 20,
                      ),
                    ),
                    const SizedBox(height: 20),
                    ElevatedButton(
                      onPressed: _retryConnection,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 30,
                          vertical: 15,
                        ),
                      ),
                      child: const Text('Reintentar'),
                    ),
                  ],
                )
              : const CircularProgressIndicator(
                  color: Colors.white,
                ),
        ),
        bottomNavigationBar: _buildNavigationBar(),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Contador de Días'),
        actions: incuAppBarActions(context),
      ),
      backgroundColor: const Color.fromRGBO(65, 65, 65, 1),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _buildPendingBanner(),
              _buildTray(0),
              _traySeparator(),
              _buildTray(1),
              _traySeparator(),
              _buildTray(2),
            ],
          ),
        ),
      ),
      bottomNavigationBar: _buildNavigationBar(),
    );
  }

  /// Aviso de lotes guardados en el celu que todavía no llegaron a Grafana.
  Widget _buildPendingBanner() {
    return ValueListenableBuilder<List<LotRecord>>(
      valueListenable: TrayStatsService.instance.records,
      builder: (context, _, __) {
        final n = TrayStatsService.instance.pendingCount;
        if (n == 0) return const SizedBox.shrink();
        return Container(
          margin: const EdgeInsets.only(bottom: 24),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: Colors.white12,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_upload_outlined, color: Colors.white70),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  n == 1
                      ? '1 carga sin enviar a Grafana'
                      : '$n cargas sin enviar a Grafana',
                  style: GoogleFonts.questrial(color: Colors.white),
                ),
              ),
              TextButton(
                onPressed: () async {
                  final sent = await TrayStatsService.instance.flush();
                  _snack(sent > 0
                      ? 'Enviadas $sent cargas'
                      : 'Sin internet: se enviarán al desconectarse de la incubadora');
                },
                child: const Text('Enviar ahora'),
              ),
              TextButton(
                onPressed: () => Navigator.push(context,
                    MaterialPageRoute(builder: (_) => const RecordsScreen())),
                child: const Text('Ver'),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Una bandeja: fecha de carga y día, botón, editar fecha/estadísticas y
  /// resumen de estadísticas del lote en curso.
  Widget _buildTray(int tray) {
    final date = _configModel!.trayDate(tray);
    final active = date > 0;
    final day = _cycleDay(tray);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (active)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Cargada: ${_formatTrayDate(date)} · día $day',
              style: GoogleFonts.questrial(color: Colors.white, fontSize: 16),
            ),
          ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 200,
              child: ElevatedButton(
                onPressed: () => active ? _closeCycle(tray) : _startCycle(tray),
                style: ElevatedButton.styleFrom(
                  backgroundColor: active ? _red : _green,
                ),
                child: Text(
                  'BANDEJA ${tray + 1}',
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.edit, color: Colors.white),
              tooltip: 'Editar fecha de carga',
              onPressed: () => _editTrayDate(tray),
            ),
            if (active)
              IconButton(
                icon: const Icon(Icons.bar_chart, color: Colors.white),
                tooltip: 'Cargar estadísticas',
                onPressed: () => _editStats(tray),
              ),
          ],
        ),
        if (active) _buildStatsSummary(tray, day),
      ],
    );
  }

  Widget _buildStatsSummary(int tray, int day) {
    final stats = _configModel!.trayStats[tray];
    String hint = '';
    if (day >= _nacimientoDay && stats[2] < 0) {
      hint = '⚠ cargar nacimientos';
    } else if (day >= _ovoscopioDay && stats[1] < 0) {
      hint = '⚠ ovoscopiar';
    }
    return InkWell(
      onTap: () => _editStats(tray),
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(
          children: [
            Text(
              [
                for (var s = 0; s < 3; s++)
                  '${_statIcons[s]} ${stats[s] >= 0 ? stats[s] : '—'}'
              ].join('   '),
              style: GoogleFonts.questrial(color: Colors.white, fontSize: 16),
            ),
            if (hint.isNotEmpty)
              Text(
                hint,
                style: GoogleFonts.questrial(
                    color: Colors.amberAccent, fontSize: 15),
              ),
          ],
        ),
      ),
    );
  }

  Widget _traySeparator() {
    return const SizedBox(
      width: 280,
      child: Divider(color: Colors.white38, thickness: 1, height: 40),
    );
  }

  String _formatTrayDate(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  // ---------------------------------------------------------------------------
  // Ciclo de una bandeja
  // ---------------------------------------------------------------------------

  /// Bandeja verde -> roja: nueva carga, pide cuántos huevos se colocaron.
  Future<void> _startCycle(int tray) async {
    final stats = await _statsDialog(
      title: 'Nueva carga · Bandeja ${tray + 1}',
      message:
          'La bandeja comienza un nuevo ciclo, los huevos deberán ser movidos a nacedora en ${_configModel!.incubationPeriod} días.',
      initial: const [-1, -1, -1],
      editable: const [true, false, false],
      confirmLabel: 'Iniciar ciclo',
    );
    if (stats == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final ok = await ApiService().postConfig({
      Config.trayDateKey(tray): now,
      ..._statsPayload(tray, stats),
    });
    if (!ok) {
      _snack('No se pudo comunicar con la incubadora');
      return;
    }
    _setTrayLocal(tray, now, stats);
    await TrayStatsService.instance
        .enqueue(TrayLot.fromConfig(_configModel!, tray)!);
  }

  /// Cargar/corregir estadísticas del lote en curso.
  Future<void> _editStats(int tray) async {
    final stats = await _statsDialog(
      title: 'Estadísticas · Bandeja ${tray + 1}',
      message: 'Día ${_cycleDay(tray)} del ciclo. Dejá vacío lo que todavía no sepas.',
      initial: _configModel!.trayStats[tray],
      confirmLabel: 'Guardar',
    );
    if (stats == null) return;
    final ok = await ApiService().postConfig(_statsPayload(tray, stats));
    if (!ok) {
      _snack('No se pudo comunicar con la incubadora');
      return;
    }
    _setTrayLocal(tray, _configModel!.trayDate(tray), stats);
    await TrayStatsService.instance
        .enqueue(TrayLot.fromConfig(_configModel!, tray)!);
  }

  /// Bandeja roja -> verde: cierra el ciclo. Primero guarda el lote cerrado en
  /// el celu y recién después borra los datos en la incubadora, así un corte
  /// en el medio no pierde nada.
  Future<void> _closeCycle(int tray) async {
    final day = _cycleDay(tray);
    final result = await _closeDialog(tray, day);
    if (result == null) return;
    final (stats, close) = result;
    _configModel!.trayStats[tray] = List.of(stats);
    final lot = TrayLot.fromConfig(_configModel!, tray, close: close)!;
    await TrayStatsService.instance.enqueue(lot);

    const empty = [-1, -1, -1];
    final ok = await ApiService().postConfig({
      Config.trayDateKey(tray): 0,
      ..._statsPayload(tray, empty),
    });
    if (!ok) {
      setState(() {});
      _snack('Estadísticas guardadas, pero no se pudo cerrar la bandeja en la incubadora. Reintente.');
      return;
    }
    _setTrayLocal(tray, 0, empty);
    _snack('Ciclo cerrado. Estadísticas guardadas para enviar a Grafana.');
    TrayStatsService.instance.flush();
  }

  /// Formulario de cierre: los tres contadores, fecha de nacimiento y las dos
  /// notas de la planilla (observaciones; qué encontraron en los no nacidos).
  Future<(List<int>, CloseInfo)?> _closeDialog(int tray, int day) {
    final initial = _configModel!.trayStats[tray];
    final counters = [
      for (var s = 0; s < 3; s++)
        TextEditingController(text: initial[s] >= 0 ? '${initial[s]}' : '')
    ];
    final observaciones = TextEditingController();
    final hallazgos = TextEditingController();
    var fecha = DateTime.now();
    String? error;

    return showDialog<(List<int>, CloseInfo)>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: Text('Cerrar ciclo · Bandeja ${tray + 1}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(day < _nacimientoDay
                    ? 'El ciclo todavía no terminó (día $day). ¿Está seguro de que desea cerrarlo? Cargue los resultados que tenga.'
                    : 'Cargue los resultados del ciclo. Se enviarán a Grafana cuando el celular tenga internet.'),
                ..._counterFields(counters, error: error),
                const SizedBox(height: 12),
                InkWell(
                  onTap: () async {
                    final loaded = DateTime.fromMillisecondsSinceEpoch(
                        _configModel!.trayDate(tray));
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: fecha,
                      firstDate: loaded,
                      lastDate: DateTime.now(),
                      helpText: 'Fecha del nacimiento',
                    );
                    if (picked != null) setDialog(() => fecha = picked);
                  },
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: '📅 Fecha del nacimiento',
                    ),
                    child: Text(_formatTrayDate(fecha.millisecondsSinceEpoch)
                        .split(' ')
                        .first),
                  ),
                ),
                const SizedBox(height: 12),
                _noteField(observaciones, '📝 Observaciones / comentarios'),
                const SizedBox(height: 12),
                _noteField(hallazgos,
                    '🔍 ¿Pudieron abrir los que no nacieron? ¿Qué encontraron?'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancelar'),
            ),
            TextButton(
              onPressed: () {
                final stats = _readCounters(counters);
                error = validateTrayStats(stats);
                if (error != null) {
                  setDialog(() {});
                  return;
                }
                Navigator.of(context).pop((
                stats,
                CloseInfo(
                  fechaNacimiento: fecha.millisecondsSinceEpoch,
                  observaciones: observaciones.text,
                  hallazgos: hallazgos.text,
                ),
                ));
              },
              child: const Text('Cerrar ciclo'),
            ),
          ],
        ),
      ),
    );
  }

  /// Diálogo con los tres contadores. Vacío = sin dato (-1).
  /// Devuelve null si se cancela.
  Future<List<int>?> _statsDialog({
    required String title,
    required String message,
    required List<int> initial,
    required String confirmLabel,
    List<bool> editable = const [true, true, true],
  }) {
    final controllers = [
      for (var s = 0; s < 3; s++)
        TextEditingController(text: initial[s] >= 0 ? '${initial[s]}' : '')
    ];
    String? error;
    return showDialog<List<int>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(message),
                ..._counterFields(controllers, editable: editable, error: error),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancelar'),
            ),
            TextButton(
              onPressed: () {
                final stats = _readCounters(controllers);
                error = validateTrayStats(stats);
                if (error != null) {
                  setDialog(() {});
                  return;
                }
                Navigator.of(context).pop(stats);
              },
              child: Text(confirmLabel),
            ),
          ],
        ),
      ),
    );
  }

  /// Nota de texto libre, con el título arriba para que se lea completo.
  Widget _noteField(TextEditingController c, String label) {
    return TextField(
      controller: c,
      maxLines: 4,
      minLines: 2,
      maxLength: 300,
      decoration: InputDecoration(
        labelText: label,
        alignLabelWithHint: true,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        border: const OutlineInputBorder(),
        labelStyle: const TextStyle(overflow: TextOverflow.visible),
      ),
    );
  }

  List<int> _readCounters(List<TextEditingController> c) =>
      [for (var s = 0; s < 3; s++) int.tryParse(c[s].text.trim()) ?? -1];

  /// Campos de los tres contadores; [error] se muestra debajo del último.
  List<Widget> _counterFields(List<TextEditingController> controllers,
      {List<bool> editable = const [true, true, true], String? error}) {
    return [
      for (var s = 0; s < 3; s++)
        if (editable[s])
          TextField(
            controller: controllers[s],
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: InputDecoration(
              labelText: '${_statIcons[s]} ${_statLabels[s]}',
            ),
          ),
      if (error != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(error, style: const TextStyle(color: Colors.red)),
        ),
    ];
  }

  Future<void> _editTrayDate(int tray) async {
    final now = DateTime.now();
    final current = _configModel!.trayDate(tray);
    final picked = await showDatePicker(
      context: context,
      initialDate:
          current > 0 ? DateTime.fromMillisecondsSinceEpoch(current) : now,
      firstDate: now.subtract(const Duration(days: 30)),
      lastDate: now,
      helpText: 'Fecha de carga de la bandeja ${tray + 1}',
    );
    if (picked == null || !mounted) return;
    // Hora de carga fija a las 12:00 del día elegido
    final ms = DateTime(picked.year, picked.month, picked.day, 12)
        .millisecondsSinceEpoch;
    final ok = await ApiService().postConfig({Config.trayDateKey(tray): ms});
    if (!ok) {
      _snack('No se pudo comunicar con la incubadora');
      return;
    }
    _setTrayLocal(tray, ms, _configModel!.trayStats[tray]);
  }

  // ---------------------------------------------------------------------------

  Widget _buildNavigationBar() {
    return BottomNavigationBar(
      currentIndex: _selectedIndex,
      onTap: _onItemTapped,
      backgroundColor: const Color.fromARGB(65, 65, 65, 1),
      selectedItemColor: Colors.grey,
      unselectedItemColor: Colors.black,
      items: const [
        BottomNavigationBarItem(
          icon: Icon(Icons.home),
          label: 'Inicio',
        ),
        BottomNavigationBarItem(
          icon: Icon(Icons.wifi),
          label: 'Conexion',
        ),
        BottomNavigationBarItem(
          icon: Icon(Icons.settings),
          label: 'Configuraciones',
        ),
        BottomNavigationBarItem(
          icon: Icon(Icons.egg),
          label: 'Contador',
        ),
        BottomNavigationBarItem(
          icon: Icon(Icons.settings_backup_restore),
          label: 'Rotación',
        ),
        BottomNavigationBarItem(
          icon: Icon(Icons.monitor_heart),
          label: 'Grafana',
        ),
      ],
    );
  }

  void _onItemTapped(int index) {
    setState(() {
      _selectedIndex = index;
    });

    switch (index) {
      case 0:
        Navigator.push(
            context, MaterialPageRoute(builder: (context) => IHome()));
        break;
      case 1:
        Navigator.push(
            context, MaterialPageRoute(builder: (context) => WHome()));
        break;
      case 2:
        Navigator.push(
            context, MaterialPageRoute(builder: (context) => Home()));
        break;
      case 3:
        break;
      case 4:
        Navigator.push(
            context, MaterialPageRoute(builder: (context) => RHome()));
        break;
      case 5:
        Navigator.push(
            context, MaterialPageRoute(builder: (context) => GHome()));
        break;
    }
  }
}
