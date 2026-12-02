// Misma leyenda en panel, PDF y Excel; sin inferir fallas por falta de escaneo.
(function (raiz) {
  const TIPOS = Object.freeze({
    no_surtido: 'No surtido por cocina/reparto',
    cancelacion_cliente: 'Cancelado a petición del cliente',
    registro_erroneo: 'Anulado por registro erróneo',
    otro: 'Otro'
  });
  raiz.GoLunchTiposIncidencia = Object.freeze({ TIPOS,
    etiqueta: p => TIPOS[p.no_surtido_clase] || TIPOS.no_surtido
  });
})(globalThis);
