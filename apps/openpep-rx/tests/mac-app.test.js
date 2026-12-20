// SPDX-License-Identifier: AGPL-3.0-or-later
// The macOS app (mac/) must prepare the same bytes and take the same ICP-Brasil decision as the
// Node helper. Runs after `npm run build:mac`; skipped elsewhere. Synthetic PDFs and certificates only.
import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {existsSync, mkdtempSync, readFileSync, writeFileSync, rmSync} from 'node:fs';
import {homedir, tmpdir} from 'node:os';
import {join} from 'node:path';
import {X509Certificate} from 'node:crypto';
import {fileURLToPath} from 'node:url';
import {PDFDocument, StandardFonts, degrees} from 'pdf-lib';
import {prepareSignature} from '../local/prepare-pdf.mjs';
import {chainsToICPBrasil, ICP_BRASIL_ROOTS, ICP_BRASIL_INTERMEDIATES} from '../local/icp-brasil.mjs';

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
    ['with date', await samplePDF(), {signingTime: true, appearance: stamp(595, 842, {icp: true, brand: 'Certificado A1 · OpenPEP Assinador', time: 'em 16/12/2026 às 09:00 (UTC-3)'})}],
    ['date without mark', await samplePDF(), {signingTime: true}],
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
    writeFileSync(join(dir, 'case.json'), JSON.stringify([{leaf: signer.raw.toString('base64'), extra: b64(extra), roots: b64(roots),
      intermediates: b64(known), date: new Date(date).toISOString().replace(/\.\d+Z$/, 'Z')}]));
    const run = spawnSync(app, ['--check-icp', join(dir, 'case.json')], {encoding: 'utf8', timeout: 60_000});
    assert.equal(run.status, 0, `${label}: ${run.stderr}`);
    assert.equal(run.stdout.trim(), String(expected), `app: ${label}`);
  }
});

test('the app and the Node helper agree on every embedded ICP-Brasil intermediate', {skip}, () => {
  // Each public intermediate is checked as if it were the signer, so algorithms, extensions and name encodings of the real
  // hierarchy go through the Swift check. The CA rule is lifted on both sides only for this comparison.
  const asSigner = cert => new Proxy(cert, {get: (target, key) => key === 'ca' ? false : typeof target[key] === 'function' ? target[key].bind(target) : target[key]});
  const now = Date.now(), b64 = list => list.map(cert => cert.raw.toString('base64'));
  const expected = ICP_BRASIL_INTERMEDIATES.map(cert => chainsToICPBrasil(asSigner(cert), [], {now}));
  const date = new Date(now).toISOString().replace(/\.\d+Z$/, 'Z');
  writeFileSync(join(dir, 'embedded.json'), JSON.stringify(ICP_BRASIL_INTERMEDIATES.map(cert => ({leaf: cert.raw.toString('base64'), extra: [],
    roots: b64(ICP_BRASIL_ROOTS), intermediates: b64(ICP_BRASIL_INTERMEDIATES), date, allowCA: true}))));
  const run = spawnSync(app, ['--check-icp', join(dir, 'embedded.json')], {encoding: 'utf8', timeout: 120_000});
  assert.equal(run.status, 0, run.stderr);
  const actual = run.stdout.trim().split('\n').map(line => line === 'true');
  assert.equal(actual.length, expected.length);
  // Apple's Security framework cannot verify Ed448. In the embedded set only the metrology branch under AC Raiz v6
  // (INMETRO and its OM-BR CAs, which certify measuring instruments, not people) uses it: there the app says false.
  const differ = ICP_BRASIL_INTERMEDIATES.filter((cert, i) => actual[i] !== expected[i]);
  for (const cert of differ) {
    assert.equal(cert.publicKey.asymmetricKeyType, 'ed448', `${cert.subject.split('\n').pop()} differs for another reason`);
    assert.equal(actual[ICP_BRASIL_INTERMEDIATES.indexOf(cert)], false);
  }
  assert.ok(differ.length <= 5, 'only the Ed448 metrology branch may differ');
  // AC SAFEWEB CD V12 names its issuer in PrintableString, and AC Safeweb v12 names itself in UTF8String: the link
  // holds only when names are compared as OpenSSL does (SecTrust refuses it), so it must stay in this comparison.
  assert.ok(ICP_BRASIL_INTERMEDIATES.some((cert, i) => cert.subject.endsWith('CN=AC SAFEWEB CD V12') && expected[i] && actual[i]));
  assert.ok(expected.filter(Boolean).length > 100, 'most embedded intermediates chain today');
});

