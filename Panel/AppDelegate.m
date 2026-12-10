#import "AppDelegate.h"
#import "Arnes.h"
#import <WebKit/WebKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Speech/Speech.h>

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
@property (nonatomic) BOOL primerAudioAvisado;
@property (nonatomic) BOOL primerParcialAvisado;
@property (strong, nonatomic) Arnes *arnes;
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
    /* marca de presencia: la página sabe que el arnés de agente vive en la app y no corre el suyo */
    WKUserScript *marcaArnes = [[WKUserScript alloc] initWithSource:@"window.__arnesNativo = true;"
                                                      injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                                   forMainFrameOnly:YES];
    [ucc addUserScript:marcaArnes];
    cfg.userContentController = ucc;

    __weak typeof(self) yo = self;
    self.arnes = [[Arnes alloc] initWithAviso:^(NSString *tipo, NSString *texto) {
        [yo avisaArnes:tipo texto:texto];
    } tele:^(NSString *ruta, ArnesTeleFin fin) {
        [yo pideAlStick:ruta fin:fin];
    }];
    [self.arnes bajaInstrucciones];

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

/* GET a una ruta del stick para el arnés. Entrega (texto, error) en el hilo principal, una sola vez.
   Usa la misma dirección guardada y el mismo redescubrimiento que las órdenes de la página. */
- (void)pideAlStick:(NSString *)ruta fin:(ArnesTeleFin)fin {
    if (![ruta hasPrefix:@"/"] || [self urlParaRuta:ruta base:[self stickBase]] == nil) {
        fin(nil, @"orden con dirección inválida");
        return;
    }
    [self conStick:^(NSString *base) {
        if (!base) { fin(nil, @"no encuentro la tele"); return; }
        [self pideAlStick:ruta base:base puedeReintentar:YES fin:fin];
    }];
}

- (void)pideAlStick:(NSString *)ruta base:(NSString *)base puedeReintentar:(BOOL)puedeReintentar fin:(ArnesTeleFin)fin {
    NSURL *url = [self urlParaRuta:ruta base:base];
    if (!url) { fin(nil, @"orden con dirección inválida"); return; }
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
                            if (!nueva) { fin(nil, @"no encuentro la tele"); return; }
                            if (![nueva isEqualToString:base] || [self noLlegoAlStick:err]) {
                                [self pideAlStick:ruta base:nueva puedeReintentar:NO fin:fin];
                            } else {
                                fin(nil, err.localizedDescription);
                            }
                        }];
                        return;
                    }
                    fin(nil, err.localizedDescription);
                    return;
                }
                NSString *cuerpo = dato ? [[NSString alloc] initWithData:dato encoding:NSUTF8StringEncoding] : nil;
                NSInteger codigo = [resp isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)resp).statusCode : 200;
                if (codigo >= 400) {
                    NSString *resto = cuerpo.length > 200 ? [cuerpo substringToIndex:200] : (cuerpo ?: @"");
                    fin(nil, [NSString stringWithFormat:@"la tele respondió con error %ld %@", (long)codigo, resto]);
                    return;
                }
                fin(cuerpo ?: @"", nil);
            });
    }] resume];
}

/* ---------- ARNÉS: avisos a la página ---------- */

/* window.Egos.arnes({tipo, texto}); el texto va escapado por NSJSONSerialization. Hilo principal. */
- (void)avisaArnes:(NSString *)tipo texto:(NSString *)texto {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObject:(tipo ?: @"") forKey:@"tipo"];
    if (texto) { d[@"texto"] = texto; }
    NSData *jd = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    NSString *j = jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : @"{}";
    /* en el JavaScript de iOS 12 los separadores U+2028/U+2029 rompen un literal: se escapan */
    j = [j stringByReplacingOccurrencesOfString:@" " withString:@"\\u2028"];
    j = [j stringByReplacingOccurrencesOfString:@" " withString:@"\\u2029"];
    [self.webView evaluateJavaScript:[NSString stringWithFormat:@"if (window.Egos && window.Egos.arnes) window.Egos.arnes(%@);", j]
                   completionHandler:nil];
}

/* ---------- OIDO: botón de hablar ---------- */

