# Actualización remota de los archivos Lua (OTA)

> Estado: **en implementación**. Hechos: opción `rotation_enabled` (placa y app), `log.on_error` /
> `log.milestone` con los hitos, arranque estable A/B (`boot/`), `tools/subir_placa.py` adaptado,
> CI del manifiesto (`tools/manifiesto.py`, `.github/workflows/release-firmware-lua.yml`) y
> `app/ota.lua` con CRC32. Falta: la pantalla de firmware de la app y probar en una placa real.
>
> Guía de uso (subir por cable, `--prueba`, actualizar desde la app): [guia-subir-y-actualizar.md](guia-subir-y-actualizar.md). Este documento describe cómo la incubadora
> se actualiza sola desde un release de GitHub, cómo prueba el firmware nuevo y cómo vuelve
> a la versión anterior si algo falla.

## Objetivo

- Actualizar los `.lua` de la placa desde la app, sin cable, cuando la incubadora tiene internet.
- Bajar **solo versiones publicadas como release**, nunca el estado de una rama.
- La lista de archivos no se mantiene a mano: sale de seguir `require`/`dofile` desde el punto
  de entrada, igual que hace `tools/subir_placa.py`.
- **Actualización segura**: el firmware nuevo arranca en prueba. Si no llega al checkpoint, el
  siguiente reinicio vuelve al firmware anterior. Además, el usuario puede volver a la versión
  anterior desde la app en cualquier momento, aunque la nueva ya se haya confirmado.

## Punto de partida

| Tema | Situación actual |
|---|---|
| Firmware | NodeMCU ESP32, Lua 5.1 (`CONFIG_LUA_VERSION_51`), números de punto flotante |
| Módulos C útiles | `http` (HTTPS), `bit`, `file`, `sjson`, `tmr`, `httpd` |
| Módulos que **no** están | `crypto` y `encoder`: los hashes se calculan en Lua |
| Almacenamiento | Particiones definidas en CSV, para las variantes de 16 MB (`partitions-16MiB.csv`) y de 4 MB. Los `.lua` del firmware suman ~110 KB por copia; se bajan archivo por archivo |
| Archivos actuales | `init.lua`, `credentials.lua`, `incubatorController.lua`, `incubator.lua`, `restapi.lua`, `configurator.lua`, `wifiinit.lua`, `SendToGrafana.lua`, `log.lua`, `deque.lua`, `bme280.lua` |
| httpd | las rutas dinámicas responden de forma sincrónica: las tareas largas se disparan con un POST y su estado se consulta con un GET (como `/wifi`) |

## Visión general

```
 GitHub Release (vX.Y)              Incubadora (ESP32)                       App
 ─────────────────────              ──────────────────                       ───
 manifest.json                ◄──── POST /ota/check ◄─────────────────────── "Buscar actualización"
 main.lua, incubator.lua, ...       compara CRC32 locales
                                    GET /ota ──────────────────────────────► "3 archivos cambiaron (1.1 → 1.2)"
                              ◄──── POST /ota/apply ◄─────────────────────── "Actualizar"
                                    llena la copia inactiva, verifica, reinicia
                                    arranque en prueba → checkpoint
                                    GET /ota ──────────────────────────────► estado / motivo del último rollback
                                    POST /ota/rollback ◄─────────────────── "Volver a la versión anterior"
```

## 1. Publicación: assets del release

Un job de CI se dispara con `release: created`, igual que el que ya existe en
`.github/workflows/build-release-apk.yml`. Así el APK y el firmware Lua de una misma versión
quedan en el mismo release.

El job:

1. Resuelve las dependencias desde `main.lua` reutilizando `dependencias()` de
   `tools/subir_placa.py` (conviene pasarla a un módulo compartido).
2. Excluye siempre `credentials.lua` (es lo primero que corre y deja los pines en estado seguro: no
   se actualiza a distancia) y `config.json`.
