// SPDX-License-Identifier: AGPL-3.0-or-later
// Synthetic A1 certificates are generated per run with the openssl CLI and never stored.
import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {spawnSync} from 'node:child_process';
import {mkdtempSync, readFileSync, writeFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createHash} from 'node:crypto';
import {PDFDocument} from 'pdf-lib';
import {readPKCS12} from '../local/pkcs12.mjs';
import {signPreparedPDF, signCAdES, ICP_BRASIL_AD_RB} from '../local/cades.mjs';
import {prepareSignature} from '../local/prepare-pdf.mjs';
import {createLocalServer} from '../local/server.mjs';

const dir = mkdtempSync(join(tmpdir(), 'openpep-rx-a1-'));
test.after(() => rmSync(dir, {recursive: true, force: true}));
function openssl(...args) {
  const result = spawnSync('openssl', args, {cwd: dir, encoding: 'latin1'});
  assert.ok(!result.error, 'O teste requer o comando openssl.');
  return result;
}
const ok = (...args) => { const r = openssl(...args); assert.equal(r.status, 0, r.stderr); return r; };
ok('req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'key.pem', '-out', 'cert.pem', '-days', '2', '-subj', '/CN=TITULAR SINTETICO:00000000000');
ok('req', '-x509', '-newkey', 'rsa:1024', '-nodes', '-keyout', 'weak.pem', '-out', 'weak-cert.pem', '-days', '2', '-subj', '/CN=CHAVE CURTA');
const PASSWORD = 'senha-sintetica-1';
const pfx = (name, ...extra) => { ok('pkcs12', '-export', '-inkey', 'key.pem', '-in', 'cert.pem', '-out', name, '-passout', 'pass:' + PASSWORD, ...extra); return readFileSync(join(dir, name)); };
const modern = pfx('modern.p12', '-keypbe', 'AES-256-CBC', '-certpbe', 'AES-256-CBC', '-macalg', 'sha256');
const tripleDES = pfx('3des.p12', '-keypbe', 'PBE-SHA1-3DES', '-certpbe', 'PBE-SHA1-3DES', '-macalg', 'sha1');
// OpenSSL 3 needs -legacy for RC2; LibreSSL (macOS) uses RC2 certificate bags by default.
const pkcs12Help = openssl('pkcs12', '-help').stderr, legacyArgs = pkcs12Help.includes('-legacy') ? ['-legacy'] : [];
const rc2 = pfx('rc2.p12', ...legacyArgs, '-certpbe', 'PBE-SHA1-RC2-40', '-keypbe', 'PBE-SHA1-3DES');

async function blankPDF() { const doc = await PDFDocument.create(); doc.addPage([420, 595]); return Buffer.from(await doc.save()); }
function signatureParts(pdf) {
  const match = /\/ByteRange \[ 0 (\d+) (\d+) (\d+) \]/.exec(pdf.toString('latin1'));
  const start = Number(match[1]), end = Number(match[2]);
  const hex = pdf.subarray(start + 1, end - 1).toString('latin1');
  writeFileSync(join(dir, 'content.bin'), Buffer.concat([pdf.subarray(0, start), pdf.subarray(end)]));
  // DER is self-delimiting: trailing zero padding is outside the outer SEQUENCE.
  const cms = Buffer.from(hex, 'hex'), size = cms[1] === 0x82 ? cms.readUInt16BE(2) + 4 : cms[1] === 0x83 ? cms.readUIntBE(2, 3) + 5 : 0;
  writeFileSync(join(dir, 'signature.der'), cms.subarray(0, size));
}

test('A1 files protected with AES, 3DES and legacy RC2 open with the right password only', () => {
  for (const file of [modern, tripleDES, rc2]) {
    const {certificate, key, chain} = readPKCS12(file, PASSWORD);
    assert.match(certificate.subject, /TITULAR SINTETICO/);
    assert.equal(key.asymmetricKeyDetails.modulusLength, 2048);
    assert.equal(chain[0], certificate);
  }
  for (const wrong of ['', 'senha errada', PASSWORD + ' ']) {
    assert.throws(() => readPKCS12(modern, wrong), error => /Confira o arquivo e a senha/.test(error.message) && !error.message.includes(wrong || '\0'));
  }
  assert.throws(() => readPKCS12(Buffer.from('não é um certificado'), PASSWORD), /Confira o arquivo e a senha/);
});

test('PAdES output carries the ICP-Brasil AD-RB attributes and verifies with independent tools', async t => {
  const prepared = await prepareSignature(await blankPDF(), {format: 'cades', date: new Date('2026-12-15T12:00:00Z')});
  assert.match(Buffer.from(prepared.pdf).toString('latin1'), /\/SubFilter \/ETSI\.CAdES\.detached/);
  const signed = signPreparedPDF(Buffer.from(prepared.pdf), prepared.range, readPKCS12(rc2, PASSWORD));
  const [, start, end] = prepared.range;
  assert.equal(signed.length, prepared.pdf.length);
  assert.ok(signed.subarray(0, start).equals(Buffer.from(prepared.pdf).subarray(0, start)) && signed.subarray(end).equals(Buffer.from(prepared.pdf).subarray(end)));
  writeFileSync(join(dir, 'signed.pdf'), signed); signatureParts(signed);
  const verified = openssl('cms', '-verify', '-inform', 'DER', '-in', 'signature.der', '-content', 'content.bin', '-binary', '-noverify', '-out', join(dir, 'out.bin'));
  assert.equal(verified.status, 0, verified.stderr);
  const printed = ok('cms', '-cmsout', '-print', '-inform', 'DER', '-in', 'signature.der').stdout;
  for (const oid of ['1.2.840.113549.1.9.3', '1.2.840.113549.1.9.4', '1.2.840.113549.1.9.16.2.47', '1.2.840.113549.1.9.16.2.15']) assert.ok(printed.includes(oid), oid);
  assert.ok(!printed.includes('signingTime'), 'PAdES baseline keeps the signing time in /M, not in the CMS.');
  const der = readFileSync(join(dir, 'signature.der'));
  assert.ok(der.includes(Buffer.from(ICP_BRASIL_AD_RB.sha256, 'hex')) && der.includes(Buffer.from(ICP_BRASIL_AD_RB.uri)));
  // Tampering with signed bytes must be detected by the independent verifier.
  const tampered = Buffer.from(readFileSync(join(dir, 'content.bin'))); tampered[10] ^= 1; writeFileSync(join(dir, 'content.bin'), tampered);
  assert.notEqual(openssl('cms', '-verify', '-inform', 'DER', '-in', 'signature.der', '-content', 'content.bin', '-binary', '-noverify', '-out', join(dir, 'out.bin')).status, 0);
  const pdfsig = spawnSync('pdfsig', [join(dir, 'signed.pdf')], {encoding: 'utf8'});
  if (pdfsig.error) return t.skip('pdfsig (poppler-utils) indisponível: verificação PDF independente não executada.');
  assert.match(pdfsig.stdout, /Signature Type: ETSI\.CAdES\.detached/);
  assert.match(pdfsig.stdout, /Signature Validation: Signature is Valid\./);
});

test('keys below the ICP-Brasil minimum are refused', () => {
  ok('pkcs12', '-export', '-inkey', 'weak.pem', '-in', 'weak-cert.pem', '-out', 'weak.p12', '-passout', 'pass:' + PASSWORD);
  assert.throws(() => signCAdES(Buffer.from('conteúdo'), readPKCS12(readFileSync(join(dir, 'weak.p12')), PASSWORD)), /2048/);
});

async function local(t, overrides = {}) {
  const calls = [];
  const server = createLocalServer({available: false, signer: async command => { calls.push(command); throw Error('native must not run'); }, ...overrides});
  server.listen(0, '127.0.0.1'); await once(server, 'listening');
  t.after(() => new Promise(resolve => { server.close(resolve); server.closeAllConnections(); }));
  const origin = `http://127.0.0.1:${server.address().port}`, base = {'X-OpenPEP-Request': 'local'};
  const cookie = (await fetch(origin + server.launchPath, {redirect: 'manual'})).headers.get('Set-Cookie').split(';')[0];
  const session = await (await fetch(origin + '/api/local/session', {headers: {...base, Cookie: cookie}})).json();
  const request = (route, body, headers = {}) => fetch(origin + '/api/local/' + route, {method: 'POST',
    headers: {...base, 'X-OpenPEP-Local': session.token, Origin: origin, 'Content-Type': Buffer.isBuffer(body) ? 'application/pdf' : 'application/json', ...headers},
    body: Buffer.isBuffer(body) ? body : JSON.stringify(body)});
  return {origin, session, request, calls};
}
async function review(s, headers) {
  const response = await s.request('prepare', await blankPDF(), headers); assert.equal(response.status, 200);
  const bytes = Buffer.from(await response.arrayBuffer());
  return {bytes, ticket: response.headers.get('X-Document-Ticket'), hash: response.headers.get('X-Document-SHA256')};
}

test('local helper signs with an A1 opened for one attempt, without native code', async t => {
  const s = await local(t);
  assert.equal(s.session.a1, true); assert.equal(s.session.ready, false);
  assert.equal((await s.request('a1', {pfx: modern.toString('base64'), password: 'errada'})).status, 422);
  const opened = await s.request('a1', {pfx: modern.toString('base64'), password: PASSWORD});
  assert.equal(opened.status, 200);
  const {certificate} = await opened.json();
  assert.equal(certificate.name, 'TITULAR SINTETICO'); assert.equal(certificate.kind, 'a1');
  // A PDF prepared for VIDaaS (pkcs7) cannot be signed with the A1 key, and the attempt consumes it.
  const vidaas = await review(s);
  assert.equal((await s.request('sign', {ticket: vidaas.ticket, hash: vidaas.hash, identity: certificate.id, confirm: true})).status, 409);
  await s.request('a1', {pfx: modern.toString('base64'), password: PASSWORD});
  const doc = await review(s, {'X-OpenPEP-Signer': 'a1'});
  assert.match(doc.bytes.toString('latin1'), /ETSI\.CAdES\.detached/);
  const marked = await s.request('appearance', {ticket: doc.ticket, hash: doc.hash, identity: certificate.id, page: 1, x: .05, y: .05, width: 180 / 420, height: 46.8 / 595});
  assert.equal(marked.status, 200);
  const final = {ticket: marked.headers.get('X-Document-Ticket'), hash: marked.headers.get('X-Document-SHA256')};
  const signed = await s.request('sign', {...final, identity: certificate.id, confirm: true});
  assert.equal(signed.status, 200);
  const pdf = Buffer.from(await signed.arrayBuffer());
  assert.notEqual(createHash('sha256').update(pdf).digest('hex'), final.hash);
  signatureParts(pdf);
  assert.equal(openssl('cms', '-verify', '-inform', 'DER', '-in', 'signature.der', '-content', 'content.bin', '-binary', '-noverify', '-out', join(dir, 'out.bin')).status, 0);
  // The key served one signature: a new review cannot reuse it.
  const again = await review(s, {'X-OpenPEP-Signer': 'a1'});
  assert.equal((await s.request('sign', {ticket: again.ticket, hash: again.hash, identity: certificate.id, confirm: true})).status, 409);
  assert.deepEqual(s.calls, []);
});

test('an opened A1 expires after 10 minutes and is not reachable from a paired web origin', async t => {
  let time = Date.now();
  const web = 'https://rx.example.br', s = await local(t, {webOrigins: web, now: () => time}), challenge = 'b'.repeat(64);
  const {certificate} = await (await s.request('a1', {pfx: modern.toString('base64'), password: PASSWORD})).json();
  const paired = await (await s.request('pair', {origin: web, challenge})).json();
  const foreign = (route, body, headers = {}) => fetch(s.origin + '/api/local/' + route, {method: 'POST', headers: {Origin: web, 'Sec-Fetch-Site': 'cross-site', 'X-OpenPEP-Request': 'local', 'X-OpenPEP-Local': paired.token, 'Content-Type': Buffer.isBuffer(body) ? 'application/pdf' : 'application/json', ...headers}, body: Buffer.isBuffer(body) ? body : JSON.stringify(body)});
  const prepared = await foreign('prepare', await blankPDF(), {'X-OpenPEP-Signer': 'a1'});
  assert.equal(prepared.status, 200);
  assert.doesNotMatch(Buffer.from(await prepared.arrayBuffer()).toString('latin1'), /ETSI\.CAdES/);
  const ticket = prepared.headers.get('X-Document-Ticket'), hash = prepared.headers.get('X-Document-SHA256');
  assert.equal((await foreign('appearance', {ticket, hash, identity: certificate.id, page: 1, x: .05, y: .05, width: 180 / 612, height: 46.8 / 792})).status, 422);
  // The web origin cannot reach the A1 key; the request falls to VIDaaS and fails without consuming the A1.
  const again = await foreign('prepare', await blankPDF());
  assert.notEqual((await foreign('sign', {ticket: again.headers.get('X-Document-Ticket'), hash: again.headers.get('X-Document-SHA256'), identity: certificate.id, confirm: true})).status, 200);
  const local1 = await review(s, {'X-OpenPEP-Signer': 'a1'});
  const marked = await s.request('appearance', {ticket: local1.ticket, hash: local1.hash, identity: certificate.id, page: 1, x: .05, y: .05, width: 180 / 420, height: 46.8 / 595});
  assert.equal(marked.status, 200, 'the A1 is still open locally after the web attempts');
  local1.ticket = marked.headers.get('X-Document-Ticket'); local1.hash = marked.headers.get('X-Document-SHA256');
  time += 600_001;
  assert.equal((await s.request('sign', {ticket: local1.ticket, hash: local1.hash, identity: certificate.id, confirm: true})).status, 409);
});

test('expired A1 certificates and paired web origins are refused', async t => {
  const late = await local(t, {now: () => Date.now() + 10 * 86_400_000});
  assert.match((await (await late.request('a1', {pfx: modern.toString('base64'), password: PASSWORD})).json()).error, /prazo de validade/);
  const web = 'https://rx.example.br', s = await local(t, {webOrigins: web}), challenge = 'a'.repeat(64);
  const paired = await (await s.request('pair', {origin: web, challenge})).json();
  const foreign = await fetch(s.origin + '/api/local/a1', {method: 'POST', headers: {Origin: web, 'Sec-Fetch-Site': 'cross-site', 'X-OpenPEP-Request': 'local', 'X-OpenPEP-Local': paired.token, 'Content-Type': 'application/json'}, body: JSON.stringify({pfx: modern.toString('base64'), password: PASSWORD})});
  assert.equal(foreign.status, 403);
  const session = await (await fetch(s.origin + '/api/local/session', {headers: {Origin: web, 'X-OpenPEP-Request': 'local', 'X-OpenPEP-Local': paired.token}})).json();
  assert.equal(session.a1, false);
});

test('malformed files and unsupported protection get clear messages', () => {
  for (const bytes of ['3000', '3003020103', '300602010330013000']) {
    assert.throws(() => readPKCS12(Buffer.from(bytes, 'hex'), PASSWORD), error => /Confira o arquivo e a senha/.test(error.message));
  }
  // Camellia is a valid PBES2 cipher that this reader does not implement: not a password problem.
  const camellia = pfx('camellia.p12', '-keypbe', 'camellia-256-cbc', '-certpbe', 'AES-256-CBC');
  assert.throws(() => readPKCS12(camellia, PASSWORD), /proteção não suportada/);
});

test('A1 files with excessive iterations are refused before deriving keys', t => {
  // LibreSSL (macOS) has no -iter option; OpenSSL 3 (CI) does.
  if (!pkcs12Help.includes('-iter')) return t.skip('openssl sem -iter: arquivo com muitas iterações não gerado.');
  const slow = pfx('slow.p12', '-keypbe', 'AES-256-CBC', '-certpbe', 'AES-256-CBC', '-iter', '2000000');
  const started = Date.now();
  assert.throws(() => readPKCS12(slow, PASSWORD), /proteção não suportada/);
  assert.ok(Date.now() - started < 1000, 'the iteration cap is checked before deriving keys');
});

test('the opened A1 key is dropped by a timer even when no request arrives', async t => {
  const timers = [];
  const s = await local(t, {timer: (run, ms) => { timers.push({run, ms}); return {unref() {}}; }});
  const {certificate} = await (await s.request('a1', {pfx: modern.toString('base64'), password: PASSWORD})).json();
  assert.equal(timers.length, 1); assert.equal(timers[0].ms, 600_000);
  const doc = await review(s, {'X-OpenPEP-Signer': 'a1'});
  timers[0].run(); // ten minutes later, with no request in between
  const closed = await s.request('appearance', {ticket: doc.ticket, hash: doc.hash, identity: certificate.id, page: 1, x: .05, y: .05, width: 180 / 420, height: 46.8 / 595});
  assert.equal(closed.status, 409);
  const body = await closed.json();
  assert.equal(body.a1Closed, true); assert.match(body.error, /Abra o certificado A1 novamente/);
  assert.deepEqual(s.calls, [], 'a closed A1 never falls through to the native signer');
});

test('a failed opening closes the previous A1 and the page is told to open it again', async t => {
  const s = await local(t);
  const {certificate} = await (await s.request('a1', {pfx: modern.toString('base64'), password: PASSWORD})).json();
  const doc = await review(s, {'X-OpenPEP-Signer': 'a1'});
  assert.equal((await s.request('a1', {pfx: modern.toString('base64'), password: 'errada'})).status, 422);
  const signed = await s.request('sign', {ticket: doc.ticket, hash: doc.hash, identity: certificate.id, confirm: true});
  assert.equal(signed.status, 409);
  const body = await signed.json();
  assert.equal(body.a1Closed, true); assert.doesNotMatch(body.error, /outro certificado/);
  // A PDF prepared for VIDaaS and signed with the A1 consumes the key and says so.
  await s.request('a1', {pfx: modern.toString('base64'), password: PASSWORD});
  const vidaas = await review(s);
  const mismatch = await (await s.request('sign', {ticket: vidaas.ticket, hash: vidaas.hash, identity: certificate.id, confirm: true})).json();
  assert.equal(mismatch.a1Closed, true);
  assert.deepEqual(s.calls, []);
});

test('holder names keep commas without the RFC 2253 escape', async t => {
  ok('req', '-new', '-x509', '-key', 'key.pem', '-out', 'comma.pem', '-days', '2', '-subj', '/CN=TITULAR SINTETICO, FILHO:00000000000');
  ok('pkcs12', '-export', '-inkey', 'key.pem', '-in', 'comma.pem', '-out', 'comma.p12', '-passout', 'pass:' + PASSWORD);
  const s = await local(t);
  const {certificate} = await (await s.request('a1', {pfx: readFileSync(join(dir, 'comma.p12')).toString('base64'), password: PASSWORD})).json();
  assert.equal(certificate.name, 'TITULAR SINTETICO, FILHO');
});
