#!/usr/bin/env node
/**
 * Dhira backend application entry point.
 * Runs on Render and GitHub Codespaces with the same codebase.
 * Uses Cordis plugin system (DeepSeek Harness patterns).
 * @module @dhira/dsh-backend
 */

import { createServer, type IncomingMessage } from 'node:http'
import { readFile, existsSync, promises as fsPromises } from 'node:fs'
import { join } from 'node:path'
import { Context, ServiceInit } from '@dhira/dsh-cordis'
import {
  validateSupabaseEnv,
  validateTigrisEnv,
  type WorkerRegistryConfig,
  type TrafficRouterConfig,
  EnvironmentType,
  workerId,
  githubAccountId,
  commitSha,
  workerUrl,
} from '@dhira/dsh-shared'
import { WorkerRegistry } from '@dhira/dsh-worker-registry'
import { HealthMonitor, type HealthMonitorOptions } from '@dhira/dsh-health-monitor'
import type { HealthMonitor as HealthMonitorType } from '@dhira/dsh-health-monitor'
import { CodespaceManager, type CodespaceManagerOptions } from '@dhira/dsh-codespace-manager'
import type { CodespaceManager as CodespaceManagerType } from '@dhira/dsh-codespace-manager'
import { TrafficRouter, type TrafficRouterOptions } from '@dhira/dsh-traffic-router'
import type { TrafficRouter as TrafficRouterType } from '@dhira/dsh-traffic-router'
import { TigrisStorage, type TigrisStorageOptions } from '@dhira/dsh-tigris-storage'
import type { TigrisStorage as TigrisStorageType } from '@dhira/dsh-tigris-storage'

/** Determine environment type from env. */
function getEnvironmentType(): EnvironmentType {
  const env = process.env.ENVIRONMENT_TYPE
  if (env === 'render') return 'render'
  if (env === 'codespace') return 'codespace'
  // Default: if running on Render (RENDER env var), treat as render
  if (process.env.RENDER) return 'render'
  // Default: if running in Codespace, treat as codespace
  if (process.env.CODESPACES) return 'codespace'
  return 'render'
}

/** Get running commit SHA from env. */
function getRunningCommitSha(): string {
  return (
    process.env.RUNNING_COMMIT_SHA ||
    process.env.GITHUB_SHA ||
    process.env.RENDER_GIT_COMMIT ||
    'unknown'
  )
}

/** Get worker id from env or generate one. */
function getWorkerId(): string {
  return (
    process.env.WORKER_ID ||
    process.env.CODESPACE_NAME ||
    `dhira-${process.env.HOSTNAME ?? 'unknown'}-${Date.now()}`
  )
}

/** Get current URL from env. */
function getCurrentUrl(): string {
  // Public Codespace URL format: https://<codespace>-<port>.app.github.dev
  if (process.env.CURRENT_URL) return process.env.CURRENT_URL
  if (process.env.RENDER_EXTERNAL_URL) return process.env.RENDER_EXTERNAL_URL
  if (process.env.CODESPACE_NAME && process.env.PORT) {
    return `https://${process.env.CODESPACE_NAME}-${process.env.PORT}.app.github.dev`
  }
  return `http://localhost:${process.env.PORT ?? 3000}`
}

/** Parse Codespace account tokens from env vars. */
function parseCodespaceAccounts(): Array<{
  accountId: string
  token: string
  githubUsername: string
}> {
  const accounts: Array<{ accountId: string; token: string; githubUsername: string }> = []
  let index = 1
  while (true) {
    const token = process.env[`GITHUB_CODESPACE_TOKEN_${index}`]
    if (!token) break
    const username = process.env[`GITHUB_CODESPACE_USERNAME_${index}`] || `codespace-${index}`
    const accountId = process.env.CODESPACE_NAME ?? `codespace-${index}`
accounts.push({ accountId, token, githubUsername: username })
    index++
    if (index > 100) break // safety cap
  }
  return accounts
}

/** Parse admin GitHub token. */
function getAdminToken(): string | null {
  return process.env.GITHUB_ADMIN_TOKEN ?? null
}

