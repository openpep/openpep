import {createDocumentShare} from './compartilhar-documento.js';
// SPDX-License-Identifier: AGPL-3.0-or-later
import {renderPDF} from './pdf-preview.js';
import {rxFetch as fetch} from './local-client.js';
const documentShare=createDocumentShare();
let signedBytes=null,signedID=null;
const $ = id => document.getElementById(id);
let token, review, previewURL, signedURL, busy = false, markedIdentity = null, withoutMark = false, placement = null, marker = null, currentFile = null;
// While floating, the stamp follows the pointer over any page until a click sets it.
let floating = false, pointer = null;
const isA1 = () => $('identity').selectedOptions[0]?.dataset.kind === 'a1';
const isKeychain = () => $('identity').selectedOptions[0]?.dataset.kind === 'keychain';
// Set by the helper only when the certificate chain verified to an ICP-Brasil root on this computer.
const isICP = () => $('identity').selectedOptions[0]?.dataset.icp === 'true';
let a1Timer = null;
// The helper drops the A1 key after one signing attempt, a failed opening or 10 minutes:
// remove it from the list too, so the next PDF is prepared for the certificate still available.
function dropA1() {
  clearTimeout(a1Timer); a1Timer = null;
  const selected = isA1();
  for (const option of [...$('identity').options]) if (option.dataset.kind === 'a1') option.remove();
  return selected ? $('identity').onchange() : undefined;
}
const status = text => { $('status').textContent = text; };
const refresh = () => {
  const ready=!busy && Boolean(review) && Boolean($('identity').value);
  $('position').disabled=$('without-mark').disabled=!ready;
  // A positioned box is enough: Assinar draws the mark and signs in one step.
  const placed=(Boolean(placement) && !floating) || markedIdentity === $('identity').value || withoutMark;
  $('sign').disabled=!ready || !placed || !$('confirm').checked;
  $('confirm').disabled=!ready || !placed;
};
function closePlacement() {marker?.remove();marker=null;placement=null;floating=false;pointer=null;$('preview').classList.remove('placing');$('placement').hidden=true;refresh();}
function resetReview() {
  closePlacement(); markedIdentity=null; withoutMark=false;
  review = null; signedBytes=null;signedID=null; $('share-document').hidden=true; $('confirm').checked = false; $('confirm').disabled = true;
  for (const url of [previewURL, signedURL]) if (url) URL.revokeObjectURL(url);
  previewURL = signedURL = null;
  $('preview').replaceChildren(); $('preview').hidden = true;
  $('open-preview').hidden = $('download').hidden = true;
  $('empty').hidden = false; $('hash').textContent = ''; refresh();
}

