/**
 * Dhira settings page.
 * Configuration and environment information.
 * Follows DeepSeek Harness settings design exactly.
 */

export function Settings() {
  return (
    <div className="page">
      <div className="page-header">
        <h1 className="page-title">Settings</h1>
        <p className="page-subtitle">
          Configure your Dhira backend and frontend settings
        </p>
      </div>

      <div className="grid grid-cols-2">
        <div className="card">
          <div className="card-header">
            <div className="card-title">Backend API</div>
          </div>
          <div style={{ marginTop: '1rem' }}>
            <div style={{ fontSize: '0.875rem', color: '#94a3b8', marginBottom: '0.5rem' }}>API Base URL</div>
            <div style={{ fontFamily: 'monospace', fontSize: '0.75rem', color: '#cbd5e1', wordBreak: 'break-all' }}>
              {(typeof window !== 'undefined' && (window as any).__DHIRA_API_BASE__) || '/api'}
            </div>
          </div>
        </div>

        <div className="card">
          <div className="card-header">
            <div className="card-title">About</div>
          </div>
          <div style={{ marginTop: '1rem' }}>
            <p style={{ fontSize: '0.875rem', color: '#cbd5e1', lineHeight: 1.6 }}>
              Dhira is a DeepSeek Harness-compatible backend for Render + GitHub Codespaces hybrid deployments.
            </p>
            <p style={{ fontSize: '0.75rem', color: '#94a3b8', marginTop: '1rem' }}>
              Built with TypeScript and Node.js. Backend API powered by Cordis plugin system.
              Frontend follows DeepSeek Harness design with Dhira branding.
            </p>
          </div>
        </div>
      </div>

      <div className="card" style={{ marginTop: '2rem' }}>
        <div className="card-header">
          <div className="card-title">Security</div>
        </div>
        <div style={{ marginTop: '1rem' }}>
          <p style={{ fontSize: '0.875rem', color: '#cbd5e1', marginBottom: '1rem' }}>
            Google OAuth credentials are configured in Cloudflare only. They are never stored in Render or Codespaces.
          </p>
          <ul style={{ listStyle: 'disc', paddingLeft: '1.25rem', color: '#94a3b8', fontSize: '0.875rem' }}>
            <li>GOOGLE_CLIENT_ID — used in frontend for Google Sign-In SDK</li>
            <li>GOOGLE_CLIENT_SECRET — Cloudflare only, never in frontend</li>
            <li>Real env files are gitignored and never committed</li>
          </ul>
        </div>
      </div>
    </div>
  )
}
