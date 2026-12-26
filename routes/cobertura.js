// routes/cobertura.js — API de supervisores para coberturas del segundo turno

import express from 'express';
import { gestionarAviso } from '../services/avisos-cobertura.js';
import * as db from '../services/supabase.js';
import * as cobertura from '../services/cobertura.js';
import { estadoLotesSupervisor, guardarLoteSupervisor, cancelarLoteSupervisor } from '../services/lotes-cobertura.js';
import {
  verificarClave, emitirTokenSupervisor, leerTokenSupervisor,
  registrarIntento, limpiarIntentos, DURACION_SUPERVISOR_HORAS
} from '../services/sesion.js';

export const coberturaRouter = express.Router();

// La clave personal solo viaja una vez. La sesión queda firmada y con scope
// propio para que no sirva en la app de reparto.
coberturaRouter.post('/login', async (req, res) => {
  try {
    const numero = String(req.body?.numero_empleado || '').trim();
    const clave = String(req.body?.clave || '').trim();
    const origen = 'cobertura:' + (req.ip || req.headers['x-forwarded-for'] || 'sin_origen');
    const { bloqueado } = registrarIntento(origen);
    if (bloqueado) return res.status(429).json({ error: 'Demasiados intentos. Espera unos minutos.' });
    if (!numero || !clave) return res.status(400).json({ error: 'Escribe tu número de empleado y tu clave.' });

    const supervisor = await db.getSupervisorCoberturaParaLogin(numero);
    const fecha = cobertura.fechaCobertura();
    const vigente = supervisor && supervisor.activo && supervisor.empleados?.activo &&
      supervisor.vigente_desde <= fecha &&
      (!supervisor.vigente_hasta || supervisor.vigente_hasta >= fecha);
    if (!vigente || !(await verificarClave(clave, supervisor.clave_hash))) {
      return res.status(401).json({ error: 'Número o clave incorrectos.' });
    }

    limpiarIntentos(origen);
    const token = emitirTokenSupervisor(supervisor);
    res.json({
      token,
      expires_at: new Date(Date.now() + DURACION_SUPERVISOR_HORAS * 3600 * 1000).toISOString(),
      supervisor: {
        id: supervisor.id,
        numero_empleado: supervisor.empleados.numero_empleado,
        nombre: supervisor.empleados.nombre
      }
    });
  } catch (err) {
    console.error('[Cobertura] Error de acceso:', err);
    res.status(500).json({ error: 'No se pudo verificar el acceso. Intenta de nuevo.' });
  }
});

coberturaRouter.use(async (req, res, next) => {
  try {
    const cabecera = req.headers.authorization || '';
    const token = cabecera.startsWith('Bearer ') ? cabecera.slice(7) : null;
    if (!token) return res.status(401).json({ error: 'Inicia sesión para continuar.', motivo: 'sin_sesion' });
    const datos = leerTokenSupervisor(token);
    if (!datos) return res.status(401).json({ error: 'Sesión inválida.', motivo: 'token_invalido' });
    if (datos.vencido) return res.status(401).json({ error: 'Tu sesión venció.', motivo: 'token_vencido' });

    const supervisor = await db.getSupervisorCobertura(datos.id);
    const fecha = cobertura.fechaCobertura();
    const vigente = supervisor && supervisor.activo && supervisor.empleados?.activo &&
      supervisor.vigente_desde <= fecha &&
      (!supervisor.vigente_hasta || supervisor.vigente_hasta >= fecha);
    if (!vigente) return res.status(401).json({ error: 'Tu autorización ya no está activa.', motivo: 'supervisor_inactivo' });
    if ((datos.v || 1) !== (supervisor.version_sesion || 1)) {
      return res.status(401).json({ error: 'El administrador cerró esta sesión.', motivo: 'sesion_invalidada' });
    }
    req.supervisor = supervisor;
    next();
  } catch (err) {
    console.error('[Cobertura] Error validando sesión:', err);
    res.status(500).json({ error: 'No se pudo validar la sesión.' });
  }
});

coberturaRouter.post('/aviso-cobertura', gestionarAviso(db.supabase,'10129'));

coberturaRouter.get('/lotes', async (req, res) => {
  res.setHeader('Cache-Control', 'no-store');
  try {
    const estado = await estadoLotesSupervisor(req.supervisor.id);
    res.json({ ...estado, supervisor: { numero_empleado: req.supervisor.empleados.numero_empleado, nombre: req.supervisor.empleados.nombre } });
  } catch (err) { res.status(err.status || 500).json({ error: err.status ? err.message : 'No se pudieron actualizar tus pedidos. Intenta de nuevo con conexión.' }); }
});

