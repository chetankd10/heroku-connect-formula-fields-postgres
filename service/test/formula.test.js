'use strict';
const test = require('node:test');
const assert = require('node:assert');
const { compile } = require('../src/formula');

const f = (name, type, extra = {}) => ({ name, type, ...extra });
const meta = { objects: {
  contact: { name: 'Contact', fields: Object.fromEntries([
    f('CreatedDate', 'datetime'), f('AccountId', 'reference', { relationshipName: 'Account', referenceTo: ['Account'] }),
    f('LastName', 'string'), f('Score__c', 'double'), f('Status__c', 'picklist'),
  ].map(x => [x.name.toLowerCase(), x])) },
  account: { name: 'Account', fields: Object.fromEntries([
    f('Name', 'string'), f('ParentId', 'reference', { relationshipName: 'Parent', referenceTo: ['Account'] }),
  ].map(x => [x.name.toLowerCase(), x])) },
} };

test('self-reference', () => {
  const c = compile('LEN(LastName)', 'Contact', meta);
  assert.equal(c.kind, 'self'); assert.ok(c.supported); assert.match(c.sql, /length\(r\."lastname"\)/);
});
test('cross-object adds a join', () => {
  const c = compile('Account.Name', 'Contact', meta);
  assert.equal(c.kind, 'cross-object'); assert.equal(c.joins.length, 1);
  assert.match(c.joins[0], /left join salesforce\.account j1 on j1\.sfid = r\.accountid/);
});
test('multi-hop relationship adds two joins', () => {
  const c = compile('Account.Parent.Name', 'Contact', meta);
  assert.equal(c.joins.length, 2); assert.ok(c.supported);
});
test('time-dependent: TODAY() - DATEVALUE(CreatedDate) is a day count', () => {
  const c = compile('TODAY() - DATEVALUE(CreatedDate)', 'Contact', meta);
  assert.equal(c.kind, 'time-dependent'); assert.equal(c.type, 'num');
});
test('NOW() - CreatedDate is converted to days', () => {
  const c = compile('ROUND((NOW() - CreatedDate) * 1440, 0)', 'Contact', meta);
  assert.ok(c.supported); assert.match(c.sql, /86400/);
});
test('IF/AND/ISPICKVAL/&', () => {
  const c = compile('IF(AND(ISPICKVAL(Status__c, "Open"), Score__c > 5), "Hot: " & LastName, "Cold")', 'Contact', meta);
  assert.ok(c.supported, c.unsupported.join()); assert.equal(c.type, 'text');
});
test('unsupported function is reported, not guessed', () => {
  const c = compile('IMAGE("http://x/y.png", "alt")', 'Contact', meta);
  assert.equal(c.supported, false); assert.deepEqual(c.unsupported, ['function IMAGE()']);
});
test('unknown relationship / field is reported', () => {
  assert.equal(compile('Owner.Name', 'Contact', meta).supported, false);
  assert.equal(compile('Nope__c', 'Contact', meta).supported, false);
});
test('strings are quoted safely', () => {
  const c = compile(`"it's"`, 'Contact', meta);
  assert.equal(c.sql, `'it''s'`);
});
test('syntax errors are reported', () => {
  const c = compile('LEN(', 'Contact', meta);
  assert.equal(c.supported, false); assert.match(c.unsupported[0], /parse error/);
});
