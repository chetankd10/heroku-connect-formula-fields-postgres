-- Checks on records created in Salesforce and synced down by Heroku Connect (names start with SFLoad).
\timing on
\echo '### 1. What Heroku Connect wrote: rows, sync status, formula values populated'
select count(*) as contacts, count(*) filter (where _hc_lastop='SYNCED') as synced,
       count(*) filter (where acct_name_f__c is not null) as acct_name_populated,
       count(*) filter (where acct_name_f__c = 'SFLoad Account ' || ((substring(lastname from 7)::int % 100) + 1)) as acct_name_correct
from salesforce.contact where lastname like 'SFLoad%';
\echo '### 2. Option 2 stored tables vs ground truth for the synced rows (expect 0 wrong)'
select count(*) as checked,
  count(*) filter (where f.acct_name_f__c is distinct from a.name) as acct_name_wrong,
  count(*) filter (where f.age_days_f__c <> ((now() at time zone 'utc')::date - c.createddate::date)) as age_wrong
from formula_calc.contact_formula f join salesforce.contact c on c.id=f.row_id left join salesforce.account a on a.sfid=c.accountid
where c.lastname like 'SFLoad%';
\echo '### 3. Option 1 drift: what Heroku Connect synced vs live value (before any rename)'
select count(*) as checked, count(*) filter (where d.cross_object_stale) as acct_name_stale,
       count(*) filter (where d.live_age_days <> d.synced_age_days) as age_days_stale,
       count(*) filter (where d.mins_behind <> 0) as mins_stale, max(d.mins_behind) as max_mins_behind
from formula_calc.contact_drift d join salesforce.contact c on c.sfid=d.sfid where c.lastname like 'SFLoad%';
