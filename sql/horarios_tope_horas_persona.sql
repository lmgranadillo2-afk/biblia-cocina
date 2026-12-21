-- Tope de horas a la semana por persona (decisión de Miguel, 21 dic 2026: los sabatinos de Canta Corazón no deben pasar de
-- 36 h a la semana). Vacío = la jornada del área. Se paga igual que los demás (con el piso del mínimo); solo cambia el aviso
-- al programar: si el horario le suma más que su tope, sale en rojo y publicar pide confirmar. Se puede correr más de una vez.
alter table public.horario_personal add column if not exists horas_max_semana numeric(4,1)
  check (horas_max_semana is null or (horas_max_semana > 0 and horas_max_semana <= 60));
notify pgrst, 'reload schema';
select 'personas con tope propio' as que, count(*)::text as valor from public.horario_personal where horas_max_semana is not null;
