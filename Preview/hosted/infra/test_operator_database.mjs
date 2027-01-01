// Called by test_operator_database.py with a fresh PostgreSQL cluster.
// This fixture has no command-line connection parameters or real credentials.
import assert from 'node:assert/strict'
import { randomBytes, randomUUID } from 'node:crypto'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { readFileSync, readdirSync, writeFileSync } from 'node:fs'
import pg from 'pg'

const { files, grant, host, socket } = JSON.parse(readFileSync(0, 'utf8'))
const { org, owner, project } = grant
assert.match(socket, /^\/(?:private\/)?tmp\/b4operator-[a-z0-9_]+$/)
const worker = 'b4preview_worker'
const password = randomBytes(32).toString('hex')
async function connect(user, database = 'b4hub') {
  const client = new pg.Client({ host: socket, port: 5432, user, database, password })
  await client.connect()
  return client
}

const root = await connect('postgres', 'postgres')
await root.query('CREATE ROLE b4hub_owner LOGIN CREATEROLE')
await root.query('CREATE DATABASE b4hub OWNER b4hub_owner')
const db = await connect('b4hub_owner')
// Apply the actual Hub SQL to the disposable cluster only. The production
// scripts never embed or apply a Hub migration.
const migrations = new URL('../../../Hub/crates/b4hub-db/migrations/', import.meta.url)
for (const name of readdirSync(migrations).filter(name => /^\d{4}_.*\.sql$/.test(name)).sort()) {
  await db.query('BEGIN')
  await db.query(readFileSync(new URL(name, migrations), 'utf8'))
  await db.query('COMMIT')
}
await db.query('CREATE ROLE b4hub_app LOGIN')
const device = randomUUID()
const token = randomUUID()
const tenant = "SET b4hub.org_id = '" + org + "'"
await db.query(tenant)
await db.query("INSERT INTO orgs (id,slug,name) VALUES ($1,'trial','Trial')", [org])
await db.query("INSERT INTO users (id,org_id,username,display_name) VALUES ($1,$2,'tester','Tester')", [owner, org])
await db.query("INSERT INTO devices (id,org_id,user_id,name,platform) VALUES ($1,$2,$3,'Mac','macos')", [device, org, owner])
await db.query("INSERT INTO device_tokens (id,org_id,device_id,token_hash) VALUES ($1,$2,$3,$4)", [token, org, device, randomBytes(32)])
const revision = (await db.query('SELECT revision FROM devices WHERE id=$1', [device])).rows[0].revision

// Only the test fixture substitutes TLS and TCP checks for the local socket.
function local(file) {
  return files[file]
    .replace('inet_server_port()', '5432')
    .replace('pg_stat_ssl WHERE pid = pg_backend_pid() AND ssl', 'pg_stat_ssl WHERE pid = pg_backend_pid()')
}

// The bundled server has no psql. For driver-only runs, also substitute the
// client variable and password command with a synthetic password in memory.
function script(file) {
  return local(file)
    .replace('\\set ON_ERROR_STOP on', '')
    .replace(":'HOST'", "'" + host + "'")
    .replace('\\password b4preview_worker', "ALTER ROLE b4preview_worker PASSWORD '" + password + "';")
}
async function run(file) {
  if (!process.env.B4_TEST_PSQL) return db.query(script(file))
  const path = socket + '/' + file
  writeFileSync(path, '\\set HOST ' + host + '\n' + local(file), { mode: 0o600 })
  // Detach from any operator terminal. Only the synthetic worker password
  // reaches stdin. Owner auth on this private test socket is trust.
  const client = spawn(process.env.B4_TEST_PSQL, [
    '-X', '-w', '-h', socket, '-p', '5432', '-U', 'b4hub_owner', '-d', 'b4hub', '-f', path,
  ], { detached: true, timeout: 10000, stdio: ['pipe', 'ignore', 'pipe'] })
  let errors = ''
  client.stderr.on('data', (data) => { errors += data })
  client.stdin.end(file === 'login.sql' ? password + '\n' + password + '\n' : '')
  const [status] = await once(client, 'close')
  assert.equal(errors.includes(password), false)
  assert.equal(status, 0, 'psql failed while running ' + file)
}

async function refused(sql, reason) {
  await assert.rejects(db.query(sql), reason)
  await db.query('ROLLBACK')
}
const scalar = async (sql, client = db) => (await client.query({ text: sql, rowMode: 'array' })).rows[0][0]
await refused(script('install.sql').replace(host, 'unexpected.invalid'), /verified beta Hub/)
await run('install.sql')
await refused(script('install.sql'), /fresh beta install/)
await run('open.sql')
assert.equal(await scalar("SELECT rolcanlogin FROM pg_roles WHERE rolname='b4preview_worker'"), false)
const login = script('login.sql')
await refused(login.replace(grant.workspace, randomUUID()), /original single trial/)
await db.query('GRANT SELECT ON public.users TO b4preview_worker')
await refused(login, /Unsafe beta worker role/)
await db.query('REVOKE SELECT ON public.users FROM b4preview_worker')
await db.query('GRANT SELECT (actor_token) ON b4projects.receipts TO b4preview_worker')
await refused(login, /Unexpected worker privileges/)
await db.query('REVOKE SELECT (actor_token) ON b4projects.receipts FROM b4preview_worker')
await db.query('GRANT SELECT ON public.devices TO PUBLIC')
await refused(login, /Unexpected worker privileges/)
await db.query('REVOKE SELECT ON public.devices FROM PUBLIC')
// PUBLIC must not match a reviewed worker privilege, even when both hold it.
for (const privilege of ['SELECT ON b4beta.binding', 'UPDATE (receipt) ON b4projects.jobs',
  'USAGE ON SCHEMA b4projects', 'USAGE ON SCHEMA b4beta']) {
  await db.query('GRANT ' + privilege + ' TO PUBLIC')
  await refused(login, /Unexpected worker privileges/)
  await db.query('REVOKE ' + privilege + ' FROM PUBLIC')
}
await db.query('UPDATE public.users SET suspended_at=now()')
await refused(login, /active beta owner/)
await db.query('UPDATE public.users SET suspended_at=NULL')
await db.query('ALTER ROLE b4preview_worker RENAME TO replaced')
await db.query('CREATE ROLE b4preview_worker')
await refused(login, /original single trial/)
await db.query('DROP ROLE b4preview_worker')
await db.query('ALTER ROLE replaced RENAME TO b4preview_worker')
await run('login.sql')
await refused(login, /unused worker/)
await refused(script('open.sql').replaceAll(grant.id, randomUUID()).replaceAll(project, randomUUID()), /cannot be shared/)
await refused(script('revoke.sql'), /Close the original trial/)
const deadline = await scalar("SELECT rolvaliduntil FROM pg_roles WHERE rolname='b4preview_worker'")
assert.equal(deadline.getTime(), Date.parse(grant.expiresAt) + 3600000)

