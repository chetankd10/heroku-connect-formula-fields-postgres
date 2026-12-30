-- Compare Salesforce's own formula values (CSV from `sf data query`) with Postgres. Run: psql -v csv=/path/sf_formulas.csv -f sf_compare.sql
create temp table sf_truth(id text, acct text, age int, mins int);
\set cmd '\\copy sf_truth from ' :'csv' ' csv header'
:cmd
\echo '### Salesforce own values vs Heroku-Connect-synced columns vs Option 2 stored tables'
select count(*) as contacts,
  count(*) filter (where c.acct_name_f__c is distinct from t.acct) as hc_acct_name_diff,
  count(*) filter (where c.age_days_f__c is distinct from t.age) as hc_age_diff,
  count(*) filter (where f.acct_name_f__c is distinct from t.acct) as opt2_acct_name_diff,
  count(*) filter (where f.age_days_f__c is distinct from t.age) as opt2_age_diff,
  max(abs(c.mins_since_created_f__c - t.mins)) as hc_mins_max_gap_vs_now_SF,
  max(abs(f.mins_since_created_f__c::numeric - t.mins)) as opt2_mins_max_gap_vs_now_SF
from salesforce.contact c join sf_truth t on t.id=c.sfid join formula_calc.contact_formula f on f.row_id=c.id;
