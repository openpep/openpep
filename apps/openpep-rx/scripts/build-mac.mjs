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
import {bundlePrepare, packageLicenses} from './bundle-prepare.mjs';
if (process.platform !== 'darwin') throw Error('O aplicativo para Mac requer macOS e Xcode Command Line Tools.');
const root = fileURLToPath(new URL('../', import.meta.url));
const app = join(root, 'mac/build/OpenPEP Assinador.app'), contents = join(app, 'Contents'), resources = join(contents, 'Resources');
await rm(app, {recursive: true, force: true});
await mkdir(join(contents, 'MacOS'), {recursive: true});
await mkdir(resources, {recursive: true});

const {code, packages} = await bundlePrepare();
writeFileSync(join(resources, 'prepare.js'), code);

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
const lines = ['Pacotes npm incluídos em Resources/prepare.js (lista gerada pelo build a partir do esbuild).', ''];
for (const {name, version, license, dir, files} of packageLicenses(packages)) {
  for (const file of files) await cp(join(dir, file), join(resources, 'LICENSES/third-party', `${name.replace('/', '__')}-${file}`));
  lines.push(`- ${name} ${version}: ${license}; ` + (files.length
    ? `texto em third-party/${name.replace('/', '__')}-${files[0]}.` : 'o pacote não traz arquivo de licença; vale a licença declarada no seu package.json.'));
}
lines.push('', 'Avisos de licença embutidos no código dessas bibliotecas estão ao fim de prepare.js.', '');
writeFileSync(join(resources, 'LICENSES/THIRD-PARTY.txt'), lines.join('\n'));

execFileSync('codesign', ['--force', '--sign', '-', app], {stdio: 'inherit'});
execFileSync(process.execPath, ['--test', join(root, 'tests/mac-app.test.js')], {stdio: 'inherit', cwd: root});
console.log(`Aplicativo pronto: ${app}`);
