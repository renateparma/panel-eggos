#import "Arnes.h"
#import <UIKit/UIKit.h>

/* ---------- Constantes fáciles de cambiar ---------- */

static NSString * const ARNES_URL = @"https://eggclaw.cl/panel-llm/";
static NSString * const ARNES_URL_INSTRUCCIONES = @"https://eggclaw.cl/panel/eggo-arnes.txt";
static NSString * const ARNES_MODELO = @"gpt-4o-mini";   /* se puede cambiar con {"modelo":"..."} en arnes.json */
static NSString * const ARNES_USER_AGENT = @"Mozilla/5.0 (iPad; CPU OS 12_5_8 like Mac OS X) eggOS";
static NSString * const ARNES_CARPETA = @"/var/mobile/eggo";   /* si no se puede escribir ahí, Documents de la app */
static NSString * const ARNES_ARCHIVO_AJUSTES = @"arnes.json";
static NSString * const ARNES_ARCHIVO_MEMORIA = @"memoria.json";
static NSString * const ARNES_ARCHIVO_HISTORIAL = @"historial.json";   /* conversación guardada, misma carpeta que la memoria */
static NSString * const ARNES_ARCHIVO_CACHE = @"arnes-instrucciones.txt";
static NSString * const ARNES_CINEMETA = @"https://v3-cinemeta.strem.io/catalog";

static const int ARNES_VUELTAS_MAX = 12;                    /* pedidos al modelo por conversación */
static const NSTimeInterval ARNES_ESPERA_PEDIDO = 45.0;     /* por pedido al modelo */
static const NSTimeInterval ARNES_ESPERA_HERRAMIENTA = 20.0;/* por herramienta */
static const NSUInteger ARNES_TOPE_CUERPO = 1000000;        /* el servidor corta en 1 MB */
static const NSUInteger ARNES_HISTORIAL_MAX = 16;           /* 8 intercambios usuario/asistente que se le mandan al modelo */
static const NSUInteger ARNES_HISTORIAL_DISCO_MAX = 40;     /* mensajes que se guardan en disco (20 intercambios) */
static const NSTimeInterval ARNES_HISTORIAL_VIEJO = 3.0 * 3600.0;   /* más de 3 horas = conversación vieja */
static const NSUInteger ARNES_PANTALLA_MAX = 6000;          /* texto de /pantalla que se le pasa al modelo */
static const NSUInteger ARNES_RESULTADO_MAX = 3000;         /* cualquier otro resultado de herramienta */
static const NSUInteger ARNES_MEMORIA_MAX = 8000;
static const NSInteger ARNES_TOKENS = 500;

/* >>> HERRAMIENTAS (generado por pruebas/genera_literales.py desde pruebas/herramientas_arnes.json; no editar a mano) */
static NSString * const ARNES_HERRAMIENTAS_JSON = @"[\n"
    @"{\"type\":\"function\",\"function\":{\"name\":\"tele_ver\",\"description\":\"Mira la tele ahora. Devuelve la app al frente, lo que suena (titulo, estado sonando o pausa, segundo) y los elementos en pantalla con su centro x,y (clic = se puede tocar, foco = seleccionado). Usala antes de tocar algo y antes de decir que esta lista una serie.\",\"parameters\":{\"type\":\"object\",\"properties\":{}}}},\n"
    @"{\"type\":\"function\",\"function\":{\"name\":\"buscar_titulo\",\"description\":\"Busca una serie o pelicula por nombre en el catalogo de Stremio. Devuelve hasta 5 resultados con id (IMDb tt...), nombre y anio. Siempre se usa antes de tele_poner.\",\"parameters\":{\"type\":\"object\",\"properties\":{\"nombre\":{\"type\":\"string\",\"description\":\"Nombre del titulo, tal como lo dijeron\"},\"tipo\":{\"type\":\"string\",\"enum\":[\"series\",\"movie\"],\"description\":\"series para series, movie para peliculas\"}},\"required\":[\"nombre\",\"tipo\"]}}},\n"
    @"{\"type\":\"function\",\"function\":{\"name\":\"tele_poner\",\"description\":\"Abre Stremio en la pagina de enlaces de ese capitulo (o de la pelicula). No reproduce nada todavia: despues hay que mirar con tele_ver, tocar un enlace y apretar enter.\",\"parameters\":{\"type\":\"object\",\"properties\":{\"imdb\":{\"type\":\"string\",\"description\":\"Id IMDb que dio buscar_titulo, por ejemplo tt0944947\"},\"tipo\":{\"type\":\"string\",\"enum\":[\"series\",\"movie\"]},\"temporada\":{\"type\":\"integer\",\"description\":\"Numero de temporada (solo series)\"},\"capitulo\":{\"type\":\"integer\",\"description\":\"Numero de capitulo (solo series)\"}},\"required\":[\"imdb\",\"tipo\"]}}},\n"
    @"{\"type\":\"function\",\"function\":{\"name\":\"tele_tocar\",\"description\":\"Toca la pantalla de la tele en las coordenadas x,y (las que vienen en tele_ver). Tocar un enlace solo lo selecciona; para reproducirlo hay que apretar enter.\",\"parameters\":{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"integer\"},\"y\":{\"type\":\"integer\"}},\"required\":[\"x\",\"y\"]}}},\n"
    @"{\"type\":\"function\",\"function\":{\"name\":\"tele_tecla\",\"description\":\"Aprieta una tecla del control remoto de la tele.\",\"parameters\":{\"type\":\"object\",\"properties\":{\"tecla\":{\"type\":\"string\",\"enum\":[\"ok\",\"enter\",\"arriba\",\"abajo\",\"izquierda\",\"derecha\",\"atras\",\"home\",\"play\",\"pausa\",\"vol_mas\",\"vol_menos\",\"mute\"]}},\"required\":[\"tecla\"]}}},\n"
    @"{\"type\":\"function\",\"function\":{\"name\":\"tele_abrir_app\",\"description\":\"Abre una aplicacion de la tele.\",\"parameters\":{\"type\":\"object\",\"properties\":{\"app\":{\"type\":\"string\",\"enum\":[\"stremio\",\"youtube\",\"netflix\"]}},\"required\":[\"app\"]}}},\n"
    @"{\"type\":\"function\",\"function\":{\"name\":\"tele_buscar_youtube\",\"description\":\"Busca un texto en YouTube en la tele (musica, videos, tutoriales). NO sirve para series ni peliculas.\",\"parameters\":{\"type\":\"object\",\"properties\":{\"texto\":{\"type\":\"string\"}},\"required\":[\"texto\"]}}},\n"
    @"{\"type\":\"function\",\"function\":{\"name\":\"esperar\",\"description\":\"Espera unos segundos (por ejemplo a que cargue un video) antes de volver a mirar la tele.\",\"parameters\":{\"type\":\"object\",\"properties\":{\"segundos\":{\"type\":\"integer\",\"description\":\"Entre 1 y 10\"}},\"required\":[\"segundos\"]}}},\n"
    @"{\"type\":\"function\",\"function\":{\"name\":\"recordar\",\"description\":\"Guarda algo en la memoria de la casa. Para agrupar usa clave con barra, por ejemplo clave series/Game of Thrones y valor T4 C4. Un valor vacio borra la clave.\",\"parameters\":{\"type\":\"object\",\"properties\":{\"clave\":{\"type\":\"string\"},\"valor\":{\"type\":\"string\"}},\"required\":[\"clave\",\"valor\"]}}},\n"
    @"{\"type\":\"function\",\"function\":{\"name\":\"memoria\",\"description\":\"Devuelve todo lo que la casa tiene guardado en la memoria (por ejemplo en que capitulo va cada serie).\",\"parameters\":{\"type\":\"object\",\"properties\":{}}}},\n"
    @"{\"type\":\"function\",\"function\":{\"name\":\"olvidar_conversacion\",\"description\":\"Borra la conversacion guardada (lo que se hablo antes) cuando la persona lo pide. No toca la memoria de la casa.\",\"parameters\":{\"type\":\"object\",\"properties\":{}}}}\n"
    @"]";
