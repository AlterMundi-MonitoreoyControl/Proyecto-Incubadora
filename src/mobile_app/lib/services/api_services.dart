import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'package:http/http.dart' as http;
import 'package:incubapp_lite/models/actual_model.dart';
import 'package:incubapp_lite/utils/constants.dart';
import 'package:incubapp_lite/models/wifi_model.dart';
import 'package:incubapp_lite/models/config_model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:incubapp_lite/services/tray_stats_service.dart';


// logica para consumo de datos en la api

class ApiService {
  
  Future<Wifi?> getWifi() async {
    try {
      var url = Uri.parse(ApiConstants.baseUrl + ApiConstants.wifiEndPoint);
      var response = await http.get(url);
      if (response.statusCode == 200) {
        Wifi model = wifiFromJson(response.body);
        return model;
      }
    } catch (e) {
      log(e.toString());
    }
    return null;
  }

  Future<http.Response> _postMove(String endPoint, String move) {
    return http.post(
      Uri.parse(ApiConstants.baseUrl + endPoint),
      headers: {
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'move': move
      }),
    );
  }

  Future<void> sendRotation(String direction) async {
    try {
      var response = await _postMove(ApiConstants.actuationEndPoint, direction);

      // Firmware anterior sin /actuation: reintentar con /rotation
      if (response.statusCode == 404 || response.statusCode == 405) {
        print('/actuation no disponible, usando /rotation');
        response = await _postMove(ApiConstants.rotationEndPoint, direction);
      }

      print('Status Code: ${response.statusCode}');
      print('Response body: ${response.body}');

      if (response.statusCode != 201) {
        throw Exception('Error al enviar comando de rotación');
      }
    } catch (e) {
      print('Error: $e');
      rethrow;
    }
  }

  Future<void> activatePump() async {
    try {
      final response = await _postMove(ApiConstants.actuationEndPoint, 'pump');

      print('Status Code: ${response.statusCode}');
      print('Response body: ${response.body}');

      if (response.statusCode != 201) {
        throw Exception('Error al activar la bomba de agua');
      }
    } catch (e) {
      print('Error: $e');
      rethrow;
    }
  }

  Future<Actual?> getActual() async {
    try {
      var url = Uri.parse(ApiConstants.baseUrl + ApiConstants.actualEndPoint);
      print('URL de la API: $url');
      var response = await http.get(url);
      if (response.statusCode == 200) {
        Actual model = actualFromJson(response.body);
        return model;
      } else {
        print('Respuesta de la API no exitosa: ${response.statusCode}');
      }
    } catch (e) {
      print('Error en la llamada a la API: $e');
      log(e.toString());
    }
    return null;
  }

  Future<Config?> getConfig() async {
    try {
      var url = Uri.parse(ApiConstants.baseUrl + ApiConstants.configEndPoint);
      print('URL de la API: $url');
      var response = await http.get(url);
      if (response.statusCode == 200) {
        Config model = configFromJson(response.body);
        if (model.hash != null) {
          await saveIncubadoraName(model.hash!);
        }
        await TrayStatsService.instance.snapshotFromConfig(model);
        return model;
      } else {
        print('Respuesta de la API no exitosa: ${response.statusCode}');
      }
    } catch (e) {
      print('Error en la llamada a la API: $e');
      log(e.toString());
    }
    return null;
  }

  Future<void> saveIncubadoraName(String name) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('incubadora_hash', name);
      print('Nombre de incubadora guardado: $name');
    } catch (e) {
      print('Error al guardar nombre de incubadora: $e');
      log(e.toString());
    }
  }

  Future<String?> getIncubatorHash() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString('incubadora_hash');
    } catch (e) {
      print('Error al obtener hash de incubadora: $e');
      log(e.toString());
      return null;
    }
  }

  Future<Config?> updateConfig(Map<String, dynamic> updatedData) async {
    try {
      var url = Uri.parse(ApiConstants.baseUrl + ApiConstants.configEndPoint);
      print('URL de la API: $url');

      var response = await http.post(
        url,
        headers: {
          'Content-Type': 'application/json',
        },
        body: jsonEncode(updatedData),
      );

      print(jsonEncode(updatedData));
      if (response.statusCode == 200) {
        print('Datos actualizados correctamente en la API');
        return configFromJson(response.body);
      } else {
        print('Respuesta de la API no exitosa: ${response.statusCode}');
        print('${response.body}');
      }
    } catch (e) {
      print('Error en la llamada a la API: $e');
    }
    return null;
  }

  /// POST parcial a /config. Devuelve true si la incubadora lo aceptó
  /// (el firmware responde 201).
  Future<bool> postConfig(Map<String, dynamic> data) async {
    try {
      final response = await http
          .post(
            Uri.parse(ApiConstants.baseUrl + ApiConstants.configEndPoint),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(data),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode >= 200 && response.statusCode < 300) return true;
      print('POST /config ${response.statusCode}: ${response.body}');
    } catch (e) {
      print('Error en POST /config: $e');
    }
    return false;
  }
}