/** Parse worker authorization token. */
function getWorkerToken(): string | null {
  return process.env.DHIRA_WORKER_TOKEN ?? null
}

/** Extract bearer token from Authorization header. */
function getBearerToken(req: IncomingMessage): string | null {
  const auth = req.headers.authorization
  if (!auth || !auth.startsWith('Bearer ')) return null
  return auth.slice(7)
}

/** Check if a request is authenticated as admin or worker.
 * Returns true if the bearer token matches admin or worker token.
 */
function isAuthenticated(req: IncomingMessage): boolean {
  const token = getBearerToken(req)
  if (!token) return false
  if (getAdminToken() && token === getAdminToken()) return true
  if (getWorkerToken() && token === getWorkerToken()) return true
  return false
}

/** Send a 401 Unauthorized response. */
function sendUnauthorized(res: import('node:http').ServerResponse): void {
  res.setHeader('Content-Type', 'application/json')
  res.writeHead(401)
  res.end(JSON.stringify({ error: 'unauthorized: missing or invalid bearer token' }))
}

/** Check authentication for protected routes. Returns true if authenticated, false if 401 was sent. */
function requireAuth(req: IncomingMessage, res: import('node:http').ServerResponse): boolean {
  if (isAuthenticated(req)) return true
  sendUnauthorized(res)
  return false
}

/** Parse repository info. */
function getRepositoryConfig(): { owner: string; name: string } | null {
  const owner = process.env.GITHUB_REPOSITORY_OWNER
  const name = process.env.GITHUB_REPOSITORY_NAME
  if (!owner || !name) return null
  return { owner, name }
}

/** Trigger GitHub Action repository_dispatch to update Cloudflare Pages with new Codespace URL. */
async function triggerGithubAction(newUrl: string): Promise<void> {
  const adminToken = process.env.GITHUB_ADMIN_TOKEN
  const repoConfig = getRepositoryConfig()

  if (!adminToken || !repoConfig) {
    console.warn('dhira-backend: missing GITHUB_ADMIN_TOKEN or repo config — skipping GitHub Action trigger')
    return
  }

  try {
    const res = await fetch(`https://api.github.com/repos/${repoConfig.owner}/${repoConfig.name}/dispatches`, {
      method: 'POST',
      headers: {
        'Authorization': `token ${adminToken}`,
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        event_type: 'codespace-url-changed',
        client_payload: { url: newUrl },
      }),
    })

    if (res.ok) {
      console.log(`dhira-backend: GitHub Action triggered — Cloudflare Pages will update to ${newUrl}`)
    } else {
      const body = await res.text().catch(() => '')
      console.warn(`dhira-backend: GitHub Action trigger failed (${res.status}): ${body}`)
    }
  } catch (error) {
    console.warn('dhira-backend: GitHub Action trigger error', error)
  }
}

