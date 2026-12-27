// Consola local de revisión. Nunca se monta en el servidor de pedidos.
import {createServer} from 'node:http';
import {randomUUID} from 'node:crypto';
import {ejecutarPrueba} from '../services/cicsa-mensajeria.js';

const destino = process.env.CICSA_PRUEBA_DESTINO || '';
if (!/^521?\d{10}$/.test(destino)) throw Error('Define CICSA_PRUEBA_DESTINO con el teléfono verificado en Meta.');
const origen = 'http://127.0.0.1:4178';
const llave = randomUUID();
const usados = new Set();
const pagina = aviso => `<!doctype html><html lang="es"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Go Lunch · CICSA Mensajería</title>
<style>body{background:#eff5fa;color:#163456;font:17px/1.5 system-ui;margin:6vh auto;max-width:620px;padding:16px}
main{background:white;border-radius:18px;padding:6%}button,input{box-sizing:border-box;width:100%;padding:14px;margin:7px 0;border-radius:9px;font:inherit;border:1px solid #275092}button{background:#073888;color:white;cursor:pointer}button:disabled{background:#697882;cursor:default}strong{color:#056749}h1{line-height:1.15}</style>
<main><strong>GO LUNCH · SOLO PRUEBAS</strong><h1>CICSA Mensajería</h1>
<p>Desde +1 555 645 6448 · Destino terminado en ${destino.slice(-4)}</p>
<p role="status"><strong>${aviso}</strong></p>
<form method="post" autocomplete="off"><input type="hidden" name="llave" value="${llave}">
<label>Identificador temporal de Meta<input type="password" name="token" autocomplete="new-password" required></label>
<button name="accion" value="consultar">Comprobar conexión sin enviar</button>
<button name="accion" value="enviar" ${usados.has('enviar')?'disabled':''}>Enviar una vez el saludo de prueba de Meta</button>
<details><summary>Revisión de plantillas</summary><p>Go Lunch recibió tu solicitud de cobertura con folio {{1}} para el {{2}}. Está pendiente de autorización del supervisor.</p>
<button name="accion" value="plantilla" ${usados.has('plantilla')?'disabled':''}>Crear plantilla en la cuenta de prueba</button></details></form>
<p>La clave se usa únicamente para la operación elegida. No se guarda en Go Lunch. No se generan pedidos.</p></main></html>`;
createServer(async (req,res)=>{
  res.setHeader('Cache-Control','no-store');
  res.setHeader('Content-Security-Policy',"default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'");
  res.setHeader('Content-Type','text/html; charset=utf-8');
  const rechazar=()=>{res.writeHead(403);res.end();};
  if ('http://'+req.headers.host!==origen || req.url!=='/') return rechazar();
  if(req.method==='GET') return res.end(pagina(''));
  if(req.method!=='POST'||req.headers.origin!==origen||req.headers['content-type']!=='application/x-www-form-urlencoded') return rechazar();
  let body='';
  for await(const chunk of req){body+=chunk;if(body.length>8192)return rechazar();}
  const form=new URLSearchParams(body);
  const accion=form.get('accion');
  if(form.get('llave')!==llave || usados.has(accion))return rechazar();
  if(accion!=='consultar') usados.add(accion);
  try{res.end(pagina(await ejecutarPrueba({accion,token:form.get('token')?.trim(),destino})));}
  catch(e){res.end(pagina(e.message.replace(/[<>&]/g,'')));}
}).listen(4178,'127.0.0.1',()=>console.log('Go Lunch · CICSA Mensajería · '+origen));
