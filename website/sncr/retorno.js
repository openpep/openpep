// SPDX-License-Identifier: AGPL-3.0-or-later
import {claim, exchange, filename, TYPES} from './sncr.js';
const title = document.querySelector('h1'), text = document.querySelector('#mensagem'), button = document.querySelector('#baixar'), again = document.querySelector('#outro');
const search = location.search;
history.replaceState(null, '', location.pathname); // the session leaves the address bar and the history
const show = (heading, message) => { title.textContent = heading; text.textContent = message; again.hidden = false; };
const outcomes = {
  refused: ['O SNCR não entregou números', 'O pedido foi recusado ou não há numeração disponível para este CRM. Confira os dados e as cotas no portal da Anvisa.'],
  notSent: ['O login não foi confirmado', 'Nenhum número foi pedido. Você pode começar de novo.'],
  uncertain: ['Pedido enviado, sem resposta', 'Os números podem ter sido emitidos. Não repita o pedido antes de conferir no portal do SNCR.'],
};
try {
  const result = await exchange(claim(sessionStorage, search));
  if (result.outcome !== 'received') show(...outcomes[result.outcome]);
  else {
    const {file} = result, url = URL.createObjectURL(new Blob([JSON.stringify(file, null, 2)], {type: 'application/json'}));
    const warn = event => event.preventDefault();
    addEventListener('beforeunload', warn);
    button.href = url; button.download = filename(file); button.hidden = false;
    button.addEventListener('click', () => removeEventListener('beforeunload', warn));
    show('Números recebidos', `${TYPES[file.type]}, CRM ${file.crm}/${file.uf}${file.environment === 'hmg' ? ', em homologação' : ''}. Baixe o arquivo antes de fechar: esta página não guarda cópia. Depois, no OpenPEP Rx, abra Meus números › Importar arquivo.`);
  }
} catch (problem) { show('Pedido não realizado', problem.message); }