coberturaRouter.post('/lotes', async (req, res) => {
  try { res.json({ ok: true, solicitud: await guardarLoteSupervisor(req.supervisor.id, req.body || {}) }); }
  catch (err) { res.status(err.status || 500).json({ error: err.message, detalle: err.detalle }); }
});

coberturaRouter.put('/lotes/:id', async (req, res) => {
  try { res.json({ ok: true, solicitud: await guardarLoteSupervisor(req.supervisor.id, req.body || {}, req.params.id) }); }
  catch (err) { res.status(err.status || 500).json({ error: err.message, detalle: err.detalle }); }
});

coberturaRouter.delete('/lotes/:id', async (req, res) => {
  try { res.json({ ok: true, solicitud: await cancelarLoteSupervisor(req.supervisor.id, req.params.id, req.body?.version) }); }
  catch (err) { res.status(err.status || 500).json({ error: err.message, detalle: err.detalle }); }
});

coberturaRouter.get('/estado', async (req, res) => {
  try {
    const estado = await cobertura.estadoSupervisor(req.supervisor.id, req.query.turno);
    res.json({
      ...estado,
      supervisor: {
        id: req.supervisor.id,
        numero_empleado: req.supervisor.empleados.numero_empleado,
        nombre: req.supervisor.empleados.nombre
      }
    });
  } catch (err) {
    console.error('[Cobertura] Error consultando estado:', err);
    res.status(err.status || 500).json({ error: err.status ? err.message : 'No se pudo consultar el menú especial.' });
  }
});

// Búsqueda puntual, nunca descarga la plantilla. El supervisor ya conoce el
// número que captura; la respuesta solo confirma que no se equivocó.
coberturaRouter.get('/empleado/:numero', async (req, res) => {
  try {
    const empleado = await db.getEmpleadoPorNumero(req.params.numero);
    if (!empleado) return res.status(404).json({ error: 'No encontramos ese número en la plantilla activa.' });
    res.json({ empleado: { numero_empleado: empleado.numero_empleado, nombre: empleado.nombre } });
  } catch (err) {
    res.status(500).json({ error: 'No se pudo consultar al empleado.' });
  }
});

coberturaRouter.post('/solicitud', async (req, res) => {
  try {
    const solicitud = await cobertura.guardarSolicitud(req.supervisor.id, req.body || {});
    res.json({ ok: true, solicitud });
  } catch (err) {
    res.status(err.status || 500).json({ error: err.message, motivo: err.motivo, detalle: err.detalle });
  }
});

coberturaRouter.delete('/solicitud', async (req, res) => {
  try {
    await cobertura.cancelarSolicitud(req.supervisor.id, req.query.turno);
    res.json({ ok: true });
  } catch (err) {
    res.status(err.status || 500).json({ error: err.message, motivo: err.motivo });
  }
});

coberturaRouter.post('/bandeja', async (req, res) => {
  res.setHeader('Cache-Control', 'no-store');
  if (String(req.supervisor.empleados.numero_empleado) !== '10129') {
    return res.status(403).json({ error: 'Solo el supervisor #10129 puede revisar estas solicitudes.' });
  }
  const { accion, zona, revisiones } = req.body || {};
  if (!['bandeja', 'aprobar', 'rechazar'].includes(accion) ||
      (accion !== 'bandeja' && (!Array.isArray(revisiones) || !revisiones.length ||
        !revisiones.every(id => typeof id === 'string' && /^[a-f0-9-]{36}$/.test(id))))) {
    return res.status(400).json({ error: 'Revisa tu selección.' });
  }
  try {
    res.json(await db.coberturaB(accion, { zona, revisiones }, req.supervisor.id));
  } catch (err) {
    const e = cobertura.traducirErrorBD(err);
    res.status(e.status).json({ error: e.message, detalle: e.detalle });
  }
});

coberturaRouter.post('/bandeja/visible',async(req,res)=>{
  if (String(req.supervisor.empleados.numero_empleado)!=='10129') return res.sendStatus(403);
  const ids=req.body?.revisiones;
  if (!Array.isArray(ids) || !ids.length || ids.length>500 ||
      !ids.every(id=>typeof id==='string' && /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i.test(id)))
    return res.sendStatus(400);
  const {error}=await db.supabase.rpc('glovis_bandeja_visible',{p_supervisor:req.supervisor.id,p_revisiones:ids});
  res.status(error?503:200).json({ok:!error});
});
