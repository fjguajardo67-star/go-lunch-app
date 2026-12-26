import { randomBytes } from 'node:crypto';
import { DateTime } from 'luxon';
import * as db from '../services/supabase.js';
import { traducirErrorBD } from '../services/cobertura.js';

const dia = fecha => typeof fecha==='string' && /^\d{4}-\d\d-\d\d$/.test(fecha) && DateTime.fromISO(fecha).isValid;
const uuid = valor => typeof valor==='string' && /^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i.test(valor);
const diana = req => req.rolPanel==='menus' && req.usuarioPanel==='diana';

export function montarBitacora(router) {
  router.get('/bitacora-coberturas/:fecha',async(req,res)=>{
    if (!diana(req) && req.rolPanel!=='admin') return res.sendStatus(403);
    res.set('Cache-Control','no-store');
    if (!dia(req.params.fecha)) return res.sendStatus(400);
    const {data,error}=await db.supabase.rpc('glovis_bitacora_b',{p_fecha:req.params.fecha});
    if (error) return res.status(503).json({error:'No se pudo consultar la bitácora.'});
    res.json(data);
  });

  router.post('/bitacora-coberturas/autorizar',async(req,res)=>{
    if (!diana(req)) return res.sendStatus(403);
    const {fecha,zona,items,motivo,idempotencia,menu_version}=req.body || {};
    const hora=zona==='zona_vdc'?'18:00':zona==='zona_refris'?'17:30':null;
    if (!dia(fecha) || !hora || !uuid(idempotencia) || typeof menu_version!=='string' ||
        !DateTime.fromISO(menu_version).isValid || !Array.isArray(items) || !items.length ||
        !items.every(f=>typeof f?.numero_empleado==='string' && /^\d{1,20}$/.test(f.numero_empleado) &&
        ['especial_1','especial_2','especial_3'].includes(f.opcion_id) && (f.revision==null || uuid(f.revision)))) {
      return res.status(400).json({error:'Revisa la fecha, zona, números y platillos.'});
    }
    if (typeof motivo!=='string' || motivo.trim().length<5 || motivo.trim().length>500)
      return res.status(400).json({error:'Indica un motivo de 5 a 500 caracteres.'});
    try {
      const s=await db.guardarExtraordinariaCobertura({
        fecha,zona,turno:'turno_b',autorizado_por:'diana',responsable_numero:'10129',
        items:items.map(({numero_empleado,opcion_id,revision})=>({numero_empleado,opcion_id,revision})),
        motivo:motivo.trim(),idempotencia,menu_version,
        entrega_programada_en:DateTime.fromISO(fecha+'T'+hora,{zone:'America/Mexico_City'}).toISO(),
        folio:'CE-X-'+fecha.replaceAll('-','')+'-'+randomBytes(4).toString('hex').toUpperCase()
      });
      res.json({folio:s.folio,total:s.total_porciones});
    } catch(err) {
      const errores={
        ventana_diana:'Solo desde las 2:00 p. m. y antes de la entrega de hoy.',
        entrega_extraordinaria_invalida:'Terminó el horario de esta zona.',
        revision_diana:'Ya existe una solicitud o cambió la selección. Revisa la bitácora antes de continuar.',
        idempotencia_extraordinaria_invalida:'Actualiza la bitácora y comprueba el folio antes de reintentar.'
      };
      if (Object.hasOwn(errores,err.message)) return res.status(409).json({error:errores[err.message]});
      const e=traducirErrorBD(err);
      res.status(e.status).json({error:e.message,detalle:e.detalle});
    }
  });
}
