-- Parámetros de nómina acordados (15-dic-2026), iguales en todas las áreas.
--   Valor hora = salario ÷ 210 · jornada 42 h semanales · nocturno de 7 p. m. a 6 a. m.
--   Nocturno +35 % · festivo +90 % · domingo 0 % (día ordinario desde diciembre)
--   Extra diurna +25 % · extra nocturna +75 % · salud 4 % · pensión 4 % · incapacidad general días 3-90: 66,67 %
-- Solo cambia estos campos. Se puede correr más de una vez.

-- 1) Cómo estaban (para dejar constancia)
select l.name as punto, a.name as area, c.horas_mes, c.jornada_max, c.nocturno_desde, c.nocturno_hasta,
       c.recargo_nocturno, c.recargo_festivo, c.recargo_dominical, c.extra_diurna, c.extra_nocturna,
       c.salud_pct, c.pension_pct, c.incapacidad_pct
from public.horario_config c join public.areas a on a.id = c.area_id join public.locations l on l.id = a.location_id
order by 1, 2;

-- 2) Valores acordados
update public.horario_config set
  horas_mes = 210, jornada_max = 42, nocturno_desde = '19:00', nocturno_hasta = '06:00',
  recargo_nocturno = 35, recargo_festivo = 90, recargo_dominical = 0,
  extra_diurna = 25, extra_nocturna = 75,
  salud_pct = 4, pension_pct = 4, incapacidad_pct = 66.67;

-- 3) Las áreas nuevas nacen con los mismos valores
alter table public.horario_config alter column horas_mes set default 210;

-- 4) Resultado: todas las áreas deben mostrar los mismos valores
select l.name as punto, a.name as area, c.horas_mes, c.jornada_max, c.recargo_nocturno, c.recargo_festivo, c.recargo_dominical,
       c.extra_diurna, c.extra_nocturna, c.salud_pct, c.pension_pct, c.incapacidad_pct
from public.horario_config c join public.areas a on a.id = c.area_id join public.locations l on l.id = a.location_id
order by 1, 2;
