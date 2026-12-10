#import "AppDelegate.h"
#import <WebKit/WebKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Speech/Speech.h>
#import "tuya35.h"
#include <math.h>

/* La luz NO pasa por el stick: el iPad le habla directo a la lámpara Tuya (3.5, TCP 6668).
   Ficha de aparear: {"id":"…","key":"…","ip":"192.168.100.72"} (la llave son 16 caracteres). */
static NSString * const RUTA_LUZ = @"/var/mobile/eggo/luz.json";
static NSString * const LUZ_IP_INICIAL = @"192.168.100.72";

/* La dirección del stick se guarda en NSUserDefaults y se re-descubre si cambia. */
static NSString * const CLAVE_STICK = @"egos.stickBase";
static NSString * const STICK_INICIAL = @"http://192.168.100.174:8866";
static NSString * const STICK_PREFIJO_RED = @"192.168.100.";
static const NSTimeInterval STICK_PING_ESPERA = 1.5;
static const NSTimeInterval STICK_BUSQUEDA_ESPERA = 1.0;
static const NSTimeInterval STICK_BUSQUEDA_REPOSO = 30.0;
static const NSInteger STICK_BUSQUEDA_PARALELO = 32;
/* Al volver al primer plano solo se recarga la web si falló, quedó en blanco o es muy vieja. */
static const NSTimeInterval WEB_EDAD_MAXIMA = 6 * 60 * 60;

typedef void (^StickListo)(NSString *base);

/* GET <base>/ping: la respuesta correcta contiene "app":"tveGG".
   ses == nil: crea una sesión efímera propia. fin() corre en una cola de fondo. */
static void pingStick(NSURLSession *ses, NSString *base, NSTimeInterval espera, void (^fin)(BOOL ok)) {
    NSURL *u = [NSURL URLWithString:[base stringByAppendingString:@"/ping"]];
    if (!u) { fin(NO); return; }
    BOOL propia = (ses == nil);
    if (propia) {
        NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        c.timeoutIntervalForRequest = espera;
        c.timeoutIntervalForResource = espera + 0.5;
        ses = [NSURLSession sessionWithConfiguration:c];
    }
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u
                                                     cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                 timeoutInterval:espera];
    r.HTTPMethod = @"GET";
    [[ses dataTaskWithRequest:r completionHandler:^(NSData *dato, NSURLResponse *resp, NSError *err) {
        BOOL ok = NO;
        if (!err && dato.length > 0 && dato.length < 4096) {
            NSString *c = [[NSString alloc] initWithData:dato encoding:NSUTF8StringEncoding];
            c = [c stringByReplacingOccurrencesOfString:@" " withString:@""];
            ok = (c != nil && [c containsString:@"\"app\":\"tveGG\""]);
        }
        fin(ok);
    }] resume];
    if (propia) { [ses finishTasksAndInvalidate]; }
}

@interface AppDelegate () <WKScriptMessageHandler, WKNavigationDelegate>
@property (strong, nonatomic) WKWebView *webView;
@property (strong, nonatomic) SFSpeechRecognizer *voz;
@property (strong, nonatomic) SFSpeechAudioBufferRecognitionRequest *peticion;
@property (strong, nonatomic) AVAudioEngine *motor;
@property (strong, nonatomic) SFSpeechRecognitionTask *tarea;
@property (nonatomic) BOOL escuchando;
@property (nonatomic) BOOL stickVerificado;
@property (nonatomic) BOOL resolviendoStick;
@property (strong, nonatomic) NSDate *busquedaFallidaEn;
@property (strong, nonatomic) NSMutableArray *esperandoStick;
@property (strong, nonatomic) NSDate *ultimaCargaBuena;
@property (nonatomic) BOOL cargaFallida;
@property (nonatomic) NSInteger genEscucha;
@property (nonatomic) BOOL tapPuesto;
@end

@implementation AppDelegate

