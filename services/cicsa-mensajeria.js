// Activos de prueba de CICSA Mensajería. Independientes del bot y de producción.
export const prueba = Object.freeze({
  app: '1195980649435089', cuenta: '1493719742851184',
  linea: '1535369169653666', numero: '15556456448'
});

export async function ejecutarPrueba({token, destino, accion}, solicitar = fetch) {
  if (!token || !/^\S+$/.test(token)) throw Error('Falta el identificador temporal de Meta.');
  const api = async (ruta, cuerpo) => {
    let respuesta, datos;
    try {
      respuesta = await solicitar('https://graph.facebook.com/v23.0/' + ruta, {
        method: cuerpo ? 'POST' : 'GET', redirect: 'error',
        headers: {Authorization: 'Bearer ' + token, 'Content-Type': 'application/json'},
        body: cuerpo ? JSON.stringify(cuerpo) : undefined, signal: AbortSignal.timeout(15000)
      });
      datos = await respuesta.json();
    } catch {
      throw Error('Sin confirmación de Meta. Revisa el resultado antes de repetir.');
    }
    if (!respuesta.ok || datos?.error) {
      const codigo = Number(datos?.error?.code);
      if (codigo === 190) throw Error('Identificador inválido o vencido.');
      if (codigo === 131030) throw Error('Destinatario sin verificar en Meta.');
      throw Error('Meta no confirmó la operación. Código ' + (codigo || respuesta.status));
    }
    return datos;
  };
  if (!['consultar','enviar','plantilla'].includes(accion)) throw Error('Acción desconocida.');
  if (accion === 'enviar' && !/^521?\d{10}$/.test(destino || '')) throw Error('Revisa el teléfono de prueba.');
  const lista = await api(prueba.cuenta + '/phone_numbers?fields=id,display_phone_number');
  if (!lista?.data?.some(n => n.id === prueba.linea &&
      n.display_phone_number?.replace(/\D/g,'') === prueba.numero)) {
    throw Error('No se pudo confirmar la línea de prueba de CICSA Mensajería.');
  }
  if (accion === 'consultar') return 'Línea de prueba confirmada por Meta.';
  if (accion === 'plantilla') {
    const creada = await api(prueba.cuenta + '/message_templates', {
      name: 'go_lunch_cobertura_recibida_v1', category: 'UTILITY', language: 'es_MX',
      components: [{type:'BODY', text:'Go Lunch recibió tu solicitud de cobertura con folio {{1}} para el {{2}}. Está pendiente de autorización del supervisor.',
        example:{body_text:[['CE-PRUEBA-001','27 de diciembre']]}}]
    });
    if (!creada?.id) throw Error('Meta no confirmó la creación de la plantilla.');
    return 'Plantilla registrada en la cuenta de prueba. Consulta su estado en Meta.';
  }
  const envio = await api(prueba.linea + '/messages', {
    messaging_product:'whatsapp', to:destino, type:'template',
    template:{name:'hello_world',language:{code:'en_US'}}
  });
  if (!envio?.messages?.[0]?.id) throw Error('Sin confirmación de envío. Comprueba el teléfono antes de repetir.');
  return 'Meta aceptó el mensaje. Confirma la recepción en WhatsApp.';
}
