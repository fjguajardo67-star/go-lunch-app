import test from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { readFileSync } from 'node:fs';
import express from 'express';
import { publicaciones } from '../routes/publicaciones.js';

test('los clics son de la campaña activa y el total solo se consulta como administrador', async () => {
  const pedido = readFileSync(new URL('../public/pedido.html', import.meta.url), 'utf8');
  const inicio = pedido.match(/data-inicio="([^"]+)"/)[1];
  const aperturas = [];
  const datos = [{ fecha: '2026-12-16', clics: 2 }, { fecha: '2026-12-17', clics: 3 }];
  const db = {
    rpc: async (nombre, parametros) => { aperturas.push({ nombre, parametros }); return {}; },
    from: nombre => {
      assert.equal(nombre, 'glovis_clics_facebook');
      return { select: campos => {
        assert.equal(campos, 'fecha,clics');
        return { eq: (campo, valor) => {
          assert.equal(campo, 'campana');
          assert.equal(valor, inicio);
          return { order: async () => ({ data: datos }) };
        } };
      } };
    }
  };
  let ahora = Date.parse(inicio) - 1;
  process.env.ADMIN_KEY = 'admin-contador-pruebas';
  process.env.GERENTE_KEY = 'gerente-contador-pruebas';
  const app = express();
  app.use(publicaciones(db, () => ahora));
  const server = app.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const url = 'http://127.0.0.1:' + server.address().port;
  const clic = headers => fetch(url + '/pedido/publicaciones/facebook/clic', { method: 'POST', headers });
  const leer = headers => fetch(url + '/api/publicaciones/facebook/clics', { headers });
  try {
    assert.equal((await clic()).status, 410);
    ahora += 1;
    assert.equal((await clic({ 'sec-fetch-site': 'cross-site' })).status, 403);
    assert.equal((await clic({ 'sec-fetch-site': 'same-origin' })).status, 204);
    assert.deepEqual(aperturas, [{
      nombre: 'glovis_registrar_clic_facebook',
      parametros: { p_campana: inicio, p_fecha: '2026-12-16' }
    }]);
    ahora += 7 * 24 * 60 * 60 * 1000;
    assert.equal((await clic()).status, 410);
    assert.equal(aperturas.length, 1);

    assert.equal((await leer()).status, 401);
    assert.equal((await leer({ 'x-admin-key': process.env.GERENTE_KEY, 'x-panel-user': 'gerente' })).status, 403);
    const reporte = await leer({ 'x-admin-key': process.env.ADMIN_KEY });
    assert.equal(reporte.status, 200);
    assert.deepEqual(await reporte.json(), { clics: 5, por_dia: datos });
  } finally {
    await new Promise(resolve => server.close(resolve));
    delete process.env.ADMIN_KEY;
    delete process.env.GERENTE_KEY;
  }
});