// Keep a real connection open across revocation to exercise the final check.
const session = await connect(worker)
const other = randomUUID()
for (const client of [db, session]) await client.query("SELECT set_config('b4hub.org_id',$1,false)", [other])
await db.query(
  "INSERT INTO b4beta.offer (grant_id,org_id,owner_id,terms,tree_sha256,expires_at) " +
  "VALUES ($1,$2,$3,'b4run-us-release-notes-v1',$4,now())",
  [randomUUID(), other, randomUUID(), grant.tree],
)
assert.equal(await scalar('SELECT count(*) FROM b4beta.binding'), '1')
assert.equal(await scalar('SELECT count(*) FROM b4beta.binding', session), '0')
await db.query(tenant)
await session.query(tenant)
for (const id of [project, randomUUID()]) {
  await db.query('INSERT INTO b4projects.projects VALUES ($1,$2,$3,$4,$5,$6,1,$7,false,true,\'queued\')',
    [org, owner, id, device, revision, token, grant.tree])
  await db.query('INSERT INTO b4projects.revisions VALUES ($1,$2,$3,1,$4,$5,\'[]\')', [org, owner, id, randomUUID(), grant.tree])
  await db.query('INSERT INTO b4projects.jobs (org_id,owner_id,project_id,generation) VALUES ($1,$2,$3,1)', [org, owner, id])
}
assert.equal(await scalar('SELECT count(*) FROM b4projects.authorized_jobs'), '2')
assert.deepEqual((await session.query('SELECT project_id FROM b4projects.authorized_jobs')).rows, [{ project_id: project }])
for (const table of ['projects', 'revisions', 'jobs']) {
  assert.equal(await scalar('SELECT count(*) FROM b4projects.' + table), '2')
  assert.deepEqual((await session.query('SELECT project_id FROM b4projects.' + table)).rows, [{ project_id: project }])
}
for (const sql of ['SELECT * FROM b4projects.usage', 'SELECT * FROM b4projects.objects',
  'SELECT * FROM public.users', 'SELECT * FROM b4beta.offer', 'SELECT writer_token FROM b4projects.projects',
  'UPDATE b4projects.projects SET preview=false', 'DELETE FROM b4projects.jobs']) {
  await assert.rejects(session.query(sql), /permission denied/)
}
assert.equal((await session.query("UPDATE b4projects.jobs SET state='ready',updated_at=now()")).rowCount, 1)
assert.equal((await session.query("UPDATE b4projects.projects SET preview_state='ready'")).rowCount, 1)
await db.query('UPDATE public.users SET suspended_at=now()')
await run('close.sql')
for (const id of [project, grant.id]) {
  const key = [org, owner, id].join('/')
  await session.query('SELECT pg_advisory_lock(hashtextextended($1,0))', [key])
  await refused(script('revoke.sql'), /idle worker/)
  await session.query('SELECT pg_advisory_unlock(hashtextextended($1,0))', [key])
}
await refused(script('revoke.sql'), /outstanding deployment receipts/)
assert.equal(await scalar('SELECT closed FROM b4beta.binding', session), true)
await session.query("UPDATE b4projects.jobs SET state='removed'")
// Password expiration rejects reconnection but leaves this session alive.
await db.query("ALTER ROLE b4preview_worker VALID UNTIL '2000-01-01T00:00:00Z'")
await assert.rejects(connect(worker), /authentication failed/)
assert.equal(await scalar('SELECT closed FROM b4beta.binding', session), true)
await run('revoke.sql')
await refused(script('verify.sql'), /session remains/)
await assert.rejects(session.query('SELECT receipt FROM b4projects.jobs'), /permission denied/)
await session.end()
await assert.rejects(connect(worker), /authentication failed|not permitted to log in/)
await db.query('GRANT SELECT (receipt) ON b4projects.jobs TO b4preview_worker')
await refused(script('verify.sql'), /Unexpected worker privileges/)
await run('revoke.sql')
await run('verify.sql')
assert.equal(await scalar('SELECT count(*) FROM b4beta.offer WHERE closed'), '1')
assert.equal(await scalar("SELECT rolpassword IS NULL FROM pg_authid WHERE rolname='b4preview_worker'", root), true)
await db.end()
await root.end()
