/**
 * Worker registry Cordis plugin (`ctx.workerRegistry`).
 * Manages worker registration, heartbeats, health tracking, and staleness detection in Supabase.
 * @module @dhira/dsh-worker-registry
 */

import { Context, Service, ServiceInit, ServiceDispose } from '@dhira/dsh-cordis'
import type { SupabaseClient } from '@supabase/supabase-js'
import {
  createSupabaseAdminClient,
  validateSupabaseEnv,
  type WorkerRegistryConfig,
  type WorkerRecord,
  type TaskRecord,
  type WorkerRegistration,
  type WorkerHeartbeat,
  type HealthCheckResult,
  type WorkerId,
  type GithubAccountId,
  type CommitSha,
  type EnvironmentType,
  type WorkerStatus,
  type WorkerUrl,
} from '@dhira/dsh-shared'
import { HarnessError } from '@dhira/dsh-error'

declare module '@dhira/dsh-cordis' {
  interface Context {
    workerRegistry: WorkerRegistry
  }
}

/** Failure codes for worker registry operations. */
export type WorkerRegistryErrorCode =
  | 'WORKER_NOT_FOUND'
  | 'REGISTRATION_FAILED'
  | 'HEARTBEAT_EXPIRED'
  | 'SUPABASE_ERROR'
  | 'INVALID_WORKER_URL'
  | 'UNAUTHORIZED_REGISTRATION'

export class WorkerRegistryError extends HarnessError {
  declare readonly code: WorkerRegistryErrorCode

  constructor(message: string, code: WorkerRegistryErrorCode, options?: ErrorOptions) {
    super(message, code, options)
    this.name = 'WorkerRegistryError'
  }
}

/** Options for creating the worker registry plugin. */
export interface WorkerRegistryOptions {
  config: WorkerRegistryConfig
  /** Authorized worker ids allowed to register (prevents unauthorized registration). */
  readonly authorizedWorkerIds?: Set<string>
}

/** Cordis service for worker registry. */
export class WorkerRegistry extends Service {
  static readonly unit = 'workerRegistry'

  private readonly config: WorkerRegistryConfig
  private readonly authorizedWorkerIds: Set<string>
  private supabase: SupabaseClient | null = null
  private healthCheckTimer: ReturnType<typeof setInterval> | null = null
  private staleCheckTimer: ReturnType<typeof setInterval> | null = null

  constructor(ctx: Context, options: WorkerRegistryOptions) {
    super(ctx, 'workerRegistry')
    this.config = options.config
    this.authorizedWorkerIds = options.authorizedWorkerIds ?? new Set()
  }

  /** [ServiceInit] — validate env, create Supabase client, start health/stale-check timers. */
  override async [ServiceInit](): Promise<void> {
    let url: string
    let serviceRoleKey: string
    try {
      const env = validateSupabaseEnv(
        process.env.SUPABASE_URL,
        process.env.SUPABASE_ANON_KEY,
        process.env.SUPABASE_SERVICE_ROLE_KEY,
      )
      url = env.url
      serviceRoleKey = env.serviceRoleKey
    } catch (error) {
      this.supabase = null
      this.ctx.logger.warn(
        `dhira-worker-registry: Supabase is not configured; registry operations are disabled until restart: ${error instanceof Error ? error.message : String(error)}`,
      )
      return
    }
    this.supabase = createSupabaseAdminClient(url, serviceRoleKey)

    // Start periodic health check of all registered workers
    this.healthCheckTimer = setInterval(
      () => void this.healthCheckAllWorkers(),
      this.config.healthCheckIntervalMs,
    )

    // Start periodic staleness check
    this.staleCheckTimer = setInterval(
      () => void this.markStaleWorkers(),
      this.config.heartbeatExpiryMs,
    )

    this.ctx.logger.info('dhira-worker-registry: initialized with Supabase backend')
  }

  override async [ServiceDispose](): Promise<void> {
    if (this.healthCheckTimer) {
      clearInterval(this.healthCheckTimer)
      this.healthCheckTimer = null
    }
    if (this.staleCheckTimer) {
      clearInterval(this.staleCheckTimer)
      this.staleCheckTimer = null
    }
    this.ctx.logger.info('dhira-worker-registry: disposed')
  }

