import express from 'express';
import { DateTime } from 'luxon';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { ZONA } from '../services/menu.js';
import { autorizarPanel } from '../services/acceso-panel.js';

const fotoChef = fileURLToPath(new URL('../assets/ensalada-chef.jpg', import.meta.url));
const hoy = () => DateTime.now().setZone(ZONA).toISODate();
const campos = 'id,tipo,titulo,descripcion,tiene_imagen,inicio,fin,destacada,actualizado';
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const fecha = v => typeof v === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(v) && DateTime.fromISO(v).isValid;
const pedidoHtml = readFileSync(new URL('../public/pedido.html', import.meta.url), 'utf8');
const inicioFacebook = pedidoHtml.match(/id="campana-facebook"[^>]*\bdata-inicio="([^"]+)"/)?.[1];
const semanaMs = 7 * 24 * 60 * 60 * 1000;

export function validarPublicacion(body) {
  const { tipo, titulo, descripcion, inicio, fin, activa, destacada, imagen } = body || {};
  if (!['Promoción','Noticia','Nuevo platillo'].includes(tipo) ||
      typeof titulo !== 'string' || !titulo.trim() || titulo.length > 90 ||
      typeof descripcion !== 'string' || descripcion.length > 400 ||
      typeof activa !== 'boolean' || typeof destacada !== 'boolean' ||
      !fecha(inicio) || (fin !== null && (!fecha(fin) || fin < inicio))) return null;
  const datos = { tipo, titulo: titulo.trim(), descripcion: descripcion.trim(), inicio, fin, activa, destacada };
  // Si no se envía la imagen se conserva la anterior. null la retira.
  if (imagen !== undefined) {
    if (imagen !== null && (typeof imagen !== 'string' || imagen.length > 650000 ||
        !/^\/9j\/[A-Za-z0-9+/]+={0,2}$/.test(imagen) ||
        !Buffer.from(imagen,'base64').subarray(-2).equals(Buffer.from([0xff,0xd9])))) return null;
    datos.imagen = imagen;
  }
  return datos;
}

export function publicaciones(db, reloj = Date.now) {
  const router = express.Router();
  const tabla = () => db.from('glovis_publicaciones');
  function vigentes(query) {
    const dia = hoy();
    return query.eq('activa',true).lte('inicio',dia).or('fin.is.null,fin.gte.' + dia);
  }
  const manejar = fn => async (req,res) => {
    res.set('Cache-Control','no-store');
    if (req.params.id && !uuid.test(req.params.id)) return res.sendStatus(404);
    try { await fn(req,res); }
    catch (err) {
      console.error('Publicaciones', err.code);
      res.status(503).json({error:'No se pudo acceder a las publicaciones. Intenta de nuevo.'});
    }
  };
  const lista = admin => manejar(async (req,res) => {
    const consulta = admin ? tabla().select(campos + ',activa,vistas') : vigentes(tabla().select(campos));
    const {data,error} = await consulta.order('destacada',{ascending:false}).order('actualizado',{ascending:false});
    if (error) throw error;
    res.json(data);
  });
  const foto = admin => manejar(async (req,res) => {
    const consulta = tabla().select('imagen').eq('id',req.params.id);
    const {data,error} = await (admin ? consulta : vigentes(consulta)).maybeSingle();
    if (error) throw error;
    if (!data?.imagen) return res.sendStatus(404);
    res.set('X-Content-Type-Options','nosniff');
    if (data.imagen === 'chef') return res.sendFile(fotoChef);
    res.type('image/jpeg').send(Buffer.from(data.imagen,'base64'));
  });
  router.get('/pedido/publicaciones',lista(false));
  router.get('/pedido/publicaciones/:id/foto',foto(false));
  router.post('/pedido/publicaciones/:id/vista',manejar(async (req,res) => {
    const {error} = await db.rpc('glovis_vista_publicacion',{p_id:req.params.id,p_fecha:hoy()});
    if (error) throw error;
    res.sendStatus(204);
  }));
  router.post('/pedido/publicaciones/facebook/clic',manejar(async (req,res) => {
    const origen = req.get('sec-fetch-site');
    if (origen && origen !== 'same-origin') return res.sendStatus(403);
    const ahora = reloj();
    const inicio = Date.parse(inicioFacebook);
    if (!(ahora >= inicio && ahora < inicio + semanaMs)) return res.sendStatus(410);

    const {error} = await db.rpc('glovis_registrar_clic_facebook', {
      p_campana: inicioFacebook,
      p_fecha: DateTime.fromMillis(ahora, {zone: ZONA}).toISODate()
    });
    if (error) throw error;
    res.sendStatus(204);
  }));
  const ruta = '/api/publicaciones';
  router.use(ruta,autorizarPanel,(req,res,next) => {
    if (req.rolPanel !== 'admin') return res.status(403).json({error:'Solo administración.'});
    next();
  });
  router.get(ruta,lista(true));
  router.get(ruta+'/facebook/clics',manejar(async (req,res) => {
    const {data,error} = await db.from('glovis_clics_facebook').select('fecha,clics')
      .eq('campana',inicioFacebook).order('fecha');
    if (error) throw error;
    res.json({ clics: data.reduce((total, dia) => total + Number(dia.clics), 0), por_dia: data });
  }));
  router.get(ruta+'/:id/foto',foto(true));
  router.post([ruta,ruta+'/:id'],express.json({limit:'700kb'}),manejar(async (req,res) => {
    const datos = validarPublicacion(req.body);
    if (!datos) return res.status(400).json({error:'Revisa el texto, las fechas y la imagen.'});
    const {id} = req.params;
    if (id && !DateTime.fromISO(String(req.body.actualizado)).isValid) return res.sendStatus(400);
    datos.actualizado = new Date().toISOString();
    const consulta = id ? tabla().update(datos).eq('id',id).eq('actualizado',req.body.actualizado) : tabla().insert(datos);
    const {data,error} = await consulta.select(campos + ',activa,vistas').maybeSingle();
    if (error) throw error;
    if (!data) return res.status(409).json({error:'La publicación cambió. Actualiza la lista antes de editar.'});
    res.json(data);
  }));
  return router;
}
