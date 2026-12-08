import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import express from 'express';
import ExcelJS from 'exceljs';
import { Settings } from 'luxon';
import { identificarProvisional, leerProvisional, nombreCompleto, provisional, coincideRegistrado, identidadProvisional, exigirNuevoIngreso } from '../services/provisional.js';
import '../public/etiqueta-entrega.js';

const ana={nombres:'Ana María',apellido_paterno:'López',apellido_materno:''};
const juan={nombres:'Juan',apellido_paterno:'Pérez',apellido_materno:'López'};
process.env.ADMIN_KEY = 'solo-pruebas-locales';
test('valida nombre completo, firma independiente, identidad por persona y reintento estable', () => {
  for (const nombre of ['', 'Pedro', '  ', '<script> Ana', 'Ana\nLopez', 'a'.repeat(121)]) assert.throws(() => nombreCompleto(nombre));
  assert.equal(nombreCompleto('  Ana   María López  '), 'Ana María López');
  const a = identificarProvisional(ana);
  const b = identificarProvisional(juan, a.token);
  assert.notEqual(a.empleado.numero_empleado, b.empleado.numero_empleado);
  assert.equal(identificarProvisional(ana, a.token).token, a.token);
  assert.equal(identificarProvisional({...ana,nombres:'ANA MARÍA',apellido_paterno:'LÓPEZ'}, a.token).token, a.token);
  assert.equal(leerProvisional(a.token + 'x'), null);
  assert.equal(leerProvisional('x.y'), null);
  assert.equal(provisional.numero(a.empleado), '—');
  assert.match(provisional.nombre(a.empleado), /Ana María López · Autorizado por el supervisor 10129/);
  assert.equal(provisional.nombre({nombre:'Empleado normal',numero_empleado:'0011'}), 'Empleado normal');
});