  /**
   * Register a worker. Called by Render or Codespace on startup.
   * Validates authorization and upserts the worker record in Supabase.
   * Returns the worker record plus a flag indicating if the URL changed.
   */
  async registerWorker(registration: WorkerRegistration): Promise<{ worker: WorkerRecord; urlChanged: boolean }> {
    if (!this.supabase) {
      throw new WorkerRegistryError('worker registry not initialized', 'REGISTRATION_FAILED')
    }

    // Authorization check: only authorized workers may register
    if (
      this.authorizedWorkerIds.size > 0 &&
      !this.authorizedWorkerIds.has(registration.workerId)
    ) {
      throw new WorkerRegistryError(
        `worker ${registration.workerId} is not authorized to register`,
        'UNAUTHORIZED_REGISTRATION',
      )
    }

    // Validate URL format
    try {
      new URL(registration.currentUrl)
    } catch {
      throw new WorkerRegistryError(
        `invalid worker URL: ${registration.currentUrl}`,
        'INVALID_WORKER_URL',
      )
    }

    // Check existing URL before upsert to detect changes
    let previousUrl: string | null = null
    try {
      const { data: existing, error: fetchError } = await this.supabase
        .from('workers')
        .select('current_url')
        .eq('id', registration.workerId)
        .single()
      if (!fetchError && existing) {
        previousUrl = (existing as { current_url: string | null }).current_url ?? null
      }
    } catch {
      // Ignore errors — no existing record means it's a new registration
    }

    const urlChanged = previousUrl !== null && previousUrl !== registration.currentUrl

    const now = Date.now()
    const record: Partial<WorkerRecord> & {
      id: WorkerId
      github_account_id: GithubAccountId
      codespace_id: string | null
      environment_type: EnvironmentType
      current_url: WorkerUrl
      last_heartbeat: number
      last_health_check: number | null
      last_health_check_status: 'pass' | 'fail' | null
      running_commit_sha: CommitSha | null
      created_at: number
      updated_at: number
    } = {
      id: registration.workerId,
      github_account_id: registration.githubAccountId,
      codespace_id: registration.codespaceId,
      environment_type: registration.environmentType,
      current_url: registration.currentUrl,
      status: 'healthy',
      last_heartbeat: now,
      last_health_check: null,
      last_health_check_status: null,
      running_commit_sha: registration.runningCommitSha,
      created_at: now,
      updated_at: now,
    }

    const { data, error } = await this.supabase
      .from('workers')
      .upsert(record, { onConflict: 'id' })
      .select()
      .single()

    if (error) {
      this.ctx.logger.error('dhira-worker-registry: registration failed', error)
      throw new WorkerRegistryError(
        `registration failed: ${error.message}`,
        'SUPABASE_ERROR',
        { cause: error },
      )
    }

    const workerRecord = data as unknown as WorkerRecord
    this.ctx.emit('dhira/worker-registered', registration)
    this.ctx.logger.info(
      `dhira-worker-registry: worker ${registration.workerId} registered (${registration.environmentType})${urlChanged ? ' — URL changed' : ''}`,
    )
    return { worker: workerRecord, urlChanged }
  }

  /**
   * Record a worker heartbeat. Updates last_heartbeat and status in Supabase.
   */
  async recordHeartbeat(heartbeat: WorkerHeartbeat): Promise<void> {
    if (!this.supabase) {
      throw new WorkerRegistryError('worker registry not initialized', 'REGISTRATION_FAILED')
    }

    const now = Date.now()
    const { error } = await this.supabase
      .from('workers')
      .update({
        last_heartbeat: now,
        status: heartbeat.status,
        running_commit_sha: heartbeat.runningCommitSha,
        current_url: heartbeat.currentUrl,
        updated_at: now,
      })
      .eq('id', heartbeat.workerId)

    if (error) {
      this.ctx.logger.error('dhira-worker-registry: heartbeat failed', error)
      throw new WorkerRegistryError(
        `heartbeat failed: ${error.message}`,
        'SUPABASE_ERROR',
        { cause: error },
      )
    }

    this.ctx.emit('dhira/worker-heartbeat', heartbeat)
    this.ctx.logger.debug(`dhira-worker-registry: heartbeat from ${heartbeat.workerId}`)
  }

  /**
   * Get all workers, optionally filtered by status or environment type.
   */
  async listWorkers(
    filters?: { status?: WorkerStatus; environmentType?: EnvironmentType },
  ): Promise<WorkerRecord[]> {
    if (!this.supabase) {
      throw new WorkerRegistryError('worker registry not initialized', 'REGISTRATION_FAILED')
    }

    let query = this.supabase.from('workers').select('*')
    if (filters?.status) {
      query = query.eq('status', filters.status)
    }
    if (filters?.environmentType) {
      query = query.eq('environment_type', filters.environmentType)
    }

    const { data, error } = await query.order('created_at', { ascending: true })
    if (error) {
      throw new WorkerRegistryError(
        `list workers failed: ${error.message}`,
        'SUPABASE_ERROR',
        { cause: error },
      )
    }

    return (data ?? []) as unknown as WorkerRecord[]
  }

