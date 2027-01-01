/**
 * Worker table — follows DeepSeek Harness table design exactly.
 */

import { type Worker } from '../lib/api'

interface WorkersTableProps {
  workers: Worker[]
}

export function WorkersTable({ workers }: WorkersTableProps) {
  if (workers.length === 0) {
    return (
      <div className="empty-state">
        <div className="empty-icon">👷</div>
        <div className="empty-title">No workers registered</div>
        <div className="empty-subtitle">Codespaces will appear here once they register with the backend.</div>
      </div>
    )
  }

  return (
    <table className="table">
      <thead>
        <tr>
          <th>Worker ID</th>
          <th>Account</th>
          <th>Environment</th>
          <th>Status</th>
          <th>Last Heartbeat</th>
          <th>URL</th>
        </tr>
      </thead>
      <tbody>
        {workers.map((w) => {
          const statusClass = w.status === 'healthy' ? 'status-healthy' : w.status === 'degraded' ? 'status-degraded' : 'status-offline'
          return (
            <tr key={w.worker_id}>
              <td>
                <span style={{ fontFamily: 'monospace', fontSize: '0.875rem', color: '#cbd5e1' }}>{w.worker_id}</span>
              </td>
              <td style={{ color: '#94a3b8', fontSize: '0.875rem' }}>{w.github_account}</td>
              <td style={{ color: '#cbd5e1', fontSize: '0.875rem' }}>{w.environment_type}</td>
              <td>
                <span className={`status-badge ${statusClass}`}>
                  <span className="status-dot" /> {w.status}
                </span>
              </td>
              <td style={{ color: '#94a3b8', fontSize: '0.875rem' }}>{w.last_heartbeat || '—'}</td>
              <td>
                <span style={{ fontFamily: 'monospace', fontSize: '0.75rem', color: '#94a3b8', wordBreak: 'break-all' }}>
                  {w.current_url || '—'}
                </span>
              </td>
            </tr>
          )
        })}
      </tbody>
    </table>
  )
}
