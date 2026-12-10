/* tuya35 — ver tuya35.h. AES/HMAC de CommonCrypto, GCM a mano, sockets BSD con timeout. */
#include "tuya35.h"

#include <CommonCrypto/CommonCryptor.h>
#include <CommonCrypto/CommonHMAC.h>
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#define CMD_NEG_INICIO 3u
#define CMD_NEG_RESP 4u
#define CMD_NEG_FIN 5u
#define CMD_STATUS 8u
#define CMD_CONTROL_NEW 13u
#define CMD_DP_QUERY_NEW 16u

#define CONECTA_MS 3000 /* conexion: <= 4 s pedido, 3 s real */
#define LEE_MS 3000     /* cada espera de lectura/escritura */
#define TOTAL_MS 7000   /* todo el dialogo (conectar + negociar + pedir + leer) */

#define LARGO_CAB 18    /* prefijo(4) + 0000(2) + seq(4) + cmd(4) + largo(4) */
#define LARGO_PIE 4
#define MAX_MARCO (LARGO_CAB + TUYA35_MAX_LARGO + LARGO_PIE)

/* ---------------------------------------------------------------- utilidades */

#if defined(__GNUC__) || defined(__clang__)
__attribute__((format(printf, 4, 5)))
#endif
static int pon_error(char *err, size_t cap, int cod, const char *fmt, ...) {
    if (err && cap > 0) {
        va_list ap;
        va_start(ap, fmt);
        vsnprintf(err, cap, fmt, ap);
        va_end(ap);
    }
    return cod;
}

static uint32_t rd32(const uint8_t *b) {
    return ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) | ((uint32_t)b[2] << 8) | (uint32_t)b[3];
}

static void wr32(uint8_t *b, uint32_t v) {
    b[0] = (uint8_t)(v >> 24);
    b[1] = (uint8_t)(v >> 16);
    b[2] = (uint8_t)(v >> 8);
    b[3] = (uint8_t)v;
}

/* Comparacion en tiempo constante. */
static int igual_ct(const uint8_t *a, const uint8_t *b, size_t n) {
    uint8_t d = 0;
    size_t i;
    for (i = 0; i < n; i++) d |= (uint8_t)(a[i] ^ b[i]);
    return d == 0;
}

static void azar(uint8_t *b, size_t n) {
    arc4random_buf(b, n);
}

static int64_t ahora_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000);
}

static const char *texto_errno(int e, char *buf, size_t n) {
    buf[0] = 0;
    (void)strerror_r(e, buf, n);
    return buf;
}

/* ------------------------------------------------- AES / HMAC (CommonCrypto) */

static int aes_bloque(const uint8_t llave[16], const uint8_t in[16], uint8_t out[16]) {
    size_t movido = 0;
    CCCryptorStatus st = CCCrypt(kCCEncrypt, kCCAlgorithmAES, kCCOptionECBMode,
                                 llave, 16, NULL, in, 16, out, 16, &movido);
    return (st == kCCSuccess && movido == 16) ? 0 : -1;
}

int tuya35_hmac(const uint8_t *llave, size_t nLlave, const uint8_t *datos, size_t n, uint8_t salida[32]) {
    CCHmac(kCCHmacAlgSHA256, llave, nLlave, datos, n, salida);
    return 0;
}

/* ------------------------------------------------------------- AES-GCM a mano */

static void xor16(uint8_t *a, const uint8_t *b) {
    int i;
    for (i = 0; i < 16; i++) a[i] ^= b[i];
}

/* z = x * y en GF(2^128) con la convencion de GCM (NIST SP 800-38D, algoritmo 1). */
static void gf_mul(const uint8_t x[16], const uint8_t y[16], uint8_t z[16]) {
    uint8_t v[16];
    int i, j;
    memcpy(v, y, 16);
    memset(z, 0, 16);
    for (i = 0; i < 128; i++) {
        if ((x[i >> 3] >> (7 - (i & 7))) & 1) xor16(z, v);
        {
            int lsb = v[15] & 1;
            for (j = 15; j > 0; j--) v[j] = (uint8_t)((v[j] >> 1) | (v[j - 1] << 7));
            v[0] = (uint8_t)(v[0] >> 1);
            if (lsb) v[0] ^= 0xE1;
        }
    }
}