async function api(route, body, contentType = 'application/json', extra = {}) {
  const response = await fetch('/api/local/' + route, {method: body === undefined ? 'GET' : 'POST', cache: 'no-store',
    headers: {'X-OpenPEP-Request': 'local', ...extra, ...(token ? {'X-OpenPEP-Local': token} : {}), ...(body !== undefined ? {'Content-Type': contentType} : {})},
    body: body === undefined ? undefined : contentType === 'application/json' ? JSON.stringify(body) : body});
  if (!response.ok) {
    const data = await response.json().catch(() => ({})), error = Error(data.error || 'O serviço local não respondeu.');
    error.a1Closed = data.a1Closed === true; throw error;
  }
  return response;
}
function lock(value) {
  busy = value;
  for (const id of ['file', 'certificates', 'identity','apply-position','cancel-position','stamp-page','stamp-size','a1-file','a1-password','a1-open','keychain']) $(id).disabled = value;
  $('confirm').disabled = value || !review;
  refresh();
}
async function displayPrepared(response) {
  const bytes=await response.arrayBuffer(), hash=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),b=>b.toString(16).padStart(2,'0')).join('');
  if(hash!==response.headers.get('X-Document-SHA256')) throw Error('A prévia não corresponde ao documento preparado.');
  $('preview').replaceChildren(); await renderPDF(bytes,$('preview'));
  review={ticket:response.headers.get('X-Document-Ticket'),hash,a1:isA1()};
  if(previewURL) URL.revokeObjectURL(previewURL);
  previewURL=URL.createObjectURL(new Blob([bytes],{type:'application/pdf'}));
  $('preview').hidden=false;$('empty').hidden=true;$('open-preview').href=previewURL;$('open-preview').hidden=false;
  $('hash').textContent='SHA-256 da prévia: '+hash;
}
async function useFile(file) {
  if (busy) return;
  resetReview(); currentFile = file; if (!file) return;
  $('file-name').textContent = file.name;
  if (!/\.pdf$/i.test(file.name)) return status('Escolha um arquivo PDF.');
  if (file.size > 20 * 1024 * 1024) return status('Selecione um PDF de até 20 MB.');
  lock(true); status('Preparando o PDF neste computador…');
  let rendering = false;
  try {
    const response = await api('prepare', file, 'application/pdf', isA1() ? {'X-OpenPEP-Signer': 'a1'} : {});
    rendering = true;
    await displayPrepared(response);
    rendering = false;
    status('Confira o documento, selecione seu certificado e posicione a assinatura.');
  } catch (error) { resetReview(); status(rendering ? 'Não foi possível mostrar todas as páginas. Selecione outro PDF, com até 50 páginas, para revisar antes de assinar.' : error.message); }
  finally { lock(false); }
};
$('file').onchange = () => useFile($('file').files[0]);
for (const event of ['dragenter','dragover']) $('dropzone').addEventListener(event, e => {e.preventDefault(); if(!busy)$('dropzone').classList.add('dragging');});
$('dropzone').addEventListener('dragleave', () => $('dropzone').classList.remove('dragging'));
$('dropzone').addEventListener('drop', e => {e.preventDefault(); $('dropzone').classList.remove('dragging'); if(busy)return; const files=e.dataTransfer.files; if(files.length!==1)return status('Arraste um PDF por vez.'); useFile(files[0]);});
$('dropzone').addEventListener('keydown', e=>{if(e.target===$('dropzone')&&['Enter',' '].includes(e.key)){e.preventDefault();$('file').click();}});
window.addEventListener('dragover', e=>e.preventDefault()); window.addEventListener('drop', e=>e.preventDefault());
$('certificates').onclick = async () => {
  lock(true); status('Consultando o VIDaaS Connect…');
  // Keychain identities listed by their own button stay available.
  $('identity').replaceChildren(new Option('Selecione o titular', ''), ...[...$('identity').options].filter(option => option.dataset.kind === 'keychain'));
  try {
    const {certificates} = await (await api('certificates', {})).json();
    for (const cert of certificates) { const option = new Option(cert.name, cert.id); option.dataset.icp = String(cert.icp === true); $('identity').add(option); }
    $('a1-password').value = '';
    status(certificates.length ? 'Selecione o titular e confira o documento.' : 'Nenhum certificado VIDaaS disponível. Abra e autentique o VIDaaS Connect.');
  } catch (error) { status(error.message); }
  finally { lock(false); }
};
$('keychain').onclick = async () => {
  lock(true); status('Consultando o Keychain deste Mac…');
  let found = 0; const before = $('identity').value;
  try {
    const {certificates} = await (await api('keychain', {})).json();
    for (const option of [...$('identity').options]) if (option.dataset.kind === 'keychain') option.remove();
    for (const cert of certificates) { const option = new Option(cert.name + ' (Keychain)', cert.id); option.dataset.kind = 'keychain'; option.dataset.name = cert.name; option.dataset.icp = String(cert.icp === true); $('identity').add(option); }
    found = certificates.length;
    if (found) $('identity').value = certificates[0].id;
    status(found ? 'Certificado do Keychain com cadeia ICP-Brasil conferida neste computador, sem consulta de revogação. Confira o documento.' : 'Nenhum certificado ICP-Brasil com chave no Keychain deste Mac.');
  } catch (error) { status(error.message); }
  finally { lock(false); }
  if (found || $('identity').value !== before) $('identity').onchange();
};
$('identity').onchange = () => {
  closePlacement(); withoutMark=false; $('confirm').checked = false; refresh();
  // A1 and VIDaaS use different signature dictionaries: prepare the reviewed PDF again.
  if (review && currentFile && review.a1 !== isA1()) return useFile(currentFile);
};
$('a1-open').onclick = async () => {
  const file = $('a1-file').files[0];
  if (!file) return status('Selecione o arquivo do certificado A1.');
  if (file.size > 64 * 1024) return status('O arquivo do certificado A1 tem até 64 KB.');
  let opened = false, failed = false;
  lock(true); status('Abrindo o certificado A1 neste computador…');
  try {
    const bytes = new Uint8Array(await file.arrayBuffer());
    let binary = ''; for (const b of bytes) binary += String.fromCharCode(b);
    const {certificate} = await (await api('a1', {pfx: btoa(binary), password: $('a1-password').value})).json();
    for (const option of [...$('identity').options]) if (option.dataset.kind === 'a1') option.remove();
    const option = new Option(certificate.name + ' (A1)', certificate.id); option.dataset.kind = 'a1'; option.dataset.name = certificate.name; option.dataset.icp = String(certificate.icp === true);
    $('identity').add(option); $('identity').value = certificate.id;
    clearTimeout(a1Timer);
    a1Timer = setTimeout(async () => { await dropA1(); status('O certificado A1 foi fechado após 10 minutos. Abra-o novamente para assinar.'); }, 600_000);
    status('Certificado A1 aberto por até 10 minutos, para uma assinatura.' + (certificate.icp ? ' Cadeia ICP-Brasil conferida neste computador, sem consulta de revogação.' : '') + ' Confira o documento.');
    opened = true;
  } catch (error) { status(error.message); failed = true; }
  finally { $('a1-password').value = ''; $('a1-file').value = ''; lock(false); }
  // A failed opening also discards the A1 opened before it.
  if (failed) { const message = $('status').textContent; await dropA1(); status(message); }
  if (opened) $('identity').onchange();
};
$('confirm').onchange = refresh;
function positionMarker() {
  const surface=marker.parentElement, box=surface.getBoundingClientRect();
  marker.style.left=placement.x*100+'%';marker.style.top=placement.y*100+'%';
  marker.style.width=placement.width*100+'%';marker.style.height=placement.height*100+'%';
  // 1em is the name's 8 pt on the 200 pt-wide stamp drawn by local/appearance.mjs.
  marker.style.fontSize=box.width*placement.width*8/200+'px';
}
function attachMarker() {
  marker?.remove();
  const figure=$('preview').querySelector(`[data-page="${$('stamp-page').value}"]`), width=Number(figure.dataset.width),height=Number(figure.dataset.height);
  const size=Math.min(Number($('stamp-size').value),width*.85,height*200/52*.85), page=Number(figure.dataset.page);
  // A new size on the same page keeps the stamp where it was.
  const previous=placement?.page===page ? placement : null, w=size/width, h=size*52/200/height;
  placement={page,x:Math.min(previous?.x??.06,1-w),y:Math.min(previous?.y??.06,1-h),width:w,height:h};
  marker=document.createElement('div');marker.className='signature-marker';marker.tabIndex=0;marker.role='button';marker.setAttribute('aria-label','Posição da assinatura. Arraste ou use as setas para mover.');
  const logo=document.createElement('img');logo.src=isICP()?'icp-brasil.png':'openpep-mark.png';logo.alt=isICP()?'ICP-Brasil':'';logo.style.width=isICP()?Math.max(30,24*200/size)/2+'%':'12%';
  const text=document.createElement('span');text.className='stamp-text';const label=document.createElement('span'),name=document.createElement('strong'),brand=document.createElement('small');
  label.textContent='Assinado digitalmente por';name.textContent=($('identity').selectedOptions[0].dataset.name??$('identity').selectedOptions[0].textContent).replace(/:\s*\d{11,14}\s*$/,'');brand.textContent=isA1()||isKeychain()?'Certificado A1 · OpenPEP-Rx':'VIDaaS · OpenPEP-Rx';text.append(label,name,brand);marker.append(logo,text);
  const surface=figure.querySelector('.pdf-surface');surface.append(marker);positionMarker();
  const move=(x,y)=>{placement.x=Math.max(0,Math.min(1-placement.width,x));placement.y=Math.max(0,Math.min(1-placement.height,y));positionMarker();};
  let drag;
  if(floating){marker.classList.add('floating');marker.style.visibility='hidden';}
  marker.onpointerdown=e=>{if(busy||floating)return;e.preventDefault();marker.focus();const b=surface.getBoundingClientRect();drag={x:e.clientX,y:e.clientY,px:placement.x,py:placement.y,b};marker.setPointerCapture(e.pointerId);};
  marker.onpointermove=e=>{if(drag&&!busy)move(drag.px+(e.clientX-drag.x)/drag.b.width,drag.py+(e.clientY-drag.y)/drag.b.height);};
  marker.onpointerup=marker.onpointercancel=()=>{drag=null;};
  marker.onkeydown=e=>{if(busy)return;const n=e.shiftKey?10:1,b=surface.getBoundingClientRect(),delta={ArrowLeft:[-n/b.width,0],ArrowRight:[n/b.width,0],ArrowUp:[0,-n/b.height],ArrowDown:[0,n/b.height]}[e.key];if(delta){e.preventDefault();move(placement.x+delta[0],placement.y+delta[1]);}};
  if(!floating){figure.scrollIntoView({block:'center',behavior:'smooth'});marker.focus();}
}
// Puts the floating stamp under the pointer, on whichever page is there. Returns false off the pages.
function follow(clientX,clientY){
  const figure=document.elementFromPoint(clientX,clientY)?.closest('#preview figure[data-page]');
  if(!figure||!marker)return false;
  if(Number(figure.dataset.page)!==placement.page){$('stamp-page').value=figure.dataset.page;attachMarker();}
  const b=marker.parentElement.getBoundingClientRect();
  placement.x=Math.max(0,Math.min(1-placement.width,(clientX-b.left)/b.width-placement.width/2));
  placement.y=Math.max(0,Math.min(1-placement.height,(clientY-b.top)/b.height-placement.height/2));
  marker.style.visibility='';positionMarker();return true;
}
function settle(){
  floating=false;pointer=null;$('preview').classList.remove('placing');
  marker.classList.remove('floating');marker.focus({preventScroll:true});refresh();
  status('Assinatura posicionada. Se precisar, ajuste arrastando ou com as setas. Para assinar, marque a autorização e clique em Assinar.');
}
$('preview').addEventListener('pointermove',e=>{if(floating&&!busy){pointer=[e.clientX,e.clientY];follow(...pointer);}});
$('preview').addEventListener('click',e=>{if(floating&&!busy&&follow(e.clientX,e.clientY))settle();});
document.addEventListener('scroll',()=>{if(floating&&pointer)follow(...pointer);},{capture:true,passive:true});
document.addEventListener('keydown',e=>{if(floating&&e.key==='Escape'){closePlacement();status('Posicionamento cancelado.');}});
$('position').onclick=e=>{
  if(busy||!review||!$('identity').value)return;
  $('confirm').checked=false;withoutMark=false;marker?.remove();marker=null;placement=null;
  $('stamp-page').replaceChildren(...[...$('preview').querySelectorAll('figure')].map(f=>new Option('Página '+f.dataset.page,f.dataset.page)));
  // A pointer click starts the floating stamp; from the keyboard (detail 0) it is placed on the page to move with the arrows.
  floating=e.detail>0;$('preview').classList.toggle('placing',floating);
  $('placement').hidden=false;attachMarker();refresh();
  if(!floating){status('Use as setas para mover a caixa até um espaço livre. Para assinar, marque a autorização e clique em Assinar.');return;}
  status('Leve a caixa até o local da assinatura, rolando o documento se precisar, e clique para fixar. Esc cancela.');
  if($('preview').getBoundingClientRect().top>innerHeight*.6)$('preview').scrollIntoView({block:'start',behavior:'smooth'});
};
$('stamp-page').onchange=()=>{placement=null;attachMarker();};
$('stamp-size').onchange=()=>{attachMarker();if(floating&&pointer)follow(...pointer);};
$('cancel-position').onclick=closePlacement;
$('without-mark').onclick=()=>{
  if(markedIdentity){status('Para remover uma marca já aplicada, selecione novamente o PDF original.');return;}
  closePlacement();withoutMark=true;$('confirm').checked=false;refresh();status('Assinatura sem marca visual. Revise o PDF e confirme para continuar.');
};
$('apply-position').onclick=async()=>{
  if(busy||!review||!placement)return;
  const request={...review,...placement,identity:$('identity').value};lock(true);status('Aplicando a assinatura à prévia…');
  try {
    const response=await api('appearance',request);closePlacement();await displayPrepared(response);
    markedIdentity=request.identity;withoutMark=false;$('confirm').checked=false;
    status('Marca aplicada. Confira a posição no PDF final e autorize a assinatura.');
  }catch(error){resetReview();status(error.message);if(error.a1Closed)dropA1();}
  finally{lock(false);}
};
async function shareSignedFile(id,load){
  const bytes=await load(),hash=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),b=>b.toString(16).padStart(2,'0')).join('');
  await documentShare.open({load:async()=>bytes,label:'PDF assinado',info:async()=>(await api('document-share?id='+id+'&hash='+hash)).json(),publish:async()=>(await api('document-share',{id,hash,confirm:true})).json(),revoke:async()=>(await api('document-share',{id,hash,confirm:true,revoke:true})).json()});
}
$('share-document').onclick=()=>signedBytes&&shareSignedFile(signedID,async()=>signedBytes).catch(e=>status(e.message));
async function history(){
  const {documents}=await (await api('signed-files')).json();$('signed-history').hidden=!documents.length;$('signed-list').replaceChildren();
  for(const record of documents){const row=document.createElement('li'),label=document.createElement('span'),button=document.createElement('button');label.textContent='PDF assinado em '+new Date(record.created_at).toLocaleString('pt-BR');button.type='button';button.textContent='Enviar documento';button.onclick=()=>shareSignedFile(record.id,async()=>(await api('signed-file?id='+record.id)).arrayBuffer()).catch(e=>status(e.message));row.append(label,button);$('signed-list').append(row);}
}
$('sign').onclick = async () => {
  if (busy || !review || !$('confirm').checked || !$('identity').value) return;
  if (placement) {
    // The helper draws the mark at the reviewed position; the marked bytes are shown and then signed.
    lock(true); status('Aplicando a assinatura…');
    try { const response=await api('appearance',{...review,...placement,identity:$('identity').value}); closePlacement(); await displayPrepared(response); markedIdentity=$('identity').value; }
    catch (error) { resetReview(); status(error.message); if (error.a1Closed) dropA1(); lock(false); return; }
  }
  const request = {...review, identity: $('identity').value, confirm: true};
  const a1 = isA1();
  review = null; lock(true); status(a1 ? 'Assinando com o certificado A1…' : isKeychain() ? 'Assinando com o certificado do Keychain. Se o macOS pedir, autorize o uso da chave.' : 'Autorize a assinatura no VIDaaS Connect. Aguarde a conclusão sem repetir o pedido.');
  try {
    const response = await api('sign', request);
    signedBytes=await response.arrayBuffer();signedID=response.headers.get('X-Document-ID');
    signedURL = URL.createObjectURL(new Blob([signedBytes],{type:'application/pdf'}));
    $('share-document').hidden=false;
    $('download').href = signedURL; $('download').hidden = false;
    status(a1 ? 'PDF assinado com o certificado A1 e salvo no banco local. Para assinar outro, abra o certificado novamente.' : 'PDF assinado e salvo no banco local. Integridade e certificado signatário conferidos localmente. Envie o documento ou salve o arquivo.');
    if (a1) dropA1();
    await history().catch(()=>{});
  } catch (error) { status(error.message); if (a1 || error.a1Closed) dropA1(); }
  finally { $('confirm').checked = false; $('file').value = ''; lock(false); }
};
try {
  const session = await (await api('session')).json(); token = session.token;
  await history().catch(()=>{});
  $('workspace').hidden = !(session.ready || session.a1); $('setup').hidden = session.ready || (session.a1 && session.platform !== 'darwin');
  $('certificates').hidden = !session.ready; $('a1-panel').hidden = !session.a1; $('keychain-panel').hidden = !session.keychain; $('a1-panel').open = !session.ready;
  status(session.ready ? 'Serviço local pronto. Escolha um PDF para começar.' : session.a1 ? 'Serviço local pronto para certificado A1. O VIDaaS requer macOS com o assinador compilado.' : 'Prepare o auxiliar local para assinar com VIDaaS.');
} catch (error) {
  $('setup').hidden = false;
  // A refused session explains how to open it; a network failure means the helper is not running.
  status(error instanceof TypeError ? 'O assinador precisa ser iniciado neste computador.' : error.message);
}
