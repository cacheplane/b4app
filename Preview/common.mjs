import { createHash } from 'node:crypto'
export const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/
export const hex = /^[0-9a-f]{64}$/
export const sha = (data) => createHash('sha256').update(data).digest('hex')
export function check(ok) {
  if (!ok) throw new Error('Preview check refused')
}
export function required(value) {
  check(typeof value === 'string' && value.length > 0)
  return value
}
export function objectKey(org, owner, project, digest) {
  check([org, owner, project].every((s) => uuid.test(s)) && hex.test(digest))
  return [org, owner, project, digest].join('/')
}
export async function bounded(body, limit) {
  const parts = []
  let length = 0
  for await (const bytes of body) {
    length += bytes.length
    check(length <= limit)
    parts.push(bytes)
  }
  return Buffer.concat(parts)
}
