import {readFileSync} from 'node:fs';
import vm from 'node:vm';
import test from 'node:test';
import assert from 'node:assert/strict';
import ExcelJS from 'exceljs';
import {crearExcelFacturacion} from '../services/reporte-facturacion-excel.js';
import {crearExcelOperacion} from '../services/reporte-operacion-excel.js';
import {prepararReporteEntregas,htmlReporteEntregas} from '../services/reporte-entregas.js';
import {construirReporte} from '../services/reportes.js';
import {resumirPedidosCocina} from '../services/seleccion-cocina.js';
import {prepararChecklistReparto} from '../services/checklist-reparto.js';
import {seleccionarSolicitudesCobertura} from '../services/impresos-cobertura.js';
process.env.SUPABASE_URL='http://127.0.0.1:1';process.env.SUPABASE_KEY='prueba-local';
const {htmlEtiquetas}=await import('../services/cocina.js');
import {etiquetaIncidencia,entregada} from '../services/incidencias.js';
const fecha='2026-11-08';
const base={id:159,tipo:'regular',fecha_menu:fecha,opcion_texto:'Especial',turno:'turno_a',zona:'zona_refris',empleados:{nombre:'Persona de prueba',numero_empleado:'11020'},entregado_en:null,entrega_conciliada_en:'2026-11-17T19:53:51.830708Z',entrega_conciliada_por:'Admin prueba',entrega_conciliacion_motivo:'Confirmación anterior conservada'};
const filas=Object.keys(GoLunchTiposIncidencia.TIPOS).map((clase,i)=>({...base,id:i+1,no_surtido_clase:clase,no_surtido_en:'2026-12-01T19:00:00Z',no_surtido_por:'admin',no_surtido_motivo:clase==='registro_erroneo'?'Anulado por registro erróneo: día sin servicio':'Motivo documentado de prueba'}));
test('categorías salen de entregas y cargos; PDF y Excel muestran la leyenda correcta',async()=>{
 for(const p of filas)assert.equal(entregada(p),false);
 const r=construirReporte(fecha,fecha,filas);assert.equal(r.no_surtidos,filas.length);assert.equal(r.entrega.no_entregados,0);assert.equal(r.rating_elegibles,0);
 const d=prepararReporteEntregas(fecha,filas);assert.equal(d.entregado.total,0);assert.equal(d.pendientes,0);
 const html=htmlReporteEntregas(d);for(const p of filas)assert.ok(html.includes(etiquetaIncidencia(p)));
 const f=await crearExcelFacturacion(fecha,fecha,118,filas);const wb=new ExcelJS.Workbook();await wb.xlsx.load(f.buffer);
 const audit=wb.getWorksheet('Auditoria_Detalle');for(let i=0;i<filas.length;i++){assert.equal(audit.getCell('O'+(10+i)).value,0);assert.ok(audit.getCell('J'+(10+i)).value.includes(etiquetaIncidencia(filas[i])));assert.ok(audit.getCell('L'+(10+i)).value);}
 const op=await crearExcelOperacion(fecha,fecha,filas);const wo=new ExcelJS.Workbook();await wo.xlsx.load(op.buffer);const inc=wo.getWorksheet('Incidencias_Sin_Cargo');
 assert.equal(inc.getCell('L9').value,'Tipo de incidencia');for(let i=0;i<filas.length;i++)assert.equal(inc.getCell('L'+(10+i)).value,etiquetaIncidencia(filas[i]));
});
test('producción excluye comidas sin cargo sin alterar el historial de solicitudes',()=>{
 const pedidos=[base,...filas];assert.equal(resumirPedidosCocina(fecha,pedidos).total,1);
 const checklist=prepararChecklistReparto(fecha,pedidos);assert.equal(checklist.total,1);
 const seleccion=seleccionarSolicitudesCobertura([{id:1,estado:'confirmada',items:pedidos,total_porciones:4}]);assert.equal(seleccion[0].total_porciones,1);assert.equal(pedidos.length,filas.length+1);
 const etiquetas=htmlEtiquetas({fecha,pedidos:filas,modo:'rollo'});assert.doesNotMatch(etiquetas,/Persona de prueba/);
});

test('scripts completos del panel y del pedido siguen siendo JavaScript válido',()=>{
 for(const nombre of ['admin','pedido','entrega'])for(const m of readFileSync(new URL('../public/'+nombre+'.html',import.meta.url),'utf8').matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/g))new vm.Script(m[1]);
});
