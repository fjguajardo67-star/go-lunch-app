import test from 'node:test';
import assert from 'node:assert/strict';
import { createHmac, randomBytes } from 'node:crypto';
import { once } from 'node:events';
import express from 'express';
import { montarEstados } from '../routes/cicsa-estados.js';

const env = { CICSA_ESTADOS_ENABLED:'on', CICSA_WABA_ID:'123', CICSA_PHONE_ID:'456',
  CICSA_APP_SECRET:randomBytes(32).toString('hex'), CICSA_VERIFY_TOKEN:randomBytes(32).toString('hex') };
const evento = (status, id='wamid.falso') => ({ id, status, recipient_id:'privado' });
function cambio(statuses, linea='456', field='messages') {
  return {field, value:{messaging_product:'whatsapp', metadata:{phone_number_id:linea},
    messages:[{text:{body:'pedido ficticio'}}], contacts:[{name:'privado'}], statuses}};
}
const lote = (...changes) => ({object:'whatsapp_business_account', entry:[{id:'123',changes}]});
async function local(t, config=env) {
  const app=express(), historial=[], consultas=[];
  let actual='enviado';
  const db={from(tabla) {
    assert.equal(tabla,'envios');
    return {update(valores) {
      assert.deepEqual(Object.keys(valores).sort(),['actualizado_en','estado']);
      return {eq(campo,id) {
        assert.equal(campo,'message_id');
        return {in(columna,permitidos) {
          assert.equal(columna,'estado');
          consultas.push(id);
          if (id==='wamid.error') return {error:{message:'privado'}};
          if (id==='wamid.falso' && permitidos.includes(actual)) {
            actual=valores.estado;
            historial.push(actual);
          }
          return {error:null};
        }};
      }};
    }};
  }};
  montarEstados(app,db,config);
  app.use(express.json());
  const server=app.listen(0,'127.0.0.1');
  await once(server,'listening');
  t.after(()=>server.close());
  const url='http://127.0.0.1:'+server.address().port+'/webhook/cicsa-estados';
  const post=(datos, firmado=true)=>{
    const body=typeof datos==='string'?datos:JSON.stringify(datos,null,2);
    const headers={'Content-Type':'application/json'};
    if (firmado) headers['X-Hub-Signature-256']='sha256='+createHmac('sha256',env.CICSA_APP_SECRET)
      .update(firmado===true?body:'otro').digest('hex');
    return fetch(url,{method:'POST',headers,body});
  };
  return {url,post,historial,consultas};
}

test('apagado por defecto y separado del bot',async t=>{
  const {post,url}=await local(t,{});
  assert.equal((await post({})).status,404);
  assert.equal((await fetch(url)).status,404);
  assert.throws(()=>montarEstados(express(),{}, {...env,WHATSAPP_ENABLED:'on'}));
  for (const k of ['CICSA_APP_SECRET','CICSA_VERIFY_TOKEN','CICSA_PHONE_ID','CICSA_WABA_ID'])
    assert.throws(()=>montarEstados(express(),{}, {...env,[k]:undefined}));
});
test('verificación de Meta solo con la clave propia',async t=>{
  const {url}=await local(t);
  const base=url+'?hub.mode=subscribe&hub.challenge=1234&hub.verify_token=';
  assert.equal((await fetch(base+'incorrecta')).status,403);
  assert.equal(await (await fetch(base+env.CICSA_VERIFY_TOKEN)).text(),'1234');
});
test('firma inválida, ausente, JSON incorrecto y exceso de tamaño',async t=>{
  const {post,consultas}=await local(t);
  for (const firma of [false,'incorrecta'])
    assert.equal((await post(lote(cambio([evento('read')])),firma)).status,403);
  assert.equal((await post('{')).status,400);
  assert.equal((await post('x'.repeat(1048577))).status,413);
  assert.deepEqual(consultas,[]);
});
test('ignora chats, contactos, historial, ecos, cuentas y líneas ajenas',async t=>{
  const {post,consultas}=await local(t);
  const e=[evento('read')];
  const datos=lote(cambio([]),cambio(e,'999'),cambio([evento('otro'),evento('read','otro')]),
    ...['history','smb_message_echoes','smb_app_state_sync','account_update'].map(f=>cambio(e,'456',f)));
  datos.entry.push({id:'999',changes:[cambio(e)]});
  assert.equal((await post(datos)).status,200);
  assert.deepEqual(consultas,[]);
});
test('procesa solo envíos existentes en lotes mixtos, aun con reintentos y desorden',async t=>{
  const {post,historial}=await local(t);
  const datos=lote(cambio([evento('sent'),evento('delivered')]),cambio([evento('failed')]));
  datos.entry.push({id:'123',changes:[cambio([evento('read'),evento('sent'),evento('read','wamid.ajeno')])]});
  for(let i=0;i<2;i++) assert.equal((await post(datos)).status,200);
  assert.deepEqual(historial,['sent','delivered','read']);
});
test('solicita reintento sin exponer información y acepta entrega posterior',async t=>{
  const {post,historial}=await local(t);
  const r=await post(lote(cambio([evento('failed'),evento('sent','wamid.error')])));
  assert.equal(r.status,503);
  assert.doesNotMatch(await r.text(),/privado/);
  assert.equal((await post(lote(cambio([evento('failed'),evento('read')])))).status,200);
  assert.deepEqual(historial,['failed','read']);
});