/* y = GHASH-parcial(y, datos): procesa en bloques de 16, el ultimo se rellena con ceros. */
static void ghash_datos(const uint8_t h[16], uint8_t y[16], const uint8_t *datos, size_t n) {
    uint8_t blk[16], t[16];
    while (n > 0) {
        size_t k = n < 16 ? n : 16;
        memset(blk, 0, 16);
        memcpy(blk, datos, k);
        xor16(y, blk);
        gf_mul(y, h, t);
        memcpy(y, t, 16);
        datos += k;
        n -= k;
    }
}

static void inc32(uint8_t c[16]) {
    int i;
    for (i = 15; i >= 12; i--) {
        c[i] = (uint8_t)(c[i] + 1);
        if (c[i] != 0) break;
    }
}

/* CTR con contador inicial J0+1 (iv || 00000002), igual que GCM con iv de 12 bytes. Sirve en el lugar. */
static int gcm_ctr(const uint8_t llave[16], const uint8_t iv[12], const uint8_t *in, size_t n, uint8_t *out) {
    uint8_t ctr[16], ks[16];
    size_t i = 0;
    memcpy(ctr, iv, 12);
    ctr[12] = 0; ctr[13] = 0; ctr[14] = 0; ctr[15] = 1;
    while (i < n) {
        size_t k = n - i < 16 ? n - i : 16;
        size_t j;
        inc32(ctr);
        if (aes_bloque(llave, ctr, ks) != 0) return -1;
        for (j = 0; j < k; j++) out[i + j] = (uint8_t)(in[i + j] ^ ks[j]);
        i += k;
    }
    return 0;
}

/* tag = GHASH(aad, cifrado, largos) XOR AES(J0). */
static int gcm_tag(const uint8_t llave[16], const uint8_t iv[12], const uint8_t *aad, size_t aadLen,
                   const uint8_t *cifrado, size_t n, uint8_t tag[16]) {
    uint8_t h[16], cero[16], y[16], j0[16], e[16], largos[16];
    uint64_t la = (uint64_t)aadLen * 8u, lc = (uint64_t)n * 8u;
    int i;
    memset(cero, 0, 16);
    memset(y, 0, 16);
    if (aes_bloque(llave, cero, h) != 0) return -1;
    ghash_datos(h, y, aad, aadLen);
    ghash_datos(h, y, cifrado, n);
    for (i = 0; i < 8; i++) {
        largos[i] = (uint8_t)(la >> (56 - 8 * i));
        largos[8 + i] = (uint8_t)(lc >> (56 - 8 * i));
    }
    ghash_datos(h, y, largos, 16);
    memcpy(j0, iv, 12);
    j0[12] = 0; j0[13] = 0; j0[14] = 0; j0[15] = 1;
    if (aes_bloque(llave, j0, e) != 0) return -1;
    for (i = 0; i < 16; i++) tag[i] = (uint8_t)(y[i] ^ e[i]);
    return 0;
}

int tuya35_gcm_cifra(const uint8_t llave[16], const uint8_t iv[12], const uint8_t *aad, size_t aadLen,
                     const uint8_t *claro, size_t n, uint8_t *cifrado, uint8_t tag[16]) {
    if (gcm_ctr(llave, iv, claro, n, cifrado) != 0) return -1;
    return gcm_tag(llave, iv, aad, aadLen, cifrado, n, tag);
}

int tuya35_gcm_descifra(const uint8_t llave[16], const uint8_t iv[12], const uint8_t *aad, size_t aadLen,
                        const uint8_t *cifrado, size_t n, const uint8_t tag[16], uint8_t *claro) {
    uint8_t calc[16];
    if (gcm_tag(llave, iv, aad, aadLen, cifrado, n, calc) != 0) return -1;
    if (!igual_ct(calc, tag, 16)) return -2;
    return gcm_ctr(llave, iv, cifrado, n, claro);
}

/* --------------------------------------------------- sesion y marcos (memoria) */

