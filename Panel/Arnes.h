#import <Foundation/Foundation.h>

/* Nano-arnés de Egos: el ciclo de agente (pensar, usar herramientas, mirar el resultado, seguir)
   vive en la app y no en la página. La página solo pide y muestra.

   Habla con un API compatible con OpenAI Chat Completions (herramientas con JSON Schema). */

/* Aviso a la página. tipo: "piensa" | "hace" | "dice" | "error". Siempre en el hilo principal. */
typedef void (^ArnesAviso)(NSString *tipo, NSString *texto);

/* Resultado de una orden al stick: (texto, nil) si salió bien, (nil, mensaje) si falló. Hilo principal. */
typedef void (^ArnesTeleFin)(NSString *texto, NSString *error);

/* Pide al stick un GET a una ruta (por ejemplo "/pantalla"). La entrega la app (dirección guardada y
   redescubrimiento). Se llama en el hilo principal y fin debe llamarse una vez, también en el principal. */
typedef void (^ArnesTele)(NSString *ruta, ArnesTeleFin fin);

@interface Arnes : NSObject

- (instancetype)initWithAviso:(ArnesAviso)aviso tele:(ArnesTele)tele;

/* Atiende un pedido de la persona. Si ya hay uno corriendo, lo cancela sin ruido y empieza este. */
- (void)pedir:(NSString *)texto;

/* Corta lo que esté corriendo, sin avisar a la página. */
- (void)cancela;

/* Intenta bajar las instrucciones nuevas (https://eggclaw.cl/panel/eggo-arnes.txt) y las guarda en caché. */
- (void)bajaInstrucciones;

@end
