// SPDX-License-Identifier: AGPL-3.0-or-later
// A synthetic root, intermediate and signer are generated per run with the openssl CLI; the
// real ICP-Brasil roots are only parsed and compared with their recorded fingerprints.
import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {spawnSync} from 'node:child_process';
import {mkdtempSync, readFileSync, writeFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createHash, X509Certificate} from 'node:crypto';
import {PDFDocument} from 'pdf-lib';
import {ICP_BRASIL_ROOTS, ICP_BRASIL_INTERMEDIATES, chainsToICPBrasil, certificatesFromBase64} from '../local/icp-brasil.mjs';
import {prepareSignature} from '../local/prepare-pdf.mjs';
import {createLocalServer} from '../local/server.mjs';

const dir = mkdtempSync(join(tmpdir(), 'openpep-rx-icp-'));
test.after(() => rmSync(dir, {recursive: true, force: true}));
const ok = (...args) => { const r = spawnSync('openssl', args, {cwd: dir, encoding: 'latin1'}); assert.ok(!r.error, 'O teste requer o comando openssl.'); assert.equal(r.status, 0, r.stderr); return r; };
writeFileSync(join(dir, 'ext.cnf'), '[ca]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n[leaf]\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,nonRepudiation\nauthorityKeyIdentifier=keyid\n');
const issue = (name, subject, issuer, extensions) => {
  ok('req', '-new', '-newkey', 'rsa:2048', '-nodes', '-keyout', name + '.key', '-out', name + '.csr', '-subj', subject);
  const signer = issuer ? ['-CA', issuer + '.pem', '-CAkey', issuer + '.key'] : ['-signkey', name + '.key'];
  ok('x509', '-req', '-in', name + '.csr', ...signer, '-set_serial', String(Date.now() % 1e9), '-days', '30', '-extfile', 'ext.cnf', '-extensions', extensions, '-out', name + '.pem');
  return new X509Certificate(readFileSync(join(dir, name + '.pem')));
};
const root = issue('root', '/CN=RAIZ SINTETICA', null, 'ca');
const intermediate = issue('inter', '/CN=AC SINTETICA', 'root', 'ca');
const leaf = issue('leaf', '/CN=TITULAR SINTETICO:00000000000', 'inter', 'leaf');
const stranger = issue('stranger', '/CN=OUTRA RAIZ', null, 'ca');
const PASSWORD = 'senha-sintetica-1';
ok('pkcs12', '-export', '-inkey', 'leaf.key', '-in', 'leaf.pem', '-certfile', 'inter.pem', '-out', 'chain.p12', '-passout', 'pass:' + PASSWORD);
ok('pkcs12', '-export', '-inkey', 'leaf.key', '-in', 'leaf.pem', '-out', 'alone.p12', '-passout', 'pass:' + PASSWORD);

test('the embedded ICP-Brasil roots are the self-signed CAs recorded in PROVENANCE.md', () => {
  const provenance = readFileSync(new URL('../assets/icp-brasil/PROVENANCE.md', import.meta.url), 'utf8');
  assert.equal(ICP_BRASIL_ROOTS.length, 5);
  for (const cert of ICP_BRASIL_ROOTS) {
    assert.ok(cert.ca && cert.checkIssued(cert) && cert.verify(cert.publicKey));
    assert.match(cert.subject, /CN=Autoridade Certificadora Raiz Brasileira v(4|5|6|12|13)$/m);
    assert.ok(provenance.includes(cert.fingerprint256), cert.subject);
  }
});

test('every embedded intermediate is a CA that verifies up to an embedded root', () => {
  assert.ok(ICP_BRASIL_INTERMEDIATES.length >= 150);
  const roots = new Set(ICP_BRASIL_ROOTS.map(cert => cert.fingerprint256)), seen = new Set();
  for (const cert of ICP_BRASIL_INTERMEDIATES) {
    assert.ok(cert.ca && !roots.has(cert.fingerprint256) && !seen.has(cert.fingerprint256), cert.subject); seen.add(cert.fingerprint256);
    let current = cert, depth = 0;
    while (!roots.has(current.fingerprint256) && depth++ < 6) current = [...ICP_BRASIL_INTERMEDIATES, ...ICP_BRASIL_ROOTS].find(p => p !== current && current.checkIssued(p) && current.verify(p.publicKey));
    assert.ok(current && roots.has(current.fingerprint256), cert.subject);
  }
});