test('a click on the page places the stamp under the pointer', {skip}, async () => {
  const pdf = join(dir, 'placement.pdf'), rotated = join(dir, 'placement-90.pdf');
  writeFileSync(pdf, await samplePDF());
  writeFileSync(rotated, await samplePDF({rotate: 90}));
  // Expected fractions, computed by hand in the page as displayed: (left, top) is the click, from the top-left corner.
  const expect = (dw, dh, left, top, size) => {
    const width = Math.min(size, dw * .85, dh * 200 / 52 * .85), height = width * 52 / 200;
    const x = Math.min(Math.max(left - width / 2, 0), dw - width), y = Math.min(Math.max(top - height / 2, 0), dh - height);
    return {x: x / dw, y: y / dh, width: width / dw, height: height / dh};
  };
  // PDF user space has its origin at the bottom-left; /Rotate 90 turns the page clockwise, so the user-space
  // left edge becomes the top and the bottom edge becomes the left.
  const cases = [
    ['middle of page 2', {pdf, page: 2, x: 300, y: 400, size: 180}, expect(595, 842, 300, 842 - 400, 180)],
    ['near the bottom edge', {pdf, page: 1, x: 100, y: 5, size: 140}, expect(595, 842, 100, 842 - 5, 140)],
    ['near the right edge, large', {pdf, page: 1, x: 590, y: 700, size: 230}, expect(595, 842, 590, 842 - 700, 230)],
    ['rotated page', {pdf: rotated, page: 1, x: 200, y: 600, size: 180}, expect(842, 595, 600, 200, 180)],
    ['rotated page, near the bottom', {pdf: rotated, page: 2, x: 590, y: 100, size: 140}, expect(842, 595, 100, 590, 140)],
  ];
  writeFileSync(join(dir, 'placement.json'), JSON.stringify(cases.map(([, input]) => input)));
  const run = spawnSync(app, ['--check-placement', join(dir, 'placement.json')], {encoding: 'utf8', timeout: 60_000});
  assert.equal(run.status, 0, run.stderr);
  const lines = run.stdout.trim().split('\n').map(line => JSON.parse(line));
  cases.forEach(([label, input, wanted], i) => {
    const got = lines[i];
    assert.ok(got, `${label}: no placement`);
    assert.equal(got.page, input.page, label);
    assert.equal(got.dropInPlace, true, `${label}: dragging the stamp without moving it shifts it`);
    for (const key of ['x', 'y', 'width', 'height']) assert.ok(Math.abs(got[key] - wanted[key]) < 1e-3, `${label}: ${key} ${got[key]} != ${wanted[key]}`);
  });
});

test('swapping in the preview keeps the reader where they were', {skip}, async () => {
  const pdf = join(dir, 'keep.pdf');
  writeFileSync(pdf, await samplePDF());
  const run = spawnSync(app, ['--check-keep-position', pdf], {encoding: 'utf8', timeout: 60_000});
  assert.equal(run.status, 0, run.stderr);
  const [bx, by, ax, ay] = run.stdout.trim().split(' ').map(Number);
  assert.ok(by > 100, `the check must start away from the top (offset ${by})`);
  assert.ok(Math.abs(ax - bx) < 0.5 && Math.abs(ay - by) < 0.5, `moved from ${bx},${by} to ${ax},${ay}`);
});