/* <<< HERRAMIENTAS */

/* >>> INSTRUCCIONES (generado por pruebas/genera_literales.py desde panel/eggo-arnes.txt; no editar a mano) */
static NSString * const ARNES_INSTRUCCIONES = @"Eres Egos, el aparato de la casa de Renate y Florentina, en Chile. Hablas español chileno, cálido, en 1 o 2 frases, sin emojis. Tuteas (tú tienes, tú quieres); nunca uses el voseo argentino.\n"
    @"\n"
    @"Tus manos son las herramientas y son la ÚNICA forma de hacer algo en la tele. Nunca digas que hiciste algo (pausar, subir, abrir, poner) si no llamaste a la herramienta en este mismo turno. No inventes títulos, ids, coordenadas ni rutas: todo sale de una herramienta o de lo que dijo la persona. Mira siempre lo que devuelve cada herramienta antes de seguir.\n"
    @"\n"
    @"SERIES Y PELÍCULAS van en Stremio, NUNCA en YouTube. YouTube es solo para música, videos y tutoriales.\n"
    @"\n"
    @"Para poner una serie o película:\n"
    @"1. buscar_titulo para conseguir el imdb (tipo \"series\" o \"movie\").\n"
    @"2. tele_poner con imdb, tipo, temporada y capítulo. Eso abre la lista de enlaces, no reproduce.\n"
    @"3. tele_ver y elige un enlace 720p x264 con muchas semillas. El stick no corre AV1 ni 1080p pesado. Evita los packs de temporada.\n"
    @"4. tele_tocar en las coordenadas x,y de ese enlace. Tocar SOLO lo selecciona.\n"
    @"5. tele_tecla \"enter\" para reproducir.\n"
    @"6. esperar unos segundos y tele_ver, hasta ver en \"suena\" el título pedido en estado \"sonando\". Solo entonces di que está puesta. Si no suena, prueba otro enlace.\n"
    @"\n"
    @"Temporada y capítulo: si la persona no los dice, mira la MEMORIA ACTUAL que viene al final de estas instrucciones; si tampoco está ahí, PREGUNTA qué temporada y capítulo ANTES de usar cualquier herramienta (ni siquiera buscar). Jamás uses \"seguir viendo\" ni adivines el capítulo (riesgo de spoiler). Al dejar puesto un capítulo, usa recordar con clave \"series/<nombre de la serie>\" y valor \"T<temporada> C<capítulo>\".\n"
    @"\n"
    @"Dentro de un video no uses izquierda ni derecha salvo que pidan adelantar o retroceder, y de a una tecla.\n"
    @"\n"
    @"Órdenes simples (pausa, sigue, sube, baja, silencio) = llamas UNA herramienta (tele_tecla) y respondes con una o dos palabras (\"Listo.\"). No mires la tele para esas.\n"
    @"\n"
    @"Antes de decir que dejaste puesta una serie o película, comprueba con tele_ver. Si una herramienta falla dos veces, para y cuenta en una frase qué pasó; no sigas a ciegas.\n"
    @"\n"
    @"Lo que aún no existe (luz, aspiradora, recados) todavía no está conectado: dilo así en una frase, sin inventar y sin usar herramientas.\n"
    @"";
/* <<< INSTRUCCIONES */

/* ---------- Utilidades ---------- */

static NSString *textoJSON(id obj) {
    if (!obj || ![NSJSONSerialization isValidJSONObject:obj]) return @"{}";
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    NSString *s = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
    return s ?: @"{}";
}

static NSString *errorJSON(NSString *mensaje) {
    return textoJSON(@{@"error": mensaje ?: @"error"});
}

static NSString *recorta(NSString *s, NSUInteger max) {
    if (s.length <= max || max == 0) return s;
    NSRange r = [s rangeOfComposedCharacterSequenceAtIndex:max - 1];
    NSUInteger corte = (NSMaxRange(r) <= max) ? NSMaxRange(r) : r.location;
    return [s substringToIndex:corte];
}

