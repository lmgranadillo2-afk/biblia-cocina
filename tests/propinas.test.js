// Pruebas de las reglas de propinas (decisiones de Miguel, 21 dic 2026). Datos inventados.
process.env.TZ = 'America/Bogota';
const test = require('node:test'), assert = require('node:assert');
const ExcelJS = require('exceljs');
const { cargarApp } = require('./cargar.js');
const app = cargarApp();
app.cargarScript = async () => {};           // la app baja ExcelJS de internet; aquí ya está instalado
app.__ctx.ExcelJS = ExcelJS;

const PER = { id: 'per1', location_id: 'loc1', desde: '2026-11-24', hasta: '2026-12-07', total: 10000000, pct: 90, fijos: [{ nombre: 'Dirección', valor: 200000 }], horas_fijas: [], ingreso_dias: 15, estado: 'abierto' };
const dias = () => app.propDias(PER);
const persona = (id, nombre, extra = {}) => ({ id, nombre, doc: '', area: 'Servicio', ingreso: null, dias: Object.fromEntries(dias().map(d => [d, 7])), tipo: {}, ...extra });
const calc = (horas, marcas = [], cobros = [], p = PER) => app.propCalcular(p, horas, marcas, cobros);
const fila = (c, id) => c.filas.find(f => f.id === id);
const plano = x => JSON.parse(JSON.stringify(x));   // los objetos de la caja vienen de otro contexto

// ---------- Reparto ----------
test('valor por hora = (total × % − montos fijos) ÷ horas', () => {
  const c = calc([persona('a', 'Ana'), persona('b', 'Beto')]);
  assert.strictEqual(c.repartir, 9000000);
  assert.strictEqual(c.bolsa, 8800000);
  assert.strictEqual(c.th, 196);                       // 2 personas × 14 días × 7 h
  assert.strictEqual(Math.round(c.vh), Math.round(8800000 / 196));
  assert.strictEqual(fila(c, 'a').pagar, Math.round(98 * 8800000 / 196));
});

test('ingreso nuevo: sus primeros 15 días van al 50 %', () => {
  const c = calc([persona('a', 'Ana', { ingreso: '2026-11-20' })]);
  const f = fila(c, 'a');
  assert.strictEqual(f.th, 11 * 3.5 + 3 * 7);          // entró el 20 nov: hasta el 4 dic al 50 %, del 5 al 7 dic completo
  assert.ok(f.nuevo);
});

test('días antes de la fecha de ingreso no cuentan (ej. días como extra)', () => {
  const c = calc([persona('l', 'Lili', { ingreso: '2026-12-04' })]);
  const f = fila(c, 'l');
  assert.strictEqual(f.th, 4 * 7 / 2);                 // solo 4–7 dic, y al 50 %
  assert.ok(f.celdas.filter(x => x.iso < '2026-12-04').every(x => x.v === 0 && x.antes && x.tipo === 'ANTES'));
});

test('no participa: 0 horas en todo el período', () => {
  const c = calc([persona('a', 'Ana'), persona('m', 'Mau')], [{ personal_id: 'm', fecha: null, motivo: 'Renuncia sin anticipación' }]);
  assert.strictEqual(fila(c, 'm').th, 0);
  assert.ok(fila(c, 'm').fuera);
  assert.strictEqual(c.th, 98);
});

test('pierde el día por llegada tarde: ese día no cuenta', () => {
  const c = calc([persona('v', 'Vahu')], [{ personal_id: 'v', fecha: '2026-11-26', motivo: 'Llegada tarde' }, { personal_id: 'v', fecha: '2026-12-03', motivo: 'Llegada tarde' }]);
  assert.strictEqual(fila(c, 'v').th, 84);
});

test('horas fijas por día suman al reparto', () => {
  const c = calc([persona('a', 'Ana')], [], [], { ...PER, horas_fijas: [{ nombre: 'Admin', area: 'ADM', horas_dia: 7 }] });
  assert.strictEqual(c.th, 196);
});

