-- Facturas: marcar cuándo y quién descargó cada factura (9 dic 2026).
-- Al darle "Descargar" (en la lista o en el visor) la factura queda marcada como descargada para todos.
-- Usa la política de update que ya existe (Facturas o acceso al área). No borra datos.
-- Correr una vez en Supabase (Junín Operaciones) > SQL Editor > New query > Run.

alter table public.facturas add column if not exists descargada_at timestamptz;
alter table public.facturas add column if not exists descargada_por uuid references auth.users(id);
alter table public.facturas add column if not exists descargada_por_nombre text;

notify pgrst, 'reload schema';