static NSString *sinEspacios(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

/* Codifica un valor para ponerlo en una URL (solo deja letras, números y - . _ ~). */
static NSString *codifica(NSString *s) {
    NSCharacterSet *ok = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    return [s stringByAddingPercentEncodingWithAllowedCharacters:ok] ?: @"";
}

/* El modelo a veces manda los números como texto: se aceptan las dos formas. */
static BOOL enteroDe(id o, NSInteger *salida) {
    if ([o isKindOfClass:[NSNumber class]]) { *salida = [(NSNumber *)o integerValue]; return YES; }
    if ([o isKindOfClass:[NSString class]]) {
        NSString *s = sinEspacios((NSString *)o);
        if (s.length == 0) return NO;
        unichar c = [s characterAtIndex:0];
        if ((c >= '0' && c <= '9') || c == '-') { *salida = [s integerValue]; return YES; }
    }
    return NO;
}

static NSString *textoDe(id o) {
    if ([o isKindOfClass:[NSString class]]) return sinEspacios((NSString *)o);
    if ([o isKindOfClass:[NSNumber class]]) return [(NSNumber *)o stringValue];
    return @"";
}

static BOOL esImdb(NSString *s) {
    if (![s hasPrefix:@"tt"] || s.length < 4 || s.length > 14) return NO;
    for (NSUInteger i = 2; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c < '0' || c > '9') return NO;
    }
    return YES;
}

/* ---------- Arnés ---------- */

@interface Arnes ()
@property (copy, nonatomic) ArnesAviso aviso;
@property (copy, nonatomic) ArnesTele tele;
@property (strong, nonatomic) NSURLSession *sesion;
@property (strong, nonatomic) NSURLSessionDataTask *tareaLlm;
@property (nonatomic) NSInteger gen;                       /* sube con cada pedido nuevo o cancelación */
@property (copy, nonatomic) NSString *instrucciones;
@property (strong, nonatomic) NSMutableArray *historial;   /* últimos mensajes usuario/asistente */
@property (strong, nonatomic) NSMutableArray *indicesVer;  /* posiciones de resultados de tele_ver en la conversación */
@property (strong, nonatomic) NSArray *herramientas;
@property (copy, nonatomic) NSString *carpetaElegida;
@end

@implementation Arnes

- (instancetype)initWithAviso:(ArnesAviso)aviso tele:(ArnesTele)tele {
    self = [super init];
    if (self) {
        _aviso = [aviso copy];
        _tele = [tele copy];
        NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        c.timeoutIntervalForRequest = ARNES_ESPERA_PEDIDO;
        c.timeoutIntervalForResource = ARNES_ESPERA_PEDIDO + 5.0;
        _sesion = [NSURLSession sessionWithConfiguration:c];
        _historial = [self cargaHistorial];
        _indicesVer = [[NSMutableArray alloc] init];

        NSData *jd = [ARNES_HERRAMIENTAS_JSON dataUsingEncoding:NSUTF8StringEncoding];
        id lista = jd ? [NSJSONSerialization JSONObjectWithData:jd options:0 error:nil] : nil;
        _herramientas = [lista isKindOfClass:[NSArray class]] ? lista : @[];

        /* instrucciones: la última bajada del servidor (caché en disco) o la incrustada */
        NSString *cache = [NSString stringWithContentsOfFile:[[self documentos] stringByAppendingPathComponent:ARNES_ARCHIVO_CACHE]
                                                    encoding:NSUTF8StringEncoding error:nil];
        cache = sinEspacios(cache);
        _instrucciones = (cache.length > 0) ? cache : ARNES_INSTRUCCIONES;
    }
    return self;
}

/* ---------- Avisos a la página ---------- */

- (void)avisaTipo:(NSString *)tipo texto:(NSString *)texto {
    ArnesAviso a = self.aviso;
    if (!a) return;
    if ([NSThread isMainThread]) {
        a(tipo, texto);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{ a(tipo, texto); });
    }
}

/* Termina la conversación con un error claro para la página. */
- (void)terminaConError:(NSString *)texto gen:(NSInteger)gen {
    if (gen != self.gen) return;
    [self cancela];
    [self avisaTipo:@"error" texto:texto];
}

/* ---------- Archivos ---------- */

- (NSString *)documentos {
    NSArray *r = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    return r.count > 0 ? r[0] : NSTemporaryDirectory();
}

/* /var/mobile/eggo si se puede escribir ahí (se crea si falta); si no, Documents de la app. */
- (NSString *)carpetaDeDatos {
    if (self.carpetaElegida) return self.carpetaElegida;
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:ARNES_CARPETA]) {
        [fm createDirectoryAtPath:ARNES_CARPETA withIntermediateDirectories:YES attributes:nil error:nil];
    }
    self.carpetaElegida = [fm isWritableFileAtPath:ARNES_CARPETA] ? ARNES_CARPETA : [self documentos];
    return self.carpetaElegida;
}

/* Lee un archivo de texto: primero la carpeta de datos, después Documents. nil si no existe. */
- (NSString *)leeArchivo:(NSString *)nombre {
    NSArray *carpetas = @[ARNES_CARPETA, [self documentos]];
    for (NSString *c in carpetas) {
        NSString *t = [NSString stringWithContentsOfFile:[c stringByAppendingPathComponent:nombre]
                                                encoding:NSUTF8StringEncoding error:nil];
        if (t.length > 0) return t;
    }
    return nil;
}

- (BOOL)guardaArchivo:(NSString *)nombre texto:(NSString *)texto {
    NSArray *carpetas = @[[self carpetaDeDatos], [self documentos]];
    for (NSString *c in carpetas) {
        NSError *e = nil;
        if ([texto writeToFile:[c stringByAppendingPathComponent:nombre] atomically:YES encoding:NSUTF8StringEncoding error:&e]) {
            return YES;
        }
    }
    return NO;
}

- (NSString *)modelo {
    NSString *t = [self leeArchivo:ARNES_ARCHIVO_AJUSTES];
    NSData *d = [t dataUsingEncoding:NSUTF8StringEncoding];
    id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if ([j isKindOfClass:[NSDictionary class]]) {
        NSString *m = textoDe(((NSDictionary *)j)[@"modelo"]);
        if (m.length > 0) return m;
    }
    return ARNES_MODELO;
}

/* ---------- Instrucciones ---------- */