- (void)arrancaEscucha {
    [self avisa:@"voz: llegó el mensaje de la página"];
    if (self.escuchando) {
        [self avisa:@"voz: ya había una escucha en curso, se ignora"];
        return;
    }

    __weak typeof(self) yo = self;
    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus estado) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [yo avisa:[NSString stringWithFormat:@"voz: autorización reconocimiento estado=%ld (3=ok)", (long)estado]];
            if (estado != SFSpeechRecognizerAuthorizationStatusAuthorized) {
                [yo avisa:@"voz: sistema no autorizó reconocimiento"];
                [yo avisaPaginaFinEscucha];
                return;
            }
            [[AVAudioSession sharedInstance] requestRecordPermission:^(BOOL okMic) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [yo avisa:[NSString stringWithFormat:@"voz: permiso micrófono=%d", okMic ? 1 : 0]];
                    if (!okMic) {
                        [yo avisa:@"voz: no autorizaron el micrófono"];
                        [yo avisaPaginaFinEscucha];
                        return;
                    }
                    [yo escuchaDeVerdad];
                });
            }];
        });
    }];
}

- (void)escuchaDeVerdad {
    if (self.escuchando) return;
    self.escuchando = YES;
    self.genEscucha += 1;
    NSInteger gen = self.genEscucha;
    self.primerAudioAvisado = NO;
    self.primerParcialAvisado = NO;
    __weak typeof(self) yo = self;

    /* 1. reconocedor: el primer locale que exista Y esté disponible */
    NSArray *locales = @[@"es_CL", @"es_MX", @"es_ES", @"es_US"];
    NSMutableString *probados = [NSMutableString string];
    SFSpeechRecognizer *elegido = nil;
    NSString *idElegido = nil;
    for (NSString *ident in locales) {
        NSLocale *loc = [[NSLocale alloc] initWithLocaleIdentifier:ident];
        SFSpeechRecognizer *r = [[SFSpeechRecognizer alloc] initWithLocale:loc];
        BOOL disp = (r != nil && r.available);
        [probados appendFormat:@" %@=%@", ident, (r ? (disp ? @"ok" : @"nodisp") : @"nil")];
        if (disp) {
            elegido = r;
            idElegido = ident;
            break;
        }
    }
    if (!elegido) {
        [self avisa:[NSString stringWithFormat:@"voz: ningún reconocedor disponible:%@", probados]];
        self.voz = nil;
        [self cierraEscucha:YES];
        return;
    }
    self.voz = elegido;
    [self avisa:[NSString stringWithFormat:@"voz: locale %@ available=1 (probados:%@)", idElegido, probados]];

    /* 2. sesión de audio: la página también habla (síntesis), por eso modo Default y no se desactiva al cerrar */
    AVAudioSession *ses = [AVAudioSession sharedInstance];
    NSError *eCat = nil;
    BOOL okCat = [ses setCategory:AVAudioSessionCategoryPlayAndRecord
                             mode:AVAudioSessionModeDefault
                          options:(AVAudioSessionCategoryOptionDefaultToSpeaker | AVAudioSessionCategoryOptionAllowBluetooth)
                            error:&eCat];
    if (!okCat) {
        [self avisa:[NSString stringWithFormat:@"voz: error setCategory dominio=%@ código=%ld %@",
                     eCat.domain ?: @"?", (long)eCat.code, eCat.localizedDescription ?: @"?"]];
    }
    NSError *eAct = nil;
    BOOL okAct = [ses setActive:YES
                    withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                          error:&eAct];
    if (!okAct) {
        [self avisa:[NSString stringWithFormat:@"voz: error setActive dominio=%@ código=%ld %@",
                     eAct.domain ?: @"?", (long)eAct.code, eAct.localizedDescription ?: @"?"]];
    }

    /* 3. motor y formato de entrada (ya con la sesión configurada) */
    self.motor = [[AVAudioEngine alloc] init];
    AVAudioInputNode *entrada = self.motor.inputNode;
    AVAudioFormat *formato = [entrada outputFormatForBus:0];
    double tasa = formato ? formato.sampleRate : 0;
    unsigned canales = formato ? (unsigned)formato.channelCount : 0;
    [self avisa:[NSString stringWithFormat:@"voz: formato entrada sampleRate=%.0f canales=%u", tasa, canales]];
    if (!formato || tasa <= 0 || canales == 0) {
        [self avisa:@"voz: formato de entrada inválido, cierro sin instalar el tap"];
        [self cierraEscucha:YES];
        return;
    }

    /* 4. petición y tarea de reconocimiento */
    SFSpeechAudioBufferRecognitionRequest *peticion = [[SFSpeechAudioBufferRecognitionRequest alloc] init];
    peticion.shouldReportPartialResults = YES;
    self.peticion = peticion;

    self.tarea = [self.voz recognitionTaskWithRequest:peticion
        resultHandler:^(SFSpeechRecognitionResult *resultado, NSError *err) {
            if (err) {
                NSString *msgErr = [NSString stringWithFormat:@"voz: error reconocimiento dominio=%@ código=%ld %@",
                                    err.domain ?: @"?", (long)err.code, err.localizedDescription ?: @"?"];
                dispatch_async(dispatch_get_main_queue(), ^{
                    [yo avisa:msgErr];
                });
            }
            if (!err && resultado && resultado.bestTranscription) {
                NSString *txt = resultado.bestTranscription.formattedString ?: @"";
                NSUInteger largo = txt.length;
                BOOL primero = NO;
                if (gen == yo.genEscucha && !yo.primerParcialAvisado) {
                    yo.primerParcialAvisado = YES;
                    primero = YES;
                }
                txt = [txt stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
                txt = [txt stringByReplacingOccurrencesOfString:@"\"" withString:@"\\'"];
                txt = [txt stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (primero) {
                        [yo avisa:[NSString stringWithFormat:@"voz: primer parcial (%lu caracteres)", (unsigned long)largo]];
                    }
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

    /* 5. tap: quitar cualquier previo, instalar protegido contra excepciones */
    @try {
        [entrada removeTapOnBus:0];
    } @catch (NSException *e) {
        /* no había tap previo: normal */
    }
    self.tapPuesto = NO;
    @try {
        [entrada installTapOnBus:0 bufferSize:4096 format:formato block:^(AVAudioPCMBuffer *buf, AVAudioTime *cuando) {
            [peticion appendAudioPCMBuffer:buf];
            if (gen == yo.genEscucha && !yo.primerAudioAvisado) {
                yo.primerAudioAvisado = YES;
                unsigned frames = (unsigned)buf.frameLength;
                dispatch_async(dispatch_get_main_queue(), ^{
                    [yo avisa:[NSString stringWithFormat:@"voz: primer buffer de audio recibido (%u frames)", frames]];
                });
            }
        }];
        self.tapPuesto = YES;
    } @catch (NSException *e) {
        [self avisa:[NSString stringWithFormat:@"voz: excepción %@ %@", e.name, e.reason]];
        [self cierraEscucha:YES];
        return;
    }

    /* 6. arrancar el motor */
    NSError *eMotor = nil;
    BOOL arranco = NO;
    @try {
        [self.motor prepare];
        arranco = [self.motor startAndReturnError:&eMotor];
    } @catch (NSException *e) {
        [self avisa:[NSString stringWithFormat:@"voz: excepción %@ %@", e.name, e.reason]];
        [self cierraEscucha:YES];
        return;
    }
    if (!arranco) {
        [self avisa:[NSString stringWithFormat:@"voz: no arrancó el micrófono dominio=%@ código=%ld %@",
                     eMotor.domain ?: @"?", (long)eMotor.code, eMotor.localizedDescription ?: @"?"]];
        [self cierraEscucha:YES];
        return;
    }
    [self avisa:@"voz: motor arrancó"];
}

/* Deja el estado limpio (motor detenido, tap removido, escuchando = NO) y avisa a la página
   para que el botón vuelva a su estado. Hilo principal. tareaTerminada = el reconocimiento ya
   acabó (error/fin): se cancela y suelta la tarea; si no, se deja que entregue el texto final. */
- (void)cierraEscucha:(BOOL)tareaTerminada {
    self.escuchando = NO;
    [self.motor stop];
    if (self.tapPuesto) {
        @try {
            [self.motor.inputNode removeTapOnBus:0];
        } @catch (NSException *e) {
            /* sin tap que quitar: no pasa nada */
        }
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
    } else if ([tipo isEqualToString:@"pedir"]) {
        id t = [d objectForKey:@"texto"];
        if ([t isKindOfClass:[NSString class]] && [(NSString *)t length] > 0) {
            [self.arnes pedir:(NSString *)t];
        }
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
