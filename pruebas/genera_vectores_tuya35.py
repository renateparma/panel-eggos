# -*- coding: utf-8 -*-
"""
Genera los vectores que usa prueba_tuya35.c (ya estan incrustados ahi; este script los reproduce).

  python genera_vectores_tuya35.py

Necesita TinyTuya 1.20, pycryptodome y cryptography. Todo sale de las funciones REALES de TinyTuya
(pack_message / unpack_message / Device._encode_message / negociacion de llave de sesion) con llave,
nonces, iv y reloj fijos; cada vector AES-GCM se cruza ademas entre pycryptodome y cryptography.
Las llaves de aca son inventadas: no tienen nada que ver con la lampara real.
"""
import hashlib
import hmac
import json
import logging
import sys
import time

sys.stdout.reconfigure(encoding="utf-8")

import tinytuya
from tinytuya.core import command_types as CT
from tinytuya.core.message_helper import MessagePayload, TuyaMessage, pack_message, unpack_message
from Crypto.Cipher import AES as PAES
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

# TinyTuya usa un iv fijo (b"0123456789ab") cuando el logger de crypto_helper esta en DEBUG:
# asi podemos comparar byte a byte contra su propio camino real (_encode_message).
logging.getLogger("tinytuya.core.crypto_helper").setLevel(logging.DEBUG)
IV_FIJO = b"0123456789ab"

REAL = b"EggTest-Key-0001"  # inventada, 16 bytes
NL = bytes(range(0x10, 0x20))
NR = bytes(range(0xA0, 0xB0))
T_FIJO = 1700000000


def h(b):
    return b.hex()


def gcm(key, iv, aad, pt):
    c = PAES.new(key, PAES.MODE_GCM, nonce=iv)
    c.update(aad)
    ct, tag = c.encrypt_and_digest(pt)
    cruce = AESGCM(key).encrypt(iv, pt, aad or None)
    assert cruce == ct + tag, "pycryptodome y cryptography no coinciden"
    return ct, tag


out = []


def define(nombre, valor):
    out.append('#define %s "%s"' % (nombre, valor.replace('"', '\\"')))


out.append("/* ---- generado por genera_vectores_tuya35.py (TinyTuya %s) ---- */" % tinytuya.__version__)

# ---------------------------------------------------------------- AES-GCM
casos = [
    # NIST GCM spec, casos 1, 2 y 4 de AES-128
    (bytes(16), bytes(12), b"", b""),
    (bytes(16), bytes(12), b"", bytes(16)),
    (
        bytes.fromhex("feffe9928665731c6d6a8f9467308308"),
        bytes.fromhex("cafebabefacedbaddecaf888"),
        bytes.fromhex("feedfacedeadbeeffeedfacedeadbeefabaddad2"),
        bytes.fromhex(
            "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
            "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39"
        ),
    ),
]
# largos de claro y de AAD que no son multiplos de 16 (el AAD real de Tuya mide 14)
llave_x = bytes((i * 7 + 3) & 0xFF for i in range(16))
iv_x = bytes((i * 11 + 5) & 0xFF for i in range(12))
for n_pt, n_aad in [(1, 14), (15, 14), (16, 14), (17, 14), (31, 5), (33, 14), (100, 14), (1, 0), (48, 16)]:
    pt = bytes((i * 13 + n_pt) & 0xFF for i in range(n_pt))
    aad = bytes((i * 3 + n_aad) & 0xFF for i in range(n_aad))
    casos.append((llave_x, iv_x, aad, pt))

out.append("static const caso_gcm CASOS_GCM[] = {")
for key, iv, aad, pt in casos:
    ct, tag = gcm(key, iv, aad, pt)
    out.append('    {"%s", "%s", "%s", "%s", "%s", "%s"},' % (h(key), h(iv), h(aad), h(pt), h(ct), h(tag)))
out.append("};")

# ------------------------------------------------------------------ HMAC
define("V_HMAC_LLAVE", h(b"\x0b" * 20))
define("V_HMAC_DATOS", h(b"Hi There"))
define("V_HMAC_SALIDA", h(hmac.new(b"\x0b" * 20, b"Hi There", hashlib.sha256).digest()))

# ------------------------------------------------------- sesion (TinyTuya)
d = tinytuya.Device("eggtest0000000000", "127.0.0.1", REAL.decode(), version=3.5)
d._negotiate_session_key_generate_step_1()
d.local_nonce = NL
d.remote_nonce = NR
d._negotiate_session_key_generate_finalize()
SESION = d.local_key
H_NL = hmac.new(REAL, NL, hashlib.sha256).digest()
H_NR = hmac.new(REAL, NR, hashlib.sha256).digest()

