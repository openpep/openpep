// SPDX-License-Identifier: AGPL-3.0-or-later
import {readFile} from 'node:fs/promises';
import {PDFName, rgb, pushGraphicsState, popGraphicsState, concatTransformationMatrix} from 'pdf-lib';
import fontkit from '@pdf-lib/fontkit';

export const certificateName = name => String(name || '').replace(/:\s*\d{11,14}\s*$/, '').replace(/[\x00-\x1f\x7f]/g, '').trim().slice(0,160);

// Official ICP-Brasil mark, main (vertical) signature, unmodified (assets/icp-brasil/PROVENANCE.md).
// Manual de Uso da Marca ICP-Brasil v3.0: at least 8 mm printed / 30 px on screen, and a clear space
// of one "a" width (about 0.21 of the mark's width) around it. Here the mark is never under 24 pt
// (8.5 mm printed, 32 px at 100%), which sets the smallest stamp that can carry it.
const ICP_MARK = new URL('../assets/icp-brasil/ICP-Brasil_Vertical_Positiva.png', import.meta.url);
export const ICP_MARK_RATIO = 3432 / 2834;
// Layout in units of a 200 × 52 pt stamp, scaled to the chosen width.
export const STAMP_RATIO = 52 / 200;
// The mark is 30 units wide, but never under 24 pt: on small stamps it keeps 24 pt and the text
// narrows beside it, up to 38 units (46 tall, inside the 52-unit height).
const ICP_MARK_WIDTH = 30, ICP_MIN_MARK = 24, ICP_MAX_MARK_WIDTH = 38;
export const ICP_MIN_STAMP_WIDTH = 200 * ICP_MIN_MARK / ICP_MAX_MARK_WIDTH;

// Fractions refer to the visible, rotated crop box, as displayed by PDF.js.
// Paint BEFORE reserving the cryptographic signature; never change signed bytes.
export async function drawAppearance(doc, appearance) {
  const {page: number,x,y,width,height,name,brand='VIDaaS · OpenPEP-Rx',time} = appearance, icp = appearance.icp === true;
  // Optional line under the name with the signing date, already formatted by the caller (e.g. "em 16/12/2026 às 09:00 (UTC-3)").
  if (time !== undefined && (typeof time !== 'string' || !/^[0-9A-Za-zÀ-ÿ :\/().,+-]{1,40}$/.test(time))) throw Error('Data da assinatura inválida.');
  if (!Number.isInteger(number) || number < 1 || number > doc.getPageCount() || ![x,y,width,height].every(Number.isFinite) ||
      x < 0 || y < 0 || width <= 0 || height <= 0 || x + width > 1.000001 || y + height > 1.000001 || !certificateName(name)) throw Error('Posição da assinatura inválida.');
  const page = doc.getPage(number - 1), media = page.getMediaBox(), crop = page.getCropBox();
  const left=Math.max(media.x,crop.x),bottom=Math.max(media.y,crop.y),right=Math.min(media.x+media.width,crop.x+crop.width),top=Math.min(media.y+media.height,crop.y+crop.height);
  const w=right-left,h=top-bottom,rotation=((page.getRotation().angle % 360)+360)%360;
  if (![0,90,180,270].includes(rotation) || w<=0 || h<=0) throw Error('Formato de página não suportado.');
  const dw=rotation%180 ? h:w, dh=rotation%180 ? w:h, sw=width*dw,sh=height*dh;
  if (sw<110 || sw>400 || Math.abs(sh/sw-STAMP_RATIO)>.005) throw Error('Tamanho da assinatura inválido.');
  if (icp && sw<ICP_MIN_STAMP_WIDTH-.01) throw Error('Com a marca ICP-Brasil, escolha um tamanho maior para a assinatura.');
  const transforms={0:[1,0,0,1,left,bottom],90:[0,1,-1,0,right,bottom],180:[-1,0,0,-1,right,top],270:[0,-1,1,0,left,top]};
  const k=sw/200, sx=x*dw, sy=(1-y-height)*dh, H=52;
  doc.registerFontkit(fontkit);
  const font=file=>readFile(new URL('../assets/fonts/pdf/'+file,import.meta.url)).then(bytes=>doc.embedFont(bytes,{subset:true}));
  // One after the other, so object numbers do not depend on I/O timing (Node and the macOS app produce the same bytes).
  const regular=await font('inter-400-latin.ttf'),strong=await font('inter-500-latin.ttf');
  const logo=await doc.embedPng(await readFile(icp ? ICP_MARK : new URL('../assets/openpep-mark.png',import.meta.url)));
  const ink=rgb(.24,.3,.35),muted=rgb(.52,.57,.61),rule=rgb(.88,.9,.92);
  page.pushOperators(pushGraphicsState(),concatTransformationMatrix(...transforms[rotation]));
  // White ground keeps the text legible; no frame, only a hairline between mark and text.
  page.drawRectangle({x:sx,y:sy,width:sw,height:sh,color:rgb(1,1,1)});
  const mw=icp ? Math.max(ICP_MARK_WIDTH,ICP_MIN_MARK/k) : 24, rx=7+mw+7;
  if (icp) { const mh=mw*ICP_MARK_RATIO; page.drawImage(logo,{x:sx+7*k,y:sy+(H-mh)/2*k,width:mw*k,height:mh*k}); }
  else page.drawImage(logo,{x:sx+9*k,y:sy+(H-mw)/2*k,width:mw*k,height:mw*k});
  page.drawLine({start:{x:sx+rx*k,y:sy+10*k},end:{x:sx+rx*k,y:sy+(H-10)*k},thickness:.5*k,color:rule});
  const tx=sx+(rx+7)*k,tw=(200-rx-13)*k,words=certificateName(name).split(/\s+/);
  const wrap=size=>{const lines=[''];for(const word of words){const last=lines.length-1,candidate=[lines[last],word].filter(Boolean).join(' ');if(strong.widthOfTextAtSize(candidate,size*k)>tw && lines[last])lines.push(word);else lines[last]=candidate;}return lines;};
  const fits=(size,max)=>{const lines=wrap(size);return lines.length<=max && lines.every(line=>strong.widthOfTextAtSize(line,size*k)<=tw) ? {size,lines} : null;};
  const text=fits(8,2)||fits(6.8,2)||fits(6,3);
  if (!text) throw Error('Nome do certificado excede o espaço da assinatura.');
  // Label, name, the optional date and brand form one block, centred beside the mark (cap height ≈ 0.73 em).
  const small=5.8, lead=text.size*1.2, gap=3.6;
  const blockHeight=small*.73+gap+text.size*.73+(text.lines.length-1)*lead+gap+small*.73+(time ? gap+small*.73 : 0);
  let base=(H+blockHeight)/2-small*.73;
  page.drawText('Assinado digitalmente por',{x:tx,y:sy+base*k,size:small*k,font:regular,color:muted});
  base-=gap+text.size*.73;
  text.lines.forEach((line,i)=>page.drawText(line,{x:tx,y:sy+(base-i*lead)*k,size:text.size*k,font:strong,color:ink}));
  base-=(text.lines.length-1)*lead+gap+small*.73;
  if (time) { page.drawText(time,{x:tx,y:sy+base*k,size:small*k,font:regular,color:muted}); base-=gap+small*.73; }
  page.drawText(brand,{x:tx,y:sy+base*k,size:small*k,font:regular,color:muted});
  page.pushOperators(popGraphicsState());
  return page;
}