test('API real: dos personas, reintento, consulta, corte, QR e impresos sin altas activas', async () => {
  const empleados = [], pedidos = [];
  let fallaCatalogo=false;
  const fecha='2026-12-09', menu={fecha,fija_a:'Omelet',fija_b:'Frijoles',fija_c:'Pollo',var_1:'Res',var_2:'Pescado',var_3:'Ensalada'};
  Settings.now=()=>Date.parse('2026-12-08T18:00:00Z');
  const db=http.createServer(async(req,res)=>{
    const u=new URL(req.url,'http://local'),tabla=u.pathname.split('/').at(-1);
    if(fallaCatalogo && tabla==='empleados' && req.method==='GET'){res.statusCode=500;res.setHeader('Content-Type','application/json');res.end(JSON.stringify({message:'Fallo simulado'}));return;}
    let datos=[];
    if(tabla==='menus') datos=[menu];
    if(tabla==='empleados') datos=empleados;
    if(tabla==='pedidos') datos=pedidos;
    let texto='';for await(const chunk of req)texto+=chunk;
    if(req.method==='POST'){
      const v=JSON.parse(texto);
      if(tabla==='empleados'){
        if(!empleados.some(e=>e.numero_empleado===v.numero_empleado))empleados.push(v);
        datos=[];
      }else if(tabla==='pedidos'){
        let p=pedidos.find(p=>p.empleado_telefono===v.empleado_telefono && p.fecha_menu===v.fecha_menu);
        if(p)Object.assign(p,v);else{p={id:pedidos.length+1,...v};pedidos.push(p);}datos=p;
      }else if(tabla==='accesos')datos=[];
      else throw Error('Tabla inesperada '+tabla);
    }else{
      for(const [k,v]of u.searchParams)if(v.startsWith('eq.'))datos=datos.filter(d=>String(d[k])===v.slice(3));
      if(tabla==='pedidos')datos=datos.map(p=>({...p,empleados:empleados.find(e=>e.telefono===p.empleado_telefono)}));
      if(req.headers.accept?.includes('vnd.pgrst.object'))datos=datos[0]||null;
    }
    res.setHeader('Content-Type','application/json');res.end(JSON.stringify(datos));
  });
  await new Promise(r=>db.listen(0,'127.0.0.1',r));
  process.env.SUPABASE_URL=`http://127.0.0.1:${db.address().port}`;process.env.SUPABASE_KEY='qa';
  const {pedidoRouter}=await import('../routes/pedido.js');
  const storage=await import('../services/supabase.js');
  const {htmlEtiquetas}=await import('../services/cocina.js');
  const {prepararReporteEntregas,htmlReporteEntregas}=await import('../services/reporte-entregas.js');
  const {crearExcelOperacion}=await import('../services/reporte-operacion-excel.js');
  const {crearExcelFacturacion}=await import('../services/reporte-facturacion-excel.js');
  const {construirDashboard}=await import('../services/dashboard.js');
  const app=express();app.use(express.json());app.use('/pedido',pedidoRouter);
  const s=app.listen(0,'127.0.0.1');await new Promise(r=>s.once('listening',r));
  const url=`http://127.0.0.1:${s.address().port}`;
  const post=async(path,body)=>{const r=await fetch(url+'/pedido'+path,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)});return {status:r.status,...await r.json()};};
  try {
    assert.equal((await post('/identificar',{numero_empleado:'PROV01'})).status,400);
    fallaCatalogo=true;
    assert.equal((await post('/identificar',{numero_empleado:'PROV01',...ana})).status,500);
    assert.equal(empleados.length,0);
    fallaCatalogo=false;
    const a=await post('/identificar',{numero_empleado:'prov01',...ana});
    const b=await post('/identificar',{numero_empleado:'PROV01',...juan});
    assert.equal(a.status,200);assert.equal(empleados.length,0);
    const entrada={numero_empleado:'PROV01',opcion_id:'fija_a',zona:'zona_refris',turno:'turno_a',fecha_esperada:fecha};
    assert.equal((await post('',entrada)).status,404);
    assert.equal((await post('',{...entrada,token_provisional:a.token_provisional,fecha_esperada:'2026-12-08'})).status,409);
    assert.equal((await post('',{...entrada,token_provisional:a.token_provisional,zona:'inventada'})).status,400);
    assert.equal(empleados.length,0);
    const pa=await post('',{...entrada,token_provisional:a.token_provisional,nombre_completo:'No cambiar nombre'});
    const pb=await post('',{...entrada,token_provisional:b.token_provisional});
    assert.equal(pa.status,200);assert.equal(pb.status,200);assert.notEqual(pa.pedido.id,pb.pedido.id);
    assert.equal((await post('',{...entrada,token_provisional:a.token_provisional,opcion_id:'var_1'})).pedido.id,pa.pedido.id);
    assert.equal(pedidos.length,2);assert.ok(empleados.every(e=>e.activo===false));
    assert.equal(empleados[0].nombre,'Ana María López');
    const reingreso=await post('/identificar',{numero_empleado:'PROV01',...ana,token_provisional:a.token_provisional});
    assert.equal(reingreso.pedido_actual.opcion_id,'var_1');
    assert.equal((await post('/identificar',{numero_empleado:empleados[0].numero_empleado})).status,404);
    assert.deepEqual(await storage.listEmpleados(),[]);
    await assert.rejects(storage.setEmpleadoActivo(empleados[0].telefono,true),/identidad provisional/);
    await assert.rejects(storage.upsertEmpleado({...empleados[0],nombre:'Cambiar'}),/PROV01/);
    const comidas=pedidos.map(p=>({...p,tipo:'regular',entregado_en:fecha+'T16:00:00Z',empleados:empleados.find(e=>e.telefono===p.empleado_telefono)}));
    const qr=comidas.map(p=>GoLunchEtiqueta.crear(p));assert.notEqual(qr[0],qr[1]);
    const lista=comidas.map(p=>({...p,numero_empleado:p.empleados.numero_empleado}));
    assert.equal(GoLunchEtiqueta.resolver(qr[0],lista,fecha,['zona_refris']).pedido.id,pa.pedido.id);
    const etiquetas=htmlEtiquetas({fecha,pedidos:comidas,ancho:200,alto:62,modo:'rollo'});
    assert.match(etiquetas,/Ana María López/);assert.match(etiquetas,/Autorizado por el supervisor 10129/);
    assert.doesNotMatch(etiquetas,/Empleado #PROV01-/);
    const reporte=prepararReporteEntregas(fecha,comidas),html=htmlReporteEntregas(reporte);
    assert.equal(reporte.entregado.total,2);assert.match(html,/Autorizado por el supervisor 10129/);assert.doesNotMatch(html,/PROV01-/);
    for(const archivo of [await crearExcelOperacion(fecha,fecha,comidas),await crearExcelFacturacion(fecha,fecha,118,comidas)]){
      const wb=new ExcelJS.Workbook();await wb.xlsx.load(archivo.buffer);
      const detalle=wb.getWorksheet('Entregas')||wb.getWorksheet('Auditoria_Detalle');
      assert.equal(detalle.getCell('B10').value,'—');assert.match(detalle.getCell('C10').value,/Ana María López.*Autorizado por el supervisor 10129/);
    }
    const dashboard=construirDashboard({fecha,empleados:[],pedidos:comidas});
    assert.equal(dashboard.resumen.activos,0);assert.equal(dashboard.resumen.total_comidas,2);assert.equal(dashboard.resumen.entregados,2);
    assert.match(dashboard.filas[0].nombre,/Autorizado por el supervisor 10129/);
    // Alta posterior al ingreso: el token anterior no elude la comprobación del POST.
    const invertida={nombres:'López Martínez',apellido_paterno:'Ana María',apellido_materno:''};
    const previaInvertida=await post('/identificar',{numero_empleado:'PROV01',...invertida});
    assert.equal(previaInvertida.status,200);
    empleados.push({numero_empleado:'101',telefono:'emp_313031',nombre:'LÓPEZ MARTÍNEZ, ANA SOFÍA',activo:true});
    for(const respuesta of [
      await post('/identificar',{numero_empleado:'PROV01',...invertida}),
      await post('',{...entrada,token_provisional:previaInvertida.token_provisional})
    ]) {
      assert.equal(respuesta.status,409);
      assert.match(respuesta.error,/Revisa tus datos y vuelve a intentar/);
      assert.equal(respuesta.token_provisional,undefined);
    }
    assert.equal(empleados.length,3); // Dos identidades anteriores y el alta real: ninguna nueva.
    assert.equal(pedidos.length,2);
    const bloqueado=await post('',{...entrada,token_provisional:a.token_provisional});
    assert.equal(bloqueado.status,409);assert.match(bloqueado.error,/catálogo/);
    assert.equal((await post('/identificar',{numero_empleado:'PROV01',...ana})).status,409);
    assert.equal((await post('/identificar',{numero_empleado:'101'})).status,200);
    assert.equal(pedidos.length,2);
    Settings.now=()=>Date.parse('2026-12-09T04:00:00Z');
    assert.equal((await post('',{...entrada,token_provisional:a.token_provisional})).status,409);
    assert.equal(pedidos.length,2);
  }finally{Settings.now=()=>Date.now();await new Promise(r=>s.close(r));await new Promise(r=>db.close(r));}
});