test('cobro CxC a toda un área se reparte por horas y cuadra exacto', () => {
  const c = calc([persona('a', 'Ana'), persona('b', 'Beto', { dias: Object.fromEntries(dias().map(d => [d, 3.5])) })], [], [{ tipo: 'cxc', area: 'Servicio', valor: 100001 }]);
  assert.strictEqual(fila(c, 'a').cxc + fila(c, 'b').cxc, 100001);
});

// ---------- Excel del otro sistema ----------
async function excelDePrueba(){
  const wb = new ExcelJS.Workbook();
  const ws = wb.addWorksheet('Detalle de Tiempos');
  ws.addRow(['Empleado', 'Documento', 'Fecha de Ingreso', 'Contrato', 'Cargo', 'Sucursal', 'Zona', 'Fecha', 'Entrada', 'Salida', 'HD', 'HN', 'HED', 'HEN', 'HFD', 'HFN', 'HEFD', 'HEFN', 'Total', 'Diferencia', 'NR', 'NnR', 'DnR', 'Estado', 'Comentarios']);
  const fila = (nom, doc, suc, zona, fecha, ent, sal, total, nr = 0) => ws.addRow([nom, doc, '', '', '', suc, zona, fecha, ent, sal, 0, 0, 0, 0, 0, 0, 0, 0, total, 0, nr, 0, 0, 'Revisado', '']);
  const AQUI = 'Restaurante Servicio Medellín', OTRA = 'Otra sede Servicio';
  // Ana (con cédula): 24 normal, 25 turno partido (2 filas), 26 descanso, 27 caja, 28 incapacidad, 29 cruza la medianoche.
  fila('ANA MARIA PEREZ', '111', AQUI, 'Servicio', '24/11/2026', '09:00 a. m.', '05:00 p. m.', 8);
  fila('ANA MARIA PEREZ', '111', AQUI, 'Servicio', '25/11/2026', '10:00 a. m.', '02:00 p. m.', 4);
  fila('ANA MARIA PEREZ', '111', AQUI, 'Servicio', '25/11/2026', '06:00 p. m.', '09:30 p. m.', 3.5);
  fila('ANA MARIA PEREZ', '111', AQUI, 'Descanso', '26/11/2026', '-', '-', 0, 7);
  fila('ANA MARIA PEREZ', '111', AQUI, 'Caja', '27/11/2026', '-', '-', 0);
  fila('ANA MARIA PEREZ', '111', AQUI, 'Incapacidad', '28/11/2026', '-', '-', 0, 7);
  fila('ANA MARIA PEREZ', '111', AQUI, 'Servicio', '29/11/2026', '05:57 p. m.', '12:40 a. m.', '');
  // Beto (sin cédula en la app): un solo día.
  fila('BETO RUIZ', '222', AQUI, 'Servicio', '24/11/2026', '08:00 a. m.', '03:00 p. m.', 7);
  // Dos "LAURA" de otra sede: no se le deben sumar a la Laura de la app, que se casa por cédula.
  fila('LAURA GOMEZ', '333', AQUI, 'Servicio', '24/11/2026', '08:00 a. m.', '04:00 p. m.', 8);
  fila('LAURA PATRICIA DIAZ', '444', OTRA, 'Servicio', '24/11/2026', '08:00 a. m.', '07:00 p. m.', 11);
  fila('LAURA SOFIA RIOS', '555', OTRA, 'Servicio', '24/11/2026', '08:00 a. m.', '07:00 p. m.', 11);
  // Grecia, de otro punto: 2 días en su sede y 1 aquí.
  fila('GRECIA LORA', '666', OTRA, 'Servicio', '24/11/2026', '08:00 a. m.', '04:00 p. m.', 8);
  fila('GRECIA LORA', '666', OTRA, 'Servicio', '25/11/2026', '08:00 a. m.', '04:00 p. m.', 8);
  fila('GRECIA LORA', '666', AQUI, 'Servicio', '06/12/2026', '10:00 a. m.', '05:57 p. m.', 7.95);
  // Otra persona del punto, para que la sucursal "AQUI" la usen 2+ personas del punto.
  fila('CARLA MEJIA', '777', AQUI, 'Servicio', '24/11/2026', '08:00 a. m.', '03:00 p. m.', 7);
  const nov = wb.addWorksheet('Novedades');
  nov.addRow(['Nombre', 'Cédula', 'Sede', 'Descanso', '', 'L. No Remunerada', '']);
  nov.addRow(['ANA MARIA PEREZ', '111', AQUI, '', '', '01/12/2026', '02/12/2026']);
  const buf = await wb.xlsx.writeBuffer();
  return { name: 'prueba.xlsx', arrayBuffer: async () => buf };
}
const HORAS_APP = () => [
  { ...persona('ana', 'Ana'), doc: '111' },
  { ...persona('beto', 'Beto Ruiz') },
  { ...persona('lau', 'Laura'), doc: '333' },
  { ...persona('car', 'Carla'), doc: '777' },
  { ...persona('sola', 'Laura') },                    // otra "Laura" sin cédula: no debe tomar a nadie del Excel
];

