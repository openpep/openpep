// SPDX-License-Identifier: AGPL-3.0-or-later
// Minimal ASN.1 helpers for PKCS#12 input (BER accepted) and CMS output (DER only).

export function read(bytes, offset = 0, depth = 0) {
  if (depth > 32 || offset + 2 > bytes.length) throw Error('ASN.1 inválido.');
  const tag = bytes[offset];
  if ((tag & 0x1f) === 0x1f) throw Error('ASN.1 inválido.');
  let cursor = offset + 1, first = bytes[cursor++], length, end, children;
  const constructed = (tag & 0x20) !== 0;
  if (first === 0x80) {
    if (!constructed) throw Error('ASN.1 inválido.');
    children = [];
    while (true) {
      if (cursor + 2 > bytes.length) throw Error('ASN.1 inválido.');
      if (bytes[cursor] === 0 && bytes[cursor + 1] === 0) { end = cursor + 2; break; }
      const child = read(bytes, cursor, depth + 1); children.push(child); cursor = child.end;
    }
    return {tag, constructed, start: offset, header: offset + 2, end, children, value: null, bytes};
  }
  if (first & 0x80) {
    const count = first & 0x7f;
    if (count < 1 || count > 4 || cursor + count > bytes.length) throw Error('ASN.1 inválido.');
    length = 0; for (let i = 0; i < count; i++) length = length * 256 + bytes[cursor++];
  } else length = first;
  end = cursor + length;
  if (end > bytes.length) throw Error('ASN.1 inválido.');
  const node = {tag, constructed, start: offset, header: cursor, end, bytes};
  if (constructed) {
    node.children = []; let at = cursor;
    while (at < end) { const child = read(bytes, at, depth + 1); if (child.end > end) throw Error('ASN.1 inválido.'); node.children.push(child); at = child.end; }
  } else node.value = bytes.subarray(cursor, end);
  return node;
}
export function parse(bytes) {
  const node = read(bytes);
  if (node.end !== bytes.length) throw Error('ASN.1 inválido.');
  return node;
}
// OCTET STRING contents, including BER constructed (chunked) form.
export function octets(node) {
  if (!node.constructed) return Buffer.from(node.value);
  return Buffer.concat(node.children.map(octets));
}
export const raw = node => Buffer.from(node.bytes.subarray(node.start, node.end));
export function oidOf(node) {
  if (node.tag !== 0x06 || !node.value.length) throw Error('ASN.1 inválido.');
  const v = node.value, parts = [Math.min(2, Math.floor(v[0] / 40)), v[0] - Math.min(2, Math.floor(v[0] / 40)) * 40];
  let n = 0;
  for (let i = 1; i < v.length; i++) { n = n * 128 + (v[i] & 0x7f); if (!(v[i] & 0x80)) { parts.push(n); n = 0; } }
  return parts.join('.');
}
export function integer(node) {
  if (node.tag !== 0x02 || !node.value.length || node.value.length > 6) throw Error('ASN.1 inválido.');
  let n = 0; for (const b of node.value) n = n * 256 + b; return n;
}

function length(n) {
  if (n < 128) return Buffer.from([n]);
  const out = []; while (n) { out.unshift(n & 0xff); n = Math.floor(n / 256); }
  return Buffer.from([0x80 | out.length, ...out]);
}
export const tlv = (tag, ...parts) => { const body = Buffer.concat(parts); return Buffer.concat([Buffer.from([tag]), length(body.length), body]); };
export const seq = (...parts) => tlv(0x30, ...parts);
// DER SET OF: elements sorted by their encodings.
export const set = (...parts) => tlv(0x31, ...[...parts].sort(Buffer.compare));
export const octet = bytes => tlv(0x04, bytes);
export const nul = () => Buffer.from([0x05, 0x00]);
export const ia5 = text => tlv(0x16, Buffer.from(text, 'ascii'));
export function int(n) {
  if (!Number.isInteger(n) || n < 0 || n > 0x7fffffff) throw Error('Inteiro inválido.');
  const out = []; do { out.unshift(n & 0xff); n = Math.floor(n / 256); } while (n);
  if (out[0] & 0x80) out.unshift(0);
  return tlv(0x02, Buffer.from(out));
}
export function oid(text) {
  const parts = text.split('.').map(Number), out = [parts[0] * 40 + parts[1]];
  for (const part of parts.slice(2)) {
    const bytes = [part & 0x7f]; let n = Math.floor(part / 128);
    while (n) { bytes.unshift(0x80 | (n & 0x7f)); n = Math.floor(n / 128); }
    out.push(...bytes);
  }
  return tlv(0x06, Buffer.from(out));
}
