-- Demo config: the four formula fields in this org. Copy the pattern for new formulas.
insert into formula_calc.formula_object (obj, joins) values
  ('account', ''),
  ('contact', 'left join salesforce.account p on p.sfid = r.accountid')
on conflict (obj) do update set joins = excluded.joins;

insert into formula_calc.formula_dep (obj, alias, dep_table) values
  ('contact', 'p', 'account')
on conflict do nothing;

insert into formula_calc.formula_def (obj, col, sqltype, expr, time_dependent) values
  ('account', 'name_len_f__c',          'double precision', 'length(r.name)', false),
  ('contact', 'acct_name_f__c',         'varchar(1300)',    'p.name', false),
  ('contact', 'age_days_f__c',          'double precision',
     $e$(now() at time zone 'utc')::date - r.createddate::date$e$, true),
  ('contact', 'mins_since_created_f__c','double precision',
     $e$extract(epoch from ((now() at time zone 'utc') - r.createddate)) / 60.0$e$, true)
on conflict (obj, col) do update set
  sqltype = excluded.sqltype, expr = excluded.expr, time_dependent = excluded.time_dependent;

select formula_calc.install('account');
select formula_calc.install('contact');
