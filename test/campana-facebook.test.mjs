import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';

const pedido = readFileSync(new URL('../public/pedido.html', import.meta.url), 'utf8');
const fechas = readFileSync(new URL('../public/fechas-comedor.js', import.meta.url), 'utf8');
const novedades = readFileSync(new URL('../public/novedades.js', import.meta.url), 'utf8');
const inicio = Date.parse(pedido.match(/data-inicio="([^"]+)"/)[1]);
const fin = inicio + 7 * 24 * 60 * 60 * 1000;
const script = pedido.match(/<script id="campana-facebook-script">([\s\S]*?)<\/script>/)[1];

function abrir(ahora, preferencias = new Map(), search = '') {
  const acciones = {};
  const capturar = nombre => ({ addEventListener: (_, handler) => { acciones[nombre] = handler; } });
  const pantalla = { hidden: true, dataset: { inicio: new Date(inicio).toISOString() },
    querySelector: () => capturar('facebook') };
  const sandbox = {
    URLSearchParams,
    location: { search },
    document: {
      getElementById: id => id === 'campana-facebook' ? pantalla : capturar(id),
      querySelector: () => null
    },
    localStorage: {
      getItem: clave => preferencias.get(clave),
      setItem: (clave, valor) => preferencias.set(clave, valor)
    },
    Date: class extends Date { static now() { return ahora; } },
    setTimeout: (callback, ms) => { acciones.vencer = callback; acciones.espera = ms; }
  };
  runInNewContext(fechas + '\n' + script, sandbox);
  return { pantalla, acciones };
}

test('la campaña se abre durante siete días y respeta el modo de prueba', () => {
  assert.equal(abrir(inicio - 1).pantalla.hidden, true);
  assert.equal(abrir(inicio, new Map(), '?prueba=cliente').pantalla.hidden, true);
  const visita = abrir(inicio);
  assert.equal(visita.pantalla.hidden, false);
  assert.equal(visita.acciones.espera, fin - inicio);
  visita.acciones.vencer();
  assert.equal(visita.pantalla.hidden, true);
  assert.equal(abrir(fin).pantalla.hidden, true);
  assert.equal(abrir(inicio, null).pantalla.hidden, true);
});

test('continuar o seguir en Facebook omite el resto de la campaña', () => {
  for (const opcion of ['campana-continuar', 'facebook']) {
    const preferencias = new Map();
    const visita = abrir(inicio, preferencias);
    visita.acciones[opcion]();
    assert.equal(visita.pantalla.hidden, true);
    assert.equal(abrir(fin - 1, preferencias).pantalla.hidden, true);
  }
});

test('recordar vuelve a mostrar la invitación al cambiar de día en el comedor', () => {
  const ahora = inicio + 60_000;
  const medianoche = new Date(ahora);
  medianoche.setUTCHours(30, 0, 0, 0);
  const preferencias = new Map();
  const visita = abrir(ahora, preferencias);
  visita.acciones['campana-recordar']();
  assert.equal(visita.pantalla.hidden, true);
  assert.equal(abrir(medianoche.getTime() - 1, preferencias).pantalla.hidden, true);
  assert.equal(abrir(medianoche.getTime(), preferencias).pantalla.hidden, false);
});

test('la campaña y la noticia de abajo apuntan a la página pública de CICSA', () => {
  const enlace = pedido.match(/href="(https:\/\/www\.facebook\.com\/people\/[^"]+)"/)[1];
  assert(novedades.includes(enlace));
  assert(pedido.indexOf('id="novedades"') > pedido.indexOf('id="num"'));
});
