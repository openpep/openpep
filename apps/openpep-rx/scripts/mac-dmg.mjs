// SPDX-License-Identifier: AGPL-3.0-or-later
// Puts the app in a compressed DMG whose window shows the app, a link to Applications and, behind them, a
// background with an arrow from one to the other (scripts/mac-dmg-background.swift). The window is laid out
// by the Finder (AppleScript) on a writable copy, then converted to UDZO. Signing and notarizing the DMG
// stay in build-mac.mjs. Standalone, to try the layout on an app already built:
//   node scripts/mac-dmg.mjs 'mac/build/OpenPEP Assinador.app' mac/build/teste.dmg
import {existsSync, mkdirSync, rmSync, symlinkSync} from 'node:fs';
import {mkdtemp, rm} from 'node:fs/promises';
import {execFileSync} from 'node:child_process';
import {tmpdir} from 'node:os';
import {basename, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const link = 'Aplicativos';
// Kept in step with mac-dmg-background.swift: a 660 × 400 window, icons centred at (165, 190) and (495, 190).
const layout = {width: 660, height: 400, icon: 128, app: [165, 190], applications: [495, 190]};

export async function makeDMG(app, dmg, {volume = 'OpenPEP Assinador', title = 'Para instalar, arraste o Assinador até Aplicativos'} = {}) {
  if (existsSync(`/Volumes/${volume}`)) throw Error(`Ejete o volume “${volume}” antes de gerar o DMG: o Finder o localiza pelo nome.`);
  const work = await mkdtemp(join(tmpdir(), 'openpep-mac-dmg-')), stage = join(work, 'stage'), writable = join(work, 'rw.dmg');
  let mount = null;
  try {
    mkdirSync(join(stage, '.background'), {recursive: true});
    execFileSync('ditto', [app, join(stage, basename(app))], {stdio: 'inherit'});
    symlinkSync('/Applications', join(stage, link));
    const tool = join(work, 'mac-dmg-background');
    execFileSync('xcrun', ['swiftc', '-O', '-module-cache-path', join(work, 'cache'), join(root, 'scripts/mac-dmg-background.swift'), '-o', tool], {stdio: 'inherit'});
    execFileSync(tool, [join(root, '../../assets/brand/openpep-logo.png'), work, title], {stdio: 'inherit'});
    // One TIFF with both resolutions, so the Finder picks the sharp one on Retina screens.
    execFileSync('tiffutil', ['-cathidpicheck', join(work, 'background.png'), join(work, 'background@2x.png'), '-out',
      join(stage, '.background/background.tiff')], {stdio: 'inherit'});

    execFileSync('hdiutil', ['create', '-volname', volume, '-srcfolder', stage, '-format', 'UDRW', '-fs', 'HFS+', writable], {stdio: 'inherit'});
    const attached = execFileSync('hdiutil', ['attach', writable, '-readwrite', '-noverify', '-noautoopen'], {encoding: 'utf8'});
    mount = attached.match(/\t(\/Volumes\/.+)$/m)?.[1];
    if (mount !== `/Volumes/${volume}`) throw Error(`O DMG montou em ${mount ?? 'lugar desconhecido'}, não em /Volumes/${volume}.`);
    const [x, y] = [200, 120];
    // The bounds count the title bar; with the toolbar hidden the rest is the background's height.
    execFileSync('osascript', ['-e', `tell application "Finder"
  tell disk "${volume}"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {${x}, ${y}, ${x + layout.width}, ${y + layout.height + 28}}
    set options to the icon view options of container window
    set arrangement of options to not arranged
    set icon size of options to ${layout.icon}
    set text size of options to 13
    set background picture of options to file ".background:background.tiff"
    set position of item "${basename(app)}" of container window to {${layout.app}}
    set position of item "${link}" of container window to {${layout.applications}}
    close
    open
    update without registering applications
    delay 2
    close
  end tell
end tell`], {stdio: 'inherit'});
    rmSync(join(mount, '.fseventsd'), {recursive: true, force: true});
    execFileSync('sync');
    execFileSync('hdiutil', ['detach', mount, '-quiet']);
    mount = null;
    rmSync(dmg, {force: true});
    execFileSync('hdiutil', ['convert', writable, '-format', 'UDZO', '-imagekey', 'zlib-level=9', '-o', dmg], {stdio: 'inherit'});
  } finally {
    if (mount) forceDetach(mount);
    await rm(work, {recursive: true, force: true});
  }
}
function forceDetach(mount) { try { execFileSync('hdiutil', ['detach', mount, '-force', '-quiet']); } catch {} }

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [app, dmg] = process.argv.slice(2);
  if (!app || !dmg) throw Error('Uso: node scripts/mac-dmg.mjs <app> <saida.dmg>');
  await makeDMG(resolve(app), resolve(dmg));
  console.log(`DMG (não assinado nem notarizado): ${resolve(dmg)}`);
}
