// SPDX-License-Identifier: AGPL-3.0-or-later
// Reads an A1 certificate file (PKCS#12, RFC 7292) in memory. Node exposes no PKCS#12
// parser, and RC2 (common in certificate bags) is absent from OpenSSL 3 default builds.
// The password and the decrypted key never leave this process and are never logged.
import {createDecipheriv, createHash, createHmac, createPrivateKey, pbkdf2Sync, timingSafeEqual, X509Certificate} from 'node:crypto';
import {parse, octets, oidOf, integer, raw} from './der.mjs';

const DATA = '1.2.840.113549.1.7.1', ENCRYPTED = '1.2.840.113549.1.7.6';
const KEY_BAG = '1.2.840.113549.1.12.10.1.1', SHROUDED = '1.2.840.113549.1.12.10.1.2', CERT_BAG = '1.2.840.113549.1.12.10.1.3';
const X509_CERT = '1.2.840.113549.1.9.22.1', PBES2 = '1.2.840.113549.1.5.13', PBKDF2 = '1.2.840.113549.1.5.12';
const HASHES = {'1.3.14.3.2.26': 'sha1', '2.16.840.1.101.3.4.2.1': 'sha256', '2.16.840.1.101.3.4.2.2': 'sha384', '2.16.840.1.101.3.4.2.3': 'sha512'};
const PRFS = {'1.2.840.113549.2.7': 'sha1', '1.2.840.113549.2.9': 'sha256', '1.2.840.113549.2.10': 'sha384', '1.2.840.113549.2.11': 'sha512'};
const CIPHERS = {'2.16.840.1.101.3.4.1.2': ['aes-128-cbc', 16], '2.16.840.1.101.3.4.1.22': ['aes-192-cbc', 24],
  '2.16.840.1.101.3.4.1.42': ['aes-256-cbc', 32], '1.2.840.113549.3.7': ['des-ede3-cbc', 24]};
// PKCS#12 PBE: [cipher, key bytes, effective RC2 bits]
const PKCS12_PBE = {'1.2.840.113549.1.12.1.3': ['des-ede3-cbc', 24], '1.2.840.113549.1.12.1.6': ['rc2', 5, 40]};
// The PKCS#12 KDF runs in JavaScript on the helper's only thread (about 0.8 s per million
// iterations on Apple silicon); real exports use a few thousand.
const MAX_ITERATIONS = 1_000_000;
const fail = () => { throw Error('Não foi possível abrir o certificado A1. Confira o arquivo e a senha.'); };
const UNSUPPORTED = 'O certificado A1 usa uma proteção não suportada. Exporte novamente com AES ou 3DES.';
const unsupported = () => { throw Error(UNSUPPORTED); };
// Keeps the messages meant for the user; anything else (malformed DER) becomes the generic one.
const rethrow = error => { if (error.message === UNSUPPORTED || error.message.startsWith('O arquivo precisa')) throw error; fail(); };

const bmp = password => { const out = Buffer.alloc(password.length * 2 + 2); for (let i = 0; i < password.length; i++) out.writeUInt16BE(password.charCodeAt(i), i * 2); return out; };
// RFC 7292, appendix B.2.
export function pkcs12KDF(hash, password, salt, iterations, id, size) {
  const v = hash === 'sha384' || hash === 'sha512' ? 128 : 64, fill = (src, len) => { const out = Buffer.alloc(len); for (let i = 0; i < len; i++) out[i] = src[i % src.length]; return out; };
  const S = salt.length ? fill(salt, v * Math.ceil(salt.length / v)) : Buffer.alloc(0), P = password.length ? fill(password, v * Math.ceil(password.length / v)) : Buffer.alloc(0);
  const I = Buffer.concat([S, P]), D = Buffer.alloc(v, id), out = [];
  let total = 0;
  while (total < size) {
    let A = createHash(hash).update(D).update(I).digest();
    for (let r = 1; r < iterations; r++) A = createHash(hash).update(A).digest();
    out.push(A); total += A.length;
    const B = fill(A, v);
    for (let j = 0; j < I.length; j += v) {
      let carry = 1;
      for (let k = v - 1; k >= 0; k--) { const sum = I[j + k] + B[k] + carry; I[j + k] = sum & 0xff; carry = sum >> 8; }
    }
  }
  return Buffer.concat(out).subarray(0, size);
}