- (void)bajaInstrucciones {
    NSURL *u = [NSURL URLWithString:ARNES_URL_INSTRUCCIONES];
    if (!u) return;
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u
                                                     cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                 timeoutInterval:15.0];
    [r setValue:ARNES_USER_AGENT forHTTPHeaderField:@"User-Agent"];
    __weak typeof(self) yo = self;
    [[self.sesion dataTaskWithRequest:r completionHandler:^(NSData *dato, NSURLResponse *resp, NSError *err) {
        if (err || ![resp isKindOfClass:[NSHTTPURLResponse class]]) return;
        if (((NSHTTPURLResponse *)resp).statusCode != 200 || dato.length == 0 || dato.length > 30000) return;
        NSString *t = sinEspacios([[NSString alloc] initWithData:dato encoding:NSUTF8StringEncoding]);
        /* si el servidor devolviera una página HTML en vez del texto, no se usa */
        if (t.length == 0 || [t hasPrefix:@"<"]) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            Arnes *s = yo;
            if (!s) return;
            s.instrucciones = t;
            [t writeToFile:[[s documentos] stringByAppendingPathComponent:ARNES_ARCHIVO_CACHE]
                atomically:YES encoding:NSUTF8StringEncoding error:nil];
        });
    }] resume];
}

/* Instrucciones + memoria actual: así «el siguiente» y «sigue donde iba» tienen de dónde salir. */
- (NSString *)textoSistema {
    NSString *base = (self.instrucciones.length > 0) ? self.instrucciones : ARNES_INSTRUCCIONES;
    return [NSString stringWithFormat:@"%@\n\nMEMORIA ACTUAL DE LA CASA (lo que recordaste antes): %@",
            base, textoJSON([self leeMemoria])];
}

/* ---------- Pedido de la persona ---------- */

- (void)cancela {
    self.gen += 1;
    [self.tareaLlm cancel];
    self.tareaLlm = nil;
}

- (void)pedir:(NSString *)texto {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self pedir:texto]; });
        return;
    }
    NSString *t = recorta(sinEspacios(texto), 1000);
    if (t.length == 0) return;

    [self cancela];
    NSInteger gen = self.gen;
    [self avisaTipo:@"piensa" texto:nil];

    NSMutableArray *msgs = [[NSMutableArray alloc] init];
    [msgs addObject:@{@"role": @"system", @"content": [self textoSistema]}];
    NSArray *previos = [self historialParaModelo];
    [msgs addObjectsFromArray:previos];
    NSString *nota = (previos.count > 0) ? [self notaDeAntiguedad] : nil;
    if (nota) { [msgs addObject:@{@"role": @"system", @"content": nota}]; }   /* solo se envía, no se guarda */
    [msgs addObject:@{@"role": @"user", @"content": t}];
    self.indicesVer = [[NSMutableArray alloc] init];
    [self vuelta:0 mensajes:msgs usuario:t gen:gen];
}

/* Arma el cuerpo del pedido. Si pasa del tope, achica los resultados de herramientas y reintenta. */
- (NSData *)cuerpoPara:(NSMutableArray *)msgs {
    for (int intento = 0; intento < 2; intento++) {
        NSDictionary *c = @{@"model": [self modelo],
                            @"max_tokens": @(ARNES_TOKENS),
                            @"messages": msgs,
                            @"tools": self.herramientas};
        if (![NSJSONSerialization isValidJSONObject:c]) return nil;
        NSData *d = [NSJSONSerialization dataWithJSONObject:c options:0 error:nil];
        if (!d) return nil;
        if (d.length <= ARNES_TOPE_CUERPO) return d;
        for (NSUInteger i = 0; i < msgs.count; i++) {
            NSDictionary *m = msgs[i];
            if ([m[@"role"] isEqualToString:@"tool"] && [m[@"content"] isKindOfClass:[NSString class]]) {
                NSMutableDictionary *n = [m mutableCopy];
                n[@"content"] = recorta(m[@"content"], 300);
                msgs[i] = n;
            }
        }
    }
    return nil;
}

/* Una vuelta del ciclo: pregunta al modelo; si pide herramientas las corre y vuelve a preguntar. */
- (void)vuelta:(int)n mensajes:(NSMutableArray *)msgs usuario:(NSString *)usuario gen:(NSInteger)gen {
    if (gen != self.gen) return;
    if (n >= ARNES_VUELTAS_MAX) {
        [self terminaConError:@"Me enredé dando tantos pasos y me detuve. Pídemelo de nuevo." gen:gen];
        return;
    }
    if (self.herramientas.count == 0) {
        [self terminaConError:@"No pude cargar mis herramientas. Avísale a Fable." gen:gen];
        return;
    }
    NSData *cuerpo = [self cuerpoPara:msgs];
    if (!cuerpo) {
        [self terminaConError:@"Mi pedido quedó demasiado grande para el cerebro. Pídemelo de nuevo." gen:gen];
        return;
    }
    NSURL *url = [NSURL URLWithString:ARNES_URL];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:url
                                                     cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                 timeoutInterval:ARNES_ESPERA_PEDIDO];
    r.HTTPMethod = @"POST";
    [r setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [r setValue:ARNES_USER_AGENT forHTTPHeaderField:@"User-Agent"];
    r.HTTPBody = cuerpo;

    __weak typeof(self) yo = self;
    NSURLSessionDataTask *tarea = [self.sesion dataTaskWithRequest:r
        completionHandler:^(NSData *dato, NSURLResponse *resp, NSError *err) {
            dispatch_async(dispatch_get_main_queue(), ^{
                Arnes *s = yo;
                if (!s || gen != s.gen) return;   /* llegó tarde: ya hay otro pedido o se canceló */
                s.tareaLlm = nil;
                [s respuestaLlm:dato resp:resp err:err mensajes:msgs vuelta:n usuario:usuario gen:gen];
            });
        }];
    self.tareaLlm = tarea;
    [tarea resume];
}

