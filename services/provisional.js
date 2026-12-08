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
// Comparación exacta de palabras, sin diferencias de acentos, espacios o caja.
// Ñ sigue siendo una letra distinta de N.
export const normalizarNombre = valor => String(valor || '').normalize('NFC').toLocaleLowerCase('es')
  .replace(/[áéíóúü]/g, c => ({á:'a',é:'e',í:'i',ó:'o',ú:'u',ü:'u'})[c])
  .trim().replace(/\s+/g, ' ');
export function identidadProvisional(entrada) {
  if (!entrada || typeof entrada !== 'object') throw error('Completa nombre(s), apellido paterno y apellido materno, si lo tienes.');
  const parte = (valor, obligatorio) => {
    if (typeof valor !== 'string' || valor.length > 80 || /[\p{Cc}\p{Cf}<>|,0-9]/u.test(valor)) throw error('Escribe los nombres y apellidos en sus campos, sin números ni comas.');
    const texto = valor.normalize('NFC').trim().replace(/\s+/g, ' ');
    if ((obligatorio || texto) && !/\p{L}/u.test(texto)) throw error('Completa nombre(s) y apellido paterno.');
    return texto;
  };
  const identidad = { nombres: parte(entrada.nombres, true), apellido_paterno: parte(entrada.apellido_paterno, true),
    apellido_materno: parte(entrada.apellido_materno ?? '', false) };
  return { ...identidad, nombre: nombreCompleto(Object.values(identidad).filter(Boolean).join(' ')) };
}
const particulas = new Set(['de','del','la','las','los','san','santa']);
function gruposApellido(texto) {
  const palabras = normalizarNombre(texto).split(' ').filter(Boolean), grupos = [];
  for (let i=0; i<palabras.length; i++) {
    const grupo=[palabras[i]];
    while (particulas.has(palabras[i]) && i+1<palabras.length) grupo.push(palabras[++i]);
    grupos.push(grupo.join(' '));
  }
  return grupos;
}
export function coincideRegistrado(identidad, catalogo) {
  const primero = normalizarNombre(identidad.nombres).split(' ')[0];
  const paterno = normalizarNombre(identidad.apellido_paterno);
  return catalogo.some(emp => {
    if (provisional.esNumero(emp.numero_empleado)) return false;
    const partes = String(emp.nombre || '').split(',');
    if (partes.length === 2) {
      return gruposApellido(partes[0])[0] === paterno && normalizarNombre(partes[1]).split(' ')[0] === primero;
    }
    // Catálogo histórico: hay nombres tanto «Apellidos Nombres» como
    // «Nombres Apellidos». Ante una coincidencia posible, exigir el número real.
    const grupos = gruposApellido(emp.nombre);
    if (grupos.length < 2) return false;
    const apellidoPrimero = grupos[0] === paterno && grupos[grupos.length === 2 ? 1 : 2]?.split(' ')[0] === primero;
    const nombrePrimero = normalizarNombre(emp.nombre).split(' ')[0] === primero &&
      grupos[grupos.length === 2 ? 1 : grupos.length-2] === paterno;
    return apellidoPrimero || nombrePrimero;
  });
}
export function exigirNuevoIngreso(identidad, catalogo) {
  // Comprueba el intercambio sin corregir ni guardar la identidad capturada.
  // También admite ambos apellidos en Nombre(s) y varios nombres en Paterno.
  const invertida = { nombres: identidad.apellido_paterno,
    apellido_paterno: gruposApellido(identidad.nombres)[0] || '' };
  if (coincideRegistrado(invertida, catalogo)) {
    throw Object.assign(new Error('Revisa tus datos y vuelve a intentar. Escribe tu nombre en «Nombre(s)» y tus apellidos en los campos correspondientes. Si ya estás registrado, usa tu número de empleado.'),
      {status:409, motivo:'revisar_datos_provisional'});
  }
  if (coincideRegistrado(identidad, catalogo)) {
    throw Object.assign(new Error('El primer nombre y apellido paterno coinciden con el catálogo de empleados. Ingresa con tu número de empleado. Si es otra persona con el mismo nombre, contacta al supervisor.'),
      {status:409, motivo:'empleado_ya_registrado'});
  }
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
        !provisional.esNumero(d.numero_empleado) || identidadProvisional(d.identidad).nombre !== d.nombre) return null;
    return { nombre: d.nombre, identidad: d.identidad, numero_empleado: d.numero_empleado,
      telefono: 'emp_' + Buffer.from(d.numero_empleado).toString('hex'),
      activo: false, zona_default: null, turno_default: null };
  } catch { return null; }
}
export function identificarProvisional(entrada, anterior) {
  const identidad = identidadProvisional(entrada), nombre = identidad.nombre;
  const previo = leerProvisional(anterior);
  if (previo && ['nombres','apellido_paterno','apellido_materno'].every(k => normalizarNombre(previo.identidad[k]) === normalizarNombre(identidad[k]))) return { empleado: previo, token: anterior };
  const carga = Buffer.from(JSON.stringify({ scope: 'pedido-provisional', nombre, identidad,
    numero_empleado: 'PROV01-' + crypto.randomBytes(16).toString('hex'),
    exp: Date.now() + 7 * 24 * 3600000 })).toString('base64url');
  const token = carga + '.' + firma(carga);
  return { empleado: leerProvisional(token), token };
}

// La fila interna es un snapshot inmutable. No pertenece a la plantilla activa.
// ignoreDuplicates permite reintentar sin sustituir el nombre ni el historial.
export async function conservarProvisional(client, empleado) {
  const { identidad, ...registro } = empleado;
  const { error: fallo } = await client.from('empleados').upsert(registro,
    { onConflict: 'numero_empleado', ignoreDuplicates: true });
  if (fallo) throw fallo;
}