const PI = Buffer.from('d978f9c419ddb5ed28e9fd794aa0d89dc67e37832b76538e624c6488448bfba2179a59f587b34f1361456d8d09817d32bd8f40eb86b77b0bf09521225c6b4e8254d66593ce60b21c7356c014a78cf1dc1275ca1f3bbee4d1423dd430a33cb6266fbf0eda4669075727f21d9bbc944303f811c7f690ef3ee706c3d52fc8661ed708e8eade8052eef784aa72ac354d6a2a961ad2715a1549744b9fd05e0418a4ecc2e0416e0f51cbcc2491af50a1f47039997c3a8523b8b47afc02365b25559731 2d5dfa98e38a92ae05df2910676cbac9d300e6cfe19ea82c6316013f58e289a90d38341bab33ffb0bb480c5fb9b1cd2ec5f3db47e5a59c770aa62068fe7fc1ad'.replace(/\s/g, ''), 'hex');
// RC2 decryption (RFC 2268), CBC mode. Used only to read legacy certificate bags.
export function rc2Decrypt(key, bits, iv, data) {
  if (!data.length || data.length % 8) fail();
  const L = Buffer.alloc(128), T = key.length, T8 = Math.ceil(bits / 8), TM = 0xff >> (8 * T8 - bits);
  key.copy(L);
  for (let i = T; i < 128; i++) L[i] = PI[(L[i - 1] + L[i - T]) & 0xff];
  L[128 - T8] = PI[L[128 - T8] & TM];
  for (let i = 127 - T8; i >= 0; i--) L[i] = PI[L[i + 1] ^ L[i + T8]];
  const K = Array.from({length: 64}, (_, i) => L[2 * i] | (L[2 * i + 1] << 8));
  const ror = (x, s) => ((x >>> s) | (x << (16 - s))) & 0xffff, shifts = [1, 2, 3, 5];
  const out = Buffer.alloc(data.length);
  let prev = Buffer.from(iv);
  for (let at = 0; at < data.length; at += 8) {
    const R = [0, 1, 2, 3].map(i => data.readUInt16LE(at + i * 2));
    let j = 63;
    const mix = () => { for (let i = 3; i >= 0; i--) { R[i] = (ror(R[i], shifts[i]) - K[j--] - (R[(i + 3) & 3] & R[(i + 2) & 3]) - (~R[(i + 3) & 3] & R[(i + 1) & 3])) & 0xffff; } };
    const mash = () => { for (let i = 3; i >= 0; i--) R[i] = (R[i] - K[R[(i + 3) & 3] & 63]) & 0xffff; };
    for (let n = 0; n < 5; n++) mix(); mash(); for (let n = 0; n < 6; n++) mix(); mash(); for (let n = 0; n < 5; n++) mix();
    for (let i = 0; i < 4; i++) out.writeUInt16LE(R[i] ^ prev.readUInt16LE(i * 2), at + i * 2);
    prev = data.subarray(at, at + 8);
  }
  const pad = out[out.length - 1];
  if (pad < 1 || pad > 8 || !out.subarray(out.length - pad).every(b => b === pad)) fail();
  return out.subarray(0, out.length - pad);
}