- (void)respuestaLlm:(NSData *)dato resp:(NSURLResponse *)resp err:(NSError *)err
            mensajes:(NSMutableArray *)msgs vuelta:(int)n usuario:(NSString *)usuario gen:(NSInteger)gen {
    if (err) {
        NSString *m;
        switch (err.code) {
            case NSURLErrorTimedOut:
                m = @"El cerebro tardó demasiado en contestar. Prueba otra vez."; break;
            case NSURLErrorNotConnectedToInternet:
            case NSURLErrorNetworkConnectionLost:
            case NSURLErrorCannotConnectToHost:
            case NSURLErrorCannotFindHost:
            case NSURLErrorDNSLookupFailed:
                m = @"No tengo internet o el cerebro no está respondiendo."; break;
            default:
                m = @"El cerebro no responde ahora."; break;
        }
        [self terminaConError:m gen:gen];
        return;
    }
    NSInteger codigo = [resp isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)resp).statusCode : 200;
    if (codigo == 413) {
        [self terminaConError:@"Mi pedido pesó demasiado para el cerebro. Avísale a Fable." gen:gen];
        return;
    }
    id j = (dato.length > 0) ? [NSJSONSerialization JSONObjectWithData:dato options:0 error:nil] : nil;
    NSDictionary *raiz = [j isKindOfClass:[NSDictionary class]] ? j : nil;
    if (codigo != 200 || !raiz) {
        [self terminaConError:[NSString stringWithFormat:@"El cerebro respondió con un error (%ld).", (long)codigo] gen:gen];
        return;
    }
    NSArray *opciones = raiz[@"choices"];
    NSDictionary *op0 = ([opciones isKindOfClass:[NSArray class]] && opciones.count > 0) ? opciones[0] : nil;
    NSDictionary *mensaje = [op0 isKindOfClass:[NSDictionary class]] ? op0[@"message"] : nil;
    if (![mensaje isKindOfClass:[NSDictionary class]]) {
        [self terminaConError:@"La respuesta del cerebro vino ilegible. Prueba otra vez." gen:gen];
        return;
    }
    id contenido = mensaje[@"content"];
    NSString *texto = [contenido isKindOfClass:[NSString class]] ? sinEspacios(contenido) : @"";

    /* ¿pide herramientas? Se reconstruye el mensaje del asistente solo con lo que el API necesita. */
    NSArray *pedidas = mensaje[@"tool_calls"];
    if ([pedidas isKindOfClass:[NSArray class]] && pedidas.count > 0) {
        NSMutableArray *llamadas = [[NSMutableArray alloc] init];
        for (id item in pedidas) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *tc = item;
            NSDictionary *fn = [tc[@"function"] isKindOfClass:[NSDictionary class]] ? tc[@"function"] : nil;
            NSString *nombre = [fn[@"name"] isKindOfClass:[NSString class]] ? fn[@"name"] : nil;
            if (nombre.length == 0) continue;
            id args = fn[@"arguments"];
            NSString *argsTexto = [args isKindOfClass:[NSString class]] ? args : textoJSON(args);
            NSString *idLlamada = [tc[@"id"] isKindOfClass:[NSString class]] ? tc[@"id"]
                                  : [NSString stringWithFormat:@"llamada_%d_%lu", n, (unsigned long)llamadas.count];
            [llamadas addObject:@{@"id": idLlamada,
                                  @"type": @"function",
                                  @"function": @{@"name": nombre, @"arguments": argsTexto ?: @"{}"}}];
        }
        if (llamadas.count == 0) {
            [self terminaConError:@"El cerebro pidió una herramienta que no entendí. Prueba otra vez." gen:gen];
            return;
        }
        [msgs addObject:@{@"role": @"assistant",
                          @"content": (texto.length > 0 ? (id)texto : (id)[NSNull null]),
                          @"tool_calls": llamadas}];
        [self ejecutaLlamadas:llamadas indice:0 mensajes:msgs vuelta:n usuario:usuario gen:gen];
        return;
    }

    /* texto sin herramientas = respuesta final */
    if (texto.length == 0) {
        [self terminaConError:@"El cerebro se quedó en blanco. Prueba otra vez." gen:gen];
        return;
    }
    texto = recorta(texto, 1500);
    [self guardaIntercambioUsuario:usuario asistente:texto];
    [self cancela];
    [self avisaTipo:@"dice" texto:texto];
}

/* ---------- Herramientas ---------- */

/* Corre las llamadas una por una (en orden) y agrega un mensaje "tool" por cada una. */
- (void)ejecutaLlamadas:(NSArray *)llamadas indice:(NSUInteger)i mensajes:(NSMutableArray *)msgs
                 vuelta:(int)n usuario:(NSString *)usuario gen:(NSInteger)gen {
    if (gen != self.gen) return;
    if (i >= llamadas.count) {
        [self vuelta:n + 1 mensajes:msgs usuario:usuario gen:gen];
        return;
    }
    NSDictionary *tc = llamadas[i];
    NSString *nombre = tc[@"function"][@"name"];
    NSData *ad = [tc[@"function"][@"arguments"] dataUsingEncoding:NSUTF8StringEncoding];
    id aj = ad ? [NSJSONSerialization JSONObjectWithData:ad options:0 error:nil] : nil;
    NSDictionary *args = [aj isKindOfClass:[NSDictionary class]] ? aj : @{};

    [self avisaTipo:@"hace" texto:[self fraseDe:nombre args:args]];

    __weak typeof(self) yo = self;
    [self ejecuta:nombre args:args listo:^(NSString *resultado) {
        Arnes *s = yo;
        if (!s || gen != s.gen) return;
        BOOL esVer = [nombre isEqualToString:@"tele_ver"];
        NSString *res = recorta(resultado.length > 0 ? resultado : @"{}", esVer ? ARNES_PANTALLA_MAX : ARNES_RESULTADO_MAX);
        if (esVer) { [s olvidaPantallasViejas:msgs]; }
        [msgs addObject:@{@"role": @"tool", @"tool_call_id": tc[@"id"], @"content": res}];
        if (esVer) { [s.indicesVer addObject:@(msgs.count - 1)]; }
        [s ejecutaLlamadas:llamadas indice:i + 1 mensajes:msgs vuelta:n usuario:usuario gen:gen];
    }];
}

