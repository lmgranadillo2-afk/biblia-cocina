-- Propinas con horas del Excel del otro sistema (decisión de Miguel 21 dic 2026):
-- mientras el punto no marca completo en la app, RRHH sube en Propinas el Excel del otro sistema y esas horas
-- reemplazan a las de la app SOLO para repartir la propina de ese período. No toca marcaciones, registro ni nómina.
-- Las horas quedan guardadas en el período (horas_excel).
alter table public.propina_periodos add column if not exists horas_excel jsonb;

-- La carga de horas a la nómina desde Excel (sql/horarios_importar_excel.sql) queda apagada: Miguel la quiere solo para propinas.
do $$ begin
  if exists (select 1 from pg_proc where proname = 'horario_importar' and pronamespace = 'public'::regnamespace) then
    revoke execute on function public.horario_importar(jsonb, boolean) from authenticated;
  end if;
end $$;

notify pgrst, 'reload schema';