function decrypt(algorithm, data, password) {
  const id = oidOf(algorithm.children[0]), params = algorithm.children[1];
  try {
    if (PKCS12_PBE[id]) {
      const [cipher, size, bits] = PKCS12_PBE[id], salt = octets(params.children[0]), iterations = integer(params.children[1]);
      if (iterations < 1) fail();
      if (iterations > MAX_ITERATIONS) unsupported();
      const pass = bmp(password), key = pkcs12KDF('sha1', pass, salt, iterations, 1, size), iv = pkcs12KDF('sha1', pass, salt, iterations, 2, 8);
      if (cipher === 'rc2') return rc2Decrypt(key, bits, iv, data);
      const d = createDecipheriv(cipher, key, iv); return Buffer.concat([d.update(data), d.final()]);
    }
    if (id === PBES2) {
      const [kdf, scheme] = params.children;
      if (oidOf(kdf.children[0]) !== PBKDF2) unsupported();
      const k = kdf.children[1].children, salt = octets(k[0]), iterations = integer(k[1]);
      const prfNode = k.find((n, i) => i > 1 && n.tag === 0x30), prf = prfNode ? PRFS[oidOf(prfNode.children[0])] : 'sha1';
      const [cipher, size] = CIPHERS[oidOf(scheme.children[0])] || [];
      if (!prf || !cipher || iterations > MAX_ITERATIONS) unsupported();
      if (iterations < 1) fail();
      const key = pbkdf2Sync(Buffer.from(password, 'utf8'), salt, iterations, size, prf);
      const d = createDecipheriv(cipher, key, octets(scheme.children[1])); return Buffer.concat([d.update(data), d.final()]);
    }
  } catch (error) { rethrow(error); }
  unsupported();
}

function verifyMac(pfx, content, password) {
  const mac = pfx.children[2];
  if (!mac) return false;
  const [digestInfo, saltNode, iterNode] = mac.children, hash = HASHES[oidOf(digestInfo.children[0].children[0])];
  if (!hash) unsupported();
  const iterations = iterNode ? integer(iterNode) : 1, expected = octets(digestInfo.children[1]);
  if (iterations > MAX_ITERATIONS) unsupported();
  if (iterations < 1) fail();
  const key = pkcs12KDF(hash, bmp(password), octets(saltNode), iterations, 3, createHash(hash).digest().length);
  const actual = createHmac(hash, key).update(content).digest();
  if (actual.length !== expected.length || !timingSafeEqual(actual, expected)) fail();
  return true;
}

export function readPKCS12(bytes, password) {
  if (!Buffer.isBuffer(bytes) || bytes.length > 64 * 1024 || typeof password !== 'string' || password.length > 256) fail();
  const keys = [], certificates = [];
  const bags = safe => {
    for (const bag of parse(safe).children) {
      const type = oidOf(bag.children[0]), value = bag.children[1].children[0];
      if (type === CERT_BAG && oidOf(value.children[0]) === X509_CERT) certificates.push(octets(value.children[1].children[0]));
      else if (type === KEY_BAG) keys.push(raw(value));
      else if (type === SHROUDED) keys.push(decrypt(value.children[0], octets(value.children[1]), password));
    }
  };
  try {
    const pfx = parse(bytes);
    if (pfx.tag !== 0x30 || integer(pfx.children[0]) !== 3 || oidOf(pfx.children[1].children[0]) !== DATA) fail();
    const content = octets(pfx.children[1].children[1].children[0]);
    verifyMac(pfx, content, password);
    for (const info of parse(content).children) {
      const type = oidOf(info.children[0]), body = info.children[1].children[0];
      if (type === DATA) bags(octets(body));
      else if (type === ENCRYPTED) {
        const eci = body.children[1];
        if (oidOf(eci.children[0]) !== DATA || !eci.children[2] || eci.children[2].tag !== 0x80 && eci.children[2].tag !== 0xa0) fail();
        bags(decrypt(eci.children[1], octets(eci.children[2]), password));
      }
    }
  } catch (error) { rethrow(error); }
  if (keys.length !== 1 || !certificates.length) throw Error('O arquivo precisa conter exatamente uma chave privada e o certificado correspondente.');
  let key, chain;
  try { key = createPrivateKey({key: keys[0], format: 'der', type: 'pkcs8'}); chain = certificates.map(der => new X509Certificate(der)); } catch { fail(); }
  const leaf = chain.findIndex(cert => cert.checkPrivateKey(key));
  if (leaf < 0) throw Error('O arquivo precisa conter exatamente uma chave privada e o certificado correspondente.');
  return {key, certificate: chain[leaf], chain: [chain[leaf], ...chain.filter((_, i) => i !== leaf)]};
}
