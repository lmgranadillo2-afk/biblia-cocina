# Pruebas de nómina y propinas

Corren los cálculos de `index.html` en el computador, sin navegador ni Supabase, en segundos.

```
cd tests
npm install      # solo la primera vez (instala ExcelJS para leer Excel de prueba)
npm test
```

- `cargar.js`: carga el script de `index.html` en una caja aislada (DOM, Supabase y navegador reemplazados por comodines) y deja usar sus funciones (`propCalcular`, `prenCalcular`, `prenLiquidar`…).
- `nomina.test.js`: la quincena de prueba (PRUEBA Nómina, 16–30 nov 2026, 12 personas inventadas). Compara horas, días, novedades y la liquidación en pesos de cada persona contra `datos/nomina_prueba_16-30nov.json`, y revisa que cada colilla cuadre.
- `propinas.test.js`: reglas de propinas (reparto, 50 % por ingreso, nada antes del ingreso, no participa, pierde el día, horas fijas, CxC) y lectura del Excel del otro sistema con un Excel inventado (turno partido, descanso, caja = 7 h, incapacidad, medianoche, licencia no remunerada, homónimos, persona de otro punto).

## Si cambia una regla de nómina a propósito

Las pruebas de nómina van a fallar (es lo esperado). Se regenera `datos/nomina_prueba_16-30nov.json` desde la app, en PRUEBA Nómina → Horarios → Pre-nómina, quincena 16–30 nov 2026, con la consola del navegador (mismo bloque que generó el archivo: `PREN.datos` sin `res`/`fotoRes`, `HOR` con areaId/cfg/estaciones/personal/turnos/tareas, y `prenAFoto` de cada persona como `esperado`, quitando campos `*_por`, `user_id`, `email`). Antes de reemplazarlo, revisar que las diferencias sean solo las de la regla cambiada.

Nunca poner datos reales de personas en `datos/`: esta carpeta queda en el repositorio.
