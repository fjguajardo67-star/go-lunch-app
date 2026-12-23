import test from 'node:test';
import assert from 'node:assert/strict';
import { DateTime } from 'luxon';
import { gestionarAviso, procesarAvisos, suscripcionApple } from '../services/avisos-cobertura.js';
import { createECDH, randomBytes } from 'node:crypto';
import webpush from 'web-push';

const datos = {endpoint:'https://web.push.apple.com/qa_123-abc', keys:{
  p256dh:createECDH('prime256v1').generateKeys().toString('base64url'),auth:randomBytes(16).toString('base64url')
}};

test('Solo se aceptan suscripciones de Apple y no se redirige a otros servidores',()=>{
  assert.deepEqual(suscripcionApple(datos),datos);
  for(const endpoint of ['https://web.push.apple.com.ejemplo.com/qa','http://web.push.apple.com/qa','https://ejemplo.com/qa'])
    assert.equal(suscripcionApple({...datos,endpoint}),null);
});

test('El perfil se deduce de la sesión, sin aceptar perfiles del formulario', async()=>{
  const guardados=[];
  const db={from:()=>({upsert:d=>{guardados.push(d);return {error:null};}})};
  const res={set(){},sendStatus(c){return c;},json(x){return x;}};
  const body={accion:'activar',perfil:'10129',suscripcion:datos};
  const diana=gestionarAviso(db,'diana');
  const supervisor=gestionarAviso(db,'10129');
  assert.equal(await diana({body,rolPanel:'admin'},res),403);
  assert.equal(await supervisor({body,supervisor:{empleados:{numero_empleado:'100'}}},res),403);
  await diana({body,rolPanel:'menus',usuarioPanel:'diana'},res);
  await supervisor({body,supervisor:{id:23,version_sesion:7,empleados:{numero_empleado:'10129'}}},res);
  assert.deepEqual(guardados.map(g=>g.perfil),['diana','10129']);
  assert.equal(guardados[1].version_sesion,7);
});

test('Solo a las 13:30 locales, un mensaje por perfil sin datos personales ni envíos reales',async t=>{
  const previa=process.env.DIANA_MENU_KEY;
  process.env.DIANA_MENU_KEY='qa';
  t.after(()=>{ if(previa===undefined) delete process.env.DIANA_MENU_KEY; else process.env.DIANA_MENU_KEY=previa; });
  let llamadas=0;
  const resultados=[],mensajes=[];
  const {publicKey:publica,privateKey:privada}=webpush.generateVAPIDKeys();
  const db={
    rpc(){llamadas++;return {data:llamadas===1 ? [] : ['10129','diana'].map(destino=>({destino,dispositivo:destino,datos}))};},
    from(){return {select(){return this;},eq(){return this;},maybeSingle(){return {data:{publica,privada}};},
      update(cambio){resultados.push(cambio.resultado);return this;}};}
  };
  const simular=async (sub,payload,opciones)=>{
    assert.equal(webpush.generateRequestDetails(sub,payload,opciones).method,'POST');
    mensajes.push(JSON.parse(payload));
  };
  const ejecutar=hora=>procesarAvisos(db,DateTime.fromISO('2026-12-23T'+hora+'Z'),simular);
  for(const hora of ['19:29:59','19:31:00','19:45:00','19:55:00']) await ejecutar(hora);
  assert.equal(llamadas,0);
  await ejecutar('19:30:00');
  assert.equal(mensajes.length,0);
  await ejecutar('19:30:10');
  assert.deepEqual(mensajes.map(m=>m.panel),[false,true]);
  assert.match(mensajes[0].mensaje,/autoriza/);
  assert.match(mensajes[1].mensaje,/Dashboard/);
  assert.deepEqual(resultados,['aceptado','aceptado']);
});

test('Al tocar el aviso el teléfono abre la pantalla correcta, sin aceptar URL externas', async()=>{
  const {readFileSync}=await import('node:fs');
  const {runInNewContext}=await import('node:vm');
  const eventos={},rutas=[];
  const self={addEventListener:(tipo,accion)=>eventos[tipo]=accion,
    clients:{matchAll:async()=>[],openWindow:ruta=>rutas.push(ruta)}};
  runInNewContext(readFileSync(new URL('../public/sw.js',import.meta.url),'utf8'),{self,URL});
  for(const panel of [true,false]){
    let tarea;
    eventos.notificationclick({notification:{close(){},data:{panel,url:'https://example.com'}},waitUntil:p=>tarea=p});
    await tarea;
  }
  assert.deepEqual(rutas,['/admin.html#aviso-cobertura','/cobertura.html#aviso-cobertura']);
});
