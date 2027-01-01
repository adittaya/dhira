/**
 * Dhira dashboard page.
 * Shows health status, worker overview, and quick actions.
 */

import { useState, useEffect } from 'react'
import { api } from '../lib/api'
import type { HealthStatus } from '../lib/api'

export function Dashboard() {
  const [health, setHealth] = useState<HealthStatus | null>(null)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    api.health()
      .then(setHealth)
      .catch((err) => setError(err instanceof Error ? err.message : 'Failed to load health'))
      .finally(() => setLoading(false))
  }, [])

  const refresh = () => {
    setLoading(true)
    api.health()
      .then(setHealth)
      .catch((err) => setError(err instanceof Error ? err.message : 'Failed to refresh'))
      .finally(() => setLoading(false))
  }

  if (loading) {
    return (
      <div className="page">
        <div className="page-header">
          <h1 className="page-title">Dashboard</h1>
          <p className="page-subtitle">Overview of your Dhira backend workers and services</p>
        </div>
        <div className="empty-state">
          <div className="empty-icon">⏳</div>
          <div className="empty-title">Loading dashboard...</div>
        </div>
      </div>
    )
  }

  if (error) {
    return (
      <div className="page">
        <div className="page-header">
          <h1 className="page-title">Dashboard</h1>
        </div>
        <div className="alert alert-error">{error}</div>
        <button className="btn btn-primary" onClick={refresh}>Retry</button>
      </div>
    )
  }

  return (
    <div className="page">
      <div className="page-header">
        <h1 className="page-title">Dashboard</h1>
        <p className="page-subtitle">Overview of your Dhira backend workers and services</p>
      </div>

      <div className="grid grid-cols-4">
        <div className="stat-card">
          <div className="stat-label">Worker ID</div>
          <div className="stat-value">{health?.worker_id || '—'}</div>
          <div className="stat-trend positive">● Active</div>
        </div>
        <div className="stat-card">
          <div className="stat-label">Environment</div>
          <div className="stat-value">{health?.environment_type || '—'}</div>
          <div className="stat-trend positive">● Online</div>
        </div>
        <div className="stat-card">
          <div className="stat-label">Status</div>
          <div className="stat-value">{health?.status || '—'}</div>
          <div className="stat-trend positive">● Healthy</div>
        </div>
        <div className="stat-card">
          <div className="stat-label">Commit SHA</div>
          <div className="stat-value" style={{ fontSize: '1.25rem', fontFamily: 'monospace' }}>
            {health?.commit_sha?.slice(0, 7) || '—'}
          </div>
        </div>
      </div>

      <div className="grid grid-cols-2" style={{ marginTop: '2rem' }}>
        <div className="card">
          <div className="card-header">
            <div className="card-title">Worker URL</div>
          </div>
          <div style={{ fontFamily: 'monospace', fontSize: '0.875rem', color: 'var(--dhira-text-secondary)', wordBreak: 'break-all' }}>
            {health?.url || '—'}
          </div>
        </div>
        <div className="card">
          <div className="card-header">
            <div className="card-title">Last Checked</div>
            <div style={{ fontFamily: 'monospace', fontSize: '0.875rem', color: 'var(--dhira-text-secondary)' }}>
              {health?.timestamp || '—'}
            </div>
          </div>
        </div>
      </div>

      <div style={{ marginTop: '2rem', display: 'flex', gap: '1rem' }}>
        <button className="btn btn-primary" onClick={refresh}>
          🔄 Refresh
        </button>
        <a href="/workers" className="btn btn-outline">
          View Workers
        </a>
        <a href="/storage" className="btn btn-outline">
          Storage
        </a>
      </div>
    </div>
  )
}