test('Excel: lee horas, turno partido, descanso, caja, incapacidad, medianoche y licencia no remunerada', async () => {
  const leido = await app.propExcelLeer([await excelDePrueba()]);
  const ana = leido.personas.get('111');
  assert.strictEqual(ana.dias['2026-11-24'].h, 8);
  assert.strictEqual(ana.dias['2026-11-25'].h, 7.5, 'turno partido: se suman las dos filas');
  assert.deepStrictEqual([ana.dias['2026-11-26'].h, ana.dias['2026-11-26'].tipo], [7, 'desc']);
  assert.deepStrictEqual([ana.dias['2026-11-27'].h, ana.dias['2026-11-27'].tipo], [7, 'CAJA'], 'día en caja = 7 h');
  assert.strictEqual(ana.dias['2026-11-28'].h, 0, 'incapacidad = 0');
  assert.strictEqual(Math.round(ana.dias['2026-11-29'].h * 100) / 100, 6.72, 'entrada y salida que cruzan la medianoche');
  assert.deepStrictEqual([ana.dias['2026-12-01'].h, ana.dias['2026-12-01'].tipo, ana.dias['2026-12-02'].tipo], [0, 'LNR', 'LNR']);
});

test('Excel: cada persona de la app toma una sola del Excel (cédula manda; sin homónimos)', async () => {
  const leido = await app.propExcelLeer([await excelDePrueba()]);
  const hx = app.propExcelCasar(leido, HORAS_APP(), ['prueba.xlsx']);
  assert.strictEqual(hx.personas.lau.nombre, 'LAURA GOMEZ', 'Laura se casa por cédula');
  assert.strictEqual(hx.personas.lau.dias['2026-11-24'], 8, 'a Laura no se le suman las otras Lauras');
  assert.strictEqual(hx.personas.beto.nombre, 'BETO RUIZ', 'Beto se casa por nombre');
  assert.ok(!hx.personas.sola, 'la otra Laura sin cédula no toma a nadie (hay varias Lauras)');
  assert.deepStrictEqual(plano(hx.sucursales), ['Restaurante Servicio Medellín']);
  assert.ok(hx.cand['666'], 'Grecia queda como posible persona de otro punto');
  assert.deepStrictEqual(plano(hx.cand['666'].dias), { '2026-12-06': 7.95 }, 'de Grecia solo cuenta el día que trabajó aquí');
  assert.ok(!hx.cand['444'] && !hx.cand['555'], 'quien solo trabajó en otra sede no entra');
});

