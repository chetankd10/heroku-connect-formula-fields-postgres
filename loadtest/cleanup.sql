-- Remove exactly the rows created by seed.sql (still not written back to Salesforce).
set xmlbinary = 'hex';
delete from salesforce.contact where sfid like 'LTC%';
delete from salesforce.account where sfid like 'LTA%';
select formula_calc.rebuild_all();
