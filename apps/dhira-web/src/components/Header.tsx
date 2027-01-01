/**
 * Top header — follows DeepSeek Harness header design exactly.
 */

import { Link, useLocation } from 'react-router-dom'
import { Menu, Search, Settings as SettingsIcon, User, Zap } from 'lucide-react'
import { DhiraLogo } from './DhiraLogo'

export function Header() {
  const location = useLocation()

  return (
    <header className="header">
      <div className="header-left">
        <button className="sidebar-toggle" aria-label="Toggle sidebar">
          <Menu size={20} />
        </button>
        <Link to="/" className="brand-link">
          <div className="brand">
            <div className="brand-mark">
              <DhiraLogo size={20} />
            </div>
            <span className="brand-name">Dhira Console</span>
          </div>
        </Link>
      </div>

      <div className="header-center">
        <div className="header-search">
          <Search size={16} style={{ marginRight: '0.5rem', opacity: 0.5 }} />
          <input
            type="text"
            placeholder="Search sessions, workers, commands…"
            className="header-search"
          />
        </div>
      </div>

      <div className="header-right">
        <button className="header-btn" aria-label="New session" title="New session">
          <Zap size={18} />
        </button>
        <button className="header-btn primary" aria-label="Settings" title="Settings">
          <SettingsIcon size={18} />
        </button>
      </div>
    </header>
  )
}
