/*
 * prueba_tuya35.c — pruebas del nucleo Panel/tuya35.c (Tuya 3.5). Solo para macOS (CommonCrypto).
 *
 * Compilar y correr desde la carpeta panel/ios (asi lo hace .github/workflows/compilar.yml):
 *
 *   clang -Wall -Wextra -IPanel pruebas/prueba_tuya35.c Panel/tuya35.c -o prueba && ./prueba
 *
 * Sale con codigo != 0 si algo no calza.
 *
 * Que valida:
 *   1. AES-GCM a mano contra vectores NIST (casos 1, 2 y 4 de AES-128) y contra pycryptodome/cryptography
 *      con largos que no son multiplo de 16 y AAD de 14 bytes (el de Tuya); rechazo de tag/cifrado/AAD alterados.
 *   2. HMAC-SHA256 (RFC 4231, caso 1).
 *   3. Llave de sesion, payload de CONTROL_NEW y marcos 0x6699 completos (negociacion, consulta, control)
 *      armados con llave/nonce/iv/seq/reloj fijos y comparados BYTE A BYTE con lo que arma TinyTuya 1.20
 *      (su propio Device._encode_message y pack_message).
 *   4. Apertura de marcos que arma TinyTuya como si fueran de la lampara (con retcode), y rechazo de marcos
 *      corruptos, truncados, con otra llave o con largos absurdos.
 *   5. Una lampara FALSA en loopback (hilo + socket en 127.0.0.1) que habla 3.5 con las mismas primitivas:
 *      negociacion completa, consulta (ignorando un STATUS suelto), control, rechazo con retcode, llave mala,
 *      lampara muda (timeout, sin colgarse), puerto cerrado y argumentos invalidos.
 *
 * Los vectores salen de pruebas/genera_vectores_tuya35.py (llaves inventadas, nada de la lampara real).
 * El iv fijo "0123456789ab" es el que usa TinyTuya cuando su logger de crypto esta en DEBUG.
 */
#include "tuya35.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

typedef struct { const char *k, *iv, *aad, *pt, *ct, *tag; } caso_gcm;

