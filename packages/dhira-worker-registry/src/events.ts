/**
 * Cordis event declarations for the worker registry plugin.
 * @module @dhira/dsh-worker-registry/events
 */

import type { Context } from '@deepseek-ai/cordis'
import type {
  WorkerId,
  WorkerStatus,
  WorkerHeartbeat,
  WorkerRegistration,
  HealthCheckResult,
  TaskRecord,
} from '@dhira/dsh-shared'

declare module '@deepseek-ai/cordis' {
  interface Events {
    /**
     * A worker registered itself with the registry.
     * @param registration - the worker's registration data.
     * @mode emit
     */
    'dhira/worker-registered'(registration: WorkerRegistration): void

    /**
     * A worker sent a heartbeat.
     * @param heartbeat - the worker's heartbeat data.
     * @mode emit
     */
    'dhira/worker-heartbeat'(heartbeat: WorkerHeartbeat): void

    /**
     * A worker's health check completed.
     * @param result - the health check result.
     * @mode emit
     */
    'dhira/worker-health-checked'(result: HealthCheckResult): void

    /**
     * A worker was marked stale (heartbeat expired).
     * @param workerId - the id of the stale worker.
     * @mode emit
     */
    'dhira/worker-stale'(workerId: WorkerId): void

    /**
     * A task was assigned to a worker.
     * @param taskId - the task id.
     * @param workerId - the worker id it was assigned to.
     * @mode emit
     */
    'dhira/task-assigned'(taskId: string, workerId: WorkerId): void

    /**
     * A task status changed.
     * @param taskId - the task id.
     * @param status - the new status.
     * @mode emit
     */
    'dhira/task-status-changed'(taskId: string, status: string): void
  }
}

export type { WorkerId, WorkerStatus, WorkerHeartbeat, WorkerRegistration, HealthCheckResult, TaskRecord }
