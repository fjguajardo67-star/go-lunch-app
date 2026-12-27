import test from 'node:test';
import assert from 'node:assert/strict';
import {ejecutarPrueba, prueba} from '../services/cicsa-mensajeria.js';
const opciones={token:'ficticio',destino:'5215555555555',accion:'enviar'};
const lista={data:[{id:prueba.linea,display_phone_number:'+1 (555) 645-6448'}]};
const ok=datos=>Response.json(datos);
test('consulta solo la cuenta de prueba',async()=>{
  await ejecutarPrueba({...opciones,accion:'consultar'},(url,op)=>{
    assert.match(url,/1493719742851184\/phone_numbers/);
    assert.equal(op.method,'GET');
    return ok(lista);
  });
});
test('una única llamada de envío con saludo de Meta',async()=>{
  let n=0;
  const resultado=await ejecutarPrueba(opciones,(url,op)=>{
    if(op.method==='GET') return ok(lista);
    n++;
    assert.match(url,/1535369169653666\/messages$/);
    const body=JSON.parse(op.body);
    assert.equal(body.to,opciones.destino);
    assert.equal(body.template.name,'hello_world');
    assert.equal(op.redirect,'error');
    return ok({messages:[{id:'wamid.test'}]});
  });
  assert.equal(n,1);
  assert.match(resultado,/aceptó/);
});
test('rechaza otro número o identificador antes de enviar',async()=>{
  for(const cambio of [{id:'otro'},{display_phone_number:'+1 555 000 0000'}]){
    let n=0;
    await assert.rejects(ejecutarPrueba(opciones,()=>{n++;return ok({data:[{...lista.data[0],...cambio}]});}),/línea/);
    assert.equal(n,1);
  }
});
test('sin credenciales, destino o acción válida no contacta a Meta',async()=>{
  let n=0;
  for(const campo of ['token','destino','accion']) await assert.rejects(ejecutarPrueba({...opciones,[campo]:''},()=>n++));
  assert.equal(n,0);
});
test('creación independiente, sin destinatarios',async()=>{
  await ejecutarPrueba({...opciones,accion:'plantilla'},(url,op)=>{
    if(op.method==='GET') return ok(lista);
    assert.match(url,/1493719742851184\/message_templates$/);
    assert.equal(JSON.parse(op.body).to,undefined);
    return ok({id:'test'});
  });
});
test('respuestas incompletas y errores de Meta no filtran datos ni reintentan',async()=>{
  for(const respuesta of [ok({}),Response.json({error:{code:190,message:'ficticio'}},{status:401}),null]){
    let n=0;
    await assert.rejects(ejecutarPrueba(opciones,(_,op)=>{
      if(op.method==='GET')return ok(lista);
      n++;
      if(!respuesta)throw Error('ficticio');
      return respuesta;
    }),e=>!e.message.includes('ficticio'));
    assert.equal(n,1);
  }
});
