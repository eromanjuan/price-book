# Price Book — Developer Handoff

**For:** Sean, Joshua
**Feature:** Price Book (Estimating group)
**Stack:** vanilla JS SPA + Supabase (Postgres + RLS)
**Visual source of truth:** `command-center-pricebook.html` — the prototype is presentation-layer only (in-memory JS). This doc is how we make it real.

---

## 1. What it is

A tenant-scoped vendor cost catalog. Each **vendor** (supply house, lumber yard, distributor) has a list of **prices** for materials. The same material can exist at multiple vendors at different costs — the system flags the lowest. The Estimator and the AI quote agent read costs from here.

**Hard rule:** the Price Book stores **cost only**. Sell price is never stored here — margin tiers apply downstream in the Estimator. Don't let anyone add a "sell price" column.

---

## 2. Data model

Three tables. Canonical `materials` so the same item across vendors rolls up for best-price and so the AI agent can match a takeoff line to one material.

```sql
-- vendors: a cost source
create table vendors (
  id           uuid primary key default gen_random_uuid(),
  tenant_id    uuid not null references tenants(id),
  name         text not null,
  type         text not null check (type in ('supply_house','lumber_yard','distributor','manufacturer')),
  account_ref  text,                       -- account #, rep, branch
  color        text default '#ED4E0D',
  last_synced_at timestamptz,
  created_at   timestamptz default now()
);

-- materials: the canonical item (one row per real material)
create table materials (
  id         uuid primary key default gen_random_uuid(),
  tenant_id  uuid not null references tenants(id),
  name       text not null,
  category   text,
  unit       text not null,                -- square, roll, piece, bundle, sheet, box, each
  created_at timestamptz default now(),
  unique (tenant_id, name)
);

-- vendor_prices: one material's cost at one vendor
create table vendor_prices (
  id          uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null references tenants(id),
  material_id uuid not null references materials(id) on delete cascade,
  vendor_id   uuid not null references vendors(id) on delete cascade,
  sku         text,
  unit_cost   numeric(10,2) not null check (unit_cost >= 0),
  updated_at  timestamptz default now(),
  unique (tenant_id, vendor_id, material_id)   -- one price per vendor per material
);

create index on vendor_prices (tenant_id, material_id);
create index on vendor_prices (tenant_id, vendor_id);
create index on materials (tenant_id, category);
```

**Stale detection** is computed, not stored: `updated_at < now() - interval '45 days'`.

**Best price** is a view, not a column (stays correct automatically):

```sql
create view v_material_best as
select distinct on (vp.tenant_id, vp.material_id)
  vp.tenant_id, vp.material_id, vp.vendor_id, vp.unit_cost, vp.updated_at
from vendor_prices vp
order by vp.tenant_id, vp.material_id, vp.unit_cost asc;
```

---

## 3. Multi-tenant + roles (RLS — required from day one)

Every table is scoped by `tenant_id`. Enable RLS on all three.

```sql
alter table vendors enable row level security;
alter table materials enable row level security;
alter table vendor_prices enable row level security;

-- read: anyone in the tenant
create policy read_tenant on vendor_prices for select
  using (tenant_id = current_tenant_id());

-- write: admin or estimator only
create policy write_estimating on vendor_prices for all
  using (tenant_id = current_tenant_id() and current_role() in ('admin','estimator'))
  with check (tenant_id = current_tenant_id() and current_role() in ('admin','estimator'));
```

Repeat read/write policies for `vendors` and `materials`. (`current_tenant_id()` / `current_role()` = our existing JWT-claim helpers — reuse what Contacts/Quotes use.)

**Role matrix:**

| Role | View | Add/edit vendors & prices | Import |
|---|---|---|---|
| admin | ✓ | ✓ | ✓ |
| estimator | ✓ | ✓ | ✓ |
| closer | ✓ | — | — |
| field/other | — | — | — |

---

## 4. Estimator / AI-agent contract

This is the only shape downstream consumers depend on. Expose it as an RPC so the Estimator and the agent both call one thing:

