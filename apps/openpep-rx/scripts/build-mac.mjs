// SPDX-License-Identifier: AGPL-3.0-or-later
// Builds mac/build/OpenPEP Assinador.app: bundles local/prepare-pdf.mjs for WebKit, compiles the Swift
// sources for arm64 and x86_64, copies assets and license texts, signs and compares the app with the
// Node helper (tests/mac-app.test.js). Uses only synthetic files; never reads a real certificate.
// Signs ad hoc by default. `--notarize <notarytool profile>` signs with the Keychain's only
// "Developer ID Application" identity (or OPENPEP_MAC_SIGN_IDENTITY) and hardened runtime, notarizes,
// staples, verifies with stapler, codesign and spctl, then puts the stapled app in a DMG that is signed,
// notarized, stapled and checked the same way, and writes the DMG's SHA-256 and the release notes, ready
// for `gh release create` (printed, never run here: publishing is a person's call).
import {cp, mkdir, mkdtemp, readdir, rm} from 'node:fs/promises';
import {createHash} from 'node:crypto';
import {readFileSync, rmSync, symlinkSync, writeFileSync} from 'node:fs';
import {execFileSync, spawnSync} from 'node:child_process';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {build} from 'esbuild';
if (process.platform !== 'darwin') throw Error('O aplicativo para Mac requer macOS e Xcode Command Line Tools.');
const flag = process.argv.indexOf('--notarize'), profile = flag < 0 ? null : process.argv[flag + 1];
if (flag >= 0 && !profile) throw Error('Informe o perfil do notarytool: npm run build:mac -- --notarize <perfil>.');
const identity = profile ? process.env.OPENPEP_MAC_SIGN_IDENTITY || developerID() : '-';
function developerID() {
  const found = [...new Set([...execFileSync('security', ['find-identity', '-v', '-p', 'codesigning'], {encoding: 'utf8'})
    .matchAll(/"(Developer ID Application: [^"]+)"/g)].map(m => m[1]))];
  if (found.length !== 1) throw Error(`Esperava um certificado Developer ID Application no Keychain e encontrei ${found.length}; defina OPENPEP_MAC_SIGN_IDENTITY.`);
  return found[0];
}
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
  // Universal binary: one compilation per architecture, joined with lipo.
  const slices = [];
  for (const arch of ['arm64', 'x86_64']) {
    const out = join(cache, `OpenPEPAssinador-${arch}`);
    execFileSync('xcrun', ['swiftc', '-swift-version', '6', '-O', '-parse-as-library', '-target', `${arch}-apple-macos15.2`, '-module-cache-path', cache,
      ...swift, '-o', out], {stdio: 'inherit'});
    slices.push(out);
  }
  execFileSync('xcrun', ['lipo', '-create', ...slices, '-output', join(contents, 'MacOS/OpenPEPAssinador')], {stdio: 'inherit'});
  // The icon is drawn from the OpenPEP mark at build time (scripts/mac-icon.swift), so no binary icon is kept in git.
  const iconTool = join(cache, 'mac-icon'), iconset = join(cache, 'AppIcon.iconset');
  execFileSync('xcrun', ['swiftc', '-O', '-module-cache-path', cache, join(root, 'scripts/mac-icon.swift'), '-o', iconTool], {stdio: 'inherit'});
  execFileSync(iconTool, [join(root, '../../assets/brand/openpep-logo.png'), iconset], {stdio: 'inherit'});
  execFileSync('iconutil', ['-c', 'icns', iconset, '-o', join(resources, 'AppIcon.icns')], {stdio: 'inherit'});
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

// Hardened runtime with no entitlements: WebKit's JIT runs in its own Apple-signed process.
execFileSync('codesign', ['--force', '--sign', identity, ...(profile ? ['--options', 'runtime', '--timestamp'] : []), app], {stdio: 'inherit'});
execFileSync(process.execPath, ['--test', join(root, 'tests/mac-app.test.js')], {stdio: 'inherit', cwd: root});
if (!profile) { console.log(`Aplicativo pronto (assinatura ad hoc, não notarizado): ${app}`); process.exit(0); }

const version = readFileSync(join(root, 'mac/Info.plist'), 'utf8').match(/CFBundleShortVersionString<\/key>\s*<string>([^<]+)/)[1];
const name = `OpenPEP-Assinador-${version}.dmg`, tag = `assinador-mac-v${version}`, dmg = join(root, 'mac/build', name);
// notarytool can exit 0 on a rejected submission, so the decision comes from the JSON status.
function notarize(file, staple = file) {
  const submit = spawnSync('xcrun', ['notarytool', 'submit', file, '--keychain-profile', profile, '--wait', '--output-format', 'json'], {encoding: 'utf8'});
  let result = {};
  try { result = JSON.parse(submit.stdout); } catch {}
  if (result.status !== 'Accepted') {
    if (result.id) execFileSync('xcrun', ['notarytool', 'log', result.id, '--keychain-profile', profile], {stdio: 'inherit'});
    throw Error(`Notarização não aceita (${result.status ?? 'sem resposta'}): ${submit.stderr || submit.stdout}`.trim());
  }
  execFileSync('xcrun', ['stapler', 'staple', staple], {stdio: 'inherit'});
  execFileSync('xcrun', ['stapler', 'validate', staple], {stdio: 'inherit'});
  return result.id;
}
function gatekeeper(type, file) {
  const check = spawnSync('spctl', ['--assess', '-vv', '--type', type, ...(type === 'open' ? ['--context', 'context:primary-signature'] : []), file], {encoding: 'utf8'});
  if (check.status !== 0 || !/source=Notarized Developer ID/.test(check.stderr)) throw Error(`O Gatekeeper não aceitou ${file}: ${check.stderr}`);
}
// The app is notarized and stapled first, so it still opens offline once copied out of the DMG.
const upload = join(root, 'mac/build/notarize-upload.zip');
rmSync(upload, {force: true});
execFileSync('ditto', ['-c', '-k', '--sequesterRsrc', '--keepParent', app, upload], {stdio: 'inherit'});
try { notarize(upload, app); } finally { rmSync(upload, {force: true}); }
execFileSync('codesign', ['--verify', '--strict', '--deep', '-vv', app], {stdio: 'inherit'});
gatekeeper('exec', app);
// The DMG opens as a window with the app and a link to Applications, to drag one onto the other.
const stage = await mkdtemp(join(tmpdir(), 'openpep-mac-dmg-')), mount = await mkdtemp(join(tmpdir(), 'openpep-mac-mount-'));
try {
  execFileSync('ditto', [app, join(stage, 'OpenPEP Assinador.app')], {stdio: 'inherit'});
  symlinkSync('/Applications', join(stage, 'Aplicativos'));
  rmSync(dmg, {force: true});
  execFileSync('hdiutil', ['create', '-volname', 'OpenPEP Assinador', '-srcfolder', stage, '-format', 'UDZO', '-fs', 'HFS+', dmg], {stdio: 'inherit'});
} finally { await rm(stage, {recursive: true, force: true}); }
execFileSync('codesign', ['--force', '--sign', identity, '--timestamp', dmg], {stdio: 'inherit'});
const submission = notarize(dmg);
execFileSync('codesign', ['--verify', '--strict', '-vv', dmg], {stdio: 'inherit'});
gatekeeper('open', dmg);
// What the person gets after mounting: the same stapled app, accepted by the Gatekeeper.
execFileSync('hdiutil', ['attach', dmg, '-readonly', '-nobrowse', '-noautoopen', '-mountpoint', mount], {stdio: 'inherit'});
try {
  execFileSync('xcrun', ['stapler', 'validate', join(mount, 'OpenPEP Assinador.app')], {stdio: 'inherit'});
  gatekeeper('exec', join(mount, 'OpenPEP Assinador.app'));
} finally { execFileSync('hdiutil', ['detach', mount, '-quiet']); await rm(mount, {recursive: true, force: true}); }
const sha256 = createHash('sha256').update(readFileSync(dmg)).digest('hex');
writeFileSync(`${dmg}.sha256`, `${sha256}  ${name}\n`);
const notes = join(root, 'mac/build/release-notes.md');
writeFileSync(notes, `Assinador de PDF com certificado ICP-Brasil para macOS ${readFileSync(join(root, 'mac/Info.plist'), 'utf8')
  .match(/LSMinimumSystemVersion<\/key>\s*<string>([^<]+)/)[1]} ou posterior: o A1 importado no Acesso às Chaves ou o VIDaaS, pelo VIDaaS Connect.
Solte o PDF na janela, clique em Assinar, clique onde a assinatura deve ficar e confirme. O PDF não sai do Mac; com o VIDaaS, só o resumo a assinar passa pelo VIDaaS Connect.

**Instalar:** baixe \`${name}\`, abra o arquivo e arraste **OpenPEP Assinador** para Aplicativos. O app é assinado com Developer ID e notarizado pela Apple; na primeira abertura, o macOS só confirma que ele veio da internet.

**Conferir o download:** \`shasum -a 256 ${name}\` deve mostrar \`${sha256}\`.

Binário universal; testado em Apple Silicon, ainda não em Mac com Intel. Não atualiza sozinho: versões novas saem nesta página.

Código-fonte, licença (AGPL-3.0-or-later) e avisos de terceiros: [\`apps/openpep-rx\`](https://github.com/openpep/openpep/tree/${tag}/apps/openpep-rx); os textos também vão dentro do app, em Contents/Resources/LICENSES.
`);
// The tag goes on the commit the app was built from, which must be clean and pushed, so the source link matches the binary.
const commit = execFileSync('git', ['rev-parse', 'HEAD'], {cwd: root, encoding: 'utf8'}).trim();
const dirty = execFileSync('git', ['status', '--porcelain', '--', '.', '../../assets/brand'], {cwd: root, encoding: 'utf8'}).trim();
const pushed = spawnSync('git', ['branch', '-r', '--contains', commit], {cwd: root, encoding: 'utf8'}).stdout.trim();
console.log(`DMG notarizado (envio ${submission}): ${dmg}\nSHA-256: ${sha256}\nPara publicar, depois de conferir:\n  gh release create ${tag} --target ${commit} '${dmg}' '${dmg}.sha256' --title 'OpenPEP Assinador ${version} para Mac' --notes-file '${notes}'`);
const links = ['README.md', '../../website/rx/index.html'].filter(file => !readFileSync(join(root, file), 'utf8').includes(`/releases/download/${tag}/${name}`) && !readFileSync(join(root, file), 'utf8').includes(`/releases/tag/${tag}`));
if (links.length) console.log(`Atenção: ${links.join(' e ')} ainda não apontam para ${tag}.`);
if (dirty) console.log(`Atenção: há mudanças não commitadas em apps/openpep-rx; o release não corresponderia a ${commit.slice(0, 7)}.`);
if (!pushed) console.log(`Atenção: ${commit.slice(0, 7)} ainda não está no GitHub; faça push antes de publicar.`);
