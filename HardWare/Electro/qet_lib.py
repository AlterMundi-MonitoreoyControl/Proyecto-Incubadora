"""Escritura de proyectos QElectroTech (.qet) desde Python, solo con la biblioteca estándar.

Lo usa esquema_libreincu.py. Coordenadas en px de escena de QET (y hacia abajo).
Las definiciones de elementos se embeben en la colección del proyecto («embed://import/...»).
"""

import uuid
import xml.etree.ElementTree as ET
from pathlib import Path

NS = uuid.UUID("6f1c2a52-6a43-4f4e-9d0b-0c3e3b1a0e11")  # uuid estables entre corridas
ORIENT = {"n": 0, "e": 1, "s": 2, "w": 3}
OFFSET_BORNE = 4  # QET guarda el terminal 4 px hacia adentro del punto de conexión

# Anchos de DejaVu Sans (la fuente «Sans Serif» del flatpak), en milésimas de em.
_ANCHOS = {
    " ": 318, "!": 401, '"': 460, "#": 838, "%": 950, "&": 780, "'": 275, "(": 390, ")": 390,
    "*": 500, "+": 838, ",": 318, "-": 361, ".": 318, "/": 337, ":": 337, ";": 337, "<": 838,
    "=": 838, ">": 838, "?": 531, "@": 1000, "A": 684, "B": 686, "C": 698, "D": 770, "E": 632,
    "F": 575, "G": 775, "H": 752, "I": 295, "J": 295, "K": 656, "L": 557, "M": 863, "N": 748,
    "O": 787, "P": 603, "Q": 787, "R": 695, "S": 635, "T": 611, "U": 732, "V": 684, "W": 989,
    "X": 685, "Y": 611, "Z": 685, "[": 390, "]": 390, "_": 500, "a": 613, "b": 635, "c": 550,
    "d": 635, "e": 615, "f": 352, "g": 635, "h": 634, "i": 278, "j": 278, "k": 579, "l": 278,
    "m": 974, "n": 634, "o": 612, "p": 635, "q": 635, "r": 411, "s": 521, "t": 392, "u": 634,
    "v": 592, "w": 818, "x": 592, "y": 592, "z": 525, "á": 613, "é": 615, "í": 278, "ó": 612,
    "ú": 634, "ñ": 634, "°": 500, "Ω": 764, "θ": 612, "·": 318, "−": 838, "–": 500, "×": 838,
}


def ancho_texto(texto, pt, negrita=False):
    """Ancho aproximado en px de escena (96 ppp) de un texto en DejaVu Sans."""
    em = pt * 96 / 72
    total = sum(_ANCHOS.get(c, 636) for c in texto)
    return total * em / 1000 * (1.08 if negrita else 1.0)


def fuente(pt, negrita=False):
    return f"Sans Serif,{pt},-1,5,{75 if negrita else 50},0,0,0,0,0"


def uid(*partes):
    return "{" + str(uuid.uuid5(NS, "/".join(str(p) for p in partes))) + "}"


def rotar(x, y, o):
    """Rota (x, y) según la orientación de QET: 0 = 0°, 1 = 90° horario, etc."""
    for _ in range(o % 4):
        x, y = -y, x
    return x, y


def _num(v):
    v = round(float(v), 4)
    return str(int(v)) if v == int(v) else str(v)


# --------------------------------------------------------------------------- definiciones

