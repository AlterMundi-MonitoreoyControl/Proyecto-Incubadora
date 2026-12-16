#!/usr/bin/env python3
"""Sube a una placa NodeMCU-ESP32 los .lua que necesita, siguiendo require/dofile desde app/main.lua.

Estructura en la placa (ver doc/actualizacion-remota.md):
  init.lua, arranque.lua   arranque estable (boot/), en la raíz
  credentials.lua          en la raíz: pone los pines en estado seguro
  A/ y B/                  dos copias del firmware; boot.json dice cuál está activa

Pasos: respalda la placa en respaldos/<mac>-<fecha>/, frena la app (renombra init.lua y reinicia),
ejecuta credentials.lua (pines en estado seguro), sube el firmware verificando cada archivo con una
suma de control, borra de la raíz los archivos del firmware que quedaron de la estructura vieja,
escribe boot.json, sube init.lua al final y reinicia. Los archivos que ya están iguales en la placa
no se vuelven a subir.

No se tocan: config.json, los archivos que no son del firmware y credentials.lua. credentials.lua es
propio de cada placa (pines, polaridad del humidificador): solo se sube si la placa no lo tiene, y
si difiere del repo se muestran las diferencias.

Sin --prueba, el firmware va a la copia activa y queda confirmado. Con --prueba va a la otra copia y
arranca en prueba: si no llega al checkpoint, la placa vuelve sola a la copia activa.

Uso:
  tools/subir_placa.py --lista                 # solo muestra los archivos que se suben
  tools/subir_placa.py                         # /dev/ttyUSB0
  tools/subir_placa.py --puerto /dev/ttyUSB1 --sin-respaldo
  tools/subir_placa.py --prueba                # prueba segura del firmware nuevo

Requiere pyserial (apt install python3-serial o pip install pyserial).
"""
import argparse
import json
import re
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

BASE = Path(__file__).resolve().parent.parent  # src/embedded
DIRS = [BASE / "app", BASE / "libs"]
ENTRADA = "main.lua"                       # punto de entrada del firmware, dentro de A/ o B/
PRIMERO = "credentials.lua"                # va en la raíz y no se actualiza a distancia
ARRANQUE = [BASE / "boot" / "arranque.lua"]  # raíz; init.lua va siempre último
INIT = BASE / "boot" / "init.lua"
PATRON = re.compile(r"""\b(require|dofile)\s*\(?\s*["']([\w.]+)["']""")


# ---------------------------------------------------------------- archivos

def buscar(nombre):
    archivo = nombre if nombre.endswith(".lua") else nombre + ".lua"
    for d in DIRS:
        if (d / archivo).is_file():
            return d / archivo
    return None


def dependencias():
    pendientes, vistos, faltantes = [ENTRADA], {}, set()
    while pendientes:
        nombre = pendientes.pop()
        ruta = buscar(nombre)
        if ruta is None:
            faltantes.add(nombre)
            continue
        if ruta.name in vistos:
            continue
        vistos[ruta.name] = ruta
        for linea in ruta.read_text(encoding="utf-8").splitlines():
            codigo = linea.split("--", 1)[0]  # ignora comentarios
            pendientes += [m.group(2) for m in PATRON.finditer(codigo)]
    return vistos, faltantes


VARIABLE = re.compile(r"^\s*([A-Z_][A-Z0-9_]*)\s*=\s*(.*?)\s*(--.*)?$")


def variables_lua(texto):
    """Asignaciones globales en mayúsculas (pines, niveles) de un credentials.lua."""
    vars_ = {}
    for linea in texto.splitlines():
        m = VARIABLE.match(linea)
        if m:
            vars_[m.group(1)] = m.group(2)
    return vars_


def version_git():
    try:
        sha = subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=BASE, capture_output=True,
                             text=True, check=True).stdout.strip()
        sucio = subprocess.run(["git", "status", "--porcelain", "--", "."], cwd=BASE, capture_output=True,
                               text=True).stdout.strip()
        return sha + ("-modificado" if sucio else "")
    except (OSError, subprocess.CalledProcessError):
        return "desconocido"


def json_placa(datos):
    """JSON compacto, sin espacios, igual al que escribe sjson.encode en la placa."""
    return json.dumps(datos, separators=(",", ":")).encode()