3. **Falla** si dos archivos de `app/` y `libs/` tienen el mismo nombre, porque en la placa todos
   quedan en el mismo nivel.
4. Sube como assets del release cada `.lua` con su nombre final y un `manifest.json`:

```json
{
  "version": "1.2",
  "sha": "4fbb631…",
  "files": [
    {"name": "main.lua",      "size": 211,   "crc32": "1a2b3c4d"},
    {"name": "incubator.lua", "size": 17357, "crc32": "9f8e7d6c"}
  ]
}
```

### Cómo encuentra la placa el release

```
https://github.com/AlterMundi-MonitoreoyControl/Proyecto-Incubadora/releases/latest/download/manifest.json
https://github.com/AlterMundi-MonitoreoyControl/Proyecto-Incubadora/releases/download/<version>/<archivo>.lua
```

- `latest` ignora borradores y pre-releases. Una pre-release sirve para probar en una
  incubadora antes de publicar. Más adelante se puede agregar un canal de pruebas que lea la
  API `/repos/.../releases`.
- El manifiesto se lee de `latest`, pero los archivos se bajan de la **versión exacta** que
  indica el manifiesto. Si sale un release durante una descarga, no se mezclan versiones.
- Los dos URLs responden con una redirección (302) a `objects.githubusercontent.com`. Hay que
  verificar en la placa que el módulo `http` la siga (`max_redirects`) y que el TLS valide con
  el paquete de certificados.
- La URL del repositorio queda fija en el código: no se puede cambiar por la API, para que
  nadie en la red local pueda apuntar la placa a otro origen.

## 2. Suma de control: CRC32

El mismo algoritmo se implementa en CI y en la placa.

- **CI**: `zlib.crc32` de Python.
- **Placa**: tabla de 256 entradas y el módulo `bit`, procesando el archivo de a 1 KB por vuelta
  de `tmr` para no disparar el watchdog y no frenar el control de temperatura. En Lua 5.1 el
  módulo `bit` devuelve enteros de 32 bits con signo: el resultado se normaliza con `% 2^32` y se
  compara en hexadecimal.
- **Prueba de referencia**: `crc32("123456789")` tiene que dar `cbf43926` en los dos lados.

## 3. Dos copias del firmware: A y B

En lugar de sobrescribir archivos, la placa guarda dos copias completas:

```
/init.lua          arranque estable (boot/init.lua): no se actualiza a distancia
/arranque.lua      lógica del arranque (boot/arranque.lua)
/boot.json         {"activo":"A", "prueba":null, "probando":null, "rechazada":null, "ultimo":"ok", "motivo":null}
/credentials.lua   compartido por A y B; pone los pines en estado seguro
/config.json       compartido
/config.json.A     copia de config.json tomada antes de probar B
/A/version.json    {"version":"1.1","sha":"…"}
/A/main.lua, /A/incubatorController.lua, /A/incubator.lua, ...
/B/version.json    {"version":"1.2","sha":"…"}
/B/main.lua, /B/incubatorController.lua, ...
```

- El `init.lua` anterior pasó a ser `app/main.lua`, dentro de cada copia. Es el punto de entrada
  que usan el manifiesto y `dependencias()`.
- El `init.lua` estable elige la copia: configura `package.path = "<copia>/?.lua"` y envuelve
  `dofile` para que busque primero en la copia y después en la raíz (para `credentials.lua`).
- La actualización escribe **solo en la copia inactiva**: el firmware que está corriendo nunca
  se toca y no hay archivos a medio renombrar.
- Volver atrás consiste en elegir la otra copia.
- Confirmar B **no borra A**. A se sobrescribe recién con la próxima actualización.
- `init.lua` y `arranque.lua` se instalan por cable con `tools/subir_placa.py`, que sube el
  firmware a la copia activa, borra los archivos de la estructura vieja de la raíz y deja
  `boot.json` sin prueba pendiente.

## 4. Ciclo de una actualización

