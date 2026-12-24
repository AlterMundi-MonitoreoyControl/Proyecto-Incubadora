import 'dart:convert';

Config configFromJson(String str) => Config.fromJson(json.decode(str));

String configToJson(Config data) => json.encode(data.toJson());

class Config {
  String hash;
  double minTemperature;
  int minHum;
  String incubatorName;
  int maxHum;
  int rotationDuration;
  int trayThreeDate;
  double maxTemperature;
  int rotationPeriod;
  int trayTwoDate;
  int trayOneDate;
  int incubationPeriod;
  bool rotationEnabled;
  String? passwd;
  String? ssid;

  /// Estadísticas del lote en curso: trayStats[bandeja 0..2][stat 0..2],
  /// stat = colocados, descartados (ovoscopio), nacidos vivos. -1 = sin dato.
  List<List<int>> trayStats;

  static const trayNames = ['one', 'two', 'three'];
  static const statNames = ['colocados', 'descartados', 'nacidos'];
  static String trayDateKey(int tray) => 'tray_${trayNames[tray]}_date';
  static String trayStatKey(int tray, int stat) =>
      'tray_${trayNames[tray]}_${statNames[stat]}';

  int trayDate(int tray) => [trayOneDate, trayTwoDate, trayThreeDate][tray];
  int trayStat(int tray, int stat) => trayStats[tray][stat];

  Config({
    required this.hash,
    required this.minTemperature,
    required this.minHum,
    required this.incubatorName,
    required this.maxHum,
    required this.rotationDuration,
    required this.trayThreeDate,
    required this.maxTemperature,
    required this.rotationPeriod,
    required this.trayTwoDate,
    required this.trayOneDate,
    required this.incubationPeriod,
    this.rotationEnabled = true,
    this.passwd,
    this.ssid,
    List<List<int>>? trayStats,
  }) : trayStats = trayStats ?? List.generate(3, (_) => [-1, -1, -1]);

  factory Config.fromJson(Map<String, dynamic> json) => Config(
        hash: json["hash"],
        minTemperature: json["min_temperature"]?.toDouble() ??
            0.0, // fallback to 0.0 if null
        minHum: json["min_hum"] ?? 0, // fallback to 0 if null
        incubatorName: json["incubator_name"] ??
            "default_name", // fallback to default name
        maxHum: json["max_hum"] ?? 0, // fallback to 0 if null
        rotationDuration:
            json["rotation_duration"] ?? 0, // fallback to 0 if null
        trayThreeDate: json["tray_three_date"] ?? 0, // fallback to 0 if null
        maxTemperature: json["max_temperature"]?.toDouble() ??
            0.0, // fallback to 0.0 if null
        rotationPeriod: json["rotation_period"] ?? 0, // fallback to 0 if null
        trayTwoDate: json["tray_two_date"] ?? 0, // fallback to 0 if null
        trayOneDate: json["tray_one_date"] ?? 0, // fallback to 0 if null
        incubationPeriod:
            json["incubation_period"] ?? 0, // fallback to 0 if null
        rotationEnabled: json["rotation_enabled"] ?? true,
        passwd: json["passwd"] ?? "", // fallback to an empty string if null
        ssid: json["ssid"] ?? "", // fallback to an empty string if null
        trayStats: List.generate(
            3,
            (t) => List.generate(
                3, (s) => (json[trayStatKey(t, s)] as num?)?.toInt() ?? -1)),
      );

  Map<String, dynamic> toJson() => {
        "hash": hash,
        "min_temperature": minTemperature,
        "min_hum": minHum,
        "incubator_name": incubatorName,
        "max_hum": maxHum,
        "rotation_duration": rotationDuration,
        "tray_three_date": trayThreeDate,
        "max_temperature": maxTemperature,
        "rotation_period": rotationPeriod,
        "tray_two_date": trayTwoDate,
        "tray_one_date": trayOneDate,
        "incubation_period": incubationPeriod,
        "rotation_enabled": rotationEnabled,
        "passwd": passwd,
        "ssid": ssid,
        for (var t = 0; t < 3; t++)
          for (var s = 0; s < 3; s++) trayStatKey(t, s): trayStats[t][s],
      };
}
