/**
 * Shared types for Dhira worker registry, task coordination, and traffic routing.
 * @module @dhira/dsh-shared/types
 */

import type { Branded } from '@deepseek-ai/dsh-brand'

/** Environment type: Render backend or GitHub Codespace worker. */
export type EnvironmentType = 'render' | 'codespace'

/** Worker status values tracked in Supabase worker registry. */
export type WorkerStatus =
  | 'starting'
  | 'healthy'
  | 'unhealthy'
  | 'stopping'
  | 'stopped'
  | 'unknown'

/** Task status values. */
export type TaskStatus =
  | 'pending'
  | 'assigned'
  | 'running'
  | 'completed'
  | 'failed'
  | 'retrying'

/** Branded worker id. */
export type WorkerId = Branded<'WorkerId'>

/** Branded task id. */
export type TaskId = Branded<'TaskId'>

/** Branded GitHub account id. */
export type GithubAccountId = Branded<'GithubAccountId'>

/** Branded commit SHA. */
export type CommitSha = Branded<'CommitSha'>

/** Branded URL. */
export type WorkerUrl = Branded<'WorkerUrl'>

/** One registered worker in the Supabase worker registry. */
export interface WorkerRecord {
  /** Unique worker id. */
  readonly id: WorkerId
  /** GitHub account associated with this worker (admin or codespace account). */
  readonly githubAccountId: GithubAccountId
  /** Codespace identifier, null for Render workers. */
  readonly codespaceId: string | null
  /** Environment type: render or codespace. */
  readonly environmentType: EnvironmentType
  /** Current application URL reported by the worker. */
  readonly currentUrl: WorkerUrl | null
  /** Current worker status. */
  readonly status: WorkerStatus
  /** Last heartbeat timestamp (epoch ms). */
  readonly lastHeartbeat: number | null
  /** Last health-check result timestamp (epoch ms). */
  readonly lastHealthCheck: number | null
  /** Last health-check status (pass/fail). */
  readonly lastHealthCheckStatus: 'pass' | 'fail' | null
  /** Running commit SHA reported by the worker. */
  readonly runningCommitSha: CommitSha | null
  /** Worker creation timestamp (epoch ms). */
  readonly createdAt: number
  /** Last status update timestamp (epoch ms). */
  readonly updatedAt: number
}

/** One task in the Supabase task queue. */
export interface TaskRecord {
  /** Unique task id. */
  readonly id: TaskId
  /** Task payload (application-specific JSON). */
  readonly payload: unknown
  /** Current task status. */
  readonly status: TaskStatus
  /** Worker id currently assigned to this task, if any. */
  readonly assignedWorkerId: WorkerId | null
  /** Number of retry attempts. */
  readonly retryCount: number
  /** Maximum retry attempts allowed. */
  readonly maxRetries: number
  /** Task creation timestamp (epoch ms). */
  readonly createdAt: number
  /** Task assignment timestamp (epoch ms), null if unassigned. */
  readonly assignedAt: number | null
  /** Task settlement timestamp (epoch ms), null if not settled. */
  readonly settledAt: number | null
  /** Lease expiry timestamp (epoch ms), null if no active lease. */
  readonly leaseExpiresAt: number | null
}

/** Worker lease for task processing. */
export interface WorkerLease {
  /** Worker id holding the lease. */
  readonly workerId: WorkerId
  /** Task id being leased. */
  readonly taskId: TaskId
  /** Lease expiry timestamp (epoch ms). */
  readonly expiresAt: number
}

/** Result of a health check against a worker URL. */
export interface HealthCheckResult {
  /** Worker id that was checked. */
  readonly workerId: WorkerId
  /** Whether the health check passed. */
  readonly healthy: boolean
  /** Response time in milliseconds. */
  readonly responseTimeMs: number
  /** Error message if unhealthy. */
  readonly error: string | null
  /** Timestamp of the check (epoch ms). */
  readonly checkedAt: number
}

/** Registration request from a Codespace or Render worker. */
export interface WorkerRegistration {
  /** Worker id (self-assigned or Render-assigned). */
  readonly workerId: WorkerId
  /** GitHub account id. */
  readonly githubAccountId: GithubAccountId
  /** Codespace id, null for Render. */
  readonly codespaceId: string | null
  /** Environment type. */
  readonly environmentType: EnvironmentType
  /** Current application URL. */
  readonly currentUrl: WorkerUrl
  /** Running commit SHA. */
  readonly runningCommitSha: CommitSha
}

/** Heartbeat payload from a worker. */
export interface WorkerHeartbeat {
  /** Worker id. */
  readonly workerId: WorkerId
  /** Current status. */
  readonly status: WorkerStatus
  /** Running commit SHA. */
  readonly runningCommitSha: CommitSha
  /** Current URL. */
  readonly currentUrl: WorkerUrl
}

/** Configuration for the worker registry. */
export interface WorkerRegistryConfig {
  /** Supabase URL. */
  readonly supabaseUrl: string
  /** Supabase service role key (server-side only). */
  readonly supabaseServiceRoleKey: string
  /** Heartbeat expiry threshold in ms (workers silent longer than this are stale). */
  readonly heartbeatExpiryMs: number
  /** Health check interval in ms. */
  readonly healthCheckIntervalMs: number
  /** Worker lease duration in ms. */
  readonly leaseDurationMs: number
}

/** Configuration for traffic routing. */
export interface TrafficRouterConfig {
  /** Render worker id (the fallback backend). */
  readonly renderWorkerId: WorkerId
  /** Selection strategy: 'round-robin' | 'least-loaded' | 'render-first'. */
  readonly selectionStrategy: 'round-robin' | 'least-loaded' | 'render-first'
  /** Whether to prefer Codespaces over Render when healthy. */
  readonly preferCodespaces: boolean
}

/** Result of worker selection for routing. */
export interface WorkerSelection {
  /** Selected worker id. */
  readonly workerId: WorkerId
  /** Selected worker URL. */
  readonly workerUrl: WorkerUrl
  /** Environment type of selected worker. */
  readonly environmentType: EnvironmentType
  /** Reason for selection. */
  readonly reason: string
}

/** Create a branded worker id. */
export function workerId(value: string): WorkerId {
  return value as WorkerId
}

/** Create a branded task id. */
export function taskId(value: string): TaskId {
  return value as TaskId
}

/** Create a branded GitHub account id. */
export function githubAccountId(value: string): GithubAccountId {
  return value as GithubAccountId
}

/** Create a branded commit SHA. */
export function commitSha(value: string): CommitSha {
  return value as CommitSha
}

/** Create a branded worker URL. */
export function workerUrl(value: string): WorkerUrl {
  return value as WorkerUrl
}
