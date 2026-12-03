const { createHash } = require('node:crypto');
const { readdirSync, readFileSync } = require('node:fs');
const path = require('node:path');

const directory = path.join(__dirname, '../../migrations');
const bootstrapDirectory = path.join(directory, 'bootstrap');
const baseline = '050_verified_legacy_schema';
const baselineChecksum = 'operator-verified';
const lockId = 185872925;

function forwardMigrations(dir = directory) {
  return readdirSync(dir)
    .filter(name => /^\d{3}_.*\.sql$/.test(name) && Number(name.slice(0, 3)) > 50)
    .sort();
}

function checksumOf(sql) {
  return createHash('sha256').update(sql.replace(/\r\n/g, '\n')).digest('hex');
}

function loadMigrations(dir) {
  const versions = new Set();
  return forwardMigrations(dir).map(file => {
    const version = Number(file.slice(0, 3));
    if (versions.has(version)) throw new Error('Duplicate migration version ' + version);
    versions.add(version);
    const sql = readFileSync(path.join(dir, file), 'utf8').replace(/\r\n/g, '\n');
    return { file, version, sql, checksum: checksumOf(sql) };
  });
}

function releaseMigrations(dir = directory) {
  return [[baseline, baselineChecksum], ...loadMigrations(dir).map(({ file, checksum }) => [file, checksum])];
}

async function readApplied(client) {
  const { rows: [ledger] } = await client.query("SELECT to_regclass('arbormed_schema_migrations') AS ledger");
  if (!ledger.ledger) return new Map();
  const { rows } = await client.query('SELECT filename, checksum FROM arbormed_schema_migrations');
  return new Map(rows.map(row => [row.filename, row.checksum]));
}

function checkBaseline(applied) {
  if (applied.has(baseline) && applied.get(baseline) !== baselineChecksum) {
    throw new Error('Invalid recorded migration baseline: ' + baseline);
  }
}

function pendingMigrations(applied, migrations) {
  checkBaseline(applied);
  if (!applied.has(baseline)) {
    throw new Error('Restore or verify the legacy schema, then run npm run migrate -- --baseline.');
  }
  const known = new Set(migrations.map(({ file }) => file));
  for (const file of applied.keys()) {
    if (file !== baseline && !known.has(file)) throw new Error('Applied migration is missing: ' + file);
  }
  const latest = Math.max(50, ...migrations.filter(({file}) => applied.has(file)).map(({version}) => version));
  return migrations.filter(({ file, version, checksum }) => {
    if (applied.has(file)) {
      if (applied.get(file) !== checksum) throw new Error('Applied migration changed: ' + file);
      return false;
    }
    if (version <= latest) throw new Error('Out-of-order migration: ' + file);
    return true;
  });
}

async function planMigrations(client, { dir = directory } = {}) {
  const migrations = loadMigrations(dir);
  return pendingMigrations(await readApplied(client), migrations).map(({ file }) => file);
}

async function readMigrationStatus(client, manifest = releaseMigrations()) {
  const { rows: [state] } = await client.query(
    `SELECT now(), count(ledger.filename) FILTER (WHERE ledger.checksum = expected.checksum)
         = cardinality($1::text[]) AS ready,
       COALESCE(array_agg(expected.filename ORDER BY expected.filename)
         FILTER (WHERE ledger.filename IS NULL), '{}') AS missing,
       COALESCE(array_agg(expected.filename ORDER BY expected.filename)
         FILTER (WHERE ledger.filename IS NOT NULL AND ledger.checksum <> expected.checksum), '{}') AS changed
     FROM unnest($1::text[], $2::text[]) AS expected(filename, checksum)
     LEFT JOIN arbormed_schema_migrations AS ledger USING (filename)`,
    [manifest.map(([file]) => file), manifest.map(([, checksum]) => checksum)]
  );
  return state;
}

async function transaction(client, backend, work) {
  await client.query('BEGIN');
  try {
    const { rows: [session] } = await client.query('SELECT pg_backend_pid() AS backend');
    if (session.backend !== backend) throw new Error('Migration lost its database session. Use a direct or session-mode connection.');
    await work();
    await client.query('COMMIT');
  } catch (err) {
    try { await client.query('ROLLBACK'); }
    catch (rollbackError) { console.warn('Migration rollback acknowledgement failed', rollbackError.code || rollbackError.name); }
    throw err;
  }
}

async function protectLedger(client) {
  await client.query(`ALTER TABLE arbormed_schema_migrations ENABLE ROW LEVEL SECURITY;
    REVOKE ALL ON arbormed_schema_migrations FROM PUBLIC;
    DO $permissions$ BEGIN
      IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'anon') THEN REVOKE ALL ON arbormed_schema_migrations FROM anon; END IF;
      IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'authenticated') THEN REVOKE ALL ON arbormed_schema_migrations FROM authenticated; END IF;
    END $permissions$`);
}

function bootstrapRelease(migrations) {
  const entries = JSON.parse(readFileSync(path.join(bootstrapDirectory, '073_manifest.json'), 'utf8'));
  const expected = [[baseline, baselineChecksum],
    ...migrations.filter(item => item.version <= 73).map(({ file, checksum }) => [file, checksum])];
  if (JSON.stringify(entries) !== JSON.stringify(expected) || !entries.at(-1)?.[0].startsWith('073_')) {
    throw new Error('The bootstrap snapshot does not match the migration history through 073.');
  }
  return entries;
}

