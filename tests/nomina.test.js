// Pruebas de la pre-nómina con la quincena de prueba (PRUEBA Nómina, 16-30 nov 2026, 12 personas inventadas).
// Compara el cálculo actual contra el resultado guardado (horas, días, novedades y la liquidación en pesos de cada persona).
// Si cambias una regla de nómina a propósito, regenera el archivo de datos (ver README.md).
process.env.TZ = 'America/Bogota';
const test = require('node:test'), assert = require('node:assert');
const { cargarApp } = require('./cargar.js');
const fix = require('./datos/nomina_prueba_16-30nov.json');

const app = cargarApp();
function calcular(){
  Object.assign(app.HOR, fix.HOR);
  const datos = JSON.parse(JSON.stringify(fix.datos));
  const per = { desde: new Date(fix.per.desde), hasta: new Date(fix.per.hasta) }; datos.per = per;
  app.PREN.datos = datos;
  return app.prenCalcular(datos, per).map(r => JSON.parse(JSON.stringify(app.prenAFoto(r), (k, v) => /(_por|por_nombre|^por$|user_id|email|soportes|foto_path|token)$/i.test(k) ? undefined : v)));
}
const res = calcular();
const porNombre = Object.fromEntries(res.map(x => [x.r.p.nombre, x]));
const esperado = Object.fromEntries(fix.esperado.map(x => [x.r.p.nombre, x]));

test('salen las mismas 12 personas', () => assert.deepStrictEqual(Object.keys(porNombre).sort(), Object.keys(esperado).sort()));

for(const nombre of Object.keys(esperado)){
  test('liquidación de ' + nombre + ' sin cambios', () => {
    const a = porNombre[nombre], b = esperado[nombre];
    assert.ok(a, 'no salió en el cálculo');
    for(const k of Object.keys(b.L)) assert.deepStrictEqual(a.L[k], b.L[k], 'cambió L.' + k);
    for(const k of Object.keys(b.r)) if(k !== 'det' && k !== 'p') assert.deepStrictEqual(a.r[k], b.r[k], 'cambió ' + k);
    assert.deepStrictEqual(a.r.det, b.r.det, 'cambió el detalle por día');
  });
}

// Reglas puntuales (sirven de explicación y fallan con un mensaje claro).
const L = n => porNombre[n].L;
test('el neto de la quincena cuadra con la pantalla ($12.634.960)', () => {
  assert.strictEqual(Math.round(res.reduce((t, x) => t + x.L.neto, 0)), 12634960);
});
test('cada colilla cuadra: devengado − deducciones = neto', () => {
  res.forEach(x => assert.ok(Math.abs(x.L.devengado - x.L.deducido - x.L.neto) < 1, x.r.p.nombre));
});
test('nadie queda con neto negativo', () => res.forEach(x => assert.ok(x.L.neto >= 0, x.r.p.nombre)));
