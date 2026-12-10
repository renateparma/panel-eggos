# Simulador del nano-arnés de Egos (Panel/Arnes.m): MISMO ciclo, MISMAS herramientas e instrucciones.
#
# - Las definiciones de herramientas y las instrucciones se leen de Panel/Arnes.m (los literales que la
#   app tiene incrustados) y se comprueba que las instrucciones sean idénticas a panel/eggo-arnes.txt.
# - El modelo es el API real https://eggclaw.cl/panel-llm/ y buscar_titulo es real (Cinemeta).
# - La tele es SIMULADA (respuestas de mentira coherentes de /pantalla, /serie, /tapon, /tecla...).
# - Nunca toca la tele ni el iPad.
#
# Uso:  python simula_arnes.py            (los 4 pedidos de prueba)
#       python simula_arnes.py "pon ..."  (un pedido suelto, con la tele apagada)
import ast, json, os, re, sys, urllib.request, urllib.parse, urllib.error

sys.stdout.reconfigure(encoding='utf-8')
AQUI = os.path.dirname(os.path.abspath(__file__))
ARNES_M = os.path.join(AQUI, '..', 'Panel', 'Arnes.m')
TXT = os.path.join(AQUI, '..', '..', 'eggo-arnes.txt')

URL = 'https://eggclaw.cl/panel-llm/'
MODELO = 'gpt-4o-mini'
UA = 'Mozilla/5.0'
VUELTAS_MAX = 12
HISTORIAL_MAX = 16
PANTALLA_MAX = 6000
RESULTADO_MAX = 3000
TOKENS = 500


# ---------- literales de Arnes.m ----------
def literal_de_arnes(nombre):
    src = open(ARNES_M, encoding='utf-8').read()
    m = re.search(r'static NSString \* const %s = (.*?);\n/\* <<<' % nombre, src, re.S)
    if not m:
        sys.exit('no encuentro %s en Arnes.m' % nombre)
    trozos = re.findall(r'@"((?:[^"\\]|\\.)*)"', m.group(1))
    return ''.join(ast.literal_eval('"' + t + '"') for t in trozos)


HERRAMIENTAS = json.loads(literal_de_arnes('ARNES_HERRAMIENTAS_JSON'))
INSTRUCCIONES = literal_de_arnes('ARNES_INSTRUCCIONES')
TXT_INSTR = open(TXT, encoding='utf-8').read().rstrip('\n') + '\n'
if INSTRUCCIONES != TXT_INSTR:
    print('AVISO: las instrucciones de Arnes.m NO coinciden con eggo-arnes.txt: corre genera_literales.py')


# ---------- tele simulada ----------
ENLACES = [
    ('Torrentio 4K HDR HEVC x265 REMUX 38.2 GB semillas 41 ThePirateBay', 640, 250),
    ('Torrentio 1080p x265 10bit BluRay 6.1 GB semillas 96 RARBG', 640, 330),
    ('Torrentio 720p x264 BluRay 1.4 GB semillas 312 YTS', 640, 410),
    ('Torrentio Complete Season 4 720p pack 15 GB semillas 88 EZTV', 640, 490),
    ('Torrentio 1080p AV1 2.2 GB semillas 20 Nyaa', 640, 570),
]


