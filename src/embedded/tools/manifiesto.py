#!/usr/bin/env python3
"""Arma los archivos que se publican en un release para la actualización remota.

Sigue require/dofile desde app/main.lua (igual que subir_placa.py) y deja en la carpeta de salida
cada .lua con su nombre final y un manifest.json:

  {"version": "v3", "sha": "...", "files": [{"name": "main.lua", "size": 211, "crc32": "1a2b3c4d"}, ...]}

La placa baja el manifiesto y después cada archivo de releases/download/<version>/<archivo>, así
que version tiene que ser el tag del release. credentials.lua no se publica: es propio de cada
placa y no se actualiza a distancia. Falla si dos .lua de app/ y libs/ tienen el mismo nombre,
porque en la placa quedan en la misma carpeta.

Uso:
  tools/manifiesto.py --version v3 --salida dist/
"""
import argparse
import json
import shutil
import subprocess
import sys
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from subir_placa import BASE, DIRS, PRIMERO, dependencias  # noqa: E402


def crc32(datos):
    return f"{zlib.crc32(datos) & 0xFFFFFFFF:08x}"


def sha_actual():
    try:
        return subprocess.run(["git", "rev-parse", "HEAD"], cwd=BASE, capture_output=True,
                              text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return "desconocido"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--version", required=True, help="tag del release")
    ap.add_argument("--salida", required=True, type=Path)
    args = ap.parse_args()

    # en la placa todos los archivos de una copia quedan al mismo nivel
    vistos = {}
    for d in DIRS:
        for ruta in d.glob("*.lua"):
            if ruta.name in vistos:
                sys.exit(f"Nombre repetido: {vistos[ruta.name].relative_to(BASE)} y {ruta.relative_to(BASE)}")
            vistos[ruta.name] = ruta

    locales, faltantes = dependencias()
    if faltantes:
        print("No encontrados (¿módulos del firmware?):", ", ".join(sorted(faltantes)), file=sys.stderr)
    if "main.lua" not in locales:
        sys.exit("No se encontró app/main.lua")

    args.salida.mkdir(parents=True, exist_ok=True)
    archivos = []
    for nombre in sorted(n for n in locales if n != PRIMERO):
        datos = locales[nombre].read_bytes()
        shutil.copyfile(locales[nombre], args.salida / nombre)
        archivos.append({"name": nombre, "size": len(datos), "crc32": crc32(datos)})
        print(f"  {crc32(datos)}  {len(datos):6}  {locales[nombre].relative_to(BASE)}")

    manifiesto = {"version": args.version, "sha": sha_actual(), "files": archivos}
    (args.salida / "manifest.json").write_text(json.dumps(manifiesto, separators=(",", ":")) + "\n")
    print(f"manifest.json: {args.version}, {len(archivos)} archivos")


if __name__ == "__main__":
    main()