test('only a complete, in-date chain to a trusted root allows the mark', () => {
  const roots = [root];
  assert.equal(chainsToICPBrasil(leaf, [intermediate], {roots}), true);
  assert.equal(chainsToICPBrasil(leaf, [], {roots}), false, 'missing intermediate');
  assert.equal(chainsToICPBrasil(leaf, [], {roots, known: [intermediate]}), true, 'intermediate completed from the embedded set');
  assert.equal(chainsToICPBrasil(leaf, [intermediate], {roots: [stranger]}), false, 'other root');
  assert.equal(chainsToICPBrasil(leaf, [intermediate, root]), false, 'a root supplied with the chain is not trusted');
  assert.equal(chainsToICPBrasil(leaf, [intermediate], {roots, now: Date.now() + 60 * 86_400_000}), false, 'expired');
  assert.equal(chainsToICPBrasil(intermediate, [], {roots}), false, 'a CA certificate is not a signer');
  assert.deepEqual(certificatesFromBase64(['%%%', 'AAAA', leaf.raw.toString('base64')]).map(c => c.fingerprint256), [leaf.fingerprint256]);
});

test('the stamp carries the unmodified ICP-Brasil mark only when asked and only where it stays at least 24 pt wide', async () => {
  const doc = await PDFDocument.create(); doc.addPage([420, 595]); const blank = Buffer.from(await doc.save());
  const stamp = (width, icp) => prepareSignature(blank, {appearance: {page: 1, x: .05, y: .05, width: width / 420, height: width * 52 / 200 / 595, name: 'TITULAR SINTETICO', icp}});
  const asset = readFileSync(new URL('../assets/icp-brasil/ICP-Brasil_Vertical_Positiva.png', import.meta.url));
  assert.ok(readFileSync(new URL('../assets/icp-brasil/PROVENANCE.md', import.meta.url), 'utf8').includes(createHash('sha256').update(asset).digest('hex')));
  const mark = /\/Width 2834\s*\/Height 3432|\/Height 3432\s*\/Width 2834|\/Width 2834[\s\S]{0,80}\/Height 3432/;
  assert.match(Buffer.from((await stamp(140, true)).pdf).toString('latin1'), mark);
  assert.doesNotMatch(Buffer.from((await stamp(140, false)).pdf).toString('latin1'), mark);
  await assert.rejects(stamp(120, true), /tamanho maior/);
});

async function local(t, overrides = {}) {
  const server = createLocalServer({available: false, icpRoots: [root], signer: async () => { throw Error('native must not run'); }, ...overrides});
  server.listen(0, '127.0.0.1'); await once(server, 'listening');
  t.after(() => new Promise(resolve => { server.close(resolve); server.closeAllConnections(); }));
  const origin = `http://127.0.0.1:${server.address().port}`, base = {'X-OpenPEP-Request': 'local'};
  const cookie = (await fetch(origin + server.launchPath, {redirect: 'manual'})).headers.get('Set-Cookie').split(';')[0];
  const session = await (await fetch(origin + '/api/local/session', {headers: {...base, Cookie: cookie}})).json();
  const request = (route, body, headers = {}) => fetch(origin + '/api/local/' + route, {method: 'POST',
    headers: {...base, 'X-OpenPEP-Local': session.token, Origin: origin, 'Content-Type': Buffer.isBuffer(body) ? 'application/pdf' : 'application/json', ...headers},
    body: Buffer.isBuffer(body) ? body : JSON.stringify(body)});
  return Object.assign(request, {origin, session});
}
async function marked(request, identity, headers) {
  const doc = await PDFDocument.create(); doc.addPage([420, 595]);
  const prepared = await request('prepare', Buffer.from(await doc.save()), headers);
  const ticket = prepared.headers.get('X-Document-Ticket'), hash = prepared.headers.get('X-Document-SHA256');
  const response = await request('appearance', {ticket, hash, identity, page: 1, x: .05, y: .05, width: 180 / 420, height: 46.8 / 595});
  assert.equal(response.status, 200);
  return Buffer.from(await response.arrayBuffer()).toString('latin1');
}

test('an A1 whose file carries the chain gets the mark; one without the intermediate does not', async t => {
  const request = await local(t);
  const opened = await (await request('a1', {pfx: readFileSync(join(dir, 'chain.p12')).toString('base64'), password: PASSWORD})).json();
  assert.equal(opened.certificate.icp, true);
  assert.match(await marked(request, opened.certificate.id, {'X-OpenPEP-Signer': 'a1'}), /\/Width 2834/);
  const alone = await (await request('a1', {pfx: readFileSync(join(dir, 'alone.p12')).toString('base64'), password: PASSWORD})).json();
  assert.equal(alone.certificate.icp, false);
  assert.doesNotMatch(await marked(request, alone.certificate.id, {'X-OpenPEP-Signer': 'a1'}), /\/Width 2834/);
});

test('the VIDaaS list is checked here: the chain is used, never echoed, and must start with the listed certificate', async t => {
  const id = createHash('sha256').update(leaf.raw).digest('hex');
  const chain = [leaf.raw.toString('base64'), intermediate.raw.toString('base64')];
  const listed = [{id, name: 'TITULAR SINTETICO:00000000000', chain}, {id: 'f'.repeat(64), name: 'OUTRO', chain}];
  const request = await local(t, {signer: async command => { assert.equal(command, 'list'); return listed; }});
  const {certificates} = await (await request('certificates', {})).json();
  assert.deepEqual(certificates, [{id, name: 'TITULAR SINTETICO:00000000000', icp: true}, {id: 'f'.repeat(64), name: 'OUTRO', icp: false}]);
  assert.match(await marked(request, id), /\/Width 2834/);
});