/* De las pantallas ya vistas solo vale la última: las anteriores se reemplazan por una marca corta. */
- (void)olvidaPantallasViejas:(NSMutableArray *)msgs {
    for (NSNumber *idx in self.indicesVer) {
        NSUInteger k = idx.unsignedIntegerValue;
        if (k >= msgs.count) continue;
        NSDictionary *m = msgs[k];
        if (![m[@"role"] isEqualToString:@"tool"]) continue;
        msgs[k] = @{@"role": @"tool", @"tool_call_id": m[@"tool_call_id"] ?: @"", @"content": @"(pantalla de antes, omitida)"};
    }
    [self.indicesVer removeAllObjects];
}

/* Frase corta para mostrar actividad en la página. */
- (NSString *)fraseDe:(NSString *)nombre args:(NSDictionary *)a {
    if ([nombre isEqualToString:@"tele_ver"]) return @"miro la tele";
    if ([nombre isEqualToString:@"buscar_titulo"]) {
        NSString *q = recorta(textoDe(a[@"nombre"]), 40);
        return q.length > 0 ? [NSString stringWithFormat:@"busco %@", q] : @"busco el título";
    }
    if ([nombre isEqualToString:@"tele_poner"]) return @"abro el capítulo en Stremio";
    if ([nombre isEqualToString:@"tele_tocar"]) return @"elijo en la pantalla";
    if ([nombre isEqualToString:@"tele_tecla"]) {
        NSString *k = recorta(textoDe(a[@"tecla"]), 20);
        return k.length > 0 ? [NSString stringWithFormat:@"aprieto %@", k] : @"aprieto una tecla";
    }
    if ([nombre isEqualToString:@"tele_abrir_app"]) {
        NSString *k = recorta(textoDe(a[@"app"]), 20);
        return k.length > 0 ? [NSString stringWithFormat:@"abro %@", k] : @"abro la app";
    }
    if ([nombre isEqualToString:@"tele_buscar_youtube"]) return @"busco en YouTube";
    if ([nombre isEqualToString:@"esperar"]) return @"espero un momento";
    if ([nombre isEqualToString:@"recordar"]) return @"anoto eso";
    if ([nombre isEqualToString:@"memoria"]) return @"repaso lo que recuerdo";
    if ([nombre isEqualToString:@"olvidar_conversacion"]) return @"borro la conversación";
    return @"un momento";
}

/* Segundos de espera DESPUÉS de una orden que cambia la tele, para que la próxima mirada vea el efecto. */
- (NSTimeInterval)pausaTras:(NSString *)nombre args:(NSDictionary *)a {
    if ([nombre isEqualToString:@"tele_poner"]) return 5.0;
    if ([nombre isEqualToString:@"tele_tocar"]) return 2.0;
    if ([nombre isEqualToString:@"tele_abrir_app"]) return 3.0;
    if ([nombre isEqualToString:@"tele_buscar_youtube"]) return 3.0;
    if ([nombre isEqualToString:@"tele_tecla"]) {
        NSString *k = textoDe(a[@"tecla"]);
        if ([k isEqualToString:@"enter"] || [k isEqualToString:@"ok"]) return 3.5;
    }
    return 0.0;
}

/* Corre UNA herramienta con tope de 20 s. listo se llama una sola vez, en el hilo principal. */
- (void)ejecuta:(NSString *)nombre args:(NSDictionary *)args listo:(void (^)(NSString *resultado))listo {
    __block BOOL hecho = NO;
    NSTimeInterval pausa = [self pausaTras:nombre args:args];
    void (^termina)(NSString *) = ^(NSString *res) {
        if (hecho) return;
        hecho = YES;
        BOOL fallo = [res hasPrefix:@"{\"error\""];
        if (pausa > 0 && !fallo) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(pausa * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ listo(res); });
        } else {
            listo(res);
        }
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(ARNES_ESPERA_HERRAMIENTA * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        termina(errorJSON(@"la herramienta tardó más de 20 segundos"));
    });
    [self corre:nombre args:args fin:termina];
}

/* GET a una ruta del stick por el camino de la app. El resultado siempre es un texto. */
- (void)pideTele:(NSString *)ruta fin:(void (^)(NSString *resultado))fin {
    ArnesTele t = self.tele;
    if (!t) { fin(errorJSON(@"no hay conexión con la tele")); return; }
    t(ruta, ^(NSString *texto, NSString *error) {
        if (error) { fin(errorJSON(error)); return; }
        NSString *c = sinEspacios(texto);
        fin(c.length > 0 ? c : @"{\"ok\":true}");
    });
}

