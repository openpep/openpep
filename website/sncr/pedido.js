// SPDX-License-Identifier: AGPL-3.0-or-later
import {isBlock, loginURL, prepare, save} from './sncr.js';
const form = document.querySelector('form'), error = document.querySelector('#erro');
function adapt() {
  const block = isBlock(form.type.value);
  document.querySelector('#campo-quantidade').hidden = block; form.quantity.disabled = block;
  document.querySelector('#campo-cnpj').hidden = !block; form.cnpj.disabled = !block;
  document.querySelector('#campo-producao').hidden = form.environment.value !== 'prd';
  form.confirmo.required = form.environment.value === 'prd';
}
form.addEventListener('change', adapt); adapt();
form.addEventListener('submit', event => {
  event.preventDefault(); error.textContent = '';
  try {
    const request = prepare(Object.fromEntries(new FormData(form)));
    save(sessionStorage, request);
    location.assign(loginURL(request, location.origin));
  } catch (problem) { error.textContent = problem.message; }
});