class Definicion:
    """Definición de elemento (.elmt) con sus terminales nombrados."""

    def __init__(self, ruta, raiz):
        self.ruta = ruta  # ruta dentro de la colección embebida, p. ej. «libreincu/olivia.elmt»
        self.raiz = raiz  # <definition>
        self.terminales = []  # [(x, y, orient, nombre)] en el orden del archivo
        for t in raiz.iter("terminal"):
            self.terminales.append((float(t.get("x")), float(t.get("y")), t.get("orientation"), t.get("name") or ""))
        hx, hy = float(raiz.get("hotspot_x")), float(raiz.get("hotspot_y"))
        w, h = float(raiz.get("width")), float(raiz.get("height"))
        self.caja = (-hx, -hy, w - hx, h - hy)

    def terminal(self, clave):
        """clave: nombre del terminal, índice o (x, y)."""
        if isinstance(clave, int):
            return clave
        if isinstance(clave, tuple):
            for i, (x, y, _, _) in enumerate(self.terminales):
                if abs(x - clave[0]) < 0.01 and abs(y - clave[1]) < 0.01:
                    return i
        else:
            for i, t in enumerate(self.terminales):
                if t[3] == clave:
                    return i
        raise KeyError(f"{self.ruta}: no hay terminal {clave!r}")

    @classmethod
    def desde_archivo(cls, ruta_coleccion, archivo):
        raiz = ET.parse(archivo).getroot()
        if raiz.tag != "definition":
            raise ValueError(f"{archivo}: no es una definición de elemento")
        return cls(ruta_coleccion, raiz)


