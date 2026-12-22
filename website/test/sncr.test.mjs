// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import {test} from 'node:test';
import {readFileSync} from 'node:fs';
import {batch, body, claim, exchange, filename, loginURL, prepare, save, validCNPJ} from '../sncr/sncr.js';

const form = {environment: 'hmg', type: 'NRB', crm: '123456', uf: 'SP', quantity: '2'};
const ids = () => { let n = 0; return () => `00000000-0000-4000-8000-00000000000${++n}`; };
const request = (extra = {}) => prepare({...form, ...extra}, {now: 1000, uuid: ids()});
const storage = () => { const map = new Map(); return {setItem: (k, v) => map.set(k, v), getItem: k => map.get(k) ?? null, removeItem: k => map.delete(k)}; };
const json = (value, status = 200) => new Response(status === 204 ? null : JSON.stringify(value), {status, headers: {'content-type': 'application/json'}});
const server = (...answers) => { const calls = []; return {calls, fetch: async (url, init) => { calls.push({url, init}); const a = answers.shift(); if (a instanceof Error) throw a; return a; }}; };
const token = () => json({token_type: 'Bearer', access_token: 'sintetico'});

test('the form is checked before leaving for the login', () => {
  assert.equal(request().quantity, 2);
  for (const bad of [{crm: 'x'}, {uf: 'XX'}, {quantity: '0'}, {quantity: '51'}, {type: 'ZZZ'}, {environment: 'x'}, {type: 'RCE'}, {type: 'RCE', cnpj: '11111111111111'}])
    assert.throws(() => request(bad), Error, JSON.stringify(bad));
  assert.ok(validCNPJ('11.222.333/0001-81')); assert.ok(!validCNPJ('11.222.333/0001-82'));
  const block = request({type: 'RCE', cnpj: '11.222.333/0001-81'});
  assert.deepEqual(body(block), {conselho: 'CRM', tipo: 'RCE', documento: '123456', uf: 'SP', cnpj: '11222333000181'});
  assert.deepEqual(body(request()), {receita: 'NRB', conselho: 'CRM', uf: 'SP', documento: '123456', quantidade: 2});
});
test('the login goes to Anvisa and carries nothing about the prescriber', () => {
  const url = new URL(loginURL(request(), 'https://openpep.com.br'));
  assert.equal(url.host, 'api-gateway.hmg.apps.anvisa.gov.br');
  assert.deepEqual([...url.searchParams.keys()], ['client_url', 'state']);
  assert.equal(url.searchParams.get('client_url'), 'https://openpep.com.br/sncr/retorno/');
});
test('a return is used once, only for the request of this tab and within five minutes', () => {
  const r = request(), good = `?session_id=s&state=${r.state}`;
  const saved = () => { const s = storage(); save(s, r); return s; };
  const s = saved(); assert.equal(claim(s, good, 2000).session, 's'); assert.throws(() => claim(s, good, 2000), /Não há pedido/);
  for (const [query, now] of [[`?session_id=s&state=outro`, 2000], [good + '&error=x', 2000], [good + '&session_id=t', 2000], [`?state=${r.state}`, 2000], [good, 400_000]]) {
    const t = saved(); assert.throws(() => claim(t, query, now), /não corresponde/); assert.throws(() => claim(t, good, 2000), /Não há pedido/);
  }
});
test('the numbers come back in a file with the answer untouched', async () => {
  const {calls, fetch} = server(token(), json({numeroReceita: ['9911635000000001', '9911635000000002']}));
  const result = await exchange({request: request(), session: 'a b'}, {fetch, now: () => new Date('2026-12-21T12:00:00.123Z')});
  // The same file is read by NumberVaultTests.swift.
  assert.deepEqual(result.file, JSON.parse(readFileSync(new URL('numeros-sintetico.json', import.meta.url))));
  assert.equal(filename(result.file), 'numeros-NRB-hmg-2026-12-21-00000000.json');
  assert.ok(calls[0].url.endsWith('auth/token?session_id=a%20b')); assert.equal(calls.length, 2);
  assert.equal(calls[1].init.headers.Authorization, 'Bearer sintetico');
  assert.ok(calls.every(c => c.init.credentials === 'omit' && c.init.redirect === 'error' && c.url.startsWith('https://api-gateway.hmg.apps.anvisa.gov.br/')));
});
test('what is not known to have failed is never reported as safe to repeat', async () => {
  const run = async (...answers) => { const s = server(...answers); return [(await exchange({request: request(), session: 's'}, s)).outcome, s.calls.length]; };
  assert.deepEqual(await run(json({}, 401)), ['notSent', 1]);
  assert.deepEqual(await run(Error('rede')), ['notSent', 1]);
  assert.deepEqual(await run(token(), json(null, 204)), ['refused', 2]);
  assert.deepEqual(await run(token(), json({}, 422)), ['refused', 2]);
  assert.deepEqual(await run(token(), json({}, 502)), ['uncertain', 2]);
  assert.deepEqual(await run(token(), Error('tempo')), ['uncertain', 2]);
});
test('the file keeps a strange answer for the app to refuse', () => assert.equal(batch(request(), '<html>', new Date(0)).response, '<html>'));