/* ---- generado por genera_vectores_tuya35.py (TinyTuya 1.20.0) ---- */
static const caso_gcm CASOS_GCM[] = {
    {"00000000000000000000000000000000", "000000000000000000000000", "", "", "", "58e2fccefa7e3061367f1d57a4e7455a"},
    {"00000000000000000000000000000000", "000000000000000000000000", "", "00000000000000000000000000000000", "0388dace60b6a392f328c2b971b2fe78", "ab6e47d42cec13bdf53a67b21257bddf"},
    {"feffe9928665731c6d6a8f9467308308", "cafebabefacedbaddecaf888", "feedfacedeadbeeffeedfacedeadbeefabaddad2", "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39", "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091", "5bc94fbc3221a5db94fae95ae7121a47"},
    {"030a11181f262d343b424950575e656c", "05101b26313c47525d68737e", "0e1114171a1d202326292c2f3235", "01", "ee", "027cfd8bbb3080fb43daf1fddeaee505"},
    {"030a11181f262d343b424950575e656c", "05101b26313c47525d68737e", "0e1114171a1d202326292c2f3235", "0f1c293643505d6a7784919eabb8c5", "e0540bf0e3f6fd253b1c9784488789", "13b7ec84469105ecc795fe4d17b08055"},
    {"030a11181f262d343b424950575e656c", "05101b26313c47525d68737e", "0e1114171a1d202326292c2f3235", "101d2a3744515e6b7885929facb9c6d3", "ff5508f1e4f7fe24341d94854f868a50", "d85c3ab76e4e97a3e524ec9d06bc097f"},
    {"030a11181f262d343b424950575e656c", "05101b26313c47525d68737e", "0e1114171a1d202326292c2f3235", "111e2b3845525f6c798693a0adbac7d4e1", "fe5609fee5f4ff23351e95ba4e858b57fa", "2d8fcdf277b25144dc2100834d11d5c4"},
    {"030a11181f262d343b424950575e656c", "05101b26313c47525d68737e", "05080b0e11", "1f2c394653606d7a8794a1aebbc8d5e2effc091623303d4a5764717e8b98a5", "f0641b80f3c6cd35cb0ca7b458f79961f4abd3e6e0efa0df76f2c71fac9836", "f5eee57bda09842123a26b5c05483734"},
    {"030a11181f262d343b424950575e656c", "05101b26313c47525d68737e", "0e1114171a1d202326292c2f3235", "212e3b4855626f7c8996a3b0bdcad7e4f1fe0b1825323f4c596673808d9aa7b4c1", "ce66198ef5c4cf33c50ea5aa5ef59b67eaa9d1e8e6eda2d978f0c5e1aa9a340398", "6451d72c1662000b4cbab88fdb0162b1"},
    {"030a11181f262d343b424950575e656c", "05101b26313c47525d68737e", "0e1114171a1d202326292c2f3235", "64717e8b98a5b2bfccd9e6f3000d1a2734414e5b6875828f9ca9b6c3d0ddeaf704111e2b3845525f6c798693a0adbac7d4e1eefb0815222f3c495663707d8a97a4b1becbd8e5f2ff0c192633404d5a6774818e9ba8b5c2cfdce9f603101d2a3744515e6b", "8b395c4d380312f08041e0e9e33256a42f1694ababaa1f1abd3f00a2f7dd79405d79e118afdc31ca57dfd4ea6fa15670e92b501fa5ba8b5c83e23c51f212143bb6c5bc776d964e3daf27560837cc3522775f74fc3b526e801458c08a486c4efa4ec21aaa", "8df56e66fb435d192cd0d4c3317a3d1c"},
    {"030a11181f262d343b424950575e656c", "05101b26313c47525d68737e", "", "01", "ee", "a827167635cd37f6e2e2e3857d359742"},
    {"030a11181f262d343b424950575e656c", "05101b26313c47525d68737e", "101316191c1f2225282b2e3134373a3d", "303d4a5764717e8b98a5b2bfccd9e6f3000d1a2734414e5b6875828f9ca9b6c3d0ddeaf704111e2b3845525f6c798693", "df756891c4d7dec4d43db4a52fe6aa701b5ac0d7f79ed3ce49e334eebba9257489b515c493887dbe03e30026a3756a24", "cded83a9f5a57257f58652e37a74b0ea"},
};
#define V_HMAC_LLAVE "0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"
#define V_HMAC_DATOS "4869205468657265"
#define V_HMAC_SALIDA "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"
#define V_LLAVE_REAL "456767546573742d4b65792d30303031"
#define V_NONCE_LOCAL "101112131415161718191a1b1c1d1e1f"
#define V_NONCE_REMOTO "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf"
#define V_SESION "46066e23014c1260d6850516652c5bc9"
#define V_HMAC_NL "1d0e4b246370fd1818ac8e21e174bee96f46b400acf3e5ce602b61cb6e34e089"
#define V_HMAC_NR "12a6fda92ea10d80ae623bce5873e917885c83a679b3c27191d7776c5b43a955"
#define V_IV_FIJO "303132333435363738396162"
#define F_NEG_RESP "0000669900000000000100000004000000504142434445464748494a4b4cad4f1339c6f022ad8095fdeb24bfa58c0836dd87bdf6509e9333604c19a7e93832030cb867e8e6bf194a9a9f30ab5affc0279f1dfed257ebfdd065dde47b9b8aae70607800009966"
#define F_NEG_INICIO "00006699000000000001000000030000002c303132333435363738396162ada7edc306c4d4abbe0f57efff5a71ae41f290bcdcf8caea94df81789002523500009966"
#define F_NEG_FIN "00006699000000000002000000050000003c303132333435363738396162af1002793c70cf3c0874763abb3486a6a2e936d4b902fc61eb5f95bd8c03afe0cd84f860cbe5803f1da4fae23d0a52ed00009966"
#define F_CONSULTA "00006699000000000003000000100000001e303132333435363738396162f8bc20465907718aaba4eaf47f2f5451b68700009966"
#define DPS_20 "{\"20\":true}"
#define P_CONTROL_20 "332e350000000000000000000000007b2270726f746f636f6c223a352c2274223a313730303030303030302c2264617461223a7b22647073223a7b223230223a747275657d7d7d"
#define F_CONTROL_20 "000066990000000000030000000d00000063303132333435363738396162b0ef35ae224a22b322f0978e341ff82098b5786c5524abe359af79926992caa2eeec8a18c0b3abd54129f4f2f16f6cd39dd7376be924fc6afef33ec2d12278ec8ae850b79903d3677389b238f958f1eeac6c449bce58ac00009966"
#define DPS_22 "{\"20\":true,\"22\":500}"
#define P_CONTROL_22 "332e350000000000000000000000007b2270726f746f636f6c223a352c2274223a313730303030303030302c2264617461223a7b22647073223a7b223230223a747275652c223232223a3530307d7d7d"
#define F_CONTROL_22 "000066990000000000030000000d0000006c303132333435363738396162b0ef35ae224a22b322f0978e341ff82098b5786c5524abe359af79926992caa2eeec8a18c0b3abd54129f4f2f16f6cd39dd7376be924fc6afef33ec2d12278ec8ae850b7c85c9c6af75617fcfa0724a6b8f3f6d1595b9280dbea8cc5f29f490e00009966"
#define T_FIJO "1700000000"
#define ESTADO_JSON "{\"dps\":{\"20\":true,\"21\":\"white\",\"22\":500,\"23\":300}}"
#define F_R_CONSULTA "0000669900000000000700000010000000524c4d4e4f5051525354555657ee0abe14dc089a2e0595eb2823a19e356ba81c28ca12a205659e02ef9f03b0797cbea38c50d47fe3e2edf259b8151be59a575495423bf69a82f0901f8c9bd3a65553b7173df600009966"
#define F_R_ACK "000066990000000000080000000d0000002058595a3031323334353637381193c20c189690d26546040ba98f879a1c388db900009966"
#define F_R_RECHAZO "000066990000000000090000000d000000206162636465666768696a6b6c30964e1a33a0d9465fd36a9420ebcf994965464c00009966"


/* ------------------------------------------------------------------ ayudas */

static int fallos = 0, pruebas = 0;

#define CHEQUEA(cond, ...) \
    do { \
        pruebas++; \
        if (!(cond)) { \
            fallos++; \
            printf("FALLA  %s:%d  ", __FILE__, __LINE__); \
            printf(__VA_ARGS__); \
            printf("\n"); \
        } \
    } while (0)

static int nibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return 0;
}

/* hex -> bytes; devuelve cuantos. */
static size_t hex(const char *s, uint8_t *out, size_t cap) {
    size_t n = strlen(s) / 2, i;
    if (n > cap) {
        printf("FALLA  vector demasiado largo para su buffer (%lu > %lu)\n", (unsigned long)n, (unsigned long)cap);
        exit(2);
    }
    for (i = 0; i < n; i++) out[i] = (uint8_t)((nibble(s[2 * i]) << 4) | nibble(s[2 * i + 1]));
    return n;
}

