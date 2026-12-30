-- Stored (materialised) formula values, calculated inside Postgres.
-- Unlike the views in 01_formula_views.sql, values are written to real tables
-- (so they can be indexed, joined and exported) and kept current by:
--   * triggers on the Heroku Connect tables  -> same-object and cross-object
--   * formula_calc.refresh_time_formulas()   -> time-dependent (run on a schedule)
-- Nothing is written to the Heroku Connect tables themselves, so nothing syncs
-- back to Salesforce.

create schema if not exists formula_calc;

create table if not exists formula_calc.account_formula (
  account_id      integer primary key,   -- salesforce.account.id
  sfid            varchar(18),
  name_len_f__c   double precision,      -- same-object: LEN(Name)
  calculated_at   timestamptz not null default now()
);

create table if not exists formula_calc.contact_formula (
  contact_id               integer primary key,  -- salesforce.contact.id
  sfid                     varchar(18),
  accountid                varchar(18),
  acct_name_f__c           varchar(1300),        -- cross-object: Account.Name
  age_days_f__c            double precision,     -- time-dependent: TODAY() - created
  mins_since_created_f__c  double precision,     -- time-dependent: NOW() - created
  calculated_at            timestamptz not null default now()
);
create index if not exists contact_formula_accountid_idx on formula_calc.contact_formula (accountid);
create index if not exists contact_formula_sfid_idx on formula_calc.contact_formula (sfid);

-- Calculate one contact row from base fields.
create or replace function formula_calc.upsert_contact(p_id integer) returns void
language sql as $$
  insert into formula_calc.contact_formula
    (contact_id, sfid, accountid, acct_name_f__c, age_days_f__c, mins_since_created_f__c, calculated_at)
  select c.id, c.sfid, c.accountid, a.name,
         ((now() at time zone 'utc')::date - c.createddate::date)::double precision,
         extract(epoch from ((now() at time zone 'utc') - c.createddate)) / 60.0,
         now()
  from salesforce.contact c
  left join salesforce.account a on a.sfid = c.accountid
  where c.id = p_id
  on conflict (contact_id) do update set
    sfid = excluded.sfid, accountid = excluded.accountid,
    acct_name_f__c = excluded.acct_name_f__c,
    age_days_f__c = excluded.age_days_f__c,
    mins_since_created_f__c = excluded.mins_since_created_f__c,
    calculated_at = excluded.calculated_at;
$$;

-- Contact trigger: recalculate the row whenever Heroku Connect (or an app) writes it.
create or replace function formula_calc.trg_contact() returns trigger
language plpgsql as $$
begin
  if tg_op = 'DELETE' then
    delete from formula_calc.contact_formula where contact_id = old.id;
    return old;
  end if;
  perform formula_calc.upsert_contact(new.id);
  return new;
end $$;

-- Account trigger: same-object value for the account, and cross-object value
-- for every child contact. This is the part Heroku Connect cannot do, because a
-- parent change never touches the child's SystemModstamp.
create or replace function formula_calc.trg_account() returns trigger
language plpgsql as $$
begin
  if tg_op = 'DELETE' then
    delete from formula_calc.account_formula where account_id = old.id;
    update formula_calc.contact_formula set acct_name_f__c = null, calculated_at = now()
      where accountid = old.sfid;
    return old;
  end if;

  insert into formula_calc.account_formula (account_id, sfid, name_len_f__c, calculated_at)
  values (new.id, new.sfid, length(new.name), now())
  on conflict (account_id) do update set
    sfid = excluded.sfid, name_len_f__c = excluded.name_len_f__c, calculated_at = excluded.calculated_at;

  if tg_op = 'INSERT' or new.name is distinct from old.name or new.sfid is distinct from old.sfid then
    update formula_calc.contact_formula
       set acct_name_f__c = new.name, calculated_at = now()
     where accountid = new.sfid and new.sfid is not null;
  end if;
  return new;
end $$;

drop trigger if exists formula_calc_contact on salesforce.contact;
create trigger formula_calc_contact
  after insert or update or delete on salesforce.contact
  for each row execute function formula_calc.trg_contact();

drop trigger if exists formula_calc_account on salesforce.account;
create trigger formula_calc_account
  after insert or update or delete on salesforce.account
  for each row execute function formula_calc.trg_account();

-- Time-dependent formulas: no row changes, so recalculate on a schedule.
-- Only touches the two time columns. Returns the number of rows updated.
create or replace function formula_calc.refresh_time_formulas() returns bigint
language plpgsql as $$
declare n bigint;
begin
  update formula_calc.contact_formula f set
    age_days_f__c = ((now() at time zone 'utc')::date - c.createddate::date)::double precision,
    mins_since_created_f__c = extract(epoch from ((now() at time zone 'utc') - c.createddate)) / 60.0,
    calculated_at = now()
  from salesforce.contact c
  where c.id = f.contact_id;
  get diagnostics n = row_count;
  return n;
end $$;

-- Full backfill / repair. Safe to re-run.
create or replace function formula_calc.rebuild_all() returns void
language plpgsql as $$
begin
  insert into formula_calc.account_formula (account_id, sfid, name_len_f__c, calculated_at)
  select id, sfid, length(name), now() from salesforce.account
  on conflict (account_id) do update set
    sfid = excluded.sfid, name_len_f__c = excluded.name_len_f__c, calculated_at = excluded.calculated_at;
  delete from formula_calc.account_formula f
   where not exists (select 1 from salesforce.account a where a.id = f.account_id);

  perform formula_calc.upsert_contact(id) from salesforce.contact;
  delete from formula_calc.contact_formula f
   where not exists (select 1 from salesforce.contact c where c.id = f.contact_id);
end $$;

select formula_calc.rebuild_all();
