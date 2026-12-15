import test from 'node:test';
import assert from 'node:assert/strict';
import express from 'express';
import { publicaciones, validarPublicacion } from '../routes/publicaciones.js';
import { DateTime } from 'luxon';
import { ZONA } from '../services/menu.js';

const base = {tipo:'Noticia',titulo:'Cambios',descripcion:'',inicio:'2026-12-15',fin:null,activa:true,destacada:false};
test('Publicaciones: fechas válidas, sin permitir HTML como foto ni edición de contadores', () => {
  assert.deepEqual(validarPublicacion({...base,vistas:99,id:'otro'}),base);
  for (const cambio of [{titulo:' '},{inicio:'2026-02-29'},{fin:'2026-12-14'},{imagen:'<svg/>'},{activa:'true'}]) {
    assert.equal(validarPublicacion({...base,...cambio}),null);
  }
});

test('Portada filtra también las fotos y reserva lista y cambios para admin', async t => {
  process.env.ADMIN_KEY='prueba-admin';
  process.env.GERENTE_KEY='prueba-gerente';
  process.env.MONITOREO_KEY='prueba-monitoreo';
  const id='cc7889a6-b88b-4f02-8cd6-e23ad1cd8f56';
  const hoy = DateTime.now().setZone(ZONA);
  const filas = [{...base,id,activa:false},{...base,inicio:'2099-01-01'},
    {...base,inicio:'2000-01-01',fin:'2001-01-01'},
    {...base,inicio:hoy.toISODate(),fin:hoy.toISODate()}];
  const db = {from() {
    return {
      data:filas,
      select(){return this;},order(){return this;},
      eq(k,v){this.data=this.data.filter(p=>p[k]===v);return this;},
      lte(k,v){this.data=this.data.filter(p=>p[k]<=v);return this;},
      or(expr){
        assert.equal(expr,'fin.is.null,fin.gte.'+hoy.toISODate());
        this.data=this.data.filter(p=>!p.fin||p.fin>=hoy.toISODate());return this;
      },
      maybeSingle(){return {data:this.data[0]};}
    };
  }};
  const app=express();
  app.use(publicaciones(db));
  const server=app.listen(0,'127.0.0.1');
  t.after(()=>server.close());
  await new Promise(resolve=>server.once('listening',resolve));
  const url='http://127.0.0.1:'+server.address().port;
  assert.deepEqual(await (await fetch(url+'/pedido/publicaciones')).json(),[filas[3]]);
  assert.equal((await fetch(url+'/pedido/publicaciones/'+id+'/foto')).status,404);
  for(const rol of ['admin','gerente','monitoreo']){
    const headers={'x-admin-key':'prueba-'+rol,'x-panel-user':rol};
    const r=await fetch(url+'/api/publicaciones',{headers});
    if(rol==='admin') assert.equal((await r.json()).length,4);
    else {
      assert.equal(r.status,403);
      assert.equal((await fetch(url+'/api/publicaciones',{headers,method:'POST'})).status,403);
    }
  }
});