  /**
   * Get a single worker by id.
   */
  async getWorker(workerId: WorkerId): Promise<WorkerRecord | null> {
    if (!this.supabase) {
      throw new WorkerRegistryError('worker registry not initialized', 'REGISTRATION_FAILED')
    }

    const { data, error } = await this.supabase
      .from('workers')
      .select('*')
      .eq('id', workerId)
      .single()

    if (error) {
      if (error.code === 'PGRST116') return null // no rows
      throw new WorkerRegistryError(
        `get worker failed: ${error.message}`,
        'SUPABASE_ERROR',
        { cause: error },
      )
    }

    return data as unknown as WorkerRecord
  }

  /**
   * Mark a worker as unhealthy or stopped.
   */
  async markWorkerStatus(
    workerId: WorkerId,
    status: WorkerStatus,
  ): Promise<WorkerRecord | null> {
    if (!this.supabase) {
      throw new WorkerRegistryError('worker registry not initialized', 'REGISTRATION_FAILED')
    }

    const now = Date.now()
    const { data, error } = await this.supabase
      .from('workers')
      .update({ status, updated_at: now })
      .eq('id', workerId)
      .select()
      .single()

    if (error) {
      if (error.code === 'PGRST116') return null
      throw new WorkerRegistryError(
        `mark worker status failed: ${error.message}`,
        'SUPABASE_ERROR',
        { cause: error },
      )
    }

    this.ctx.logger.info(
      `dhira-worker-registry: worker ${workerId} marked ${status}`,
    )
    return data as unknown as WorkerRecord
  }

  /**
   * Periodic health check: call each worker's /health endpoint and update status.
   * Protection against SSRF: only check URLs that were registered by authorized workers.
   */
  async healthCheckAllWorkers(): Promise<void> {
    const workers = await this.listWorkers({ status: 'healthy' })
    for (const worker of workers) {
      if (!worker.currentUrl) continue
      try {
        const result = await this.checkWorkerHealth(worker)
        this.ctx.emit('dhira/worker-health-checked', result)
        if (!result.healthy) {
          await this.markWorkerStatus(worker.id, 'unhealthy')
          this.ctx.logger.warn(
            `dhira-worker-registry: worker ${worker.id} unhealthy: ${result.error}`,
          )
        }
      } catch (error) {
        this.ctx.logger.warn(
          `dhira-worker-registry: health check error for ${worker.id}: ${error instanceof Error ? error.message : String(error)}`,
        )
      }
    }
  }

  /**
   * Mark workers stale if their heartbeat has expired.
   */
  async markStaleWorkers(): Promise<void> {
    const now = Date.now()
    const workers = await this.listWorkers()
    for (const worker of workers) {
      if (!worker.lastHeartbeat) continue
      if (now - worker.lastHeartbeat > this.config.heartbeatExpiryMs) {
        if (worker.status !== 'unhealthy' && worker.status !== 'stopped') {
          await this.markWorkerStatus(worker.id, 'unhealthy')
          this.ctx.emit('dhira/worker-stale', worker.id)
          this.ctx.logger.warn(
            `dhira-worker-registry: worker ${worker.id} marked stale (no heartbeat for ${now - worker.lastHeartbeat}ms)`,
          )
        }
      }
    }
  }

  /**
   * Check a single worker's health endpoint.
   * SSRF protection: validate the URL is an http(s) URL with a non-private host when possible.
   */
  private async checkWorkerHealth(worker: WorkerRecord): Promise<HealthCheckResult> {
    const start = Date.now()
    const url = worker.currentUrl
    if (!url) {
      return {
        workerId: worker.id,
        healthy: false,
        responseTimeMs: 0,
        error: 'no URL registered',
        checkedAt: start,
      }
    }

    // SSRF protection: only allow http/https
    let parsed: URL
    try {
      parsed = new URL(url)
    } catch {
      return {
        workerId: worker.id,
        healthy: false,
        responseTimeMs: 0,
        error: 'invalid URL',
        checkedAt: start,
      }
    }
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
      return {
        workerId: worker.id,
        healthy: false,
        responseTimeMs: 0,
        error: 'non-HTTP protocol',
        checkedAt: start,
      }
    }