int tuya35_sesion(const uint8_t llaveReal[16], const uint8_t nonceLocal[16],
                  const uint8_t nonceRemoto[16], uint8_t sesion[16]) {
    uint8_t x[16], ct[16], tag[16];
    int i;
    for (i = 0; i < 16; i++) x[i] = (uint8_t)(nonceLocal[i] ^ nonceRemoto[i]);
    /* TinyTuya: encrypt(x, iv = nonceLocal[:12])[12:28] = los 16 bytes cifrados (sin iv ni tag) */
    if (tuya35_gcm_cifra(llaveReal, nonceLocal, NULL, 0, x, 16, ct, tag) != 0) return -1;
    memcpy(sesion, ct, 16);
    return 0;
}

int tuya35_arma_control(const char *dpsJson, long long t, uint8_t *salida, size_t cap) {
    int n;
    if (!dpsJson || !salida || cap < 16) return -1;
    memset(salida, 0, 15);
    salida[0] = '3'; salida[1] = '.'; salida[2] = '5'; /* "3.5" + 12 ceros */
    n = snprintf((char *)salida + 15, cap - 15, "{\"protocol\":5,\"t\":%lld,\"data\":{\"dps\":%s}}", t, dpsJson);
    if (n < 0 || (size_t)n >= cap - 15) return -1;
    return 15 + n;
}

int tuya35_arma_marco(const uint8_t llave[16], uint32_t seq, uint32_t cmd, const uint8_t iv[12],
                      const uint8_t *payload, size_t n, uint8_t *salida, size_t cap) {
    size_t largo, total;
    if (n > TUYA35_MAX_PAYLOAD) return -1;
    largo = 12 + n + 16;
    total = LARGO_CAB + largo + LARGO_PIE;
    if (cap < total) return -1;
    salida[0] = 0; salida[1] = 0; salida[2] = 0x66; salida[3] = 0x99;
    salida[4] = 0; salida[5] = 0;
    wr32(salida + 6, seq);
    wr32(salida + 10, cmd);
    wr32(salida + 14, (uint32_t)largo);
    memcpy(salida + 18, iv, 12);
    /* AAD = los 14 bytes entre el prefijo y el iv */
    if (tuya35_gcm_cifra(llave, iv, salida + 4, 14, payload, n, salida + 30, salida + 30 + n) != 0) return -1;
    salida[18 + largo] = 0; salida[18 + largo + 1] = 0;
    salida[18 + largo + 2] = 0x99; salida[18 + largo + 3] = 0x66;
    return (int)total;
}

int tuya35_abre_marco(const uint8_t llave[16], const uint8_t *buf, size_t n,
                      tuya35_marco *m, char *err, size_t errCap) {
    uint32_t largo;
    size_t nct;
    const uint8_t *pie;
    int r;
    if (!llave || !buf || !m) return pon_error(err, errCap, TUYA35_E_ARGUMENTO, "argumentos nulos");
    if (n < LARGO_CAB) return pon_error(err, errCap, TUYA35_E_PROTOCOLO, "marco corto (%lu bytes)", (unsigned long)n);
    if (buf[0] != 0 || buf[1] != 0 || buf[2] != 0x66 || buf[3] != 0x99) {
        return pon_error(err, errCap, TUYA35_E_PROTOCOLO, "la lampara no hablo 3.5 (prefijo de marco inesperado)");
    }
    largo = rd32(buf + 14);
    if (largo < 12 + 16 || largo > TUYA35_MAX_LARGO) {
        return pon_error(err, errCap, TUYA35_E_PROTOCOLO, "marco con largo absurdo: %lu", (unsigned long)largo);
    }
    if (n < (size_t)LARGO_CAB + largo + LARGO_PIE) {
        return pon_error(err, errCap, TUYA35_E_PROTOCOLO, "marco incompleto");
    }
    pie = buf + LARGO_CAB + largo;
    if (pie[0] != 0 || pie[1] != 0 || pie[2] != 0x99 || pie[3] != 0x66) {
        return pon_error(err, errCap, TUYA35_E_PROTOCOLO, "marco sin pie 0x9966");
    }
    nct = (size_t)largo - 12 - 16;
    r = tuya35_gcm_descifra(llave, buf + 18, buf + 4, 14, buf + 30, nct, pie - 16, m->payload);
    if (r != 0) {
        return pon_error(err, errCap, TUYA35_E_LLAVE, "marco con firma GCM invalida (llave local mala?)");
    }
    if (nct < 4) return pon_error(err, errCap, TUYA35_E_PROTOCOLO, "marco sin retcode");
    m->seq = rd32(buf + 6);
    m->cmd = rd32(buf + 10);
    m->retcode = rd32(m->payload);
    memmove(m->payload, m->payload + 4, nct - 4);
    m->n = nct - 4;
    return TUYA35_OK;
}

