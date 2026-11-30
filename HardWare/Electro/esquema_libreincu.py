#!/usr/bin/env python3
"""Genera EsquemaLibreIncu.qet: esquema eléctrico de la LibreIncu 150 v3 en un folio de QElectroTech.

Uso: python3 esquema_libreincu.py  (solo biblioteca estándar; escribe EsquemaLibreIncu.qet al lado)

Izquierda, 220 V CA: enchufe, diferencial, tres térmicas y sus circuitos (luz y ventilador,
resistencia por el TRIAC de Olivia, fuente de 12 V). Derecha, 12 V CC: placa Olivia con sus
conectores y los módulos que cuelgan de cada uno. Los símbolos oficiales están en elementos/;
Olivia, los módulos, la fuente, la bomba, la lámpara, el ventilador y los conectores son bloques
propios dibujados acá. Pines de Olivia según HardWare/Electro/Olivia_control/v0.2/v0.2.kicad_sch.
"""

import datetime
import sys
from pathlib import Path

from qet_lib import Bloque, Definicion, Folio, escribir

AQUI = Path(__file__).resolve().parent
ELEM = AQUI / "elementos"
SALIDA = AQUI / "EsquemaLibreIncu.qet"

# Colores de los cables
MARRON = "#8b4513"   # L
AZUL_N = "#2f7fe0"   # N
VERDE = "#1a9c3a"    # PE, con AMARILLO
AMARILLO = "#f2d200"
ROJO = "#d62020"     # +12 V
NEGRO = "#000000"    # GND
SENAL = "#1a2a8c"    # señales
NARANJA = "#f08c00"  # 3,3 V

PATA = 20  # largo de las patitas de los bloques


def oficial(archivo, categoria):
    return Definicion.desde_archivo(f"{categoria}/{archivo}", ELEM / archivo)


# ----------------------------------------------------------------------------- símbolos

def simbolos():
    s = {}
    s["dif"] = oficial("int_diff5.elmt", "10_electric/10_allpole/200_fuses_protective_gears/50_residual_current_circuit_breaker")
    s["term"] = oficial("disjonct-m.elmt", "10_electric/11_singlepole/200_fuses_protective_gears/11_circuit_breakers")
    s["motor"] = oficial("moteur_dc.elmt", "10_electric/10_allpole/391_consumers_actuators/10_engines")
    s["tierra"] = oficial("en_60617_02_15_01.elmt", "10_electric/91_en_60617/en_60617_02/en_60617_02_15")
    s["reed"] = oficial("en_60617_07_20_02.elmt", "10_electric/91_en_60617/en_60617_07/en_60617_07_20")
    s["fin"] = oficial("fin_de_course_nf.elmt", "10_electric/10_allpole/390_sensors_instruments/41_limit_switches")
    s["valv"] = oficial("electrovanne.elmt", "10_electric/10_allpole/391_consumers_actuators/20_valves")
    s["llave"] = oficial("012_switch_dpst.elmt", "10_electric/10_allpole/380_signaling_operating/21_selector_switches")
    s["calef"] = oficial("resistance_chauffante.elmt", "10_electric/10_allpole/391_consumers_actuators/50_heatings")
    s["termo"] = oficial("thermostat_nc.elmt", "10_electric/10_allpole/390_sensors_instruments/15_sensors_temperature")
    s["res"] = oficial("resistance.elmt", "10_electric/10_allpole/395_electronics_semiconductors/01_resistors")
    s["olivia"] = olivia()
    s["l298n"] = l298n()
    s["ibt2"] = ibt2()
    s["bme"] = bme280()
    s["fuente"] = fuente()
    s["bomba"] = bomba()
    s["lampara"] = lampara()
    s["vent"] = ventilador()
    s["enchufe"] = enchufe()
    s["interlock"] = interlock()
    return s