- (void)avisa:(NSString *)texto {
    NSMutableURLRequest *r = [[NSMutableURLRequest alloc]
        initWithURL:[NSURL URLWithString:@"https://eggclaw.cl/panel-chat/"]];
    r.HTTPMethod = @"POST";
    [r setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    r.timeoutInterval = 6;
    NSDictionary *d = @{@"t": @"[nativa]", @"r": texto ?: @"vacío"};
    NSData *jd = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    r.HTTPBody = jd;
    [[[NSURLSession sharedSession] dataTaskWithRequest:r completionHandler:nil] resume];
}

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{CLAVE_STICK: STICK_INICIAL}];

    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];

    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    WKUserContentController *ucc = [[WKUserContentController alloc] init];
    [ucc addScriptMessageHandler:self name:@"Egos"];
    cfg.userContentController = ucc;

    self.webView = [[WKWebView alloc] initWithFrame:self.window.bounds configuration:cfg];
    self.webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.webView.scrollView.scrollEnabled = NO;
    self.webView.scrollView.bounces = NO;
    self.webView.navigationDelegate = self;

    [self cargaPagina];

    UIViewController *vc = [[UIViewController alloc] init];
    vc.view.backgroundColor = [UIColor whiteColor];
    [vc.view addSubview:self.webView];
    self.webView.frame = vc.view.bounds;
    self.webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

    self.window.rootViewController = vc;
    [self.window makeKeyAndVisible];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(volvioAlFrente)
                                             name:UIApplicationDidBecomeActiveNotification
                                               object:nil];
    return YES;
}

/* ---------- MANOS: TV por HTTP al stick ---------- */

- (NSString *)stickBase {
    NSString *g = [[NSUserDefaults standardUserDefaults] stringForKey:CLAVE_STICK];
    return (g.length > 0) ? g : STICK_INICIAL;
}

- (void)guardaStickBase:(NSString *)base {
    [[NSUserDefaults standardUserDefaults] setObject:base forKey:CLAVE_STICK];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

/* Mismo formato de error que ya usaba la orden: Egos.regreso({ok:false, e:"..."}). Hilo principal. */
- (void)respondeError:(NSString *)texto {
    NSData *jd0 = [NSJSONSerialization dataWithJSONObject:@{@"ok": @NO, @"e": texto ?: @"error"} options:0 error:nil];
    NSString *j0 = jd0 ? [[NSString alloc] initWithData:jd0 encoding:NSUTF8StringEncoding] : @"{}";
    [self.webView evaluateJavaScript:[NSString stringWithFormat:@"if (window.Egos) window.Egos.regreso(%@);", j0] completionHandler:nil];
}

/* Respuesta que la página entiende como la de una orden: Egos.regreso({ok:true, resp:"<json en texto>"}).
   Es el mismo envoltorio que la tele (el cuerpo va como texto en resp). Hilo principal. */
- (void)respondeResp:(NSString *)resp {
    NSDictionary *d = @{@"ok": @YES, @"resp": resp ?: @""};
    NSData *jd = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    NSString *json = jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : @"{}";
    /* U+2028/2029 rompen un literal de JavaScript en iOS 12 */
    json = [json stringByReplacingOccurrencesOfString:@" " withString:@"\\u2028"];
    json = [json stringByReplacingOccurrencesOfString:@" " withString:@"\\u2029"];
    [self.webView evaluateJavaScript:[NSString stringWithFormat:@"if (window.Egos) window.Egos.regreso(%@);", json] completionHandler:nil];
}

/* Arma la URL de la orden. Si ya viene bien codificada se usa tal cual (no se codifica dos veces);
   si URLWithString: la rechaza (espacios, tildes...) se codifica y se reintenta. nil = inválida. */
- (NSURL *)urlParaRuta:(NSString *)ruta base:(NSString *)base {
    NSURL *u = [NSURL URLWithString:[base stringByAppendingString:ruta]];
    if (u) return u;
    NSString *cod = [ruta stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    if (cod.length == 0) return nil;
    return [NSURL URLWithString:[base stringByAppendingString:cod]];
}

/* Errores en que la orden no llegó (o no se sabe si llegó) por culpa de la conexión. */
- (BOOL)esFalloDeConexion:(NSError *)err {
    if (![err.domain isEqualToString:NSURLErrorDomain]) return NO;
    switch (err.code) {
        case NSURLErrorCannotConnectToHost:
        case NSURLErrorCannotFindHost:
        case NSURLErrorDNSLookupFailed:
        case NSURLErrorNotConnectedToInternet:
        case NSURLErrorTimedOut:
        case NSURLErrorNetworkConnectionLost:
            return YES;
        default:
            return NO;
    }
}

/* Errores en que la orden seguro NO llegó al stick (seguro reintentar aunque la dirección no cambie). */
- (BOOL)noLlegoAlStick:(NSError *)err {
    if (![err.domain isEqualToString:NSURLErrorDomain]) return NO;
    switch (err.code) {
        case NSURLErrorCannotConnectToHost:
        case NSURLErrorCannotFindHost:
        case NSURLErrorDNSLookupFailed:
        case NSURLErrorNotConnectedToInternet:
            return YES;
        default:
            return NO;
    }
}

/* Entrega la dirección vigente del stick (verificada con /ping) o nil si no hay stick.
   Hilo principal. Si ya hay una comprobación o búsqueda en curso, se suma a la espera. */
- (void)conStick:(StickListo)listo {
    if (self.stickVerificado) { listo([self stickBase]); return; }
    if (!self.esperandoStick) { self.esperandoStick = [[NSMutableArray alloc] init]; }
    [self.esperandoStick addObject:[listo copy]];
    if (self.resolviendoStick) return;
    self.resolviendoStick = YES;

    NSString *actual = [self stickBase];
    pingStick(nil, actual, STICK_PING_ESPERA, ^(BOOL ok) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok) {
                [self terminaResolucionStick:actual];
            } else {
                [self buscaStick:^(NSString *nueva) {
                    [self terminaResolucionStick:nueva];
                }];
            }
        });
    });
}