```
            apply                 arranque            checkpoint OK
 A activa ──────► B en prueba ──────────► B corriendo ─────────────► B confirmada
    ▲              (marca borrada)          │                           │
    │                                       │ error crítico /           │ rollback manual
    │                                       │ tiempo vencido /          │ (botón en la app)
    │                                       │ reinicio / corte de luz   │
    └───────────────────────────────────────┴───────────────────────────┘
                          A activa + motivo (para mostrar en la app)
```

### 4.1 Aplicar (`POST /ota/apply`)

1. Llena la copia inactiva:
   - Copia localmente los archivos que no cambiaron.
   - Baja los que cambiaron, en partes (`http.createConnection` y el evento `on("data")`), sin
     juntar el archivo entero en memoria.
2. Verifica tamaño y CRC32 de **todos** los archivos de la copia contra el manifiesto. Si alguno
   falla, se aborta y la copia activa sigue intacta.
3. Copia `config.json` a `config.json.A`.
4. Escribe `boot.json = {activo:A, prueba:B}` y reinicia.

### 4.2 Arranque (`init.lua` estable)

1. Si hay `prueba`, la borra **antes** de correr el firmware nuevo:
   `boot.json = {activo:A, prueba:null, probando:B}`.
2. Corre B dentro de `pcall`. Un error al cargar provoca un reinicio inmediato.
3. Como la marca ya se borró, cualquier reinicio antes del checkpoint (error, watchdog, panic,
   corte de luz o reinicio del guardián) arranca A.
4. Al arrancar A después de una prueba sin confirmar (`probando` presente y `activo` todavía A):
   restaura `config.json` desde `config.json.A`, y escribe `ultimo = "rollback"` y el motivo.

Este mecanismo no necesita contar reinicios.

### 4.3 Checkpoint y guardián

El guardián vive en el `init.lua` estable y **no tiene chequeos propios**. Reutiliza los que ya
hace el controlador a través del log. No se duplica ningún umbral ni ninguna lógica de control.

**Escucha los errores que ya existen.** `log.lua` agrega una forma de suscribirse a `addError`
(`log.on_error(fn)`). No sirve leer `log.errors`, porque guarda solo los últimos 2 de cada
categoría.

Solo hacen volver atrás los errores que valen siempre, haga el clima que haga: el sensor no
arranca, la resistencia no hace lo que corresponde a la lectura, o falla la rotación. Los que miden
cómo evoluciona la temperatura dependen de afuera (invierno, calor, puerta abierta): una versión
buena puede dispararlos y una mala no. Siguen llegando como alerta, pero no cuentan en la prueba.
La lista está en `CRITICOS`, al principio de `boot/arranque.lua`.

| Error que ya reporta el firmware | Origen | Durante la prueba |
|---|---|---|
| `temperature > max_temp and resistor is on` | `incubator.assert_conditions`, al prender o apagar la resistencia | reinicia |
| `temperature < M.min_temp and resistor is off` | ídem (salta también con el sensor trabado) | reinicia |
| `temperature too high` | `temp_control` | no bloquea: con calor afuera no puede enfriar, solo deja apagada la resistencia |
| `temperature too low` | `temp_control` | no bloquea: depende de afuera |
| `temperature is not changing` | `temp_control` | no bloquea por sí mismo; con el sensor trabado salta además `< M.min_temp and resistor is off` |
| `temperature is not increasing enough` | `temp_control` (~10 min con el calefactor prendido) | no bloquea: en invierno salta seguido |
| `temperature is out of range` | `incubator.get_values` | no bloquea |
| `rotation error ... sensors not activated after rotation` | `stop_rot` | reinicia |
| `Fatal ... rotation not working` | `abortrotation_and_notify` | reinicia |
| `rotation disabled, sensors are not working` | `rotate`, `trigger_rotation_off` | reinicia |
| categoría `sensors` (BME280) | `incubator.get_values` | reinicia |
| categorías `wifi`, `humidity` | varios | se registra, no bloquea la confirmación |

