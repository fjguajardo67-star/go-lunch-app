import crypto from 'node:crypto';
import '../public/provisional.js';
export const provisional = globalThis.GoLunchProvisional;
export const esAccesoProvisional = n => String(n || '').trim().toUpperCase() === 'PROV01';
const error = mensaje => Object.assign(new Error(mensaje), { status: 400 });
export function nombreCompleto(valor) {
  if (typeof valor !== 'string' || valor.length > 120 || /[\p{Cc}\p{Cf}<>|]/u.test(valor)) {
    throw error('Escribe tu nombre completo, hasta 120 caracteres, sin símbolos de control.');
  }
  const nombre = valor.normalize('NFC').trim().replace(/\s+/g, ' ');
  if (nombre.split(' ').filter(p => /\p{L}/u.test(p)).length < 2) {
    throw error('Escribe tu nombre y apellidos completos.');
  }
  return nombre;
}
function firma(carga) {
  const secreto = process.env.ENTREGA_SESSION_SECRET || process.env.ADMIN_KEY;
  if (!secreto) throw new Error('Falta configurar la firma de acceso provisional.');
  return crypto.createHmac('sha256', secreto).update('pedido-provisional:' + carga).digest('base64url');
}
export function leerProvisional(token) {
  if (typeof token !== 'string' || token.length > 2000) return null;
  const [carga, sello, extra] = token.split('.');
  if (!carga || !sello || extra) return null;
  const esperado = Buffer.from(firma(carga)), recibido = Buffer.from(sello);
  if (esperado.length !== recibido.length || !crypto.timingSafeEqual(esperado, recibido)) return null;
  try {
    const d = JSON.parse(Buffer.from(carga, 'base64url').toString('utf8'));
    if (d.scope !== 'pedido-provisional' || d.exp < Date.now() || !Number.isFinite(d.exp) ||
        !provisional.esNumero(d.numero_empleado) || nombreCompleto(d.nombre) !== d.nombre) return null;
    return { nombre: d.nombre, numero_empleado: d.numero_empleado,
      telefono: 'emp_' + Buffer.from(d.numero_empleado).toString('hex'),
      activo: false, zona_default: null, turno_default: null };
  } catch { return null; }
}
export function identificarProvisional(nombre, anterior) {
  nombre = nombreCompleto(nombre);
  const previo = leerProvisional(anterior);
  if (previo && previo.nombre.toLocaleLowerCase('es') === nombre.toLocaleLowerCase('es')) return { empleado: previo, token: anterior };
  const carga = Buffer.from(JSON.stringify({ scope: 'pedido-provisional', nombre,
    numero_empleado: 'PROV01-' + crypto.randomBytes(16).toString('hex'),
    exp: Date.now() + 7 * 24 * 3600000 })).toString('base64url');
  const token = carga + '.' + firma(carga);
  return { empleado: leerProvisional(token), token };
}

// La fila interna es un snapshot inmutable. No pertenece a la plantilla activa.
// ignoreDuplicates permite reintentar sin sustituir el nombre ni el historial.
export async function conservarProvisional(client, empleado) {
  const { error: fallo } = await client.from('empleados').upsert(empleado,
    { onConflict: 'numero_empleado', ignoreDuplicates: true });
  if (fallo) throw fallo;
}
