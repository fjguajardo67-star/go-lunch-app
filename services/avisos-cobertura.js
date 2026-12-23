import { randomUUID } from 'node:crypto';
import { DateTime } from 'luxon';
import webpush from 'web-push';

const origen = 'https://glovis.cicsacomedores.com.mx';
const tabla = 'glovis_push_avisos';
const zona = 'America/Mexico_City';

async function leer(query) {
  const { data, error } = await query;
  if (error) throw error;
  return data;
}

async function claves(db) {
  const obtener = () => leer(db.from('glovis_push_claves').select('publica,privada').eq('id',1).maybeSingle());
  const existentes = await obtener();
  if (existentes) return existentes;
  const { publicKey: publica, privateKey: privada } = webpush.generateVAPIDKeys();
  const { error } = await db.from('glovis_push_claves').insert({id:1, publica, privada});
  if (error?.code === '23505') return obtener();
  if (error) throw error;
  return {publica,privada};
}

export function suscripcionApple(s) {
  if (typeof s?.endpoint !== 'string' || s.endpoint.length > 2048 ||
      !/^https:\/\/(?:[a-z0-9-]+\.)+push\.apple\.com\/[A-Za-z0-9_=-]+(?:\/[A-Za-z0-9_=-]+)*$/.test(s.endpoint)) return null;
  const {auth,p256dh} = s.keys || {};
  if (typeof auth !== 'string' || typeof p256dh !== 'string' ||
      !/^[\w-]{22}$/.test(auth) || !/^[\w-]{87}$/.test(p256dh) ||
      Buffer.from(p256dh,'base64url')[0] !== 4) return null;
  return {endpoint:s.endpoint,keys:{auth,p256dh}};
}

export function gestionarAviso(db,perfil) {
  return async (req,res) => {
    res.set('Cache-Control','no-store');
    const supervisor = req.supervisor;
    const autorizado = perfil === '10129' ? String(supervisor?.empleados?.numero_empleado) === '10129'
      : perfil === 'diana' && req.rolPanel === 'menus' && req.usuarioPanel === 'diana';
    if (!autorizado) return res.sendStatus(403);
    try {
      const {accion, suscripcion} = req.body || {};
      if (accion === 'consultar') {
        const {publica} = await claves(db);
        const actual = await leer(db.from(tabla).select('suscripcion,supervisor_id,version_sesion').eq('perfil',perfil).maybeSingle());
        const activa = !!actual?.suscripcion && actual.suscripcion.endpoint === req.body.endpoint &&
          (!supervisor || (String(actual.supervisor_id) === String(supervisor.id) &&
            actual.version_sesion === (supervisor.version_sesion || 1)));
        return res.json({publica,activa});
      }
      const datos = suscripcionApple(suscripcion);
      if (!datos) return res.status(400).json({error:'Suscripción de iPhone no válida.'});
      if (accion === 'activar') {
        await leer(db.from(tabla).upsert({
          perfil, suscripcion:datos, instalacion:randomUUID(),
          supervisor_id:supervisor?.id ?? null, version_sesion:supervisor ? supervisor.version_sesion || 1 : null,
          actualizado:new Date().toISOString()
        },{onConflict:'perfil',defaultToNull:false}));
      } else if (accion === 'desactivar') {
        await leer(db.from(tabla).update({suscripcion:null}).eq('perfil',perfil).eq('suscripcion->>endpoint',datos.endpoint));
      } else return res.sendStatus(400);
      res.json({activa:accion==='activar'});
    } catch {
      res.status(503).json({error:'No se pudo configurar el aviso. Intenta de nuevo.'});
    }
  };
}

export async function procesarAvisos(db, ahora=DateTime.now(), enviar=webpush.sendNotification.bind(webpush)) {
  const local = ahora.setZone(zona);
  if (local.hour !== 13 || local.minute !== 30) return;
  const filas = await leer(db.rpc('glovis_reservar_alertas'));
  if (!filas.length) return;
  const {publica,privada} = await claves(db);
  await Promise.all(filas.map(async ({destino,dispositivo,datos}) => {
    const diana = destino === 'diana';
    const payload = JSON.stringify({
      panel:diana, fecha:local.toISODate(),
      mensaje:diana ? 'Hay coberturas pendientes de autorización. Revisa el Dashboard.' :
        'Revisa y autoriza las coberturas pendientes antes de las 2:00 p. m.'
    });
    let cambio = {resultado:'aceptado'};
    try {
      if (!suscripcionApple(datos) || (diana && !process.env.DIANA_MENU_KEY)) throw new Error();
      await enviar(datos,payload,{
        TTL:60,urgency:'high',timeout:10000,
        vapidDetails:{subject:origen,publicKey:publica,privateKey:privada}
      });
    } catch (e) {
      cambio = {resultado:'error'};
      if ([404,410].includes(e.statusCode)) cambio.suscripcion = null;
      console.warn('[Avisos] Envío no aceptado',e.statusCode || 'sin respuesta');
    }
    await leer(db.from(tabla).update(cambio).eq('instalacion',dispositivo));
  }));
}

export function iniciarAvisos(db) {
  const ejecutar = () => procesarAvisos(db).catch(() => console.error('[Avisos] Error al revisar coberturas.'));
  ejecutar();
  setInterval(ejecutar,10000).unref();
}
