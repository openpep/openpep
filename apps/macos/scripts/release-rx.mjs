// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
// Builds the OpenPEP Rx for distribution: universal app, icon, licenses, Developer ID signature with hardened runtime,
// self-check of the signed app, notarization, DMG, SHA-256 and release notes. Publishing is a person's call.
//   node apps/macos/scripts/release-rx.mjs --perfil <arquivo.provisionprofile> --notarize <perfil do notarytool>
// The number vault uses the data protection keychain, so macOS only opens an app that embeds a Developer ID provisioning
// profile for br.com.openpep.rx (developer.apple.com › Profiles). Run it with the Mac unlocked: the self-check needs the keychain.
// Without arguments it stops at an ad hoc signed app, to look at the package; that app cannot open the number vault.
import {execFileSync, spawnSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {makeDMG} from '../../openpep-rx/scripts/mac-dmg.mjs';
import {developerID, gatekeeper, notarize} from '../../openpep-rx/scripts/mac-notary.mjs';

const option = name => { const at = process.argv.indexOf(name); return at < 0 ? null : process.argv[at + 1] || (() => { throw Error(`Falta o valor de ${name}.`); })(); };
const provisioning = option('--perfil'), notary = option('--notarize');
if (Boolean(provisioning) !== Boolean(notary)) throw Error('Use --perfil e --notarize juntos.');
const root = fileURLToPath(new URL('../../../', import.meta.url)), mac = join(root, 'apps/macos'), rx = join(root, 'apps/openpep-rx');
const out = join(mac, 'build'), app = join(out, 'OpenPEP Rx.app'), contents = join(app, 'Contents'), resources = join(contents, 'Resources');
const run = (command, args, options = {}) => execFileSync(command, args, {stdio: 'inherit', ...options});
const bundleID = 'br.com.openpep.rx';

const work = mkdtempSync(join(tmpdir(), 'openpep-rx-release-'));
try {
  run('xcodebuild', ['clean', 'build', '-quiet', '-project', join(mac, 'OpenPEP.xcodeproj'), '-scheme', 'OpenPEPRxApp', '-configuration', 'Release',
    '-destination', 'generic/platform=macOS', '-derivedDataPath', join(out, 'DerivedData'), '-disableAutomaticPackageResolution', 'CODE_SIGNING_ALLOWED=NO']);
  rmSync(app, {recursive: true, force: true});
  run('ditto', [join(out, 'DerivedData/Build/Products/Release/OpenPEP Rx.app'), app]);

  // The icon is drawn from the OpenPEP mark, as in the Assinador, so no binary icon is kept in git.
  mkdirSync(resources, {recursive: true});
  const tool = join(work, 'mac-icon'), iconset = join(work, 'AppIcon.iconset');
  run('xcrun', ['swiftc', '-O', '-module-cache-path', join(work, 'cache'), join(rx, 'scripts/mac-icon.swift'), '-o', tool]);
  run(tool, [join(root, 'assets/brand/openpep-logo.png'), iconset, 'rx']);
  run('iconutil', ['-c', 'icns', iconset, '-o', join(resources, 'AppIcon.icns')]);
  run('/usr/libexec/PlistBuddy', ['-c', 'Add :CFBundleIconFile string AppIcon', join(contents, 'Info.plist')]);
  for (const [from, to] of [['LICENSE', 'LICENSE'], ['NOTICE', 'NOTICE'], ['LICENSES', 'LICENSES'], ['assets/fonts/OFL.txt', 'LICENSES/Inter-OFL.txt'],
    ['assets/icp-brasil/PROVENANCE.md', 'LICENSES/ICP-Brasil-PROVENANCE.md']]) cpSync(join(rx, from), join(resources, to), {recursive: true});

  if (!provisioning) {
    const sandbox = join(work, 'sandbox.plist');
    cpSync(join(mac, 'OpenPEPRx/OpenPEPRx.entitlements'), sandbox);
    run('plutil', ['-remove', 'keychain-access-groups', sandbox]); // needs the provisioning profile
    run('codesign', ['--force', '--options', 'runtime', '--entitlements', sandbox, '--sign', '-', app]);
    console.log(`Aplicativo montado (assinatura ad hoc; o cofre de números não abre): ${app}`);
    process.exitCode = 0;
  } else await release();
} finally { rmSync(work, {recursive: true, force: true}); }

async function release() {
  const plist = join(work, 'profile.plist');
  writeFileSync(plist, execFileSync('security', ['cms', '-D', '-i', provisioning]));
  const read = (key, file = plist) => { const r = spawnSync('/usr/libexec/PlistBuddy', ['-c', `Print :${key}`, file], {encoding: 'utf8'}); return r.status === 0 ? r.stdout.trim() : null; };
  const team = read('TeamIdentifier:0'), identifier = `${team}.${bundleID}`;
  if (read('ProvisionsAllDevices') !== 'true') throw Error('O perfil não é de distribuição Developer ID.');
  if (read('Entitlements:com.apple.application-identifier') !== identifier) throw Error(`O perfil não é de ${bundleID}.`);
  if (new Date(read('ExpirationDate')) < new Date()) throw Error('O perfil venceu.');
  cpSync(provisioning, join(contents, 'embedded.provisionprofile'));

  const entitlements = join(work, 'entitlements.plist');
  writeFileSync(entitlements, readFileSync(join(mac, 'OpenPEPRx/OpenPEPRx.entitlements'), 'utf8').replace('$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)', identifier));
  for (const [key, value] of [['com.apple.application-identifier', identifier], ['com.apple.developer.team-identifier', team]])
    run('plutil', ['-insert', key.replaceAll('.', '\\.'), '-string', value, entitlements]);
  const identity = process.env.OPENPEP_MAC_SIGN_IDENTITY || developerID();
  run('codesign', ['--force', '--options', 'runtime', '--timestamp', '--entitlements', entitlements, '--sign', identity, app]);
  run('codesign', ['--verify', '--strict', '--deep', app]);
  run(join(contents, 'MacOS/OpenPEP Rx'), ['--autoverificar'], {timeout: 60_000});

  const upload = join(work, 'upload.zip');
  run('ditto', ['-c', '-k', '--sequesterRsrc', '--keepParent', app, upload]);
  notarize(notary, upload, app);
  gatekeeper('exec', app);
  const version = read('CFBundleShortVersionString', join(contents, 'Info.plist'));
  const name = `OpenPEP-Rx-${version}.dmg`, tag = `openpep-rx-mac-v${version}`, dmg = join(out, name);
  await makeDMG(app, dmg, {volume: 'OpenPEP Rx', title: 'Para instalar, arraste o OpenPEP Rx até Aplicativos'});
  run('codesign', ['--force', '--sign', identity, '--timestamp', dmg]);
  notarize(notary, dmg);
  gatekeeper('open', dmg);

  const sha256 = createHash('sha256').update(readFileSync(dmg)).digest('hex'), notes = join(out, 'release-notes-rx.md');
  writeFileSync(`${dmg}.sha256`, `${sha256}  ${name}\n`);
  writeFileSync(notes, `Receitas, atestados, exames e orientações no Mac, assinados com o seu certificado ICP-Brasil. Requer macOS ${read('LSMinimumSystemVersion', join(contents, 'Info.plist'))} ou posterior.
Cadastros, documentos e números do SNCR ficam neste Mac. O app começa em ensaio; a produção é ativada em Ajustes › Emissão.

**Instalar:** baixe \`${name}\`, abra o arquivo e arraste **OpenPEP Rx** para Aplicativos.

**Conferir o download:** \`shasum -a 256 ${name}\` deve mostrar \`${sha256}\`.

Antes de usar em produção, confira um PDF assinado por você em https://validar.iti.gov.br. Não atualiza sozinho: versões novas saem nesta página.

Código-fonte, licença (AGPL-3.0-or-later) e avisos de terceiros: [\`apps/macos\`](https://github.com/openpep/openpep/tree/${tag}/apps/macos); os textos também vão dentro do app, em Contents/Resources/LICENSES.
`);
  const git = (...args) => execFileSync('git', args, {cwd: root, encoding: 'utf8'}).trim(), commit = git('rev-parse', 'HEAD');
  if (git('status', '--porcelain')) console.log('Atenção: há mudanças não commitadas; o release não corresponderia ao commit.');
  if (!git('branch', '-r', '--contains', commit)) console.log(`Atenção: ${commit.slice(0, 7)} ainda não está no GitHub.`);
  console.log(`DMG notarizado: ${dmg}\nSHA-256: ${sha256}\nPara publicar, depois de conferir:\n  gh release create ${tag} --target ${commit} '${dmg}' '${dmg}.sha256' --title 'OpenPEP Rx ${version} para Mac' --notes-file '${notes}'`);
}