test('Excel encima de la app: manda el Excel en sus fechas y agrega a la persona de otro punto', async () => {
  const leido = await app.propExcelLeer([await excelDePrueba()]);
  const horas = HORAS_APP();
  const hx = app.propExcelCasar(leido, horas, ['prueba.xlsx']);
  hx.visitas = { gre: { ...hx.cand['666'], doc: '666', punto: 'Otro punto' } };
  const h = app.propConExcel(horas, hx, PER);
  const ana = h.find(x => x.id === 'ana');
  assert.strictEqual(ana.dias['2026-11-24'], 8);
  assert.strictEqual(ana.dias['2026-12-07'], 7, 'fuera de las fechas del Excel siguen las horas de la app');
  const gre = h.find(x => x.id === 'gre');
  assert.ok(gre && gre.visita === 'Otro punto');
  const c = calc(h);
  assert.strictEqual(fila(c, 'gre').th, 7.95, 'persona de otro punto: sus horas reales, sin 50 %');
});

test('propinas por punto: el día que alguien trabajó en otro punto no cuenta en el suyo', async () => {
  // Visto desde el otro punto: Grecia es de ahí (cédula 666) y Laura Patricia y Laura Sofía también.
  const leido = await app.propExcelLeer([await excelDePrueba()]);
  const horas = [{ ...persona('gre', 'Grecia'), doc: '666' }, { ...persona('lp', 'Laura Patricia'), doc: '444' }, { ...persona('ls', 'Laura Sofía'), doc: '555' }];
  const hx = app.propExcelCasar(leido, horas, ['prueba.xlsx']);
  assert.deepStrictEqual(plano(hx.sucursales), ['Otra sede Servicio']);
  assert.strictEqual(hx.personas.gre.dias['2026-11-24'], 8, 'sus días en su punto cuentan');
  assert.strictEqual(hx.personas.gre.dias['2026-12-06'], 0, 'el día que trabajó en el otro punto no cuenta aquí');
  assert.strictEqual(hx.personas.gre.tipo['2026-12-06'], 'OTRO PUNTO');
  assert.ok(!hx.cand['111'] && !hx.cand['777'], 'la gente del primer punto no entra aquí');
});

// ---------- Novedades del Excel y descanso de domingo (22 dic 2026) ----------
test('Excel: vacaciones y licencia remunerada 7 h; festivo 7 h; maternidad, calamidad, compensatorio y día de la familia 0', async () => {
  const wb = new ExcelJS.Workbook(), ws = wb.addWorksheet('Detalle de Tiempos');
  ws.addRow(['Empleado', 'Documento', 'Sucursal', 'Zona', 'Fecha', 'Entrada', 'Salida', 'Total', 'NR']);
  const zonas = { '24/11/2026': 'Vacaciones', '25/11/2026': 'L. Remunerada', '26/11/2026': 'Festivo', '27/11/2026': 'Maternidad', '28/11/2026': 'Calamidad', '29/11/2026': 'Compensatorio', '30/11/2026': 'Día de la Familia', '01/12/2026': 'L. No Remunerada' };
  Object.entries(zonas).forEach(([f, z]) => ws.addRow(['ANA', '111', 'Sede', z, f, '-', '-', 0, 7]));
  const buf = await wb.xlsx.writeBuffer();
  const d = (await app.propExcelLeer([{ name: 'n.xlsx', arrayBuffer: async () => buf }])).personas.get('111').dias;
  const h = iso => [d[iso].h, d[iso].tipo];
  assert.deepStrictEqual(h('2026-11-24'), [7, 'VACAC']);
  assert.deepStrictEqual(h('2026-11-25'), [7, 'LR']);
  assert.deepStrictEqual(h('2026-11-26'), [7, 'FEST']);
  ['2026-11-27', '2026-11-28', '2026-11-29', '2026-11-30', '2026-12-01'].forEach(iso => assert.strictEqual(d[iso].h, 0, iso));
});

