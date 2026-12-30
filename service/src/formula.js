'use strict';
// Salesforce formula -> Postgres SQL compiler (typed, subset).
// Handles field refs, relationship refs (Account.Name, multi-hop), operators and common functions.
// Anything it cannot translate is reported in `unsupported` instead of guessed.

function tokenize(src) {
  const toks = []; let i = 0;
  const isId = c => /[A-Za-z0-9_]/.test(c);
  while (i < src.length) {
    const c = src[i];
    if (/\s/.test(c)) { i++; continue; }
    if (c === '/' && src[i + 1] === '*') { const e = src.indexOf('*/', i + 2); i = e < 0 ? src.length : e + 2; continue; }
    if (c === '"' || c === "'") {
      let j = i + 1, s = '';
      while (j < src.length && src[j] !== c) { if (src[j] === '\\') j++; s += src[j++]; }
      if (j >= src.length) throw new Error('Unterminated string');
      toks.push({ t: 'string', v: s }); i = j + 1; continue;
    }
    if (/[0-9]/.test(c) || (c === '.' && /[0-9]/.test(src[i + 1] || ''))) {
      let j = i; while (j < src.length && /[0-9.]/.test(src[j])) j++;
      toks.push({ t: 'number', v: src.slice(i, j) }); i = j; continue;
    }
    if (/[A-Za-z_$]/.test(c)) {
      let j = i; while (j < src.length && (isId(src[j]) || src[j] === '$')) j++;
      const path = [src.slice(i, j)];
      while (src[j] === '.' && /[A-Za-z_]/.test(src[j + 1] || '')) {
        let k = j + 1; while (k < src.length && isId(src[k])) k++;
        path.push(src.slice(j + 1, k)); j = k;
      }
      toks.push({ t: 'ident', v: path }); i = j; continue;
    }
    const two = src.slice(i, i + 2);
    if (['&&', '||', '==', '!=', '<>', '<=', '>='].includes(two)) { toks.push({ t: 'op', v: two }); i += 2; continue; }
    if ('+-*/^&<>=!(),'.includes(c)) { toks.push({ t: c === '(' || c === ')' || c === ',' ? c : 'op', v: c }); i++; continue; }
    throw new Error(`Unexpected character '${c}' at ${i}`);
  }
  return toks;
}

function parse(toks) {
  let p = 0;
  const peek = () => toks[p], next = () => toks[p++];
  const isOp = (...ops) => peek() && peek().t === 'op' && ops.includes(peek().v);
  function left(sub, ops) {
    let l = sub();
    while (isOp(...ops)) { const op = next().v; l = { k: 'bin', op, l, r: sub() }; }
    return l;
  }
  const or = () => left(and, ['||']);
  const and = () => left(eq, ['&&']);
  const eq = () => left(rel, ['=', '==', '!=', '<>']);
  const rel = () => left(add, ['<', '>', '<=', '>=']);
  const add = () => left(mul, ['+', '-', '&']);
  const mul = () => left(pow, ['*', '/']);
  const pow = () => left(unary, ['^']);
  function unary() {
    if (isOp('!', '-')) { const op = next().v; return { k: 'un', op, x: unary() }; }
    return primary();
  }
  function primary() {
    const tk = next();
    if (!tk) throw new Error('Unexpected end of formula');
    if (tk.t === 'number') return { k: 'num', v: tk.v };
    if (tk.t === 'string') return { k: 'str', v: tk.v };
    if (tk.t === '(') { const e = or(); if (!peek() || peek().t !== ')') throw new Error('Missing )'); next(); return e; }
    if (tk.t === 'ident') {
      const name = tk.v[0];
      if (tk.v.length === 1 && peek() && peek().t === '(') {
        next(); const args = [];
        if (peek() && peek().t !== ')') { args.push(or()); while (peek() && peek().t === ',') { next(); args.push(or()); } }
        if (!peek() || peek().t !== ')') throw new Error('Missing ) after ' + name); next();
        return { k: 'call', name: name.toUpperCase(), args };
      }
      const lw = name.toLowerCase();
      if (tk.v.length === 1 && (lw === 'true' || lw === 'false')) return { k: 'bool', v: lw === 'true' };
      if (tk.v.length === 1 && lw === 'null') return { k: 'null' };
      return { k: 'field', path: tk.v };
    }
    throw new Error('Unexpected token ' + JSON.stringify(tk));
  }
  const ast = or();
  if (p < toks.length) throw new Error('Unexpected trailing token ' + JSON.stringify(toks[p]));
  return ast;
}

