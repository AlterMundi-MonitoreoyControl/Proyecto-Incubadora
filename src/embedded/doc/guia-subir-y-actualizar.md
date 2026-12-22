# Cómo subir y actualizar el firmware Lua

Guía de uso para quien programa placas y para quien usa la incubadora. El diseño y los motivos de
cada decisión están en [actualizacion-remota.md](actualizacion-remota.md).

> **Qué está disponible hoy**
>
> | Parte | Estado |
> |---|---|
> | Subir por cable con `tools/subir_placa.py` (copias A/B, `credentials.lua` intacto) | disponible |
> | Probar firmware nuevo por cable con vuelta atrás automática (`--prueba`) | disponible |
> | Desactivar la rotación desde la app | disponible |
> | Publicar versiones para actualización remota (CI del release) | disponible |
> | Actualizar por la API de la placa (`/ota/*`) | disponible, sin probar en placa |
> | Actualizar desde la app (Configuraciones > Firmware) | disponible, sin probar en placa |

## Cómo está organizada la placa

```
init.lua, arranque.lua   arranque estable: elige la copia y vigila una copia nueva en prueba
credentials.lua          pines y polaridad del humidificador de ESA placa; pone las salidas en estado seguro
config.json              configuración (temperaturas, WiFi, rotación, ...); se edita desde la app
boot.json                qué copia está activa y cómo terminó la última prueba
A/  y  B/                dos copias completas del firmware (main.lua, incubator.lua, ...)
```

Lo que **nunca** se actualiza a distancia: `init.lua`, `arranque.lua`, `credentials.lua`,
`config.json` y el firmware NodeMCU (la parte en C). Solo cambian los archivos de `A/` y `B/`.

---

# Para quien programa placas

## Preparar una placa nueva