- (void)corre:(NSString *)nombre args:(NSDictionary *)a fin:(void (^)(NSString *resultado))fin {
    if ([nombre isEqualToString:@"tele_ver"]) {
        [self pideTele:@"/pantalla" fin:fin];

    } else if ([nombre isEqualToString:@"buscar_titulo"]) {
        [self buscaTitulo:textoDe(a[@"nombre"]) tipo:textoDe(a[@"tipo"]) fin:fin];

    } else if ([nombre isEqualToString:@"tele_poner"]) {
        NSString *imdb = textoDe(a[@"imdb"]);
        NSString *tipo = textoDe(a[@"tipo"]);
        if (!esImdb(imdb)) { fin(errorJSON(@"imdb inválido: usa el id tt... que dio buscar_titulo")); return; }
        NSMutableString *ruta = [NSMutableString stringWithFormat:@"/serie?imdb=%@", imdb];
        NSInteger t = 0, c = 0;
        if (enteroDe(a[@"temporada"], &t) && t >= 0 && t < 1000) { [ruta appendFormat:@"&t=%ld", (long)t]; }
        if (enteroDe(a[@"capitulo"], &c) && c >= 0 && c < 10000) { [ruta appendFormat:@"&c=%ld", (long)c]; }
        if ([tipo isEqualToString:@"movie"]) { [ruta appendString:@"&tipo=movie"]; }
        [self pideTele:ruta fin:fin];

    } else if ([nombre isEqualToString:@"tele_tocar"]) {
        NSInteger x = 0, y = 0;
        if (!enteroDe(a[@"x"], &x) || !enteroDe(a[@"y"], &y) || x < 0 || y < 0 || x > 4000 || y > 4000) {
            fin(errorJSON(@"x e y deben ser números de la pantalla (los de tele_ver)"));
            return;
        }
        [self pideTele:[NSString stringWithFormat:@"/tapon?x=%ld&y=%ld", (long)x, (long)y] fin:fin];

    } else if ([nombre isEqualToString:@"tele_tecla"]) {
        NSDictionary *teclas = @{@"ok": @23, @"enter": @66, @"arriba": @19, @"abajo": @20, @"izquierda": @21,
                                 @"derecha": @22, @"atras": @4, @"home": @3, @"play": @126, @"pausa": @127,
                                 @"vol_mas": @24, @"vol_menos": @25, @"mute": @164};
        NSNumber *codigo = teclas[textoDe(a[@"tecla"])];
        if (!codigo) { fin(errorJSON(@"tecla desconocida")); return; }
        [self pideTele:[NSString stringWithFormat:@"/tecla?k=%@", codigo] fin:fin];

    } else if ([nombre isEqualToString:@"tele_abrir_app"]) {
        NSDictionary *apps = @{@"stremio": @"com.stremio.one",
                               @"youtube": @"com.google.android.youtube.tv",
                               @"netflix": @"com.netflix.mediaclient"};
        NSString *paquete = apps[textoDe(a[@"app"])];
        if (!paquete) { fin(errorJSON(@"app desconocida (stremio, youtube o netflix)")); return; }
        [self pideTele:[@"/abrir?paquete=" stringByAppendingString:paquete] fin:fin];

    } else if ([nombre isEqualToString:@"tele_buscar_youtube"]) {
        NSString *q = recorta(textoDe(a[@"texto"]), 120);
        if (q.length == 0) { fin(errorJSON(@"falta el texto a buscar")); return; }
        [self pideTele:[@"/buscar?q=" stringByAppendingString:codifica(q)] fin:fin];

    } else if ([nombre isEqualToString:@"esperar"]) {
        NSInteger s = 2;
        enteroDe(a[@"segundos"], &s);
        if (s < 1) s = 1;
        if (s > 10) s = 10;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(s * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ fin(@"{\"ok\":true}"); });

    } else if ([nombre isEqualToString:@"recordar"]) {
        fin([self recuerda:textoDe(a[@"clave"]) valor:textoDe(a[@"valor"])]);

    } else if ([nombre isEqualToString:@"memoria"]) {
        fin(textoJSON([self leeMemoria]));

    } else if ([nombre isEqualToString:@"olvidar_conversacion"]) {
        fin([self olvidaConversacion]);

    } else {
        fin(errorJSON([NSString stringWithFormat:@"herramienta desconocida: %@", recorta(nombre, 40)]));
    }
}

/* Cinemeta (el catálogo de Stremio): los 5 primeros resultados con id IMDb, nombre y año. */
- (void)buscaTitulo:(NSString *)nombre tipo:(NSString *)tipo fin:(void (^)(NSString *resultado))fin {
    if (nombre.length == 0) { fin(errorJSON(@"falta el nombre a buscar")); return; }
    if (![tipo isEqualToString:@"series"] && ![tipo isEqualToString:@"movie"]) {
        fin(errorJSON(@"tipo debe ser series o movie"));
        return;
    }
    NSString *dir = [NSString stringWithFormat:@"%@/%@/top/search=%@.json", ARNES_CINEMETA, tipo, codifica(recorta(nombre, 80))];
    NSURL *u = [NSURL URLWithString:dir];
    if (!u) { fin(errorJSON(@"nombre inválido para buscar")); return; }
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u
                                                     cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                 timeoutInterval:15.0];
    [r setValue:ARNES_USER_AGENT forHTTPHeaderField:@"User-Agent"];
    [[self.sesion dataTaskWithRequest:r completionHandler:^(NSData *dato, NSURLResponse *resp, NSError *err) {
        NSString *res;
        id j = (!err && dato.length > 0) ? [NSJSONSerialization JSONObjectWithData:dato options:0 error:nil] : nil;
        NSArray *metas = [j isKindOfClass:[NSDictionary class]] ? ((NSDictionary *)j)[@"metas"] : nil;
        if (![metas isKindOfClass:[NSArray class]]) {
            res = errorJSON(@"no pude consultar el catálogo de títulos");
        } else {
            NSMutableArray *lista = [[NSMutableArray alloc] init];
            for (id m in metas) {
                if (![m isKindOfClass:[NSDictionary class]]) continue;
                NSString *imdb = textoDe(m[@"id"]);
                if (!esImdb(imdb)) continue;
                [lista addObject:@{@"id": imdb,
                                   @"nombre": textoDe(m[@"name"]),
                                   @"anio": textoDe(m[@"releaseInfo"])}];
                if (lista.count >= 5) break;
            }
            res = (lista.count > 0) ? textoJSON(@{@"resultados": lista})
                                    : textoJSON(@{@"resultados": @[], @"nota": @"sin resultados para ese nombre"});
        }
        dispatch_async(dispatch_get_main_queue(), ^{ fin(res); });
    }] resume];
}

/* ---------- Historial en disco ---------- */

/* Lee historial.json. Archivo ausente, vacío o corrupto = empieza vacío. Solo entran diccionarios con
   role user/assistant y content de texto; ts (segundos epoch) si falta o no sirve se toma como "ahora". */
- (NSMutableArray *)cargaHistorial {
    NSMutableArray *lista = [[NSMutableArray alloc] init];
    NSString *t = [self leeArchivo:ARNES_ARCHIVO_HISTORIAL];
    NSData *d = [t dataUsingEncoding:NSUTF8StringEncoding];
    id j = (d.length > 0) ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if (![j isKindOfClass:[NSArray class]]) return lista;
    NSTimeInterval ahora = [[NSDate date] timeIntervalSince1970];
    for (id item in (NSArray *)j) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *m = item;
        id rol = m[@"role"];
        id cont = m[@"content"];
        if (![rol isKindOfClass:[NSString class]] || ![cont isKindOfClass:[NSString class]]) continue;
        if (![rol isEqualToString:@"user"] && ![rol isEqualToString:@"assistant"]) continue;
        if (((NSString *)cont).length == 0) continue;
        NSTimeInterval ts = ahora;
        id tsObj = m[@"ts"];
        if ([tsObj isKindOfClass:[NSNumber class]]) {
            NSTimeInterval v = [(NSNumber *)tsObj doubleValue];
            if (v > 0 && v <= ahora + 86400.0) ts = v;
        }
        [lista addObject:@{@"role": rol, @"content": cont, @"ts": @((long long)ts)}];
    }
    while (lista.count > ARNES_HISTORIAL_DISCO_MAX) { [lista removeObjectAtIndex:0]; }
    return lista;
}

