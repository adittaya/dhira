/**
 * Health monitor Cordis plugin (`ctx.healthMonitor`).
 * Exposes a health endpoint and sends periodic heartbeats to the worker registry.
 * @module @dhira/dsh-health-monitor
 */

import { Context, Service, ServiceInit, ServiceDispose } from '@dhira/dsh-cordis'
import { createClient } from '@supabase/supabase-js'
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
    // Check dependencies before declaring ready
    this.services = {
      supabase: 'unknown',
      tigris: 'unknown',
    }

    let allReady = true

    // Check Supabase connectivity
    if (this.supabaseUrl && this.supabaseServiceRoleKey) {
      try {
        const supabase = createClient(this.supabaseUrl, this.supabaseServiceRoleKey)
        const { error } = await supabase.from('workers').select('count', { head: true })
        if (error) {
          console.warn(`dhira-health-monitor: Supabase check failed: ${error.message}`)
          this.services.supabase = 'disconnected'
          allReady = false
        } else {
          this.services.supabase = 'connected'
        }
      } catch (error) {
        console.warn(
          `dhira-health-monitor: Supabase check error: ${error instanceof Error ? error.message : String(error)}`,
        )
        this.services.supabase = 'disconnected'
        allReady = false
      }
    }

    // Check Tigris endpoint reachability
    if (this.tigrisEndpoint) {
      try {
        const res = await fetch(this.tigrisEndpoint, { method: 'HEAD' })
        if (res.ok || res.status === 403 || res.status === 401) {
          // Tigris responded (even auth errors mean it's reachable)
          this.services.tigris = 'connected'
        } else {
          this.services.tigris = 'disconnected'
          allReady = false
        }
      } catch (error) {
        console.warn(
          `dhira-health-monitor: Tigris check error: ${error instanceof Error ? error.message : String(error)}`,
        )
        this.services.tigris = 'disconnected'
        allReady = false
      }
    }

    this.ready = allReady
    this.heartbeatTimer = setInterval(
      () => void this.sendHeartbeat(),
      this.heartbeatIntervalMs,
    )
    // Send initial heartbeat immediately
    void this.sendHeartbeat()
    this.ctx.logger.info(
      `dhira-health-monitor: initialized (worker=${this.workerId}, env=${this.environmentType}, ready=${this.ready})`,
    )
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
