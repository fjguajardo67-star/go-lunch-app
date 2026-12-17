function iniciarPublicaciones(api, fechaComedor, fotoPrivada) {
  const panel = document.getElementById('publicaciones');
  const form = document.getElementById('pub-editor');
  const f = form.elements;
  const estado = document.getElementById('pub-estado');
  const preview = document.getElementById('pub-preview');
  const lista = document.getElementById('pub-lista');
  const clicsFacebook = document.getElementById('pub-facebook-clics');
  let original, imagen, generacion = 0, url;
  panel.hidden = false;
  panel.ontoggle = () => {
    if (!panel.open) return;
    if (form.hidden) cargar();
    api('/api/publicaciones/facebook/clics').then(datos => {
      const dias = datos.por_dia.map(dia => dia.fecha + ' · ' + dia.clics).join(', ');
      clicsFacebook.textContent = 'Clics de la campaña de Facebook: ' + datos.clics + (dias ? ' (' + dias + ')' : '');
    }).catch(() => {
      clicsFacebook.textContent = 'Clics de la campaña de Facebook: dato no disponible.';
    });
  };
  function foto(src) {
    if (url) URL.revokeObjectURL(url);
    url = null;
    preview.hidden = !src;
    if (src) preview.src = src;
    else preview.removeAttribute('src');
  }
  function editar(p) {
    generacion++;
    original = p;
    imagen = undefined;
    form.reset();
    f.guardar.disabled = false;
    foto(null);
    estado.textContent = '';
    for (const campo of ['tipo','titulo','descripcion','inicio','fin']) f[campo].value = p?.[campo] ?? '';
    f.inicio.value ||= fechaComedor();
    if (!p) f.tipo.selectedIndex = 0;
    f.activa.checked = p?.activa ?? true;
    f.destacada.checked = !!p?.destacada;
    form.hidden = false;
    lista.hidden = true;
    document.getElementById('pub-nueva').hidden = true;
    f.titulo.focus();
    if (p?.tiene_imagen) {
      const turno = generacion;
      fotoPrivada(p.id).then(blob => {
        if (turno !== generacion) return;
        foto(null);
        url = URL.createObjectURL(blob);
        preview.src = url;
        preview.hidden = false;
      }).catch(() => { if (turno === generacion) estado.textContent = 'Vista previa no disponible. Se conservará la imagen.'; });
    }
  }
  function cerrar() {
    generacion++;
    foto(null);
    form.hidden = true;
    lista.hidden = false;
    document.getElementById('pub-nueva').hidden = false;
  }
  document.getElementById('pub-nueva').onclick = () => editar(null);
  f.cancelar.onclick = () => { cerrar(); cargar(); };
  f.quitar.onclick = () => {
    generacion++;
    imagen = null;
    foto(null);
    f.archivo.value = '';
    f.guardar.disabled = false;
    estado.textContent = '';
  };
  f.archivo.onchange = async () => {
    const archivo = f.archivo.files[0];
    if (!archivo) return;
    const turno = ++generacion;
    f.guardar.disabled = true;
    estado.textContent = 'Preparando imagen…';
    const objeto = URL.createObjectURL(archivo);
    try {
      if (archivo.size > 12000000 || !['image/jpeg','image/png','image/webp'].includes(archivo.type)) throw Error();
      const img = new Image();
      img.src = objeto;
      await img.decode();
      if (turno !== generacion) return;
      const canvas = document.createElement('canvas');
      const escala = Math.min(1,1200 / Math.max(img.width,img.height));
      canvas.width = Math.max(1,Math.round(img.width*escala));
      canvas.height = Math.max(1,Math.round(img.height*escala));
      const ctx = canvas.getContext('2d');
      ctx.fillStyle = 'white';
      ctx.fillRect(0,0,canvas.width,canvas.height);
      ctx.drawImage(img,0,0,canvas.width,canvas.height);
      let src;
      for (const calidad of [.89,.76,.6,.45]) {
        src = canvas.toDataURL('image/jpeg',calidad);
        if (src.length < 650000) break;
      }
      if (src.length >= 650000 || !src.startsWith('data:image/jpeg;base64,')) throw Error();
      imagen = src.split(',')[1];
      foto(src);
      estado.textContent = '';
    } catch {
      if (turno === generacion) {
        f.archivo.value = '';
        estado.textContent = 'No se cambió la imagen. Usa JPG, PNG o WebP de hasta 12 MB.';
      }
    } finally {
      URL.revokeObjectURL(objeto);
      if (turno === generacion) f.guardar.disabled = false;
    }
  };
  async function cargar(mensaje = '') {
    const turno = ++generacion;
    estado.textContent = 'Consultando publicaciones…';
    try {
      const datos = await api('/api/publicaciones');
      if (turno !== generacion) return;
      lista.replaceChildren();
      const hoy = fechaComedor();
      for (const p of datos) {
        const fila = document.createElement('div');
        const titulo = document.createElement('strong');
        const detalle = document.createElement('p');
        const boton = document.createElement('button');
        titulo.textContent = p.titulo;
        const situacion = !p.activa ? 'Pausada' : p.inicio > hoy ? 'Programada' : p.fin && p.fin < hoy ? 'Vencida' : 'Visible';
        detalle.textContent = [p.tipo,situacion,p.destacada ? 'Destacada' : '',p.inicio + ' / ' + (p.fin || 'Sin vencimiento'),p.vistas + ' vistas'].filter(Boolean).join(' · ');
        boton.textContent = 'Editar';
        boton.className = 'accion';
        boton.onclick = () => editar(p);
        fila.append(titulo,detalle,boton);
        lista.append(fila);
      }
      estado.textContent = mensaje || (datos.length ? '' : 'Aún no hay publicaciones.');
    } catch { estado.textContent = mensaje + ' No se pudo actualizar la lista. Cierra y vuelve a abrir Publicaciones.'; }
  }
  form.onsubmit = async event => {
    event.preventDefault();
    if (f.guardar.disabled) return;
    const datos = { imagen, actualizado:original?.actualizado, tipo:f.tipo.value, titulo:f.titulo.value,
      descripcion:f.descripcion.value, inicio:f.inicio.value, fin:f.fin.value || null,
      activa:f.activa.checked, destacada:f.destacada.checked };
    f.guardar.disabled = f.cancelar.disabled = true;
    estado.textContent = 'Guardando…';
    try {
      await api('/api/publicaciones' + (original ? '/' + original.id : ''),{method:'POST',body:JSON.stringify(datos)});
      cerrar();
      await cargar('Publicación guardada.');
    } catch (e) { estado.textContent = e.message; }
    finally { f.guardar.disabled = f.cancelar.disabled = false; }
  };
}