**Ante un error crítico, el guardián solo reinicia** (`node.restart()`). No apaga pines ni hace
nada más: lo primero que hace el `init.lua` estable al arrancar, antes de elegir la copia, es
ejecutar `credentials.lua`, que deja calefactor, volteo y humidificador apagados. `init.lua` y
`credentials.lua` están en la raíz y no se actualizan a distancia, así que esa garantía no
depende del firmware que se está probando.

**Confirma por hitos positivos, no por ausencia de errores.** Si B rompe el sistema de reporte,
tampoco emite los hitos, se vence el tiempo y vuelve a A. Los hitos se emiten con
`log.milestone(nombre)` en lugares donde el controlador ya detecta el éxito (hoy son `log.trace`):

| Hito | Dónde se emite |
|---|---|
| `rotacion_ok` | `stop_rot`, con `"rotation working :)"`: los reeds confirmaron el movimiento (pasa ya en la calibración del arranque) |
| `api_ok` | después de `apiserver.init_module(...)` |
| `ota_ok` | `ota_api.registrar`, al registrar las rutas `/ota/*`: una versión que ya no puede actualizarse no se confirma |

`temperatura_ok` se sigue emitiendo (queda en el log), pero no se exige: depende del clima y se
marca con una lectura suelta en el rango o con una subida de 0,5 °C, dentro del ruido del sensor.

**Condición de confirmación**: llegaron todos los hitos requeridos, pasó un tiempo mínimo de
prueba (`TIEMPO_MINIMO`, 10 min) y no hubo errores críticos. El tiempo mínimo deja aparecer las
fallas que tardan: un reinicio, la memoria que se agota, la resistencia prendida fuera de lugar.
Entonces `boot.json = {activo:B, probando:null, ultimo:"ok"}`.

- `rotacion_ok` se exige solo si `config.json` no tiene `rotation_enabled = false`. El guardián
  lee esa clave directamente del archivo: es una decisión del usuario y no le pregunta al
  firmware en prueba.
- **Tiempo máximo**: 10 min 10 s (`TIEMPO_MAXIMO`), una revisión después del mínimo. Los hitos
  llegan en los primeros minutos: si a esa altura falta alguno, esperar más no sirve y reinicia
  en la copia anterior. La prueba termina siempre a los 10 minutos: confirmada o vuelta atrás.
- Los errores críticos registrados mientras carga el firmware (por ejemplo `Failed to start bme`),
  antes de que el guardián pueda suscribirse, se leen de `log.errors` apenas termina la carga.
- Todos los parámetros están al principio de `boot/arranque.lua`.

### 4.4 Volver atrás a mano (`POST /ota/rollback`)

- Funciona durante la prueba (la cancela) y después de confirmada.
- `boot.json = {activo:<la otra>, rechazada:"<versión>", ultimo:"rollback", motivo:"manual"}`.
- Restaura `config.json.A` y reinicia.
- `rechazada` evita que la app vuelva a ofrecer esa versión como actualización. Se puede
  reinstalar solo si el usuario lo pide explícitamente.
- **Se pierden los cambios de configuración hechos después de actualizar**, porque B pudo haber
  migrado `config.json` a un formato que A no entiende (ver `configurator.MIGRACIONES`). La app
  tiene que avisarlo antes de ejecutar el rollback.
- **Se conservan los datos de los lotes**: las claves `tray_*` (fechas y estadísticas de cada
  bandeja) se toman del `config.json` actual y no de la copia (`arranque.CONSERVAR`). No son
  configuración que B haya podido migrar, y perderlas borraría los registros cargados desde la
  actualización. Por eso `POST /config` no se bloquea durante la prueba.
- La restauración escribe `config.json.tmp` y lo renombra; si se corta la luz en el medio, el
  arranque siguiente recupera el `.tmp`.

### 4.5 Motivos de rollback