static void compara(const char *que, const uint8_t *a, size_t na, const uint8_t *b, size_t nb) {
    CHEQUEA(na == nb && (na == 0 || memcmp(a, b, na) == 0), "%s: no calza (largos %lu y %lu)", que,
            (unsigned long)na, (unsigned long)nb);
}

static int64_t ahora_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000);
}

/* ------------------------------------------------------------------ AES-GCM */

static void prueba_gcm(void) {
    size_t i, nCasos = sizeof CASOS_GCM / sizeof CASOS_GCM[0];
    for (i = 0; i < nCasos; i++) {
        const caso_gcm *c = &CASOS_GCM[i];
        uint8_t k[16], iv[12], aad[64], pt[256], ct[256], tag[16], obt[256], tg[16], mal[256];
        size_t nk = hex(c->k, k, sizeof k), niv = hex(c->iv, iv, sizeof iv);
        size_t naad = hex(c->aad, aad, sizeof aad), npt = hex(c->pt, pt, sizeof pt);
        size_t nct = hex(c->ct, ct, sizeof ct), ntag = hex(c->tag, tag, sizeof tag);
        int r;
        CHEQUEA(nk == 16 && niv == 12 && ntag == 16 && nct == npt, "caso GCM %lu: vector mal formado", (unsigned long)i);

        memset(obt, 0xEE, sizeof obt);
        r = tuya35_gcm_cifra(k, iv, aad, naad, pt, npt, obt, tg);
        CHEQUEA(r == 0, "caso GCM %lu: cifra devolvio %d", (unsigned long)i, r);
        compara("GCM cifrado", obt, npt, ct, nct);
        compara("GCM tag", tg, 16, tag, 16);

        /* en el lugar (claro == cifrado) */
        memcpy(mal, pt, npt);
        r = tuya35_gcm_cifra(k, iv, aad, naad, mal, npt, mal, tg);
        CHEQUEA(r == 0, "caso GCM %lu: cifra en el lugar devolvio %d", (unsigned long)i, r);
        compara("GCM cifrado en el lugar", mal, npt, ct, nct);
        compara("GCM tag en el lugar", tg, 16, tag, 16);

        r = tuya35_gcm_descifra(k, iv, aad, naad, ct, nct, tag, obt);
        CHEQUEA(r == 0, "caso GCM %lu: descifra devolvio %d", (unsigned long)i, r);
        compara("GCM claro", obt, npt, pt, npt);

        memcpy(tg, tag, 16);
        tg[0] ^= 0x01;
        r = tuya35_gcm_descifra(k, iv, aad, naad, ct, nct, tg, obt);
        CHEQUEA(r == -2, "caso GCM %lu: tag alterado debia dar -2 y dio %d", (unsigned long)i, r);
        memcpy(tg, tag, 16);
        tg[15] ^= 0x80;
        r = tuya35_gcm_descifra(k, iv, aad, naad, ct, nct, tg, obt);
        CHEQUEA(r == -2, "caso GCM %lu: ultimo byte del tag alterado debia dar -2 y dio %d", (unsigned long)i, r);
        if (nct > 0) {
            memcpy(mal, ct, nct);
            mal[nct - 1] ^= 0x01;
            r = tuya35_gcm_descifra(k, iv, aad, naad, mal, nct, tag, obt);
            CHEQUEA(r == -2, "caso GCM %lu: cifrado alterado debia dar -2 y dio %d", (unsigned long)i, r);
        }
        if (naad > 0) {
            uint8_t aad2[64];
            memcpy(aad2, aad, naad);
            aad2[0] ^= 0x01;
            r = tuya35_gcm_descifra(k, iv, aad2, naad, ct, nct, tag, obt);
            CHEQUEA(r == -2, "caso GCM %lu: AAD alterado debia dar -2 y dio %d", (unsigned long)i, r);
        }
    }
}

/* ------------------------------------------------------------ HMAC y sesion */

static void prueba_hmac_y_sesion(void) {
    uint8_t k[32], d[32], esp[32], obt[32], real[16], nl[16], nr[16], ses[16], sesEsp[16];
    size_t nk = hex(V_HMAC_LLAVE, k, sizeof k), nd = hex(V_HMAC_DATOS, d, sizeof d), ne = hex(V_HMAC_SALIDA, esp, sizeof esp);
    CHEQUEA(tuya35_hmac(k, nk, d, nd, obt) == 0, "hmac devolvio error");
    compara("HMAC-SHA256 RFC 4231 caso 1", obt, 32, esp, ne);

    hex(V_LLAVE_REAL, real, sizeof real);
    hex(V_NONCE_LOCAL, nl, sizeof nl);
    hex(V_NONCE_REMOTO, nr, sizeof nr);
    hex(V_SESION, sesEsp, sizeof sesEsp);
    CHEQUEA(tuya35_sesion(real, nl, nr, ses) == 0, "sesion devolvio error");
    compara("llave de sesion (TinyTuya)", ses, 16, sesEsp, 16);

    hex(V_HMAC_NL, esp, sizeof esp);
    tuya35_hmac(real, 16, nl, 16, obt);
    compara("HMAC(real, nonce local)", obt, 32, esp, 32);
    hex(V_HMAC_NR, esp, sizeof esp);
    tuya35_hmac(real, 16, nr, 16, obt);
    compara("HMAC(real, nonce remoto)", obt, 32, esp, 32);
}

/* ------------------------------------------ payload y marcos del cliente (TinyTuya) */