async function initializeDatabase(client, backend, applied, migrations) {
  if (applied.size) throw new Error('This database already has a migration history. Run npm run migrate.');
  const entries = bootstrapRelease(migrations);
  await transaction(client, backend, async () => {
    const { rows: [state] } = await client.query(`
      SELECT EXISTS (
        SELECT FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
        UNION ALL
        SELECT FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
        UNION ALL
        SELECT FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
        WHERE n.nspname = 'public' AND t.typtype IN ('d', 'e', 'r')
      ) AS occupied`);
    if (state.occupied) throw new Error('Initialization requires an empty public schema. Existing databases must use their migration history.');
    await client.query(readFileSync(path.join(bootstrapDirectory, '073_schema.sql'), 'utf8'));
    await client.query(readFileSync(path.join(bootstrapDirectory, '073_reference.sql'), 'utf8'));
    await client.query(`INSERT INTO public.arbormed_schema_migrations(filename, checksum)
      SELECT * FROM unnest($1::text[], $2::text[])`,
    [entries.map(([file]) => file), entries.map(([, checksum]) => checksum)]);
    await protectLedger(client);
  });
  return new Map(entries);
}

async function migrate(client, { baselineOnly = false, initialize = false, dir = directory } = {}) {
  const migrations = baselineOnly ? [] : loadMigrations(dir);
  // One session owns the lock until all pending files are applied.
  const { rows: [lock] } = await client.query(
    'SELECT pg_try_advisory_lock($1) AS acquired, pg_backend_pid() AS backend', [lockId]);
  if (!lock.acquired) throw new Error('Another migration is running. Retry after it finishes.');
  let failed = false;
  try {
    let applied = await readApplied(client);
    if (baselineOnly) {
      checkBaseline(applied);
      if (!applied.has(baseline) && applied.size) throw new Error('Cannot record a baseline over existing forward migrations.');
      await transaction(client, lock.backend, async () => {
        if (!applied.has(baseline)) {
          // Verify the legacy schema before recording the operator-reviewed baseline.
          await client.query(`SELECT u.id, u.coins, u.password_hash, u.is_email_verified, t.revoked,
            q.metadata, r.user_id, p.user_id, s.user_id
          FROM users u, refresh_tokens t, questions q, responses r, user_topic_progress p, quiz_sessions s LIMIT 0`);
          await client.query(`CREATE TABLE IF NOT EXISTS arbormed_schema_migrations (
            filename text PRIMARY KEY, checksum text NOT NULL, applied_at timestamptz NOT NULL DEFAULT now()
          )`);
          await client.query('INSERT INTO arbormed_schema_migrations(filename, checksum) VALUES ($1,$2)',
            [baseline, baselineChecksum]);
        }
        await protectLedger(client);
      });
      return;
    }
    if (initialize) applied = await initializeDatabase(client, lock.backend, applied, migrations);
    const pending = pendingMigrations(applied, migrations);
    await transaction(client, lock.backend, () => protectLedger(client));
    for (const { file, sql, checksum } of pending) {
      try {
        await transaction(client, lock.backend, async () => {
          await client.query(sql);
          await client.query('INSERT INTO arbormed_schema_migrations(filename, checksum) VALUES ($1,$2)', [file, checksum]);
        });
      } catch (cause) {
        throw new Error('Migration failed in ' + file, { cause });
      }
      console.log('Applied', file);
    }
  } catch (error) {
    failed = true;
    throw error;
  } finally {
    const unlock = client.query('SELECT pg_advisory_unlock($1)', [lockId]);
    if (failed) {
      await unlock.catch(error => console.warn('Migration unlock acknowledgement failed', error.code || error.name));
    } else {
      await unlock;
    }
  }
}

if (require.main === module) {
  require('dotenv').config({ path: path.join(__dirname, '../../.env') });
  const { Client } = require('pg');
  const { databaseOptions, assertMigrationSession } = require('../config/databaseOptions');
  const args = process.argv.slice(2);
  const check = args.length === 1 && args[0] === '--check';
  const plan = args.length === 1 && args[0] === '--plan';
  const baselineOnly = args.length === 1 && args[0] === '--baseline';
  const initialize = args.length === 1 && args[0] === '--init';
  (async () => {
    if (args.length && !check && !plan && !baselineOnly && !initialize) {
      throw new Error('Usage: npm run migrate [-- --baseline|--check|--init|--plan]');
    }
    const url = check ? process.env.DATABASE_URL : process.env.MIGRATION_DATABASE_URL || process.env.DATABASE_URL;
    if (!url) throw new Error('A database URL is required for migration commands');
    const options = databaseOptions({ ...process.env, DATABASE_URL: url });
    if (!check && !plan) assertMigrationSession(options.connectionString);
    const client = new Client({ ...options, connectionTimeoutMillis: 10000, query_timeout: check || plan ? 10000 : 0 });
    try {
      await client.connect();
      if (check) {
        const { ready, missing, changed } = await readMigrationStatus(client);
        console.log(JSON.stringify({ ready, missing, changed }));
        if (!ready) process.exitCode = 1;
      } else if (plan) {
        console.log(JSON.stringify({ pending: await planMigrations(client) }));
      } else {
        await migrate(client, { baselineOnly, initialize });
      }
    }
    finally { await client.end(); }
  })().catch(error => {
    console.error(check ? 'Migration check failed: ' + (error.code || error.name) : error.message,
      check ? '' : error.cause?.message || '');
    process.exitCode = 1;
  });
}

module.exports = { migrate, forwardMigrations, releaseMigrations, readMigrationStatus, planMigrations, baseline };
