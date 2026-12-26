import test from 'node:test';
import assert from 'node:assert/strict';
import express from 'express';
import { autorizarPanel, rolPanel } from '../services/acceso-panel.js';

test('diana usa clave independiente y rutas específicas de menú y cobertura', async t => {
  process.env.DIANA_MENU_KEY = 'menus-qa';
  process.env.ADMIN_KEY = 'admin-qa';
  process.env.SUPABASE_URL = 'http://127.0.0.1:1';
  process.env.SUPABASE_KEY = 'qa';
  const { adminRouter } = await import('../routes/admin.js');
  const { entregaRouter } = await import('../routes/entrega.js');
  const app = express();
  app.use('/api/entrega', entregaRouter);
  app.use('/api', adminRouter);
  app.use('/validar', autorizarPanel, (req,res) => res.json(req.rolPanel));
  const server = app.listen(0,'127.0.0.1');
  await new Promise(resolve => server.once('listening',resolve));
  t.after(() => server.close());
  const pedir = (ruta, method='GET', usuario='diana', clave='menus-qa') =>
    fetch('http://127.0.0.1:'+server.address().port+ruta, { method,
      headers: {'x-admin-key':clave, 'x-panel-user':usuario} });
  assert.equal(rolPanel('menus-qa'), null);
  assert.equal((await pedir('/validar/bitacora-coberturas/2026-12-26')).status,200);
  assert.equal((await pedir('/api/bitacora-coberturas/autorizar','POST')).status,400);
  assert.equal((await pedir('/api/bitacora-coberturas/autorizar','POST','admin','admin-qa')).status,403);
  assert.equal((await pedir('/api/bitacora-coberturas/autorizar','DELETE')).status,403);
  assert.equal((await pedir('/api/bitacora-coberturas/autorizar','POST','diana','admin-qa')).status,401);
  assert.deepEqual(await (await pedir('/api/sesion')).json(), {usuario:'diana', rol:'menus'});
  for (const usuario of ['', 'admin', 'gerente', 'monitoreo'])
    assert.equal((await pedir('/api/sesion','GET',usuario)).status,401);
  assert.equal((await pedir('/api/sesion','GET','diana','admin-qa')).status,401);
  assert.ok([401,403].includes((await pedir('/api/entrega/bitacora')).status));
  for (const ruta of ['/menus-proximos','/menu/2026-12-17','/cobertura/menu?inicio=2026-12-17',
    '/dashboard/2026-12-17','/reportes','/reportes/operacion.xlsx','/reporte-periodo'])
    assert.equal((await pedir('/validar'+ruta)).status,200,ruta);
  for (const ruta of ['/menu','/cobertura/menu','/cobertura/menu/2026-12-17'])
    assert.equal((await pedir('/validar'+ruta,'POST')).status,200,ruta);
  for (const ruta of ['/empleados','/empleados/1/activo','/repartidores/1/clave','/incidencias/regular/1',
    '/entregas-admin','/enviar-menu','/cobertura/extraordinarias','/cobertura/menu/otro','/futura'])
    for (const metodo of ['GET','POST','PATCH','PUT','DELETE'])
      assert.equal((await pedir('/api'+ruta,metodo)).status,403,ruta);
  assert.equal((await pedir('/api/menu','DELETE')).status,403);
  delete process.env.DIANA_MENU_KEY;
  assert.equal((await pedir('/api/sesion')).status,401);
});
