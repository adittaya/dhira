/**
 * Dhira API client — connects the frontend to the Dhira backend HTTP API.
 * Endpoints match the backend routes defined in apps/dhira-backend/src/index.ts.
 */

const API_BASE = import.meta.env.VITE_API_BASE_URL || '/api'

export type Worker = {
  worker_id: string
  github_account: string
  codespace_id: string | null
  current_url: string | null
  status: string
  last_heartbeat: string | null
  last_health_check: string | null
  running_commit_sha: string | null
  environment_type: string
  created_at: string
}

export type HealthStatus = {
  worker_id: string
  environment_type: string
  status: string
  commit_sha: string
  url: string
  timestamp: string
}

export type WorkerRegistration = {
  worker_id: string
  github_account_id: string
  codespace_id: string | null
  environment_type: string
  current_url: string
  running_commit_sha: string
}

export type TrafficSelection = {
  worker_id: string
  url: string
  environment_type: string
  strategy: string
}

export type PresignedUrlResult = {
  url: string
  method: string
  object_key: string
  expires_in: number
}

async function request<T>(
  input: string,
  init: RequestInit = {},
): Promise<T> {
  const token = typeof localStorage !== 'undefined' ? localStorage.getItem('dhira_token') : null
  const headers: Record<string, string> = {
    'Content-Type': 'application/json',
    ...(init.headers as Record<string, string> || {}),
  }
  if (token) headers.Authorization = `Bearer ${token}`

  const res = await fetch(`${API_BASE}${input}`, {
    ...init,
    headers,
  })

  if (!res.ok) {
    const body = await res.text().catch(() => '')
    throw new Error(`API error ${res.status}: ${body || res.statusText}`)
  }

  return res.json()
}

export const api = {
  health: (): Promise<HealthStatus> => request<HealthStatus>('/health'),

  registerWorker: (body: WorkerRegistration): Promise<{ ok: boolean; worker: Worker }> =>
    request('/worker/register', { method: 'POST', body: JSON.stringify(body) }),

  heartbeat: (body: { worker_id: string; timestamp: string }): Promise<{ ok: boolean }> =>
    request('/worker/heartbeat', { method: 'POST', body: JSON.stringify(body) }),

  listWorkers: (): Promise<{ workers: Worker[] }> => request('/worker/list'),

  selectWorker: (): Promise<TrafficSelection> => request('/worker/select'),

  startCodespaces: (): Promise<{ results: unknown[] }> =>
    request('/codespaces/start', { method: 'POST' }),

  presignedUpload: (body: { object_key: string; content_type?: string }): Promise<PresignedUrlResult> =>
    request('/storage/presigned-upload', { method: 'POST', body: JSON.stringify(body) }),

  presignedDownload: (body: { object_key: string }): Promise<PresignedUrlResult> =>
    request('/storage/presigned-download', { method: 'POST', body: JSON.stringify(body) }),
}

/**
 * Get the backend base URL for direct calls (e.g., presigned URL redirects).
 */
export function getBackendUrl(): string {
  return API_BASE
}
