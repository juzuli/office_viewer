#!/usr/bin/env python3
"""Dev-only: writes encrypted PDF fixtures covering the Standard security
handler revisions the local producers (Quartz, PDFKit: RC4 only) cannot make:
AES-128 (AESV2, R4), AES-256 R5 and R6, EncryptMetadata false, Identity crypt
filters, an encrypted object stream, public-key and unknown handlers.

Written from ISO 32000-1 7.6 / ISO 32000-2 7.6 with hashlib and the system
`openssl` for AES. The fixtures are then opened with macOS PDFKit (an
independent implementation) by tool/oracle/pdf/dump_pdfkit.swift, whose
output is the ground truth for the Dart tests.

    python3 gen_encrypted.py <out_dir>
"""
import hashlib
import os
import struct
import subprocess
import sys
import zlib

out = sys.argv[1] if len(sys.argv) > 1 else "."
os.makedirs(out, exist_ok=True)

PAD = bytes.fromhex(
    "28BF4E5E4E758A4164004E56FFFA01082E2E00B6D0683E802F0CA9FE6453697A")
ID0 = bytes.fromhex("00112233445566778899aabbccddeeff")
TEXT = "Secret page text"
TITLE = "Encrypted Title"
URL = "https://example.com/secret"


def rc4(key, data):
    s = list(range(256))
    j = 0
    for i in range(256):
        j = (j + s[i] + key[i % len(key)]) & 255
        s[i], s[j] = s[j], s[i]
    o = bytearray()
    i = j = 0
    for b in data:
        i = (i + 1) & 255
        j = (j + s[i]) & 255
        s[i], s[j] = s[j], s[i]
        o.append(b ^ s[(s[i] + s[j]) & 255])
    return bytes(o)


def aes_cbc(key, iv, data, encrypt=True):
    bits = {16: "128", 24: "192", 32: "256"}[len(key)]
    cmd = ["openssl", "enc", "-aes-%s-cbc" % bits, "-K", key.hex(), "-iv",
           iv.hex(), "-nopad"] + ([] if encrypt else ["-d"])
    return subprocess.run(cmd, input=data, capture_output=True, check=True).stdout


def aes_ecb(key, data):
    cmd = ["openssl", "enc", "-aes-256-ecb", "-K", key.hex(), "-nopad"]
    return subprocess.run(cmd, input=data, capture_output=True, check=True).stdout


def pkcs7(data):
    n = 16 - len(data) % 16
    return data + bytes([n]) * n


