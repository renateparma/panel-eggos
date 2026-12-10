# Copia las definiciones de herramientas (herramientas_arnes.json) y las instrucciones (../../eggo-arnes.txt)
# dentro de Panel/Arnes.m como literales de Objective-C, entre los marcadores >>> / <<<.
# Así la app y el simulador (simula_arnes.py) usan exactamente el mismo texto.
# Uso: python genera_literales.py
import json, os, re, sys

aqui = os.path.dirname(os.path.abspath(__file__))
ARNES_M = os.path.join(aqui, '..', 'Panel', 'Arnes.m')
HERR = os.path.join(aqui, 'herramientas_arnes.json')
INSTR = os.path.join(aqui, '..', '..', 'eggo-arnes.txt')

BARRA = chr(92)
COMILLA = chr(34)


def literal(nombre, texto):
    """static NSString * const NOMBRE = @"linea1\\n" @"linea2"; (una cadena por línea de texto)"""
    lineas = texto.split('\n')
    trozos = []
    for i, l in enumerate(lineas):
        fin = BARRA + 'n' if i < len(lineas) - 1 else ''
        e = l.replace(BARRA, BARRA + BARRA).replace(COMILLA, BARRA + COMILLA)
        trozos.append('@' + COMILLA + e + fin + COMILLA)
    return 'static NSString * const %s = %s;' % (nombre, '\n    '.join(trozos))


def reemplaza(src, marca, nombre, texto):
    pat = re.compile(r'(/\* >>> %s[^\n]*\*/\n).*?(/\* <<< %s \*/)' % (marca, marca), re.S)
    if not pat.search(src):
        sys.exit('no encuentro el marcador ' + marca)
    return pat.sub(lambda m: m.group(1) + literal(nombre, texto) + '\n' + m.group(2), src, count=1)


def main():
    herr = json.load(open(HERR, encoding='utf-8'))
    lineas = ['[']
    for i, h in enumerate(herr):
        lineas.append(json.dumps(h, ensure_ascii=False, separators=(',', ':')) + (',' if i < len(herr) - 1 else ''))
    lineas.append(']')
    instr = open(INSTR, encoding='utf-8').read().rstrip('\n') + '\n'
    src = open(ARNES_M, encoding='utf-8').read()
    src = reemplaza(src, 'HERRAMIENTAS', 'ARNES_HERRAMIENTAS_JSON', '\n'.join(lineas))
    src = reemplaza(src, 'INSTRUCCIONES', 'ARNES_INSTRUCCIONES', instr)
    open(ARNES_M, 'w', encoding='utf-8', newline='\n').write(src)
    print('Arnes.m actualizado:', len(herr), 'herramientas,', len(instr), 'caracteres de instrucciones')


if __name__ == '__main__':
    main()
