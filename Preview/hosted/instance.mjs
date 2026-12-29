import { bounded, check, required, uuid } from '../common.mjs'

// Match the isolated test account in stack.py. No production mode.
export const ACCOUNT = '355069727528'
const region = 'us-east-2'

export function configuration(env) {
  check(env.B4_HOSTED_PILOT === 'isolated' && env.TEST_DIRECTORY === '/pilot')
  check(env.AWS_REGION === region && (env.AWS_DEFAULT_REGION ?? region) === region)
  check((env.AWS_EC2_METADATA_V1_DISABLED ?? 'true') === 'true')
  for (const name of Object.keys(env)) {
    if (['AWS_REGION', 'AWS_DEFAULT_REGION', 'AWS_EC2_METADATA_V1_DISABLED'].includes(name)) continue
    check(!/^(AWS_|PG|LANGSMITH_|OPENAI_|B4HUB_|DATABASE_URL|CI$|GITHUB_ACTIONS$)/i.test(name))
    check(!/^B4_(PREVIEW_(LOCAL_S3|LANGSMITH|SEED|DATABASE)|PROJECT_TEST_MODE)/i.test(name))
    check(!/^NODE_(OPTIONS|DEBUG|USE_ENV_PROXY|EXTRA_CA_CERTS|TLS_REJECT_UNAUTHORIZED)/i.test(name))
    check(!/^(HTTPS?|ALL)_PROXY$/i.test(name))
  }
  const { B4_PREVIEW_BUCKET: source, B4_HOSTED_ACCOUNT_ID: account, B4_PROJECT_TEST_ID: project } = env
  const name = /^(b4-preview-[a-f0-9]{12})-data$/.exec(required(source))
  check(name && account === ACCOUNT && uuid.test(required(project)))
  return { source, vault: name[1] + '-vault', role: name[1], account, project }
}

// No default credential chain, profile, caller-supplied endpoint or IMDSv1 fallback.
export async function instanceCredentials({ account, role }, request = fetch) {
  check(account === ACCOUNT && /^b4-preview-[a-f0-9]{12}(?:-worker)?$/.test(role))
  const read = async (path, options) => {
    const response = await request('http://169.254.169.254/latest/' + path, {
      ...options,
      redirect: 'error',
      signal: AbortSignal.timeout(3000),
    })
    check(response.ok)
    return (await bounded(response.body, 16384)).toString('utf8').trim()
  }
  const token = await read('api/token', {
    method: 'PUT',
    headers: { 'X-aws-ec2-metadata-token-ttl-seconds': '60' },
  })
  const headers = { 'X-aws-ec2-metadata-token': required(token) }
  const identity = JSON.parse(await read('dynamic/instance-identity/document', { headers }))
  check(identity.accountId === account && identity.region === region)
  const path = 'meta-data/iam/security-credentials/'
  check((await read(path, { headers })) === role)
  const session = JSON.parse(await read(path + role, { headers }))
  check(session.Code === 'Success' && Date.parse(session.Expiration) > Date.now() + 180000)
  return {
    accessKeyId: required(session.AccessKeyId),
    secretAccessKey: required(session.SecretAccessKey),
    sessionToken: required(session.Token),
  }
}
