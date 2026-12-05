#import "AppDelegate.h"
#import <WebKit/WebKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Speech/Speech.h>

static NSString * STICK_BASE = @"http://192.168.100.173:8866";

@interface AppDelegate () <WKScriptMessageHandler, SFSpeechRecognizerDelegate, SFSpeechRecognizerTaskDelegate, WKNavigationDelegate>
@property (strong, nonatomic) WKWebView *webView;
@property (strong, nonatomic) SFSpeechRecognizer *voz;
@property (strong, nonatomic) SFSpeechAudioBufferRecognitionRequest *peticion;
@property (strong, nonatomic) AVAudioEngine *motor;
@property (strong, nonatomic) SFSpeechRecognitionTask *tarea;
@property (nonatomic) BOOL escuchando;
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

    NSURL *url = [NSURL URLWithString:@"https://eggclaw.cl/panel/eggos.html"];
    [self.webView loadRequest:[NSURLRequest requestWithURL:url
                                               cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                           timeoutInterval:30.0]];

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

- (void)tvAccion:(NSString *)ruta {
    if (![ruta hasPrefix:@"/"]) return;
    NSMutableURLRequest *req = [[NSMutableURLRequest alloc]
        initWithURL:[NSURL URLWithString:[STICK_BASE stringByAppendingString:ruta]]
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20.0];
    req.HTTPMethod = @"GET";
    BOOL pideImagen = [ruta containsString:@"/captura"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *dato, NSURLResponse *resp, NSError *err) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (err) {
                    NSData *jd0 = [NSJSONSerialization dataWithJSONObject:@{@"ok": @NO, @"e": err.localizedDescription} options:0 error:nil];
                    NSString *j0 = jd0 ? [[NSString alloc] initWithData:jd0 encoding:NSUTF8StringEncoding] : @"{}";
                    [self.webView evaluateJavaScript:[NSString stringWithFormat:@"if (window.Egos) window.Egos.regreso(%@);", j0] completionHandler:nil];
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

/* ---------- OIDO: botón de hablar ---------- */

- (void)arrancaEscucha {
    if (self.escuchando) return;

    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationState estado) {
        if (estado != SFSpeechRecognizerAuthorizationStateAuthorized) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self.avisa:@"voz: sistema no autorizó reconocimiento"];
            });
            return;
        }
        [[AVAudioSession sharedInstance] requestRecordPermission:^(BOOL okMic) {
            if (!okMic) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self.avisa:@"voz: no autorizaron el micrófono"];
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

    NSLocale *loc = [[NSLocale alloc] initWithLocaleIdentifier:@"es_CL"];
    self.voz = [[SFSpeechRecognizer alloc] initWithLocale:loc];
    if (!self.voz || !self.voz.available) {
        NSLocale *loc2 = [[NSLocale alloc] initWithLocaleIdentifier:@"es_MX"];
        self.voz = [[SFSpeechRecognizer alloc] initWithLocale:loc2];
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
            if (err) { return; }
            if (resultado && resultado.bestTranscription) {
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
        }];
    [entrada installTapOnBus:0 bufferSize:4096 format:formato block:^(AVAudioPCMBuffer *buf, AVAudioTime *cuando) {
        [yo.peticion appendAudioPCMBuffer:buf];
    }];
    [self.motor prepare];
    [self.motor startAndReturnError:nil];
}

- (void)paraEscucha {
    if (!self.escuchando) return;
    self.escuchando = NO;
    [self.motor stop];
    [self.motor.inputNode removeTapOnBus:0];
    [self.peticion endAudio];
    self.peticion = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.webView evaluateJavaScript:@"if (window.Egos) window.Egos.escuchaTerminada();" completionHandler:nil];
    });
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
    } else if ([tipo isEqualToString:@"voz"]) {
        [self arrancaEscucha];
    } else if ([tipo isEqualToString:@"vozParar"]) {
        [self paraEscucha];
    }
}

- (void)volvioAlFrente {
    [self.webView reload];
}

- (void)webView:(WKWebView *)wv didFinishNavigation:(WKNavigation *)nav {
    [self avisa:@"cargó la página"];
}

- (void)webView:(WKWebView *)wv didFailNavigation:(WKNavigation *)nav withError:(NSError *)error {
    [self avisa:[@"fallo navegación: " stringByAppendingString:error.localizedDescription]];
}

- (void)webView:(WKWebView *)wv didFailProvisionalNavigation:(WKNavigation *)nav withError:(NSError *)error {
    [self avisa:[@"fallo cargando URL: " stringByAppendingString:error.localizedDescription]];
}

@end
