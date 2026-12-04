#import "AppDelegate.h"
#import <WebKit/WebKit.h>

@interface AppDelegate ()
@property (strong, nonatomic) WKWebView *webView;
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    // Panel kiosco: la pantalla no se duerme mientras la app vive
    [UIApplication sharedApplication].idleTimerDisabled = YES;

    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];

    self.webView = [[WKWebView alloc] initWithFrame:self.window.bounds
                                      configuration:[[WKWebViewConfiguration alloc] init]];
    self.webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.webView.scrollView.scrollEnabled = NO;
    self.webView.scrollView.bounces = NO;

    NSURL *url = [NSURL URLWithString:@"https://eggclaw.cl/panel/"];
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

- (void)volvioAlFrente {
    [self.webView reload];
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
    // nada: la app kiosca duerme en fondo normal
}

@end
