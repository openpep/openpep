// SPDX-License-Identifier: AGPL-3.0-or-later
// Bundles local/prepare-pdf.mjs (with appearance.mjs) for a hidden WebKit view, as used by the OpenPEP Assinador
// (scripts/build-mac.mjs) and by the OpenPEP app (scripts/build-openpep-prepare.mjs). Same input, same bytes.
import {readFileSync, readdirSync} from 'node:fs';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {build} from 'esbuild';

export const root = fileURLToPath(new URL('../', import.meta.url));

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

/** Returns {code, packages}: the bundle text and the npm packages esbuild put into it. */
export async function bundlePrepare() {
  const result = await build({absWorkingDir: root, metafile: true, write: false, entryPoints: [join(root, 'mac/prepare-entry.mjs')], bundle: true, format: 'iife', platform: 'neutral', minify: true,
    mainFields: ['module', 'main'], outfile: 'prepare.js', plugins: [shims], banner: {js: prelude}, legalComments: 'eof', logLevel: 'warning',
    define: {'import.meta.url': '"file:///openpep-rx/local/module.mjs"'}});
  const packages = [...new Set(Object.keys(result.metafile.inputs).flatMap(input => {
    const match = input.match(/node_modules\/((?:@[^/]+\/)?[^/]+)\//g);
    return match ? [match.pop().replace(/^node_modules\/|\/$/g, '')] : [];
  }))].sort();
  return {code: result.outputFiles[0].contents, packages};
}

/** Version, declared license and license files of each bundled package. */
export function packageLicenses(packages) {
  return packages.map(name => {
    const dir = join(root, 'node_modules', name), meta = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8'));
    return {name, version: meta.version, license: meta.license ?? 'licença não declarada', dir,
      files: readdirSync(dir).filter(file => /^(licen[cs]e|copying)/i.test(file))};
  });
}
