// SPDX-License-Identifier: AGPL-3.0-or-later
// Builds mac/build/OpenPEP Assinador.app: bundles local/prepare-pdf.mjs for WebKit, compiles the Swift
// sources, copies assets and license texts, signs ad hoc and compares the app with the Node helper
// (tests/mac-app.test.js). Uses only synthetic files; never reads a real certificate.
import {cp, mkdir, mkdtemp, readdir, rm} from 'node:fs/promises';
import {readFileSync, writeFileSync} from 'node:fs';
import {execFileSync} from 'node:child_process';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {build} from 'esbuild';
if (process.platform !== 'darwin') throw Error('O aplicativo para Mac requer macOS e Xcode Command Line Tools.');
const root = fileURLToPath(new URL('../', import.meta.url));
const app = join(root, 'mac/build/OpenPEP Assinador.app'), contents = join(app, 'Contents'), resources = join(contents, 'Resources');
await rm(app, {recursive: true, force: true});
await mkdir(join(contents, 'MacOS'), {recursive: true});
await mkdir(resources, {recursive: true});

// WebKit has no node:fs: the app hands the four assets over as bytes, keyed by their path in the module.
const shims = {name: 'native-shims', setup(b) {
  b.onResolve({filter: /^node:fs\/promises$/}, () => ({path: 'fs', namespace: 'shim'}));
  b.onLoad({filter: /.*/, namespace: 'shim'}, () => ({loader: 'js', contents:
    "export const readFile = async url => { const key = String(url).replace(/^.*\\/openpep-rx\\//, ''); const bytes = globalThis.openpepAssets?.[key]; if (!bytes) throw Error('Recurso ausente: ' + key); return bytes; };"}));
}};
// Fallbacks for a bare JavaScriptCore; WebKit provides both.
const prelude = `if (typeof URL === 'undefined') globalThis.URL = class URL {
  constructor(path, base = '') { const parts = []; for (const part of (path.startsWith('file:') ? path : base.replace(/[^/]*$/, '') + path).replace(/^file:\\/\\//, '').split('/')) part === '..' ? parts.pop() : part !== '.' && parts.push(part); this.href = 'file://' + parts.join('/'); }
  toString() { return this.href; } };
if (typeof setTimeout === 'undefined') globalThis.setTimeout = (f, ms, ...a) => { Promise.resolve().then(() => f(...a)); return 0; };`;
const bundle = await build({metafile: true, entryPoints: [join(root, 'mac/prepare-entry.mjs')], bundle: true, format: 'iife', platform: 'neutral', mainFields: ['module', 'main'],
  outfile: join(resources, 'prepare.js'), plugins: [shims], banner: {js: prelude}, legalComments: 'eof', logLevel: 'warning',
  define: {'import.meta.url': '"file:///openpep-rx/local/module.mjs"'}});

const swift = [join(root, 'local/LocalPDFSigner.swift'), ...(await readdir(join(root, 'mac'))).filter(f => f.endsWith('.swift')).sort().map(f => join(root, 'mac', f))];
const cache = await mkdtemp(join(tmpdir(), 'openpep-mac-swift-'));
try {
  execFileSync('xcrun', ['swiftc', '-swift-version', '6', '-O', '-parse-as-library', '-target', 'arm64-apple-macos15.2', '-module-cache-path', cache,
    ...swift, '-o', join(contents, 'MacOS/OpenPEPAssinador')], {stdio: 'inherit'});
} finally { await rm(cache, {recursive: true, force: true}); }

await cp(join(root, 'mac/Info.plist'), join(contents, 'Info.plist'));
for (const file of ['assets/fonts/pdf/inter-400-latin.ttf', 'assets/fonts/pdf/inter-500-latin.ttf', 'assets/openpep-mark.png',
  'assets/icp-brasil/ICP-Brasil_Vertical_Positiva.png', 'assets/icp-brasil/ac-intermediarias.crt', 'assets/icp-brasil/ac-raiz'])
  await cp(join(root, file), join(resources, file), {recursive: true});
// Licenses and attributions travel with the app.
for (const [from, to] of [['LICENSE', 'LICENSE'], ['NOTICE', 'NOTICE'], ['LICENSES', 'LICENSES'], ['assets/fonts/OFL.txt', 'LICENSES/Inter-OFL.txt'],
  ['assets/icp-brasil/PROVENANCE.md', 'LICENSES/ICP-Brasil-PROVENANCE.md']])
  await cp(join(root, from), join(resources, to), {recursive: true});
// Every npm package that esbuild put into prepare.js, with its version, declared license and license file.
const packages = [...new Set(Object.keys(bundle.metafile.inputs).flatMap(input => {
  const match = input.match(/node_modules\/((?:@[^/]+\/)?[^/]+)\//g);
  return match ? [match.pop().replace(/^node_modules\/|\/$/g, '')] : [];
}))].sort();
const lines = ['Pacotes npm incluídos em Resources/prepare.js (lista gerada pelo build a partir do esbuild).', ''];
for (const name of packages) {
  const dir = join(root, 'node_modules', name), meta = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8'));
  const files = (await readdir(dir)).filter(file => /^(licen[cs]e|copying)/i.test(file));
  for (const file of files) await cp(join(dir, file), join(resources, 'LICENSES/third-party', `${name.replace('/', '__')}-${file}`));
  lines.push(`- ${name} ${meta.version}: ${meta.license ?? 'licença não declarada'}; ` + (files.length
    ? `texto em third-party/${name.replace('/', '__')}-${files[0]}.` : 'o pacote não traz arquivo de licença; vale a licença declarada no seu package.json.'));
}
lines.push('', 'Avisos de licença embutidos no código dessas bibliotecas estão ao fim de prepare.js.', '');
writeFileSync(join(resources, 'LICENSES/THIRD-PARTY.txt'), lines.join('\n'));

execFileSync('codesign', ['--force', '--sign', '-', app], {stdio: 'inherit'});
execFileSync(process.execPath, ['--test', join(root, 'tests/mac-app.test.js')], {stdio: 'inherit', cwd: root});
console.log(`Aplicativo pronto: ${app}`);
