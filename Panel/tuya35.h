/*
 * tuya35 — protocolo local de Tuya 3.5 (marcos 0x6699, AES-GCM) en C portable.
 *
 * Hermano de tveGG/.../Tuya35.java (probado en lectura contra la lampara real) y de TinyTuya 1.20
 * (core/XenonDevice.py, message_helper.py, header.py). Compila en macOS y en iOS con clang:
 *   - AES-128-ECB y HMAC-SHA256 salen de CommonCrypto (API publica).
 *   - AES-GCM esta hecho a mano encima (CTR + GHASH), porque iOS 12 no trae GCM publico.
 *   - Sockets BSD con timeout (conexion y cada lectura <= 3 s, todo el dialogo <= 7 s). Nunca se cuelga.
 *
 *   marco  = 00006699 | 0000 | seq(4) | cmd(4) | largo(4) | iv(12) | cifrado | tag(16) | 00009966
 *   largo  = 12 + len(cifrado) + 16 ; el AAD del GCM son los 14 bytes entre el prefijo y el iv.
 *   sesion = NEG_INICIO(3) -> NEG_RESP(4) -> NEG_FIN(5), HMAC-SHA256 con la llave real;
 *            llave de sesion = primeros 16 bytes de AES-GCM(llaveReal, iv = nonceLocal[0..12], nonceLocal XOR nonceRemoto).
 *   luego  = DP_QUERY_NEW(16) con "{}" y CONTROL_NEW(13) con "3.5"+12 ceros + {"protocol":5,"t":..,"data":{"dps":..}}.
 *
 * Sin estado compartido: cada llamada abre su socket y lo cierra (se puede llamar desde cualquier hilo).
 * El id del aparato no entra en el protocolo 3.5 local: solo hace falta ip + llave de 16 caracteres.
 */
#ifndef TUYA35_H
#define TUYA35_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define TUYA35_PUERTO      6668
#define TUYA35_MAX_PAYLOAD 1440                      /* mismo tope que TinyTuya (MAX_PAYLOAD_LENGTH) */
#define TUYA35_MAX_LARGO   (TUYA35_MAX_PAYLOAD + 64) /* tope del campo "largo" de un marco */
#define TUYA35_MAX_DPS     512                       /* tope del JSON de dps que se acepta mandar */

/* Codigos de retorno. 0 = bien; cualquier otro viene con texto legible en `error`. */
enum {
    TUYA35_OK = 0,
    TUYA35_E_ARGUMENTO = 1,  /* ip/llave/dps mal formados */
    TUYA35_E_CONEXION = 2,   /* no se pudo abrir el socket / la lampara rechazo la conexion */
    TUYA35_E_TIEMPO = 3,     /* la lampara no contesto a tiempo */
    TUYA35_E_RED = 4,        /* se corto la conexion al mandar o leer */
    TUYA35_E_PROTOCOLO = 5,  /* respuesta que no es 3.5 / marco corrupto */
    TUYA35_E_LLAVE = 6,      /* HMAC o firma GCM no calzan: llave local mala */
    TUYA35_E_RECHAZO = 7,    /* la lampara contesto con retcode != 0 */
    TUYA35_E_ESPACIO = 8     /* el buffer de salida es chico */
};

/* ------------------------------------------------------------------ API ---- */

/* Lee el estado (DP_QUERY_NEW). Deja en `salida` el JSON tal como lo manda la lampara,
 * p. ej. {"dps":{"20":true,"22":500}}. `llave` = 16 caracteres. Devuelve TUYA35_OK o un codigo de error. */
int tuya35_consulta(const char *ip, const char *llave,
                    char *salida, size_t cap, char *error, size_t capError);

/* Manda dps (JSON de un objeto, p. ej. {"20":true}) con CONTROL_NEW. `salida` (opcional, puede ser NULL)
 * recibe lo que conteste la lampara (puede quedar vacio). */
int tuya35_manda(const char *ip, const char *llave, const char *dpsJson,
                 char *salida, size_t cap, char *error, size_t capError);

/* Igual que las dos de arriba pero con puerto explicito (las pruebas usan un puerto local). */
int tuya35_consulta_puerto(const char *ip, int puerto, const char *llave,
                           char *salida, size_t cap, char *error, size_t capError);
int tuya35_manda_puerto(const char *ip, int puerto, const char *llave, const char *dpsJson,
                        char *salida, size_t cap, char *error, size_t capError);

/* Del JSON de la lampara copia el objeto "dps" como texto ({"20":true,...}) en `salida`.
 * Devuelve su largo (>= 2), -1 si no hay "dps", -2 si no cabe. Sin librerias JSON. */
int tuya35_extrae_dps(const char *json, char *salida, size_t cap);

/* ------------------------------------------- bajo nivel (expuesto para pruebas) ---- */

typedef struct {
    uint32_t seq, cmd, retcode;
    size_t n;                              /* bytes utiles en payload (ya sin el retcode) */
    uint8_t payload[TUYA35_MAX_LARGO];
} tuya35_marco;

/* AES-128-GCM, iv de 12 bytes. cifra: cifrado (n bytes) + tag (16). Acepta cifrado == claro (en el lugar).
 * descifra: verifica el tag ANTES de entregar nada; 0 = bien, -2 = tag malo, -1 = fallo de AES. */
int tuya35_gcm_cifra(const uint8_t llave[16], const uint8_t iv[12],
                     const uint8_t *aad, size_t aadLen,
                     const uint8_t *claro, size_t n, uint8_t *cifrado, uint8_t tag[16]);
int tuya35_gcm_descifra(const uint8_t llave[16], const uint8_t iv[12],
                        const uint8_t *aad, size_t aadLen,
                        const uint8_t *cifrado, size_t n, const uint8_t tag[16], uint8_t *claro);

/* HMAC-SHA256 (salida de 32 bytes). */
int tuya35_hmac(const uint8_t *llave, size_t nLlave, const uint8_t *datos, size_t n, uint8_t salida[32]);

/* Llave de sesion a partir de los dos nonces de 16 bytes. 0 = bien. */
int tuya35_sesion(const uint8_t llaveReal[16], const uint8_t nonceLocal[16],
                  const uint8_t nonceRemoto[16], uint8_t sesion[16]);

/* Payload de CONTROL_NEW: "3.5"+12 ceros + {"protocol":5,"t":T,"data":{"dps":<dps>}}. Devuelve su largo o -1. */
int tuya35_arma_control(const char *dpsJson, long long t, uint8_t *salida, size_t cap);

/* Arma un marco 0x6699 completo con iv explicito. Devuelve su largo o -1 si no cabe. */
int tuya35_arma_marco(const uint8_t llave[16], uint32_t seq, uint32_t cmd, const uint8_t iv[12],
                      const uint8_t *payload, size_t n, uint8_t *salida, size_t cap);

/* Verifica y abre un marco que viene de la lampara (incluye el retcode de 4 bytes cifrado). 0 = bien. */
int tuya35_abre_marco(const uint8_t llave[16], const uint8_t *buf, size_t n,
                      tuya35_marco *m, char *error, size_t capError);

#ifdef __cplusplus
}
#endif

#endif /* TUYA35_H */