`boot.json.motivo` guarda uno de estos valores, que la app muestra (y se puede notificar por ntfy):

`error_carga`, `reinicio_en_prueba`, `timeout`, `manual`, o `<categoría>: <mensaje>` con el
error crítico que provocó el reinicio (por ejemplo `rotation: sensors not activated after rotation`).

## 5. API de la placa (`ota_api.lua` y `ota.lua`)

### Modo incubadora y modo actualización

`ota.lua` ocupa ~10 KB de RAM. Cargado junto con el resto del firmware, la memoria libre quedaba
en ~34 KB y las tareas HTTP (envíos a Grafana y ntfy, descargas) dejaban de poder crearse. Por
eso la placa tiene dos modos:

- **Modo incubadora** (el normal, y también durante una prueba): `main.lua` corre
  `incubatorController.lua`. La API la atiende `ota_api.lua`, que es liviano: responde
  `GET /ota` y `POST /ota/rollback`, y `POST /ota/check` guarda el pedido en `ota_pedido.json` y
  reinicia en modo actualización. Durante una prueba no lo acepta, porque reiniciar la haría
  volver atrás.
- **Modo actualización**: `main.lua` encuentra `ota_pedido.json` y corre `modo_update.lua` en
  lugar del controlador. No controla temperatura ni rotación ni manda datos (`credentials.lua`
  ya dejó los pines en estado seguro). Levanta el WiFi, el servidor web y `ota.lua`, hace el
  `check` pedido y espera `POST /ota/apply`, que termina reiniciando en prueba como siempre.
  `GET /ota` responde `"modo": "actualizacion"`.
- **Si el servidor es el teléfono** (una URL `192.168.16.x`, el AP de la placa), el modo
  actualización no hace el `check` solo: al reiniciar, el AP se apaga y el teléfono se pasa a
  otra red. Responde `"estado": "idle"` hasta que la app, otra vez conectada al AP, repite
  `POST /ota/check` con la IP que tenga el teléfono en ese momento. Desde una PC conectada al AP
  hay que repetirlo a mano.

El pedido se borra al entrar en modo actualización: si algo falla y la placa se reinicia, vuelve
a modo incubadora. Si el `check` falla, la versión ya estaba instalada o nadie pide `apply` en
10 minutos, deja el motivo en `ota_resultado.json` (lo muestra `GET /ota` en modo incubadora,
como `"estado": "error"`) y reinicia en modo incubadora.

Los pasos de `modo_update.lua` corren cada uno en un callback de timer: encadenados desde el
arranque (`init.lua` → `arranque` → `main.lua`) desbordaban los 8 KB de stack de la tarea de Lua.

### Rutas

| Ruta | Efecto |
|---|---|
| `POST /ota/check` | baja el manifiesto y calcula el CRC32 de los archivos locales (en segundo plano). Cuerpo opcional `{"version":"v3"}`: un release puntual (por ejemplo una pre-release) en lugar del último. El repositorio no se puede cambiar |
| `GET /ota` | estado, versiones y lista de archivos distintos |
| `POST /ota/check` con `{"url":"http://<servidor>"}` | igual, pero baja el manifiesto y los archivos de ese servidor (misma estructura: `/download/<versión>/<archivo>`) en vez de GitHub; también los del `apply` siguiente. Para que la app sirva un release que bajó antes, o para probar desde una PC |
| `POST /ota/apply` | llena la copia inactiva, verifica, marca la prueba y reinicia. Con `{"sin_hardware":true}` esa prueba no exige `rotacion_ok` e ignora los errores críticos de sensores, temperatura y rotación |
| `POST /ota/rollback` | vuelve a la otra copia |

Respuesta de `GET /ota`:

