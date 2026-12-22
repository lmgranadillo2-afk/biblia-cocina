-- Propinas: punto donde solo cuenta el descanso del domingo (decisión de Miguel 22 dic 2026, Canta Corazón).
-- Si la persona trabajó el domingo, cuenta el descanso del lunes siguiente. Los demás descansos van en 0 h.
-- Solo propinas: la nómina no cambia. Se puede correr más de una vez.
alter table public.locations add column if not exists propina_descanso_domingo boolean not null default false;
update public.locations set propina_descanso_domingo = true where name ilike 'canta coraz%';
notify pgrst, 'reload schema';
