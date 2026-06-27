# Price Book — Handoff Package

Build the **Price Book** into the Command Center (Estimating group, next to Estimator & Proposals).

## What's in here

| File | What it is |
|---|---|
| `PRICE-BOOK-HANDOFF.md` | The full spec — data model, RLS, import pipeline, UI mapping, acceptance criteria. **Start here.** |
| `schema.sql` | Runnable Supabase schema — tables, best-price view, `get_material_cost` RPC, RLS policies. Apply in order. |
| `prototype.html` | Interactive visual reference. Open in a browser. Presentation-layer only (in-memory JS) — your job is to wire the same UI to Supabase. |

## Order of work

1. Read `PRICE-BOOK-HANDOFF.md`.
2. Apply `schema.sql` to a Supabase branch. Confirm RLS: a user in tenant A can't read tenant B's prices.
3. Build the UI to match `prototype.html` — two tabs (Vendors / All materials), add/edit/delete, inline cost edit, import.
4. Wire the Estimator to call `get_material_cost(material_id)` for the cost line.
5. Run the acceptance checklist at the bottom of the spec.

## Don't

- Don't store sell price here. Cost only — margin tiers apply in the Estimator.
- Don't reinvent the role keys. Reuse the same `current_tenant_id()` / `current_role()` helpers as Contacts/Quotes.
- Don't compute "best price" as a stored column. Use the view so it stays correct after edits.

## Decisions pending from Abraham (don't block on these — defaults noted)

1. Tenant scope — default: each tenant builds its own catalog.
2. Best-price — default: pure lowest cost (preferred-vendor override is Phase 2).
3. Placement — default: visible Estimating nav item.