- (void)terminaResolucionStick:(NSString *)base {
    if (base) { self.stickVerificado = YES; }
    self.resolviendoStick = NO;
    NSArray *lista = [self.esperandoStick copy];
    [self.esperandoStick removeAllObjects];
    for (StickListo b in lista) { b(base); }
}

/* Recorre 192.168.100.2 a .254 pidiendo /ping, con tope de conexiones simultáneas.
   La primera que contesta "app":"tveGG" queda guardada. fin() corre en el hilo principal.
   Si no encuentra nada, no vuelve a buscar hasta pasados 30 s. */
- (void)buscaStick:(StickListo)fin {
    if (self.busquedaFallidaEn &&
        [[NSDate date] timeIntervalSinceDate:self.busquedaFallidaEn] < STICK_BUSQUEDA_REPOSO) {
        fin(nil);
        return;
    }
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.timeoutIntervalForRequest = STICK_BUSQUEDA_ESPERA;
    cfg.timeoutIntervalForResource = STICK_BUSQUEDA_ESPERA + 0.5;
    cfg.HTTPMaximumConnectionsPerHost = 2;
    NSURLSession *ses = [NSURLSession sessionWithConfiguration:cfg];

    NSObject *candado = [[NSObject alloc] init];
    __block NSString *hallada = nil;
    BOOL (^yaHay)(void) = ^BOOL {
        BOOL h = NO;
        @synchronized (candado) { h = (hallada != nil); }
        return h;
    };
    dispatch_group_t grupo = dispatch_group_create();
    dispatch_semaphore_t cupo = dispatch_semaphore_create(STICK_BUSQUEDA_PARALELO);

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        for (int i = 2; i <= 254; i++) {
            if (yaHay()) break;
            dispatch_semaphore_wait(cupo, DISPATCH_TIME_FOREVER);
            if (yaHay()) { dispatch_semaphore_signal(cupo); break; }
            NSString *base = [NSString stringWithFormat:@"http://%@%d:8866", STICK_PREFIJO_RED, i];
            dispatch_group_enter(grupo);
            pingStick(ses, base, STICK_BUSQUEDA_ESPERA, ^(BOOL ok) {
                if (ok) {
                    BOOL primera = NO;
                    @synchronized (candado) {
                        if (hallada == nil) { hallada = base; primera = YES; }
                    }
                    if (primera) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self guardaStickBase:base];
                            self.busquedaFallidaEn = nil;
                            fin(base);
                        });
                    }
                }
                dispatch_semaphore_signal(cupo);
                dispatch_group_leave(grupo);
            });
        }
        [ses finishTasksAndInvalidate];
        dispatch_group_notify(grupo, dispatch_get_main_queue(), ^{
            if (!yaHay()) {
                self.busquedaFallidaEn = [NSDate date];
                fin(nil);
            }
        });
    });
}

