// SPDX-License-Identifier: AGPL-3.0-or-later
// Developer ID signing and notarization shared by the OpenPEP Assinador (build-mac.mjs) and the OpenPEP Rx (apps/macos/scripts/release-rx.mjs).
import {execFileSync, spawnSync} from 'node:child_process';

export function developerID() {
  const found = [...new Set([...execFileSync('security', ['find-identity', '-v', '-p', 'codesigning'], {encoding: 'utf8'})
    .matchAll(/"(Developer ID Application: [^"]+)"/g)].map(m => m[1]))];
  if (found.length !== 1) throw Error(`Esperava um certificado Developer ID Application no Keychain e encontrei ${found.length}; defina OPENPEP_MAC_SIGN_IDENTITY.`);
  return found[0];
}
// notarytool can exit 0 on a rejected submission, so the decision comes from the JSON status.
export function notarize(profile, file, staple = file) {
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
export function gatekeeper(type, file) {
  const check = spawnSync('spctl', ['--assess', '-vv', '--type', type, ...(type === 'open' ? ['--context', 'context:primary-signature'] : []), file], {encoding: 'utf8'});
  if (check.status !== 0 || !/source=Notarized Developer ID/.test(check.stderr)) throw Error(`O Gatekeeper não aceitou ${file}: ${check.stderr}`);
}