define("V_LLAVE_REAL", h(REAL))
define("V_NONCE_LOCAL", h(NL))
define("V_NONCE_REMOTO", h(NR))
define("V_SESION", h(SESION))
define("V_HMAC_NL", h(H_NL))
define("V_HMAC_NR", h(H_NR))
define("V_IV_FIJO", h(IV_FIJO))

# La lampara contesta la negociacion: NR + HMAC(real, NL), con retcode 0, cifrado con la llave REAL.
neg_resp = pack_message(TuyaMessage(1, CT.SESS_KEY_NEG_RESP, 0, NR + H_NL, 0, True, 0x6699, b"ABCDEFGHIJKL"), hmac_key=REAL)
rk = unpack_message(neg_resp, hmac_key=REAL)
assert rk.crc_good and rk.payload == NR + H_NL and rk.retcode == 0
# El paso 3 de TinyTuya (lo que el cliente debe contestar) es HMAC(real, NR)
d._negotiate_session_key_generate_step_1()
d.local_nonce = NL
paso3 = d._negotiate_session_key_generate_step_3(rk)
assert paso3.cmd == CT.SESS_KEY_NEG_FINISH and paso3.payload == H_NR
define("F_NEG_RESP", h(neg_resp))

# ------------------------------------- marcos que manda el cliente (camino real de TinyTuya)
d.local_key = REAL
d.seqno = 1
f_neg_inicio = d._encode_message(MessagePayload(CT.SESS_KEY_NEG_START, NL))
assert f_neg_inicio == pack_message(TuyaMessage(1, 3, None, NL, 0, True, 0x6699, IV_FIJO), hmac_key=REAL)
f_neg_fin = d._encode_message(MessagePayload(CT.SESS_KEY_NEG_FINISH, H_NR))
define("F_NEG_INICIO", h(f_neg_inicio))
define("F_NEG_FIN", h(f_neg_fin))

d.local_key = SESION
d.seqno = 3
f_consulta = d._encode_message(MessagePayload(CT.DP_QUERY_NEW, b"{}"))
define("F_CONSULTA", h(f_consulta))

# CONTROL: payload como lo genera TinyTuya (con el reloj fijo) y marco completo
real_time = time.time
time.time = lambda: float(T_FIJO)
try:
    for nombre, dps in (("20", {"20": True}), ("22", {"20": True, "22": 500})):
        mp = d.generate_payload(CT.CONTROL, dps)
        assert mp.cmd == CT.CONTROL_NEW
        d.seqno = 3
        marco = d._encode_message(mp)
        payload_completo = d.version_header + mp.payload
        define("DPS_%s" % nombre, json.dumps(dps).replace(" ", ""))
        define("P_CONTROL_%s" % nombre, h(payload_completo))
        define("F_CONTROL_%s" % nombre, h(marco))
        assert marco == pack_message(TuyaMessage(3, 13, None, payload_completo, 0, True, 0x6699, IV_FIJO), hmac_key=SESION)
finally:
    time.time = real_time
define("T_FIJO", str(T_FIJO))

# --------------------------------- marcos que manda la lampara (cifrados con la llave de sesion)
estado = b'{"dps":{"20":true,"21":"white","22":500,"23":300}}'
r_consulta = pack_message(TuyaMessage(7, CT.DP_QUERY_NEW, 0, estado, 0, True, 0x6699, b"LMNOPQRSTUVW"), hmac_key=SESION)
r_ack = pack_message(TuyaMessage(8, CT.CONTROL_NEW, 0, b"", 0, True, 0x6699, b"XYZ012345678"), hmac_key=SESION)
r_rechazo = pack_message(TuyaMessage(9, CT.CONTROL_NEW, 1, b"", 0, True, 0x6699, b"abcdefghijkl"), hmac_key=SESION)
for fr, cmd, pl, rc in ((r_consulta, 16, estado, 0), (r_ack, 13, b"", 0), (r_rechazo, 13, b"", 1)):
    u = unpack_message(fr, hmac_key=SESION)
    assert u.crc_good and u.cmd == cmd and u.payload == pl and u.retcode == rc
define("ESTADO_JSON", estado.decode())
define("F_R_CONSULTA", h(r_consulta))
define("F_R_ACK", h(r_ack))
define("F_R_RECHAZO", h(r_rechazo))

print("\n".join(out))
