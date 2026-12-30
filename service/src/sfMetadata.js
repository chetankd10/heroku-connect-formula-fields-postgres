'use strict';
// Reads field + formula definitions from Salesforce.
//  - describe            -> field types and relationships (used to build joins)
//  - Tooling/Metadata API -> CustomField.Metadata.formula for custom formula fields
//  - describe.calculatedFormula as fallback (standard formula fields)
// Auth: SF_ACCESS_TOKEN + SF_INSTANCE_URL (production), or SF_ORG = sf CLI alias (local dev).
const { execFile } = require('node:child_process');
const { promisify } = require('node:util');
const run = promisify(execFile);
const API = process.env.SF_API_VERSION || 'v68.0';

async function sfGet(path) {
  if (process.env.SF_ACCESS_TOKEN && process.env.SF_INSTANCE_URL) {
    const res = await fetch(process.env.SF_INSTANCE_URL + path, { headers: { Authorization: 'Bearer ' + process.env.SF_ACCESS_TOKEN } });
    const body = await res.json();
    if (!res.ok) throw new Error(`Salesforce ${res.status}: ${JSON.stringify(body).slice(0, 300)}`);
    return body;
  }
  if (process.env.SF_ORG) {
    const { stdout } = await run('sf', ['api', 'request', 'rest', path, '-o', process.env.SF_ORG], { maxBuffer: 64 * 1024 * 1024 });
    return JSON.parse(stdout);
  }
  throw new Error('Set SF_ACCESS_TOKEN + SF_INSTANCE_URL, or SF_ORG (sf CLI alias)');
}

const q = s => encodeURIComponent(s);

async function syncObject(pool, tableName) {
  // Heroku Connect table names are lowercase; Salesforce API names are case-insensitive for describe.
  const d = await sfGet(`/services/data/${API}/sobjects/${q(tableName)}/describe`);
  const obj = d.name;
  const client = await pool.connect();
  try {
    await client.query('begin');
    await client.query('delete from formula_calc.sf_field where lower(obj) = lower($1)', [obj]);
    for (const f of d.fields) {
      await client.query(
        `insert into formula_calc.sf_field (obj, name, type, relationship_name, reference_to, calculated)
         values ($1,$2,$3,$4,$5,$6)`,
        [obj, f.name, f.type, f.relationshipName || null, f.referenceTo || [], !!f.calculated]);
    }
    // Metadata API (Tooling REST) for custom formula fields
    const calc = d.fields.filter(f => f.calculated);
    const customIds = {};
    if (calc.some(f => f.name.endsWith('__c'))) {
      const r = await sfGet(`/services/data/${API}/tooling/query?q=${q(`SELECT Id, DeveloperName FROM CustomField WHERE TableEnumOrId = '${obj}'`)}`);
      for (const rec of r.records) customIds[rec.DeveloperName + '__c'] = rec.Id;
    }
    await client.query('delete from formula_calc.sf_formula where lower(obj) = lower($1)', [obj]);
    let n = 0;
    for (const f of calc) {
      let formula = null, source = 'describe';
      if (customIds[f.name]) {
        const cf = await sfGet(`/services/data/${API}/tooling/sobjects/CustomField/${customIds[f.name]}`);
        if (cf.Metadata && cf.Metadata.formula) { formula = cf.Metadata.formula; source = 'metadata-api'; }
      }
      if (!formula && f.calculatedFormula) formula = f.calculatedFormula;
      if (!formula) continue; // e.g. standard calculated fields with no formula text
      await client.query(
        `insert into formula_calc.sf_formula (obj, field, formula, source) values ($1,$2,$3,$4)`,
        [obj, f.name, formula, source]);
      n++;
    }
    await client.query('commit');
    return { object: obj, fields: d.fields.length, formulas: n };
  } catch (e) { await client.query('rollback'); throw e; } finally { client.release(); }
}

module.exports = { syncObject, sfGet };