def olivia():
    """Origen: esquina superior izquierda de la caja (160 × 700). Pines con nombre «Jx señal»."""
    b = Bloque("libreincu/olivia_control.elmt", "Placa Olivia Control")
    w, h = 160, 700
    b.rect(0, 0, w, h, grosor="thick")
    b.texto(w / 2, 18, "U1", 11, True, alinear="centro")
    b.texto(w / 2, 32, "Olivia Control · ESP32", 8, alinear="centro")
    # derecha (y relativa al borde superior, que va en y = 100 del folio)
    grupos_der = [
        ("J9 · Motor_A", [("J9.GND", 70, "GND"), ("J9.2", 110, "GPIO 2"), ("J9.15", 150, "GPIO 15"),
                          ("J9.13", 190, "GPIO 13")]),
        ("J6 · Hum", [("J6.VCC", 250, "VCC 3,3 V"), ("J6.HUM", 310, "Hum · GPIO 17"), ("J6.GND", 370, "GND")]),
        ("J11 · I2C", [("J11.SDA", 460, "SDA · GPIO 32"), ("J11.SCL", 480, "SCL · GPIO 33"),
                       ("J11.VCC", 500, "VCC 3,3 V"), ("J11.GND", 520, "GND")]),
        ("J5 · Input4", [("J5.IN", 580, "Input4 · GPIO 35"), ("J5.GND", 600, "GND")]),
        ("J4 · Input3", [("J4.IN", 660, "Input3 · GPIO 34"), ("J4.GND", 680, "GND")]),
    ]
    for titulo, pines in grupos_der:
        b.texto(w - 4, pines[0][1] - 11, titulo, 7, True, alinear="der")
        for nombre, y, etiqueta in pines:
            b.pin("der", w, y, PATA, nombre, etiqueta)
    grupos_izq = [
        ("J17 · 12 V", [("J17.V", 340, "+12 V"), ("J17.GND", 360, "GND")]),
        ("J16 · 220V IN", [("J16.L", 470, "L"), ("J16.N", 490, "N")]),
        ("J15 · TRIAC OUT_B", [("J15.OUT", 540, "OUT_B · GPIO 14"), ("J15.N", 580, "N")]),
    ]
    for titulo, pines in grupos_izq:
        b.texto(4, pines[0][1] - 11, titulo, 7, True)
        for nombre, y, etiqueta in pines:
            b.pin("izq", 0, y, PATA, nombre, etiqueta)
    return b.definicion()


def modulo(ruta, nombre, w, h, titulo, izq, der, notas=()):
    b = Bloque(ruta, nombre)
    b.rect(0, 0, w, h)
    for i, (s, pt, negrita) in enumerate(titulo):
        b.texto(w / 2, h / 2 - 8 * len(titulo) + 12 + i * 13, s, pt, negrita, alinear="centro")
    for nombre_t, y, etiqueta in izq:
        b.pin("izq", 0, y, PATA, nombre_t, etiqueta)
    for nombre_t, y, etiqueta in der:
        b.pin("der", w, y, PATA, nombre_t, etiqueta)
    for x, y, s, pt in notas:
        b.texto(x, y, s, pt)
    return b


def l298n():
    b = modulo("libreincu/l298n.elmt", "Puente H L298N", 130, 160,
               [("U2", 10, True), ("L298N", 8, False), ("rotación", 7, False)],
               [("GND.L", 20, "GND"), ("IN1", 60, "IN1"), ("IN2", 100, "IN2"), ("ENA", 140, "ENA")],
               [("+12V", 20, "+12 V"), ("GND", 40, "GND"), ("OUT1", 90, "OUT1"), ("OUT2", 150, "OUT2")])
    b.texto(30, 156, "ENA sin jumper", 6)
    return b.definicion()


def ibt2():
    b = modulo("libreincu/ibt2.elmt", "Puente H BTS7960 (módulo IBT-2)", 130, 195,
               [("U3", 10, True), ("BTS7960", 8, False), ("IBT-2", 8, False), ("bomba", 7, False)],
               [("VCC", 20, "VCC"), ("R_EN", 40, "R_EN"), ("L_EN", 60, "L_EN"), ("RPWM", 80, "RPWM"),
                ("LPWM", 120, "LPWM"), ("GND.L", 140, "GND"), ("R_IS", 160, "R_IS"), ("L_IS", 180, "L_IS")],
               [("M+", 20, "M+"), ("M-", 80, "M−"), ("B+", 140, "B+"), ("B-", 160, "B−")])
    for y in (160, 180):  # R_IS y L_IS quedan sin conectar: cruz en la punta
        b.linea(-PATA - 3, y - 3, -PATA + 3, y + 3)
        b.linea(-PATA - 3, y + 3, -PATA + 3, y - 3)
    b.texto(-PATA - 6, 173, "sin conectar", 7, alinear="der")
    return b.definicion()


def bme280():
    b = modulo("libreincu/bme280.elmt", "Sensor BME280", 100, 90,
               [("B3", 10, True), ("BME280", 8, False)],
               [("SDA", 15, "SDA"), ("SCL", 35, "SCL"), ("VIN", 55, "VIN"), ("GND", 75, "GND")], [])
    return b.definicion()