class Tele:
    def __init__(self, reproduciendo=False):
        self.pagina = 'inicio'
        self.titulo = ''
        self.sel = None          # índice del enlace seleccionado
        self.foco = 0
        self.cargando = 0        # miradas que faltan para que suene
        self.estado = None       # None | sonando | pausa
        self.reproducido = None
        if reproduciendo:
            self.pagina = 'video'
            self.estado = 'sonando'
            self.titulo = 'Game of Thrones, Oathkeeper'

    def get(self, ruta):
        q = urllib.parse.urlparse(ruta)
        p = urllib.parse.parse_qs(q.query)
        if q.path == '/pantalla':
            return self.pantalla()
        if q.path == '/serie':
            self.pagina = 'enlaces'
            self.titulo = 'Game of Thrones, S%sE%s' % (p.get('t', ['?'])[0], p.get('c', ['?'])[0])
            self.sel = None
            self.foco = 0
            return '{"ok":true,"abierto":"stremio"}'
        if q.path == '/tapon':
            if self.pagina == 'enlaces':
                x, y = int(p['x'][0]), int(p['y'][0])
                for i, (t, ex, ey) in enumerate(ENLACES):
                    if abs(ex - x) < 300 and abs(ey - y) < 38:
                        self.sel = i
                        self.foco = i
            return '{"ok":true}'
        if q.path == '/tecla':
            k = int(p['k'][0])
            if k in (66, 23) and self.pagina == 'enlaces':
                i = self.sel if self.sel is not None else self.foco
                self.reproducido = ENLACES[i][0]
                self.pagina = 'video'
                self.titulo = 'Game of Thrones, Oathkeeper'
                self.estado = 'sonando'
                self.cargando = 1
            elif k == 127 and self.estado:
                self.estado = 'pausa'
            elif k in (126, 85) and self.estado:
                self.estado = 'sonando'
            return '{"ok":true}'
        if q.path == '/abrir':
            self.pagina = 'inicio-app'
            return '{"ok":true}'
        if q.path == '/buscar':
            self.pagina = 'youtube'
            return '{"ok":true}'
        return '{"ok":false,"e":"ruta desconocida"}'

    def pantalla(self):
        d = {'ok': True, 'app': 'com.android.tv.launcher', 'suena': [], 'foco': None, 'elementos': [], 'via': 'accesibilidad'}
        if self.pagina == 'enlaces':
            d['app'] = 'com.stremio.one'
            d['elementos'] = [{'t': self.titulo + ' - Enlaces', 'x': 640, 'y': 120, 'clic': False, 'foco': False}]
            for i, (t, x, y) in enumerate(ENLACES):
                d['elementos'].append({'t': t, 'x': x, 'y': y, 'clic': True, 'foco': i == self.foco})
            d['foco'] = {'t': ENLACES[self.foco][0], 'x': ENLACES[self.foco][1], 'y': ENLACES[self.foco][2]}
        elif self.pagina == 'video':
            d['app'] = 'com.stremio.one'
            if self.cargando > 0:
                self.cargando -= 1
                d['elementos'] = [{'t': 'Cargando...', 'x': 640, 'y': 360, 'clic': False, 'foco': False}]
            else:
                d['suena'] = [{'paquete': 'com.stremio.one', 'titulo': self.titulo, 'estado': self.estado, 'segundo': 12 if self.estado == 'sonando' else 479}]
        elif self.pagina in ('inicio-app', 'youtube'):
            d['app'] = 'com.google.android.youtube.tv'
        return json.dumps(d, ensure_ascii=False, separators=(',', ':'))


# ---------- arnés (mismo ciclo que Arnes.m) ----------
def cod(s):
    return urllib.parse.quote(s, safe='')


def http_json(url, cuerpo=None, espera=45):
    datos = json.dumps(cuerpo, ensure_ascii=False).encode('utf-8') if cuerpo is not None else None
    r = urllib.request.Request(url, data=datos, headers={'Content-Type': 'application/json', 'User-Agent': UA})
    with urllib.request.urlopen(r, timeout=espera) as f:
        return f.status, json.loads(f.read().decode('utf-8'))


