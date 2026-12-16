// SPDX-License-Identifier: AGPL-3.0-or-later
// Decides whether a signer certificate chains to an ICP-Brasil root (AC Raiz v4, v5, v6, v12 and v13,
// copied from acraiz.icpbrasil.gov.br; see assets/icp-brasil/PROVENANCE.md). Only signatures,
// validity dates and CA flags are checked offline. Revocation (LCR/OCSP), certificate policies
// and key usage are NOT checked: a true result only allows the ICP-Brasil mark in the visible
// stamp and is never presented as validation. Intermediate CAs from the official "Cadeia Vigente"
// bundle complete chains that arrive with the signer certificate alone (VIDaaS keychains usually
// hold no intermediates); like any supplied certificate, they are only trusted through a verified link.
import {readFileSync, readdirSync} from 'node:fs';
import {X509Certificate} from 'node:crypto';

const ROOT_DIR = new URL('../assets/icp-brasil/ac-raiz/', import.meta.url);
export const ICP_BRASIL_ROOTS = Object.freeze(readdirSync(ROOT_DIR).filter(name => name.endsWith('.crt')).sort()
  .map(name => new X509Certificate(readFileSync(new URL(name, ROOT_DIR)))));
export const ICP_BRASIL_INTERMEDIATES = Object.freeze(readFileSync(new URL('../assets/icp-brasil/ac-intermediarias.pem', import.meta.url), 'utf8')
  .match(/-----BEGIN CERTIFICATE-----[\s\S]+?-----END CERTIFICATE-----/g).map(pem => new X509Certificate(pem)));
const MAX_DEPTH = 6;

const valid = (cert, at) => Date.parse(cert.validFrom) <= at && at <= Date.parse(cert.validTo);
const issued = (child, parent) => { try { return parent.ca && child.checkIssued(parent) && child.verify(parent.publicKey); } catch { return false; } };

/**
 * @param {X509Certificate} leaf the signer certificate
 * @param {X509Certificate[]} intermediates certificates supplied with it (PKCS#12 bags or the token's chain);
 *   the embedded ICP-Brasil intermediates (`known`) are tried after them
 * @returns {boolean} true when every link verifies and is in date up to one of the roots
 */
export function chainsToICPBrasil(leaf, intermediates = [], {roots = ICP_BRASIL_ROOTS, known = ICP_BRASIL_INTERMEDIATES, now = Date.now()} = {}) {
  if (!(leaf instanceof X509Certificate) || leaf.ca || !valid(leaf, now)) return false;
  const anchors = new Set(roots.map(root => root.fingerprint256));
  const pool = [...intermediates, ...known].filter(cert => cert instanceof X509Certificate && !anchors.has(cert.fingerprint256)).concat(roots);
  let current = leaf;
  for (let depth = 0; depth < MAX_DEPTH; depth++) {
    const parent = pool.find(candidate => candidate.fingerprint256 !== current.fingerprint256 && issued(current, candidate));
    if (!parent || !valid(parent, now)) return false;
    if (anchors.has(parent.fingerprint256)) return true;
    current = parent;
  }
  return false;
}

/** Parses base64 DER certificates from the native signer, ignoring anything malformed. */
export function certificatesFromBase64(list) {
  if (!Array.isArray(list)) return [];
  return list.slice(0, 10).flatMap(item => {
    if (typeof item !== 'string' || item.length > 16384 || !/^[A-Za-z0-9+/]+={0,2}$/.test(item)) return [];
    try { return [new X509Certificate(Buffer.from(item, 'base64'))]; } catch { return []; }
  });
}