static void prueba_control_y_marcos(void) {
    uint8_t real[16], ses[16], iv[12], nl[16], hnr[32], esp[512], pl[256], obt[512];
    int n;
    size_t ne;
    hex(V_LLAVE_REAL, real, sizeof real);
    hex(V_SESION, ses, sizeof ses);
    hex(V_IV_FIJO, iv, sizeof iv);
    hex(V_NONCE_LOCAL, nl, sizeof nl);
    hex(V_HMAC_NR, hnr, sizeof hnr);

    /* payload de CONTROL_NEW: "3.5" + 12 ceros + json con el reloj fijo */
    ne = hex(P_CONTROL_20, esp, sizeof esp);
    n = tuya35_arma_control(DPS_20, atoll(T_FIJO), obt, sizeof obt);
    CHEQUEA(n > 0, "arma_control(20) devolvio %d", n);
    compara("payload CONTROL {20}", obt, (size_t)(n > 0 ? n : 0), esp, ne);
    ne = hex(P_CONTROL_22, esp, sizeof esp);
    n = tuya35_arma_control(DPS_22, atoll(T_FIJO), obt, sizeof obt);
    CHEQUEA(n > 0, "arma_control(20,22) devolvio %d", n);
    compara("payload CONTROL {20,22}", obt, (size_t)(n > 0 ? n : 0), esp, ne);
    CHEQUEA(tuya35_arma_control(DPS_20, 1, obt, 20) < 0, "arma_control con buffer chico debia fallar");

    /* negociacion */
    ne = hex(F_NEG_INICIO, esp, sizeof esp);
    n = tuya35_arma_marco(real, 1, 3, iv, nl, 16, obt, sizeof obt);
    compara("marco NEG_INICIO", obt, (size_t)(n > 0 ? n : 0), esp, ne);
    ne = hex(F_NEG_FIN, esp, sizeof esp);
    n = tuya35_arma_marco(real, 2, 5, iv, hnr, 32, obt, sizeof obt);
    compara("marco NEG_FIN", obt, (size_t)(n > 0 ? n : 0), esp, ne);

    /* consulta y control con la llave de sesion */
    ne = hex(F_CONSULTA, esp, sizeof esp);
    n = tuya35_arma_marco(ses, 3, 16, iv, (const uint8_t *)"{}", 2, obt, sizeof obt);
    compara("marco DP_QUERY_NEW", obt, (size_t)(n > 0 ? n : 0), esp, ne);

    ne = hex(F_CONTROL_20, esp, sizeof esp);
    hex(P_CONTROL_20, pl, sizeof pl);
    n = tuya35_arma_marco(ses, 3, 13, iv, pl, strlen(P_CONTROL_20) / 2, obt, sizeof obt);
    compara("marco CONTROL_NEW {20}", obt, (size_t)(n > 0 ? n : 0), esp, ne);
    ne = hex(F_CONTROL_22, esp, sizeof esp);
    hex(P_CONTROL_22, pl, sizeof pl);
    n = tuya35_arma_marco(ses, 3, 13, iv, pl, strlen(P_CONTROL_22) / 2, obt, sizeof obt);
    compara("marco CONTROL_NEW {20,22}", obt, (size_t)(n > 0 ? n : 0), esp, ne);

    CHEQUEA(tuya35_arma_marco(ses, 3, 16, iv, (const uint8_t *)"{}", 2, obt, 20) < 0, "arma_marco con buffer chico debia fallar");
}

/* ------------------------------------------ marcos que manda la lampara (TinyTuya) */