const lit = s => "'" + String(s).replace(/'/g, "''") + "'";
const ident = s => '"' + s.toLowerCase().replace(/"/g, '""') + '"';
const NOW = "(now() at time zone 'utc')";
const mapType = t => ({
  double: 'num', currency: 'num', percent: 'num', int: 'num', long: 'num',
  boolean: 'bool', date: 'date', datetime: 'datetime',
}[t] || 'text');

// meta: { objects: { account: { name, fields: { name: {name,type,relationshipName,referenceTo[]} } } } }
function compile(formula, objName, meta) {
  const traits = { cross: false, time: false };
  const unsupported = [];
  const joins = []; const joinAlias = new Map();
  const objOf = n => meta.objects[String(n).toLowerCase()];
  const root = objOf(objName);
  if (!root) throw new Error('Object not in metadata: ' + objName);

  const unsup = (why) => { if (!unsupported.includes(why)) unsupported.push(why); return { sql: 'null', type: 'null' }; };

  function resolveField(path) {
    let cur = root, alias = 'r', key = '';
    for (let i = 0; i < path.length - 1; i++) {
      const rel = Object.values(cur.fields).find(f => f.relationshipName && f.relationshipName.toLowerCase() === path[i].toLowerCase());
      if (!rel) return unsup(`unknown relationship ${path.slice(0, i + 1).join('.')}`);
      if (!rel.referenceTo || rel.referenceTo.length !== 1) return unsup(`polymorphic relationship ${path[i]}`);
      const target = objOf(rel.referenceTo[0]);
      if (!target) return unsup(`${rel.referenceTo[0]} is not synced to Postgres`);
      key += '.' + path[i].toLowerCase();
      if (!joinAlias.has(key)) {
        const a = 'j' + (joinAlias.size + 1); joinAlias.set(key, a);
        joins.push(`left join salesforce.${target.name.toLowerCase()} ${a} on ${a}.sfid = ${alias}.${rel.name.toLowerCase()}`);
      }
      alias = joinAlias.get(key); cur = target; traits.cross = true;
    }
    const f = cur.fields[path[path.length - 1].toLowerCase()];
    if (!f) return unsup(`unknown field ${path.join('.')}`);
    if (f.type === 'picklist' || f.type === 'multipicklist') return { sql: `${alias}.${ident(f.name)}`, type: 'text', pick: true };
    return { sql: `${alias}.${ident(f.name)}`, type: mapType(f.type) };
  }

  const asText = n => n.type === 'text' ? n.sql : n.type === 'date' ? `to_char(${n.sql}, 'YYYY-MM-DD')` : `(${n.sql})::text`;
  const asTs = n => n.type === 'date' ? `(${n.sql})::timestamp` : n.sql;
  const num = n => ({ sql: n, type: 'num' });
  const bool = n => ({ sql: n, type: 'bool' });

  function gen(a) {
    switch (a.k) {
      case 'num': return num(a.v);
      case 'str': return { sql: lit(a.v), type: 'text' };
      case 'bool': return bool(a.v ? 'true' : 'false');
      case 'null': return { sql: 'null', type: 'null' };
      case 'field': return resolveField(a.path);
      case 'un': { const x = gen(a.x); return a.op === '!' ? bool(`(not ${x.sql})`) : num(`(-${x.sql})`); }
      case 'bin': return binary(a.op, gen(a.l), gen(a.r));
      case 'call': return call(a.name, a.args.map(gen));
    }
  }

  function binary(op, l, r) {
    switch (op) {
      case '&': return { sql: `(coalesce(${asText(l)}, '') || coalesce(${asText(r)}, ''))`, type: 'text' };
      case '+':
        if (l.type === 'text' || r.type === 'text') return { sql: `(coalesce(${asText(l)}, '') || coalesce(${asText(r)}, ''))`, type: 'text' };
        if (l.type === 'date' && r.type === 'num') return { sql: `(${l.sql} + (${r.sql})::int)`, type: 'date' };
        if (l.type === 'num' && r.type === 'date') return { sql: `(${r.sql} + (${l.sql})::int)`, type: 'date' };
        if (l.type === 'datetime' && r.type === 'num') return { sql: `(${l.sql} + (${r.sql}) * interval '1 day')`, type: 'datetime' };
        return num(`(${l.sql} + ${r.sql})`);
      case '-':
        if (l.type === 'date' && r.type === 'date') return num(`((${l.sql} - ${r.sql}))::double precision`);
        if ((l.type === 'datetime' || l.type === 'date') && (r.type === 'datetime' || r.type === 'date'))
          return num(`(extract(epoch from (${asTs(l)} - ${asTs(r)})) / 86400.0)`);
        if (l.type === 'date' && r.type === 'num') return { sql: `(${l.sql} - (${r.sql})::int)`, type: 'date' };
        if (l.type === 'datetime' && r.type === 'num') return { sql: `(${l.sql} - (${r.sql}) * interval '1 day')`, type: 'datetime' };
        return num(`(${l.sql} - ${r.sql})`);
      case '*': return num(`(${l.sql} * ${r.sql})`);
      case '/': return num(`(${l.sql} / nullif(${r.sql}, 0))`);
      case '^': return num(`power(${l.sql}, ${r.sql})`);
      case '=': case '==': return bool(`(${l.sql} = ${r.sql})`);
      case '!=': case '<>': return bool(`(${l.sql} <> ${r.sql})`);
      case '<': case '>': case '<=': case '>=': return bool(`(${l.sql} ${op} ${r.sql})`);
      case '&&': return bool(`(${l.sql} and ${r.sql})`);
      case '||': return bool(`(${l.sql} or ${r.sql})`);
    }
    return unsup('operator ' + op);
  }

  function call(name, a) {
    const s = i => a[i].sql;
    const need = n => { if (a.length < n) throw new Error(`${name} needs ${n} argument(s)`); };
    switch (name) {
      case 'TODAY': traits.time = true; return { sql: `${NOW}::date`, type: 'date' };
      case 'NOW': traits.time = true; return { sql: NOW, type: 'datetime' };
      case 'LEN': need(1); return num(`length(${s(0)})::double precision`);
      case 'UPPER': need(1); return { sql: `upper(${s(0)})`, type: 'text' };
      case 'LOWER': need(1); return { sql: `lower(${s(0)})`, type: 'text' };
      case 'TRIM': need(1); return { sql: `btrim(${s(0)})`, type: 'text' };
      case 'LEFT': need(2); return { sql: `left(${s(0)}, (${s(1)})::int)`, type: 'text' };
      case 'RIGHT': need(2); return { sql: `right(${s(0)}, (${s(1)})::int)`, type: 'text' };
      case 'MID': need(3); return { sql: `substr(${s(0)}, (${s(1)})::int, (${s(2)})::int)`, type: 'text' };
      case 'CONTAINS': need(2); return bool(`(strpos(${s(0)}, ${s(1)}) > 0)`);
      case 'BEGINS': need(2); return bool(`starts_with(${s(0)}, ${s(1)})`);
      case 'TEXT': need(1); return { sql: asText(a[0]), type: 'text' };
      case 'VALUE': need(1); return num(`(${s(0)})::double precision`);
      case 'ISBLANK': case 'ISNULL': need(1);
        return bool(a[0].type === 'text' ? `(${s(0)} is null or ${s(0)} = '')` : `(${s(0)} is null)`);
      case 'BLANKVALUE': need(2); return { sql: a[0].type === 'text' ? `coalesce(nullif(${s(0)}, ''), ${s(1)})` : `coalesce(${s(0)}, ${s(1)})`, type: a[0].type };
      case 'NULLVALUE': need(2); return { sql: `coalesce(${s(0)}, ${s(1)})`, type: a[0].type };
      case 'ABS': need(1); return num(`abs(${s(0)})`);
      case 'FLOOR': need(1); return num(`floor(${s(0)})::double precision`);
      case 'CEILING': need(1); return num(`ceil(${s(0)})::double precision`);
      case 'SQRT': need(1); return num(`sqrt(${s(0)})`);
      case 'MOD': need(2); return num(`mod((${s(0)})::numeric, nullif((${s(1)})::numeric, 0))::double precision`);
      case 'ROUND': need(2); return num(`round((${s(0)})::numeric, (${s(1)})::int)::double precision`);
      case 'MAX': need(1); return num(`greatest(${a.map(x => x.sql).join(', ')})`);
      case 'MIN': need(1); return num(`least(${a.map(x => x.sql).join(', ')})`);
      case 'DATEVALUE': need(1); return { sql: `(${s(0)})::date`, type: 'date' };
      case 'DATE': need(3); return { sql: `make_date((${s(0)})::int, (${s(1)})::int, (${s(2)})::int)`, type: 'date' };
      case 'YEAR': case 'MONTH': case 'DAY': need(1); return num(`extract(${name.toLowerCase()} from ${s(0)})::double precision`);
      case 'ISPICKVAL': need(2); return bool(`(${s(0)} = ${s(1)})`);
      case 'AND': need(1); return bool('(' + a.map(x => x.sql).join(' and ') + ')');
      case 'OR': need(1); return bool('(' + a.map(x => x.sql).join(' or ') + ')');
      case 'NOT': need(1); return bool(`(not ${s(0)})`);
      case 'IF': { need(3); const t = a[1].type === 'null' ? a[2].type : a[1].type;
        return { sql: `(case when ${s(0)} then ${s(1)} else ${s(2)} end)`, type: t }; }
      case 'CASE': {
        need(3); let out = 'case', i = 1;
        for (; i + 1 < a.length; i += 2) out += ` when ${s(0)} = ${s(i)} then ${s(i + 1)}`;
        out += ` else ${s(a.length - 1)} end`;
        return { sql: `(${out})`, type: a[2].type };
      }
      default: return unsup('function ' + name + '()');
    }
  }

  let node;
  try { node = gen(parse(tokenize(formula))); }
  catch (e) { return { supported: false, unsupported: ['parse error: ' + e.message], sql: null, joins: [], kind: 'unknown' }; }
  const kind = traits.time ? 'time-dependent' : traits.cross ? 'cross-object' : 'self';
  return { supported: unsupported.length === 0, unsupported, sql: node.sql, type: node.type, joins, kind };
}

module.exports = { tokenize, parse, compile, mapType };
