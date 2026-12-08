// Identidad visible separada de la referencia que usa el QR.
(() => {
  const leyenda = 'Autorizado por el supervisor 10129';
  const esNumero = n => /^PROV01-[0-9a-f]{32}$/i.test(String(n || ''));
  const es = p => esNumero(p?.empleados?.numero_empleado ?? p?.numero_empleado);
  const nombre = p => p?.empleados?.nombre ?? p?.nombre ?? '';
  globalThis.GoLunchProvisional = Object.freeze({ leyenda, esNumero, es,
    numero: p => es(p) ? '—' : String(p?.empleados?.numero_empleado ?? p?.numero_empleado ?? ''),
    nombre: p => es(p) ? `${nombre(p)} · ${leyenda}` : nombre(p)
  });
})();