def fuente():
    """Caja de 160 × 90; arriba N, L, −V, +V; a la derecha +V y −V; abajo PE."""
    b = Bloque("libreincu/fuente_12v.elmt", "Fuente switching 12 V 10 A")
    w, h = 160, 90
    b.rect(0, 0, w, h)
    b.linea(0, h, w, 0, grosor="thin")  # convertidor: diagonal con ~ y =
    b.texto(8, 44, "~", 10)
    b.texto(w - 18, h - 8, "=", 10)
    b.texto(w / 2 - 30, 56, "G1", 10, True, alinear="centro")
    b.texto(w / 2 + 28, 48, "12 V 10 A", 7, alinear="centro")
    b.pin("arr", 30, 0, PATA, "N", "N")
    b.pin("arr", 50, 0, PATA, "L", "L")
    b.pin("arr", 110, 0, PATA, "-V.A", "−V")
    b.pin("arr", 130, 0, PATA, "+V.A", "+V")
    b.pin("der", w, 30, PATA, "+V", "+V")
    b.pin("der", w, 50, PATA, "-V", "−V")
    b.pin("abj", 80, h, 10, "PE")
    b.texto(84, h - 4, "⏚", 7)
    return b.definicion()


def bomba():
    b = Bloque("libreincu/bomba_12v.elmt", "Bomba de agua 12 V")
    b.circulo(0, 0, 15)
    b.texto(0, 5, "M", 11, alinear="centro")
    b.texto(0, 13, "=", 6, alinear="centro")
    b.linea(0, -30, 0, -15)
    b.linea(0, 15, 0, 30)
    b.terminal(0, -30, "n", "+")
    b.terminal(0, 30, "s", "-")
    b.texto(4, -19, "+", 7)
    b.texto(4, 25, "−", 7)
    return b.definicion()


def lampara():
    b = Bloque("libreincu/reflector_led.elmt", "Reflector LED 220 V")
    r, cy = 13, 26
    b.circulo(0, cy, r)
    d = r * 0.7071
    b.linea(-d, cy - d, d, cy + d)
    b.linea(-d, cy + d, d, cy - d)
    for x in (-10, 10):
        b.linea(x, 0, x, cy - (r * r - x * x) ** 0.5)
    b.terminal(-10, 0, "n", "L")
    b.terminal(10, 0, "n", "N")
    return b.definicion()


def ventilador():
    b = Bloque("libreincu/ventilador.elmt", "Turbina 220 V")
    r, cy = 15, 30
    b.circulo(0, cy, r)
    b.texto(0, cy + 3, "M", 10, alinear="centro")
    b.texto(0, cy + 12, "~", 7, alinear="centro")
    for x in (-10, 10):
        b.linea(x, 0, x, cy - (r * r - x * x) ** 0.5)
    b.terminal(-10, 0, "n", "N")
    b.terminal(10, 0, "n", "L")
    return b.definicion()


def enchufe():
    """Ficha macho de 3 patas: PE, N y L hacia abajo, a 20 px."""
    b = Bloque("libreincu/enchufe.elmt", "Enchufe macho 10 A 3 patas")
    b.rect(-20, -40, 80, 30)
    b.texto(20, -21, "Enchufe 10 A", 7, alinear="centro")
    for x, nombre in ((0, "PE"), (20, "N"), (40, "L")):
        b.rect(x - 2, -10, 4, 8, relleno="black")
        b.linea(x, -2, x, 20)
        b.terminal(x, 20, "s", nombre)
        b.texto(x + 3, 12, nombre, 6)
    return b.definicion()


def interlock():
    """Conector interlock de 3 contactos: macho (cable de la budinera) a la izquierda, hembra de chasis a la derecha."""
    b = Bloque("libreincu/interlock.elmt", "Conector interlock macho y hembra de chasis")
    for y, nombre in ((0, "L"), (40, "N"), (80, "PE")):
        b.linea(-30, y, -1, y)
        b.linea(-8, y - 1.5, -1, y - 1.5)
        b.linea(-8, y + 1.5, -1, y + 1.5)
        b.arco(2, y, 4, 4, 90, -180)
        b.linea(6, y, 30, y)
        b.terminal(-30, y, "w", "M." + nombre)
        b.terminal(30, y, "e", "H." + nombre)
        b.texto(9, y - 3, nombre, 6)
    return b.definicion()


# ----------------------------------------------------------------------------- folio