/* ------------------------------------------------------------------ sockets */

typedef struct {
    int fd;
    int64_t limite;      /* instante (ms monotonicos) en que se acaba todo el dialogo */
    uint8_t real[16];    /* llave local real (negociacion) */
    uint8_t llave[16];   /* llave vigente: la real al inicio, la de sesion despues */
    uint32_t seq;
    char *err;
    size_t errCap;
} cx_t;

/* Espera el fd hasta el instante `hasta` (ms monotonicos). 1 = listo, 0 = se acabo el tiempo, -1 = error. */
static int espera_fd(int fd, short ev, int64_t hasta) {
    struct pollfd p;
    for (;;) {
        int64_t resta = hasta - ahora_ms();
        int r;
        if (resta <= 0) return 0;
        p.fd = fd;
        p.events = ev;
        p.revents = 0;
        r = poll(&p, 1, (int)resta);
        if (r > 0) return 1;
        if (r == 0) return 0;
        if (errno != EINTR) return -1;
    }
}

static void cierra(cx_t *c) {
    if (c->fd >= 0) {
        close(c->fd);
        c->fd = -1;
    }
}

static int conecta(cx_t *c, const char *ip, int puerto) {
    struct sockaddr_in a;
    int fd, fl, uno = 1, r;
    char eb[80];
    memset(&a, 0, sizeof a);
#ifdef __APPLE__
    a.sin_len = sizeof a;
#endif
    a.sin_family = AF_INET;
    a.sin_port = htons((uint16_t)puerto);
    if (inet_pton(AF_INET, ip, &a.sin_addr) != 1) {
        return pon_error(c->err, c->errCap, TUYA35_E_ARGUMENTO, "ip invalida: %s", ip);
    }
    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        int e = errno;
        return pon_error(c->err, c->errCap, TUYA35_E_CONEXION, "no pude abrir el socket: %s", texto_errno(e, eb, sizeof eb));
    }
    fl = fcntl(fd, F_GETFL, 0);
    if (fl < 0 || fcntl(fd, F_SETFL, fl | O_NONBLOCK) < 0) {
        close(fd);
        return pon_error(c->err, c->errCap, TUYA35_E_CONEXION, "no pude poner el socket sin bloqueo");
    }
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &uno, sizeof uno);
#ifdef SO_NOSIGPIPE
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &uno, sizeof uno); /* escribir a un socket cerrado no mata la app */
#endif
    r = connect(fd, (struct sockaddr *)&a, sizeof a);
    if (r != 0) {
        int64_t hasta, w;
        int se = 0;
        socklen_t sl = sizeof se;
        if (errno != EINPROGRESS && errno != EINTR) {
            int e = errno;
            close(fd);
            return pon_error(c->err, c->errCap, TUYA35_E_CONEXION,
                             "no pude conectar con la lampara (%s:%d): %s", ip, puerto, texto_errno(e, eb, sizeof eb));
        }
        hasta = ahora_ms() + CONECTA_MS;
        if (hasta > c->limite) hasta = c->limite;
        w = espera_fd(fd, POLLOUT, hasta);
        if (w == 0) {
            close(fd);
            return pon_error(c->err, c->errCap, TUYA35_E_TIEMPO,
                             "la lampara no contesto a la conexion (%s:%d)", ip, puerto);
        }
        if (w < 0 || getsockopt(fd, SOL_SOCKET, SO_ERROR, &se, &sl) != 0 || se != 0) {
            close(fd);
            return pon_error(c->err, c->errCap, TUYA35_E_CONEXION,
                             "no pude conectar con la lampara (%s:%d): %s", ip, puerto,
                             texto_errno(se != 0 ? se : errno, eb, sizeof eb));
        }
    }
    c->fd = fd;
    return TUYA35_OK;
}

