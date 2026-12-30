-- SQL checks for the load test (Options 1 and 2). Run after seed.sql.
-- Usage: psql -v renamed=200 -f checks.sql     (renamed = number of accounts to rename; default 20)
\if :{?renamed}
\else
  \set renamed 20
\endif
\timing on
\echo '### A. Option 2 stored tables vs ground truth (expect all 0)'
select count(*) as contacts_checked,
  count(*) filter (where f.acct_name_f__c is distinct from a.name) as acct_name_wrong,
  count(*) filter (where f.age_days_f__c <> ((now() at time zone 'utc')::date - c.createddate::date)) as age_wrong
from formula_calc.contact_formula f join salesforce.contact c on c.id = f.row_id
left join salesforce.account a on a.sfid = c.accountid;
\echo '### B. Option 1 drift vs seeded "synced" values (expect: 1 in 10 contacts / 0 / all)'
select count(*) as checked, count(*) filter (where cross_object_stale) as acct_name_stale,
       count(*) filter (where live_age_days <> synced_age_days) as age_days_stale,
       count(*) filter (where mins_behind <> 0) as mins_stale
from formula_calc.contact_drift where sfid like 'LTC%';
\echo '### C. Cross-object trigger: rename accounts (children updated must equal expected, mismatches 0)'
set xmlbinary = 'hex';
update salesforce.account set name = name || ' RENAMED'
 where sfid in (select sfid from salesforce.account where sfid like 'LTA%' order by sfid limit :renamed);
select count(*) as children_updated_by_trigger from formula_calc.contact_formula where acct_name_f__c like '%RENAMED';
select count(*) as expected from salesforce.contact c join salesforce.account a on a.sfid = c.accountid where a.name like '%RENAMED';
select count(*) as mismatches_vs_base from formula_calc.contact_formula f join salesforce.contact c on c.id = f.row_id
  join salesforce.account a on a.sfid = c.accountid where f.acct_name_f__c is distinct from a.name;
\echo '### D. Time-dependent refresh'
select formula_calc.refresh_time_formulas() as rows_refreshed;
\echo '### E. Option 1 view reads all contacts'
select count(*), count(acct_name_f__c) from formula_calc.contact_calc;