- (void)tvAccion:(NSString *)ruta {
    if (![ruta hasPrefix:@"/"]) return;
    if ([self urlParaRuta:ruta base:[self stickBase]] == nil) {
        [self respondeError:@"orden con dirección inválida"];
        return;
    }
    BOOL pideImagen = [ruta containsString:@"/captura"];
    [self conStick:^(NSString *base) {
        if (!base) { [self respondeError:@"no encuentro la tele"]; return; }
        [self lanzaOrden:ruta base:base pideImagen:pideImagen puedeReintentar:YES];
    }];
}

- (void)lanzaOrden:(NSString *)ruta base:(NSString *)base pideImagen:(BOOL)pideImagen puedeReintentar:(BOOL)puedeReintentar {
    NSURL *url = [self urlParaRuta:ruta base:base];
    if (!url) {
        [self respondeError:@"orden con dirección inválida"];
        return;
    }
    NSMutableURLRequest *req = [[NSMutableURLRequest alloc]
        initWithURL:url
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20.0];
    req.HTTPMethod = @"GET";
    [[[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *dato, NSURLResponse *resp, NSError *err) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (err) {
                    if (puedeReintentar && [self esFalloDeConexion:err]) {
                        /* la dirección pudo haber cambiado: comprobar/buscar y reintentar UNA vez */
                        self.stickVerificado = NO;
                        [self conStick:^(NSString *nueva) {
                            if (!nueva) { [self respondeError:@"no encuentro la tele"]; return; }
                            if (![nueva isEqualToString:base] || [self noLlegoAlStick:err]) {
                                [self lanzaOrden:ruta base:nueva pideImagen:pideImagen puedeReintentar:NO];
                            } else {
                                [self respondeError:err.localizedDescription];
                            }
                        }];
                        return;
                    }
                    [self respondeError:err.localizedDescription];
                    return;
                }
                if (pideImagen) {
                    NSString *b64 = nil;
                    if (dato.length > 0 && dato.length < 2000000) {
                        b64 = [dato base64EncodedStringWithOptions:0];
                    }
                    if (b64 == nil) {
                        [self.webView evaluateJavaScript:@"if (window.Egos) window.Egos.imagen(null);" completionHandler:nil];
                        return;
                    }
                    NSString *js = [NSString stringWithFormat:@"if (window.Egos) window.Egos.imagen(\"%@\");", b64];
                    [self.webView evaluateJavaScript:js completionHandler:nil];
                    return;
                }
                NSString *cuerpo = dato ? [[NSString alloc] initWithData:dato encoding:NSUTF8StringEncoding] : @"";
                if (cuerpo.length > 200) cuerpo = [cuerpo substringToIndex:200];
                NSDictionary *dev = @{@"ok": @YES, @"resp": cuerpo};
                NSData *jd = [NSJSONSerialization dataWithJSONObject:dev options:0 error:nil];
                NSString *json = jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : @"{}";
                [self.webView evaluateJavaScript:[NSString stringWithFormat:@"if (window.Egos) window.Egos.regreso(%@);", json] completionHandler:nil];
            });
    }] resume];
}

/* ---------- LUZ: Tuya 3.5 directo a la lámpara (sin pasar por el stick) ---------- */

/* Una orden a la vez: la lámpara aguanta pocas conexiones simultáneas y las órdenes deben llegar en orden. */
static dispatch_queue_t colaLuz(void) {
    static dispatch_queue_t cola;
    static dispatch_once_t una;
    dispatch_once(&una, ^{ cola = dispatch_queue_create("cl.eggclaw.eggos.luz", DISPATCH_QUEUE_SERIAL); });
    return cola;
}

