// SPDX-License-Identifier: AGPL-3.0-or-later
// The OpenPEP-Rx app for Mac (mac-rx/) must start the embedded service the way the app does, with a clean
// environment, and stop it with the app. Runs after `npm run build:mac-rx`; skipped elsewhere.
// Uses only empty temporary data directories; no certificate, keychain or remote service.
import test from 'node:test';
import assert from 'node:assert/strict';
import {spawn, spawnSync} from 'node:child_process';
import {existsSync, mkdtempSync, readFileSync, readdirSync, rmSync} from 'node:fs';
import {DatabaseSync} from 'node:sqlite';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

const app = fileURLToPath(new URL('../mac-rx/build/OpenPEP-Rx.app', import.meta.url));
const binary = join(app, 'Contents/MacOS/OpenPEPRx'), node = join(app, 'Contents/Helpers/node'), resources = join(app, 'Contents/Resources');
const skip = process.platform !== 'darwin' || !existsSync(binary) ? 'Requer macOS e o aplicativo compilado com npm run build:mac-rx.' : false;
const dir = mkdtempSync(join(tmpdir(), 'openpep-mac-rx-'));
test.after(() => rmSync(dir, {recursive: true, force: true}));

test('the app starts the service, opens the launch address once and stops it', {skip}, () => {
  const data = join(dir, 'self-check');
  // Settings in the developer's shell must not reach the service started by the app.
  const env = {...process.env, OPENPEP_RX_WEB_ORIGINS: 'https://exemplo.invalid', OPENPEP_RX_SNCR_ENABLED: 'true', OPENPEP_RX_SNCR_ENV: 'hmg', OPENPEP_RX_DOCUMENTS_URL: 'https://exemplo.invalid'};
  const run = spawnSync(binary, ['--self-check', data], {encoding: 'utf8', timeout: 60_000, env});
  assert.equal(run.status, 0, run.stderr);
  const report = JSON.parse(run.stdout.trim().split('\n').at(-1));
  assert.deepEqual(report, {status: 200, page: '/', title: true, reused: 403, stopped: true,
    environment: ['HOME', 'LANG', 'OPENPEP_RX_DATA_DIR', 'OPENPEP_RX_EXIT_WITH_PARENT', 'PATH', 'PORT']});
  assert.ok(!existsSync(join(data, 'openpep-rx.runtime.lock')), 'a trava da pasta foi liberada');
  const db = new DatabaseSync(join(data, 'openpep-rx.sqlite'), {readOnly: true});
  try { assert.equal(db.prepare("SELECT count(*) AS n FROM rx_settings WHERE name='sncr'").get().n, 0, 'o SNCR do ambiente não foi gravado'); }
  finally { db.close(); }
});

test('the embedded service stops when the app goes away', {skip}, async () => {
  const data = join(dir, 'orphan');
  const child = spawn(node, [join(resources, 'rx/local/server.mjs')], {cwd: dir, stdio: ['pipe', 'pipe', 'pipe'],
    env: {PATH: '/usr/bin:/bin', HOME: dir, OPENPEP_RX_DATA_DIR: data, PORT: '0', OPENPEP_RX_EXIT_WITH_PARENT: '1'}});
  let output = '';
  await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(Error('o serviço não exibiu o endereço de abertura')), 30_000);
    child.stdout.on('data', chunk => { output += chunk; if (/\/abrir\?chave=[a-f0-9]{64}/.test(output)) { clearTimeout(timer); resolve(); } });
    child.on('exit', () => reject(Error('o serviço parou antes de abrir')));
  });
  assert.ok(existsSync(join(data, 'openpep-rx.runtime.lock')));
  const exited = new Promise(resolve => child.on('exit', code => resolve(code)));
  child.stdin.end();
  const code = await Promise.race([exited, new Promise(resolve => setTimeout(() => resolve('timeout'), 5_000))]);
  if (code === 'timeout') child.kill('SIGKILL');
  assert.equal(code, 0);
  assert.ok(!existsSync(join(data, 'openpep-rx.runtime.lock')));
});

test('the bundle carries the pinned Node.js, the signer and no local data or keys', {skip}, () => {
  const pinned = readFileSync(join(resources, 'LICENSES/THIRD-PARTY.txt'), 'utf8').match(/^Node\.js (\d+\.\d+\.\d+) /)[1];
  assert.equal(spawnSync(node, ['--version'], {encoding: 'utf8'}).stdout.trim(), 'v' + pinned);
  assert.ok(existsSync(join(resources, 'rx/local/bin/vidaas-signer')));
  const files = readdirSync(app, {recursive: true}).map(String);
  assert.deepEqual(files.filter(f => /(^|\/)\.env|\.local-data|\.sqlite|\.pfx$|\.p12$|\.pem$|\.key$/i.test(f)), []);
  const verify = spawnSync('codesign', ['--verify', '--strict', app], {encoding: 'utf8'});
  assert.equal(verify.status, 0, verify.stderr);
});