class Arnes:
    def __init__(self, tele, memoria):
        self.tele = tele
        self.memoria = memoria
        self.historial = []
        self.traza = []

    def err(self, m):
        return json.dumps({'error': m}, ensure_ascii=False)

    def herramienta(self, nombre, a):
        t = self.tele
        if nombre == 'tele_ver':
            return t.get('/pantalla')
        if nombre == 'buscar_titulo':
            n, tipo = str(a.get('nombre', '')).strip(), str(a.get('tipo', ''))
            if not n:
                return self.err('falta el nombre a buscar')
            if tipo not in ('series', 'movie'):
                return self.err('tipo debe ser series o movie')
            try:
                _, j = http_json('https://v3-cinemeta.strem.io/catalog/%s/top/search=%s.json' % (tipo, cod(n)), None, 15)
            except Exception:
                return self.err('no pude consultar el catálogo de títulos')
            lista = [{'id': m['id'], 'nombre': m.get('name', ''), 'anio': str(m.get('releaseInfo', ''))}
                     for m in j.get('metas', []) if re.match(r'^tt\d+$', str(m.get('id', '')))][:5]
            return json.dumps({'resultados': lista} if lista else {'resultados': [], 'nota': 'sin resultados para ese nombre'}, ensure_ascii=False, separators=(',', ':'))
        if nombre == 'tele_poner':
            imdb, tipo = str(a.get('imdb', '')), str(a.get('tipo', ''))
            if not re.match(r'^tt\d+$', imdb):
                return self.err('imdb inválido: usa el id tt... que dio buscar_titulo')
            ruta = '/serie?imdb=' + imdb
            if a.get('temporada') not in (None, ''):
                ruta += '&t=%d' % int(a['temporada'])
            if a.get('capitulo') not in (None, ''):
                ruta += '&c=%d' % int(a['capitulo'])
            if tipo == 'movie':
                ruta += '&tipo=movie'
            return t.get(ruta)
        if nombre == 'tele_tocar':
            try:
                x, y = int(a['x']), int(a['y'])
            except Exception:
                return self.err('x e y deben ser números de la pantalla (los de tele_ver)')
            return t.get('/tapon?x=%d&y=%d' % (x, y))
        if nombre == 'tele_tecla':
            teclas = {'ok': 23, 'enter': 66, 'arriba': 19, 'abajo': 20, 'izquierda': 21, 'derecha': 22, 'atras': 4, 'home': 3,
                      'play': 126, 'pausa': 127, 'vol_mas': 24, 'vol_menos': 25, 'mute': 164}
            k = teclas.get(str(a.get('tecla', '')))
            return t.get('/tecla?k=%d' % k) if k else self.err('tecla desconocida')
        if nombre == 'tele_abrir_app':
            apps = {'stremio': 'com.stremio.one', 'youtube': 'com.google.android.youtube.tv', 'netflix': 'com.netflix.mediaclient'}
            p = apps.get(str(a.get('app', '')))
            return t.get('/abrir?paquete=' + p) if p else self.err('app desconocida (stremio, youtube o netflix)')
        if nombre == 'tele_buscar_youtube':
            q = str(a.get('texto', '')).strip()[:120]
            return t.get('/buscar?q=' + cod(q)) if q else self.err('falta el texto a buscar')
        if nombre == 'esperar':
            return '{"ok":true}'   # en la simulación no se duerme de verdad
        if nombre == 'recordar':
            clave, valor = str(a.get('clave', '')).strip(), str(a.get('valor', '')).strip()
            if not clave or len(clave) > 80 or len(valor) > 200:
                return self.err('clave vacía o demasiado larga, o valor de más de 200 caracteres')
            if '/' in clave:
                g, s = [x.strip() for x in clave.split('/', 1)]
                if not g or not s:
                    return self.err('la clave debe ser grupo/nombre')
                grupo = self.memoria.setdefault(g, {})
                if valor:
                    grupo[s] = valor
                else:
                    grupo.pop(s, None)
                if not grupo:
                    self.memoria.pop(g, None)
            elif valor:
                self.memoria[clave] = valor
            else:
                self.memoria.pop(clave, None)
            return json.dumps({'ok': True, 'memoria': self.memoria}, ensure_ascii=False, separators=(',', ':'))
        if nombre == 'memoria':
            return json.dumps(self.memoria, ensure_ascii=False, separators=(',', ':'))
        return self.err('herramienta desconocida: ' + nombre)

    def sistema(self):
        return '%s\n\nMEMORIA ACTUAL DE LA CASA (lo que recordaste antes): %s' % (
            INSTRUCCIONES, json.dumps(self.memoria, ensure_ascii=False, separators=(',', ':')))

    def pedir(self, texto):
        msgs = [{'role': 'system', 'content': self.sistema()}] + list(self.historial) + [{'role': 'user', 'content': texto}]
        idx_ver = []
        self.traza = []
        for n in range(VUELTAS_MAX):
            cuerpo = {'model': MODELO, 'max_tokens': TOKENS, 'messages': msgs, 'tools': HERRAMIENTAS}
            if len(json.dumps(cuerpo, ensure_ascii=False).encode('utf-8')) > 1000000:
                return 'ERROR: pedido demasiado grande'
            try:
                st, j = http_json(URL, cuerpo)
            except urllib.error.HTTPError as e:
                return 'ERROR: el cerebro respondió %s %s' % (e.code, e.read()[:200])
            except Exception as e:
                return 'ERROR: %s' % e
            m = j['choices'][0]['message']
            pedidas = m.get('tool_calls') or []
            if pedidas:
                llamadas = [{'id': tc['id'], 'type': 'function', 'function': {'name': tc['function']['name'], 'arguments': tc['function'].get('arguments') or '{}'}} for tc in pedidas]
                msgs.append({'role': 'assistant', 'content': (m.get('content') or None), 'tool_calls': llamadas})
                for tc in llamadas:
                    nombre = tc['function']['name']
                    try:
                        a = json.loads(tc['function']['arguments'])
                        if not isinstance(a, dict):
                            a = {}
                    except Exception:
                        a = {}
                    res = self.herramienta(nombre, a)
                    self.traza.append((nombre, a, res))
                    es_ver = nombre == 'tele_ver'
                    res = res[:PANTALLA_MAX if es_ver else RESULTADO_MAX] or '{}'
                    if es_ver:
                        for k in idx_ver:
                            msgs[k] = {'role': 'tool', 'tool_call_id': msgs[k]['tool_call_id'], 'content': '(pantalla de antes, omitida)'}
                        idx_ver = []
                    msgs.append({'role': 'tool', 'tool_call_id': tc['id'], 'content': res})
                    if es_ver:
                        idx_ver.append(len(msgs) - 1)
                continue
            texto = (m.get('content') or '').strip()
            if not texto:
                return 'ERROR: el cerebro se quedó en blanco'
            self.historial += [{'role': 'user', 'content': texto_usuario_actual(msgs)}, {'role': 'assistant', 'content': texto[:1500]}]
            self.historial = self.historial[-HISTORIAL_MAX:]
            return texto
        return 'ERROR: tope de %d vueltas' % VUELTAS_MAX