static NSString *luzJson(NSDictionary *d) {
    NSData *jd = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    NSString *s = jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : nil;
    return s ?: @"{\"ok\":false,\"e\":\"respuesta ilegible\"}";
}

/* Mismo cuerpo de error que daba el stick: {"ok":false,"e":"..."}. La página reconoce «aparear», «id/key»,
   «ilegible» y «no contesto» para mostrar «sin aparear». */
static NSString *luzFalla(NSString *texto) {
    return luzJson(@{@"ok": @NO, @"e": texto ?: @"error"});
}

static NSString *luzTexto(id v) {
    return [v isKindOfClass:[NSString class]]
        ? [(NSString *)v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
}

/* Clave de dps: 1 a 3 dígitos ASCII. */
static BOOL luzClaveValida(NSString *k) {
    if (k.length < 1 || k.length > 3) return NO;
    for (NSUInteger i = 0; i < k.length; i++) {
        unichar c = [k characterAtIndex:i];
        if (c < '0' || c > '9') return NO;
    }
    return YES;
}

/* Igual que luzTraduce de tveGG/Servidor.java: 1 -> 20 (prender), 2 -> 22 (brillo), 3 -> 23 (tono);
   20 = true/false, 22 = entero 10..1000, 23 = entero 0..1000, el resto un valor simple.
   nil si es inválido, con el motivo en *motivo. */
static NSDictionary *luzTraduce(NSString *dps, NSString **motivo) {
    NSData *dd = [dps dataUsingEncoding:NSUTF8StringEncoding];
    id raiz = dd ? [NSJSONSerialization JSONObjectWithData:dd options:0 error:nil] : nil;
    if (![raiz isKindOfClass:[NSDictionary class]]) { *motivo = @"dps no es un JSON valido"; return nil; }
    NSMutableDictionary *sal = [[NSMutableDictionary alloc] init];
    for (NSString *k in [(NSDictionary *)raiz allKeys]) {
        if (!luzClaveValida(k)) { *motivo = [@"dps con clave invalida: " stringByAppendingString:k]; return nil; }
        NSString *d = [k isEqualToString:@"1"] ? @"20" : [k isEqualToString:@"2"] ? @"22" : [k isEqualToString:@"3"] ? @"23" : k;
        id v = [(NSDictionary *)raiz objectForKey:k];
        if ([sal objectForKey:d] != nil) { *motivo = [@"dps repetido para " stringByAppendingString:d]; return nil; }
        BOOL esNumero = [v isKindOfClass:[NSNumber class]];
        BOOL esBool = esNumero && CFGetTypeID((__bridge CFTypeRef)v) == CFBooleanGetTypeID();
        if ([d isEqualToString:@"20"]) {
            if (!esBool) { *motivo = [NSString stringWithFormat:@"dps %@ debe ser true o false", k]; return nil; }
            [sal setObject:v forKey:d];
        } else if ([d isEqualToString:@"22"] || [d isEqualToString:@"23"]) {
            if (!esNumero || esBool) { *motivo = [NSString stringWithFormat:@"dps %@ debe ser un numero", k]; return nil; }
            double x = [v doubleValue];
            double min = [d isEqualToString:@"22"] ? 10 : 0;
            if (x < min || x > 1000 || x != floor(x)) {
                *motivo = [NSString stringWithFormat:@"dps %@ fuera de rango (%d a 1000, entero)", k, (int)min];
                return nil;
            }
            [sal setObject:@((long long)x) forKey:d];
        } else {
            if (!(esNumero || [v isKindOfClass:[NSString class]])) {
                *motivo = [NSString stringWithFormat:@"dps %@ debe ser un valor simple", k];
                return nil;
            }
            [sal setObject:v forKey:d];
        }
    }
    if (sal.count == 0) { *motivo = @"dps vacio"; return nil; }
    return sal;
}

/* Corre en la cola de fondo (puede tardar hasta ~7 s si la lámpara no contesta; tuya35 nunca se cuelga).
   Devuelve el cuerpo JSON que va en resp. leer = solo consultar el estado. */
- (NSString *)luzEjecuta:(NSString *)dps leer:(BOOL)leer {
    NSData *dj = [NSData dataWithContentsOfFile:RUTA_LUZ];
    if (dj.length == 0) return luzFalla(@"luz sin aparear (falta /var/mobile/eggo/luz.json)");
    id f = [NSJSONSerialization JSONObjectWithData:dj options:0 error:nil];
    if (![f isKindOfClass:[NSDictionary class]]) return luzFalla(@"luz sin aparear (luz.json ilegible)");
    NSString *fid = luzTexto([f objectForKey:@"id"]);
    NSString *fkey = luzTexto([f objectForKey:@"key"]);
    NSString *fip = luzTexto([f objectForKey:@"ip"]);
    NSString *fver = luzTexto([f objectForKey:@"ver"]);
    if (fip.length == 0) fip = LUZ_IP_INICIAL;
    if (fid.length == 0 || fkey.length == 0) return luzFalla(@"luz sin id/key");
    if (fver.length > 0 && ![fver isEqualToString:@"3.5"]) return luzFalla(@"luz: ver debe ser 3.5");

    char err[200];
    err[0] = 0;
    if (leer) {
        char salida[1500], dpsTxt[1500];
        salida[0] = 0;
        dpsTxt[0] = 0;
        int rc = tuya35_consulta([fip UTF8String], [fkey UTF8String], salida, sizeof salida, err, sizeof err);
        if (rc != TUYA35_OK) return luzFalla([NSString stringWithFormat:@"la luz no contesto: %s", err]);
        if (tuya35_extrae_dps(salida, dpsTxt, sizeof dpsTxt) <= 0) return luzFalla(@"la luz contesto sin dps");
        NSData *dd = [NSData dataWithBytes:dpsTxt length:strlen(dpsTxt)];
        id dpsObj = [NSJSONSerialization JSONObjectWithData:dd options:0 error:nil];
        if (![dpsObj isKindOfClass:[NSDictionary class]]) return luzFalla(@"la luz contesto sin dps");
        return luzJson(@{@"ok": @YES, @"dps": dpsObj});
    }

    NSString *motivo = nil;
    NSDictionary *orden = luzTraduce(dps, &motivo);
    if (!orden) return luzFalla(motivo ?: @"dps invalido");
    NSData *od = [NSJSONSerialization dataWithJSONObject:orden options:0 error:nil];
    NSString *ordenJson = od ? [[NSString alloc] initWithData:od encoding:NSUTF8StringEncoding] : nil;
    if (ordenJson.length == 0) return luzFalla(@"dps invalido");
    int rc = tuya35_manda([fip UTF8String], [fkey UTF8String], [ordenJson UTF8String], NULL, 0, err, sizeof err);
    if (rc != TUYA35_OK) return luzFalla([NSString stringWithFormat:@"la luz no acepto la orden: %s", err]);
    return luzJson(@{@"ok": @YES, @"luz": @YES, @"enviado": orden});
}

/* {tipo:"luz", dps:"{\"20\":true}"} manda la orden; {tipo:"luz", estado:true} lee el estado.
   Contesta en el hilo principal con window.Egos.regreso({ok:true, resp:"<json>"}). */
- (void)luzAccion:(NSDictionary *)pedido {
    id dpsObj = [pedido objectForKey:@"dps"];
    id estado = [pedido objectForKey:@"estado"];
    NSString *dps = [dpsObj isKindOfClass:[NSString class]] ? (NSString *)dpsObj : nil;
    BOOL leer = (dps == nil) && [estado isKindOfClass:[NSNumber class]] && [(NSNumber *)estado boolValue];
    dispatch_async(colaLuz(), ^{
        NSString *resp = (dps == nil && !leer) ? luzFalla(@"luz: el pedido no trae dps ni estado") : [self luzEjecuta:dps leer:leer];
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([resp rangeOfString:@"\"ok\":false"].location != NSNotFound) {
                [self avisa:[@"luz: " stringByAppendingString:(resp.length > 200 ? [resp substringToIndex:200] : resp)]];
            }
            [self respondeResp:resp];
        });
    });
}

