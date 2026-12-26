// Roles del panel: la clave de gerente nunca permite editar menús ni empleados.
import { timingSafeEqual } from 'node:crypto';

function coincide(valor, secreto) {
  if (typeof valor !== 'string' || !secreto) return false;
  const a = Buffer.from(valor), b = Buffer.from(secreto);
  return a.length === b.length && timingSafeEqual(a, b);
}

export function rolPanel(clave) {
  if (coincide(clave, process.env.ADMIN_KEY)) return 'admin';
  if (coincide(clave, process.env.GERENTE_KEY)) return 'gerente';
  if (coincide(clave, process.env.MONITOREO_KEY)) return 'monitoreo';
  return null;
}

// Esta clave queda fuera de rolPanel, que también habilita operaciones de reparto.
function accesoMenus(metodo, ruta) {
  if (metodo === 'POST') {
    if (ruta === '/bitacora-coberturas/autorizar' || ruta === '/aviso-cobertura') return true;
    return /^\/(?:menu|cobertura\/menu(?:\/\d{4}-\d{2}-\d{2})?)$/.test(ruta);
  }
  if (metodo !== 'GET') return false;
  if (/^\/bitacora-coberturas\/\d{4}-\d{2}-\d{2}$/.test(ruta)) return true;
  return ['/sesion', '/menus-proximos', '/cobertura/menu', '/reportes',
    '/reportes/operacion.xlsx', '/reportes/facturacion.xlsx', '/reporte-periodo'].includes(ruta)
    || /^\/(?:menu|cobertura\/menu|dashboard|reporte-entregas|resumen-cocina|comidas)\/\d{4}-\d{2}-\d{2}$/.test(ruta);
}

export function autorizarPanel(req, res, next) {
  const rol = rolPanel(req.headers['x-admin-key']);
  const usuario = String(req.headers['x-panel-user'] || '').trim().toLowerCase();
  if (usuario === 'diana') {
    if (rol || !coincide(req.headers['x-admin-key'], process.env.DIANA_MENU_KEY)) {
      return res.status(401).json({ error: 'Usuario o contraseña incorrectos' });
    }
    if (!accesoMenus(req.method, req.path)) {
      return res.status(403).json({ error: 'Acceso limitado a menús, Dashboard y reportes.' });
    }
    req.rolPanel = 'menus';
    req.usuarioPanel = usuario;
    return next();
  }
  if (!rol) return res.status(401).json({ error: 'No autorizado' });
  if ((rol === 'gerente' && (usuario || req.path === '/sesion') && usuario !== 'gerente') ||
      (rol === 'monitoreo' && usuario !== 'monitoreo') ||
      (rol === 'admin' && ['gerente', 'monitoreo'].includes(usuario)) ||
      (rol === 'gerente' && usuario === 'monitoreo')) {
    return res.status(401).json({ error: 'Usuario o contraseña incorrectos' });
  }
  req.rolPanel = rol;
  if (rol !== 'admin' && /^\/entregas-admin(?:\/|$)/i.test(req.path)) {
    return res.status(403).json({ error: 'Solo el administrador puede consultar y confirmar entregas omitidas.' });
  }
  const escritura = !['GET', 'HEAD', 'OPTIONS'].includes(req.method);
  if (rol === 'monitoreo' && escritura) {
    return res.status(403).json({ error: 'Monitoreo es de solo lectura: puedes consultar y descargar reportes, sin modificar registros.' });
  }
  if (rol === 'gerente' && escritura && /^\/(?:empleados|menu|cobertura\/menu)(?:\/|$)/.test(req.path)) {
    return res.status(403).json({ error: 'El gerente puede consultar e imprimir, pero no modificar menús ni empleados.' });
  }
  next();
}
