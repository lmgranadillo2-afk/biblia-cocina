/*
  Biblia de Cocina · Facturas por correo (Google Apps Script) — 14 dic 2026
  Se instala UNA vez en cada Gmail de facturación. Cada 15 minutos busca los correos con facturas electrónicas
  (.zip con el XML y el PDF de la DIAN) que llegaron desde el 14 dic 2026, se los manda a la app y les pone la
  etiqueta "Biblia" para no repetirlos. No borra, no mueve ni cambia nada más del correo.

  Cómo instalarlo:
  1. Entra a https://script.google.com con la cuenta de Gmail de facturación → "Nuevo proyecto".
  2. Selecciona TODO lo que trae (Ctrl+A), bórralo, pega TODO este archivo y cambia CLAVE por la clave del buzón (te la da el SQL).
  3. Guarda (ícono del disquete). Arriba elige la función "instalar" y toca "Ejecutar".
  4. Google pide permiso: elige la cuenta → "Configuración avanzada" → "Ir a ... (no seguro)" → "Permitir".
     (Dice "no seguro" porque es un script propio, no una app publicada.)
  Listo: desde ahí corre solo. En "Ejecuciones" se ve cada revisión.
*/

var URL_APP = 'https://rwsmscggszaogalmwsrj.supabase.co/functions/v1/facturas-correo-recibir';
var CLAVE = 'PEGA-AQUI-LA-CLAVE-DEL-BUZON';
var DESDE = '2026/12/14';
var ETIQUETA = 'Biblia';

function instalar() {
  var activadores = ScriptApp.getProjectTriggers();
  for (var i = 0; i < activadores.length; i++) ScriptApp.deleteTrigger(activadores[i]);
  ScriptApp.newTrigger('revisar').timeBased().everyMinutes(15).create();
  revisar();
}

function revisar() {
  var etiqueta = GmailApp.getUserLabelByName(ETIQUETA) || GmailApp.createLabel(ETIQUETA);
  var hilos = GmailApp.search('has:attachment (filename:zip OR filename:xml) -label:' + ETIQUETA + ' after:' + DESDE, 0, 25);
  for (var h = 0; h < hilos.length; h++) {
    var todoBien = true;
    var mensajes = hilos[h].getMessages();
    for (var m = 0; m < mensajes.length; m++) {
      if (!enviarMensaje(mensajes[m])) todoBien = false;
    }
    if (todoBien) hilos[h].addLabel(etiqueta);   // si falló, se reintenta en la próxima revisión
  }
}

function enviarMensaje(msg) {
  var archivos = [];
  var adjuntos = msg.getAttachments({ includeInlineImages: false });
  for (var a = 0; a < adjuntos.length; a++) {
    var nombre = (adjuntos[a].getName() || '').toLowerCase();
    try {
      if (nombre.slice(-4) === '.zip') {
        var dentro = Utilities.unzip(adjuntos[a].copyBlob().setContentType('application/zip'));
        for (var d = 0; d < dentro.length; d++) agregar(archivos, dentro[d]);
      } else if (nombre.slice(-4) === '.xml' || nombre.slice(-4) === '.pdf') {
        agregar(archivos, adjuntos[a].copyBlob());
      }
    } catch (e) {
      console.warn('No se pudo abrir ' + nombre + ': ' + e);
    }
  }
  var tieneXml = false;
  for (var x = 0; x < archivos.length; x++) if (archivos[x].nombre.toLowerCase().slice(-4) === '.xml') tieneXml = true;
  if (!tieneXml) return true;
  var r = UrlFetchApp.fetch(URL_APP, {
    method: 'post',
    contentType: 'application/json',
    muteHttpExceptions: true,
    headers: { 'x-buzon-token': CLAVE },
    payload: JSON.stringify({ gmail_id: msg.getId(), de: msg.getFrom(), asunto: msg.getSubject(), archivos: archivos })
  });
  console.log(msg.getSubject() + ' -> ' + r.getResponseCode() + ' ' + r.getContentText().slice(0, 200));
  return r.getResponseCode() === 200;
}

function agregar(archivos, blob) {
  var nombre = blob.getName() || '';
  if (!/\.(xml|pdf)$/i.test(nombre)) return;
  archivos.push({ nombre: nombre, base64: Utilities.base64Encode(blob.getBytes()) });
}