static void prueba_abre_marcos(void) {
    uint8_t real[16], ses[16], f[512], esp[128], nr[16], hnl[32];
    tuya35_marco m;
    char err[160], dps[128];
    size_t nf, i;
    int r;
    hex(V_LLAVE_REAL, real, sizeof real);
    hex(V_SESION, ses, sizeof ses);
    hex(V_NONCE_REMOTO, nr, sizeof nr);
    hex(V_HMAC_NL, hnl, sizeof hnl);

    nf = hex(F_NEG_RESP, f, sizeof f);
    r = tuya35_abre_marco(real, f, nf, &m, err, sizeof err);
    CHEQUEA(r == 0, "abre NEG_RESP: %d (%s)", r, err);
    CHEQUEA(m.cmd == 4 && m.seq == 1 && m.retcode == 0 && m.n == 48, "NEG_RESP: cmd=%lu seq=%lu ret=%lu n=%lu",
            (unsigned long)m.cmd, (unsigned long)m.seq, (unsigned long)m.retcode, (unsigned long)m.n);
    memcpy(esp, nr, 16);
    memcpy(esp + 16, hnl, 32);
    compara("payload NEG_RESP = nonce remoto + HMAC", m.payload, m.n, esp, 48);

    nf = hex(F_R_CONSULTA, f, sizeof f);
    r = tuya35_abre_marco(ses, f, nf, &m, err, sizeof err);
    CHEQUEA(r == 0, "abre respuesta de consulta: %d (%s)", r, err);
    CHEQUEA(m.cmd == 16 && m.seq == 7 && m.retcode == 0, "consulta: cmd=%lu seq=%lu ret=%lu",
            (unsigned long)m.cmd, (unsigned long)m.seq, (unsigned long)m.retcode);
    compara("payload de la consulta", m.payload, m.n, (const uint8_t *)ESTADO_JSON, strlen(ESTADO_JSON));
    r = tuya35_extrae_dps(ESTADO_JSON, dps, sizeof dps);
    CHEQUEA(r > 0 && strcmp(dps, "{\"20\":true,\"21\":\"white\",\"22\":500,\"23\":300}") == 0, "extrae_dps del estado: %d '%s'", r, dps);

    nf = hex(F_R_ACK, f, sizeof f);
    r = tuya35_abre_marco(ses, f, nf, &m, err, sizeof err);
    CHEQUEA(r == 0 && m.cmd == 13 && m.seq == 8 && m.retcode == 0 && m.n == 0, "ack de control: r=%d cmd=%lu n=%lu",
            r, (unsigned long)m.cmd, (unsigned long)m.n);
    nf = hex(F_R_RECHAZO, f, sizeof f);
    r = tuya35_abre_marco(ses, f, nf, &m, err, sizeof err);
    CHEQUEA(r == 0 && m.cmd == 13 && m.retcode == 1 && m.n == 0, "rechazo: r=%d ret=%lu", r, (unsigned long)m.retcode);

    /* marcos malos: siempre error, nunca texto */
    nf = hex(F_R_CONSULTA, f, sizeof f);
    r = tuya35_abre_marco(real, f, nf, &m, err, sizeof err);
    CHEQUEA(r == TUYA35_E_LLAVE, "llave equivocada debia dar E_LLAVE y dio %d", r);
    {
        static const struct { size_t idx; int esperado; const char *que; } alterar[] = {
            { 2, TUYA35_E_PROTOCOLO, "prefijo" },
            { 5, TUYA35_E_LLAVE, "campo 0000 del encabezado (AAD)" },
            { 9, TUYA35_E_LLAVE, "seq (AAD)" },
            { 13, TUYA35_E_LLAVE, "cmd (AAD)" },
            { 20, TUYA35_E_LLAVE, "iv" },
            { 32, TUYA35_E_LLAVE, "cifrado" },
        };
        uint8_t g[512];
        for (i = 0; i < sizeof alterar / sizeof alterar[0]; i++) {
            memcpy(g, f, nf);
            g[alterar[i].idx] ^= 0x01;
            r = tuya35_abre_marco(ses, g, nf, &m, err, sizeof err);
            CHEQUEA(r == alterar[i].esperado, "marco con %s alterado: esperaba %d y dio %d", alterar[i].que, alterar[i].esperado, r);
        }
        memcpy(g, f, nf);
        g[nf - 5] ^= 0x01; /* ultimo byte del tag */
        r = tuya35_abre_marco(ses, g, nf, &m, err, sizeof err);
        CHEQUEA(r == TUYA35_E_LLAVE, "marco con tag alterado: esperaba E_LLAVE y dio %d", r);
        memcpy(g, f, nf);
        g[nf - 1] ^= 0x01; /* pie 0x9966 */
        r = tuya35_abre_marco(ses, g, nf, &m, err, sizeof err);
        CHEQUEA(r == TUYA35_E_PROTOCOLO, "marco sin pie: esperaba E_PROTOCOLO y dio %d", r);
        r = tuya35_abre_marco(ses, f, nf - 1, &m, err, sizeof err);
        CHEQUEA(r == TUYA35_E_PROTOCOLO, "marco truncado: esperaba E_PROTOCOLO y dio %d", r);
        r = tuya35_abre_marco(ses, f, 10, &m, err, sizeof err);
        CHEQUEA(r == TUYA35_E_PROTOCOLO, "marco de 10 bytes: esperaba E_PROTOCOLO y dio %d", r);
        memcpy(g, f, nf);
        g[14] = 0; g[15] = 0; g[16] = 0xFF; g[17] = 0xFF; /* largo absurdo */
        r = tuya35_abre_marco(ses, g, nf, &m, err, sizeof err);
        CHEQUEA(r == TUYA35_E_PROTOCOLO, "largo gigante: esperaba E_PROTOCOLO y dio %d", r);
        g[14] = 0; g[15] = 0; g[16] = 0; g[17] = 5; /* largo menor que iv + tag */
        r = tuya35_abre_marco(ses, g, nf, &m, err, sizeof err);
        CHEQUEA(r == TUYA35_E_PROTOCOLO, "largo diminuto: esperaba E_PROTOCOLO y dio %d", r);
    }
}

static void prueba_extrae_dps(void) {
    char s[64];
    int r;
    r = tuya35_extrae_dps("{\"dps\":{\"20\":true,\"21\":\"a}b\"}}", s, sizeof s);
    CHEQUEA(r > 0 && strcmp(s, "{\"20\":true,\"21\":\"a}b\"}") == 0, "extrae_dps con llave dentro de un texto: %d '%s'", r, s);
    r = tuya35_extrae_dps("{\"x\":1,\"dps\":{\"q\":\"\\\"}\"},\"t\":2}", s, sizeof s);
    CHEQUEA(r > 0 && strcmp(s, "{\"q\":\"\\\"}\"}") == 0, "extrae_dps con comilla escapada: %d '%s'", r, s);
    r = tuya35_extrae_dps("{\"dps\":{\"a\":{\"b\":1}}}", s, sizeof s);
    CHEQUEA(r > 0 && strcmp(s, "{\"a\":{\"b\":1}}") == 0, "extrae_dps anidado: %d '%s'", r, s);
    CHEQUEA(tuya35_extrae_dps("{\"x\":1}", s, sizeof s) == -1, "extrae_dps sin dps debia dar -1");
    CHEQUEA(tuya35_extrae_dps("{\"dps\":1}", s, sizeof s) == -1, "extrae_dps sin objeto debia dar -1");
    CHEQUEA(tuya35_extrae_dps("{\"dps\":{\"a\":1", s, sizeof s) == -1, "extrae_dps sin cerrar debia dar -1");
    CHEQUEA(tuya35_extrae_dps("{\"dps\":{\"a\":1}}", s, 4) == -2, "extrae_dps con buffer chico debia dar -2");
    CHEQUEA(tuya35_extrae_dps(NULL, s, sizeof s) == -1, "extrae_dps con NULL debia dar -1");
}

