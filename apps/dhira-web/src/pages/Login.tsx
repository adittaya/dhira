/**
 * Dhira login page with Google Sign-In.
 * Google OAuth credentials (client secret) stay in Cloudflare only.
 * Frontend uses Google Identity Services SDK with public client ID.
 */

import { useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { GoogleLoginButton } from '../components/GoogleLoginButton'
import { initGoogleSignIn, setSessionToken } from '../lib/auth'

export function Login() {
  const navigate = useNavigate()
  const [error, setError] = useState<string | null>(null)
  const [loading, setLoading] = useState(false)

  const handleGoogleCredential = async (credential: string) => {
    setLoading(true)
    setError(null)
    try {
      // Send the Google credential to Cloudflare auth proxy for token exchange
      const authBase = import.meta.env.VITE_AUTH_BASE_URL || ''
      const res = await fetch(`${authBase}/auth/google/verify`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ credential }),
      })

      if (!res.ok) {
        const body = await res.text().catch(() => '')
        throw new Error(`Authentication failed: ${body || res.statusText}`)
      }

      const data = await res.json()
      if (data.token) {
        setSessionToken(data.token)
        const next = new URLSearchParams(window.location.search).get('next') || '/'
        navigate(next, { replace: true })
      } else {
        throw new Error('No token returned from auth server')
      }
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Authentication failed')
    } finally {
      setLoading(false)
    }
  }

  return (
    <div className="login-page">
      <div className="login-card">
        <div className="login-header">
          <div className="login-logo">D</div>
          <div className="login-title">Welcome to Dhira</div>
          <div className="login-subtitle">
            Sign in to manage your DeepSeek Harness-compatible backend
          </div>
        </div>

        <div className="login-divider">
          <span>Or continue with</span>
        </div>

        <GoogleLoginButton onSuccess={handleGoogleCredential} />

        {error && (
          <div className="alert alert-error">
            {error}
          </div>
        )}

        <div className="login-divider" style={{ marginTop: '2rem' }}>
          <span>Or use demo mode</span>
        </div>

        <button
          className="btn btn-ghost w-full"
          onClick={() => {
            setSessionToken('demo-token')
            navigate('/')
          }}
          disabled={loading}
        >
          Continue without sign-in (demo)
        </button>

        <p style={{ marginTop: '1.5rem', fontSize: '0.75rem', color: 'var(--dhira-text-muted)', textAlign: 'center' }}>
          Dhira — DeepSeek Harness-compatible backend
        </p>
      </div>
    </div>
  )
}