```json
{
  "estado": "available",
  "activo": "A",
  "instalada": {"version": "1.1", "sha": "…"},
  "anterior":  {"version": "1.0", "sha": "…"},
  "disponible": {"version": "1.2", "sha": "…"},
  "cambios": ["incubator.lua", "incubatorController.lua"],
  "progreso": null,
  "ultimo": "rollback",
  "motivo": "temperature: temperature is not increasing enough"
}
```

Valores de `estado`: `idle`, `checking`, `available`, `up_to_date`, `downloading`, `verifying`,
`trial`, `ok`, `rollback`, `error`.

Aunque la versión del manifiesto coincida con la instalada, `check` calcula igual los CRC32,
porque alguien pudo haber subido archivos por cable.

## 6. Opción para desactivar la rotación

Hoy no existe una forma formal de desactivarla. Se agrega en la placa y en la app:

**Placa**

- `configurator.DEFAULTS.rotation_enabled = true`. No hace falta migración: `complete_config`
  completa la clave en las configs existentes y el comportamiento no cambia.
- Setter en `load_objects_data` que valide que sea booleano.
- Variable interna `incubator.rotation_configured`, distinta de `incubator.rotation_enabled`, que
  el controlador ya usa para marcar fallas. Así no se mezcla "el usuario la apagó" con "se apagó
  por error".
- Si está desactivada: no se corre la calibración (`rotateandgettimes`) ni el temporizador
  `rotation`, y los pines de volteo quedan como los dejó `credentials.lua`.
- `/actual` informa también si la rotación está habilitada por configuración.

**App**

- `ConfigModel.rotationEnabled` (`json["rotation_enabled"] ?? true`).
- Interruptor "Rotación habilitada" en la pantalla de configuración.
- `initial_home.dart`: el estado de rotación pasa de `Activa`/`Error` a `Activa`/`Error`/`Desactivada`.

## 7. App: pantalla de firmware

- Versión instalada, versión anterior y última disponible.
- "Buscar actualización", "Actualizar" y "Volver a la versión anterior" (con el aviso sobre la
  configuración).
- Mientras actualiza o prueba, consulta `GET /ota` cada segundo y muestra el progreso o el tiempo
  de prueba.
- Motivo del último rollback.

## 8. Riesgos y límites conocidos

- **Fallas que el firmware no reporta.** Si B rompe un chequeo de forma que no lo reporte y
  además emite el hito correspondiente, el guardián lo confirma. Es la consecuencia de no
  duplicar chequeos; para eso está la vuelta atrás manual.
- **Fallas de hardware.** Un reed roto o el BME desconectado también provocan la vuelta a A,
  aunque A tampoco vaya a funcionar bien. No se pierde nada, y el motivo permite distinguirlo.
- **Corte de luz durante la prueba.** Vuelve a A aunque B estuviera bien; se puede reintentar.
- **Módulos C faltantes.** Si una versión nueva usa un módulo C que el firmware no tiene, fallará
  al cargar y volverá a A. Más adelante el manifiesto puede declarar `requires: [...]` y la
  placa compararlo antes de aplicar.
- **Seguridad.** Cualquiera en la red local puede disparar una actualización o un rollback, pero
  solo hacia releases del repositorio oficial validados por TLS.

## 9. Plan de implementación

1. **Opción `rotation_enabled`** en la placa y la app. Es independiente y útil por sí sola: va en
   un PR aparte.
2. **`log.on_error` y `log.milestone`**, más los hitos en `incubatorController.lua`. No cambia el
   comportamiento.
3. **`init.lua` estable** con A/B, el guardián y CRC32 en Lua; adaptar `tools/subir_placa.py`
   para instalar en `A/`. Probar por cable armando B a mano y forzando fallas: desconectar el
   BME, trabar la rotación, cortar la luz durante la prueba, un error de sintaxis en B.
4. **CI**: job en `release: created` que publica el manifiesto y los `.lua`.
5. **`ota.lua`**: `check`, `apply`, `rollback` y `GET /ota`. Verificar redirecciones y TLS en la
   placa.
6. **Pantalla de firmware en la app.**