/* -------------------------------------------------- lampara falsa en loopback */

enum { L_CONSULTA = 0, L_CONTROL = 1, L_MUDA = 2, L_RECHAZA = 3 };

typedef struct {
    int escucha;
    int puerto;
    int modo;
    uint8_t llave[16];   /* llave local REAL que cree tener la lampara */
    int fin;             /* 0 = la conversacion del lado lampara salio bien */
    char json[1024];     /* lo que llego en CONTROL_NEW, sin el "3.5"+12 ceros */
    int encabezado_ok;   /* el payload de control empezaba con "3.5" + 12 ceros */
} lampara_t;

static uint32_t rd32(const uint8_t *b) {
    return ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) | ((uint32_t)b[2] << 8) | (uint32_t)b[3];
}

static void wr32(uint8_t *b, uint32_t v) {
    b[0] = (uint8_t)(v >> 24); b[1] = (uint8_t)(v >> 16); b[2] = (uint8_t)(v >> 8); b[3] = (uint8_t)v;
}

static int lee_n(int fd, uint8_t *b, size_t n) {
    size_t hecho = 0;
    while (hecho < n) {
        ssize_t r = recv(fd, b + hecho, n - hecho, 0);
        if (r <= 0) return -1; /* cerrado, error o timeout (SO_RCVTIMEO) */
        hecho += (size_t)r;
    }
    return 0;
}

static int manda_n(int fd, const uint8_t *b, size_t n) {
    size_t hecho = 0;
    while (hecho < n) {
        ssize_t r = send(fd, b + hecho, n - hecho, 0);
        if (r <= 0) return -1;
        hecho += (size_t)r;
    }
    return 0;
}

/* Lee un marco entero y lo abre con `llave`. 0 = bien. */
static int lampara_lee(int fd, const uint8_t *llave, tuya35_marco *m) {
    uint8_t buf[18 + TUYA35_MAX_LARGO + 4];
    uint32_t largo;
    if (lee_n(fd, buf, 18) != 0) return -1;
    largo = rd32(buf + 14);
    if (largo < 28 || largo > TUYA35_MAX_LARGO) return -1;
    if (lee_n(fd, buf + 18, largo + 4) != 0) return -1;
    return tuya35_abre_marco(llave, buf, 18 + largo + 4, m, NULL, 0);
}

/* Contesta como la lampara: payload cifrado = retcode(4) + datos. */
static int lampara_responde(int fd, const uint8_t *llave, uint32_t seq, uint32_t cmd, uint32_t retcode,
                            const uint8_t *datos, size_t n) {
    static uint32_t contador = 0;
    uint8_t pl[TUYA35_MAX_PAYLOAD], iv[12], buf[18 + TUYA35_MAX_LARGO + 4];
    int t;
    if (n + 4 > sizeof pl) return -1;
    wr32(pl, retcode);
    if (n > 0) memcpy(pl + 4, datos, n);
    memset(iv, 0x5A, sizeof iv);
    wr32(iv, ++contador);
    t = tuya35_arma_marco(llave, seq, cmd, iv, pl, n + 4, buf, sizeof buf);
    if (t < 0) return -1;
    return manda_n(fd, buf, (size_t)t);
}

static void *hilo_lampara(void *arg) {
    lampara_t *L = (lampara_t *)arg;
    struct pollfd p;
    struct timeval tv;
    int fd;
    uint8_t nl[16], nr[16], hm[32], ses[16], cuerpo[64];
    tuya35_marco m;
    size_t i;
    L->fin = -1;
    p.fd = L->escucha; p.events = POLLIN; p.revents = 0;
    if (poll(&p, 1, 8000) <= 0) return NULL;
    fd = accept(L->escucha, NULL, NULL);
    if (fd < 0) return NULL;
    tv.tv_sec = 5; tv.tv_usec = 0;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);

    /* 1) NEG_INICIO con la llave real */
    if (lampara_lee(fd, L->llave, &m) != 0) { close(fd); return NULL; } /* llave mala: cierra sin contestar */
    if (m.cmd != 3 || m.n != 16) { close(fd); return NULL; }
    memcpy(nl, m.payload, 16);
    if (L->modo == L_MUDA) { /* la lampara oye y se queda callada hasta que el cliente cuelgue (o 5 s) */
        p.fd = fd; p.events = POLLIN; p.revents = 0;
        poll(&p, 1, 5000);
        close(fd);
        L->fin = 0;
        return NULL;
    }
    /* 2) NEG_RESP = nonce remoto + HMAC(real, nonce local) */
    for (i = 0; i < 16; i++) nr[i] = (uint8_t)(0x40 + i);
    memcpy(cuerpo, nr, 16);
    tuya35_hmac(L->llave, 16, nl, 16, hm);
    memcpy(cuerpo + 16, hm, 32);
    if (lampara_responde(fd, L->llave, 1, 4, 0, cuerpo, 48) != 0) { close(fd); return NULL; }
    /* 3) NEG_FIN = HMAC(real, nonce remoto) */
    if (lampara_lee(fd, L->llave, &m) != 0 || m.cmd != 5 || m.n != 32) { close(fd); return NULL; }
    tuya35_hmac(L->llave, 16, nr, 16, hm);
    if (memcmp(m.payload, hm, 32) != 0) { close(fd); return NULL; }
    if (tuya35_sesion(L->llave, nl, nr, ses) != 0) { close(fd); return NULL; }
    /* 4) el comando, ya con la llave de sesion */
    if (lampara_lee(fd, ses, &m) != 0) { close(fd); return NULL; }
    if (L->modo == L_CONSULTA) {
        static const char *suelto = "{\"dps\":{\"20\":false}}";
        if (m.cmd != 16 || m.n != 2 || memcmp(m.payload, "{}", 2) != 0) { close(fd); return NULL; }
        /* un STATUS suelto antes de la respuesta de verdad: el cliente debe ignorarlo */
        if (lampara_responde(fd, ses, 50, 8, 0, (const uint8_t *)suelto, strlen(suelto)) != 0) { close(fd); return NULL; }
        if (lampara_responde(fd, ses, 4, 16, 0, (const uint8_t *)ESTADO_JSON, strlen(ESTADO_JSON)) != 0) { close(fd); return NULL; }
    } else {
        if (m.cmd != 13 || m.n < 15) { close(fd); return NULL; }
        L->encabezado_ok = (memcmp(m.payload, "3.5", 3) == 0);
        for (i = 3; i < 15; i++) if (m.payload[i] != 0) L->encabezado_ok = 0;
        if (m.n - 15 < sizeof L->json) {
            memcpy(L->json, m.payload + 15, m.n - 15);
            L->json[m.n - 15] = 0;
        }
        if (lampara_responde(fd, ses, 4, 13, L->modo == L_RECHAZA ? 1u : 0u, NULL, 0) != 0) { close(fd); return NULL; }
    }
    close(fd);
    L->fin = 0;
    return NULL;
}