static int envia_todo(cx_t *c, const uint8_t *buf, size_t n) {
    size_t hecho = 0;
    char eb[80];
    while (hecho < n) {
        int64_t hasta = ahora_ms() + LEE_MS;
        ssize_t r;
        int w;
        if (hasta > c->limite) hasta = c->limite;
        w = espera_fd(c->fd, POLLOUT, hasta);
        if (w == 0) return pon_error(c->err, c->errCap, TUYA35_E_TIEMPO, "la lampara no contesto a tiempo (al mandar)");
        if (w < 0) return pon_error(c->err, c->errCap, TUYA35_E_RED, "no pude mandar a la lampara");
#ifdef MSG_NOSIGNAL
        r = send(c->fd, buf + hecho, n - hecho, MSG_NOSIGNAL);
#else
        r = send(c->fd, buf + hecho, n - hecho, 0);
#endif
        if (r < 0) {
            int e = errno;
            if (e == EINTR || e == EAGAIN || e == EWOULDBLOCK) continue;
            return pon_error(c->err, c->errCap, TUYA35_E_RED, "no pude mandar a la lampara: %s", texto_errno(e, eb, sizeof eb));
        }
        hecho += (size_t)r;
    }
    return TUYA35_OK;
}

static int recibe_exacto(cx_t *c, uint8_t *buf, size_t n) {
    size_t hecho = 0;
    char eb[80];
    while (hecho < n) {
        int64_t hasta = ahora_ms() + LEE_MS;
        ssize_t r;
        int w;
        if (hasta > c->limite) hasta = c->limite;
        w = espera_fd(c->fd, POLLIN, hasta);
        if (w == 0) return pon_error(c->err, c->errCap, TUYA35_E_TIEMPO, "la lampara no contesto a tiempo");
        if (w < 0) return pon_error(c->err, c->errCap, TUYA35_E_RED, "se corto la conexion con la lampara");
        r = recv(c->fd, buf + hecho, n - hecho, 0);
        if (r == 0) return pon_error(c->err, c->errCap, TUYA35_E_RED, "la lampara cerro la conexion");
        if (r < 0) {
            int e = errno;
            if (e == EINTR || e == EAGAIN || e == EWOULDBLOCK) continue;
            return pon_error(c->err, c->errCap, TUYA35_E_RED, "se corto la conexion con la lampara: %s", texto_errno(e, eb, sizeof eb));
        }
        hecho += (size_t)r;
    }
    return TUYA35_OK;
}

static int envia(cx_t *c, uint32_t cmd, const uint8_t *payload, size_t n) {
    uint8_t iv[12], buf[MAX_MARCO];
    int t;
    azar(iv, sizeof iv);
    t = tuya35_arma_marco(c->llave, c->seq, cmd, iv, payload, n, buf, sizeof buf);
    if (t < 0) return pon_error(c->err, c->errCap, TUYA35_E_PROTOCOLO, "no pude armar el marco para la lampara");
    c->seq++;
    return envia_todo(c, buf, (size_t)t);
}

static int lee_marco(cx_t *c, tuya35_marco *m) {
    uint8_t buf[MAX_MARCO];
    uint32_t largo;
    int r = recibe_exacto(c, buf, LARGO_CAB);
    if (r != 0) return r;
    if (buf[0] != 0 || buf[1] != 0 || buf[2] != 0x66 || buf[3] != 0x99) {
        return pon_error(c->err, c->errCap, TUYA35_E_PROTOCOLO, "la lampara no hablo 3.5 (prefijo de marco inesperado)");
    }
    largo = rd32(buf + 14);
    if (largo < 12 + 16 || largo > TUYA35_MAX_LARGO) {
        return pon_error(c->err, c->errCap, TUYA35_E_PROTOCOLO, "marco con largo absurdo: %lu", (unsigned long)largo);
    }
    r = recibe_exacto(c, buf + LARGO_CAB, (size_t)largo + LARGO_PIE);
    if (r != 0) return r;
    return tuya35_abre_marco(c->llave, buf, (size_t)LARGO_CAB + largo + LARGO_PIE, m, c->err, c->errCap);
}

