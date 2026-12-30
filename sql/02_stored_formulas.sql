-- Config-driven stored formula engine. Formulas are rows in formula_calc.formula_def;
-- install(obj) builds the table + triggers, so adding a formula needs no new trigger code.
--
--   formula_object  one row per Salesforce object with formulas (table in schema salesforce)
--                   joins = SQL join clauses after "from salesforce.<obj> r" (parents, grandparents...)
--   formula_dep     every joined table whose changes must recalculate the object,
--                   as (alias used in joins, table name)
--   formula_def     one row per formula column: Postgres type + SQL expression using the
--                   aliases (r = the row itself). time_dependent = true => recalculated by
--                   formula_calc.refresh_time_formulas() on a schedule.
-- Nothing is written to the Heroku Connect tables, so nothing syncs back to Salesforce.

create schema if not exists formula_calc;

-- Remove the earlier hard-coded version if present.
drop trigger  if exists formula_calc_contact on salesforce.contact;
drop trigger  if exists formula_calc_account on salesforce.account;
drop function if exists formula_calc.trg_contact();
drop function if exists formula_calc.trg_account();
drop function if exists formula_calc.upsert_contact(integer);
drop table    if exists formula_calc.contact_formula, formula_calc.account_formula;

create table if not exists formula_calc.formula_object (
  obj    text primary key,
  joins  text not null default ''
);
create table if not exists formula_calc.formula_dep (
  obj        text not null references formula_calc.formula_object,
  alias      text not null,
  dep_table  text not null,
  primary key (obj, alias)
);
create table if not exists formula_calc.formula_def (
  obj             text not null references formula_calc.formula_object,
  col             text not null,
  sqltype         text not null,
  expr            text not null,
  time_dependent  boolean not null default false,
  primary key (obj, col)
);

-- Recalculate rows of one object. p_filter is a WHERE clause over the aliases.
create or replace function formula_calc.rebuild(p_obj text, p_filter text default 'true')
returns bigint language plpgsql as $$
declare
  v_joins text; v_sel text; v_cols text; v_sets text; n bigint;
begin
  select joins into v_joins from formula_calc.formula_object where obj = p_obj;
  if not found then raise exception 'unknown formula object %', p_obj; end if;
  select string_agg(format('(%s)::%s', expr, sqltype), ', ' order by col),
         string_agg(format('%I', col), ', ' order by col),
         string_agg(format('%1$I = excluded.%1$I', col), ', ' order by col)
    into v_sel, v_cols, v_sets
    from formula_calc.formula_def where obj = p_obj;
  execute format(
    'insert into formula_calc.%1$I (row_id, sfid, calculated_at, %2$s)
       select r.id, r.sfid, now(), %3$s from salesforce.%4$I r %5$s where %6$s
     on conflict (row_id) do update set sfid = excluded.sfid,
       calculated_at = excluded.calculated_at, %7$s',
    p_obj || '_formula', v_cols, v_sel, p_obj, v_joins, p_filter, v_sets);
  get diagnostics n = row_count;
  return n;
end $$;

-- Generic trigger. Args: object name, alias that this table plays ('r' = the row itself).
create or replace function formula_calc.trg() returns trigger
language plpgsql as $$
declare v_obj text := tg_argv[0]; v_alias text := tg_argv[1]; v_id integer;
begin
  if tg_op = 'DELETE' then v_id := old.id; else v_id := new.id; end if;
  if v_alias = 'r' and tg_op = 'DELETE' then
    execute format('delete from formula_calc.%I where row_id = $1', v_obj || '_formula') using v_id;
  else
    perform formula_calc.rebuild(v_obj, format('%I.id = %s', v_alias, v_id));
  end if;
  return null;
end $$;

-- Build the table and triggers for one object from its config, then backfill.
create or replace function formula_calc.install(p_obj text) returns void
language plpgsql as $$
declare d record;
begin
  if not exists (select 1 from formula_calc.formula_def where obj = p_obj) then
    raise exception 'no formulas configured for %', p_obj;
  end if;
  execute format('create table if not exists formula_calc.%I (
      row_id integer primary key, sfid varchar(18),
      calculated_at timestamptz not null default now())', p_obj || '_formula');
  for d in select col, sqltype from formula_calc.formula_def where obj = p_obj loop
    execute format('alter table formula_calc.%I add column if not exists %I %s',
                   p_obj || '_formula', d.col, d.sqltype);
  end loop;

  execute format('drop trigger if exists %I on salesforce.%I', 'fc_' || p_obj || '_r', p_obj);
  execute format('create trigger %I after insert or update or delete on salesforce.%I
                  for each row execute function formula_calc.trg(%L, %L)',
                 'fc_' || p_obj || '_r', p_obj, p_obj, 'r');
  for d in select alias, dep_table from formula_calc.formula_dep where obj = p_obj loop
    execute format('drop trigger if exists %I on salesforce.%I',
                   'fc_' || p_obj || '_' || d.alias, d.dep_table);
    execute format('create trigger %I after insert or update or delete on salesforce.%I
                    for each row execute function formula_calc.trg(%L, %L)',
                   'fc_' || p_obj || '_' || d.alias, d.dep_table, p_obj, d.alias);
  end loop;
  perform formula_calc.rebuild(p_obj);
end $$;

-- Time-dependent formulas: recalculate objects that have any. Returns rows updated.
create or replace function formula_calc.refresh_time_formulas() returns bigint
language plpgsql as $$
declare o record; n bigint := 0;
begin
  for o in select distinct obj from formula_calc.formula_def where time_dependent loop
    n := n + formula_calc.rebuild(o.obj);
  end loop;
  return n;
end $$;

-- Backfill / repair everything, including removing rows for deleted records.
create or replace function formula_calc.rebuild_all() returns void
language plpgsql as $$
declare o record;
begin
  for o in select obj from formula_calc.formula_object loop
    perform formula_calc.rebuild(o.obj);
    execute format('delete from formula_calc.%1$I f where not exists
      (select 1 from salesforce.%2$I r where r.id = f.row_id)', o.obj || '_formula', o.obj);
  end loop;
end $$;
