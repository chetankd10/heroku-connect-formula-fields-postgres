-- Test accounts + contacts, written as Heroku Connect itself would write them
-- (xmlbinary = 'hex'): marked SYNCED and NOT queued for write-back, so nothing reaches Salesforce.
-- Ids start with LTA / LTC so cleanup.sql can remove exactly these rows.
-- Usage: psql -v contacts=10000 -v accounts=1000 -f seed.sql   (defaults: 1000 contacts, 100 accounts)
\if :{?contacts}
\else
  \set contacts 1000
\endif
\if :{?accounts}
\else
  \set accounts 100
\endif
set xmlbinary = 'hex';
\timing on
insert into salesforce.account (sfid, name, createddate, systemmodstamp, isdeleted, customer_id__c, name_len_f__c)
select 'LTA' || lpad(g::text, 15, '0'), 'LoadTest Account ' || g,
       (now() at time zone 'utc') - interval '200 days', (now() at time zone 'utc') - interval '3 hours',
       false, 'LT' || g, length('LoadTest Account ' || g)
from generate_series(1, :accounts) g;

-- "stored" formula values = what Heroku Connect would have synced 3 hours ago.
-- Every 10th contact carries a stale account name (as if its account had been renamed since).
insert into salesforce.contact (sfid, lastname, accountid, createddate, systemmodstamp, isdeleted,
                                acct_name_f__c, age_days_f__c, mins_since_created_f__c)
select 'LTC' || lpad(g::text, 15, '0'), 'LoadTest' || g,
       'LTA' || lpad(((g % :accounts) + 1)::text, 15, '0'),
       c.created, (now() at time zone 'utc') - interval '3 hours', false,
       case when g % 10 = 0 then 'STALE NAME' else 'LoadTest Account ' || ((g % :accounts) + 1) end,
       ((now() at time zone 'utc' - interval '3 hours')::date - c.created::date)::double precision,
       round(extract(epoch from ((now() at time zone 'utc' - interval '3 hours') - c.created)) / 60.0)
from generate_series(1, :contacts) g
cross join lateral (select (now() at time zone 'utc') - (g % 400) * interval '1 day' - (g % 1440) * interval '1 minute' as created) c;