class Bloque:
    """Constructor de definiciones propias: rectángulos con terminales con nombre."""

    def __init__(self, ruta, nombre_es):
        self.ruta = ruta
        self.nombre_es = nombre_es
        self.partes = []
        self.terms = []
        self.xs, self.ys = [], []

    def _ext(self, *pts):
        for x, y in pts:
            self.xs.append(x)
            self.ys.append(y)

    def linea(self, x1, y1, x2, y2, estilo="normal", grosor="normal"):
        self.partes.append(ET.Element("line", {
            "x1": _num(x1), "y1": _num(y1), "x2": _num(x2), "y2": _num(y2),
            "end1": "none", "end2": "none", "length1": "1.5", "length2": "1.5", "antialias": "false",
            "style": f"line-style:{estilo};line-weight:{grosor};filling:none;color:black"}))
        self._ext((x1, y1), (x2, y2))

    def rect(self, x, y, w, h, relleno="none", estilo="normal", grosor="normal"):
        self.partes.append(ET.Element("rect", {
            "x": _num(x), "y": _num(y), "width": _num(w), "height": _num(h), "rx": "0", "ry": "0",
            "antialias": "false",
            "style": f"line-style:{estilo};line-weight:{grosor};filling:{relleno};color:black"}))
        self._ext((x, y), (x + w, y + h))

    def circulo(self, cx, cy, r, relleno="none"):
        self.partes.append(ET.Element("circle", {
            "x": _num(cx - r), "y": _num(cy - r), "diameter": _num(2 * r), "antialias": "true",
            "style": f"line-style:normal;line-weight:normal;filling:{relleno};color:black"}))
        self._ext((cx - r, cy - r), (cx + r, cy + r))

    def arco(self, cx, cy, rx, ry, inicio, angulo):
        self.partes.append(ET.Element("arc", {
            "x": _num(cx - rx), "y": _num(cy - ry), "width": _num(2 * rx), "height": _num(2 * ry),
            "start": _num(inicio), "angle": _num(angulo), "antialias": "true",
            "style": "line-style:normal;line-weight:normal;filling:none;color:black"}))
        self._ext((cx - rx, cy - ry), (cx + rx, cy + ry))

    def poligono(self, pts, cerrado=True, relleno="none"):
        a = {"antialias": "true", "closed": "true" if cerrado else "false",
             "style": f"line-style:normal;line-weight:normal;filling:{relleno};color:black"}
        for i, (x, y) in enumerate(pts, 1):
            a[f"x{i}"], a[f"y{i}"] = _num(x), _num(y)
        self.partes.append(ET.Element("polygon", a))
        self._ext(*pts)

    def texto(self, x, y, s, pt=7, negrita=False, alinear="izq", rot=0):
        """(x, y) es la línea de base; alinear: izq, der o centro."""
        w = ancho_texto(s, pt, negrita)
        if alinear == "der":
            x -= w
        elif alinear == "centro":
            x -= w / 2
        self.partes.append(ET.Element("text", {
            "x": _num(x), "y": _num(y), "text": s, "font": fuente(pt, negrita), "color": "#000000",
            "rotation": _num(rot)}))
        alto = pt * 96 / 72
        if rot == 0:
            self._ext((x, y - alto), (x + w, y + alto * 0.25))
        else:
            self._ext((x - alto, y - w), (x + alto * 0.25, y))

    def terminal(self, x, y, orient, nombre):
        if any(t[3] == nombre for t in self.terms):
            raise ValueError(f"{self.ruta}: terminal repetido {nombre!r}")
        self.terms.append((x, y, orient, nombre))
        self._ext((x, y))

    def pin(self, lado, x0, y0, largo, nombre, etiqueta=None, pt=7, adentro=4):
        """Terminal con patita de «largo» px desde el borde (x0, y0) y etiqueta adentro de la caja."""
        dx, dy, o = {"izq": (-1, 0, "w"), "der": (1, 0, "e"), "arr": (0, -1, "n"), "abj": (0, 1, "s")}[lado]
        x1, y1 = x0 + dx * largo, y0 + dy * largo
        self.linea(x0, y0, x1, y1)
        self.terminal(x1, y1, o, nombre)
        if etiqueta:
            if lado == "izq":
                self.texto(x0 + adentro, y0 + pt * 0.45, etiqueta, pt)
            elif lado == "der":
                self.texto(x0 - adentro, y0 + pt * 0.45, etiqueta, pt, alinear="der")
            elif lado == "arr":
                self.texto(x0, y0 + adentro + pt * 1.2, etiqueta, pt, alinear="centro")
            else:
                self.texto(x0, y0 - adentro, etiqueta, pt, alinear="centro")

    def definicion(self):
        x0 = (min(self.xs) // 10) * 10 - 10
        y0 = (min(self.ys) // 10) * 10 - 10
        x1 = -((-max(self.xs)) // 10) * 10 + 10
        y1 = -((-max(self.ys)) // 10) * 10 + 10
        raiz = ET.Element("definition", {
            "type": "element", "link_type": "simple", "version": "0.90",
            "hotspot_x": _num(-x0), "hotspot_y": _num(-y0), "width": _num(x1 - x0), "height": _num(y1 - y0)})
        ET.SubElement(raiz, "uuid", {"uuid": uid("def", self.ruta)})
        nombres = ET.SubElement(raiz, "names")
        ET.SubElement(nombres, "name", {"lang": "es"}).text = self.nombre_es
        ET.SubElement(raiz, "elementInformations")
        ET.SubElement(raiz, "informations").text = "Dibujo propio para el esquema de la LibreIncu 150 v3 (esquema_libreincu.py)."
        desc = ET.SubElement(raiz, "description")
        desc.extend(self.partes)
        for x, y, o, nombre in self.terms:
            ET.SubElement(desc, "terminal", {"x": _num(x), "y": _num(y), "orientation": o, "name": nombre,
                                             "type": "Generic", "uuid": uid("term", self.ruta, nombre)})
        return Definicion(self.ruta, raiz)


# --------------------------------------------------------------------------- folio

class Elemento:
    def __init__(self, folio, defn, x, y, orient, rotulo):
        self.folio, self.defn, self.x, self.y, self.o = folio, defn, x, y, orient
        self.rotulo = rotulo
        self.uuid = uid("elem", rotulo)
        self.ids = [folio._nuevo_id() for _ in defn.terminales]
        self.textos = []  # (texto, x, y, pt, negrita) relativos al elemento, sin rotar
        self.info = {}

    def punto(self, clave):
        """Punto de conexión (escena) de un terminal."""
        i = self.defn.terminal(clave)
        tx, ty, _, _ = self.defn.terminales[i]
        rx, ry = rotar(tx, ty, self.o)
        return (self.x + rx, self.y + ry)

    def id_terminal(self, clave):
        return self.ids[self.defn.terminal(clave)]

    def caja(self):
        x0, y0, x1, y1 = self.defn.caja
        pts = [rotar(x, y, self.o) for x, y in ((x0, y0), (x1, y0), (x0, y1), (x1, y1))]
        return (self.x + min(p[0] for p in pts), self.y + min(p[1] for p in pts),
                self.x + max(p[0] for p in pts), self.y + max(p[1] for p in pts))

    def texto(self, s, x, y, pt=8, negrita=False, abs_=False):
        """Texto dinámico del elemento. (x, y): esquina superior izquierda; abs_=True: en escena."""
        if abs_:
            x, y = x - self.x, y - self.y
        self.textos.append((s, x, y, pt, negrita))
        return self

    def xml(self):
        e = ET.Element("element", {
            "type": "embed://import/" + self.defn.ruta, "x": _num(self.x), "y": _num(self.y), "z": "10",
            "orientation": str(self.o), "uuid": self.uuid, "prefix": "", "freezeLabel": "false"})
        ts = ET.SubElement(e, "terminals")
        for i, (tx, ty, o, _) in zip(self.ids, self.defn.terminales):
            dx, dy = {"n": (0, 1), "s": (0, -1), "e": (-1, 0), "w": (1, 0)}[o]
            ET.SubElement(ts, "terminal", {"id": str(i), "x": _num(tx + dx * OFFSET_BORNE),
                                           "y": _num(ty + dy * OFFSET_BORNE), "orientation": str(ORIENT[o])})
        ET.SubElement(e, "inputs")
        infos = ET.SubElement(e, "elementInformations")
        for k, v in self.info.items():
            ET.SubElement(infos, "elementInformation", {"name": k, "show": "1"}).text = v
        dts = ET.SubElement(e, "dynamic_texts")
        for n, (s, x, y, pt, negrita) in enumerate(self.textos):
            # rotación inversa para que el texto quede horizontal aunque el elemento esté rotado
            rx, ry = rotar(x, y, -self.o)
            d = ET.SubElement(dts, "dynamic_elmt_text", {
                "x": _num(rx), "y": _num(ry), "rotation": _num(-90 * self.o % 360), "uuid": uid("dt", self.rotulo, n),
                "font": fuente(pt, negrita), "text_from": "UserText", "frame": "false", "text_width": "-1",
                "Halignment": "AlignLeft", "Valignment": "AlignTop", "keep_visual_rotation": "false"})
            ET.SubElement(d, "text").text = s
        ET.SubElement(e, "texts_groups")
        return e


class Folio:
    def __init__(self, titulo, autor, fecha, cols, filas, colsize=60, rowsize=80):
        self.titulo, self.autor, self.fecha = titulo, autor, fecha
        self.cols, self.filas, self.colsize, self.rowsize = cols, filas, colsize, rowsize
        self.defs = {}
        self.elementos = []
        self.conductores = []
        self.textos = []
        self.formas = []
        self._id = 0

    def _nuevo_id(self):
        self._id += 1
        return self._id

    def elemento(self, defn, x, y, rotulo, orient=0):
        if any(e.rotulo == rotulo for e in self.elementos):
            raise ValueError(f"rótulo repetido: {rotulo}")
        self.defs[defn.ruta] = defn
        e = Elemento(self, defn, x, y, orient, rotulo)
        e.info["label"] = rotulo
        self.elementos.append(e)
        return e

    def conductor(self, a, ta, b, tb, color, nombre="", via=(), ver_nombre=False, color2=None, texto_en=None):
        """Conductor de (a, ta) a (b, tb) pasando por los puntos «via» (recorrido ortogonal)."""
        self.conductores.append(dict(a=a, ta=ta, b=b, tb=tb, color=color, nombre=nombre, via=list(via),
                                     ver=ver_nombre, color2=color2, texto_en=texto_en))

    def texto(self, x, y, s, pt=8, negrita=False):
        self.textos.append((x, y, s, pt, negrita))

    def rect(self, x, y, w, h, color="#000000", estilo="DashLine"):
        self.formas.append(("Rectangle", x, y, x + w, y + h, color, estilo))

    def linea(self, x1, y1, x2, y2, color="#000000", estilo="SolidLine", ancho=1):
        self.formas.append(("Line", x1, y1, x2, y2, color, estilo, ancho))

    # ---- recorridos
    def recorrido(self, c):
        p0 = c["a"].punto(c["ta"])
        p1 = c["b"].punto(c["tb"])
        pts = [p0] + [tuple(map(float, v)) for v in c["via"]] + [p1]
        segs = []
        for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
            if abs(x0 - x1) > 0.01 and abs(y0 - y1) > 0.01:
                raise ValueError(f"tramo no ortogonal en {c['a'].rotulo}:{c['ta']} → {c['b'].rotulo}:{c['tb']}: "
                                 f"({x0}, {y0}) → ({x1}, {y1})")
            if abs(x0 - x1) > 0.01:
                segs.append(["horizontal", x1 - x0])
            elif abs(y0 - y1) > 0.01:
                segs.append(["vertical", y1 - y0])
        juntos = []
        for s in segs:  # tramos seguidos en la misma dirección y sentido se unen
            if juntos and juntos[-1][0] == s[0] and juntos[-1][1] * s[1] > 0:
                juntos[-1][1] += s[1]
            else:
                juntos.append(s)
        if len(juntos) == 1:  # QET pide al menos dos tramos: se parte el único en dos
            o, l = juntos[0]
            juntos = [[o, l / 2], [o, l / 2]]
        return pts, juntos

    # ---- verificación
    def verificar(self):
        errores = []
        uuids = {e.uuid: e for e in self.elementos}
        for c in self.conductores:
            for e, t in ((c["a"], c["ta"]), (c["b"], c["tb"])):
                if e.uuid not in uuids:
                    errores.append(f"conductor a un elemento que no está en el folio: {e.rotulo}")
                try:
                    e.defn.terminal(t)
                except KeyError as err:
                    errores.append(str(err))
            try:
                self.recorrido(c)
            except ValueError as err:
                errores.append(str(err))
        return errores

    # ---- XML
    def _diagrama(self):
        alto = self.filas * self.rowsize + 20
        d = ET.Element("diagram", {
            "title": self.titulo, "author": self.autor, "date": self.fecha, "folio": "%id/%total",
            "filename": "", "plant": "", "locmach": "", "indexrev": "", "version": "0.90", "order": "1",
            "cols": str(self.cols), "colsize": str(self.colsize), "rows": str(self.filas),
            "rowsize": str(self.rowsize), "height": str(alto), "displaycols": "true", "displayrows": "true",
            "displayAt": "bottom", "auto_page_num": "", "freezeNewConductor": "false", "freezeNewElement": "false"})
        ET.SubElement(d, "defaultconductor", _props_conductor("", "#000000"))
        els = ET.SubElement(d, "elements")
        for e in self.elementos:
            els.append(e.xml())
        cs = ET.SubElement(d, "conductors")
        for n, c in enumerate(self.conductores):
            pts, segs = self.recorrido(c)
            a = _props_conductor(c["nombre"], c["color"], c["ver"], c["color2"])
            a.update({"x": "0", "y": "0", "terminal1": str(c["a"].id_terminal(c["ta"])),
                      "terminal2": str(c["b"].id_terminal(c["tb"])), "freezeLabel": "false"})
            if c["texto_en"]:
                a["userx"], a["usery"] = _num(c["texto_en"][0]), _num(c["texto_en"][1])
            ce = ET.SubElement(cs, "conductor", a)
            for o, l in segs:
                ET.SubElement(ce, "segment", {"orientation": o, "length": _num(l)})
            ET.SubElement(ce, "sequentialNumbers")
        ins = ET.SubElement(d, "inputs")
        for x, y, s, pt, negrita in self.textos:
            ET.SubElement(ins, "input", {"x": _num(x), "y": _num(y), "rotation": "0", "text": _html(s, pt, negrita),
                                         "font": fuente(pt, negrita)})
        fs = ET.SubElement(d, "shapes")
        for f in self.formas:
            tipo, x1, y1, x2, y2, color, estilo = f[:7]
            ancho = f[7] if len(f) > 7 else 1
            s = ET.SubElement(fs, "shape", {"type": tipo, "x1": _num(x1), "y1": _num(y1), "x2": _num(x2),
                                            "y2": _num(y2), "z": "0", "is_movable": "1", "closed": "0"})
            ET.SubElement(s, "pen", {"style": estilo, "widthF": _num(ancho), "color": color})
            ET.SubElement(s, "brush", {"style": "NoBrush", "color": "#000000"})
        return d

    def proyecto(self, titulo_proyecto, nombres_categorias):
        p = ET.Element("project", {"title": titulo_proyecto, "version": "0.90"})
        ET.SubElement(p, "properties")
        nd = ET.SubElement(p, "newdiagrams")
        ET.SubElement(nd, "border", {"cols": str(self.cols), "colsize": str(self.colsize), "rows": str(self.filas),
                                     "rowsize": str(self.rowsize), "displaycols": "true", "displayrows": "true"})
        ET.SubElement(nd, "inset", {"date": "null", "title": "", "author": "", "folio": "%id/%total",
                                    "filename": "", "plant": "", "locmach": "", "indexrev": "", "version": "",
                                    "auto_page_num": "", "displayAt": "bottom"})
        ET.SubElement(nd, "conductors", _props_conductor("", "#000000"))
        ET.SubElement(nd, "report", {"label": "%f-%l%c"})
        p.append(self._diagrama())
        p.append(_coleccion(self.defs, nombres_categorias))
        return p


def _props_conductor(nombre, color, ver=False, color2=None):
    a = {"type": "multi", "num": nombre, "formula": "", "cable": "", "bus": "", "function": "",
         "tension_protocol": "", "conductor_color": "", "conductor_section": "", "color": color,
         "bicolor": "true" if color2 else "false", "color2": color2 or "#000000", "dash-size": "4",
         "numsize": "7", "condsize": "1", "displaytext": "1" if ver else "0", "onetextperfolio": "0",
         "vertirotatetext": "270", "horizrotatetext": "0", "text_color": "#000000",
         "horizontal-alignment": "AlignBottom", "vertical-alignment": "AlignRight"}
    return a


def _html(s, pt, negrita):
    from html import escape
    lineas = "".join(f'<p style=" margin-top:0px; margin-bottom:0px; margin-left:0px; margin-right:0px; '
                     f'-qt-block-indent:0; text-indent:0px;">{escape(l)}</p>' for l in s.split("\n"))
    peso = 700 if negrita else 400
    return ('<!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 4.0//EN" "http://www.w3.org/TR/REC-html40/strict.dtd">\n'
            '<html><head><meta name="qrichtext" content="1" /><style type="text/css">\n'
            'p, li { white-space: pre-wrap; }\n</style></head>'
            f'<body style=" font-family:\'Sans Serif\'; font-size:{pt}pt; font-weight:{peso}; font-style:normal;">\n'
            f'{lineas}</body></html>')


def _coleccion(defs, nombres):
    col = ET.Element("collection")
    imp = ET.SubElement(col, "category", {"name": "import"})
    _nombres(imp, "Elementos importados")
    cats = {"": imp}
    for ruta in sorted(defs):
        partes = ruta.split("/")
        padre = ""
        for parte in partes[:-1]:
            clave = padre + "/" + parte
            if clave not in cats:
                c = ET.SubElement(cats[padre], "category", {"name": parte})
                _nombres(c, nombres.get(parte, parte))
                cats[clave] = c
            padre = clave
        el = ET.SubElement(cats[padre], "element", {"name": partes[-1]})
        el.append(defs[ruta].raiz)
    return col


def _nombres(cat, nombre):
    ns = ET.SubElement(cat, "names")
    ET.SubElement(ns, "name", {"lang": "es"}).text = nombre


def escribir(proyecto, archivo):
    ET.indent(proyecto, space="    ")
    Path(archivo).write_text(ET.tostring(proyecto, encoding="unicode") + "\n", encoding="utf-8")
