'use strict';
const http = require('node:http');
const { makePool, migrate, mappedObjects } = require('./db');
const { syncObject } = require('./sfMetadata');
const { getFormulaFields, calculate, verify } = require('./calc');

const pool = makePool();
const TOKEN = process.env.API_TOKEN;
const PORT = parseInt(process.env.PORT || '3000', 10);

async function syncAll() {
  const objs = process.env.OBJECTS ? process.env.OBJECTS.split(',') : await mappedObjects(pool);
  const out = [];
  for (const o of objs) {
    try { out.push(await syncObject(pool, o.trim())); }
    catch (e) { out.push({ object: o, error: e.message }); }
  }
  return out;
}

const send = (res, code, body) => { res.writeHead(code, { 'content-type': 'application/json' }); res.end(JSON.stringify(body, null, 2)); };
const readBody = req => new Promise((ok, bad) => {
  let s = ''; req.on('data', c => { s += c; if (s.length > 1e6) { bad(Object.assign(new Error('body too large'), { status: 413 })); req.destroy(); } });
  req.on('end', () => { try { ok(s ? JSON.parse(s) : {}); } catch (e) { bad(Object.assign(new Error('invalid JSON'), { status: 400 })); } });
});

http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://x');
    if (url.pathname === '/health') return send(res, 200, { ok: true });
    if (TOKEN && req.headers.authorization !== 'Bearer ' + TOKEN) return send(res, 401, { error: 'unauthorized' });

    if (req.method === 'POST' && url.pathname === '/sync-metadata') return send(res, 200, { synced: await syncAll() });
    if (req.method === 'GET' && url.pathname === '/formula-fields') {
      const object = url.searchParams.get('object');
      if (!object) return send(res, 400, { error: 'object is required' });
      return send(res, 200, await getFormulaFields(pool, object, url.searchParams.get('debug') === 'true'));
    }
    if (req.method === 'POST' && url.pathname === '/calculate') {
      const b = await readBody(req);
      if (!b.object) return send(res, 400, { error: 'object is required' });
      return send(res, 200, await calculate(pool, { ...b, ids: b.ids }));
    }
    if (req.method === 'GET' && url.pathname === '/verify') {
      const object = url.searchParams.get('object');
      if (!object) return send(res, 400, { error: 'object is required' });
      return send(res, 200, await verify(pool, object));
    }
    send(res, 404, { error: 'not found' });
  } catch (e) { send(res, e.status || 500, { error: e.message }); }
}).listen(PORT, TOKEN ? '0.0.0.0' : '127.0.0.1', async () => {
  console.log(`formula-calc-service on :${PORT}${TOKEN ? '' : ' (localhost only: set API_TOKEN to expose)'}`);
  await migrate(pool);
  const { rows } = await pool.query('select count(*)::int n from formula_calc.sf_formula');
  if (!rows[0].n) console.log('metadata sync:', JSON.stringify(await syncAll()));
  const hours = parseFloat(process.env.SYNC_INTERVAL_HOURS || '24');
  setInterval(() => syncAll().then(r => console.log('metadata sync:', JSON.stringify(r))).catch(console.error), hours * 3600e3).unref();
});
