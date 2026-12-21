// Carga el script de index.html en una caja aislada (sin navegador ni Supabase) para probar las funciones de cálculo.
// Todo lo del DOM, Supabase y el navegador se reemplaza por un "objeto comodín" que acepta cualquier cosa y no hace nada.
const fs = require('fs'), path = require('path'), vm = require('vm');

function comodin(nombre = 'x'){
  const f = function(){};
  return new Proxy(f, {
    get(t, k){
      if(k === Symbol.toPrimitive) return () => '';
      if(k === Symbol.iterator) return function*(){};
      if(k === 'then') return undefined;          // que no parezca una promesa
      if(k === 'length') return 0;
      if(k === 'toString' || k === 'valueOf') return () => '';
      if(!(k in t)) t[k] = comodin(nombre + '.' + String(k));
      return t[k];
    },
    set(t, k, v){ t[k] = v; return true; },
    apply(){ return comodin(nombre + '()'); },
    construct(){ return comodin('new ' + nombre); },
    has(){ return true; },
  });
}

function cargarApp(){
  const html = fs.readFileSync(process.env.APP_HTML || path.join(__dirname, '..', 'index.html'), 'utf8');
  const ini = html.indexOf('<script>', html.indexOf('</style>'));
  const bloques = [...html.slice(ini).matchAll(/<script>([\s\S]*?)<\/script>/g)];
  const codigo = bloques[0][1];
  const almacen = {};
  const ctx = {
    console, Math, Date, JSON, Number, String, Array, Object, Promise, Map, Set, RegExp, Intl, Error, Symbol, isFinite, isNaN, parseFloat, parseInt,
    setTimeout: () => 0, clearTimeout: () => {}, setInterval: () => 0, clearInterval: () => {}, requestAnimationFrame: () => 0,
    localStorage: { getItem: k => almacen[k] ?? null, setItem: (k, v) => { almacen[k] = String(v); }, removeItem: k => { delete almacen[k]; } },
    sessionStorage: { getItem: () => null, setItem: () => {}, removeItem: () => {} },
    document: comodin('document'), navigator: comodin('navigator'), location: { search: '', origin: 'http://localhost', href: 'http://localhost/', hash: '' },
    supabase: comodin('supabase'), fetch: () => new Promise(() => {}), alert: () => {}, confirm: () => true, prompt: () => null,
    addEventListener: () => {}, removeEventListener: () => {}, matchMedia: () => ({ matches: false, addEventListener(){} }),
    URLSearchParams, URL, TextEncoder, TextDecoder, crypto: require('crypto').webcrypto, atob, btoa, Blob: function(){}, File: function(){},
    Notification: comodin('Notification'), MutationObserver: function(){ return { observe(){}, disconnect(){} }; }, ResizeObserver: function(){ return { observe(){}, disconnect(){} }; },
    IntersectionObserver: function(){ return { observe(){}, disconnect(){} }; }, history: comodin('history'), screen: { width: 1400 }, innerWidth: 1400, innerHeight: 900,
  };
  ctx.window = ctx; ctx.self = ctx; ctx.globalThis = ctx;
  vm.createContext(ctx);
  // Las declaraciones de nivel superior (function, const, let) quedan visibles con este truco: se exportan al final.
  const nombres = [...codigo.matchAll(/^(?:async\s+)?function\s+([A-Za-z_$][\w$]*)|^(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=/gm)].map(m => m[1] || m[2]);
  const exporta = '\n;globalThis.__app = {' + [...new Set(nombres)].map(n => `get ${n}(){ return typeof ${n} === 'undefined' ? undefined : ${n}; }, set ${n}(v){ ${n} = v; }`).join(',') + '};';
  try { vm.runInContext(codigo + exporta, ctx, { filename: 'index.html' }); }
  catch(e){ throw new Error('No se pudo cargar index.html en la caja de pruebas: ' + e.stack.split('\n').slice(0, 3).join(' | ')); }
  ctx.__app.__ctx = ctx;
  return ctx.__app;
}
module.exports = { cargarApp };
