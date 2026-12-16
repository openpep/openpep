// SPDX-License-Identifier: AGPL-3.0-or-later
// The macOS app (mac/) must prepare the same bytes and take the same ICP-Brasil decision as the
// Node helper. Runs after `npm run build:mac`; skipped elsewhere. Synthetic PDFs and certificates only.
import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {existsSync, mkdtempSync, readFileSync, writeFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {X509Certificate} from 'node:crypto';
import {fileURLToPath} from 'node:url';
import {PDFDocument, StandardFonts, degrees} from 'pdf-lib';
import {prepareSignature} from '../local/prepare-pdf.mjs';
import {chainsToICPBrasil} from '../local/icp-brasil.mjs';

const app = fileURLToPath(new URL('../mac/build/OpenPEP Assinador.app/Contents/MacOS/OpenPEPAssinador', import.meta.url));
const skip = process.platform !== 'darwin' || !existsSync(app) ? 'Requer macOS e o aplicativo compilado com npm run build:mac.' : false;
const dir = mkdtempSync(join(tmpdir(), 'openpep-mac-app-'));
test.after(() => rmSync(dir, {recursive: true, force: true}));

async function samplePDF({rotate = 0} = {}) {
  const doc = await PDFDocument.create(), font = await doc.embedFont(StandardFonts.Helvetica);
  for (let i = 1; i <= 2; i++) { const page = doc.addPage([595, 842]); page.drawText(`Documento ficticio, pagina ${i}`, {x: 50, y: 780, size: 16, font}); if (rotate) page.setRotation(degrees(rotate)); }
  return Buffer.from(await doc.save());
}
const stamp = (dw, dh, extra) => ({page: 2, x: .1, y: .7, width: 140 / dw, height: 140 * 52 / 200 / dh, name: 'MEDICA SINTETICA DA SILVA:00000000000', ...extra});

test('the app prepares exactly the bytes the Node helper prepares', {skip}, async () => {
  const cases = [
    ['ICP-Brasil mark', await samplePDF(), {appearance: stamp(595, 842, {icp: true, brand: 'Certificado A1 · OpenPEP Assinador'})}],
    ['bem-te-vi', await samplePDF(), {appearance: stamp(595, 842, {icp: false, brand: 'VIDaaS · OpenPEP Assinador'})}],
    ['rotated page', await samplePDF({rotate: 90}), {appearance: stamp(842, 595, {icp: true, brand: 'Certificado A1 · OpenPEP Assinador'})}],
    ['without mark', await samplePDF(), {}],
  ];
  for (const [label, pdf, extra] of cases) {
    const options = {format: 'pkcs7', date: '2026-12-16T12:00:00.000Z', ...extra};
    const expected = await prepareSignature(pdf, {...options, date: new Date(options.date)});
    const input = join(dir, 'in.pdf'), output = join(dir, 'out.pdf');
    writeFileSync(input, pdf);
    const run = spawnSync(app, ['--check-prepare', input, output, JSON.stringify(options)], {encoding: 'utf8', timeout: 60_000});
    assert.equal(run.status, 0, `${label}: ${run.stderr}`);
    assert.equal(run.stdout.trim(), expected.range.join(' '), label);
    assert.ok(readFileSync(output).equals(Buffer.from(expected.pdf)), `${label}: bytes differ`);
  }
  // Refusals carry the same message.
  const signed = Buffer.concat([await samplePDF(), Buffer.from('\n/ByteRange [0 1 2 3]\n')]);
  writeFileSync(join(dir, 'refused.pdf'), signed);
  await assert.rejects(prepareSignature(signed), /PDF não aceito para assinatura\./);
  const refused = spawnSync(app, ['--check-prepare', join(dir, 'refused.pdf'), join(dir, 'x.pdf'), '{"format":"pkcs7","date":"2026-12-16T12:00:00Z"}'], {encoding: 'utf8', timeout: 60_000});
  assert.equal(refused.status, 2);
  assert.equal(refused.stderr.trim(), 'PDF não aceito para assinatura.');
});

test('the app and the Node helper agree on when a chain reaches ICP-Brasil', {skip}, () => {
  const ok = (...args) => { const r = spawnSync('openssl', args, {cwd: dir, encoding: 'latin1'}); assert.equal(r.status, 0, r.stderr); };
  writeFileSync(join(dir, 'ext.cnf'), '[ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n[leaf]\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,nonRepudiation\nauthorityKeyIdentifier=keyid\n');
  const issue = (name, subject, issuer, extensions) => {
    ok('req', '-new', '-newkey', 'rsa:2048', '-nodes', '-keyout', name + '.key', '-out', name + '.csr', '-subj', subject);
    ok('x509', '-req', '-in', name + '.csr', ...(issuer ? ['-CA', issuer + '.pem', '-CAkey', issuer + '.key'] : ['-signkey', name + '.key']),
      '-set_serial', String(Date.now() % 1e9), '-days', '30', '-extfile', 'ext.cnf', '-extensions', extensions, '-out', name + '.pem');
    return new X509Certificate(readFileSync(join(dir, name + '.pem')));
  };
  const root = issue('root', '/CN=RAIZ SINTETICA', null, 'ca'), inter = issue('inter', '/CN=AC SINTETICA', 'root', 'ca');
  const leaf = issue('leaf', '/CN=TITULAR SINTETICO:00000000000', 'inter', 'leaf'), stranger = issue('stranger', '/CN=OUTRA RAIZ', null, 'ca');
  const now = Date.now(), later = now + 60 * 86_400_000;
  const cases = [
    ['complete chain', leaf, [inter], [root], [], now, true],
    ['missing intermediate', leaf, [], [root], [], now, false],
    ['intermediate from the embedded set', leaf, [], [root], [inter], now, true],
    ['foreign root', leaf, [inter], [stranger], [], now, false],
    ['expired on that date', leaf, [inter], [root], [], later, false],
    ['a CA as signer', inter, [], [root], [], now, false],
  ];
  for (const [label, signer, extra, roots, known, date, expected] of cases) {
    assert.equal(chainsToICPBrasil(signer, extra, {roots, known, now: date}), expected, `Node: ${label}`);
    const b64 = list => list.map(cert => cert.raw.toString('base64'));
    writeFileSync(join(dir, 'case.json'), JSON.stringify({leaf: signer.raw.toString('base64'), extra: b64(extra), roots: b64(roots),
      intermediates: b64(known), date: new Date(date).toISOString().replace(/\.\d+Z$/, 'Z')}));
    const run = spawnSync(app, ['--check-icp', join(dir, 'case.json')], {encoding: 'utf8', timeout: 60_000});
    assert.equal(run.status, 0, `${label}: ${run.stderr}`);
    assert.equal(run.stdout.trim(), String(expected), `app: ${label}`);
  }
});
