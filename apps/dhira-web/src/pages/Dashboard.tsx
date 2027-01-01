/**
 * Dhira dashboard page.
 * Follows DeepSeek Harness dashboard design exactly with Dhira branding.
 * Main feature: chat interface connecting to backend.
 */

import { useState, useEffect } from 'react'
import { api } from '../lib/api'
import type { HealthStatus, Worker } from '../lib/api'
import { StatCard } from '../components/StatCard'
import { Send, RefreshCw } from 'lucide-react'

export function Dashboard() {
  const [health, setHealth] = useState<HealthStatus | null>(null)
  const [workers, setWorkers] = useState<Worker[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [message, setMessage] = useState('')
  const [messages, setMessages] = useState<{ role: 'user' | 'assistant'; content: string }[]>([])

  useEffect(() => {
    loadData()
  }, [])

  const loadData = async () => {
    try {
      const [healthRes, workersRes] = await Promise.all([
        api.health(),
        api.listWorkers().catch(() => ({ workers: [] as Worker[] })),
      ])
      setHealth(healthRes)
      setWorkers(workersRes.workers)
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Failed to load dashboard')
    } finally {
      setLoading(false)
    }
  }

  const refresh = () => {
    setLoading(true)
    loadData().finally(() => setLoading(false))
  }

  const sendMessage = async (e: React.FormEvent) => {
    e.preventDefault()
    if (!message.trim()) return

    const userMsg = { role: 'user' as const, content: message }
    setMessages((prev) => [...prev, userMsg])
    setMessage('')

    try {
      const res = await fetch(`${(typeof window !== 'undefined' && (window as any).__DHIRA_API_BASE__) || ''}/chat`, {
        method: 'POST',
        headers: { 'Content-Type': 'Authorization' },
        body: JSON.stringify({ message }),
      })
      if (!res.ok) {
        const body = await res.text().catch(() => '')
        throw new Error(`Chat error ${res.status}: ${body || res.statusText}`)
      }
      const data = await res.json()
      setMessages((prev) => [...prev, { role: 'assistant', content: data.response || 'No response' }])
    } catch (err) {
      setMessages((prev) => [
        ...prev,
        { role: 'assistant', content: `Error: ${err instanceof Error ? err.message : 'Unknown error'}` },
      ])
    }
  }

  if (loading) {
    return (
      <div className="page">
        <div className="page-header">
          <h1 className="page-title">Dashboard</h1>
        </div>
        <div className="empty-state">
          <div className="empty-icon">⏳</div>
          <div className="empty-title">Loading dashboard…</div>
        </div>
      </div>
    )
  }

  return (
    <div className="page">
      <div className="page-header">
        <h1 className="page-title">Dashboard</h1>
        <p className="page-subtitle">
          Overview of your Dhira backend workers and services
        </p>
      </div>

      <div className="grid grid-cols-4">
        <StatCard label="Worker ID" value={health?.worker_id || '—'} trend="positive" trendLabel="Active" />
        <StatCard label="Environment" value={health?.environment_type || '—'} trend="positive" trendLabel="Online" />
        <StatCard label="Status" value={health?.status || '—'} trend="positive" trendLabel="Healthy" />
        <StatCard label="Commit SHA" value={health?.commit_sha?.slice(0, 7) || '—'} />
      </div>

      <div style={{ marginTop: '2rem', display: 'flex', gap: '1rem' }}>
        <button className="btn btn-primary" onClick={refresh}>
          <RefreshCw size={16} /> Refresh
        </button>
      </div>

      <div className="grid grid-cols-2" style={{ marginTop: '2rem' }}>
        <div className="card">
          <div className="card-header">
            <div className="card-title">Backend Health</div>
          </div>
          <div style={{ fontFamily: 'monospace', fontSize: '0.875rem', color: '#94a3b8' }}>
            <div><strong>URL:</strong> {health?.url || '—'}</div>
            <div><strong>Last Checked:</strong> {health?.timestamp || '—'}</div>
          </div>
        </div>

        <div className="card">
          <div className="card-header">
            <div className="card-title">Chat with Backend</div>
          </div>
          <div className="chat-container">
            <div className="chat-messages">
              {messages.length === 0 ? (
                <div style={{ color: '#94a3b8', fontSize: '0.875rem', textAlign: 'center', marginTop: '2rem' }}>
                  Send a message to interact with the Dhira backend
                </div>
              ) : (
                messages.map((msg, i) => (
                  <div key={i} className={`message ${msg.role}`}>
                    <div className="message-avatar" style={{ background: msg.role === 'user' ? '#06b6d4' : '#111827', color: msg.role === 'user' ? '#0f172a' : '#06b6d4', border: msg.role === 'user' ? 'none' : '1px solid #334155' }}>
                      {msg.role === 'user' ? 'U' : 'D'}
                    </div>
                    <div className="message-content">
                      <div className="message-text">{msg.content}</div>
                    </div>
                  </div>
                ))
              )}
            </div>
            <form className="chat-input" onSubmit={sendMessage}>
              <input
                className="chat-input-field"
                value={message}
                onChange={(e) => setMessage(e.target.value)}
                placeholder="Type a message…"
              />
              <button type="submit" className="chat-input-send">
                <Send size={18} />
              </button>
            </form>
          </div>
        </div>
      </div>

      <div style={{ marginTop: '2rem' }}>
        <h2 style={{ fontSize: '1rem', fontWeight: 600, color: '#cbd5e1', marginBottom: '1rem' }}>Workers</h2>
        <table className="table">
          <thead>
            <tr>
              <th>Worker ID</th>
              <th>Account</th>
              <th>Environment</th>
              <th>Status</th>
              <th>URL</th>
            </tr>
          </thead>
          <tbody>
            {workers.length === 0 ? (
              <tr>
                <td colSpan={5} style={{ textAlign: 'center', padding: '3rem', color: '#94a3b8' }}>
                  No workers registered yet.
                </td>
              </tr>
            ) : (
              workers.map((w) => (
                <tr key={w.worker_id}>
                  <td>
                    <span style={{ fontFamily: 'monospace', fontSize: '0.875rem', color: '#cbd5e1' }}>{w.worker_id}</span>
                  </td>
                  <td style={{ color: '#94a3b8', fontSize: '0.875rem' }}>{w.github_account}</td>
                  <td style={{ color: '#cbd5e1', fontSize: '0.875rem' }}>{w.environment_type}</td>
                  <td>
                    <span className={`status-badge ${w.status === 'healthy' ? 'status-healthy' : w.status === 'degraded' ? 'status-degraded' : 'status-offline'}`}>
                      <span className="status-dot" /> {w.status}
                    </span>
                  </td>
                  <td>
                    <span style={{ fontFamily: 'monospace', fontSize: '0.75rem', color: '#94a3b8', wordBreak: 'break-all' }}>
                      {w.current_url || '—'}
                    </span>
                  </td>
                </tr>
              ))
            )}
          </tbody>
        </table>
      </div>

      {error && <div className="alert alert-error">{error}</div>}
    </div>
  )
}