/* Lee marcos hasta el que responde a `cmd` (la lampara tambien manda STATUS(8) sueltos); los otros se ignoran. */
static int espera_respuesta(cx_t *c, uint32_t cmd, tuya35_marco *m) {
    for (;;) {
        int r = lee_marco(c, m);
        if (r != 0) return r;
        if (m->cmd == cmd) return TUYA35_OK;
        if (m->cmd == CMD_STATUS && cmd == CMD_CONTROL_NEW && m->retcode == 0) return TUYA35_OK; /* la orden se aplico y lo avisa asi */
    }
}

static int negocia(cx_t *c) {
    uint8_t nl[16], nr[16], esperado[32], fin[32];
    tuya35_marco m;
    int r;
    azar(nl, sizeof nl);
    r = envia(c, CMD_NEG_INICIO, nl, sizeof nl);
    if (r != 0) return r;
    r = lee_marco(c, &m);
    if (r != 0) return r;
    if (m.cmd != CMD_NEG_RESP) {
        return pon_error(c->err, c->errCap, TUYA35_E_PROTOCOLO,
                         "la lampara no hablo 3.5 (respuesta %lu a la negociacion)", (unsigned long)m.cmd);
    }
    if (m.n < 48) {
        return pon_error(c->err, c->errCap, TUYA35_E_PROTOCOLO,
                         "negociacion de llave: respuesta corta (%lu bytes)", (unsigned long)m.n);
    }
    memcpy(nr, m.payload, 16);
    tuya35_hmac(c->real, 16, nl, 16, esperado);
    if (!igual_ct(esperado, m.payload + 16, 32)) {
        return pon_error(c->err, c->errCap, TUYA35_E_LLAVE, "negociacion de llave: HMAC no coincide (llave local mala?)");
    }
    tuya35_hmac(c->real, 16, nr, 16, fin);
    r = envia(c, CMD_NEG_FIN, fin, sizeof fin);
    if (r != 0) return r;
    if (tuya35_sesion(c->real, nl, nr, c->llave) != 0) {
        return pon_error(c->err, c->errCap, TUYA35_E_LLAVE, "no pude derivar la llave de sesion");
    }
    return TUYA35_OK;
}

/* Abre el socket, negocia la sesion, manda un comando y espera su respuesta. Cierra siempre. */
static int dialogo(const char *ip, int puerto, const char *llave, uint32_t cmd,
                   const uint8_t *payload, size_t n, tuya35_marco *resp, char *err, size_t errCap) {
    cx_t c;
    size_t ll;
    int r;
    memset(&c, 0, sizeof c);
    c.fd = -1;
    c.err = err;
    c.errCap = errCap;
    c.seq = 1;
    if (!ip || !llave || !resp) return pon_error(err, errCap, TUYA35_E_ARGUMENTO, "falta ip o llave");
    ll = strlen(llave);
    if (ll != 16) {
        return pon_error(err, errCap, TUYA35_E_ARGUMENTO,
                         "la llave local debe tener 16 caracteres (tiene %lu)", (unsigned long)ll);
    }
    memcpy(c.real, llave, 16);
    memcpy(c.llave, llave, 16);
    c.limite = ahora_ms() + TOTAL_MS;
    r = conecta(&c, ip, puerto);
    if (r == 0) r = negocia(&c);
    if (r == 0) r = envia(&c, cmd, payload, n);
    if (r == 0) r = espera_respuesta(&c, cmd, resp);
    cierra(&c);
    memset(c.real, 0, sizeof c.real);
    memset(c.llave, 0, sizeof c.llave);
    return r;
}

/* Texto del payload sin el encabezado "3.5"+12 ceros (si viene) y sin espacios en los bordes. Devuelve el largo o -1. */
static int texto_json(const tuya35_marco *m, char *salida, size_t cap) {
    size_t ini = 0, fin = m->n, n;
    if (fin >= 15 && memcmp(m->payload, "3.5", 3) == 0) ini = 15;
    while (ini < fin && m->payload[ini] <= 0x20) ini++;
    while (fin > ini && m->payload[fin - 1] <= 0x20) fin--;
    n = fin - ini;
    if (n + 1 > cap) return -1;
    memcpy(salida, m->payload + ini, n);
    salida[n] = 0;
    return (int)n;
}