test('a token that exposes only the signer certificate is completed from the embedded intermediates', async t => {
  const id = createHash('sha256').update(leaf.raw).digest('hex');
  const signer = async () => [{id, name: 'TITULAR SINTETICO:00000000000', chain: [leaf.raw.toString('base64')]}];
  const bare = await local(t, {signer, icpIntermediates: []});
  assert.equal((await (await bare('certificates', {})).json()).certificates[0].icp, false);
  const completed = await local(t, {signer, icpIntermediates: [intermediate]});
  assert.equal((await (await completed('certificates', {})).json()).certificates[0].icp, true);
});

test('the keychain is read only by the local page\'s own request, only ICP-Brasil identities come back, and only those sign from it', async t => {
  const id = createHash('sha256').update(leaf.raw).digest('hex'), other = createHash('sha256').update(stranger.raw).digest('hex');
  const calls = [], signs = [];
  const signer = async (command, input) => {
    calls.push(command);
    if (command === 'list') return [];
    if (command === 'list-keychain') return [{id, name: 'TITULAR SINTETICO:00000000000', chain: [leaf.raw.toString('base64'), intermediate.raw.toString('base64')]},
      {id: other, name: 'OUTRO CERTIFICADO', chain: [stranger.raw.toString('base64')]}];
    signs.push(input);
    // Protocol-only fake: no cryptographic validity is asserted here.
    const signed = Buffer.from(input.pdf, 'base64'); signed[input.range[1] + 1] = 49;
    return {pdf: signed.toString('base64')};
  };
  const web = 'https://rx.example.br', request = await local(t, {available: true, signer, webOrigins: web});
  assert.equal(request.session.keychain, true);
  assert.deepEqual((await (await request('certificates', {})).json()).certificates, []);
  assert.deepEqual(calls, ['list'], 'the VIDaaS list never reads the keychain');

  const paired = await (await request('pair', {origin: web, challenge: 'c'.repeat(64)})).json();
  const foreign = (route, body) => fetch(request.origin + '/api/local/' + route, {method: 'POST', headers: {Origin: web, 'Sec-Fetch-Site': 'cross-site',
    'X-OpenPEP-Request': 'local', 'X-OpenPEP-Local': paired.token, 'Content-Type': Buffer.isBuffer(body) ? 'application/pdf' : 'application/json'},
    body: Buffer.isBuffer(body) ? body : JSON.stringify(body)});
  assert.equal((await foreign('keychain', {})).status, 403);
  const session = await (await fetch(request.origin + '/api/local/session', {headers: {Origin: web, 'X-OpenPEP-Request': 'local', 'X-OpenPEP-Local': paired.token}})).json();
  assert.equal(session.keychain, false);
  assert.deepEqual(calls, ['list']);

  const sign = async (identity, via = request) => {
    const doc = await PDFDocument.create(); doc.addPage([420, 595]);
    const prepared = await via('prepare', Buffer.from(await doc.save()));
    return via('sign', {ticket: prepared.headers.get('X-Document-Ticket'), hash: prepared.headers.get('X-Document-SHA256'), identity, confirm: true});
  };
  // Before the button, the same identity goes to the VIDaaS set, never to the keychain.
  assert.equal((await sign(id)).status, 200);
  assert.equal(signs.at(-1).source, undefined);

  const {certificates} = await (await request('keychain', {})).json();
  assert.deepEqual(certificates, [{id, name: 'TITULAR SINTETICO:00000000000', icp: true}]);
  assert.match(await marked(request, id), /\/Width 2834/);
  assert.equal((await sign(id)).status, 200);
  assert.equal(signs.at(-1).source, 'keychain');
  // An identity filtered out as not ICP-Brasil is never signed from the keychain.
  assert.equal((await sign(other)).status, 200);
  assert.equal(signs.at(-1).source, undefined);
  // Even after the local page listed it, a paired web origin reaches only the VIDaaS set.
  const doc = await PDFDocument.create(); doc.addPage([420, 595]);
  const prepared = await foreign('prepare', Buffer.from(await doc.save()));
  const appearance = await foreign('appearance', {ticket: prepared.headers.get('X-Document-Ticket'), hash: prepared.headers.get('X-Document-SHA256'), identity: id, page: 1, x: .05, y: .05, width: 180 / 420, height: 46.8 / 595});
  assert.notEqual(appearance.status, 200);
  assert.equal((await sign(id, foreign)).status, 200);
  assert.equal(signs.at(-1).source, undefined);
});
