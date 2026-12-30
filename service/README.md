# formula-calc-service

Node service that follows the design shown in the Heroku calc-fields demo:
1. **Salesforce Metadata API:** pulls formula definitions (`CustomField.Metadata.formula` through the Tooling API, with `describe` as fallback for standard formula fields) and field/relationship metadata, and stores them in `formula_calc.sf_field` and `formula_calc.sf_formula`. It runs at startup (when empty) and every 24 hours (`SYNC_INTERVAL_HOURS`), or on demand.
2. **Get formula fields:** lists an object's formula fields, how each one parses (self-reference, cross-object, time-dependent) and whether it is supported.
3. **Calculate formulas:** compiles each Salesforce formula to SQL and calculates it in Postgres from the Heroku Connect data, for chosen fields and records, next to the value Heroku Connect last synced.

These are my own implementation of the demo's idea; the demo's actual endpoints are not public.

## Run
```
cd service && npm install
DATABASE_URL=... SF_ORG=<sf cli alias> node src/server.js        # local: uses `sf api request rest`
DATABASE_URL=... SF_INSTANCE_URL=... SF_ACCESS_TOKEN=... API_TOKEN=... node src/server.js   # hosted
```
Without `API_TOKEN` it listens on localhost only. With it, every call needs `Authorization: Bearer <API_TOKEN>`.
For production, replace the static `SF_ACCESS_TOKEN` with a connected-app (JWT) token flow.

## API
| Call | Purpose |
|---|---|
| `POST /sync-metadata` | Refresh formulas and field metadata from Salesforce |
| `GET /formula-fields?object=Contact[&debug=true]` | API 1: formula fields, kind, support, (debug) SQL and tokens |
| `POST /calculate` | API 2. Body: `{"object":"Contact","fields":["*"],"ids":["003..."],"debug":false,"maxAgeMinutes":0,"limit":100}` |
| `GET /verify?object=Contact` | Calculate every formula for every record and report values that differ from what Heroku Connect synced |

`fields` can be `*` or names; a name that is not a formula field is returned in `not_formula_fields`
and not calculated. `ids` are Salesforce ids; omit them to calculate the newest `limit` records.
Lazy evaluation: with `maxAgeMinutes > 0`, a self-reference, non-time formula on a record modified more recently than
that returns the stored value. Cross-object and time-dependent formulas are always calculated.

## Formula support
Field and relationship references (multi-hop), operators (`+ - * / ^ & = != < > <= >= && || !`), and
`IF CASE AND OR NOT ISBLANK ISNULL BLANKVALUE NULLVALUE ISPICKVAL LEN UPPER LOWER TRIM LEFT RIGHT MID CONTAINS BEGINS TEXT VALUE ABS FLOOR CEILING SQRT MOD ROUND MAX MIN TODAY NOW DATEVALUE DATE YEAR MONTH DAY`.
Anything else (for example `IMAGE`, `HYPERLINK`, `VLOOKUP`, `PRIORVALUE`, roll-ups) is reported as unsupported
rather than guessed. Dates and times are UTC. Relationships must point to an object that Heroku Connect syncs.

## Test
`npm test` runs the compiler tests (no database needed).
