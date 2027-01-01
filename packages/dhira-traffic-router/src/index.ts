/**
 * Traffic router Cordis plugin (`ctx.trafficRouter`).
 * Selects healthy workers for request routing with configurable strategies.
 * @module @dhira/dsh-traffic-router
 */

import { Context, Service, ServiceInit, ServiceDispose } from '@dhira/dsh-cordis'
import {
  type WorkerRegistry,
  type WorkerRecord,
  type WorkerSelection,
  type TrafficRouterConfig,
  type EnvironmentType,
  workerId,
  workerUrl,
} from '@dhira/dsh-shared'

declare module '@deepseek-ai/cordis' {
  interface Context {
    trafficRouter: TrafficRouter
  }
}

/** Options for creating the traffic router plugin. */
export interface TrafficRouterOptions {
  /** Worker registry service (injected). */
  readonly workerRegistry: WorkerRegistry
  /** Traffic router configuration. */
  readonly config: TrafficRouterConfig
}

/** Round-robin state for selection strategy. */
let roundRobinIndex = 0

/** Cordis service for traffic routing. */
export class TrafficRouter extends Service {
  static readonly unit = 'trafficRouter'

  private readonly workerRegistry: WorkerRegistry
  private readonly config: TrafficRouterConfig
  private privateRoundRobinIndex = 0

  constructor(ctx: Context, options: TrafficRouterOptions) {
    super(ctx, 'trafficRouter')
    this.workerRegistry = options.workerRegistry
    this.config = options.config
  }

  /** [ServiceInit] — log configuration. */
  async [ServiceInit](): Promise<void> {
    this.ctx.logger.info(
      `dhira-traffic-router: initialized (strategy=${this.config.selectionStrategy}, preferCodespaces=${this.config.preferCodespaces})`,
    )
  }

  /** [ServiceDispose] — nothing to clean up. */
  async [ServiceDispose](): Promise<void> {
    this.ctx.logger.info('dhira-traffic-router: disposed')
  }

  /**
   * Select a healthy worker for routing a request.
   * Returns Render worker if no healthy Codespaces are available (fallback).
   */
  async selectWorker(): Promise<WorkerSelection | null> {
    const healthyWorkers = await this.workerRegistry.listWorkers({
      status: 'healthy',
    })

    if (healthyWorkers.length === 0) {
      this.ctx.logger.warn('dhira-traffic-router: no healthy workers available')
      return null
    }

    // Separate Render and Codespace workers
    const renderWorkers = healthyWorkers.filter(w => w.environmentType === 'render')
    const codespaceWorkers = healthyWorkers.filter(w => w.environmentType === 'codespace')

    let selected: WorkerRecord | null = null
    let reason: string

    switch (this.config.selectionStrategy) {
      case 'render-first':
        // Prefer Render as fallback, use Codespaces if available
        if (codespaceWorkers.length > 0 && this.config.preferCodespaces) {
          selected = codespaceWorkers[0]
          reason = 'codespace (preferred, render-first)'
        } else if (renderWorkers.length > 0) {
          selected = renderWorkers[0]
          reason = 'render (fallback)'
        } else {
          selected = codespaceWorkers[0]
          reason = 'codespace (only available)'
        }
        break

      case 'round-robin':
        // Round-robin across all healthy workers
        const allWorkers = [...codespaceWorkers, ...renderWorkers]
        if (allWorkers.length === 0) return null
        selected = allWorkers[this.privateRoundRobinIndex % allWorkers.length]
        this.privateRoundRobinIndex = (this.privateRoundRobinIndex + 1) % allWorkers.length
        reason = 'round-robin'
        break

      case 'least-loaded':
        // Select the worker with fastest last health check (proxy for load)
        const sorted = healthyWorkers.sort(
          (a, b) => (a.lastHealthCheck ?? 0) - (b.lastHealthCheck ?? 0),
        )
        selected = sorted[0]
        reason = 'least-loaded (fastest health check)'
        break
    }

    if (!selected) return null

    return {
      workerId: selected.id,
      workerUrl: selected.currentUrl ?? workerUrl(''),
      environmentType: selected.environmentType,
      reason,
    }
  }

  /**
   * Get all healthy workers for load balancing decisions.
   */
  async getHealthyWorkers(): Promise<WorkerRecord[]> {
    return this.workerRegistry.listWorkers({ status: 'healthy' })
  }

  /**
   * Check if Render is available as fallback.
   */
  async isRenderAvailable(): Promise<boolean> {
    const renderWorkers = await this.workerRegistry.listWorkers({
      status: 'healthy',
      environmentType: 'render',
    })
    return renderWorkers.length > 0
  }

  /** Effect registration for Cordis lifecycle. */
  registerEffect(): () => void {
    return this.ctx.effect(async () => {
      await this[ServiceInit]()
    }, 'trafficRouter.init')
  }
}

export default TrafficRouter
export type { TrafficRouterOptions }
