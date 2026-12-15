// SPDX-License-Identifier: AGPL-3.0-or-later
// CMS (CAdES) detached signature for a PDF prepared with SubFilter ETSI.CAdES.detached.
// Signed attributes follow the ICP-Brasil PAdES AD-RB policy, which mandates contentType,
// messageDigest, signing-certificate-v2 and signature-policy-identifier. A synthetic or
// non ICP-Brasil certificate still produces this structure; it does not make the
// signature an ICP-Brasil one, and revocation or chain validation are not performed here.
import {createHash, sign as rsaSign, verify as rsaVerify} from 'node:crypto';
import {parse, raw, seq, set, octet, nul, ia5, int, oid, tlv} from './der.mjs';

// Source: http://politicas.icpbrasil.gov.br/LPA_PAdES.der (LPA retrieved 2026-12-15,
// next update 2027-01-01). AD-RB v1.3 signing period 2025-07-23 to 2037-10-22.
// The digest is SHA-256 of PA_PAdES_AD_RB_v1_3.der, checked against the LPA entry.
export const ICP_BRASIL_AD_RB = Object.freeze({
  oid: '2.16.76.1.7.1.11.1.3',
  uri: 'http://politicas.icpbrasil.gov.br/PA_PAdES_AD_RB_v1_3.der',
  sha256: '23da544aef71f7a75dc85fa6e17a83875741e4baef41ec178258a5c86ace54dd',
});
const OID = {data: '1.2.840.113549.1.7.1', signedData: '1.2.840.113549.1.7.2', contentType: '1.2.840.113549.1.9.3',
  messageDigest: '1.2.840.113549.1.9.4', signingCertificateV2: '1.2.840.113549.1.9.16.2.47', sigPolicyId: '1.2.840.113549.1.9.16.2.15',
  spqUri: '1.2.840.113549.1.9.16.5.1', sha256: '2.16.840.1.101.3.4.2.1', sha256WithRSA: '1.2.840.113549.1.1.11'};
const sha256Alg = () => seq(oid(OID.sha256));
const attribute = (type, value) => seq(oid(type), set(value));

function issuerAndSerial(der) {
  const tbs = parse(der).children[0], at = tbs.children[0].tag === 0xa0 ? 1 : 0;
  return {serial: raw(tbs.children[at]), issuer: raw(tbs.children[at + 2])};
}

export function signedAttributes(content, certificate, policy = ICP_BRASIL_AD_RB) {
  const {serial, issuer} = issuerAndSerial(certificate.raw);
  // ESSCertIDv2 with the default SHA-256 algorithm omitted (DER), plus IssuerSerial.
  const essCertId = seq(octet(createHash('sha256').update(certificate.raw).digest()), seq(seq(tlv(0xa4, issuer)), serial));
  const policyId = seq(oid(policy.oid), seq(sha256Alg(), octet(Buffer.from(policy.sha256, 'hex'))), seq(seq(oid(OID.spqUri), ia5(policy.uri))));
  return set(
    attribute(OID.contentType, oid(OID.data)),
    attribute(OID.messageDigest, octet(createHash('sha256').update(content).digest())),
    attribute(OID.signingCertificateV2, seq(seq(essCertId))),
    attribute(OID.sigPolicyId, policyId));
}

export function signCAdES(content, {key, chain}) {
  const certificate = chain[0];
  if (key.asymmetricKeyType !== 'rsa' || key.asymmetricKeyDetails.modulusLength < 2048) throw Error('A política ICP-Brasil exige chave RSA de pelo menos 2048 bits.');
  const attributes = signedAttributes(content, certificate), signature = rsaSign('sha256', attributes, key);
  if (!rsaVerify('sha256', attributes, certificate.publicKey, signature)) throw Error('A assinatura gerada não confere com o certificado.');
  const {serial, issuer} = issuerAndSerial(certificate.raw);
  const signerInfo = seq(int(1), seq(issuer, serial), sha256Alg(),
    Buffer.concat([Buffer.from([0xa0]), attributes.subarray(1)]), // [0] IMPLICIT SET OF Attribute
    seq(oid(OID.sha256WithRSA), nul()), octet(signature));
  const signedData = seq(int(1), set(sha256Alg()), seq(oid(OID.data)), tlv(0xa0, ...chain.map(c => c.raw)), set(signerInfo));
  return seq(oid(OID.signedData), tlv(0xa0, signedData));
}

// Fills the reserved /Contents of a prepared PDF. Bytes outside the placeholder are unchanged.
export function signPreparedPDF(pdf, range, signer) {
  const [zero, start, end, tail] = range;
  if (zero !== 0 || !(start > 0 && end > start + 2 && end + tail === pdf.length) || pdf[start] !== 0x3c || pdf[end - 1] !== 0x3e) throw Error('PDF não aceito para assinatura.');
  const capacity = end - start - 2;
  if (!pdf.subarray(start + 1, end - 1).every(b => b === 0x30)) throw Error('PDF não aceito para assinatura.');
  const cms = signCAdES(Buffer.concat([pdf.subarray(0, start), pdf.subarray(end)]), signer);
  if (cms.length * 2 > capacity) throw Error('A assinatura excede o espaço reservado no PDF.');
  const out = Buffer.from(pdf);
  out.write(cms.toString('hex').toUpperCase().padEnd(capacity, '0'), start + 1, 'latin1');
  return out;
}