test('descanso de domingo (Canta Corazón): solo cuenta el domingo, o el lunes si trabajó el domingo', () => {
  // 24 nov (mar) … 7 dic (lun). Domingos 29 nov y 6 dic; lunes 30 nov y 7 dic.
  const p = { ...PER, fijos: [], descanso_domingo: true };
  const a = persona('a', 'A'), t = {};
  // Semana 1: descansa dom 29 y lun 30 → cuenta solo el domingo. Semana 2: trabaja dom 6, descansa lun 7 → cuenta el lunes. Martes 1 dic descanso → no cuenta.
  ['2026-11-29', '2026-11-30', '2026-12-01', '2026-12-07'].forEach(iso => { a.dias[iso] = 7; t[iso] = 'desc'; });
  a.tipo = t;
  const c = fila(calc([a], [], [], p), 'a'), v = iso => c.celdas.find(x => x.iso === iso).v;
  assert.deepStrictEqual(['2026-11-29', '2026-11-30', '2026-12-01', '2026-12-06', '2026-12-07'].map(v), [7, 0, 0, 7, 7]);
  assert.strictEqual(c.th, 14 * 7 - 14);
  // En otro punto (sin la regla del domingo): cuentan los 2 primeros descansos (29 y 30 nov), no el 1 ni el 7 dic.
  assert.strictEqual(fila(calc([a], [], [], { ...PER, fijos: [] }), 'a').th, 14 * 7 - 14);
});

test('descanso de domingo (Canta Corazón): máximo 2 descansos por período', () => {
  // Período de 3 semanas (24 nov – 14 dic): domingos 29 nov, 6 y 13 dic, todos de descanso → solo cuentan los dos primeros.
  const p = { ...PER, hasta: '2026-12-14', fijos: [], descanso_domingo: true };
  const a = { ...persona('a', 'A'), dias: Object.fromEntries(app.propDias(p).map(d => [d, 7])), tipo: {} };
  ['2026-11-29', '2026-12-06', '2026-12-13'].forEach(iso => { a.tipo[iso] = 'desc'; });
  const c = fila(calc([a], [], [], p), 'a'), v = iso => c.celdas.find(x => x.iso === iso).v;
  assert.deepStrictEqual(['2026-11-29', '2026-12-06', '2026-12-13'].map(v), [7, 7, 0]);
});

test('todos los puntos: máximo 2 descansos por período', () => {
  const a = persona('a', 'A');
  ['2026-11-25', '2026-11-30', '2026-12-02'].forEach(iso => { a.tipo[iso] = 'desc'; });
  const c = fila(calc([a], [], [], { ...PER, fijos: [] }), 'a'), v = iso => c.celdas.find(x => x.iso === iso).v;
  assert.deepStrictEqual(['2026-11-25', '2026-11-30', '2026-12-02'].map(v), [7, 7, 0]);
  assert.strictEqual(c.th, 14 * 7 - 7);
});

test('descanso de domingo: domingo vacío en el Excel = su descanso; si trabajó el domingo y el lunes quedó vacío, el lunes', () => {
  const p = { ...PER, fijos: [], descanso_domingo: true };
  const a = persona('a', 'A');
  // Semana 1: domingo 29 vacío (0, sin zona) y lunes 30 descanso → cuenta el domingo, el lunes no.
  a.dias['2026-11-29'] = 0; a.tipo = { '2026-11-30': 'desc' };
  // Semana 2: trabajó el domingo 6 y el lunes 7 quedó vacío → el lunes cuenta 7.
  a.dias['2026-12-07'] = 0;
  const c = fila(calc([a], [], [], p), 'a'), v = iso => c.celdas.find(x => x.iso === iso).v;
  assert.deepStrictEqual(['2026-11-29', '2026-11-30', '2026-12-06', '2026-12-07'].map(v), [7, 0, 7, 7]);
});
