// SPDX-License-Identifier: AGPL-3.0-or-later
// Builds mac-rx/build/OpenPEP-Rx.app: the complete OpenPEP-Rx (local/server.mjs and its pages) in a window,
// with the official Node.js embedded. Downloads the pinned Node.js archive once, checks its SHA-256,
// copies only the files the service loads, signs ad hoc and runs tests/mac-rx-app.test.js.
import {cp, mkdir, mkdtemp, readdir, rm, writeFile} from 'node:fs/promises';
import {existsSync, readFileSync} from 'node:fs';
import {createHash} from 'node:crypto';
import {execFileSync} from 'node:child_process';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {build} from 'esbuild';
if (process.platform !== 'darwin') throw Error('O aplicativo para Mac requer macOS e Xcode Command Line Tools.');

// Official build from nodejs.org; the hash is the one published in its SHASUMS256.txt.
const NODE = {version: '24.24.0', archive: 'node-v24.24.0-darwin-arm64.tar.gz', sha256: 'a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14'};

const root = fileURLToPath(new URL('../', import.meta.url));
const app = join(root, 'mac-rx/build/OpenPEP-Rx.app'), contents = join(app, 'Contents'), resources = join(contents, 'Resources'), rx = join(resources, 'rx');
// Pages and signer from the current sources, without the developer's .env (the public address stays the default).
const clean = {PATH: '/usr/bin:/bin:/usr/sbin:/sbin', HOME: process.env.HOME};
execFileSync(process.execPath, [join(root, 'build.mjs')], {stdio: 'inherit', cwd: root, env: clean});
execFileSync(process.execPath, [join(root, 'scripts/build-signer.mjs')], {stdio: 'inherit', cwd: root});

const cache = join(root, 'mac-rx/build/cache'), archive = join(cache, NODE.archive);
await mkdir(cache, {recursive: true});
if (!existsSync(archive)) {
  const response = await fetch(`https://nodejs.org/dist/v${NODE.version}/${NODE.archive}`);
  if (!response.ok) throw Error(`Não foi possível baixar o Node.js ${NODE.version} (HTTP ${response.status}).`);
  await writeFile(archive + '.part', Buffer.from(await response.arrayBuffer()));
  execFileSync('mv', [archive + '.part', archive]);
}
if (createHash('sha256').update(readFileSync(archive)).digest('hex') !== NODE.sha256) {
  await rm(archive, {force: true});
  throw Error('O arquivo do Node.js não confere com o SHA-256 fixado. Ele foi apagado; nada foi instalado.');
}

await rm(app, {recursive: true, force: true});
for (const dir of ['MacOS', 'Helpers']) await mkdir(join(contents, dir), {recursive: true});
await mkdir(join(resources, 'LICENSES/third-party'), {recursive: true});
const unpack = await mkdtemp(join(tmpdir(), 'openpep-rx-node-'));
try {
  const top = NODE.archive.replace(/\.tar\.gz$/, '');
  execFileSync('tar', ['-xzf', archive, '-C', unpack, `${top}/bin/node`, `${top}/LICENSE`]);
  // Kept as published: Node's own Developer ID signature stays on the binary.
  await cp(join(unpack, top, 'bin/node'), join(contents, 'Helpers/node'));
  await cp(join(unpack, top, 'LICENSE'), join(resources, 'LICENSES/third-party/node-LICENSE.txt'));
} finally { await rm(unpack, {recursive: true, force: true}); }