def rnd(n, seed):
    # Deterministic "random" bytes so regenerating gives stable fixtures.
    return hashlib.sha256(b"seed:%d" % seed).digest()[:n] if n <= 32 else b"".join(
        hashlib.sha256(b"seed:%d:%d" % (seed, i)).digest() for i in range(n // 32 + 1))[:n]


def pdf_pw(pw):
    return pw.encode("latin-1") if all(ord(c) < 256 for c in pw) else pw.encode("utf-8")


def pad_pw(pw):
    return (pdf_pw(pw) + PAD)[:32]


# --- standard handler, R2-R4 ----------------------------------------------

def make_r234(rev, keylen, upw, opw, perms, encrypt_metadata=True):
    n = keylen // 8
    h = hashlib.md5(pad_pw(opw or upw)).digest()
    if rev >= 3:
        for _ in range(50):
            h = hashlib.md5(h).digest()
    okey = h[:n]
    o = rc4(okey, pad_pw(upw))
    if rev >= 3:
        for i in range(1, 20):
            o = rc4(bytes(b ^ i for b in okey), o)
    pbytes = struct.pack("<i", perms)
    h = hashlib.md5(pad_pw(upw) + o + pbytes + ID0 +
                    (b"\xff\xff\xff\xff" if rev >= 4 and not encrypt_metadata else b"")).digest()
    if rev >= 3:
        for _ in range(50):
            h = hashlib.md5(h[:n]).digest()
    key = h[:n]
    if rev == 2:
        u = rc4(key, PAD)
    else:
        u = rc4(key, hashlib.md5(PAD + ID0).digest())
        for i in range(1, 20):
            u = rc4(bytes(b ^ i for b in key), u)
        u += bytes(16)
    return key, o, u


def obj_key(key, num, gen, aes):
    k = key + struct.pack("<I", num)[:3] + struct.pack("<I", gen)[:2] + (b"sAlT" if aes else b"")
    return hashlib.md5(k).digest()[:min(len(key) + 5, 16)]


# --- R5 / R6 -----------------------------------------------------------------

def hash_2b(pw, salt, udata):
    k = hashlib.sha256(pw + salt + udata).digest()
    i = 0
    while True:
        k1 = (pw + k + udata) * 64
        e = aes_cbc(k[:16], k[16:32], k1, True)
        m = sum(e[:16]) % 3
        k = [hashlib.sha256, hashlib.sha384, hashlib.sha512][m](e).digest()
        i += 1
        if i >= 64 and e[-1] <= i - 32:
            break
    return k[:32]


def make_r56(rev, upw, opw, perms, encrypt_metadata=True, seed=1):
    def h(pw, salt, udata=b""):
        if rev == 5:
            return hashlib.sha256(pw + salt + udata).digest()
        return hash_2b(pw, salt, udata)

    fkey = rnd(32, seed)
    up, op = upw.encode("utf-8")[:127], opw.encode("utf-8")[:127]
    uvs, uks, ovs, oks = rnd(8, seed + 1), rnd(8, seed + 2), rnd(8, seed + 3), rnd(8, seed + 4)
    u = h(up, uvs) + uvs + uks
    ue = aes_cbc(h(up, uks), bytes(16), fkey, True)
    o = h(op, ovs, u) + ovs + oks
    oe = aes_cbc(h(op, oks, u), bytes(16), fkey, True)
    perms_plain = struct.pack("<i", perms) + b"\xff\xff\xff\xff" + (b"T" if encrypt_metadata else b"F") + b"adb" + rnd(4, seed + 5)
    perms_enc = aes_ecb(fkey, perms_plain)
    return fkey, o, u, oe, ue, perms_enc


# --- PDF assembly -----------------------------------------------------------------

def esc(b):
    return b"<" + b.hex().encode() + b">"


class Enc:
    """Per-object encryption for strings and streams."""

    def __init__(self, mode, key, stm_aes=True, str_aes=True, stm_identity=False):
        self.mode, self.key = mode, key
        self.stm_aes, self.str_aes, self.stm_identity = stm_aes, str_aes, stm_identity
        self.counter = 0

    def _enc(self, num, gen, data, aes):
        if self.mode == "none":
            return data
        if aes:
            self.counter += 1
            iv = rnd(16, 1000 + self.counter)
            k = self.key if self.mode == "aes256" else obj_key(self.key, num, gen, True)
            return iv + aes_cbc(k, iv, pkcs7(data), True)
        return rc4(obj_key(self.key, num, gen, False), data)

    def string(self, num, text):
        return esc(self._enc(num, 0, text.encode("latin-1"), self.str_aes))

    def stream(self, num, data):
        if self.stm_identity:
            return data
        return self._enc(num, 0, data, self.stm_aes)


def build(name, *, rev, mode, upw="", opw="owner", keylen=128, encrypt_metadata=True,
          stm_identity=False, objstm=False, v=None, cf_method="AESV2", metadata=True,
          perms=-44, str_aes=None, handler="Standard"):
    """mode: rc4 | aes128 | aes256."""
    if rev >= 5:
        fkey, o, u, oe, ue, perms_enc = make_r56(rev, upw, opw, perms, encrypt_metadata)
        key = fkey
    else:
        key, o, u = make_r234(rev, keylen, upw, opw, perms, encrypt_metadata)
    aes = mode in ("aes128", "aes256")
    e = Enc("aes256" if mode == "aes256" else ("aes128" if aes else "rc4"), key,
            stm_aes=aes, str_aes=aes if str_aes is None else str_aes, stm_identity=stm_identity)

    xmp = b"<?xpacket?><x:xmpmeta xmlns:x='adobe:ns:meta/'><title>Metadata</title></x:xmpmeta>"
    content = zlib.compress(
        ("BT /F1 24 Tf 72 700 Td (%s) Tj ET" % TEXT).encode(), 9)

    objs = {}  # num -> bytes (encrypted body, no obj wrapper)
    streams = {}
    enc_dict_num = 9

    def dictstr(num, d):
        return d.encode("latin-1") if isinstance(d, str) else d

    def s(num, text):
        return e.string(num, text).decode()

    # Plain structure objects (no strings => nothing to encrypt).
    objs[1] = ("<< /Type /Catalog /Pages 2 0 R" + (" /Metadata 7 0 R" if metadata else "") + " >>").encode()
    objs[2] = b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>"
    objs[3] = (b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R "
               b"/Resources << /Font << /F1 5 0 R >> >> /Annots [6 0 R] >>")
    cenc = e.stream(4, content)
    streams[4] = ("<< /Filter /FlateDecode /Length %d >>" % len(cenc), cenc)
    objs[5] = b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
    objs[6] = ("<< /Type /Annot /Subtype /Link /Rect [72 690 300 730] /Border [0 0 0] "
               "/A << /S /URI /URI %s >> >>" % s(6, URL)).encode()
    if metadata:
        if encrypt_metadata:
            menc = e.stream(7, xmp)
        else:
            menc = xmp
        streams[7] = ("<< /Type /Metadata /Subtype /XML /Length %d >>" % len(menc), menc)
    objs[8] = ("<< /Title %s /Producer %s >>" % (s(8, TITLE), s(8, "gen_encrypted.py"))).encode()

    # Encrypt dictionary (strings are never encrypted).
    if handler == "Adobe.PubSec":
        enc_body = (b"<< /Filter /Adobe.PubSec /SubFilter /adbe.pkcs7.s5 /V 4 "
                    b"/CF << /DefaultCryptFilter << /CFM /AESV2 /Length 16 /Recipients [<00>] >> >> "
                    b"/StmF /DefaultCryptFilter /StrF /DefaultCryptFilter >>")
    elif handler == "Unknown":
        enc_body = b"<< /Filter /Acme.Security /V 1 /R 2 /O <00> /U <00> /P -4 >>"
    elif rev >= 5:
        enc_body = (
            "<< /Filter /Standard /V 5 /R %d /Length 256 /P %d /O %s /U %s /OE %s /UE %s /Perms %s "
            "/CF << /StdCF << /CFM /AESV3 /AuthEvent /DocOpen /Length 32 >> >> "
            "/StmF /StdCF /StrF /StdCF %s>>" % (
                rev, perms, esc(o).decode(), esc(u).decode(), esc(oe).decode(), esc(ue).decode(),
                esc(perms_enc).decode(), "" if encrypt_metadata else "/EncryptMetadata false ")).encode()
    elif rev == 4:
        cfm = "AESV2" if aes else "V2"
        enc_body = (
            "<< /Filter /Standard /V 4 /R 4 /Length %d /P %d /O %s /U %s "
            "/CF << /StdCF << /CFM /%s /AuthEvent /DocOpen /Length 16 >> >> "
            "/StmF /%s /StrF /StdCF %s>>" % (
                keylen, perms, esc(o).decode(), esc(u).decode(), cfm,
                "Identity" if stm_identity else "StdCF",
                "" if encrypt_metadata else "/EncryptMetadata false ")).encode()
    else:
        enc_body = ("<< /Filter /Standard /V %d /R %d /Length %d /P %d /O %s /U %s >>" % (
            1 if rev == 2 else 2, rev, keylen, perms, esc(o).decode(), esc(u).decode())).encode()
    objs[enc_dict_num] = enc_body

    buf = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
    offsets = {}
    in_objstm = {}
    next_num = 10
    if objstm:
        members = [3, 5, 6, 8]
        # Object stream members must not hold stream objects. The members'
        # strings are already encrypted above, so they must be written plain
        # inside the (encrypted) object stream: rebuild them unencrypted.
        plain = {
            3: objs[3], 5: objs[5],
            6: ("<< /Type /Annot /Subtype /Link /Rect [72 690 300 730] /Border [0 0 0] "
                "/A << /S /URI /URI (%s) >> >>" % URL).encode(),
            8: ("<< /Title (%s) /Producer (gen_encrypted.py) >>" % TITLE).encode(),
        }
        header, body = b"", b""
        for n in members:
            header += b"%d %d " % (n, len(body))
            body += plain[n] + b"\n"
        raw = header + body
        comp = zlib.compress(raw, 9)
        data = e.stream(10, comp)
        streams[10] = ("<< /Type /ObjStm /N %d /First %d /Filter /FlateDecode /Length %d >>" % (
            len(members), len(header), len(data)), data)
        for i, n in enumerate(members):
            in_objstm[n] = (10, i)
            del objs[n]
        next_num = 11

    for n in sorted(list(objs) + list(streams)):
        offsets[n] = len(buf)
        if n in streams:
            d, data = streams[n]
            buf += b"%d 0 obj\n%s\nstream\n" % (n, d.encode()) + data + b"\nendstream\nendobj\n"
        else:
            buf += b"%d 0 obj\n" % n + objs[n] + b"\nendobj\n"

    xref_pos = len(buf)
    size = max(list(offsets) + list(in_objstm)) + 1
    idstr = "[<%s> <%s>]" % (ID0.hex(), ID0.hex())
    if objstm:
        xnum = size
        size += 1
        rows = b""
        for n in range(size):
            if n == 0:
                rows += struct.pack(">BIH", 0, 0, 65535)
            elif n == xnum:
                rows += struct.pack(">BIH", 1, xref_pos, 0)
            elif n in in_objstm:
                rows += struct.pack(">BIH", 2, in_objstm[n][0], in_objstm[n][1])
            elif n in offsets:
                rows += struct.pack(">BIH", 1, offsets[n], 0)
            else:
                rows += struct.pack(">BIH", 0, 0, 0)
        comp = zlib.compress(rows, 9)
        buf += (b"%d 0 obj\n<< /Type /XRef /Size %d /W [1 4 2] /Root 1 0 R /Info 8 0 R /Encrypt 9 0 R /ID %s "
                b"/Filter /FlateDecode /Length %d >>\nstream\n" % (xnum, size, idstr.encode(), len(comp))
                + comp + b"\nendstream\nendobj\n")
        buf += b"startxref\n%d\n%%%%EOF\n" % xref_pos
    else:
        buf += b"xref\n0 %d\n0000000000 65535 f \n" % size
        for n in range(1, size):
            if n in offsets:
                buf += b"%010d 00000 n \n" % offsets[n]
            else:
                buf += b"0000000000 00000 f \n"
        buf += (b"trailer\n<< /Size %d /Root 1 0 R /Info 8 0 R /Encrypt 9 0 R /ID %s >>\nstartxref\n%d\n%%%%EOF\n"
                % (size, idstr.encode(), xref_pos))
    open(os.path.join(out, name), "wb").write(bytes(buf))
    print("wrote", name)


PASSWORDS = {}


def add(name, user, owner, **kw):
    build(name, upw=user, opw=owner, **kw)
    PASSWORDS[name] = {"user": user, "owner": owner}


add("enc_rc4_r3_128.pdf", "rc4-user", "rc4-owner", rev=3, mode="rc4", keylen=128)
add("enc_rc4_r2_40.pdf", "r2-user", "r2-owner", rev=2, mode="rc4", keylen=40)
add("enc_rc4_r4_v2.pdf", "r4-user", "r4-owner", rev=4, mode="rc4", keylen=128)
add("enc_aesv2_user.pdf", "aes-user", "aes-owner", rev=4, mode="aes128", keylen=128)
add("enc_aesv2_owner_only.pdf", "", "aes-owner2", rev=4, mode="aes128", keylen=128)
add("enc_aesv2_nometa.pdf", "aes-user", "aes-owner", rev=4, mode="aes128", keylen=128, encrypt_metadata=False)
add("enc_aesv2_identity_stm.pdf", "aes-user", "aes-owner", rev=4, mode="aes128", keylen=128, stm_identity=True)
add("enc_aesv3_r5.pdf", "r5-user", "r5-owner", rev=5, mode="aes256")
add("enc_aesv3_r6.pdf", "r6-user", "r6-owner", rev=6, mode="aes256")
add("enc_aesv3_r6_owner_only.pdf", "", "r6-owner2", rev=6, mode="aes256")
add("enc_aesv3_r6_unicode.pdf", "pässwörd", "öwner", rev=6, mode="aes256")
add("enc_aesv3_r6_nometa.pdf", "r6-user", "r6-owner", rev=6, mode="aes256", encrypt_metadata=False)
add("enc_aesv3_r6_objstm.pdf", "r6-user", "r6-owner", rev=6, mode="aes256", objstm=True)
add("enc_aesv2_objstm.pdf", "aes-user", "aes-owner", rev=4, mode="aes128", keylen=128, objstm=True)
add("enc_pubsec.pdf", "", "x", rev=4, mode="aes128", handler="Adobe.PubSec")
add("enc_unknown_handler.pdf", "", "x", rev=2, mode="rc4", keylen=40, handler="Unknown")

import json
json.dump(PASSWORDS, open(os.path.join(out, "enc_passwords.json"), "w"), indent=1, sort_keys=True)
