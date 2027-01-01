/**
 * Health monitor Cordis plugin (`ctx.healthMonitor`).
 * Exposes a health endpoint and sends periodic heartbeats to the worker registry.
 * @module @dhira/dsh-health-monitor
 */

import { Context, Service, ServiceInit, ServiceDispose } from '@dhira/dsh-cordis'
import {
  type WorkerRegistry,
  type WorkerHeartbeat,
  type EnvironmentType,
  workerId,
  commitSha,
  workerUrl,
} from '@dhira/dsh-shared'

declare module '@deepseek-ai/cordis' {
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
}

/** Health response payload. */
export interface HealthResponse {
  /** Application status. */
  readonly status: string
  /** Worker id. */
  readonly workerId: string
  /** Environment type. */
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
  private heartbeatTimer: ReturnType<typeof setInterval> | null = null
  private ready = false

  constructor(ctx: Context, options: HealthMonitorOptions) {
    super(ctx, 'healthMonitor')
    this.workerId = options.workerId
    this.environmentType = options.environmentType
    this.runningCommitSha = options.runningCommitSha
    this.currentUrl = options.currentUrl
    this.heartbeatIntervalMs = options.heartbeatIntervalMs ?? 30000
    this.workerRegistry = options.workerRegistry
  }

  /** [ServiceInit] — start heartbeat timer, mark ready. */
  async [ServiceInit](): Promise<void> {
    this.ready = true
    this.heartbeatTimer = setInterval(
      () => void this.sendHeartbeat(),
      this.heartbeatIntervalMs,
    )
    // Send initial heartbeat immediately
    void this.sendHeartbeat()
    this.ctx.logger.info(
      `dhira-health-monitor: initialized (worker=${this.workerId}, env=${this.environmentType})`,
    )
  }

  /** [ServiceDispose] — stop heartbeat timer. */
  async [ServiceDispose](): Promise<void> {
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
      services: {
        supabase: 'unknown',
        tigris: 'unknown',
      },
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
    registerRoute('/health', async (req) => {
      const health = this.getHealth()
      return new Response(JSON.stringify(health), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })
    })
    this.ctx.logger.info('dhira-health-monitor: health endpoint registered at /health')
  }

  /** Effect registration for Cordis lifecycle. */
  registerEffect(): () => void {
    return this.ctx.effect(async () => {
      await this[ServiceInit]()
    }, 'healthMonitor.init')
  }
}

export default HealthMonitor
export type { HealthMonitorOptions, HealthResponse }
