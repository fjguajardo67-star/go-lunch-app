// La solicitud de permiso debe partir del toque del usuario en la app instalada.
window.configurarAviso = async function (enviar) {
  const caja = document.getElementById('aviso-iphone');
  caja.hidden = !enviar;
  if (!enviar) { caja.replaceChildren(); return; }
  const texto = document.createElement('p');
  texto.setAttribute('role','status');
  const boton = document.createElement('button');
  boton.type = 'button';
  boton.className = location.pathname === '/admin.html' ? 'accion' : 'btn sec';
  boton.hidden = true;
  caja.replaceChildren(texto,boton);
  const guia = 'Aviso de la 1:30 p. m. · Solo si hay coberturas pendientes. ';
  if (!navigator.standalone && !matchMedia('(display-mode: standalone)').matches) {
    texto.textContent = guia + 'En iPhone, abre esta página en Safari, toca Compartir → Agregar a inicio y entra desde el ícono para activarlo.';
    return;
  }
  if (!('serviceWorker' in navigator) || !('Notification' in window) || !('PushManager' in window)) {
    texto.textContent = guia + 'Requiere un iPhone con iOS 16.4 o posterior y notificaciones disponibles.';
    return;
  }
  const denegado = 'Revisa Ajustes → Notificaciones en tu iPhone. Permite los avisos y activa Sonidos.';
  let activa = false;
  function pintar() {
    boton.hidden = false;
    boton.textContent = activa ? 'Desactivar aviso' : 'Activar aviso de la 1:30';
    texto.textContent = guia + (activa ? 'Activo en este iPhone. Revisa que Sonidos esté habilitado.' :
      'Actívalo en tu iPhone personal. Sustituirá el aviso del dispositivo anterior.');
  }
  try {
    await navigator.serviceWorker.register('/sw.js');
    const registro = await navigator.serviceWorker.ready;
    let sub = await registro.pushManager.getSubscription();
    const info = await enviar({accion:'consultar',endpoint:sub?.endpoint});
    activa = info.activa;
    pintar();
    boton.onclick = async () => {
      boton.disabled = true;
      try {
        if (!activa) {
          const permiso = await Notification.requestPermission();
          if (permiso !== 'granted') { texto.textContent = denegado; return; }
          const base64 = info.publica.replace(/-/g,'+').replace(/_/g,'/');
          const clave = Uint8Array.from(atob(base64), c => c.charCodeAt(0));
          sub = sub || await registro.pushManager.subscribe({userVisibleOnly:true,applicationServerKey:clave});
        }
        const respuesta = await enviar({accion:activa ? 'desactivar' : 'activar',suscripcion:sub.toJSON()});
        activa = respuesta.activa;
        pintar();
      } catch {
        texto.textContent = Notification.permission === 'denied' ? denegado :
          'No se pudo confirmar el cambio. Revisa tu conexión y vuelve a entrar.';
      } finally { boton.disabled = false; }
    };
  } catch { texto.textContent = guia + 'No se pudo comprobar la activación. Vuelve a entrar con conexión.'; }
};
