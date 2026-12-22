// SPDX-FileCopyrightText: 2026 Carlos Pedrotti
// SPDX-License-Identifier: Apache-2.0
import {PDFDict, PDFDocument, PDFName, PDFHexString, PDFString} from 'pdf-lib';
import {drawAppearance} from './appearance.mjs';
// PDF library owns the object tree, xref and AcroForm. Only fixed-size placeholders
// are patched after serialization. Never rewrite the PDF after signing.
// format 'cades': PAdES baseline dictionary (ETSI.CAdES.detached, signing time in /M). signingTime: /M also with pkcs7.
// certify: a DocMDP signature that allows no later change (ISO 32000-1, 12.8.2.2). info: entries added to the document
// information dictionary, such as the ICP-Brasil OIDs of health documents; both come from the ITI's guide for developers.
// Plain Uint8Array operations only: the macOS app runs this module in JavaScriptCore, without Node.
const latin1 = bytes => { let text = ''; for (let i = 0; i < bytes.length; i += 32768) text += String.fromCharCode(...bytes.subarray(i, i + 32768)); return text; };
export async function prepareSignature(bytes, {appearance, format = 'pkcs7', date = new Date(), signingTime = false, certify = false, info = null} = {}) {
  if (!['pkcs7', 'cades'].includes(format)) throw Error('Formato de assinatura inválido.');
  if (bytes.length > 20 * 1024 * 1024 || latin1(bytes.subarray(0, 5)) !== '%PDF-' || /\/ByteRange\b/.test(latin1(bytes))) throw Error('PDF não aceito para assinatura.');
  const doc = await PDFDocument.load(bytes, {updateMetadata: false});
  if (doc.isEncrypted || doc.getPageCount() === 0 || doc.catalog.has(PDFName.of('AcroForm'))) throw Error('PDF não aceito para assinatura.');
  const ctx = doc.context, page = appearance ? await drawAppearance(doc,appearance) : doc.getPage(0), capacity = 32768;
  if (info) {
    let dict = ctx.trailerInfo.Info && ctx.lookup(ctx.trailerInfo.Info);
    if (!(dict instanceof PDFDict)) { dict = ctx.obj({}); ctx.trailerInfo.Info = ctx.register(dict); }
    for (const [key, value] of Object.entries(info)) dict.set(PDFName.of(key), PDFHexString.fromText(value));
  }
  const sig = ctx.register(ctx.obj({Type: 'Sig', Filter: 'Adobe.PPKLite', SubFilter: format === 'cades' ? 'ETSI.CAdES.detached' : 'adbe.pkcs7.detached',
    ...(format === 'cades' || signingTime === true ? {M: PDFString.fromDate(date)} : {}),
    ...(certify ? {Reference: [{Type: 'SigRef', TransformMethod: 'DocMDP', TransformParams: {Type: 'TransformParams', P: 1, V: '1.2'}}]} : {}),
    ByteRange: [0, 9999999999, 9999999999, 9999999999], Contents: PDFHexString.of('0'.repeat(capacity * 2))}));
  const widget = ctx.register(ctx.obj({Type: 'Annot', Subtype: 'Widget', FT: 'Sig', Rect: [0, 0, 0, 0],
    T: PDFString.of('OpenPEPLocalSignature'), V: sig, F: 132, P: page.ref}));
  page.node.addAnnot(widget);
  doc.catalog.set(PDFName.of('AcroForm'), ctx.obj({Fields: [widget], SigFlags: 3}));
  if (certify) doc.catalog.set(PDFName.of('Perms'), ctx.obj({DocMDP: sig}));
  let out = await doc.save({useObjectStreams: false});
  const text = latin1(out);
  const marker = '/ByteRange [ 0 9999999999 9999999999 9999999999 ]';
  const at = text.indexOf(marker), contentMarker = '/Contents <' + '0'.repeat(capacity * 2) + '>';
  const content = text.indexOf(contentMarker);
  if (at < 0 || at !== text.lastIndexOf(marker) || content < 0 || content !== text.lastIndexOf(contentMarker)) throw Error('Campo de assinatura ambíguo.');
  const start = content + '/Contents '.length, end = start + capacity * 2 + 2;
  const range = [0, start, end, out.length - end];
  const replacement = `/ByteRange [ ${range.join(' ')} ]`;
  if (replacement.length > marker.length) throw Error('PDF grande demais.');
  out.set(Uint8Array.from(replacement.padEnd(marker.length, ' '), c => c.charCodeAt(0)), at);
  return {pdf: out, range};
}
