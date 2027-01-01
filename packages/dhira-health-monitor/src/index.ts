/**
 * Health monitor Cordis plugin (`ctx.healthMonitor`).
 * Exposes a health endpoint and sends periodic heartbeats to the worker registry.
 * @module @dhira/dsh-health-monitor
 */

import { Context, Service, ServiceInit, ServiceDispose } from '@dhira/dsh-cordis'
import { createSupabaseAdminClient } from '@dhira/dsh-shared'
import type { WorkerRegistry } from '@dhira/dsh-worker-registry'
import {
  type WorkerHeartbeat,
  type EnvironmentType,
  workerId,
  commitSha,
  workerUrl,
} from '@dhira/dsh-shared'

declare module '@dhira/dsh-cordis' {
  interface Context {
    healthMonitor: HealthMonitor
  }
}

/** Options for creating the health monitor plugin. */
export interface HealthMonitorOptions {
  /** Worker id for this instance. */
  readonly workerId: string
  /** Environment type: render or codespace. */
  readonly environmentType: EnvironmentType
  /** Running commit SHA. */
  readonly runningCommitSha: string
  /** Current application URL. */
  readonly currentUrl: string
  /** Heartbeat interval in ms. */
  readonly heartbeatIntervalMs?: number
  /** Worker registry service (injected). */
  readonly workerRegistry: WorkerRegistry
  /** Supabase URL for readiness check. */
  readonly supabaseUrl?: string
  /** Supabase service role key for readiness check. */
  readonly supabaseServiceRoleKey?: string
  /** Tigris endpoint for readiness check. */
  readonly tigrisEndpoint?: string
}

/** Health response payload. */
export interface HealthResponse {
  /** Application status. */
  readonly status: string
  /** Worker id. */
  readonly workerId: string
  /** Environment type: render or codespace. */
  readonly environmentType: EnvironmentType
  /** Running commit SHA. */
  readonly runningCommitSha: string
  /** Current readiness. */
  readonly ready: boolean
  /** Service connectivity status. */
  readonly services: Record<string, 'connected' | 'disconnected' | 'unknown'>
  /** Timestamp. */
  readonly timestamp: number
}

/** Cordis service for health monitoring. */
export class HealthMonitor extends Service {
  static readonly unit = 'healthMonitor'

  private readonly workerId: string
  private readonly environmentType: EnvironmentType
  private readonly runningCommitSha: string
  private readonly currentUrl: string
  private readonly heartbeatIntervalMs: number
  private readonly workerRegistry: WorkerRegistry
  private readonly supabaseUrl?: string
  private readonly supabaseServiceRoleKey?: string
  private readonly tigrisEndpoint?: string
  private heartbeatTimer: ReturnType<typeof setInterval> | null = null
  private dependencyCheckInFlight = false
  private ready = false
  private services: Record<string, 'connected' | 'disconnected' | 'unknown'> = {
    supabase: 'unknown',
    tigris: 'unknown',
  }

  constructor(ctx: Context, options: HealthMonitorOptions) {
    super(ctx, 'healthMonitor')
    this.workerId = options.workerId
    this.environmentType = options.environmentType
    this.runningCommitSha = options.runningCommitSha
    this.currentUrl = options.currentUrl
    this.heartbeatIntervalMs = options.heartbeatIntervalMs ?? 30000
    this.workerRegistry = options.workerRegistry
    this.supabaseUrl = options.supabaseUrl
    this.supabaseServiceRoleKey = options.supabaseServiceRoleKey
    this.tigrisEndpoint = options.tigrisEndpoint
  }

  override async [ServiceInit](): Promise<void> {
    // Start the HTTP server without waiting for external services.
    // Render gates traffic on /health/ready; /health/live remains process-only.
    this.services = {
      supabase: this.supabaseUrl && this.supabaseServiceRoleKey ? 'unknown' : 'disconnected',
      tigris: this.tigrisEndpoint ? 'unknown' : 'disconnected',
    }
    this.ready = false
    this.heartbeatTimer = setInterval(() => {
      void this.checkDependencies()
    }, this.heartbeatIntervalMs)

    void this.checkDependencies()
    this.ctx.logger.info(
      `dhira-health-monitor: initialized (worker=${this.workerId}, env=${this.environmentType}); dependency checks running asynchronously`,
    )
  }