test('the default certificate is selected only when it is listed, and its preferences round-trip through new instances', {skip}, async () => {
  const saved = {id: 'aaa', source: 'vidaas', name: 'MEDICA SINTETICA'};
  const cases = {suite: 'br.com.openpep.assinador.selfcheck',
    picks: [
      {saved, source: 'vidaas', listed: ['bbb', 'aaa']},   // default listed: chosen even if not first
      {saved, source: 'vidaas', listed: ['bbb']},          // default missing: nothing, never another holder
      {saved, source: 'vidaas', listed: []},
      {saved, source: 'keychain', listed: ['ccc', 'ddd']}, // another source queried on purpose: its first
      {saved: null, source: 'keychain', listed: ['ccc']},  // no default yet: the first, as before
      {saved: null, source: 'vidaas', listed: []},
    ],
    expiry: [
      {notAfter: '2027-06-01T15:00:00Z', now: '2026-12-19T15:00:00Z'},
      {notAfter: '2027-01-08T15:00:00Z', now: '2026-12-19T15:00:00Z'},
      {notAfter: '2026-12-20T15:00:00Z', now: '2026-12-19T15:00:00Z'},
      {notAfter: '2026-12-01T15:00:00Z', now: '2026-12-19T15:00:00Z'},
    ],
    stamps: [
      {date: '2026-12-16T12:00:00Z', zone: 'America/Sao_Paulo'},
      {date: '2026-12-16T12:00:00Z', zone: 'America/Manaus'},
      {date: '2026-12-16T12:00:00Z', zone: 'UTC'},
      {date: '2026-12-16T12:00:00Z', zone: 'Asia/Kolkata'},
    ]};
  writeFileSync(join(dir, 'default.json'), JSON.stringify(cases));
  const run = spawnSync(app, ['--check-default', join(dir, 'default.json')], {encoding: 'utf8', timeout: 60_000});
  // The throwaway suite is emptied by the app; cfprefsd still leaves its empty file behind.
  rmSync(join(homedir(), 'Library/Preferences', cases.suite + '.plist'), {force: true});
  assert.equal(run.status, 0, run.stderr);
  const got = JSON.parse(run.stdout);
  assert.deepEqual(got.picks, ['aaa', null, null, 'ccc', 'ccc', null]);
  assert.equal(got.expiry[0], null);
  assert.equal(got.expiry[1], 'Este certificado vence em 20 dias, em 08/01/2027.');
  assert.equal(got.expiry[2], 'Este certificado vence em 1 dia, em 20/12/2026.');
  assert.match(got.expiry[3], /^Este certificado venceu em 01\/12\/2026\./);
  assert.deepEqual(got.stamps, ['em 16/12/2026 às 09:00 (UTC-3)', 'em 16/12/2026 às 08:00 (UTC-4)', 'em 16/12/2026 às 12:00 (UTC)',
    'em 16/12/2026 às 17:30 (UTC+5:30)']);
  assert.deepEqual(got.roundTrip, {startsEmpty: true, kept: true, forgotten: true, sizeKept: true, timeOffKept: true});
});

test('with the date option the signature carries the signing time and the PDF its /M; without it, neither', {skip}, async () => {
  const ok = (...args) => { const r = spawnSync('openssl', args, {cwd: dir, encoding: 'latin1'}); assert.equal(r.status, 0, r.stderr); return r.stdout; };
  ok('req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'signer.key', '-out', 'signer.pem', '-days', '30', '-subj', '/CN=TITULAR SINTETICO:00000000000');
  ok('pkcs12', '-export', '-inkey', 'signer.key', '-in', 'signer.pem', '-out', 'signer.p12', '-passout', 'pass:sintetica');
  writeFileSync(join(dir, 'sign-in.pdf'), await samplePDF());
  for (const dated of [true, false]) {
    const options = {format: 'pkcs7', date: new Date().toISOString(), signingTime: dated,
      appearance: stamp(595, 842, {icp: true, brand: 'Certificado A1 · OpenPEP Assinador', ...(dated ? {time: 'em 16/12/2026 às 09:00 (UTC-3)'} : {})})};
    const output = join(dir, `signed-${dated}.pdf`);
    const run = spawnSync(app, ['--check-sign', join(dir, 'sign-in.pdf'), output, JSON.stringify(options), join(dir, 'signer.p12'), 'sintetica'], {encoding: 'utf8', timeout: 60_000});
    assert.equal(run.status, 0, run.stderr);
    const pdf = readFileSync(output), text = pdf.toString('latin1');
    const hex = text.match(/\/Contents <([0-9a-fA-F]+)>/)[1];
    writeFileSync(join(dir, 'sig.der'), Buffer.from(hex.length % 2 ? hex + '0' : hex, 'hex'));
    const printed = ok('cms', '-cmsout', '-print', '-inform', 'DER', '-in', 'sig.der');
    assert.equal(/signingTime/.test(printed), dated, `signingTime ${dated ? 'missing' : 'present'}`);
    assert.equal(/\/M \(D:\d{14}/.test(text), dated, `/M ${dated ? 'missing' : 'present'}`);
  }
});

test('right after opening, the whole first page is in view', {skip}, async () => {
  for (const [label, pdf, w, h] of [['portrait page, wide window', await samplePDF(), 1100, 640], ['portrait page, tall window', await samplePDF(), 600, 900],
    ['rotated page', await samplePDF({rotate: 90}), 1100, 640]]) {
    const file = join(dir, 'fit.pdf');
    writeFileSync(file, pdf);
    const run = spawnSync(app, ['--check-fit', file, String(w), String(h)], {encoding: 'utf8', timeout: 60_000});
    assert.equal(run.status, 0, `${label}: ${run.stderr}`);
    const got = JSON.parse(run.stdout);
    assert.equal(got.inside, true, `${label}: the page does not fit in the view`);
    assert.ok(got.fill > 0.85, `${label}: the page fills only ${got.fill} of the view`);
  }
});