def texto_usuario_actual(msgs):
    for m in reversed(msgs):
        if m['role'] == 'user':
            return m['content']
    return ''


def corre(texto, tele, memoria, titulo=''):
    ar = Arnes(tele, memoria)
    print('=' * 72)
    print('PEDIDO: %s' % texto)
    final = ar.pedir(texto)
    for i, (n, a, r) in enumerate(ar.traza, 1):
        arg = json.dumps(a, ensure_ascii=False, separators=(',', ':'))
        print('  %2d. %s(%s)  ->  %s' % (i, n, arg, r.replace('\n', ' ')[:110]))
    print('  secuencia: ' + (' > '.join(n for n, _, _ in ar.traza) or '(ninguna herramienta)'))
    print('  EGOS DICE: ' + final)
    return ar, final


def main():
    if len(sys.argv) > 1:
        corre(' '.join(sys.argv[1:]), Tele(), {'series': {'Game of Thrones': 'T4 C3'}})
        return
    mem0 = lambda: {'series': {'Game of Thrones': 'T4 C3'}}
    tele1 = Tele()
    ar1, _ = corre('pon game of thrones temporada 4 capítulo 4', tele1, mem0())
    print('  [tele simulada] reproduce: %s | estado: %s | memoria: %s' % (tele1.reproducido, tele1.estado, json.dumps(ar1.memoria, ensure_ascii=False)))
    corre('pon dexter', Tele(), mem0())
    tele3 = Tele(reproduciendo=True)
    corre('pausa', tele3, mem0())
    print('  [tele simulada] estado: %s' % tele3.estado)
    corre('prende la luz', Tele(), mem0())


if __name__ == '__main__':
    main()
