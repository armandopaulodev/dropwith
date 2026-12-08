#!/usr/bin/env python3
"""Gera os recursos de design das duas apps a partir de design/.

  design/tokens.json  -> lib/src/ui/tokens.dart
                         desktop/Dropwith.Desktop/Tokens.axaml
  design/icons/*.svg  -> geometrias em Tokens.axaml (icones Lucide)

Correr a partir da raiz do repositorio:  python3 tools/design.py
(A app Flutter usa os mesmos icones pelo pacote lucide_icons_flutter.)
"""
import json
import pathlib
import re
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parent.parent
tokens = json.loads((ROOT / "design/tokens.json").read_text())
NOTE = "GERADO por tools/design.py a partir de design/tokens.json. Nao editar."


def argb(value):
    """#RRGGBB ou #AARRGGBB -> AARRGGBB."""
    value = value.lstrip("#").upper()
    return value if len(value) == 8 else "FF" + value


def pascal(name):
    return name[0].upper() + name[1:]


# ------------------------------------------------------------------ Flutter
def dart():
    out = [f"// {NOTE}", "import 'dart:ui';", ""]
    out.append("/// Cores de um tema (escuro ou claro).")
    out.append("class DwColors {")
    out.append("  const DwColors({")
    for key in tokens["dark"]:
        out.append(f"    required this.{key},")
    out.append("  });")
    out.append("")
    for key in tokens["dark"]:
        out.append(f"  final Color {key};")
    out.append("")
    for theme in ("dark", "light"):
        out.append(f"  static const {theme} = DwColors(")
        for key, value in tokens[theme].items():
            out.append(f"    {key}: Color(0x{argb(value)}),")
        out.append("  );")
    out.append("}")
    out.append("")
    out.append("abstract final class DwRadius {")
    for key, value in tokens["radius"].items():
        out.append(f"  static const double {key} = {value};")
    out.append("}")
    out.append("")
    out.append("abstract final class DwMotion {")
    for key, value in tokens["motion"].items():
        out.append(f"  static const {key} = Duration(milliseconds: {value});")
    out.append("}")
    (ROOT / "lib/src/ui/tokens.dart").write_text("\n".join(out) + "\n")


# ------------------------------------------------------------------ desktop
def num(value):
    return format(float(value), "g")


def element_path(el):
    tag = el.tag.split("}")[-1]
    a = el.attrib
    if tag == "path":
        return absolute_start(a["d"])
    if tag == "line":
        return f"M{a['x1']} {a['y1']}L{a['x2']} {a['y2']}"
    if tag in ("polyline", "polygon"):
        points = re.split(r"[ ,]+", a["points"].strip())
        pairs = [f"{points[i]} {points[i + 1]}" for i in range(0, len(points), 2)]
        return "M" + "L".join(pairs) + ("Z" if tag == "polygon" else "")
    if tag in ("circle", "ellipse"):
        cx, cy = float(a["cx"]), float(a["cy"])
        rx = float(a.get("r", a.get("rx", 0)))
        ry = float(a.get("r", a.get("ry", 0)))
        return (f"M{num(cx - rx)} {num(cy)}"
                f"A{num(rx)} {num(ry)} 0 1 0 {num(cx + rx)} {num(cy)}"
                f"A{num(rx)} {num(ry)} 0 1 0 {num(cx - rx)} {num(cy)}Z")
    if tag == "rect":
        x, y = float(a.get("x", 0)), float(a.get("y", 0))
        w, h = float(a["width"]), float(a["height"])
        rx = float(a.get("rx", a.get("ry", 0)))
        ry = float(a.get("ry", a.get("rx", 0)))
        if rx == 0 and ry == 0:
            return f"M{num(x)} {num(y)}H{num(x + w)}V{num(y + h)}H{num(x)}Z"
        return (f"M{num(x + rx)} {num(y)}H{num(x + w - rx)}"
                f"A{num(rx)} {num(ry)} 0 0 1 {num(x + w)} {num(y + ry)}"
                f"V{num(y + h - ry)}"
                f"A{num(rx)} {num(ry)} 0 0 1 {num(x + w - rx)} {num(y + h)}"
                f"H{num(x + rx)}"
                f"A{num(rx)} {num(ry)} 0 0 1 {num(x)} {num(y + h - ry)}"
                f"V{num(y + ry)}"
                f"A{num(rx)} {num(ry)} 0 0 1 {num(x + rx)} {num(y)}Z")
    raise ValueError(f"elemento SVG nao suportado: {tag}")


def absolute_start(d):
    """Um 'm' inicial e relativo ao fim do caminho anterior quando varios
    caminhos se juntam numa so geometria; passa a absoluto (como seria no
    seu proprio elemento) e os pares seguintes ficam 'l' relativos."""
    d = d.strip()
    if not d.startswith("m"):
        return d
    match = re.match(r"m((?:\s*,?\s*[-+]?(?:\d*\.\d+|\d+\.?)(?:e[-+]?\d+)?)+)", d)
    numbers = re.findall(r"[-+]?(?:\d*\.\d+|\d+\.?)(?:e[-+]?\d+)?", match.group(1))
    rest = d[match.end():]
    out = f"M{numbers[0]} {numbers[1]}"
    if len(numbers) > 2:
        out += "l" + " ".join(numbers[2:])
    return out + rest


def icon_key(name):
    return "Icon" + "".join(part.capitalize() for part in name.split("-"))


def axaml():
    out = [
        f"<!-- {NOTE} -->",
        '<ResourceDictionary xmlns="https://github.com/avaloniaui"',
        '                    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">',
        "    <ResourceDictionary.ThemeDictionaries>",
    ]
    for theme in ("dark", "light"):
        out.append(f'        <ResourceDictionary x:Key="{pascal(theme)}">')
        for key, value in tokens[theme].items():
            out.append(f'            <SolidColorBrush x:Key="Dw{pascal(key)}" Color="#{argb(value)}" />')
        out.append("        </ResourceDictionary>")
    out.append("    </ResourceDictionary.ThemeDictionaries>")
    for key, value in tokens["radius"].items():
        out.append(f'    <CornerRadius x:Key="DwRadius{pascal(key)}">{value}</CornerRadius>')
    out.append("    <!-- Icones Lucide (design/icons), grelha de 24, so traco. -->")
    for svg in sorted((ROOT / "design/icons").glob("*.svg")):
        paths = " ".join(element_path(el) for el in ET.parse(svg).getroot())
        out.append(f'    <StreamGeometry x:Key="{icon_key(svg.stem)}">{paths}</StreamGeometry>')
    mark = (ROOT / "design/github-mark.path").read_text().strip()
    out.append("    <!-- Marca do GitHub (preenchida, nao e traco). -->")
    out.append(f'    <StreamGeometry x:Key="MarkGithub">{mark}</StreamGeometry>')
    out.append("</ResourceDictionary>")
    (ROOT / "desktop/Dropwith.Desktop/Tokens.axaml").write_text("\n".join(out) + "\n")


dart()
axaml()
print("lib/src/ui/tokens.dart")
print("desktop/Dropwith.Desktop/Tokens.axaml")