/** Build the Cordis context with all Dhira plugins registered. */
async function buildContext(): Promise<Context> {
  const ctx = new Context()

  // Validate required env vars (non-fatal — backend should still start)
  let supabaseValid = true
  let tigrisValid = true
  try {
    validateSupabaseEnv(
      process.env.SUPABASE_URL,
      process.env.SUPABASE_ANON_KEY,
      process.env.SUPABASE_SERVICE_ROLE_KEY,
    )
  } catch (error) {
    supabaseValid = false
    console.warn('dhira-backend: Supabase env validation failed:', error instanceof Error ? error.message : error)
  }
  try {
    validateTigrisEnv(
      process.env.TIGRIS_ENDPOINT,
      process.env.TIGRIS_ACCESS_KEY_ID,
      process.env.TIGRIS_SECRET_ACCESS_KEY,
      process.env.TIGRIS_BUCKET,
    )
  } catch (error) {
    tigrisValid = false
    console.warn('dhira-backend: Tigris env validation failed:', error instanceof Error ? error.message : error)
  }

  if (!supabaseValid || !tigrisValid) {
    console.warn('dhira-backend: Some env vars missing. Backend will start but may have limited functionality.')
  }

  const environmentType = getEnvironmentType()
  const workerIdValue = getWorkerId()
  const runningCommitSha = getRunningCommitSha()
  const currentUrl = getCurrentUrl()
  const isRender = environmentType === 'render'
  const adminToken = getAdminToken()
  const repoConfig = getRepositoryConfig()
  const codespaceAccounts = parseCodespaceAccounts()

  // Worker registry config
  const workerRegistryConfig: WorkerRegistryConfig = {
    supabaseUrl: process.env.SUPABASE_URL!,
    supabaseServiceRoleKey: process.env.SUPABASE_SERVICE_ROLE_KEY!,
    heartbeatExpiryMs: parseInt(process.env.WORKER_HEARTBEAT_EXPIRY_MS ?? '180000', 10), // 3 min
    healthCheckIntervalMs: parseInt(process.env.WORKER_HEALTH_CHECK_INTERVAL_MS ?? '30000', 10), // 30s
    leaseDurationMs: parseInt(process.env.WORKER_LEASE_DURATION_MS ?? '300000', 10), // 5 min
  }

  // Authorized worker ids (prevents unauthorized registration)
  const authorizedWorkerIds = new Set<string>()
  // Add Render worker id as authorized
  authorizedWorkerIds.add(workerIdValue)
  // Add all codespace worker ids (accountId already equals CODESPACE_NAME)
  for (const acc of codespaceAccounts) {
    authorizedWorkerIds.add(acc.accountId)
  }

  // Create and register WorkerRegistry
  const workerRegistry = new WorkerRegistry(ctx, {
    config: workerRegistryConfig,
    authorizedWorkerIds,
  })
  ctx.provide('workerRegistry', workerRegistry)

  // Create and register HealthMonitor
  const healthMonitorOptions: HealthMonitorOptions = {
    workerId: workerIdValue,
    environmentType,
    runningCommitSha,
    currentUrl,
    heartbeatIntervalMs: parseInt(process.env.HEARTBEAT_INTERVAL_MS ?? '30000', 10),
    workerRegistry,
    supabaseUrl: process.env.SUPABASE_URL,
    supabaseServiceRoleKey: process.env.SUPABASE_SERVICE_ROLE_KEY,
    tigrisEndpoint: process.env.TIGRIS_ENDPOINT,
  }
  const healthMonitor = new HealthMonitor(ctx, healthMonitorOptions)
  ctx.provide('healthMonitor', healthMonitor)

  // Create and register CodespaceManager
  const codespaceManagerOptions: CodespaceManagerOptions = {
    adminToken,
    repositoryOwner: repoConfig?.owner ?? 'unknown',
    repositoryName: repoConfig?.name ?? 'unknown',
    codespaceAccounts: codespaceAccounts.map(acc => ({
      accountId: acc.accountId,
      token: acc.token,
      githubUsername: acc.githubUsername,
    })),
    workerRegistry,
    isRender,
  }
  const codespaceManager = new CodespaceManager(ctx, codespaceManagerOptions)
  ctx.provide('codespaceManager', codespaceManager)

  // Create and register TrafficRouter
  const trafficRouterConfig: TrafficRouterConfig = {
    renderWorkerId: workerId(workerIdValue),
    selectionStrategy: (process.env.TRAFFIC_SELECTION_STRATEGY as
      | 'round-robin' | 'least-loaded' | 'render-first') ?? 'render-first',
    preferCodespaces: process.env.PREFER_CODESPACES !== 'false',
  }
  const trafficRouterOptions: TrafficRouterOptions = {
    workerRegistry,
    config: trafficRouterConfig,
  }
  const trafficRouter = new TrafficRouter(ctx, trafficRouterOptions)
  ctx.provide('trafficRouter', trafficRouter)

  // Create and register TigrisStorage
  const tigrisConfig = {
    endpoint: process.env.TIGRIS_ENDPOINT!,
    accessKeyId: process.env.TIGRIS_ACCESS_KEY_ID!,
    secretAccessKey: process.env.TIGRIS_SECRET_ACCESS_KEY!,
    bucket: process.env.TIGRIS_BUCKET!,
    presignedUrlExpirySeconds: parseInt(process.env.TIGRIS_PRESIGNED_URL_EXPIRY_SECONDS ?? '900', 10),
  }
  const tigrisStorageOptions: TigrisStorageOptions = { config: tigrisConfig }
  const tigrisStorage = new TigrisStorage(ctx, tigrisStorageOptions)
  ctx.provide('tigrisStorage', tigrisStorage)

  // Initialize all services
  await workerRegistry[ServiceInit]()
  await healthMonitor[ServiceInit]()
  await codespaceManager[ServiceInit]()
  await trafficRouter[ServiceInit]()
  await tigrisStorage[ServiceInit]()

  // Register worker with the registry (self-registration)
  // Non-fatal: if Supabase is unreachable, backend still starts
  try {
    const registration = {
      workerId: workerId(workerIdValue),
      githubAccountId: githubAccountId(
        isRender ? 'render-admin' : `codespace-${codespaceAccounts[0]?.accountId ?? 'unknown'}`,
      ),
      codespaceId: isRender ? null : process.env.CODESPACE_NAME ?? null,
      environmentType,
      currentUrl: workerUrl(currentUrl),
      runningCommitSha: commitSha(runningCommitSha),
    }
    const { urlChanged } = await workerRegistry.registerWorker(registration)
    // If Render URL changed (e.g., after redeploy), notify Cloudflare Pages via GitHub Action
    if (urlChanged) {
      void triggerGithubAction(workerUrl(currentUrl))
    }
  } catch (error) {
    ctx.logger.warn(
      `Dhira: worker registration failed (non-fatal): ${error instanceof Error ? error.message : String(error)}`,
    )
  }
  ctx.logger.info(
    `Dhira backend started: worker=${workerIdValue}, env=${environmentType}, url=${currentUrl}`,
  )

  // If Render, start all Codespaces
  if (isRender && adminToken && repoConfig) {
    void codespaceManager.startAllCodespaces().then(results => {
      for (const result of results) {
        if (result.error) {
          ctx.logger.error(
            `Dhira: failed to start Codespace ${result.codespaceId}: ${result.error}`,
          )
        } else {
          ctx.logger.info(
            `Dhira: Codespace ${result.codespaceId} ${result.status} (account ${result.accountId})`,
          )
        }
      }
    }).catch(error => {
      ctx.logger.error('Dhira: failed to start Codespaces', error)
    })
  }

  return ctx
}

