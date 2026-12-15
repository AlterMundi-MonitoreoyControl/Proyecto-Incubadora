class ApiConstants {
  static String baseUrl = 'http://192.168.16.10';
  static String actuationEndPoint = '/actuation';
  // Endpoint anterior, usado si el firmware todavía no tiene /actuation
  static String rotationEndPoint = '/rotation';
  static String actualEndPoint = '/actual';
  static String wifiEndPoint = '/wifi';
  static String configEndPoint = '/config';
  static String otaEndPoint = '/ota';
  
  static String getGrafanaUrl(String incubadoraId) {
      return 'https://grafana.altermundi.net/d/2ebcKhKHz/visor-incubadoras-librepollo?orgId=2&refresh=5s&var-incubadora=$incubadoraId&kiosk';
    }
}

/// Destino de las estadísticas de nacimientos: el mismo Influx que usa el firmware
/// (ver src/embedded/libs/log.lua y credentials.lua).
class InfluxConstants {
  static const String db = 'cto';
  static const String writeUrl =
      'http://grafana.altermundi.net:8086/write?db=$db&precision=ms';
  static const String queryUrl = 'http://grafana.altermundi.net:8086/query';
  static const Map<String, String> headers = {
    'Content-Type': 'text/plain',
    'Authorization': 'Basic token:e98697797a6a592e6c886277041e6b95',
  };
}