test('bloquea campos invertidos sin alterar la identidad ni confundir coincidencias parciales',()=>{
  const catalogo=[{nombre:'HERNÁNDEZ CORIA, JUAN CARLOS',numero_empleado:'4642'},
    {nombre:'DE LOS SANTOS TAPIA, CÉSAR IVÁN',numero_empleado:'200'}];
  for (const identidad of [
    {nombres:'Hernandez',apellido_paterno:'Juan'},
    {nombres:'  HERNÁNDEZ   CORIA ',apellido_paterno:' juan   Carlos ',apellido_materno:''},
    {nombres:'De los Santos Tapia',apellido_paterno:'Cesar Ivan'}
  ]) {
    const copia=structuredClone(identidad);
    assert.throws(()=>exigirNuevoIngreso(identidad,catalogo),e=>e.status===409 && e.motivo==='revisar_datos_provisional' && /Revisa tus datos/.test(e.message));
    assert.deepEqual(identidad,copia);
  }
  for (const identidad of [
    {nombres:'Coria',apellido_paterno:'Juan'},
    {nombres:'Hernandez',apellido_paterno:'Juanito'},
    {nombres:'Hernan',apellido_paterno:'Juan'},
    {nombres:'Lucía',apellido_paterno:'Montes'}
  ]) assert.doesNotThrow(()=>exigirNuevoIngreso(identidad,catalogo));
  for(const nombre of ['JOHNY ORTIZ SOSA','ORTIZ SOSA JOHNY'])
    assert.throws(()=>exigirNuevoIngreso({nombres:'Ortiz',apellido_paterno:'Johny'},[{nombre,numero_empleado:'11096'}]),/Revisa tus datos/);
});

test('primer nombre y paterno: acentos, espacios, segundo nombre distinto y sin confundir materno',()=>{
  const catalogo=[{nombre:'LÓPEZ PÉREZ, ANA SOFÍA',numero_empleado:'101',activo:false}];
  assert.equal(coincideRegistrado(ana,catalogo),true);
  assert.equal(coincideRegistrado({...ana,nombres:'  ana   MARÍA  ',apellido_paterno:'lopez'},catalogo),true);
  assert.equal(coincideRegistrado({...ana,apellido_paterno:'Pérez'},catalogo),false);
  assert.equal(coincideRegistrado({...ana,nombres:'Anabel'},catalogo),false);
  assert.equal(coincideRegistrado({...ana,apellido_paterno:'Lop'},catalogo),false);
  assert.equal(coincideRegistrado({nombres:'Juan',apellido_paterno:'Pena'},[{nombre:'PEÑA LÓPEZ, JUAN'}]),false);
  assert.equal(coincideRegistrado(ana,[{nombre:'LÓPEZ PÉREZ, ANA',numero_empleado:'PROV01-'+'a'.repeat(32)}]),false);
  assert.equal(coincideRegistrado({nombres:'César',apellido_paterno:'De los Santos'},[{nombre:'DE LOS SANTOS TAPIA, CESAR IVAN'}]),true);
  for(const nombre of ['CISNEROS SANCHEZ DAVID ANTONIO','David Antonio Cisneros Sanchez'])
    assert.equal(coincideRegistrado({nombres:'David',apellido_paterno:'Cisneros'},[{nombre}]),true);
  assert.equal(coincideRegistrado({nombres:'Johny',apellido_paterno:'Ortiz'},[{nombre:'JOHNY ORTIZ SOSA'}]),true);
  assert.throws(()=>identidadProvisional({nombres:'Ana',apellido_paterno:''}));
  assert.throws(()=>identidadProvisional({nombres:'Ana',apellido_paterno:'Lopez, Perez'}));
});
