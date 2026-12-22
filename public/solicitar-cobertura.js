const campo = id => document.getElementById(id);
let consulta;
campo('numero').oninput = () => {
  consulta = null;
  campo('solicitud').hidden = true;
  campo('aviso').textContent = campo('estado').textContent = '';
};
async function consultar(event) {
  event.preventDefault();
  const enviar = event.currentTarget.id === 'solicitud';
  if (enviar && !consulta) return;
  const datos = { accion: enviar ? 'solicitar' : 'consultar', numero_empleado: campo('numero').value };
  if (enviar) Object.assign(datos, {
    zona: campo('zona').value, opcion: campo('plato').value,
    revision: consulta.revision, menu_version: consulta.menu_version
  });
  campo('aviso').textContent = '';
  const controles = document.querySelectorAll('button,input,select');
  controles.forEach(c => c.disabled = true);
  try {
    const respuesta = await fetch('/pedido/cobertura', {
      method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify(datos), cache:'no-store'
    });
    const d = await respuesta.json();
    if (!respuesta.ok) throw new Error(d.error);
    consulta = d;
    const zona = d.zona === 'zona_vdc' ? 'ASLA' : 'REFIS';
    campo('estado').textContent = [d.nombre, d.fecha.split('-').reverse().join('/'), d.estado,
      d.platillo && zona + ' · ' + d.platillo].filter(Boolean).join('\n');
    campo('solicitud').hidden = !d.editable;
    campo('zona').value = d.zona || '';
    const select = campo('plato');
    select.options.length = 0;
    select.add(new Option('Elige un platillo', ''));
    d.menu.forEach((texto, i) => { if (texto) select.add(new Option(texto, 'especial_' + (i+1))); });
    select.value = d.platillo && d.menu.includes(d.platillo) ? d.opcion : '';
    campo('enviar').textContent = d.revision ? 'Actualizar solicitud' : 'Enviar al supervisor';
  } catch (e) {
    campo('aviso').textContent = e.message + ' Vuelve a consultar el estado.';
    campo('estado').textContent = '';
    campo('solicitud').hidden = true;
  } finally {
    controles.forEach(c => c.disabled = false);
  }
}
campo('consulta').onsubmit = campo('solicitud').onsubmit = consultar;
