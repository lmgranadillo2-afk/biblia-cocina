/*
  Biblia de Cocina · Facturas por correo (Google Apps Script) — 14 dic 2026
  Se instala UNA vez en cada Gmail de facturación. Cada 15 minutos busca los correos con facturas electrónicas
  (.zip con el XML y el PDF de la DIAN) que llegaron desde el 14 dic 2026, se los manda a la app y les pone la
  etiqueta "Biblia" para no repetirlos. No borra, no mueve ni cambia nada más del correo.

  Cómo instalarlo:
  1. Entra a https://script.google.com con la cuenta de Gmail de facturación → "Nuevo proyecto".
  2. Borra lo que hay, pega TODO este archivo y cambia CLAVE por la clave del buzón (te la da el SQL).
  3. Guarda (ícono del disquete). Arriba elige la función "instalar" y toca "Ejecutar".
  4. Google pide permiso: elige la cuenta → "Configuración avanzada" → "Ir a ... (no seguro)" → "Permitir".
     (Dice "no seguro" porque es un script propio, no una app publicada.)
  Listo: desde ahí corre solo. En "Ejecuciones" se ve cada revisión.
*/

const URL_APP = 'https://rwsmscggszaogalmwsrj.supabase.co/functions/v1/facturas-correo-recibir';
const CLAVE = 'PEGA-AQUI-LA-CLAVE-DEL-BUZON';
const DESDE = '2026/12/14';
const ETIQUETA = 'Biblia';

function instalar() {
  ScriptApp.getProjectTriggers().forEach(t => ScriptApp.deleteTrigger(t));
  ScriptApp.newTrigger('revisar').timeBased().everyMinutes(15).create();
  revisar();
}

function revisar() {
  const etiqueta = GmailApp.getUserLabelByName(ETIQUETA) || GmailApp.createLabel(ETIQUETA);
  const hilos = GmailApp.search('has:attachment (filename:zip OR filename:xml) -label:' + ETIQUETA + ' after:' + DESDE, 0, 25);
  hilos.forEach(hilo => {
    let todoBien = true;
    hilo.getMessages().forEach(msg => {
      const archivos = [];
      msg.getAttachments({ includeInlineImages: false }).forEach(adj => {
        const nombre = (adj.getName() || '').toLowerCase();
        try {
          if (nombre.endsWith('.zip')) {
            Utilities.unzip(adj.copyBlob().setContentType('application/zip')).forEach(b => agregar(archivos, b));
          } else if (nombre.endsWith('.xml') || nombre.endsWith('.pdf')) {
            agregar(archivos, adj.copyBlob());
          }
        } catch (e) { console.warn('No se pudo abrir ' + nombre + ': ' + e); }
      });
      if (!archivos.some(a => a.nombre.toLowerCase().endsWith('.xml'))) return;
      const r = UrlFetchApp.fetch(URL_APP, {
        method: 'post', contentType: 'application/json', muteHttpExceptions: true,
        headers: { 'x-buzon-token': CLAVE },
        payload: JSON.stringify({ gmail_id: msg.getId(), de: msg.getFrom(), asunto: msg.getSubject(), archivos: archivos }),
      });
      console.log(msg.getSubject() + ' → ' + r.getResponseCode() + ' ' + r.getContentText().slice(0, 200));
      if (r.getResponseCode() !== 200) todoBien = false;
    });
    if (todoBien) hilo.addLabel(etiqueta);   // si falló, se reintenta en la próxima revisión
  });
}

function agregar(archivos, blob) {
  const nombre = blob.getName() || '';
  if (!/\.(xml|pdf)$/i.test(nombre)) return;
  archivos.push({ nombre: nombre, base64: Utilities.base64Encode(blob.getBytes()) });
}