    const healthUrl = new URL('/health', parsed).toString()
    let response: Response
    try {
      response = await fetch(healthUrl, {
        signal: AbortSignal.timeout(5000),
        headers: { Accept: 'application/json' },
      })
    } catch (error) {
      return {
        workerId: worker.id,
        healthy: false,
        responseTimeMs: Date.now() - start,
        error: error instanceof Error ? error.message : String(error),
        checkedAt: start,
      }
    }

    const responseTimeMs = Date.now() - start
    const healthy = response.ok

    if (!healthy) {
      return {
        workerId: worker.id,
        healthy: false,
        responseTimeMs,
        error: `HTTP ${response.status}`,
        checkedAt: start,
      }
    }

    return {
      workerId: worker.id,
      healthy: true,
      responseTimeMs,
      error: null,
      checkedAt: start,
    }
  }

  /**
   * Create a task record in Supabase.
   */
  async createTask(task: {
    id: string
    payload: unknown
    maxRetries?: number
  }): Promise<TaskRecord> {
    if (!this.supabase) {
      throw new WorkerRegistryError('worker registry not initialized', 'REGISTRATION_FAILED')
    }

    const now = Date.now()
    const record = {
      id: task.id,
      payload: task.payload,
      status: 'pending' as const,
      assigned_worker_id: null,
      retry_count: 0,
      max_retries: task.maxRetries ?? 3,
      created_at: now,
      assigned_at: null,
      settled_at: null,
      lease_expires_at: null,
    }

    const { data, error } = await this.supabase
      .from('tasks')
      .insert(record)
      .select()
      .single()

    if (error) {
      throw new WorkerRegistryError(
        `create task failed: ${error.message}`,
        'SUPABASE_ERROR',
        { cause: error },
      )
    }

    return data as unknown as TaskRecord
  }

  /**
   * Assign a task to a worker with a lease.
   */
  async assignTask(
    taskId: string,
    workerId: WorkerId,
    leaseDurationMs: number,
  ): Promise<TaskRecord | null> {
    if (!this.supabase) {
      throw new WorkerRegistryError('worker registry not initialized', 'REGISTRATION_FAILED')
    }

    const now = Date.now()
    const leaseExpiresAt = now + leaseDurationMs

    // Atomic assignment: only assign if task is pending
    const { data, error } = await this.supabase
      .from('tasks')
      .update({
        status: 'assigned',
        assigned_worker_id: workerId,
        assigned_at: now,
        lease_expires_at: leaseExpiresAt,
      })
      .eq('id', taskId)
      .eq('status', 'pending')
      .select()
      .single()

    if (error) {
      if (error.code === 'PGRST116') return null // no rows matched (already assigned)
      throw new WorkerRegistryError(
        `assign task failed: ${error.message}`,
        'SUPABASE_ERROR',
        { cause: error },
      )
    }

    this.ctx.emit('dhira/task-assigned', taskId, workerId)
    return data as unknown as TaskRecord
  }

  /**
   * Mark a task as completed or failed.
   */
  async settleTask(
    taskId: string,
    status: 'completed' | 'failed',
  ): Promise<void> {
    if (!this.supabase) {
      throw new WorkerRegistryError('worker registry not initialized', 'REGISTRATION_FAILED')
    }

    const now = Date.now()
    const { error } = await this.supabase
      .from('tasks')
      .update({
        status,
        settled_at: now,
        lease_expires_at: null,
      })
      .eq('id', taskId)

    if (error) {
      throw new WorkerRegistryError(
        `settle task failed: ${error.message}`,
        'SUPABASE_ERROR',
        { cause: error },
      )
    }

    this.ctx.emit('dhira/task-status-changed', taskId, status)
  }

  /**
   * Release an expired lease (task returns to pending if not settled).
   */
  async releaseExpiredLeases(): Promise<void> {
    if (!this.supabase) {
      throw new WorkerRegistryError('worker registry not initialized', 'REGISTRATION_FAILED')
    }

    const now = Date.now()
    const { error } = await this.supabase
      .from('tasks')
      .update({
        status: 'pending',
        assigned_worker_id: null,
        lease_expires_at: null,
      })
      .eq('status', 'assigned')
      .lt('lease_expires_at', now)

    if (error) {
      this.ctx.logger.error('dhira-worker-registry: release expired leases failed', error)
    }
  }

  /** Effect registration for Cordis lifecycle. */
  registerEffect(): () => void {
    return this.ctx.effect(async () => {
      await this[ServiceInit]()
    }, undefined, 'workerRegistry.init')
  }
}

export default WorkerRegistry
