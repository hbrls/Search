import { execFile, spawn } from 'node:child_process'
import { existsSync } from 'node:fs'
import { createRequire } from 'node:module'
import { join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import { promisify } from 'node:util'

const root = fileURLToPath(new URL('../', import.meta.url))
const localPython = join(root, '.venv', 'bin', 'python')
const python = existsSync(localPython) ? localPython : 'python3'
const services = []
let stopping = false
let shutdown

// Each service has its own process group, including pnpm and Next.js children.
function signalGroup(service, signal) {
  if (!service.child.pid) return false
  try {
    process.kill(-service.child.pid, signal)
    return true
  } catch (error) {
    if (error.code !== 'ESRCH') throw error
    return false
  }
}

function stop(code) {
  if (shutdown) return shutdown
  stopping = true
  process.exitCode = code
  shutdown = (async () => {
    for (const service of services) signalGroup(service, 'SIGINT')
    const deadline = Date.now() + 5000
    while (services.some((service) => signalGroup(service, 0)) && Date.now() < deadline) {
      await delay(100)
    }
    for (const service of services) signalGroup(service, 'SIGKILL')
    await Promise.all(services.map((service) => service.closed))
  })()
  return shutdown
}

function start(name, command, args, env) {
  console.log(`[dev] Starting ${name}: ${command} ${args.join(' ')}`)
  const child = spawn(command, args, {
    cwd: root,
    env,
    stdio: ['ignore', 'inherit', 'inherit'],
    detached: true,
  })
  const service = { name, child }
  service.closed = new Promise((resolve) => child.once('close', resolve))
  services.push(service)
  child.once('error', (error) => {
    if (stopping) return
    console.error(`[dev] ${name}: ${error.message}`)
    void stop(1)
  })
  child.once('exit', (code, signal) => {
    if (stopping) return
    console.error(`[dev] ${name} exited (${signal || `code ${code}`}). Stopping development services.`)
    void stop(code || 1)
  })
}

async function waitFor(name, url) {
  const deadline = Date.now() + 120000
  while (!stopping && Date.now() < deadline) {
    let ready = false
    try {
      const response = await fetch(url, { signal: AbortSignal.timeout(1000) })
      ready = response.ok
      await response.body?.cancel()
    } catch {
      // Compilation and server startup happen while the probe is retried.
    }
    if (stopping) return false
    if (ready) {
      console.log(`[dev] ${name} ready.`)
      return true
    }
    await delay(250)
  }
  if (stopping) return false
  throw new Error(`${name} did not become ready within 120 seconds: ${url}`)
}

process.on('SIGINT', () => { void stop(130) })
process.on('SIGTERM', () => { void stop(143) })

try {
  // Let the product runtime resolve GPTR_DATA_DIR and its .env. Only return
  // connection settings; API keys stay in the backend process.
  const { stdout } = await promisify(execFile)(python, ['-c', `
import json
import os
from backend.runtime import init_runtime
paths = init_runtime()
print(json.dumps({
    "data_dir": str(paths.data_dir),
    "port": int(os.getenv("PORT", "8000")),
}))
`], { cwd: root })
  const { data_dir: dataDir, port } = JSON.parse(stdout)
  const backendUrl = `http://127.0.0.1:${port}`
  const env = { ...process.env, GPTR_DATA_DIR: dataDir }
  // Next.js loads .env defaults and .env.development.local overrides for dev.
  // Keep the backend environment separate from frontend HOST/PORT settings.
  const frontendRoot = join(root, 'frontend', 'nextjs')
  const frontendRequire = createRequire(join(frontendRoot, 'package.json'))
  const nextRequire = createRequire(frontendRequire.resolve('next/package.json'))
  const { loadEnvConfig } = nextRequire('@next/env')
  const frontendEnv = { ...loadEnvConfig(frontendRoot, true).combinedEnv }
  const frontendPort = frontendEnv.PORT || '3000'
  const frontendUrl = `http://127.0.0.1:${frontendPort}`

  if (!stopping) {
    start('backend', python, ['main.py'], env)
    start('frontend', 'pnpm', [
      '--filter', 'frontend', 'run', 'dev',
      '--hostname', frontendEnv.HOST || '0.0.0.0', '--port', frontendPort,
    ], frontendEnv)
    const ready = await Promise.all([
      waitFor('backend', `${backendUrl}/openapi.json`),
      waitFor('frontend', frontendUrl),
    ])
    if (!stopping && ready.every(Boolean)) {
      console.log(`[dev] Application ready: ${frontendUrl} (backend: ${backendUrl}). Press Ctrl+C to stop both services.`)
    }
  }
} catch (error) {
  if (!stopping) {
    console.error(`[dev] ${error.message}`)
    await stop(1)
  }
}
