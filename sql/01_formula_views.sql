-- Postgres-side formula fields for Heroku Connect.
-- Heroku Connect syncs formula columns only when SystemModstamp changes, so
-- cross-object and time-dependent formulas go stale. These views recompute the
-- formulas at query time from base fields, so they are never stale.
-- Nothing here writes to the Heroku Connect mapped tables (formula columns are
-- read-only in Salesforce, and writes would just be rejected or overwritten).
--
-- Source formulas (reverse-engineered from the synced values):
--   Contact.acct_name_f__c         = Account.Name                      (cross-object)
--   Account.name_len_f__c          = LEN(Name)                         (same-object)
--   Contact.age_days_f__c          = TODAY() - DATEVALUE(CreatedDate)  (time-dependent)
--   Contact.mins_since_created_f__c = (NOW() - CreatedDate) * 1440     (time-dependent)
-- Heroku Connect stores timestamps in UTC.

create schema if not exists formula_calc;

-- Same-object: derived from columns on the same row.
create or replace view formula_calc.account_calc as
select
  a.sfid,
  a.name,
  length(a.name)::double precision as name_len_f__c
from salesforce.account a
where coalesce(a.isdeleted, false) = false;

-- Cross-object (join to parent) + time-dependent (clock at query time).
create or replace view formula_calc.contact_calc as
select
  c.sfid,
  c.lastname,
  c.accountid,
  a.name as acct_name_f__c,
  ((now() at time zone 'utc')::date - c.createddate::date)::double precision
    as age_days_f__c,
  (extract(epoch from ((now() at time zone 'utc') - c.createddate)) / 60.0)
    as mins_since_created_f__c
from salesforce.contact c
left join salesforce.account a on a.sfid = c.accountid
where coalesce(c.isdeleted, false) = false;

-- Drift report: where the value Heroku Connect last synced differs from the
-- live Postgres calculation. Rows with cross_object_stale = true are the ones
-- Heroku Connect will never fix on its own.
create or replace view formula_calc.contact_drift as
select
  c.sfid,
  c.acct_name_f__c            as synced_acct_name,
  k.acct_name_f__c            as live_acct_name,
  (c.acct_name_f__c is distinct from k.acct_name_f__c) as cross_object_stale,
  c.age_days_f__c             as synced_age_days,
  k.age_days_f__c             as live_age_days,
  round((k.mins_since_created_f__c - c.mins_since_created_f__c)::numeric, 0)
                              as mins_behind
from salesforce.contact c
join formula_calc.contact_calc k using (sfid);