/* ---------- OIDO: botón de hablar ---------- */

- (void)arrancaEscucha {
    if (self.escuchando) return;

    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus estado) {
        if (estado != SFSpeechRecognizerAuthorizationStatusAuthorized) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self avisa:@"voz: sistema no autorizó reconocimiento"];
                [self avisaPaginaFinEscucha];
            });
            return;
        }
        [[AVAudioSession sharedInstance] requestRecordPermission:^(BOOL okMic) {
            if (!okMic) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self avisa:@"voz: no autorizaron el micrófono"];
                    [self avisaPaginaFinEscucha];
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self escuchaDeVerdad];
            });
        }];
    }];
}

- (void)escuchaDeVerdad {
    if (self.escuchando) return;
    self.escuchando = YES;
    self.genEscucha += 1;
    NSInteger gen = self.genEscucha;

    NSLocale *loc = [[NSLocale alloc] initWithLocaleIdentifier:@"es_CL"];
    self.voz = [[SFSpeechRecognizer alloc] initWithLocale:loc];
    if (!self.voz || !self.voz.available) {
        NSLocale *loc2 = [[NSLocale alloc] initWithLocaleIdentifier:@"es_MX"];
        self.voz = [[SFSpeechRecognizer alloc] initWithLocale:loc2];
    }
    if (!self.voz) {
        [self avisa:@"voz: reconocimiento no disponible"];
        [self cierraEscucha:YES];
        return;
    }
    self.motor = [[AVAudioEngine alloc] init];
    AVAudioSession *ses = [AVAudioSession sharedInstance];
    NSError *eAudio = nil;
    [ses setCategory:AVAudioSessionCategoryPlayAndRecord mode:AVAudioSessionModeMeasurement options:AVAudioSessionCategoryOptionDefaultToSpeaker error:&eAudio];
    [ses setActive:YES error:nil];

    AVAudioInputNode *entrada = self.motor.inputNode;
    AVAudioFormat *formato = [entrada outputFormatForBus:0];
    self.peticion = [[SFSpeechAudioBufferRecognitionRequest alloc] init];
    self.peticion.shouldReportPartialResults = YES;

    __weak typeof(self) yo = self;
    self.tarea = [self.voz recognitionTaskWithRequest:self.peticion
        resultHandler:^(SFSpeechRecognitionResult *resultado, NSError *err) {
            if (!err && resultado && resultado.bestTranscription) {
                NSString *txt = resultado.bestTranscription.formattedString ?: @"";
                txt = [txt stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
                txt = [txt stringByReplacingOccurrencesOfString:@"\"" withString:@"\\'"];
                txt = [txt stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
                dispatch_async(dispatch_get_main_queue(), ^{
                    [yo.webView evaluateJavaScript:
                      [NSString stringWithFormat:@"if (window.Egos) window.Egos.parcial(\"%@\");", txt]
                     completionHandler:nil];
                });
            }
            /* error, cancelación o resultado final: la escucha terminó sola, hay que limpiar y avisar */
            if (err || (resultado && resultado.isFinal)) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [yo terminoReconocimiento:gen];
                });
            }
        }];
    [entrada installTapOnBus:0 bufferSize:4096 format:formato block:^(AVAudioPCMBuffer *buf, AVAudioTime *cuando) {
        [yo.peticion appendAudioPCMBuffer:buf];
    }];
    self.tapPuesto = YES;
    [self.motor prepare];
    NSError *eMotor = nil;
    if (![self.motor startAndReturnError:&eMotor]) {
        [self avisa:[@"voz: no arrancó el micrófono: " stringByAppendingString:(eMotor.localizedDescription ?: @"?")]];
        [self cierraEscucha:YES];
    }
}

