-- ============================================================================
--  LIGUIFY ERP — Esquema Supabase (PostgreSQL)
--  MVP financiero de torneos · multi-tenant por organización (org_id)
--  Ejecutar en: Supabase → SQL Editor → New query → pegar todo → Run
-- ============================================================================
--  Convenciones:
--   · Montos en NUMERIC(12,2) (NUNCA float) — soles S/.
--   · Aislamiento por organización vía Row Level Security (RLS)
--   · El Administrador de Plataforma (es_admin_plataforma) ve todo
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. ORGANIZACIONES (tenants)
-- ---------------------------------------------------------------------------
create table if not exists public.organizaciones (
  id            bigint generated always as identity primary key,
  nombre        text not null,
  contacto      text,
  email         text,
  ruc           text,
  telefono      text,
  plan          text not null default 'free' check (plan in ('free','silver','plus')),
  plan_vence    date,
  activo        boolean not null default true,
  es_propia     boolean not null default false,   -- organización propia del admin
  owner_user_id uuid,                              -- auth.users.id del organizador dueño
  fecha_reg     date not null default current_date,
  created_at    timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- 2. PROFILES (extiende auth.users)
-- ---------------------------------------------------------------------------
create table if not exists public.profiles (
  id                  uuid primary key references auth.users(id) on delete cascade,
  nombre              text,
  email               text,
  rol                 text check (rol in ('organizador','operador','tesorero')),
  org_id              bigint references public.organizaciones(id) on delete set null,
  es_admin_plataforma boolean not null default false,
  metodo              text default 'email',        -- 'email' | 'google'
  activo              boolean not null default true,
  pendiente           boolean not null default false,
  created_at          timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- 3. CATÁLOGOS por organización
-- ---------------------------------------------------------------------------
create table if not exists public.categorias (
  id      bigint generated always as identity primary key,
  nombre  text not null,
  aforo   int default 8,
  fechas  int default 6,
  org_id  bigint not null references public.organizaciones(id) on delete cascade
);

create table if not exists public.complejos (
  id        bigint generated always as identity primary key,
  nombre    text not null,
  direccion text,
  distrito  text,
  org_id    bigint not null references public.organizaciones(id) on delete cascade
);

create table if not exists public.medios_pago (
  id                 bigint generated always as identity primary key,
  nombre             text not null,
  tipo               text default 'transferencia',  -- transferencia | billetera | efectivo | tarjeta
  icon               text,
  activo             boolean not null default true,
  para_inscripciones boolean not null default true,
  para_fechas        boolean not null default true,
  org_id             bigint not null references public.organizaciones(id) on delete cascade
);

create table if not exists public.clubes (
  id        bigint generated always as identity primary key,
  nombre    text not null,
  delegado  text,
  telefono  text,
  provincia text default 'Lima',
  email     text,
  logo_url  text,   -- bucket 'torneos' {org_id}/clubes/ — lo migra Competencias al importar
  dni       text,   -- DNI del contacto (para boleta)
  ruc       text,   -- RUC del club (para factura)
  razon_social text, -- razón social del club (para factura)
  org_id    bigint not null references public.organizaciones(id) on delete cascade
);

-- Conceptos de ingresos/egresos del formulario de fechas (Tickets, Cancha, Arbitraje, ...)
create table if not exists public.conceptos (
  id          bigint generated always as identity primary key,
  nombre      text not null,
  tipo        text not null default 'egreso' check (tipo in ('ingreso','egreso','ambos')),
  fuente      text not null default 'ambos'  check (fuente in ('banco','efectivo','ambos')),
  por_defecto boolean not null default true,   -- aparece siempre en el formulario
  activo      boolean not null default true,
  org_id      bigint not null references public.organizaciones(id) on delete cascade
);

-- ---------------------------------------------------------------------------
-- 4. TORNEOS y su configuración de categorías
-- ---------------------------------------------------------------------------
create table if not exists public.torneos (
  id      bigint generated always as identity primary key,
  nombre  text not null,
  sede    text,
  esquema text not null default 'inscripcion_arbitraje'
          check (esquema in ('inscripcion_arbitraje','solo_inscripcion')),
  estado  text not null default 'activo' check (estado in ('activo','en_ejecucion','cerrado')),
  inicio  date,
  fin     date,
  label   text,
  fecha_venc date,                     -- fecha límite de pago (heredada a pagos pendientes)
  header_url text,                     -- imagen de cabecera del torneo (Storage, bucket 'torneos')
  bienvenida_url text,                 -- plantilla base de bienvenida (Storage, bucket 'torneos')
  bienvenida_cfg jsonb,                -- posiciones/tamaños de logo y textos de la bienvenida (en %)
  condiciones text,                    -- texto de condiciones (pie del Estado de Cuenta)
  snap    jsonb,                       -- snapshot al cerrar el torneo
  org_id  bigint not null references public.organizaciones(id) on delete cascade,
  created_at timestamptz not null default now()
);

-- Montos de referencia por categoría dentro de un torneo (el array "cats")
create table if not exists public.torneo_categorias (
  id          bigint generated always as identity primary key,
  torneo_id   bigint not null references public.torneos(id) on delete cascade,
  cat_id      bigint not null references public.categorias(id) on delete restrict,
  modalidad   text default 'F7',
  aforo       int default 8,
  fechas      int default 6,
  inscripcion numeric(12,2) default 0,
  arbitraje   numeric(12,2) default 0,
  comision    numeric(12,2) default 0,   -- comisión de venta por inscripción en esta categoría
  org_id      bigint not null references public.organizaciones(id) on delete cascade,
  unique (torneo_id, cat_id, modalidad)
);

-- Torneos clasificatorios (externos que clasifican equipos y pagan su inscripción)
create table if not exists public.clasificatorios (
  id         bigint generated always as identity primary key,
  nombre     text not null,
  contacto   text,
  telefono   text,
  org_id     bigint not null references public.organizaciones(id) on delete cascade,
  created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- 5. EQUIPOS (instancia de un club en una categoría de un torneo)
--    Nunca se eliminan: solo se inactivan (trazabilidad de pagos).
-- ---------------------------------------------------------------------------
create table if not exists public.equipos (
  id          bigint generated always as identity primary key,
  torneo_id   bigint not null references public.torneos(id) on delete cascade,
  club_id     bigint not null references public.clubes(id) on delete restrict,
  cat_id      bigint not null references public.categorias(id) on delete restrict,
  modalidad   text default '',          -- 'F7' | 'F9' | etc. (heredado de torneo_categorias)
  nombre      text default '',          -- sub-nombre opcional ("Cara A", "Cara B")
  contacto          text,               -- delegado/pagador de ESTE equipo (puede variar por categoría)
  contacto_telefono text,               -- teléfono del contacto pagador del equipo
  inscripcion numeric(12,2) default 0,
  arbitraje   numeric(12,2) default 0,
  fechas      int default 0,
  monto       numeric(12,2) default 0,  -- inscripcion + arbitraje * fechas
  invitado    boolean not null default false,  -- equipo invitado: sin costo
  estado      text not null default 'activo' check (estado in ('activo','inactivo')),
  created_by  uuid references public.profiles(id),   -- vendedor/usuario que inscribió el equipo
  clasificatorio_id bigint references public.clasificatorios(id) on delete set null,  -- torneo externo que lo clasificó/paga
  clasif_precio numeric(12,2),   -- precio que paga el clasificatorio (para el club la inscripción es 0)
  org_id      bigint not null references public.organizaciones(id) on delete cascade,
  created_at  timestamptz not null default now()
);

-- Equipos interesados / prospectos (no ocupan aforo ni generan cargos)
create table if not exists public.prospectos (
  id          bigint generated always as identity primary key,
  torneo_id   bigint not null references public.torneos(id) on delete cascade,
  club_id     bigint references public.clubes(id) on delete set null,
  club_nombre text not null,
  cat_ids     bigint[] not null default '{}',
  delegado    text,
  telefono    text,
  nota        text,
  created_by  uuid references public.profiles(id),
  org_id      bigint not null references public.organizaciones(id) on delete cascade,
  created_at  timestamptz not null default now()
);
create index if not exists idx_prospectos_torneo on public.prospectos(torneo_id);

-- Proveedores (catálogo por organización) — servicios por concepto + 2 cuentas bancarias
create table if not exists public.proveedores (
  id            bigint generated always as identity primary key,
  nombre        text not null,
  ruc_dni       text,
  telefono      text,
  concepto_ids  bigint[] not null default '{}',
  banco1_nombre text, banco1_cuenta text,
  banco2_nombre text, banco2_cuenta text,
  org_id        bigint not null references public.organizaciones(id) on delete cascade,
  created_at    timestamptz not null default now()
);

-- Costos únicos del torneo (Medallas, Trofeos, ...) con adelantos y saldo por pagar
create table if not exists public.costos (
  id           bigint generated always as identity primary key,
  torneo_id    bigint not null references public.torneos(id) on delete cascade,
  concepto_id  bigint references public.conceptos(id)   on delete set null,
  proveedor_id bigint references public.proveedores(id) on delete set null,
  descripcion  text,
  monto        numeric(12,2) not null default 0,
  adelantos    jsonb not null default '[]',
  org_id       bigint not null references public.organizaciones(id) on delete cascade,
  created_at   timestamptz not null default now()
);
create index if not exists idx_costos_torneo on public.costos(torneo_id);

-- ---------------------------------------------------------------------------
-- 6. PAGOS — auditoría inmutable (sin reversión en el piloto)
-- ---------------------------------------------------------------------------
create table if not exists public.pagos (
  id           bigint generated always as identity primary key,
  torneo_id    bigint not null references public.torneos(id) on delete restrict,
  club_id      bigint references public.clubes(id) on delete restrict,          -- pago de club (o null si es de clasificatorio)
  clasificatorio_id bigint references public.clasificatorios(id) on delete set null, -- pago de torneo clasificatorio
  monto        numeric(12,2) not null check (monto >= 0),
  medio        text,
  fecha        date not null default current_date,
  nro_op       text,
  descripcion  text,
  contacto     text,                    -- a qué contacto/pagador del club se le cobró este pago
  voucher_url  text,                    -- imagen del voucher (Storage)
  estado       text not null default 'pendiente'
               check (estado in ('pendiente','aprobado','rechazado')),
  motivo       text,                    -- razón de rechazo
  created_by   uuid references public.profiles(id),   -- operador que registró
  created_at   timestamptz not null default now(),
  processed_by uuid references public.profiles(id),   -- tesorero que procesó
  processed_at timestamptz,
  org_id       bigint not null references public.organizaciones(id) on delete cascade
);

-- Log append-only de cambios de estado de pago (auditoría adicional)
create table if not exists public.pago_log (
  id         bigint generated always as identity primary key,
  pago_id    bigint not null references public.pagos(id) on delete cascade,
  accion     text not null,            -- 'registrado' | 'aprobado' | 'rechazado'
  actor      uuid references public.profiles(id),
  motivo     text,
  ts         timestamptz not null default now(),
  org_id     bigint not null references public.organizaciones(id) on delete cascade
);

-- Persistencia de "Ingresos por Fecha" (detalle financiero de cada jornada)
create table if not exists public.ingresos_fecha (
  id           bigint generated always as identity primary key,
  torneo_id    bigint not null references public.torneos(id) on delete cascade,
  n_fecha      int not null,
  fecha_exacta date,
  data         jsonb not null default '{}',
  org_id       bigint not null references public.organizaciones(id) on delete cascade,
  updated_at   timestamptz not null default now(),
  unique (torneo_id, n_fecha)
);

-- Índices útiles
create index if not exists idx_ingresos_fecha_torneo on public.ingresos_fecha(torneo_id);
create index if not exists idx_equipos_torneo on public.equipos(torneo_id);
create index if not exists idx_equipos_club   on public.equipos(club_id);
create index if not exists idx_pagos_club     on public.pagos(club_id);
create index if not exists idx_pagos_torneo   on public.pagos(torneo_id);
create index if not exists idx_profiles_org   on public.profiles(org_id);

-- ============================================================================
--  ROW LEVEL SECURITY (aislamiento multi-tenant)
-- ============================================================================

-- Helpers: org del usuario actual y si es admin de plataforma.
-- SECURITY DEFINER para poder leer profiles sin recursión de RLS.
create or replace function public.current_org_id()
returns bigint language sql stable security definer set search_path = public as $$
  select org_id from public.profiles where id = auth.uid();
$$;

create or replace function public.is_platform_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(es_admin_plataforma, false) from public.profiles where id = auth.uid();
$$;

-- Activar RLS en todas las tablas
alter table public.organizaciones    enable row level security;
alter table public.profiles          enable row level security;
alter table public.categorias        enable row level security;
alter table public.complejos         enable row level security;
alter table public.medios_pago       enable row level security;
alter table public.clubes            enable row level security;
alter table public.conceptos         enable row level security;
alter table public.torneos           enable row level security;
alter table public.torneo_categorias enable row level security;
alter table public.equipos           enable row level security;
alter table public.clasificatorios   enable row level security;
alter table public.prospectos        enable row level security;
alter table public.proveedores       enable row level security;
alter table public.costos            enable row level security;
alter table public.ingresos_fecha    enable row level security;
alter table public.pagos             enable row level security;
alter table public.pago_log          enable row level security;

-- ---- PROFILES: ve el propio, los de su org, y el admin ve todos ----
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select
  using ( id = auth.uid() or is_platform_admin() or org_id = current_org_id() );
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update
  using ( id = auth.uid() or is_platform_admin() or org_id = current_org_id() )
  with check ( id = auth.uid() or is_platform_admin() or org_id = current_org_id() );
drop policy if exists profiles_insert on public.profiles;
create policy profiles_insert on public.profiles for insert
  with check ( id = auth.uid() or is_platform_admin() );

-- ---- ORGANIZACIONES: admin ve/edita todas; el usuario ve solo la suya ----
-- SELECT: admin, miembros de la org, y el dueño (para ver la org recién creada
-- durante el onboarding, antes de que su profile tenga org_id).
drop policy if exists orgs_select on public.organizaciones;
create policy orgs_select on public.organizaciones for select
  using ( is_platform_admin() or id = current_org_id() or owner_user_id = auth.uid() );
-- UPDATE/DELETE: admin o miembros de la org.
drop policy if exists orgs_all on public.organizaciones;
drop policy if exists orgs_update on public.organizaciones;
create policy orgs_update on public.organizaciones for update
  using ( is_platform_admin() or id = current_org_id() or owner_user_id = auth.uid() )
  with check ( is_platform_admin() or id = current_org_id() or owner_user_id = auth.uid() );
-- Onboarding: cualquier usuario autenticado puede crear una organización.
drop policy if exists orgs_insert on public.organizaciones;
create policy orgs_insert on public.organizaciones for insert to authenticated
  with check ( true );

-- ---- Plantilla de aislamiento por org_id para las tablas de datos ----
do $$
declare t text;
begin
  foreach t in array array[
    'categorias','complejos','medios_pago','clubes','conceptos',
    'torneos','torneo_categorias','equipos','clasificatorios','prospectos','proveedores','costos','ingresos_fecha','pagos','pago_log'
  ] loop
    execute format($f$
      drop policy if exists %1$s_select on public.%1$s;
      create policy %1$s_select on public.%1$s for select
        using ( is_platform_admin() or org_id = current_org_id() );
      drop policy if exists %1$s_all on public.%1$s;
      create policy %1$s_all on public.%1$s for all
        using ( is_platform_admin() or org_id = current_org_id() )
        with check ( is_platform_admin() or org_id = current_org_id() );
    $f$, t);
  end loop;
end $$;

-- ============================================================================
--  TRIGGER: crear profile automáticamente al registrarse un usuario
-- ============================================================================
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, email, nombre, metodo, pendiente)
  values (
    new.id,
    new.email,
    coalesce(new.raw_user_meta_data->>'full_name', new.raw_user_meta_data->>'name', split_part(new.email,'@',1)),
    coalesce(new.raw_app_meta_data->>'provider', 'email'),
    true   -- queda pendiente hasta completar onboarding (org + rol)
  )
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ============================================================================
--  MÓDULO ACADEMIA (Fase 1)
-- ============================================================================

create table if not exists public.ac_sedes (
  id                bigint generated always as identity primary key,
  nombre            text not null,
  direccion         text,
  ciudad            text not null default 'Lima',
  telefono_coord    text,
  google_maps_url   text,
  org_id            bigint not null references public.organizaciones(id) on delete cascade,
  created_at        timestamptz not null default now()
);

create table if not exists public.ac_tracks (
  id                    bigint generated always as identity primary key,
  sede_id               bigint not null references public.ac_sedes(id) on delete cascade,
  nombre_track          text not null,
  linea_negocio         text not null default 'academia'
                          check (linea_negocio in ('academia','alto_rendimiento','arqueros')),
  capacidad_maxima      int not null default 20,
  mensualidad_sugerida  numeric(10,2) not null default 0,
  clases_mensuales      int not null default 8,
  costo_cancha          numeric(10,2) not null default 0,
  costo_profesores      numeric(10,2) not null default 0,
  org_id                bigint not null references public.organizaciones(id) on delete cascade,
  created_at            timestamptz not null default now()
);

create table if not exists public.ac_alumnos (
  id                   bigint generated always as identity primary key,
  sede_id              bigint references public.ac_sedes(id) on delete set null,
  track_id             bigint references public.ac_tracks(id) on delete set null,
  nombre               text not null,
  apellido             text not null,
  fecha_nacimiento     date not null,
  categoria_inmutable  int not null,           -- año de nacimiento, inmutable
  tutor_nombre         text not null,
  tutor_telefono       text not null,
  tutor_email          text,                   -- nullable; se completa en onboarding familiar
  estado               text not null default 'activo'
                         check (estado in ('activo','inactivo')),
  org_id               bigint not null references public.organizaciones(id) on delete cascade,
  created_at           timestamptz not null default now()
);

-- RLS para tablas de academia
do $$
declare t text;
begin
  foreach t in array array['ac_sedes','ac_tracks','ac_alumnos'] loop
    execute format($f$
      alter table public.%1$s enable row level security;
      drop policy if exists %1$s_select on public.%1$s;
      create policy %1$s_select on public.%1$s for select
        using ( is_platform_admin() or org_id = current_org_id() );
      drop policy if exists %1$s_all on public.%1$s;
      create policy %1$s_all on public.%1$s for all
        using ( is_platform_admin() or org_id = current_org_id() )
        with check ( is_platform_admin() or org_id = current_org_id() );
    $f$, t);
  end loop;
end $$;

-- ============================================================================
--  FIN. Siguiente paso: marcar tu usuario como Admin de Plataforma
--  (ver SETUP.md, paso 6) y configurar Storage para vouchers.
-- ============================================================================

-- ---- v20: emisión de documentos (recibos / boletas / facturas vía Nubefact) ----
alter table public.medios_pago add column if not exists genera_sunat boolean not null default false;
alter table public.organizaciones
  add column if not exists ruc_emisor text, add column if not exists razon_social_emisor text, add column if not exists direccion_fiscal text,
  add column if not exists serie_boleta text, add column if not exists serie_factura text,
  add column if not exists correlativo_boleta int, add column if not exists correlativo_factura int, add column if not exists correlativo_recibo int;
alter table public.pagos
  add column if not exists doc_solicitado text default 'boleta', add column if not exists doc_tipo text, add column if not exists doc_serie text,
  add column if not exists doc_numero int, add column if not exists doc_pdf_url text, add column if not exists doc_xml_url text,
  add column if not exists sunat_estado text, add column if not exists sunat_error text, add column if not exists emitido_at timestamptz;

-- ---- v21: logo de la empresa (recibos) ----
alter table public.organizaciones add column if not exists logo_url text;

-- ---- v22: cobranzas por WhatsApp (ver migrate_v22.sql) ----
alter table public.organizaciones add column if not exists whatsapp_respuestas text, add column if not exists medios_cobro text;
alter table public.clubes add column if not exists telefono_norm text generated always as (regexp_replace(coalesce(telefono,''), '\D', '', 'g')) stored, add column if not exists ultimo_recordatorio date;
alter table public.equipos add column if not exists contacto_tel_norm text generated always as (regexp_replace(coalesce(contacto_telefono,''), '\D', '', 'g')) stored;
create table if not exists public.wsp_conversaciones (id bigint generated always as identity primary key, org_id bigint references public.organizaciones(id) on delete cascade, club_id bigint references public.clubes(id) on delete set null, telefono text not null, nombre text, ultimo_mensaje text, ultimo_mensaje_at timestamptz, ultimo_entrante_at timestamptz, no_leidos int not null default 0, created_at timestamptz not null default now(), unique (telefono, org_id));
create table if not exists public.wsp_mensajes (id bigint generated always as identity primary key, conversacion_id bigint not null references public.wsp_conversaciones(id) on delete cascade, org_id bigint references public.organizaciones(id) on delete cascade, direccion text not null check (direccion in ('in','out')), tipo text not null default 'texto', cuerpo text, media_path text, wa_id text unique, enviado_por text, estado text, created_at timestamptz not null default now());

-- ---- v23: estado de seguimiento en la bandeja WhatsApp ----
alter table public.wsp_conversaciones add column if not exists marcada text check (marcada is null or marcada in ('sin_respuesta','pago','pagara_cancha','pendiente_pago','baja'));
