// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
// Asks the SNCR for numbers from the browser, straight to Anvisa, and hands them over as a file for the OpenPEP Rx.
// Same rules as SNCRClient.swift: the request is claimed before any network call and never repeated.
export const GATEWAYS = {
  hmg: 'https://api-gateway.hmg.apps.anvisa.gov.br/api-sncr/api/v1/',
  prd: 'https://api-gateway.prd.apps.anvisa.gov.br/api-sncr/api/v1/',
};
export const TYPES = {NRA: 'Notificação A', NRB: 'Notificação B', NRB2: 'Notificação B2', NRR: 'Retinoides sistêmicos', NRT: 'Talidomida', RCE: 'Controle especial', RET: 'Sujeita a retenção'};
const UFS = 'AC AL AP AM BA CE DF ES GO MA MT MS MG PA PB PR PE PI RJ RN RS RO RR SC SP SE TO'.split(' ');
const KEY = 'openpep-sncr-pedido', LIMIT = 5 * 60_000;
export const isBlock = type => type === 'RCE' || type === 'RET';

export function validCNPJ(value) {
  const digits = String(value).replace(/\D/g, '');
  if (digits.length !== 14 || /^(\d)\1+$/.test(digits)) return false;
  const check = length => {
    let sum = 0;
    for (let i = 0, weight = length - 7; i < length; i++, weight = weight === 2 ? 9 : weight - 1) sum += digits[i] * weight;
    return sum % 11 < 2 ? 0 : 11 - sum % 11;
  };
  return check(12) === Number(digits[12]) && check(13) === Number(digits[13]);
}

export function prepare(form, {now = Date.now(), uuid = () => crypto.randomUUID()} = {}) {
  const fail = message => { throw Error(message); };
  const environment = GATEWAYS[form.environment] ? form.environment : fail('Escolha o ambiente.');
  const type = TYPES[form.type] ? form.type : fail('Escolha o tipo.');
  const crm = String(form.crm || '').trim(), uf = String(form.uf || '').toUpperCase(), cnpj = String(form.cnpj || '').replace(/\D/g, '');
  if (!/^\d{1,10}$/.test(crm)) fail('Informe o número do CRM, só com dígitos.');
  if (!UFS.includes(uf)) fail('Escolha a UF do CRM.');
  const quantity = isBlock(type) ? 1000 : Number(form.quantity);
  if (!isBlock(type) && !(Number.isInteger(quantity) && quantity >= 1 && quantity <= 50)) fail('Peça de 1 a 50 números.');
  if (isBlock(type) && !validCNPJ(cnpj)) fail('Informe o CNPJ do mantenedor da plataforma, exigido pela Anvisa para este tipo.');
  return {id: uuid(), state: uuid(), createdAt: now, environment, type, crm, uf, quantity, cnpj: isBlock(type) ? cnpj : ''};
}

export function loginURL(request, origin) {
  const url = new URL('auth/login', GATEWAYS[request.environment]);
  url.searchParams.set('client_url', origin + '/sncr/retorno/');
  url.searchParams.set('state', request.state);
  return url.href;
}

export const body = r => isBlock(r.type)
  ? {conselho: 'CRM', tipo: r.type, documento: r.crm, uf: r.uf, cnpj: r.cnpj}
  : {receita: r.type, conselho: 'CRM', uf: r.uf, documento: r.crm, quantidade: r.quantity};

export const save = (storage, request) => storage.setItem(KEY, JSON.stringify(request));

/** Takes the saved request out of the tab before any network call, so a reload or a second return cannot send it again. */
export function claim(storage, search, now = Date.now()) {
  const saved = storage.getItem(KEY);
  storage.removeItem(KEY);
  if (!saved) throw Error('Não há pedido em andamento nesta aba. Se o arquivo não foi baixado, não repita o pedido sem conferir no portal do SNCR.');
  const request = JSON.parse(saved), query = new URLSearchParams(search);
  const sessions = query.getAll('session_id'), states = query.getAll('state'), age = now - request.createdAt;
  if (query.has('error') || sessions.length !== 1 || !sessions[0] || sessions[0].length > 4096 || states.length !== 1 || states[0] !== request.state || age < 0 || age > LIMIT)
    throw Error('O retorno do gov.br não corresponde a este pedido. Nenhum número foi pedido.');
  return {request, session: sessions[0]};
}

/** outcome: received | refused | notSent | uncertain */
export async function exchange({request, session}, {fetch = globalThis.fetch, now = () => new Date()} = {}) {
  const call = (path, init, seconds) => fetch(new URL(path, GATEWAYS[request.environment]).href,
    {credentials: 'omit', cache: 'no-store', redirect: 'error', referrerPolicy: 'no-referrer', signal: AbortSignal.timeout(seconds * 1000), ...init});
  let token;
  try {
    const answer = await call('auth/token?session_id=' + encodeURIComponent(session), {headers: {Accept: 'application/json'}}, 10);
    const value = answer.status === 200 ? await answer.json() : {};
    if (value.token_type !== 'Bearer' || typeof value.access_token !== 'string' || !/^[\x21-\x7e]{1,32768}$/.test(value.access_token)) return {outcome: 'notSent'};
    token = value.access_token;
  } catch { return {outcome: 'notSent'}; }
  try {
    const answer = await call(isBlock(request.type) ? 'numeracoes/receita-especial-retencao' : 'numeracoes/notificacao-receita',
      {method: 'POST', headers: {Accept: 'application/json', 'Content-Type': 'application/json', Authorization: 'Bearer ' + token}, body: JSON.stringify(body(request))}, 20);
    if (answer.status === 204 || (answer.status >= 400 && answer.status < 500)) return {outcome: 'refused', http: answer.status};
    if (!answer.ok) return {outcome: 'uncertain', http: answer.status};
    // The answer goes into the file as it came: the app reads and checks it.
    return {outcome: 'received', file: batch(request, await answer.text(), now())};
  } catch { return {outcome: 'uncertain'}; }
}

/** The file NumberBatch.swift reads. */
export const batch = (r, response, date) => ({
  format: 'openpep-rx.numeros', version: 1, id: r.id, environment: r.environment, type: r.type, crm: r.crm, uf: r.uf,
  quantity: r.quantity, issuedAt: date.toISOString().replace(/\.\d+Z$/, 'Z'), response,
});
export const filename = file => `numeros-${file.type}-${file.environment}-${file.issuedAt.slice(0, 10)}-${file.id.slice(0, 8)}.json`;