/* Abre el puerto local y lanza la lampara falsa. 0 = bien. */
static int lampara_arranca(lampara_t *L, pthread_t *th, int modo, const char *llave16) {
    struct sockaddr_in a;
    socklen_t sl = sizeof a;
    int uno = 1;
    memset(L, 0, sizeof *L);
    L->modo = modo;
    memcpy(L->llave, llave16, 16);
    L->escucha = socket(AF_INET, SOCK_STREAM, 0);
    if (L->escucha < 0) return -1;
    setsockopt(L->escucha, SOL_SOCKET, SO_REUSEADDR, &uno, sizeof uno);
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    a.sin_port = 0;
    if (bind(L->escucha, (struct sockaddr *)&a, sizeof a) != 0 || listen(L->escucha, 4) != 0 ||
        getsockname(L->escucha, (struct sockaddr *)&a, &sl) != 0) {
        close(L->escucha);
        return -1;
    }
    L->puerto = ntohs(a.sin_port);
    if (pthread_create(th, NULL, hilo_lampara, L) != 0) { close(L->escucha); return -1; }
    return 0;
}

static void lampara_cierra(lampara_t *L, pthread_t th) {
    pthread_join(th, NULL);
    close(L->escucha);
}

#define LLAVE_BUENA "EggTest-Key-0001"
#define LLAVE_MALA "EggTest-Key-0002"

static void prueba_lampara_consulta(void) {
    lampara_t L; pthread_t th;
    char sal[512], err[200], dps[200];
    int r;
    CHEQUEA(lampara_arranca(&L, &th, L_CONSULTA, LLAVE_BUENA) == 0, "no pude abrir la lampara falsa");
    r = tuya35_consulta_puerto("127.0.0.1", L.puerto, LLAVE_BUENA, sal, sizeof sal, err, sizeof err);
    lampara_cierra(&L, th);
    CHEQUEA(r == 0, "consulta contra lampara falsa: %d (%s)", r, err);
    CHEQUEA(strcmp(sal, ESTADO_JSON) == 0, "consulta: devolvio '%s'", sal);
    CHEQUEA(L.fin == 0, "la lampara falsa no vio una conversacion correcta");
    r = tuya35_extrae_dps(sal, dps, sizeof dps);
    CHEQUEA(r > 0 && strstr(dps, "\"22\":500") != NULL, "extrae_dps de la consulta: %d '%s'", r, dps);
}

static void prueba_lampara_control(void) {
    lampara_t L; pthread_t th;
    char sal[64], err[200];
    int r;
    CHEQUEA(lampara_arranca(&L, &th, L_CONTROL, LLAVE_BUENA) == 0, "no pude abrir la lampara falsa");
    r = tuya35_manda_puerto("127.0.0.1", L.puerto, LLAVE_BUENA, "{\"20\":true}", sal, sizeof sal, err, sizeof err);
    lampara_cierra(&L, th);
    CHEQUEA(r == 0, "control contra lampara falsa: %d (%s)", r, err);
    CHEQUEA(L.fin == 0, "la lampara falsa no vio una conversacion correcta");
    CHEQUEA(L.encabezado_ok, "el payload de control no traia \"3.5\" + 12 ceros");
    CHEQUEA(strncmp(L.json, "{\"protocol\":5,\"t\":", 17) == 0, "control: cuerpo inesperado '%s'", L.json);
    CHEQUEA(strstr(L.json, "\"data\":{\"dps\":{\"20\":true}}}") != NULL, "control: no llego el dps '%s'", L.json);
}

static void prueba_lampara_rechaza(void) {
    lampara_t L; pthread_t th;
    char err[200];
    int r;
    CHEQUEA(lampara_arranca(&L, &th, L_RECHAZA, LLAVE_BUENA) == 0, "no pude abrir la lampara falsa");
    r = tuya35_manda_puerto("127.0.0.1", L.puerto, LLAVE_BUENA, "{\"22\":500}", NULL, 0, err, sizeof err);
    lampara_cierra(&L, th);
    CHEQUEA(r == TUYA35_E_RECHAZO, "retcode != 0 debia dar E_RECHAZO y dio %d (%s)", r, err);
    CHEQUEA(strstr(err, "retcode") != NULL, "el error debe decir retcode: '%s'", err);
}

