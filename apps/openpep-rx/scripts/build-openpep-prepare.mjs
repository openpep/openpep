// SPDX-License-Identifier: AGPL-3.0-or-later
// Writes the PDF preparation used by the OpenPEP app (apps/macos) to place a visible signature: the same bundle as
// the OpenPEP Assinador's prepare.js, with the license texts of the npm packages inside it. With --check, fails
// when the committed files differ from a fresh build, as the OpenPEP-Rx job of .github/workflows/foundation.yml does.
// Runs only in the monorepo: it writes into apps/macos and reads tools/cockpit-pdf.
import {mkdirSync, readFileSync, writeFileSync} from 'node:fs';
import {join} from 'node:path';
import {bundlePrepare, packageLicenses, root} from './bundle-prepare.mjs';

const target = join(root, '../macos/Packages/OpenPEPDocumentos/Sources/OpenPEPDocumentos/Resources/AssinaturaPDF');
const {code, packages} = await bundlePrepare();
// fontkit's package carries no license file; the monorepo keeps its texts in tools/cockpit-pdf/licenses.
const fontkit = ['fontkit.txt', 'fontkit-embedded.txt'].map(file => readFileSync(join(root, '../../tools/cockpit-pdf/licenses', file), 'utf8'));
const notices = ['Pacotes npm incluídos em assinatura-pdf.js, gerado por apps/openpep-rx/scripts/build-openpep-prepare.mjs a partir de',
  'apps/openpep-rx/local/prepare-pdf.mjs (AGPL-3.0-or-later). Avisos embutidos no código estão ao fim do arquivo.', ''];
for (const {name, version, license, dir, files} of packageLicenses(packages)) {
  notices.push(`${name} ${version} (${license})`, '');
  if (name === '@pdf-lib/fontkit') notices.push(...fontkit);
  for (const file of files) notices.push(readFileSync(join(dir, file), 'utf8'));
  notices.push('');
}
const check = process.argv.includes('--check');
if (!check) mkdirSync(target, {recursive: true});
for (const [name, bytes] of [['assinatura-pdf.js', Buffer.from(code)], ['assinatura-pdf-NOTICES.txt', Buffer.from(notices.join('\n'))]]) {
  const path = join(target, name);
  if (check) {
    let current;
    try { current = readFileSync(path); } catch { current = Buffer.alloc(0); }
    if (!current.equals(bytes)) throw Error(`${name} está desatualizado; execute node scripts/build-openpep-prepare.mjs em apps/openpep-rx.`);
  } else writeFileSync(path, bytes);
}