def suma(datos):
    s = 0
    for b in datos:
        s = (s * 31 + b) % 2147483647
    return len(datos), s


# ---------------------------------------------------------------- placa

class Placa:
    """REPL de NodeMCU por serie. Comandos cortos para no disparar el watchdog."""

    def __init__(self, puerto):
        import serial
        self.p = serial.Serial(puerto, 115200, timeout=0.05)
        self.p.dtr = False
        self.p.rts = False
        self.enter = b"\r"  # lo ajusta sincronizar() según el firmware

    def leer(self, t):
        fin, buf = time.time() + t, b""
        while time.time() < fin:
            buf += self.p.read(4096)
        return buf.decode("latin-1")

    def cmd(self, linea, timeout=10.0):
        self.p.reset_input_buffer()
        self.p.write(linea.encode("latin-1") + self.enter)
        buf, fin = b"", time.time() + timeout
        while time.time() < fin:
            buf += self.p.read(4096)
            if buf.endswith(b"> ") and b"\n" in buf:
                break
        out = buf.decode("latin-1")
        out = out.split("\n", 1)[1] if "\n" in out else ""
        return out.rsplit("> ", 1)[0].strip("\r\n")

    def sincronizar(self, intentos=5):
        """Espera el REPL y detecta qué fin de línea entiende la consola de este firmware.

        Con IDF 5, \\r\\n cuenta como dos Enter y aparece un prompt de más antes del resultado,
        que cmd() confundiría con el final de la respuesta. Sirve el que no manda ese prompt."""
        for _ in range(intentos):
            for enter in (b"\r", b"\r\n", b"\n"):
                self.p.write(b"\r\n")  # termina lo que haya quedado a medio escribir
                self.leer(0.3)
                self.p.reset_input_buffer()
                self.p.write(b'print("SYNC"..1+1)' + enter)
                antes, hay, _resto = self.leer(0.5).partition("SYNC2")
                if hay and "> " not in antes:
                    self.enter = enter
                    return
        raise RuntimeError("la placa no responde en el REPL")

    def reiniciar(self, espera=6):
        self.p.write(self.enter + b"node.restart()" + self.enter)
        return self.leer(espera)

    def copia_activa(self):
        # Igual que arranque.leer_estado: boot.json y, si falta (corte de luz al guardarlo), boot.json.tmp.
        # El patrón acepta espacios alrededor de ":" para no depender de quién escribió el archivo.
        r = self.cmd('do local a for _,n in ipairs({"boot.json","boot.json.tmp"}) do '
                     'local f=io.open(n,"r") local c=f and f:read(1024) if f then f:close() end '
                     'a=a or (c and c:match(\'"activo"%s*:%s*"([AB])"\')) end '
                     'print("COPIA="..(a or "A")) end')
        m = re.search(r"COPIA=([AB])", r)
        return m.group(1) if m else "A"

    def existe(self, nombre):
        return "SI" in self.cmd(f'print(file.exists("{nombre}") and "SI" or "NO")')

    def archivos(self):
        r = self.cmd("for k,v in pairs(file.list()) do print('F:'..k..'='..v) end print('F.')")
        if not re.search(r"^F\.\s*$", r, re.M):  # que una lectura cortada no parezca una placa vacía
            raise RuntimeError(f"lista de archivos incompleta: {r[-200:]}")
        return {a: int(b) for a, b in re.findall(r"^F:(\S+)=(\d+)\s*$", r, re.M)}

    def suma(self, nombre, paso=1024):
        self.cmd("__s,__n=0,0")
        off = 0
        while True:
            r = self.cmd(
                f'do local f=io.open("{nombre}","rb") f:seek("set",{off}) local d=f:read({paso}) f:close() '
                'if d then __n=__n+#d for i=1,#d do __s=(__s*31+d:byte(i))%2147483647 end print("L="..#d) '
                'else print("L=0") end end')
            m = re.search(r"L=(\d+)", r)
            if not m:
                raise RuntimeError(f"suma de {nombre}: {r[-200:]}")
            if m.group(1) == "0":
                break
            off += paso
        m = re.search(r"CK=(\d+):(\d+)", self.cmd('print("CK="..__n..":"..__s)'))
        return int(m.group(1)), int(m.group(2))

    def bajar(self, nombre, paso=384):
        out = b""
        while True:
            r = self.cmd(
                f'do local f=io.open("{nombre}","rb") f:seek("set",{len(out)}) local d=f:read({paso}) f:close() '
                'if d then local t={} for j=1,#d do t[j]=string.format("%02x",d:byte(j)) end '
                'print("H:"..table.concat(t)) else print("H:") end end')
            m = re.search(r"^H:([0-9a-f]*)\s*$", r, re.M)
            if not m:
                raise RuntimeError(f"lectura de {nombre}: {r[-200:]}")
            if not m.group(1):
                return out
            out += bytes.fromhex(m.group(1))

    def subir(self, nombre, datos):
        tmp = nombre + ".tmp"
        if "OK" not in self.cmd(f'__f=io.open("{tmp}","wb") print(__f and "OK" or "ERR")'):
            raise RuntimeError(f"no se pudo abrir {tmp}")
        for i in range(0, len(datos), 48):
            esc = "".join(chr(b) if 32 <= b < 127 and chr(b) not in '"\\' else f"\\{b:03d}"
                          for b in datos[i:i + 48])
            r = self.cmd(f'__f:write("{esc}")')
            if "rror" in r:
                raise RuntimeError(f"escribiendo {nombre}: {r}")
        self.cmd("__f:close() __f=nil")
        self.cmd(f'file.remove("{nombre}") file.rename("{tmp}","{nombre}")')
        if self.suma(nombre) != suma(datos):
            raise RuntimeError(f"{nombre}: la suma de control no coincide")


