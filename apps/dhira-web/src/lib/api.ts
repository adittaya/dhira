/**
 * Dhira API client — connects the frontend to the Dhira backend HTTP API.
 * Endpoints match the backend routes defined in apps/dhira-backend/src/index.ts.
 */

const API_BASE = (typeof window !== 'undefined' && (window as any).__DHIRA_API_BASE__) || '/api'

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

async function request<T>(
  input: string,
  init: RequestInit = {},
): Promise<T> {
  const headers: Record<string, string> = {
    'Content-Type': 'application/json',
    ...(init.headers as Record<string, string> || {}),
  }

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

  listWorkers: (): Promise<{ workers: Worker[] }> => request('/worker/list'),

  selectWorker: (): Promise<{ worker_id: string; url: string; environment_type: string; strategy: string }> =>
    request('/worker/select'),

  presignedUpload: (body: { object_key: string; content_type?: string }) =>
    request<{ url: string; method: string; object_key: string; expires_in: number }>(
      '/storage/presigned-upload',
      { method: 'POST', body: JSON.stringify(body) },
    ),

  presignedDownload: (body: { object_key: string }) =>
    request<{ url: string; method: string; object_key: string }>(
      '/storage/presigned-download',
      { method: 'POST', body: JSON.stringify(body) },
    ),
}
