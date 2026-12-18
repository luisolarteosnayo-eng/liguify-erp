-- v24: retiro de categorías con monto retenido.
-- Un equipo retirado libera su cupo pero conserva lo pagado: su inscripción pasa a valer
-- el monto retenido, que sigue contando como ingreso del torneo.
alter table public.equipos drop constraint if exists equipos_estado_check;
alter table public.equipos add constraint equipos_estado_check check (estado in ('activo','inactivo','retirado'));
alter table public.equipos add column if not exists inscripcion_original numeric(12,2);
alter table public.equipos add column if not exists retirado_at timestamptz;
alter table public.equipos add column if not exists retiro_pagos jsonb;  -- [{pago_id, monto}] pagos asignados a la categoría retirada
