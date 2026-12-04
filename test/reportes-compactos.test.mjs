import test from 'node:test';
import assert from 'node:assert/strict';
import {prepararReporteEntregas, prepararAnexoEntregas, htmlReporteEntregas} from '../services/reporte-entregas.js';

test('anexo compacto comparte hoja entre días conservando fecha, filas, totales y leyenda administrativa',()=>{
  const dias=['2026-12-01','2026-12-02'].map((fecha,i)=>prepararReporteEntregas(fecha,[{
    fecha_menu:fecha,tipo:'cobertura',turno:'turno_b',zona:'zona_vdc',folio:'CE-'+fecha,
    empleados:{nombre:'Empleado <prueba> '+i,numero_empleado:'000'+i},opcion_texto:'Platillo completo',
    entregado_en:null,entrega_conciliada_en:fecha+'T20:00:00-06:00',entrega_conciliada_por:'Administrador'
  }]));
  const anexo=prepararAnexoEntregas(dias);
  assert.equal(anexo.paginas.length,1);
  assert.equal(anexo.paginas[0].partes.length,2);
  assert.equal(anexo.paginas[0].partes.flatMap(p=>p.filas).length,2);
  const html=htmlReporteEntregas(anexo);
  for(const fecha of ['01/12/2026','02/12/2026']) assert.ok(html.includes(fecha+' · Total diario entregado: 1 comidas'));
  assert.equal((html.match(/Total diario entregado:/g)||[]).length,2);
  assert.match(html,/Reportada como entregada por el administrador/);
  assert.match(html,/Empleado &lt;prueba&gt;/);
});

test('un día sin entregas conserva su subtotal y pendientes en el anexo',()=>{
  const dia=prepararReporteEntregas('2026-12-01',[{fecha_menu:'2026-12-01',tipo:'regular',entregado_en:null}]);
  const html=htmlReporteEntregas(prepararAnexoEntregas([dia]));
  assert.match(html,/01\/12\/2026 · Total diario entregado: 0 comidas · Pendientes de registro: 1/);
});