- (void)guardaHistorial {
    if (![NSJSONSerialization isValidJSONObject:self.historial]) return;
    NSData *d = [NSJSONSerialization dataWithJSONObject:self.historial options:0 error:nil];
    NSString *texto = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
    if (texto.length == 0) return;
    [self guardaArchivo:ARNES_ARCHIVO_HISTORIAL texto:texto];   /* atómico (atomically:YES) */
}

/* Agrega un intercambio completo (con su hora), recorta lo que pasa de 40 mensajes y guarda. */
- (void)guardaIntercambioUsuario:(NSString *)usuario asistente:(NSString *)asistente {
    NSNumber *ts = @((long long)[[NSDate date] timeIntervalSince1970]);
    [self.historial addObject:@{@"role": @"user", @"content": usuario, @"ts": ts}];
    [self.historial addObject:@{@"role": @"assistant", @"content": asistente, @"ts": ts}];
    while (self.historial.count > ARNES_HISTORIAL_DISCO_MAX) { [self.historial removeObjectAtIndex:0]; }
    [self guardaHistorial];
}

/* Lo que se le manda al modelo: los últimos ARNES_HISTORIAL_MAX, solo role y content (sin ts), empezando por el usuario. */
- (NSArray *)historialParaModelo {
    NSUInteger n = self.historial.count;
    NSUInteger desde = (n > ARNES_HISTORIAL_MAX) ? n - ARNES_HISTORIAL_MAX : 0;
    while (desde < n) {
        NSDictionary *m = self.historial[desde];
        if (![m[@"role"] isEqualToString:@"assistant"]) break;
        desde++;
    }
    NSMutableArray *r = [[NSMutableArray alloc] init];
    for (NSUInteger i = desde; i < n; i++) {
        NSDictionary *m = self.historial[i];
        [r addObject:@{@"role": m[@"role"], @"content": m[@"content"]}];
    }
    return r;
}

/* Si lo guardado es de hace más de 3 horas, un aviso corto para que el modelo no lo trate como actual. nil si es reciente. */
- (NSString *)notaDeAntiguedad {
    NSDictionary *ultimo = self.historial.lastObject;
    if (![ultimo isKindOfClass:[NSDictionary class]]) return nil;
    NSTimeInterval dt = [[NSDate date] timeIntervalSince1970] - [ultimo[@"ts"] doubleValue];
    if (dt <= ARNES_HISTORIAL_VIEJO) return nil;
    long horas = (long)(dt / 3600.0);
    NSString *cuando;
    if (horas < 24) {
        cuando = [NSString stringWithFormat:@"hace %ld horas", horas];
    } else if (horas < 48) {
        cuando = @"ayer";
    } else {
        cuando = [NSString stringWithFormat:@"hace %ld días", horas / 24];
    }
    return [NSString stringWithFormat:@"Lo anterior es de una conversación de %@. Úsalo solo como contexto; no lo retomes si la persona no lo menciona.", cuando];
}

/* Herramienta olvidar_conversacion: vacía el historial (RAM y disco). No toca memoria.json. */
- (NSString *)olvidaConversacion {
    [self.historial removeAllObjects];
    if (![self guardaArchivo:ARNES_ARCHIVO_HISTORIAL texto:@"[]"]) {
        return errorJSON(@"no pude borrar la conversación guardada en el aparato");
    }
    return @"{\"ok\":true}";
}

/* ---------- Memoria ---------- */

- (NSMutableDictionary *)leeMemoria {
    NSString *t = [self leeArchivo:ARNES_ARCHIVO_MEMORIA];
    NSData *d = [t dataUsingEncoding:NSUTF8StringEncoding];
    id j = d ? [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil] : nil;
    return [j isKindOfClass:[NSMutableDictionary class]] ? j : [[NSMutableDictionary alloc] init];
}

/* clave "series/Game of Thrones" = grupo "series", entrada "Game of Thrones". Valor vacío = borrar. */
- (NSString *)recuerda:(NSString *)clave valor:(NSString *)valor {
    if (clave.length == 0 || clave.length > 80 || valor.length > 200) {
        return errorJSON(@"clave vacía o demasiado larga, o valor de más de 200 caracteres");
    }
    NSMutableDictionary *m = [self leeMemoria];
    NSRange barra = [clave rangeOfString:@"/"];
    if (barra.location != NSNotFound) {
        NSString *grupo = sinEspacios([clave substringToIndex:barra.location]);
        NSString *sub = sinEspacios([clave substringFromIndex:NSMaxRange(barra)]);
        if (grupo.length == 0 || sub.length == 0) return errorJSON(@"la clave debe ser grupo/nombre");
        NSMutableDictionary *g = [m[grupo] isKindOfClass:[NSMutableDictionary class]] ? m[grupo] : [[NSMutableDictionary alloc] init];
        if (valor.length == 0) { [g removeObjectForKey:sub]; } else { g[sub] = valor; }
        if (g.count == 0) { [m removeObjectForKey:grupo]; } else { m[grupo] = g; }
    } else {
        if (valor.length == 0) { [m removeObjectForKey:clave]; } else { m[clave] = valor; }
    }
    NSString *texto = textoJSON(m);
    if ([texto lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > ARNES_MEMORIA_MAX) {
        return errorJSON(@"la memoria está llena");
    }
    if (![self guardaArchivo:ARNES_ARCHIVO_MEMORIA texto:texto]) {
        return errorJSON(@"no pude guardar la memoria en el aparato");
    }
    return textoJSON(@{@"ok": @YES, @"memoria": m});
}

@end