# ---------------------------------------------------------------- principal

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--puerto", default="/dev/ttyUSB0")
    ap.add_argument("--lista", action="store_true", help="solo listar los archivos a subir")
    ap.add_argument("--sin-respaldo", action="store_true")
    ap.add_argument("--prueba", action="store_true",
                    help="subir a la copia inactiva y arrancarla en prueba (vuelve sola si falla)")
    args = ap.parse_args()

    locales, faltantes = dependencias()
    if faltantes:
        print("No encontrados (¿módulos del firmware?):", ", ".join(sorted(faltantes)), file=sys.stderr)
    firmware = sorted(n for n in locales if n != PRIMERO)
    print("Raíz:")
    print(f"  {locales[PRIMERO].relative_to(BASE)}  (solo si la placa no lo tiene)")
    for ruta in ARRANQUE + [INIT]:
        print(f"  {ruta.relative_to(BASE)}")
    print("Copia activa, o la otra con --prueba (A/ o B/):")
    for nombre in firmware:
        print(f"  {locales[nombre].relative_to(BASE)}")
    if args.lista:
        return

    pl = Placa(args.puerto)
    pl.sincronizar()
    mac = re.sub(r"[^0-9a-f]", "", pl.cmd("print(wifi.sta.getmac())").lower())[-12:]
    if len(mac) != 12:  # sin la MAC, los respaldos de distintas placas se mezclarían
        raise RuntimeError("no se pudo leer la MAC de la placa")
    print(f"Placa {mac} en {args.puerto}")

    # 1. frenar la app para tener la consola quieta
    if pl.existe("init.lua"):
        pl.cmd('file.remove("init_off.lua") file.rename("init.lua","init_off.lua")')
        pl.reiniciar()
        pl.sincronizar()
    en_placa = pl.archivos()

    # 2. respaldo
    respaldo = {}
    if en_placa and not args.sin_respaldo:
        dest = BASE / "respaldos" / mac / f"{datetime.now():%Y%m%d-%H%M%S}"
        dest.mkdir(parents=True)
        for nombre in sorted(en_placa):
            datos = pl.bajar(nombre)
            if suma(datos) != pl.suma(nombre):
                raise RuntimeError(f"respaldo de {nombre} inconsistente")
            (dest / nombre).parent.mkdir(parents=True, exist_ok=True)
            (dest / nombre).write_bytes(datos)
            respaldo[nombre] = datos
        print(f"Respaldo: {dest.relative_to(BASE)} ({len(en_placa)} archivos)")

    def subir(destino, datos):
        if destino in en_placa and pl.suma(destino) == suma(datos):
            print(f"  =  {destino}")
        else:
            pl.subir(destino, datos)
            print(f"  ok {destino}")

    # 3. credentials.lua: es de la placa, no se pisa
    if PRIMERO not in en_placa:
        pl.subir(PRIMERO, locales[PRIMERO].read_bytes())
        print(f"  ok {PRIMERO} (la placa no tenía: se subió el del repo; revisá pines y HUMID_ON/HUMID_OFF)")
    else:
        datos = respaldo.get(PRIMERO) or pl.bajar(PRIMERO)
        en_la_placa = variables_lua(datos.decode("latin-1"))
        en_el_repo = variables_lua(locales[PRIMERO].read_text(encoding="utf-8"))
        difs = [(k, en_la_placa.get(k), en_el_repo.get(k)) for k in sorted(set(en_la_placa) | set(en_el_repo))
                if en_la_placa.get(k) != en_el_repo.get(k)]
        print(f"  =  {PRIMERO} (se conserva el de la placa)")
        for k, placa, repo in difs:
            print(f"       {k}: placa={placa if placa is not None else '(no está)'}  repo={repo if repo is not None else '(no está)'}")
    pl.cmd(f'dofile("{PRIMERO}")')

    # 4. firmware: a la copia activa (queda confirmado) o, con --prueba, a la otra
    activa = pl.copia_activa()
    if args.prueba:
        if f"{activa}/main.lua" not in en_placa:
            raise RuntimeError(f"la copia activa {activa}/ no tiene firmware: instalá primero sin --prueba")
        copia = "B" if activa == "A" else "A"
        print(f"Copia activa: {activa}. El firmware nuevo va a {copia}/ y arranca en prueba")
    else:
        copia = activa
        print(f"Copia activa: {copia}")
    # archivos de una versión anterior que ya no forman parte del firmware: como require busca
    # primero en la copia, uno viejo podría tapar a otro de la raíz
    esperados = {f"{copia}/{n}" for n in firmware} | {f"{copia}/version.json"}
    for nombre in sorted(en_placa):
        if nombre.startswith(f"{copia}/") and nombre not in esperados:
            pl.cmd(f'file.remove("{nombre}")')
            print(f"  -  {nombre} (ya no es parte del firmware)")
    for nombre in firmware:
        subir(f"{copia}/{nombre}", locales[nombre].read_bytes())
    subir(f"{copia}/version.json", json_placa({"version": "cable", "sha": version_git()}))
    for ruta in ARRANQUE:
        subir(ruta.name, ruta.read_bytes())

    # 5. borrar de la raíz el firmware de la estructura vieja (antes de A/ y B/)
    for nombre in firmware:
        if nombre in en_placa:
            pl.cmd(f'file.remove("{nombre}")')
            print(f"  -  {nombre} (raíz)")

    # 6. boot.json
    if args.prueba:
        # copia de config.json para restaurarla si se vuelve atrás (la nueva puede migrarla)
        pl.cmd(f'do local i=io.open("config.json","rb") if i then local o=io.open("config.json.{activa}","wb") '
               'while true do local c=i:read(512) if not c then break end o:write(c) end i:close() o:close() end end')
        estado = {"activo": activa, "prueba": copia}
    else:
        estado = {"activo": copia, "ultimo": "cable"}
    pl.subir("boot.json", json_placa(estado))
    pl.cmd('file.remove("boot.json.tmp")')

    # 7. init.lua al final: se sube como init_off.lua y se renombra
    subir("init_off.lua", INIT.read_bytes())
    pl.cmd('file.remove("init.lua") file.rename("init_off.lua","init.lua")')
    if not pl.existe("init.lua"):
        raise RuntimeError("init.lua no quedó en la placa")

    # 8. reiniciar y revisar el arranque
    log = pl.reiniciar(espera=20)
    errores = [l for l in log.splitlines() if re.search(r"lua error|stack traceback|panic|cannot open|error al cargar", l, re.I)]
    print("Arranque:", "OK" if not errores else "con errores")
    for l in errores:
        print("  ", l.strip())
    if args.prueba:
        print(f"La copia {copia}/ está en prueba. Se confirma sola si llega a los hitos ([MILESTONE] en la consola)")
        print("y pasan 10 min sin errores críticos; si no, la placa vuelve a la copia anterior.")
        print("Para ver el resultado: cat boot.json desde la consola, o mirar [ARRANQUE] en el log.")
    sys.exit(1 if errores else 0)


if __name__ == "__main__":
    main()
