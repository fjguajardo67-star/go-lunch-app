(() => {
  const portada = document.getElementById('v-id');
  const espacio = document.getElementById('novedades');
  const vistas = new Set();
  let actual = 0, lista = [], version = 0;
  const observador = 'IntersectionObserver' in window && new IntersectionObserver(entradas => {
    for (const e of entradas) {
      if (e.intersectionRatio < .5 || document.hidden || !espacio.contains(e.target)) continue;
      const id = e.target.dataset.id;
      if (vistas.has(id) || location.search.includes('prueba')) continue;
      vistas.add(id);
      fetch('/pedido/publicaciones/' + id + '/vista',{method:'POST'}).catch(() => {});
    }
  }, {threshold:.5});

  function mostrar() {
    if (observador) observador.disconnect();
    const p = lista[actual];
    espacio.hidden = !p;
    portada.classList.toggle('con-novedades', Boolean(p));
    const contenido = document.getElementById('novedad-actual');
    contenido.replaceChildren();
    if (!p) return;
    const nav = document.getElementById('novedad-nav');
    nav.hidden = lista.length < 2;
    document.getElementById('novedad-pos').textContent = (actual+1) + ' de ' + lista.length;
    const articulo = document.createElement('article');
    articulo.dataset.id = p.id;
    function texto() {
      for (const [tag,valor] of [['small',p.tipo],['h2',p.titulo],['p',descripcion]]) {
        if (!valor) continue;
        const el = document.createElement(tag);
        el.textContent = valor;
        articulo.append(el);
      }
    }
    // Solo enlaces conocidos en la última línea de una noticia.
    const facebook = 'https://www.facebook.com/people/CICSA-Comedores-Industriales-de-Cuauhtemoc/61595850953830/';
    const enlaceAnterior = 'https://www.facebook.com/share/1Ff9LxkSij/?mibextid=wwXIfr';
    const lineas = p.descripcion.trim().split(/\r?\n/);
    const rutaCobertura = '/solicitar-cobertura.html';
    const cobertura = p.tipo === 'Noticia' && lineas.at(-1) === rutaCobertura;
    const descripcion = cobertura ? lineas.slice(0,-1).join('\n').trim() : p.descripcion;
    function accesoCobertura() {
      const enlace = document.createElement('a');
      enlace.className = 'novedad-cobertura';
      enlace.href = rutaCobertura;
      enlace.textContent = 'Solicitar cobertura';
      return enlace;
    }
    if (p.tipo === 'Noticia' && [facebook, enlaceAnterior].includes(lineas.at(-1))) {
      articulo.className = 'noticia-facebook';
      if (p.tiene_imagen) {
        const logos = new Image();
        logos.alt = 'Grupo CICSA y Alefer';
        logos.onerror = () => logos.remove();
        logos.src = '/pedido/publicaciones/' + p.id + '/foto';
        articulo.append(logos);
      }
      const titulo = document.createElement('h2');
      titulo.textContent = p.titulo;
      const mensaje = document.createElement('p');
      mensaje.textContent = lineas.slice(0,-1).join('\n').trim();
      const enlace = document.createElement('a');
      enlace.href = facebook;
      enlace.target = '_blank';
      enlace.rel = 'noopener noreferrer';
      enlace.textContent = 'Ver en Facebook ↗';
      articulo.append(titulo, mensaje, enlace);
    } else if (p.tiene_imagen) {
      const boton = document.createElement('button');
      boton.className = 'novedad-foto';
      const img = new Image();
      img.alt = p.tipo + ' · ' + p.titulo + '. ' + descripcion;
      img.onerror = () => { boton.remove(); texto(); };
      img.src = '/pedido/publicaciones/' + p.id + '/foto';
      boton.append(img);
      boton.onclick = () => {
        const detalle = document.getElementById('novedad-detalle');
        detalle.querySelector('img').src = img.src;
        detalle.querySelector('h2').textContent = p.titulo;
        detalle.querySelector('p').textContent = descripcion;
        detalle.querySelector('.novedad-cobertura')?.remove();
        if (cobertura) detalle.append(accesoCobertura());
        detalle.showModal();
      };
      articulo.append(boton);
    } else texto();
    if (cobertura) articulo.append(accesoCobertura());
    contenido.append(articulo);
    if (observador) observador.observe(articulo);
  }
  function avanzar(paso) {
    if (lista.length < 2) return;
    actual = (actual + paso + lista.length) % lista.length;
    mostrar();
  }
  document.getElementById('novedad-ant').onclick = () => avanzar(-1);
  document.getElementById('novedad-sig').onclick = () => avanzar(1);
  let punto;
  espacio.addEventListener('touchstart',e => { punto = e.touches[0]; },{passive:true});
  espacio.addEventListener('touchend',e => {
    if (!punto) return;
    const dx = punto.clientX - e.changedTouches[0].clientX;
    if (Math.abs(dx) > Math.max(50,Math.abs(punto.clientY-e.changedTouches[0].clientY))) avanzar(Math.sign(dx));
    punto = null;
  });
  async function cargar() {
    const turno = ++version;
    try {
      const r = await fetch('/pedido/publicaciones',{cache:'no-store'});
      const datos = r.ok ? await r.json() : [];
      if (turno !== version || !Array.isArray(datos)) return;
      if (JSON.stringify(lista) === JSON.stringify(datos)) return;
      lista = datos;
    } catch {
      if (turno !== version) return;
      lista = [];
    }
    actual = 0;
    document.getElementById('novedad-detalle').close();
    mostrar();
  }
  cargar();
  document.addEventListener('visibilitychange',() => { if (!document.hidden) cargar(); });
  setInterval(() => { if (!document.hidden && (portada.classList.contains('activa') || document.getElementById('v-cerrado')?.classList.contains('activa'))) cargar(); }, 300000);
})();