1. **Grabar el firmware NodeMCU** (la parte en C) como indica el
   [README](../README.md#burn-firmware-with-esptool). Esto se hace una sola vez, o cuando cambian
   los módulos C.
2. **Revisar `libs/credentials.lua`** antes de la primera subida. Es lo único que depende del
   hardware de cada placa:

   | Variable | Qué es |
   |---|---|
   | `GPIOBMESDA`, `GPIOBMESCL` | pines del sensor BME280 |
   | `GPIORESISTOR`, `GPIOHUMID`, `GPIOVOLTEO_*`, `GPIOREEDS_*` | pines de calefactor, humidificador, volteo y sensores de volteo |
   | `HUMID_ON`, `HUMID_OFF` | polaridad del humidificador: **puente H** `1`/`0`; **relé activo en bajo** `0`/`1` |

   Si `HUMID_ON`/`HUMID_OFF` no están definidos, el firmware asume activo en alto (`1`/`0`).
   Una placa con relé activo en bajo tiene que definirlos en su `credentials.lua`.
3. **Subir el firmware** con el script (sección siguiente). Como la placa no tiene
   `credentials.lua`, el script sube el del repo.

## Subir por cable

Desde `src/embedded`, con la placa conectada por USB y ningún monitor serie abierto:

```bash
tools/subir_placa.py --lista                     # qué archivos se suben y adónde
tools/subir_placa.py --puerto /dev/ttyUSB0       # sube y deja confirmada esa versión
```

El script:

1. Respalda todos los archivos de la placa en `respaldos/<mac>-<fecha>/` (`--sin-respaldo` lo
   saltea).
2. Frena la app (renombra `init.lua`) y reinicia.
3. **No toca `credentials.lua`**. Si la placa no lo tiene, sube el del repo. Si lo tiene y es
   distinto, muestra las diferencias y conserva el de la placa:
   ```
     =  credentials.lua (se conserva el de la placa)
          HUMID_ON: placa=(no está)  repo=1
          INICIALES: placa="JC"  repo="Tes"
   ```
   Revisá esas diferencias: si el repo agregó una variable nueva que tu placa necesita, hay que
   agregarla a mano (ver más abajo).
4. Ejecuta `credentials.lua` para dejar las salidas en estado seguro.
5. Sube el firmware a la **copia activa** (`A/` en una placa nueva) y verifica cada archivo con una
   suma de control. Los archivos que ya están iguales no se vuelven a subir, y los que quedaron
   en esa copia de una versión anterior y ya no son parte del firmware se borran.
6. Borra de la raíz los archivos de la estructura vieja (antes de `A/` y `B/`).
7. Escribe `boot.json` con esa copia activa y sin prueba pendiente: **lo que se sube por cable sin
   `--prueba` queda confirmado**.
8. Sube `init.lua` al final, reinicia y busca errores en el log de arranque. Tiene que terminar con
   `Arranque: OK`. En una placa de banco sin sensor o sin WiFi son esperables errores del BME280 o
   de Grafana.

Si la subida se corta, la placa queda sin `init.lua` y no arranca la app: volvé a correr el script.

### Cambiar `credentials.lua` de una placa a propósito

El script no lo modifica nunca. Para cambiarlo:

1. Tomá el de la placa desde el último respaldo (`respaldos/<mac>-<fecha>/credentials.lua`),
   editalo y guardalo fuera del repo.
2. Subilo con ESPlorer o `nodemcu-uploader upload credentials.lua` y reiniciá la placa.

No lo commitees con datos de una placa en particular: el del repo es la plantilla para placas
nuevas.

## Probar un firmware nuevo de forma segura (por cable)

Para probar un cambio en una incubadora que está funcionando, sin riesgo de dejarla sin control:

```bash
tools/subir_placa.py --puerto /dev/ttyUSB0 --prueba
```

- El firmware se sube a la **otra** copia (si la activa es `A/`, va a `B/`), se guarda una copia de
  `config.json` y la placa arranca la copia nueva **en prueba**.
- La copia nueva se confirma sola cuando:
  - el firmware marcó los hitos `api_ok`, `ota_ok` y `rotacion_ok` (este último solo si la
    rotación está habilitada en la configuración);
  - pasaron 10 minutos;
  - no hubo errores críticos: el sensor no arranca, la resistencia no hace lo que corresponde a la
    lectura (`temperature > max_temp and resistor is on` / `< M.min_temp and resistor is off`) o
    falla la rotación. Las alertas que dependen del clima (`too high`, `too low`,
    `not increasing enough`) siguen llegando, pero no hacen volver atrás.
- Si pasa cualquiera de estas cosas, la placa reinicia y **vuelve sola a la copia anterior**,
  restaurando `config.json`:
  - un error crítico;
  - un error de Lua al cargar;
  - un cuelgue o reinicio por watchdog;
  - un corte de luz;
  - a los 10 minutos falta algún hito (no se espera más).
- La copia activa tiene que tener firmware: en una placa con la estructura vieja, subí primero sin
  `--prueba`.

Para seguir la prueba, abrí la consola (`picocom -b 115200 /dev/ttyUSB0`, o ESPlorer) y buscá:

```
[ARRANQUE] copia B (cable), modo prueba
[MILESTONE] ota_ok
[MILESTONE] api_ok
[MILESTONE] rotacion_ok
[ARRANQUE] copia B confirmada
```

o, si falló:

```
[ARRANQUE] la prueba de la copia B falló: rotation: [R] rotation error ----- sensors not activated after rotation
```

### Comandos útiles en la consola

```lua
-- estado del arranque
print(io.open("boot.json"):read("*a"))
-- qué versión tiene cada copia
print(io.open("A/version.json"):read("*a")) print(io.open("B/version.json"):read("*a"))
-- cuántos segundos lleva la prueba
print(package.loaded.arranque.transcurrido)
-- volver a la otra copia ahora (restaura config.json y reinicia)
package.loaded.arranque.volver()
```

### Qué dice `boot.json`

| Campo | Significado |
|---|---|
| `activo` | copia confirmada (`A` o `B`) |
| `prueba` | copia que se va a probar en el próximo arranque |
| `probando` | copia en prueba en este momento |
| `ultimo` | `ok` (se confirmó), `rollback` (se volvió atrás) o `cable` (subida por cable) |
| `motivo` | por qué se volvió atrás (ver tabla) |
| `rechazada` | versión descartada: la app no la vuelve a ofrecer |

| `motivo` | Qué pasó |
|---|---|
| `<categoría>: <mensaje>` | el firmware reportó un error crítico, por ejemplo `sensors: Failed to start bme` |
| `error_carga: ...` | error de Lua al cargar la copia nueva |
| `reinicio_en_prueba` | la placa se reinició durante la prueba (cuelgue, watchdog o corte de luz) |
| `timeout: faltan ...` | a los 10 minutos no habían llegado esos hitos |
| `sin_log`, `sin_main` | a la copia nueva le falta `log.lua` o `main.lua` |
| `manual` | alguien pidió volver a la versión anterior |

Una falla de hardware (reed roto, BME desconectado) también hace volver atrás, aunque la copia
anterior tampoco vaya a funcionar bien. El motivo permite distinguirlo.

Los tiempos y la lista de errores críticos están al principio de `boot/arranque.lua`.

## Reglas para que el firmware se pueda probar

- **No borrar los hitos.** `log.milestone("rotacion_ok")` y `"api_ok"` en
  `incubatorController.lua`, y `"ota_ok"` en `ota_api.lua`, son los que confirman la copia nueva.
  Sin ellos, toda actualización vuelve atrás por timeout. (`temperatura_ok` queda en el log, no se
  exige.)
- **Reportar las fallas con `log.addError`** en las categorías `temperature`, `rotation` o
  `sensors`. El guardián no tiene chequeos propios: solo se entera de lo que el firmware reporta.
  De `temperature` solo cuentan los dos mensajes de `incubator.assert_conditions`: no cambiar su
  texto sin cambiar `CRITICOS` en `boot/arranque.lua`.
- **`credentials.lua` no se actualiza a distancia.** Si el firmware necesita una variable nueva
  ahí, tiene que tener un valor por defecto en el código (como `HUMID_ON`), y hay que avisar a
  quienes tienen placas para que la agreguen a mano.
- **Un firmware que necesite un módulo C nuevo** no se puede instalar a distancia: hay que grabar
  el firmware NodeMCU por cable.
- **Cambios en `config.json`**: agregar el valor por defecto en `configurator.DEFAULTS` y, si
  cambia un valor existente, una migración en `configurator.MIGRACIONES`. Si se vuelve atrás, se
  restaura la copia de `config.json` anterior a la prueba, salvo las claves `tray_*` (fechas y
  estadísticas de los lotes), que se conservan.

## Publicar una versión para actualización remota

1. Probá la versión por cable con `--prueba` en al menos una incubadora.
2. Hacé merge a `main` y creá un **release** en GitHub con el número de versión como tag (por
   ejemplo `v3`). El tag es la versión: la placa baja los archivos de `releases/download/<tag>/`.
3. El workflow `release-firmware-lua.yml` agrega al release, además del APK:
   - `manifest.json`: versión, commit y la lista de archivos con su tamaño y CRC32;
   - los `.lua` del firmware, siguiendo `require`/`dofile` desde `main.lua`;
   - `credentials.lua` queda excluido.
4. Las incubadoras ven la versión nueva como "disponible".

Para ver localmente qué se va a publicar: `tools/manifiesto.py --version v3 --salida /tmp/dist`.

### Probar con una pre-release

Las placas leen el último release publicado (`releases/latest`), que no incluye las pre-releases.
Para probar en una incubadora antes de publicar:

1. Creá el release como **pre-release** (por ejemplo `v3`).
2. Pedile a la placa esa versión explícitamente:
   ```bash
   curl -X POST http://<ip-de-la-incu>/ota/check -d '{"version":"v3"}'
   curl http://<ip-de-la-incu>/ota            # esperar "estado":"available" y ver "cambios"
   curl -X POST http://<ip-de-la-incu>/ota/apply
   curl http://<ip-de-la-incu>/ota            # progreso; después reinicia en prueba
   ```
3. Si movés el tag (pisás la versión), volvé a publicar los archivos: en GitHub, **Actions >
   Publicar firmware Lua en el release > Run workflow**, con el tag. Reemplaza los que había.

---

# Para quien usa la incubadora (app)

## Desactivar la rotación

Si tu incubadora no tiene volteo, o querés apagarlo:

1. En la app, entrá a **Configuraciones**.
2. Apagá **Rotación habilitada**.

En la pantalla de inicio, el estado de rotación pasa a **Desactivada**. Para volver a usarla,
prendé el interruptor: la rotación arranca sola, sin reiniciar.

## Actualizar el firmware

Necesitás que la incubadora esté conectada a internet por WiFi.

1. Entrá a **Configuraciones > Firmware**. Muestra la versión instalada y la anterior.
2. Tocá **Buscar actualización**. La incubadora compara sus archivos con la última versión
   publicada; tarda unos segundos.
3. Si hay una versión nueva, aparece cuántos archivos cambian. Tocá **Actualizar**.
4. La incubadora baja los archivos, los verifica y se reinicia con la versión nueva **en prueba**.
5. Durante la prueba, unos 10 minutos:
   - la incubadora sigue controlando temperatura, humedad y volteo;
   - podés cargar fechas y estadísticas de las bandejas: se conservan aunque la prueba falle. Los
     cambios de configuración (temperaturas, etc.) sí se pierden si la prueba falla;
   - si se corta la luz, no pasa nada grave: vuelve a la versión anterior y podés reintentar.
6. Resultado:
   - **Actualización confirmada**: listo.
   - **Se volvió a la versión anterior**: la app muestra el motivo, por ejemplo "rotación: los
     sensores no detectaron el movimiento". La versión nueva no se vuelve a ofrecer. Si el motivo
     es un problema de tu incubadora (un sensor desconectado), conviene revisarlo.

## Volver a la versión anterior

Aunque la actualización se haya confirmado, si notás que algo no funciona bien:

1. En **Firmware**, tocá **Volver a la versión anterior**.
2. La app avisa que **se restaura la configuración que tenías antes de actualizar**: los cambios
   que hiciste después (temperaturas, ...) se pierden. Las fechas y estadísticas de las bandejas
   se conservan.
3. La incubadora se reinicia con la versión anterior.

Reportá el problema a quien mantiene el firmware, con el motivo que muestra la app si lo hay.
