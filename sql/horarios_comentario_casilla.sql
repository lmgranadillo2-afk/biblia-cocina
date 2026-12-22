-- Horarios: comentario corto por casilla (ej. "aseo", "apoyo pase", "caliente"), decisión de Miguel 22 dic 2026.
-- Lo ven todos los del área (semana publicada, imagen y WhatsApp). No cambia horas, pre-nómina ni validaciones.
-- No se copia con "Copiar semana" ni "Proponer semana". Se puede correr más de una vez.
alter table public.horario_asignaciones add column if not exists nota text;
alter table public.horario_asignaciones drop constraint if exists horario_asignaciones_nota_len;
alter table public.horario_asignaciones add constraint horario_asignaciones_nota_len check (nota is null or char_length(nota) <= 30);
notify pgrst, 'reload schema';