def folio():
    s = simbolos()
    hoy = datetime.date.today().strftime("%Y%m%d")
    f = Folio("Esquema eléctrico LibreIncu 150 v3", "Pablo - AlterMundi", hoy, cols=23, filas=10)
    el = f.elemento

    # ---- 220 V: entrada
    X0 = el(s["enchufe"], 110, 110, "X0")
    X0.texto("X0", -56, -36, 8, True)
    PE0 = el(s["tierra"], 60, 175, "PE0")
    PE0.texto("PE", 12, -6, 7)
    Q1 = el(s["dif"], 150, 210, "Q1")
    Q1.texto("Q1", 22, -32, 8, True).texto("Diferencial", 22, -18, 7).texto("2 × 25 A", 22, -7, 7)

    f.conductor(X0, "N", Q1, (-20, -40), AZUL_N, "N")
    f.conductor(X0, "L", Q1, (0, -40), MARRON, "L")
    f.conductor(X0, "PE", PE0, 0, VERDE, "PE", via=[(110, 145), (60, 145)], color2=AMARILLO)

    # ---- térmicas: F1 luz y ventilador, F2 resistencia, F3 electrónica
    XF = {"F1": 250, "F2": 400, "F3": 500}
    TIT = {"F1": ("Luz y ventilador", "1 A"), "F2": ("Resistencia", "5 A"), "F3": ("Electrónica", "1 A")}
    F = {}
    for r, x in XF.items():
        F[r] = el(s["term"], x, 320, r)
        F[r].texto(r, 8, -24, 8, True).texto(TIT[r][1], 8, -10, 7)
        f.texto(x - 50, 236, TIT[r][0], 8, negrita=True)
    q1_l, q1_n = (0, 54), (-20, 54)
    f.conductor(Q1, q1_l, F["F1"], (0, -30), MARRON, "L", via=[(150, 290)], ver_nombre=True)
    f.conductor(F["F1"], (0, -30), F["F2"], (0, -30), MARRON, "L")
    f.conductor(F["F2"], (0, -30), F["F3"], (0, -30), MARRON, "L")

    # ---- F1: turbina M3 y reflector H1 con llave bipolar S3
    M3 = el(s["vent"], 170, 440, "M3")
    M3.texto("M3", -40, 50, 8, True).texto("Turbina 6\"", -40, 64, 7).texto("220 V", -40, 75, 7)
    S3 = el(s["llave"], 300, 470, "S3")
    S3.texto("S3", -78, -26, 8, True).texto("Llave", -78, -12, 7).texto("bipolar", -78, -1, 7)
    H1 = el(s["lampara"], 300, 520, "H1")
    H1.texto("H1", -66, 6, 8, True).texto("Reflector", -66, 20, 7).texto("LED 10 W", -66, 31, 7)
    f.conductor(Q1, q1_n, M3, "N", AZUL_N, "N", via=[(130, 370), (160, 370)], ver_nombre=True)
    f.conductor(F["F1"], (0, 20), M3, "L", MARRON, "L F1", via=[(250, 400), (180, 400)])
    f.conductor(F["F1"], (0, 20), S3, (-10, -30), MARRON, "L F1", via=[(250, 400), (290, 400)])
    f.conductor(M3, "N", S3, (10, -30), AZUL_N, "N", via=[(160, 370), (310, 370)])
    f.conductor(S3, (-10, 10), H1, "L", MARRON, "L luz")
    f.conductor(S3, (10, 10), H1, "N", AZUL_N, "N luz")

    # ---- F3: fuente G1
    G1 = el(s["fuente"], 450, 410, "G1")
    PE1 = el(s["tierra"], 530, 535, "PE1")
    PE1.texto("PE", 12, -6, 7)
    f.conductor(F["F3"], (0, 20), G1, "L", MARRON, "L F3")
    f.conductor(S3, (10, -30), G1, "N", AZUL_N, "N", via=[(310, 370), (480, 370)])
    f.conductor(G1, "PE", PE1, 0, VERDE, "PE", color2=AMARILLO)

    # ---- Olivia
    U1 = el(s["olivia"], 680, 100, "U1")

    # ---- F2: resistencia por el TRIAC de Olivia, interlock X1 y budinera
    f.conductor(F["F2"], (0, 20), U1, "J16.L", MARRON, "L F2", via=[(400, 570)])
    f.conductor(S3, (10, -30), U1, "J16.N", AZUL_N, "N", via=[(310, 370), (380, 370), (380, 590)])
    X1 = el(s["interlock"], 590, 640, "X1")
    X1.texto("X1", -24, 92, 8, True).texto("Interlock", -24, 106, 7)
    F4 = el(s["termo"], 500, 640, "F4", orient=3)
    F4.texto("F4 · KSD301", -32, 8, 7, True).texto("NC 175 °C", -32, 20, 7)
    E1 = el(s["calef"], 440, 660, "E1", orient=1)
    E1.texto("E1", -52, -16, 8, True).texto("200 W", -52, -2, 7).texto("220 V", -52, 9, 7)
    PE2 = el(s["tierra"], 640, 755, "PE2")
    PE2.texto("PE", 12, -6, 7)
    PE3 = el(s["tierra"], 520, 755, "PE3")
    PE3.texto("Budinera", -22, 18, 7)
    PE4 = el(s["tierra"], 430, 755, "PE4")
    PE4.texto("Contraplaca", -30, 18, 7)
    f.conductor(U1, "J15.OUT", X1, "H.L", MARRON, "OUT_B")
    f.conductor(U1, "J15.N", X1, "H.N", AZUL_N, "N")
    f.conductor(X1, "H.PE", PE2, 0, VERDE, "PE", via=[(640, 720)], color2=AMARILLO)
    f.conductor(X1, "M.L", F4, (0, 15), MARRON, "OUT_B")
    f.conductor(F4, (0, -20), E1, (-20, 0), MARRON, "OUT_B")
    f.conductor(E1, (20, 0), X1, "M.N", AZUL_N, "N")
    f.conductor(X1, "M.PE", PE3, 0, VERDE, "PE", via=[(520, 720)], color2=AMARILLO)
    f.conductor(X1, "M.PE", PE4, 0, VERDE, "PE", via=[(430, 720)], color2=AMARILLO)
    f.rect(380, 612, 210, 188)
    f.texto(384, 612, "Budinera (extraíble)", 7, negrita=True)

    # ---- 12 V: fuente → J17, L298N y IBT-2
    f.conductor(G1, "+V", U1, "J17.V", ROJO, "+12 V")
    f.conductor(G1, "-V", U1, "J17.GND", NEGRO, "GND")
    U2 = el(s["l298n"], 1040, 150, "U2")
    U3 = el(s["ibt2"], 1040, 330, "U3")
    X_V, X_G = 1350, 1370  # rieles: +12 V adentro, GND afuera
    f.conductor(G1, "-V.A", U2, "GND", NEGRO, "GND", via=[(560, 50), (X_G, 50), (X_G, 190)], ver_nombre=True,
                texto_en=(940, 36))
    f.conductor(G1, "+V.A", U2, "+12V", ROJO, "+12 V", via=[(580, 70), (X_V, 70), (X_V, 170)], ver_nombre=True,
                texto_en=(940, 72))
    f.conductor(U2, "+12V", U3, "B+", ROJO, "+12 V", via=[(X_V, 170), (X_V, 470)])
    f.conductor(U2, "GND", U3, "B-", NEGRO, "GND", via=[(X_G, 190), (X_G, 490)])

    # ---- J9 → L298N, con los finales de carrera en IN1 e IN2
    S1 = el(s["fin"], 900, 210, "S1", orient=3)
    S1.texto("S1 · Final de carrera A", -20, -35, 7, True).texto("superior, NC", -20, -24, 7)
    S2 = el(s["fin"], 900, 250, "S2", orient=3)
    S2.texto("S2 · Final de carrera B", -20, 6, 7, True).texto("inferior, NC", -20, 17, 7)
    M1 = el(s["motor"], 1250, 270, "M1")
    M1.texto("M1", 20, -24, 8, True).texto("Motorreductor", 20, -10, 7).texto("SP 8-18 12 V", 20, 1, 7) \
      .texto("18 rpm", 20, 12, 7)
    f.conductor(U1, "J9.GND", U2, "GND.L", NEGRO, "GND")
    f.conductor(U1, "J9.2", S1, (0, 21), SENAL, "GPIO 2")
    f.conductor(S1, (0, -21), U2, "IN1", SENAL, "GPIO 2")
    f.conductor(U1, "J9.15", S2, (0, 21), SENAL, "GPIO 15")
    f.conductor(S2, (0, -21), U2, "IN2", SENAL, "GPIO 15")
    f.conductor(U1, "J9.13", U2, "ENA", SENAL, "GPIO 13")
    f.conductor(U2, "OUT1", M1, (0, -30), ROJO, "OUT1")
    f.conductor(U2, "OUT2", M1, (0, 30), NEGRO, "OUT2")

    # ---- J6 → IBT-2, pull-down R1; M+ y M− a la bomba y la electroválvula en paralelo
    R1 = el(s["res"], 940, 440, "R1")
    R1.texto("R1", -42, -14, 8, True).texto("10 kΩ", -42, 0, 7)
    M2 = el(s["bomba"], 1240, 380, "M2")
    M2.texto("M2 · Bomba de agua 12 V", -40, -58, 7, True)
    Y1 = el(s["valv"], 1300, 380, "Y1")
    Y1.texto("Y1 · Electroválvula", -100, 34, 7, True).texto("12 V 1/2\"", -100, 45, 7)
    f.conductor(U1, "J6.VCC", U3, "VCC", NARANJA, "3,3 V")
    f.conductor(U3, "VCC", U3, "R_EN", NARANJA, "3,3 V", via=[(1005, 350), (1005, 370)])
    f.conductor(U3, "R_EN", U3, "L_EN", NARANJA, "3,3 V", via=[(1005, 370), (1005, 390)])
    f.conductor(U1, "J6.HUM", U3, "RPWM", SENAL, "GPIO 17")
    f.conductor(R1, (0, -20), U3, "RPWM", SENAL, "GPIO 17", via=[(940, 410)])
    f.conductor(U1, "J6.GND", U3, "GND.L", NEGRO, "GND")
    f.conductor(R1, (0, 20), U3, "GND.L", NEGRO, "GND", via=[(940, 470)])
    f.conductor(U3, "LPWM", U3, "GND.L", NEGRO, "GND", via=[(1005, 450), (1005, 470)])
    f.conductor(U3, "M+", M2, "+", ROJO, "M+")
    f.conductor(U3, "M-", M2, "-", NEGRO, "M−")
    f.conductor(M2, "+", Y1, "A1", ROJO, "M+", via=[(1300, 350)])
    f.conductor(Y1, "A2", M2, "-", NEGRO, "M−", via=[(1300, 410)])

    # ---- J11 → BME280
    B3 = el(s["bme"], 1040, 545, "B3")
    for pin, pin_b, color, nombre in (("J11.SDA", "SDA", SENAL, "SDA · GPIO 32"), ("J11.SCL", "SCL", SENAL, "SCL · GPIO 33"),
                                      ("J11.VCC", "VIN", NARANJA, "3,3 V"), ("J11.GND", "GND", NEGRO, "GND")):
        f.conductor(U1, pin, B3, pin_b, color, nombre)

    # ---- J5 y J4 → reed A y B
    for rot, j, y, txt in (("B1", "J5", 680, ("B1 · Reed A", "posición superior")),
                           ("B2", "J4", 760, ("B2 · Reed B", "posición inferior"))):
        B = el(s["reed"], 960, y, rot, orient=1)
        B.texto(txt[0], 42, -10, 7, True).texto(txt[1], 42, 1, 7)
        gpio = "GPIO 35" if j == "J5" else "GPIO 34"
        f.conductor(U1, f"{j}.IN", B, (0, 30), SENAL, gpio)
        f.conductor(U1, f"{j}.GND", B, (0, -30), NEGRO, "GND", via=[(990, y + 20)])

    leyenda(f, 1170, 575)
    return f


def leyenda(f, x, y):
    f.texto(x - 4, y - 22, "Colores de los cables", 8, negrita=True)
    filas = [("L, fase 220 V", MARRON, None), ("N, neutro", AZUL_N, None), ("PE, tierra", VERDE, AMARILLO),
             ("+12 V", ROJO, None), ("GND", NEGRO, None), ("3,3 V", NARANJA, None), ("Señal", SENAL, None)]
    for i, (txt, color, color2) in enumerate(filas):
        yy = y + 8 + i * 20
        f.linea(x, yy, x + 40, yy, color, ancho=2)
        if color2:
            f.linea(x, yy, x + 40, yy, color2, estilo="DashLine", ancho=2)
        f.texto(x + 48, yy - 12, txt, 7)


def main():
    f = folio()
    errores = f.verificar()
    if errores:
        print("\n".join(errores), file=sys.stderr)
        sys.exit(1)
    nombres = {"libreincu": "LibreIncu (bloques propios)"}
    escribir(f.proyecto("EsquemaLibreIncu", nombres), SALIDA)
    print(f"{SALIDA.name}: {len(f.elementos)} elementos, {len(f.conductores)} conductores")


if __name__ == "__main__":
    main()