```sql
create function get_material_cost(p_material_id uuid)
returns table (material text, category text, sku text, unit text,
               unit_cost numeric, vendor text, is_best boolean, updated_at timestamptz)
language sql stable as $$
  select m.name, m.category, vp.sku, m.unit, vp.unit_cost, v.name,
         (vp.unit_cost = b.unit_cost) as is_best, vp.updated_at
  from vendor_prices vp
  join materials m on m.id = vp.material_id
  join vendors v on v.id = vp.vendor_id
  left join v_material_best b on b.material_id = vp.material_id
  where vp.material_id = p_material_id
  order by vp.unit_cost asc;
$$;
```

Agent flow: takeoff line → match to `material_id` → take the `is_best = true` row → that `unit_cost` flows into the Estimator → margin tier turns cost into the quote. The agent never sees sell price.

JSON the agent consumes per row:
```json
{ "material":"GAF Timberline HDZ", "category":"Shingles", "sku":"GAF-HDZ",
  "unit":"square", "unit_cost":118.90, "vendor":"ABC Supply",
  "is_best":true, "updated_at":"2026-06-24", "tenant_id":"…" }
```

---

## 5. Import pipeline

Button → file drop → parse → map → upsert.

1. **Upload** CSV / XLSX / vendor PDF to a Supabase Storage bucket (`price-imports/{tenant}/…`).
2. **Parse:** CSV/XLSX parse client-side or in an Edge Function. PDF → Edge Function calls the AI parser → returns normalized JSON rows.
3. **Column map:** auto-detect (Description→name, Part #→sku, UOM→unit, Net Price→unit_cost), show the mapping for confirmation (see prototype modal).
4. **Upsert** keyed on `(tenant_id, vendor_id, sku)`:
   - match/create `materials` row by name;
   - upsert `vendor_prices`, stamp `updated_at = now()`;
   - set `vendors.last_synced_at = now()`.
5. Return a count → toast "Imported N rows."

Idempotent: re-importing the same sheet updates prices, doesn't duplicate.

---

## 6. UI build (maps to prototype)

Lives under the **Estimating** sidebar group as **Price Book** (next to Estimator and Proposals). Two tabs:

- **Vendors** — card grid; click a vendor → its catalog table. Card shows material count + last-synced (amber if stale).
- **All materials** — flat table across vendors: Material, Category, SKU, Unit, Unit cost, Vendor, Updated. Search + category filter. `best` badge on the lowest-cost row per material; amber date when stale.

Actions: Add vendor, Add material, Import prices, inline-edit cost (click → input → Enter commits + re-stamps date), delete row. All wire to the Supabase calls above; re-fetch `v_material_best` after any write so badges stay correct.

---

## 7. Acceptance criteria

- [ ] Tables + view + RPC + RLS deployed; verified a user from tenant A cannot read tenant B's prices.
- [ ] closer role can view but not edit; estimator/admin can edit.
- [ ] Add vendor / add material / edit cost / delete persist to Supabase and survive refresh.
- [ ] Import upserts (no dupes on re-import), stamps `updated_at` and `last_synced_at`.
- [ ] `best` badge always reflects the true lowest cost after edits/imports.
- [ ] Prices older than 45 days flag amber; stale count on the header tile is accurate.
- [ ] Estimator pulls `unit_cost` via `get_material_cost` — confirmed end-to-end on one line item.

---

## 8. Phase 2 (not now)

- Price history (track each cost change with effective date).
- "Preferred vendor" override so best-price isn't purely lowest-cost (account pricing, delivery, relationship).
- QBO item sync (Kristine's AR side).
- Seed/starter price book Lumen ships to new SaaS tenants.

---

## Open decisions for Abraham

1. **Tenant scope** — confirmed each tenant owns its own vendors/prices. Want a Lumen-provided starter catalog for new operators, or every tenant builds from zero?
2. **Best-price logic** — pure lowest-cost (current), or add preferred-vendor override in v1?
3. **Placement** — Price Book as a visible Estimating nav item (current), or quieter under Settings with a link from the Estimator?
