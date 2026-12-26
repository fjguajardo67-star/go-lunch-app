window.iniciarBitacora = function (api, esDiana, hoy) {
  const panel = document.getElementById('registro-b');
  const caja = document.getElementById('registro-b-contenido');
  const fecha = document.getElementById('db-fecha');
  const zonas = {zona_refris:'REFIS',zona_vdc:'ASLA'};
  const limites = {zona_refris:'17:30',zona_vdc:'18:00'};
  const avisos = {reservado:'En proceso',aceptado:'Aceptado por Apple',error:'Error de envío'};
  const reloj = new Intl.DateTimeFormat('es-MX',{timeZone:'America/Mexico_City',hourCycle:'h23',hour:'2-digit',minute:'2-digit',second:'2-digit'});
  const hora = marca => marca ? reloj.format(new Date(marca)) : '—';
  const esc = valor => {
    const nodo = document.createElement('span');
    nodo.textContent = String(valor ?? '');
    return nodo.innerHTML;
  };
  const buscar = selector => caja.querySelector(selector);
  let turno = 0, zona = '', datos, ocupado = false;
  panel.hidden = false;
  function pintar() {
    const filas = datos.filas.filter(f=>!zona || f.zona===zona);
    const ahora = datos.ahora.slice(11,16);
    const permite = esDiana && datos.fecha===datos.ahora.slice(0,10) && zona && ahora>='14:00' && ahora<limites[zona] && datos.menu;
    const avisados = ['10129','diana'].map(perfil=>{
      const aviso=datos.avisos.find(a=>a.perfil===perfil);
      return (perfil==='10129'?'Gerardo':'Diana')+' · '+(aviso ? (avisos[aviso.resultado] || 'Sin confirmar')+' '+hora(aviso.registrado) : 'Sin registro');
    });
    const conteo = new Map();
    for (const f of filas) conteo.set(f.estado,(conteo.get(f.estado)||0)+1);
    const opciones=Object.entries(zonas).map(([id,n])=>'<option value="'+id+'">'+n+' · '+limites[id]+'</option>').join('');
    caja.innerHTML = '<div class="row-fin"><label>Zona<select id="bc-zona"><option value="">Ambas zonas</option>'+opciones+'</select></label>'+
      '<button type="button" class="accion sec" id="bc-hoy">Hoy</button><button type="button" class="accion sec" id="bc-recargar">Actualizar bitácora</button></div>'+
      '<p><b>'+datos.fecha.split('-').reverse().join('/')+'</b> · Hora local del comedor · '+ahora+'</p>'+
      '<p>'+([...conteo].map(([k,n])=>esc(k)+' · '+n).join(' &nbsp; | &nbsp; ')||'Sin registros en esta selección.')+'</p>'+
      '<p><b>Avisos de la 1:30 p. m. · Ambas zonas</b><br>'+avisados.join(' · ')+'</p>'+
      '<p>“En pantalla” indica la primera vez que la fila fue visible para #10129. No confirma lectura. La aceptación de Apple tampoco confirma que sonó el teléfono. El guion indica que falta el dato o no aplica.</p>'+
      (filas.length ? '<div class="bc-tabla" tabindex="0" role="region" aria-label="Historial de coberturas"><table><thead><tr>'+
      ['Empleado','Zona y platillo','Solicitud recibida','En bandeja','En pantalla','Estado y hora','Autorización o rechazo'].map(t=>'<th scope="col">'+t+'</th>').join('')+
      '</tr></thead><tbody>'+filas.map(f=>{
        const elegir=permite && f.estado==='Vencida' && f.vigente;
        const decision=f.decision && f.origen==='Solicitud' && f.actor==='diana'?'Venció 14:00 · ':'';
        return '<tr><th scope="row">'+(elegir?'<label><input type="checkbox" class="bc-pick" value="'+f.revision+'"> Incluir</label><br>':'')+
          '#'+esc(f.numero)+'<br>'+esc(f.nombre)+'</th><td>'+zonas[f.zona]+' · '+esc(f.origen)+'<br>'+esc(f.platillo)+'</td><td>'+hora(f.solicitud)+'</td><td>'+hora(f.bandeja)+'</td><td>'+hora(f.visible)+'</td>'+
          '<td>'+decision+'<b>'+esc(f.estado)+'</b> '+(f.estado==='Vencida'?'14:00':hora(f.accion))+
          (f.estado==='Vencida' && !f.vigente?'<br>Revisar menú o empleado':'')+'</td><td>'+esc(f.actor==='diana'?'Diana Ibarra':f.actor || '—')+
          (f.decision && f.decision!==f.accion?' · '+hora(f.decision):'')+'<br>'+esc(f.folio)+'<br>'+esc(f.motivo)+'</td></tr>';
      }).join('')+'</tbody></table></div>':'')+
      (esDiana ? '<h3>Autorización extraordinaria</h3><p>Selecciona una zona de hoy. Desde las 14:00 y hasta antes de la entrega, marca solicitudes vencidas o agrega comidas que no se registraron. Recibe #10129.</p>':'')+
      (permite ? '<div id="bc-extra"><div id="bc-manuales"></div><button type="button" class="accion sec" id="bc-agregar">Agregar comida sin registro</button>'+
       '<label>Motivo obligatorio<textarea id="bc-motivo" required minlength="5" maxlength="500" rows="2"></textarea></label>'+
       '<button type="button" class="accion" id="bc-enviar">Autorizar y enviar a cocina</button></div>':'')+
      '<p role="status" id="bc-estado"></p>';
    buscar('#bc-zona').value=zona;
    buscar('#bc-zona').onchange=e=>{zona=e.target.value; pintar();};
    buscar('#bc-recargar').onclick=()=>cargar();
    buscar('#bc-hoy').onclick=()=>{fecha.value=hoy();fecha.dispatchEvent(new Event('change'));};
    if (!permite) return;
    const contenedor=buscar('#bc-manuales');
    function agregar() {
      const fila=document.createElement('div');
      fila.className='row-fin';
      fila.innerHTML='<label>Número de empleado<input type="text" inputmode="numeric" maxlength="20"></label>'+
        '<label>Platillo<select><option value="">Elegir</option>'+datos.menu.opciones.map((o,i)=>'<option value="especial_'+(i+1)+'">'+esc(o)+'</option>').join('')+'</select></label>'+
        '<button class="accion sec" type="button">Quitar</button>';
      fila.querySelector('button').onclick=()=>fila.remove();
      contenedor.append(fila);
      fila.querySelector('input').focus();
    }
    buscar('#bc-agregar').onclick=agregar;
    let intento, huella;
    buscar('#bc-enviar').onclick=async()=>{
      if (ocupado) return;
      const estado=buscar('#bc-estado');
      const items=Array.from(caja.querySelectorAll('.bc-pick:checked'),c=>{
        const f=filas.find(f=>f.revision===c.value);
        return {numero_empleado:f.numero,opcion_id:f.opcion,revision:f.revision};
      });
      for(const fila of contenedor.children) items.push({numero_empleado:fila.querySelector('input').value.trim(),opcion_id:fila.querySelector('select').value});
      const motivo=buscar('#bc-motivo').value.trim();
      if (!items.length || items.some(f=>!/^\d+$/.test(f.numero_empleado) || !f.opcion_id)) {estado.textContent='Completa el número y platillo de cada comida.';return;}
      if (new Set(items.map(f=>f.numero_empleado)).size!==items.length) {estado.textContent='Hay números repetidos.';return;}
      if (motivo.length<5) {estado.textContent='Escribe un motivo de al menos cinco caracteres.';return;}
      if (fecha.value!==datos.fecha || !confirm('¿Enviar '+items.length+' comida(s) a cocina para '+zonas[zona]+' a las '+limites[zona]+'? Recibe #10129.')) return;
      const solicitud={fecha:datos.fecha,zona,items,motivo,menu_version:datos.menu.version};
      if (huella!==JSON.stringify(solicitud)) {huella=JSON.stringify(solicitud);intento=crypto.randomUUID();}
      ocupado=true;
      const controles=[fecha,...caja.querySelectorAll('button,input,textarea,select')];
      controles.forEach(c=>c.disabled=true);
      try {
        const r=await api('/api/bitacora-coberturas/autorizar',{method:'POST',body:JSON.stringify({...solicitud,idempotencia:intento})});
        ocupado=false;
        await cargar('Enviado a cocina · '+r.folio+' · '+r.total+' comida(s).');
      } catch(e) {estado.textContent=e.message+' '+(e.detalle||'');}
      finally {ocupado=false;controles.forEach(c=>c.disabled=false);}
    };
  }
  async function cargar(aviso='') {
    if (!panel.open || ocupado) return;
    const n=++turno;
    caja.textContent=aviso+' Consultando…';
    if (!fecha.value) {caja.textContent='Selecciona una fecha de servicio.';return;}
    try {
      const d=await api('/api/bitacora-coberturas/'+fecha.value,{cache:'no-store'});
      if(n!==turno || d.fecha!==fecha.value) return;
      datos=d;
      pintar();
      buscar('#bc-estado').textContent=aviso;
    } catch(e) {if(n===turno) caja.textContent=aviso+' '+e.message;}
  }
  window.actualizarBitacora=()=>cargar();
  panel.ontoggle=()=>{if(panel.open) cargar();};
  fecha.addEventListener('change',()=>cargar());
};
