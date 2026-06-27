-- ============================================================
--  PRICE BOOK — Supabase schema
--  Apply in order. Reuses existing tenants() + current_tenant_id()/current_role() helpers.
-- ============================================================

-- ---------- TABLES ----------

create table if not exists vendors (
  id             uuid primary key default gen_random_uuid(),
  tenant_id      uuid not null references tenants(id),
  name           text not null,
  type           text not null check (type in ('supply_house','lumber_yard','distributor','manufacturer')),
  account_ref    text,
  color          text default '#ED4E0D',
  last_synced_at timestamptz,
  created_at     timestamptz default now()
);

create table if not exists materials (
  id         uuid primary key default gen_random_uuid(),
  tenant_id  uuid not null references tenants(id),
  name       text not null,
  category   text,
  unit       text not null,   -- square, roll, piece, bundle, sheet, box, each
  created_at timestamptz default now(),
  unique (tenant_id, name)
);

create table if not exists vendor_prices (
  id          uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null references tenants(id),
  material_id uuid not null references materials(id) on delete cascade,
  vendor_id   uuid not null references vendors(id) on delete cascade,
  sku         text,
  unit_cost   numeric(10,2) not null check (unit_cost >= 0),
  updated_at  timestamptz default now(),
  unique (tenant_id, vendor_id, material_id)
);

create index if not exists idx_vp_material on vendor_prices (tenant_id, material_id);
create index if not exists idx_vp_vendor   on vendor_prices (tenant_id, vendor_id);
create index if not exists idx_mat_cat     on materials (tenant_id, category);

-- ---------- BEST-PRICE VIEW ----------

create or replace view v_material_best as
select distinct on (vp.tenant_id, vp.material_id)
  vp.tenant_id, vp.material_id, vp.vendor_id, vp.unit_cost, vp.updated_at
from vendor_prices vp
order by vp.tenant_id, vp.material_id, vp.unit_cost asc;

-- ---------- ESTIMATOR / AI-AGENT CONTRACT ----------

create or replace function get_material_cost(p_material_id uuid)
returns table (material text, category text, sku text, unit text,
               unit_cost numeric, vendor text, is_best boolean, updated_at timestamptz)
language sql stable as $$
  select m.name, m.category, vp.sku, m.unit, vp.unit_cost, v.name,
         (vp.unit_cost = b.unit_cost) as is_best, vp.updated_at
  from vendor_prices vp
  join materials m on m.id = vp.material_id
  join vendors  v on v.id = vp.vendor_id
  left join v_material_best b on b.material_id = vp.material_id
  where vp.material_id = p_material_id
  order by vp.unit_cost asc;
$$;

-- ---------- ROW-LEVEL SECURITY ----------

alter table vendors        enable row level security;
alter table materials      enable row level security;
alter table vendor_prices  enable row level security;

-- read: any user in the tenant
create policy read_vendors  on vendors       for select using (tenant_id = current_tenant_id());
create policy read_mats     on materials     for select using (tenant_id = current_tenant_id());
create policy read_prices   on vendor_prices for select using (tenant_id = current_tenant_id());

-- write: admin or estimator only
create policy write_vendors on vendors for all
  using (tenant_id = current_tenant_id() and current_role() in ('admin','estimator'))
  with check (tenant_id = current_tenant_id() and current_role() in ('admin','estimator'));

create policy write_mats on materials for all
  using (tenant_id = current_tenant_id() and current_role() in ('admin','estimator'))
  with check (tenant_id = current_tenant_id() and current_role() in ('admin','estimator'));

create policy write_prices on vendor_prices for all
  using (tenant_id = current_tenant_id() and current_role() in ('admin','estimator'))
  with check (tenant_id = current_tenant_id() and current_role() in ('admin','estimator'));

-- ============================================================
--  Stale detection is computed, not stored:
--    updated_at < now() - interval '45 days'
-- ============================================================
