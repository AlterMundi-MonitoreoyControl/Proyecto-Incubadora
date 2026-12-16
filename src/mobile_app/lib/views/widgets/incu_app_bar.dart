import 'package:flutter/material.dart';
import 'package:incubapp_lite/services/tray_stats_service.dart';
import 'package:incubapp_lite/views/firmware_home.dart';
import 'package:incubapp_lite/views/notif_home.dart';
import 'package:incubapp_lite/views/ntfy_home.dart';
import 'package:incubapp_lite/views/records_home.dart';

/// Íconos de la barra superior, iguales en todas las pantallas y visibles
/// aunque no haya conexión con la incubadora: firmware, ntfy, notificaciones y registros.
/// [firmware] en false lo oculta, para la propia pantalla de firmware.
List<Widget> incuAppBarActions(BuildContext context, {Color? color, bool firmware = true}) {
  void open(Widget page) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => page));
  return [
    if (firmware)
      IconButton(
        iconSize: 30.0,
        tooltip: 'Firmware',
        icon: Icon(Icons.system_update, color: color),
        onPressed: () => open(const FirmwareScreen()),
      ),
    IconButton(
      iconSize: 30.0,
      tooltip: 'Suscripción ntfy',
      icon: Icon(Icons.chat, color: color),
      onPressed: () => open(NtfySubscriptionScreen()),
    ),
    IconButton(
      iconSize: 30.0,
      tooltip: 'Notificaciones',
      icon: Icon(Icons.notifications, color: color),
      onPressed: () => open(NHome()),
    ),
    RecordsIconButton(color: color),
  ];
}

/// Nube con el estado de los registros: ✓ todo enviado, ↑ con la cantidad de
/// pendientes, o en rojo si el servidor rechazó un envío.
class RecordsIconButton extends StatelessWidget {
  final Color? color;
  const RecordsIconButton({super.key, this.color});

  @override
  Widget build(BuildContext context) {
    final svc = TrayStatsService.instance;
    return ValueListenableBuilder<List<LotRecord>>(
      valueListenable: svc.records,
      builder: (context, _, __) {
        final pending = svc.pendingCount;
        final Widget icon;
        if (svc.hasServerError) {
          icon = const Icon(Icons.cloud_off, color: Colors.red);
        } else if (pending > 0) {
          icon = Badge(
            label: Text('$pending'),
            child: Icon(Icons.cloud_upload, color: color),
          );
        } else {
          icon = Icon(Icons.cloud_done, color: color);
        }
        return IconButton(
          iconSize: 30.0,
          tooltip: 'Registros de nacimientos',
          icon: icon,
          onPressed: () => Navigator.push(
              context, MaterialPageRoute(builder: (_) => const RecordsScreen())),
        );
      },
    );
  }
}