/** Create an HTTP server with Dhira routes. */
function createDhiraServer(ctx: Context): ReturnType<typeof createServer> {
  const workerRegistry = ctx.get('workerRegistry') as WorkerRegistry
  const healthMonitor = ctx.get('healthMonitor') as HealthMonitorType
  const trafficRouter = ctx.get('trafficRouter') as TrafficRouterType
  const codespaceManager = ctx.get('codespaceManager') as CodespaceManagerType
  const tigrisStorage = ctx.get('tigrisStorage') as TigrisStorageType

  const server = createServer(async (req, res) => {
    const url = new URL(req.url ?? '/', `http://localhost:${process.env.PORT ?? 3000}`)
    const pathname = url.pathname

    // Set CORS headers
    res.setHeader('Access-Control-Allow-Origin', '*')
    res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
    res.setHeader('Access-Control-Allow-Headers', 'Content-Type, Authorization')

    if (req.method === 'OPTIONS') {
      res.writeHead(204)
      res.end()
      return
    }

    res.setHeader('Content-Type', 'application/json')

    try {
      // Health endpoints — public
      if (pathname === '/health/live' && req.method === 'GET') {
        res.writeHead(200)
        res.end(JSON.stringify({ status: 'alive', timestamp: Date.now() }))
        return
      }

      if (pathname === '/health/ready' && req.method === 'GET') {
        const health = healthMonitor.getHealth()
        const statusCode = health.ready ? 200 : 503
        res.writeHead(statusCode)
        res.end(JSON.stringify(health))
        return
      }

      // Backward-compatible /health — returns readiness
      if (pathname === '/health' && req.method === 'GET') {
        const health = healthMonitor.getHealth()
        const statusCode = health.ready ? 200 : 503
        res.writeHead(statusCode)
        res.end(JSON.stringify(health))
        return
      }

      // Worker registration endpoint (called by Codespaces) — requires auth
      if (pathname === '/worker/register' && req.method === 'POST') {
        if (!requireAuth(req, res)) return
        const body = await readBody(req)
        const registration = JSON.parse(body)
        const { worker, urlChanged } = await workerRegistry.registerWorker(registration)
        // If a Codespace URL changed, notify Cloudflare Pages via GitHub Action
        if (urlChanged) {
          void triggerGithubAction(registration.currentUrl)
        }
        res.writeHead(200)
        res.end(JSON.stringify({ ok: true, worker, urlChanged }))
        return
      }

      // Worker heartbeat endpoint — requires auth
      if (pathname === '/worker/heartbeat' && req.method === 'POST') {
        if (!requireAuth(req, res)) return
        const body = await readBody(req)
        const heartbeat = JSON.parse(body)
        await workerRegistry.recordHeartbeat(heartbeat)
        res.writeHead(200)
        res.end(JSON.stringify({ ok: true }))
        return
      }

      // List workers (Render only) — requires auth
      if (pathname === '/worker/list' && req.method === 'GET') {
        if (!requireAuth(req, res)) return
        const workers = await workerRegistry.listWorkers()
        res.writeHead(200)
        res.end(JSON.stringify({ workers }))
        return
      }

      // Deployment status endpoint — public
      if (pathname === '/deploy-status' && req.method === 'GET') {
        const statusFile = '/tmp/dhira-deploy-status.json'
        let status = {
          step: 'unknown',
          status: 'unknown',
          message: 'Deployment status not available',
          timestamp: new Date().toISOString(),
          steps: {
            git_auth: 'pending',
            git_pull: 'pending',
            npm_install: 'pending',
            ts_build: 'pending',
            backend_start: 'pending',
            health_check: 'pending'
          }
        }
        try {
          if (existsSync(statusFile)) {
            const data = await fsPromises.readFile(statusFile, 'utf8')
            status = JSON.parse(data)
          }
        } catch (error) {
          ctx.logger.warn('Failed to read deploy status file', error)
        }

        // Add checkmark emojis for each step
        const checkmark = (s: string): string => {
          switch (s) {
            case 'completed': return '✅'
            case 'in_progress': return '⏳'
            case 'failed': return '❌'
            default: return '⏸️'
          }
        }

        const response = {
          ...status,
          step_status: {
            git_auth: `${checkmark(status.steps.git_auth)} ${status.steps.git_auth}`,
            git_pull: `${checkmark(status.steps.git_pull)} ${status.steps.git_pull}`,
            npm_install: `${checkmark(status.steps.npm_install)} ${status.steps.npm_install}`,
            ts_build: `${checkmark(status.steps.ts_build)} ${status.steps.ts_build}`,
            backend_start: `${checkmark(status.steps.backend_start)} ${status.steps.backend_start}`,
            health_check: `${checkmark(status.steps.health_check)} ${status.steps.health_check}`
          },
          all_completed: Object.values(status.steps).every(s => s === 'completed')
        }

        res.writeHead(200)
        res.end(JSON.stringify(response, null, 2))
        return
      }

      // Select worker for traffic routing
      if (pathname === '/worker/select' && req.method === 'GET') {
        const selection = await trafficRouter.selectWorker()
        if (!selection) {
          res.writeHead(503)
          res.end(JSON.stringify({ error: 'no healthy workers available' }))
          return
        }
        res.writeHead(200)
        res.end(JSON.stringify(selection))
        return
      }

      // Start Codespaces (Render only) — requires auth
      if (pathname === '/codespaces/start' && req.method === 'POST') {
        if (!requireAuth(req, res)) return
        const results = await codespaceManager.startAllCodespaces()
        res.writeHead(200)
        res.end(JSON.stringify({ results }))
        return
      }

      // Tigris presigned upload URL — requires auth
      if (pathname === '/storage/presigned-upload' && req.method === 'POST') {
        if (!requireAuth(req, res)) return
        const body = await readBody(req)
        const { objectKey, contentType } = JSON.parse(body)
        const result = await tigrisStorage.getPresignedUploadUrl(objectKey, contentType)
        res.writeHead(200)
        res.end(JSON.stringify(result))
        return
      }

      // Tigris presigned download URL — requires auth
      if (pathname === '/storage/presigned-download' && req.method === 'POST') {
        if (!requireAuth(req, res)) return
        const body = await readBody(req)
        const { objectKey } = JSON.parse(body)
        const result = await tigrisStorage.getPresignedDownloadUrl(objectKey)
        res.writeHead(200)
        res.end(JSON.stringify(result))
        return
      }

      // Chat endpoint — requires auth
      if (pathname === '/chat' && req.method === 'POST') {
        if (!requireAuth(req, res)) return
        const body = await readBody(req)
        const { message } = JSON.parse(body)
        res.writeHead(200)
        res.end(JSON.stringify({ response: `Dhira backend received: "${message}".` }))
        return
      }

      // Serve frontend static files (fallback for client-side routing)
      const frontendDist = join(process.cwd(), 'apps', 'dhira-web', 'dist')
      if (existsSync(frontendDist)) {
        if (pathname === '/' || !pathname.startsWith('/api/') && !pathname.startsWith('/worker/') && !pathname.startsWith('/codespaces/') && !pathname.startsWith('/storage/')) {
          const filePath = join(frontendDist, pathname === '/' ? 'index.html' : pathname.slice(1))
          if (existsSync(filePath)) {
            const ext = filePath.split('.').pop() ?? ''
            const contentType = ext === 'html' ? 'text/html' : ext === 'css' ? 'text/css' : ext === 'js' ? 'application/javascript' : ext === 'svg' ? 'image/svg+xml' : 'application/octet-stream'
            readFile(filePath, (err, data) => {
              if (err) {
                res.writeHead(500)
                res.end(JSON.stringify({ error: 'failed to read file' }))
                return
              }
              res.setHeader('Content-Type', contentType)
              res.writeHead(200)
              res.end(data)
            })
            return
          }
          // Fallback to index.html for client-side routing (SPA)
          readFile(join(frontendDist, 'index.html'), (err, data) => {
            if (err) {
              res.writeHead(500)
              res.end(JSON.stringify({ error: 'failed to read index.html' }))
              return
            }
            res.setHeader('Content-Type', 'text/html')
            res.writeHead(200)
            res.end(data)
          })
          return
        }
      }

      // 404
      res.writeHead(404)
      res.end(JSON.stringify({ error: 'not found' }))
    } catch (error) {
      ctx.logger.error(`Dhira: request error for ${pathname}`, error)
      res.writeHead(500)
      res.end(JSON.stringify({
        error: error instanceof Error ? error.message : String(error),
      }))
    }
  })

  return server
}

/** Read request body as string. */
function readBody(req: IncomingMessage): Promise<string> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = []
    req.on('data', chunk => chunks.push(chunk))
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')))
    req.on('error', reject)
  })
}

/** Main startup. */
async function main(): Promise<void> {
  const port = parseInt(process.env.PORT ?? '3000', 10)
  const host = process.env.HOST ?? '127.0.0.1'

  const ctx = await buildContext()
  const server = createDhiraServer(ctx)

  server.listen(port, host, () => {
    console.log(`Dhira backend listening on http://${host}:${port}`)
    console.log(`Environment: ${getEnvironmentType()}`)
    console.log(`Worker: ${getWorkerId()}`)
  })

  // Graceful shutdown
  const shutdown = async (signal: string): Promise<void> => {
    console.log(`Dhira: received ${signal}, shutting down...`)
    server.close(() => {
      console.log('Dhira: HTTP server closed')
      process.exit(0)
    })
    // Force exit after 10 seconds
    setTimeout(() => process.exit(1), 10000)
  }

  process.on('SIGTERM', () => void shutdown('SIGTERM'))
  process.on('SIGINT', () => void shutdown('SIGINT'))
}

main().catch(error => {
  console.error('Dhira: fatal startup error', error)
  process.exit(1)
})