  /** Check required dependencies concurrently with bounded network timeouts. */
  private async checkDependencies(): Promise<void> {
    if (this.dependencyCheckInFlight) return
    this.dependencyCheckInFlight = true

    try {
      const [supabaseStatus, tigrisStatus] = await Promise.all([
        (async (): Promise<'connected' | 'disconnected'> => {
          if (!this.supabaseUrl || !this.supabaseServiceRoleKey) return 'disconnected'
          try {
            const supabase = createSupabaseAdminClient(this.supabaseUrl, this.supabaseServiceRoleKey)
            const { error } = await supabase.from('workers').select('count', { head: true })
            if (error) {
              this.ctx.logger.warn(`dhira-health-monitor: Supabase check failed: ${error.message}`)
              return 'disconnected'
            }
            return 'connected'
          } catch (error) {
            this.ctx.logger.warn(
              `dhira-health-monitor: Supabase check error: ${error instanceof Error ? error.message : String(error)}`,
            )
            return 'disconnected'
          }
        })(),
        (async (): Promise<'connected' | 'disconnected'> => {
          if (!this.tigrisEndpoint) return 'disconnected'
          try {
            const response = await fetch(this.tigrisEndpoint, {
              method: 'HEAD',
              signal: AbortSignal.timeout(5000),
            })
            return response.ok || response.status === 401 || response.status === 403
              ? 'connected'
              : 'disconnected'
          } catch (error) {
            this.ctx.logger.warn(
              `dhira-health-monitor: Tigris check error: ${error instanceof Error ? error.message : String(error)}`,
            )
            return 'disconnected'
          }
        })(),
      ])

      this.services = { supabase: supabaseStatus, tigris: tigrisStatus }
      this.ready = supabaseStatus === 'connected' && tigrisStatus === 'connected'
      if (this.ready) void this.sendHeartbeat()
    } finally {
      this.dependencyCheckInFlight = false
    }
  }

  override async [ServiceDispose](): Promise<void> {
    if (this.heartbeatTimer) {
      clearInterval(this.heartbeatTimer)
      this.heartbeatTimer = null
    }
    this.ready = false
    this.ctx.logger.info('dhira-health-monitor: disposed')
  }

  /**
   * Get the health response for this worker instance.
   */
  getHealth(): HealthResponse {
    return {
      status: this.ready ? 'healthy' : 'starting',
      workerId: this.workerId,
      environmentType: this.environmentType,
      runningCommitSha: this.runningCommitSha,
      ready: this.ready,
      services: this.services,
      timestamp: Date.now(),
    }
  }

  /**
   * Mark this worker as ready (health checks pass).
   */
  setReady(ready: boolean): void {
    this.ready = ready
  }

  /**
   * Send a heartbeat to the worker registry.
   */
  async sendHeartbeat(): Promise<void> {
    if (!this.ready) return

    const heartbeat: WorkerHeartbeat = {
      workerId: workerId(this.workerId),
      status: this.ready ? 'healthy' : 'starting',
      runningCommitSha: commitSha(this.runningCommitSha),
      currentUrl: workerUrl(this.currentUrl),
    }

    try {
      await this.workerRegistry.recordHeartbeat(heartbeat)
    } catch (error) {
      this.ctx.logger.warn(
        `dhira-health-monitor: heartbeat failed: ${error instanceof Error ? error.message : String(error)}`,
      )
    }
  }

  /**
   * Register an HTTP health handler on a web server.
   * Usage: healthMonitor.registerHealthHandler(webServer, '/health')
   */
  registerHealthHandler(
    registerRoute: (path: string, handler: (req: Request) => Promise<Response>) => void,
  ): void {
    registerRoute('/health', async (_req) => {
      const health = this.getHealth()
      return new Response(JSON.stringify(health), {
        status: health.ready ? 200 : 503,
        headers: { 'Content-Type': 'application/json' },
      })
    })
    this.ctx.logger.info('dhira-health-monitor: health endpoint registered at /health')
  }

  /** Effect registration for Cordis lifecycle. */
  registerEffect(): () => void {
    return this.ctx.effect(async () => {
      await this[ServiceInit]()
    }, undefined, 'healthMonitor.init')
  }
}

export default HealthMonitor
