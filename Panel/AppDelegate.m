#import "AppDelegate.h"
#import <WebKit/WebKit.h>

/** eggOS de la casa (Fable 04-dic-2026): Egos vive arriba en eggclaw.cl/panel/eggos.html.
 *  El nativo aporta: pantalla completa (kiosco), pantalla que no se duerme, y las MANOS:
 *  habla HTTP directo con el servidor del stick tveGG (192.168.100.173:8866) con ATS abierto. */
static NSString * STICK_BASE = @"http://192.168.100.173:8866";

@interface AppDelegate () <WKScriptMessageHandler>
@property (strong, nonatomic) WKWebView *webView;
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    // Panel kiosco: la pantalla no se duerme mientras la app vive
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

    // Refresco del panel: recargar si queda detrás (> 10 min sin usarse no aplica; solo al volver del fondo)
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(volvioAlFrente)
                                             name:UIApplicationDidBecomeActiveNotification
                                               object:nil];

    return YES;
}

/** Mensajes de la página: {tipo:"tv", url:"/abrir?paquete=..."} → HTTP al stick. */
- (void)userContentController:(WKUserContentController *)ucc
      didReceiveScriptMessage:(WKScriptMessage *)mensaje {
    if (![mensaje.name isEqualToString:@"Egos"]) return;
    if (![mensaje.body isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *d = (NSDictionary *)mensaje.body;
    NSString *tipo = [d objectForKey:@"tipo"] ?: @"";
    NSString *ruta = [d objectForKey:@"url"] ?: @"";
    if (![tipo isEqualToString:@"tv"] || ruta.length == 0) return;

    if (![ruta hasPrefix:@"/"]) return;
    NSMutableURLRequest *req = [[NSMutableURLRequest alloc]
        initWithURL:[NSURL URLWithString:[STICK_BASE stringByAppendingString:ruta]]
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:8.0];
    req.HTTPMethod = @"GET";
    [[[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *dato, NSURLResponse *resp, NSError *err) {
            NSString *cuerpo = dato ? [[NSString alloc] initWithData:dato encoding:NSUTF8StringEncoding] : @"";
            if (cuerpo.length > 200) cuerpo = [cuerpo substringToIndex:200];
            NSDictionary *devolucion = err
                ? @{@"ok": @NO, @"e": err.localizedDescription}
                : @{@"ok": @YES, @"resp": cuerpo};
            NSData *jd = [NSJSONSerialization dataWithJSONObject:devolucion options:0 error:nil];
            NSString *json = jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : @"{}";
            dispatch_async(dispatch_get_main_queue(), ^{
                [self.webView evaluateJavaScript:[NSString stringWithFormat:@"if (window.Egos) window.Egos.regreso(%@);", json]
                               completionHandler:nil];
            });
        }] resume];
}

- (void)volvioAlFrente {
    [self.webView reload];
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
    // nada: la app kiosca duerme en fondo normal
}

@end