static int dps_valido(const char *s) {
    size_t n = strlen(s), i;
    if (n < 2 || n > TUYA35_MAX_DPS) return 0;
    if (s[0] != '{' || s[n - 1] != '}') return 0;
    for (i = 0; i < n; i++) {
        unsigned char ch = (unsigned char)s[i];
        if (ch < 0x20 || ch == 0x7F) return 0;
    }
    return 1;
}

/* ---------------------------------------------------------------------- API */

int tuya35_consulta_puerto(const char *ip, int puerto, const char *llave,
                           char *salida, size_t cap, char *error, size_t capError) {
    tuya35_marco m;
    int r, n;
    if (error && capError > 0) error[0] = 0;
    if (!salida || cap == 0) return pon_error(error, capError, TUYA35_E_ARGUMENTO, "falta el buffer de salida");
    salida[0] = 0;
    r = dialogo(ip, puerto, llave, CMD_DP_QUERY_NEW, (const uint8_t *)"{}", 2, &m, error, capError);
    if (r != 0) return r;
    if (m.retcode != 0) {
        return pon_error(error, capError, TUYA35_E_RECHAZO, "la lampara rechazo la consulta (retcode %lu)", (unsigned long)m.retcode);
    }
    n = texto_json(&m, salida, cap);
    if (n < 0) return pon_error(error, capError, TUYA35_E_ESPACIO, "la respuesta de la lampara no cabe en el buffer");
    if (n == 0) return pon_error(error, capError, TUYA35_E_PROTOCOLO, "la lampara contesto vacio a la consulta");
    return TUYA35_OK;
}

int tuya35_consulta(const char *ip, const char *llave, char *salida, size_t cap, char *error, size_t capError) {
    return tuya35_consulta_puerto(ip, TUYA35_PUERTO, llave, salida, cap, error, capError);
}

int tuya35_manda_puerto(const char *ip, int puerto, const char *llave, const char *dpsJson,
                        char *salida, size_t cap, char *error, size_t capError) {
    tuya35_marco m;
    uint8_t pl[TUYA35_MAX_DPS + 96];
    int r, n;
    if (error && capError > 0) error[0] = 0;
    if (salida && cap > 0) salida[0] = 0;
    if (!dpsJson || !dps_valido(dpsJson)) return pon_error(error, capError, TUYA35_E_ARGUMENTO, "dps invalido (se espera un objeto JSON en una linea)");
    n = tuya35_arma_control(dpsJson, (long long)time(NULL), pl, sizeof pl);
    if (n < 0) return pon_error(error, capError, TUYA35_E_ARGUMENTO, "dps demasiado largo");
    r = dialogo(ip, puerto, llave, CMD_CONTROL_NEW, pl, (size_t)n, &m, error, capError);
    if (r != 0) return r;
    if (m.retcode != 0) {
        return pon_error(error, capError, TUYA35_E_RECHAZO, "la lampara rechazo la orden (retcode %lu)", (unsigned long)m.retcode);
    }
    if (salida && cap > 0 && texto_json(&m, salida, cap) < 0) salida[0] = 0; /* la orden ya se aplico: si no cabe la respuesta, se omite */
    return TUYA35_OK;
}

int tuya35_manda(const char *ip, const char *llave, const char *dpsJson,
                 char *salida, size_t cap, char *error, size_t capError) {
    return tuya35_manda_puerto(ip, TUYA35_PUERTO, llave, dpsJson, salida, cap, error, capError);
}

int tuya35_extrae_dps(const char *json, char *salida, size_t cap) {
    const char *k, *ini, *p;
    int prof = 0, enTexto = 0;
    if (!json || !salida || cap == 0) return -1;
    salida[0] = 0;
    k = strstr(json, "\"dps\"");
    if (!k) return -1;
    ini = strchr(k, '{');
    if (!ini) return -1;
    for (p = ini; *p; p++) {
        char ch = *p;
        if (enTexto) {
            if (ch == '\\') { if (p[1]) p++; }
            else if (ch == '"') enTexto = 0;
        } else if (ch == '"') {
            enTexto = 1;
        } else if (ch == '{') {
            prof++;
        } else if (ch == '}') {
            prof--;
            if (prof == 0) {
                size_t n = (size_t)(p - ini) + 1;
                if (n + 1 > cap) return -2;
                memcpy(salida, ini, n);
                salida[n] = 0;
                return (int)n;
            }
        }
    }
    return -1;
}