// Every module the service imports, found by esbuild; the service still runs from the original files,
// because it reads its data, pages and signer relative to each module.
const graph = await build({entryPoints: [join(root, 'local/server.mjs')], bundle: true, platform: 'node', format: 'esm', write: false, metafile: true, logLevel: 'warning', outfile: 'unused.mjs'});
const packages = new Set();
for (const input of Object.keys(graph.metafile.inputs)) {
  const match = input.match(/^(.*node_modules\/(?:@[^/]+\/)?[^/]+)\//);
  if (match) packages.add(match[1]);
  else await cp(join(root, input), join(rx, input));
}
for (const dir of packages) await cp(join(root, dir), join(rx, dir), {recursive: true});
for (const file of ['package.json', 'local/schema.sql', 'local/bin/vidaas-signer', 'data', 'integracao/sncr-portal-keys.json', '.vercel/output/static',
  'assets/openpep-mark.png', 'assets/fonts/pdf', 'assets/icp-brasil/ICP-Brasil_Vertical_Positiva.png', 'assets/icp-brasil/ac-raiz', 'assets/icp-brasil/ac-intermediarias.crt'])
  await cp(join(root, file), join(rx, file), {recursive: true});

const swiftCache = await mkdtemp(join(tmpdir(), 'openpep-rx-swift-'));
try {
  const swift = (await readdir(join(root, 'mac-rx'))).filter(f => f.endsWith('.swift')).sort().map(f => join(root, 'mac-rx', f));
  execFileSync('xcrun', ['swiftc', '-swift-version', '6', '-O', '-parse-as-library', '-target', 'arm64-apple-macos15.2', '-module-cache-path', swiftCache,
    ...swift, '-o', join(contents, 'MacOS/OpenPEPRx')], {stdio: 'inherit'});
} finally { await rm(swiftCache, {recursive: true, force: true}); }
await cp(join(root, 'mac-rx/Info.plist'), join(contents, 'Info.plist'));

// Licenses and attributions travel with the app.
for (const [from, to] of [['LICENSE', 'LICENSE'], ['NOTICE', 'NOTICE'], ['LICENSES', 'LICENSES'], ['LICENSING.md', 'LICENSING.md'], ['data/PROVENANCE.md', 'LICENSES/data-PROVENANCE.md'],
  ['assets/fonts/OFL.txt', 'LICENSES/Inter-OFL.txt'], ['assets/icp-brasil/PROVENANCE.md', 'LICENSES/ICP-Brasil-PROVENANCE.md']])
  await cp(join(root, from), join(resources, to), {recursive: true});
const lines = [`Node.js ${NODE.version} (darwin-arm64, nodejs.org, SHA-256 ${NODE.sha256}): MIT; texto e avisos de terceiros em third-party/node-LICENSE.txt.`, '',
  'Pacotes npm em Resources/rx/node_modules (lista gerada pelo build a partir dos módulos que o serviço importa):', ''];
for (const dir of [...packages].sort()) {
  const name = dir.replace(/^.*node_modules\//, ''), meta = JSON.parse(readFileSync(join(root, dir, 'package.json'), 'utf8'));
  const files = (await readdir(join(root, dir))).filter(file => /^(licen[cs]e|copying)/i.test(file));
  // fontkit ships no license file and embeds third-party code; the OpenPEP repository keeps both texts.
  if (name === '@pdf-lib/fontkit' && existsSync(join(root, '../../tools/cockpit-pdf/licenses/fontkit-embedded.txt'))) {
    for (const file of ['fontkit.txt', 'fontkit-embedded.txt']) await cp(join(root, '../../tools/cockpit-pdf/licenses', file), join(resources, 'LICENSES/third-party', file));
    lines.push(`- ${name} ${meta.version}: ${meta.license}; texto em third-party/fontkit.txt e código de terceiros incorporado em third-party/fontkit-embedded.txt.`);
    continue;
  }
  if (name === '@pdf-lib/fontkit') console.warn('Aviso: os textos de licença do fontkit ficam em tools/cockpit-pdf/licenses do repositório OpenPEP, ausente nesta cópia; o app sai sem eles.');
  lines.push(`- ${name} ${meta.version}: ${meta.license ?? 'licença não declarada'}; ` + (files.length
    ? `texto em rx/${dir}/${files[0]}.` : 'o pacote não traz arquivo de licença; vale a licença declarada no seu package.json.'));
}
await writeFile(join(resources, 'LICENSES/THIRD-PARTY.txt'), lines.join('\n') + '\n');

execFileSync('codesign', ['--force', '--sign', '-', join(rx, 'local/bin/vidaas-signer')], {stdio: 'inherit'});
execFileSync('codesign', ['--force', '--sign', '-', app], {stdio: 'inherit'});
execFileSync(process.execPath, ['--test', join(root, 'tests/mac-rx-app.test.js')], {stdio: 'inherit', cwd: root});
console.log(`Aplicativo pronto: ${app}`);
