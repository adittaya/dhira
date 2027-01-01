/**
 * Dhira workers page.
 * Lists registered workers, heartbeats, and allows new registrations.
 */

import { useState, useEffect } from 'react'
import { api } from '../lib/api'
import type { Worker } from '../lib/api'

export function Workers() {
  const [workers, setWorkers] = useState<Worker[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    loadWorkers()
  }, [])

  const loadWorkers = () => {
    api.listWorkers()
      .then((data) => setWorkers(data.workers))
      .catch((err) => setError(err instanceof Error ? err.message : 'Failed to load workers'))
      .finally(() => setLoading(false))
  }

  if (loading) {
    return (
      <div className="page">
        <div className="page-header">
          <h1 className="page-title">Workers</h1>
          <p className="page-subtitle">Registered Dhira workers and their health status</p>
        </div>
        <div className="empty-state">
          <div className="empty-icon">⏳</div>
          <div className="empty-title">Loading workers...</div>
        </div>
      </div>
    )
  }

  if (error) {
    return (
      <div className="page">
        <div className="page-header">
          <h1 className="page-title">Workers</h1>
        </div>
        <div className="alert alert-error">{error}</div>
        <button className="btn btn-primary" onClick={loadWorkers}>Retry</button>
      </div>
    )
  }

  return (
    <div className="page">
      <div className="page-header">
        <h1 className="page-title">Workers</h1>
        <p className="page-subtitle">Registered Dhira workers and their health status</p>
      </div>

      <div style={{ marginBottom: '1.5rem', display: 'flex', gap: '1rem' }}>
        <button className="btn btn-primary" onClick={loadWorkers}>
          🔄 Refresh
        </button>
      </div>

      <div className="card">
        <table className="table">
          <thead>
            <tr>
              <th>Worker ID</th>
              <th>GitHub Account</th>
              <th>Environment</th>
              <th>Status</th>
              <th>Last Heartbeat</th>
              <th>URL</th>
            </tr>
          </thead>
          <tbody>
            {workers.length === 0 ? (
              <tr>
                <td colSpan={6} style={{ textAlign: 'center', padding: '3rem', color: 'var(--dhira-text-muted)' }}>
                  No workers registered yet.
                </td>
              </tr>
            ) : (
              workers.map((w) => (
                <tr key={w.worker_id}>
                  <td>
                    <span style={{ fontFamily: 'monospace', fontSize: '0.875rem' }}>{w.worker_id}</span>
                  </td>
                  <td>{w.github_account}</td>
                  <td>
                    <span style={{ textTransform: 'capitalize' }}>{w.environment_type}</span>
                  </td>
                  <td>
                    <span className="status-badge">
                      <span className={`status-dot ${w.status === 'healthy' ? 'status-healthy' : w.status === 'degraded' ? 'status-degraded' : 'status-offline'}`}></span>
                      {w.status}
                    </span>
                  </td>
                  <td>{w.last_heartbeat || '—'}</td>
                  <td>
                    <span style={{ fontFamily: 'monospace', fontSize: '0.75rem', color: 'var(--dhira-text-muted)', wordBreak: 'break-all' }}>
                      {w.current_url || '—'}
                    </span>
                  </td>
                </tr>
              ))
            )}
          </tbody>
        </table>
      </div>
    </div>
  )
}
