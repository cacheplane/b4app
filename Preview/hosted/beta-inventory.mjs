// Read one control credential from a private stdin pipe. No default dotenv lookup.
import { readFileSync } from 'node:fs'
import { parseEnv } from 'node:util'
import { check } from '../common.mjs'
import { inventory } from './provider-inventory.mjs'

try {
  const { LANGSMITH_API_KEY: apiKey } = parseEnv(readFileSync(0, 'utf8'))
  check(typeof apiKey === 'string' && /^[!-~]{20,4096}$/.test(apiKey) && !apiKey.startsWith('sk-'))
  const response = await fetch('https://api.smith.langchain.com/api/v1/workspaces', {
    headers: { 'X-Api-Key': apiKey }, redirect: 'error', signal: AbortSignal.timeout(30000),
  })
  check(response.ok)
  const matches = (await response.json()).filter(w => w.display_name === 'b4run' && w.is_deleted === false)
  check(matches.length === 1)
  const workspace = matches[0].id
  const catalog = inventory(workspace, { apiKey: () => apiKey, current: () => true }, fetch)
  await catalog.identify()
  await catalog.empty()
  if (process.argv[2] === 'pipe') {
    check(!process.stdout.isTTY && process.argv[3] === workspace)
    process.stdout.write(apiKey)
  } else console.log(workspace)
} catch {
  console.error('Dedicated b4run workspace or empty inventory could not be verified.')
  process.exitCode = 1
}
