'use strict';
const { Pool } = require('pg');

function makePool() {
  const url = process.env.DATABASE_URL;
  if (!url) throw new Error('DATABASE_URL is required');
  const local = /localhost|127\.0\.0\.1/.test(url);
  return new Pool({ connectionString: url, ssl: local ? false : { rejectUnauthorized: false }, max: 5 });
}

const DDL = `
create schema if not exists formula_calc;
create table if not exists formula_calc.sf_field (
  obj text not null, name text not null, type text not null,
  relationship_name text, reference_to text[], calculated boolean not null default false,
  primary key (obj, name));
create table if not exists formula_calc.sf_formula (
  obj text not null, field text not null, formula text not null,
  source text not null, synced_at timestamptz not null default now(),
  primary key (obj, field));`;

async function migrate(pool) { await pool.query(DDL); }

// Objects mapped by Heroku Connect = tables in the salesforce schema (minus internal ones).
async function mappedObjects(pool) {
  const { rows } = await pool.query(
    `select table_name from information_schema.tables
      where table_schema = 'salesforce' and table_name !~ '^_' order by 1`);
  return rows.map(r => r.table_name);
}

async function loadMeta(pool) {
  const { rows } = await pool.query('select * from formula_calc.sf_field');
  const objects = {};
  for (const r of rows) {
    const o = (objects[r.obj.toLowerCase()] ||= { name: r.obj, fields: {} });
    o.fields[r.name.toLowerCase()] = { name: r.name, type: r.type, relationshipName: r.relationship_name,
      referenceTo: r.reference_to || [], calculated: r.calculated };
  }
  return { objects };
}

module.exports = { makePool, migrate, mappedObjects, loadMeta };