/* Deja el estado limpio (motor detenido, tap removido, escuchando = NO) y avisa a la página
   para que el botón vuelva a su estado. Hilo principal. tareaTerminada = el reconocimiento ya
   acabó (error/fin): se cancela y suelta la tarea; si no, se deja que entregue el texto final. */
- (void)cierraEscucha:(BOOL)tareaTerminada {
    self.escuchando = NO;
    [self.motor stop];
    if (self.tapPuesto) {
        [self.motor.inputNode removeTapOnBus:0];
        self.tapPuesto = NO;
    }
    if (self.peticion) {
        [self.peticion endAudio];
        self.peticion = nil;
    }
    if (tareaTerminada && self.tarea) {
        [self.tarea cancel];
        self.tarea = nil;
    }
    [self avisaPaginaFinEscucha];
}

/* Mismo aviso del camino normal: la página devuelve el botón de hablar a su estado. */
- (void)avisaPaginaFinEscucha {
    [self.webView evaluateJavaScript:@"if (window.Egos) { window.__hablando = false; window.Egos.escuchaTerminada(); }" completionHandler:nil];
}

/* El reconocimiento terminó por su cuenta. Se ignora si es de una sesión vieja o si la persona
   ya apretó parar (en ese caso paraEscucha ya limpió y avisó). */
