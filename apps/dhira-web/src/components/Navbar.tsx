/**
 * Dhira navbar component.
 */

import { useNavigate } from 'react-router-dom'
import { clearSessionToken } from '../lib/auth'

export function Navbar() {
  const navigate = useNavigate()

  const handleLogout = () => {
    clearSessionToken()
    navigate('/login')
  }

  return (
    <nav className="navbar">
      <div className="navbar-brand">
        <div className="mark">D</div>
        <span>Dhira Console</span>
      </div>
      <div className="navbar-nav">
        <a className="navbar-link" href="/" onClick={(e) => { e.preventDefault(); navigate('/') }}>
          Dashboard
        </a>
        <a className="navbar-link" href="/workers" onClick={(e) => { e.preventDefault(); navigate('/workers') }}>
          Workers
        </a>
        <a className="navbar-link" href="/storage" onClick={(e) => { e.preventDefault(); navigate('/storage') }}>
          Storage
        </a>
        <a className="navbar-link" href="/settings" onClick={(e) => { e.preventDefault(); navigate('/settings') }}>
          Settings
        </a>
        <button
          className="btn btn-outline btn-sm"
          onClick={handleLogout}
        >
          Sign out
        </button>
      </div>
    </nav>
  )
}
