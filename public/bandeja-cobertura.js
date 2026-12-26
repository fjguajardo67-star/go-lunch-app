// El servidor valida tanto la identidad de la sesión como cada revisión seleccionada.
let observadorBandeja;
function registrarVisibles(entradas,observador) {
  if (document.hidden) return;
  const visibles=entradas.filter(e=>e.isIntersecting && e.intersectionRatio>=0.5 && e.target.isConnected);
  if (!visibles.length) return;
  const revisiones=visibles.map(e=>e.target.querySelector('.fila').value);
  pedir('/bandeja/visible',{method:'POST',body:JSON.stringify({revisiones})})
    .then(()=>visibles.forEach(e=>observador.unobserve(e.target))).catch(()=>{});
}
async function mostrarBandeja(numero) {
  observadorBandeja?.disconnect();
  if ('IntersectionObserver' in window) observadorBandeja=new IntersectionObserver(registrarVisibles,{threshold:0.5});
  const panel = $('bandeja');
  panel.hidden = String(numero) !== '10129';
  const lista = $('bandeja-lista');
  lista.textContent = '';
  if (panel.hidden) return;
  try {
    const datos = await pedir('/bandeja', {method:'POST', body:JSON.stringify({accion:'bandeja'})});
    if (panel.hidden || !SESION || String(ESTADO.supervisor.numero_empleado) !== '10129') return;
    const autorizados = new Set((datos.folios || []).map(String));
    document.querySelectorAll('[data-editar-folio]').forEach(boton => {
      if (autorizados.has(boton.dataset.editarFolio)) boton.remove();
    });
    lista.textContent = datos.cerrada ? 'Cerrada · ' + datos.filas.length + ' sin autorizar.' :
      datos.filas.length ? '' : 'Sin solicitudes pendientes.';
    if (datos.cerrada) return;
    for (const [zona,titulo] of [['zona_refris','REFIS · 5:30 p. m.'],['zona_vdc','ASLA · 6:00 p. m.']]) {
      const filas = datos.filas.filter(f => f.zona === zona);
      if (!filas.length) continue;
      const grupo = document.createElement('section');
      const conteo = new Map();
      for (const f of filas) conteo.set(f.platillo,(conteo.get(f.platillo) || 0)+1);
      grupo.innerHTML = '<h3>' + titulo + ' · ' + filas.length + '</h3><p>' +
        [...conteo].map(([plato,n]) => n + ' × ' + escapar(plato)).join(' · ') +
        '</p><label><input type="checkbox" class="todas"> Seleccionar disponibles</label>' +
        filas.map(f => '<label><input type="checkbox" value="' + escapar(f.revision) + '" class="fila"> #' +
          escapar(f.numero) + ' · ' + escapar(f.nombre) + '<br>' + escapar(f.platillo) +
          (f.problema ? ' · <strong>' + escapar(f.problema) + '</strong>' : '') + '</label>').join('') +
        '<div class="sesion-acciones"><button class="btn" disabled>Aprobar</button><button class="btn sec danger" disabled>Rechazar</button></div>';
      lista.appendChild(grupo);
      const todas = grupo.querySelector('.todas');
      const checks = [...grupo.querySelectorAll('.fila')];
      checks.forEach(c=>observadorBandeja?.observe(c.closest('label')));
      const [aprobar,rechazar] = grupo.querySelectorAll('button');
      const seleccion = () => filas.filter((f,i) => checks[i].checked);
      grupo.onchange = event => {
        if (event.target === todas) checks.forEach((c,i) => c.checked = todas.checked && !filas[i].problema);
        const elegidas = seleccion();
        todas.checked = elegidas.length > 0 && checks.every((c,i) => c.checked || filas[i].problema);
        aprobar.disabled = !elegidas.length || elegidas.some(f => f.problema);
        rechazar.disabled = !elegidas.length;
        aprobar.textContent = 'Aprobar (' + elegidas.length + ')';
      };
      async function resolver(accion) {
        const revisiones = seleccion().map(f => f.revision);
        if (OCUPADO || !revisiones.length || !confirm(titulo + ' · ¿' +
            (accion === 'aprobar' ? 'Enviar a cocina' : 'Rechazar') + ' ' + revisiones.length + ' solicitud(es)?')) return;
        OCUPADO = true;
        aprobar.disabled = rechazar.disabled = true;
        try {
          const r = await pedir('/bandeja',{method:'POST',body:JSON.stringify({accion,zona,revisiones})});
          aviso('pedidos-aviso',r.folio ? 'Enviado a cocina · ' + r.folio : 'Solicitudes rechazadas · ' + r.total);
        } catch(e) {
          aviso('pedidos-aviso',e.message + ' Revisa el estado actualizado.');
        } finally {
          OCUPADO = false;
          await cargar();
        }
      }
      aprobar.onclick = () => resolver('aprobar');
      rechazar.onclick = () => resolver('rechazar');
    }
  } catch (e) { lista.textContent = 'No se pudo consultar la bandeja. ' + e.message; }
}
