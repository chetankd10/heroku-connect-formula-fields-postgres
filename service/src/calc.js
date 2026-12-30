'use strict';
const { compile, tokenize } = require('./formula');
const { loadMeta } = require('./db');

const qi = s => '"' + s.toLowerCase().replace(/"/g, '""') + '"';
const KINDS = new Set(['self', 'cross-object', 'time-dependent']);

async function formulasFor(pool, object) {
  const { rows } = await pool.query(
    'select field, formula, source, synced_at from formula_calc.sf_formula where lower(obj) = lower($1) order by field', [object]);
  return rows;
}

// API 1: get formula fields
async function getFormulaFields(pool, object, debug = false) {
  const meta = await loadMeta(pool);
  const rows = await formulasFor(pool, object);
  const fields = rows.map(r => {
    const c = compile(r.formula, object, meta);
    const out = { field: r.field, formula: r.formula, source: r.source, kind: c.kind, supported: c.supported, unsupported: c.unsupported };
    if (debug) { out.sql = c.sql; out.joins = c.joins; try { out.tokens = tokenize(r.formula).map(t => ({ type: t.t, value: t.v })); } catch (e) { out.tokens = []; } }
    return out;
  });
  return { object, count: fields.length, formulas: fields };
}

const norm = v => v instanceof Date ? v.toISOString() : v;
const same = (a, b) => {
  if (a == null && b == null) return true;
  if (typeof a === 'number' && typeof b === 'number') return Math.abs(a - b) <= 1e-6 * Math.max(1, Math.abs(a), Math.abs(b));
  return norm(a) === norm(b);
};

// API 2: calculate formulas
// fields: ['*'] or names; ids: Salesforce ids (sfid); maxAgeMinutes: lazy evaluation for self-reference,
// non-time formulas on records modified more recently than this (their stored value is still correct).
async function calculate(pool, { object, fields = ['*'], ids, limit = 100, debug = false, maxAgeMinutes = 0 }) {
  if (!/^[A-Za-z0-9_]+$/.test(object || '')) throw Object.assign(new Error('invalid object'), { status: 400 });
  const meta = await loadMeta(pool);
  const all = await formulasFor(pool, object);
  const want = fields.includes('*') ? all : all.filter(f => fields.some(x => x.toLowerCase() === f.field.toLowerCase()));
  const unknown = fields.filter(x => x !== '*' && !all.some(f => f.field.toLowerCase() === x.toLowerCase()));
  const table = 'salesforce.' + qi(object);
  const { rows: cols } = await pool.query(
    `select column_name from information_schema.columns where table_schema='salesforce' and table_name=$1`, [object.toLowerCase()]);
  const have = new Set(cols.map(c => c.column_name));
  if (!have.size) throw Object.assign(new Error('object is not synced to Postgres: ' + object), { status: 404 });

  const results = new Map(); const fieldInfo = {}; const dbg = [];
  const cap = Math.min(Math.max(parseInt(limit, 10) || 100, 1), 100000);
  for (const f of want) {
    const c = compile(f.formula, object, meta);
    fieldInfo[f.field] = { kind: c.kind, supported: c.supported, unsupported: c.unsupported };
    if (!c.supported) continue;
    const stored = have.has(f.field.toLowerCase()) ? `r.${qi(f.field)}` : 'null';
    const lazy = c.kind === 'self' && maxAgeMinutes > 0;
    const recent = `((now() at time zone 'utc') - r.systemmodstamp) < make_interval(mins => $2::int)`;
    const calcExpr = lazy ? `case when ${recent} then ${stored} else (${c.sql}) end` : c.sql;
    const sql = `select r.sfid, r.systemmodstamp, ${stored} as stored, ${calcExpr} as calculated,
        ${lazy ? `not (${recent})` : 'true'} as recalculated,
        extract(epoch from ((now() at time zone 'utc') - r.systemmodstamp)) / 60 as age_minutes
      from ${table} r ${c.joins.join(' ')}
      where ${ids && ids.length ? 'r.sfid = any($1::text[])' : '$1::text[] is null'}
      order by r.systemmodstamp desc nulls last ${ids && ids.length ? '' : `limit ${cap}`}`;
    if (debug) dbg.push({ field: f.field, formula: f.formula, kind: c.kind, sql });
    try {
      const { rows } = await pool.query(sql, lazy ? [ids && ids.length ? ids : null, Math.floor(maxAgeMinutes)] : [ids && ids.length ? ids : null]);
      for (const r of rows) {
        const rec = results.get(r.sfid) || { id: r.sfid, values: {}, ...(debug ? { age_minutes: Math.round(r.age_minutes) } : {}) };
        rec.values[f.field] = { calculated: norm(r.calculated), stored: norm(r.stored), changed: !same(r.calculated, r.stored), recalculated: r.recalculated };
        results.set(r.sfid, rec);
      }
    } catch (e) { fieldInfo[f.field].error = e.message; }
  }
  const out = { object, count: results.size, fields: fieldInfo, results: [...results.values()] };
  if (unknown.length) out.not_formula_fields = unknown; // as in the demo: a non-formula column is rejected, not calculated
  if (debug) out.debug = dbg;
  return out;
}

// Compare calculated vs the value Heroku Connect last synced
async function verify(pool, object) {
  const r = await calculate(pool, { object, fields: ['*'], limit: 100000 });
  const summary = {};
  for (const [field, info] of Object.entries(r.fields)) summary[field] = { ...info, checked: 0, stale: 0, examples: [] };
  for (const rec of r.results) for (const [field, v] of Object.entries(rec.values)) {
    const s = summary[field]; s.checked++;
    if (v.changed) { s.stale++; if (s.examples.length < 5) s.examples.push({ id: rec.id, stored: v.stored, calculated: v.calculated }); }
  }
  return { object, records: r.count, summary };
}

module.exports = { getFormulaFields, calculate, verify, KINDS };
