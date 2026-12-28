// Canal independiente. No importa el bot, pedidos ni el cliente de envío.
import express from 'express';
import { createHmac, timingSafeEqual } from 'node:crypto';

const anteriores = new Map([
  ['sent', ['enviado']],
  ['failed', ['enviado', 'sent']],
  ['delivered', ['enviado', 'sent', 'failed']],
  ['read', ['enviado', 'sent', 'failed', 'delivered']]
]);

function iguales(a, b) {
  if (typeof a !== 'string') return false;
  const x = Buffer.from(a), y = Buffer.from(b);
  return x.length === y.length && timingSafeEqual(x, y);
}

const lista = valor => Array.isArray(valor) ? valor : [];

async function procesar(datos, cuenta, linea, db) {
  if (datos?.object !== 'whatsapp_business_account') return;
  for (const entrada of lista(datos.entry)) {
    if (entrada?.id !== cuenta) continue;
    for (const cambio of lista(entrada.changes)) {
      const valor = cambio?.value;
      if (cambio?.field !== 'messages' || valor?.messaging_product !== 'whatsapp' ||
          valor.metadata?.phone_number_id !== linea) continue;
      for (const evento of lista(valor.statuses)) {
        const { id, status } = evento ?? {};
        if (typeof id !== 'string' || !/^wamid\.[A-Za-z0-9+/=_-]{1,512}$/.test(id) ||
            !anteriores.has(status)) continue;
        // Una sola operación condicional evita duplicados y retrocesos entre instancias.
        const { error } = await db.from('envios')
          .update({ estado: status, actualizado_en: new Date().toISOString() })
          .eq('message_id', id).in('estado', anteriores.get(status));
        if (error) throw new Error('No se guardó el estado');
      }
    }
  }
}

export function montarEstados(app, db, env = process.env) {
  if (env.CICSA_ESTADOS_ENABLED !== 'on') return;
  // Fallar antes de habilitar simultáneamente el bot de pedidos.
  if (env.WHATSAPP_ENABLED === 'on') throw new Error('No combinar el bot con CICSA Estados');
  const { CICSA_APP_SECRET: secreto, CICSA_VERIFY_TOKEN: clave,
    CICSA_WABA_ID: cuenta, CICSA_PHONE_ID: linea } = env;
  if (![secreto, clave].every(v => typeof v === 'string' && /^\S{16,}$/.test(v)) ||
      secreto === clave || ![cuenta, linea].every(v => /^\d+$/.test(v))) {
    throw new Error('Configuración incompleta de CICSA Estados');
  }

  const ruta = '/webhook/cicsa-estados';
  app.get(ruta, (req, res) => {
    const q = req.query, reto = q['hub.challenge'];
    res.set('Cache-Control', 'no-store');
    if (q['hub.mode'] !== 'subscribe' || !iguales(q['hub.verify_token'], clave) ||
        typeof reto !== 'string' || !reto.length) return res.sendStatus(403);
    return res.type('text/plain').send(reto);
  });

  const raw = express.raw({ type: 'application/json', limit: '1mb', inflate: false });
  app.post(ruta, raw, async (req, res) => {
    if (!Buffer.isBuffer(req.body)) return res.sendStatus(415);
    const firma = 'sha256=' + createHmac('sha256', secreto).update(req.body).digest('hex');
    if (!iguales(req.get('X-Hub-Signature-256'), firma)) return res.sendStatus(403);
    let datos;
    try { datos = JSON.parse(req.body.toString('utf8')); }
    catch { return res.sendStatus(400); }
    try {
      await procesar(datos, cuenta, linea, db);
      return res.sendStatus(200);
    } catch {
      return res.sendStatus(503);
    }
  }, (err, req, res, next) => {
    // Evitar que el controlador general registre el cuerpo del mensaje.
    res.sendStatus([413, 415].includes(err.status) ? err.status : 400);
  });
}