- (void)terminoReconocimiento:(NSInteger)gen {
    if (gen != self.genEscucha || !self.escuchando) return;
    [self cierraEscucha:YES];
}

- (void)paraEscucha {
    if (!self.escuchando) return;
    [self cierraEscucha:NO];
}

- (void)userContentController:(WKUserContentController *)ucc
      didReceiveScriptMessage:(WKScriptMessage *)mensaje {
    if (![mensaje.name isEqualToString:@"Egos"]) return;
    if (![mensaje.body isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *d = (NSDictionary *)mensaje.body;
    NSString *tipo = [d objectForKey:@"tipo"] ?: @"";
    NSString *ruta = [d objectForKey:@"url"] ?: @"";
    if ([tipo isEqualToString:@"tv"] && ruta.length > 0) {
        [self tvAccion:ruta];
    } else if ([tipo isEqualToString:@"luz"]) {
        [self luzAccion:d];
    } else if ([tipo isEqualToString:@"voz"]) {
        [self arrancaEscucha];
    } else if ([tipo isEqualToString:@"vozParar"]) {
        [self paraEscucha];
    }
}

- (void)cargaPagina {
    NSURL *url = [NSURL URLWithString:@"https://eggclaw.cl/panel/eggos.html"];
    [self.webView loadRequest:[NSURLRequest requestWithURL:url
                                               cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                           timeoutInterval:30.0]];
}

/* Al volver al primer plano NO se recarga si la página está cargada y sana
   (recargar borra el chat en curso). Solo si la carga falló, quedó en blanco o es vieja. */
- (void)volvioAlFrente {
    if (self.webView.loading) return;
    BOOL recargar = NO;
    if (self.cargaFallida || self.ultimaCargaBuena == nil) {
        recargar = YES;
    } else if (self.webView.URL == nil || self.webView.title.length == 0) {
        recargar = YES;
    } else if ([[NSDate date] timeIntervalSinceDate:self.ultimaCargaBuena] > WEB_EDAD_MAXIMA) {
        recargar = YES;
    }
    if (recargar) {
        [self avisa:@"vuelve al frente: recargo la web"];
        [self cargaPagina];
    }
}

- (void)webView:(WKWebView *)wv didFinishNavigation:(WKNavigation *)nav {
    self.cargaFallida = NO;
    self.ultimaCargaBuena = [NSDate date];
    [self avisa:@"cargó la página"];
}

- (void)webView:(WKWebView *)wv didFailNavigation:(WKNavigation *)nav withError:(NSError *)error {
    if (error.code != NSURLErrorCancelled) { self.cargaFallida = YES; }
    [self avisa:[@"fallo navegación: " stringByAppendingString:error.localizedDescription]];
}

- (void)webView:(WKWebView *)wv didFailProvisionalNavigation:(WKNavigation *)nav withError:(NSError *)error {
    if (error.code != NSURLErrorCancelled) { self.cargaFallida = YES; }
    [self avisa:[@"fallo cargando URL: " stringByAppendingString:error.localizedDescription]];
}

/* iOS mata el proceso de la web con poca memoria: queda en blanco. */
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)wv {
    self.cargaFallida = YES;
    [self avisa:@"la web se quedó en blanco: recargo"];
    [self cargaPagina];
}

@end