static void prueba_lampara_llave_mala(void) {
    lampara_t L; pthread_t th;
    char sal[64], err[200];
    int64_t t0;
    int r;
    CHEQUEA(lampara_arranca(&L, &th, L_CONSULTA, LLAVE_BUENA) == 0, "no pude abrir la lampara falsa");
    t0 = ahora_ms();
    r = tuya35_consulta_puerto("127.0.0.1", L.puerto, LLAVE_MALA, sal, sizeof sal, err, sizeof err);
    lampara_cierra(&L, th);
    CHEQUEA(r != 0, "con llave mala debia fallar");
    CHEQUEA(err[0] != 0, "con llave mala debia explicar el error");
    CHEQUEA(ahora_ms() - t0 < 7500, "con llave mala tardo demasiado (%lld ms)", (long long)(ahora_ms() - t0));
    CHEQUEA(sal[0] == 0, "con llave mala la salida debia quedar vacia");
}

static void prueba_lampara_muda(void) {
    lampara_t L; pthread_t th;
    char sal[64], err[200];
    int64_t t0, dt;
    int r;
    CHEQUEA(lampara_arranca(&L, &th, L_MUDA, LLAVE_BUENA) == 0, "no pude abrir la lampara falsa");
    t0 = ahora_ms();
    r = tuya35_consulta_puerto("127.0.0.1", L.puerto, LLAVE_BUENA, sal, sizeof sal, err, sizeof err);
    dt = ahora_ms() - t0;
    lampara_cierra(&L, th);
    CHEQUEA(r == TUYA35_E_TIEMPO, "lampara muda debia dar E_TIEMPO y dio %d (%s)", r, err);
    CHEQUEA(dt >= 2000 && dt < 7500, "lampara muda: el timeout no cayo en lo esperado (%lld ms)", (long long)dt);
    printf("  (lampara muda: corto a los %lld ms)\n", (long long)dt);
}

static void prueba_puerto_cerrado(void) {
    struct sockaddr_in a;
    socklen_t sl = sizeof a;
    int s = socket(AF_INET, SOCK_STREAM, 0), puerto = 0;
    char sal[64], err[200];
    int64_t t0;
    int r;
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (s >= 0 && bind(s, (struct sockaddr *)&a, sizeof a) == 0 && getsockname(s, (struct sockaddr *)&a, &sl) == 0) puerto = ntohs(a.sin_port);
    if (s >= 0) close(s); /* ahora nadie escucha ahi */
    CHEQUEA(puerto > 0, "no pude reservar un puerto");
    t0 = ahora_ms();
    r = tuya35_consulta_puerto("127.0.0.1", puerto, LLAVE_BUENA, sal, sizeof sal, err, sizeof err);
    CHEQUEA(r == TUYA35_E_CONEXION, "puerto cerrado debia dar E_CONEXION y dio %d (%s)", r, err);
    CHEQUEA(ahora_ms() - t0 < 4500, "puerto cerrado tardo demasiado (%lld ms)", (long long)(ahora_ms() - t0));
}

static void prueba_argumentos(void) {
    char sal[64], err[200];
    CHEQUEA(tuya35_consulta("127.0.0.1", "corta", sal, sizeof sal, err, sizeof err) == TUYA35_E_ARGUMENTO, "llave corta");
    CHEQUEA(strstr(err, "16") != NULL, "el error de llave debe decir 16: '%s'", err);
    CHEQUEA(tuya35_consulta("127.0.0.1", "EggTest-Key-00012", sal, sizeof sal, err, sizeof err) == TUYA35_E_ARGUMENTO, "llave larga");
    CHEQUEA(tuya35_consulta("no-es-una-ip", LLAVE_BUENA, sal, sizeof sal, err, sizeof err) == TUYA35_E_ARGUMENTO, "ip invalida");
    CHEQUEA(tuya35_consulta(NULL, LLAVE_BUENA, sal, sizeof sal, err, sizeof err) == TUYA35_E_ARGUMENTO, "ip nula");
    CHEQUEA(tuya35_consulta("127.0.0.1", NULL, sal, sizeof sal, err, sizeof err) == TUYA35_E_ARGUMENTO, "llave nula");
    CHEQUEA(tuya35_consulta("127.0.0.1", LLAVE_BUENA, NULL, 0, err, sizeof err) == TUYA35_E_ARGUMENTO, "sin buffer de salida");
    CHEQUEA(tuya35_manda("127.0.0.1", LLAVE_BUENA, "no es json", sal, sizeof sal, err, sizeof err) == TUYA35_E_ARGUMENTO, "dps sin llaves");
    CHEQUEA(tuya35_manda("127.0.0.1", LLAVE_BUENA, "{\"20\":\ttrue}", sal, sizeof sal, err, sizeof err) == TUYA35_E_ARGUMENTO, "dps con caracter de control");
    CHEQUEA(tuya35_manda("127.0.0.1", LLAVE_BUENA, NULL, sal, sizeof sal, err, sizeof err) == TUYA35_E_ARGUMENTO, "dps nulo");
}

int main(void) {
    signal(SIGPIPE, SIG_IGN);
    prueba_gcm();
    prueba_hmac_y_sesion();
    prueba_control_y_marcos();
    prueba_abre_marcos();
    prueba_extrae_dps();
    prueba_lampara_consulta();
    prueba_lampara_control();
    prueba_lampara_rechaza();
    prueba_lampara_llave_mala();
    prueba_puerto_cerrado();
    prueba_argumentos();
    prueba_lampara_muda();
    printf("%s: %d comprobaciones, %d fallas\n", fallos ? "FALLO" : "TODO BIEN", pruebas, fallos);
    return fallos ? 1 : 0;
}
