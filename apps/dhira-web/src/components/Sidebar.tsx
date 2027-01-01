/**
 * Sidebar navigation — follows DeepSeek Harness sidebar design exactly.
 */

import { useState } from 'react'
import { Link, useLocation } from 'react-router-dom'
import { LayoutDashboard, Users, Database, Settings, ChevronLeft, ChevronRight } from 'lucide-react'
import { NavIcon } from './DhiraLogo'

const navItems = [
  { path: '/', label: 'Dashboard', icon: LayoutDashboard },
  { path: '/workers', label: 'Workers', icon: Users },
  { path: '/storage', label: 'Storage', icon: Database },
  { path: '/settings', label: 'Settings', icon: Settings },
]

export function Sidebar() {
  const [collapsed, setCollapsed] = useState(false)
  const location = useLocation()

  return (
    <aside
      className={`sidebar ${collapsed ? 'collapsed' : ''}`}
      aria-label="Main navigation"
    >
      <div className="sidebar-header">
        {!collapsed && (
          <div className="brand">
            <div className="brand-mark">
              <NavIcon />
            </div>
            <span className="brand-name">Dhira</span>
          </div>
        )}
        <button
          className="sidebar-toggle"
          onClick={() => setCollapsed(!collapsed)}
          aria-label={collapsed ? 'Expand sidebar' : 'Collapse sidebar'}
        >
          {collapsed ? (
            <ChevronRight size={16} />
          ) : (
            <ChevronLeft size={16} />
          )}
        </button>
      </div>

      <nav className="sidebar-nav">
        <div className="nav-group">
          <div className="nav-group-label">Main</div>
          {navItems.map((item) => {
            const Icon = item.icon
            const isActive = location.pathname === item.path
            return (
              <Link
                key={item.path}
                to={item.path}
                className={`nav-item ${isActive ? 'active' : ''}`}
              >
                <span className="nav-item-icon"><Icon size={18} /></span>
                <span className="nav-item-label">{item.label}</span>
              </Link>
            )
          })}
        </div>

        <div className="nav-group" style={{ marginTop: '2rem' }}>
          <div className="nav-group-label">System</div>
          <button className="nav-item" onClick={() => window.location.reload()}>
            <span className="nav-item-icon">
              <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2">
                <path d="M21 12a9 9 0 1 1-6.24-3.69l5.66-5.66a1 1 0 0 1 1.42 1.42l-5.66 5.66a1 1 0 0 1-1.42-1.42z" />
              </svg>
            </span>
            <span className="nav-item-label">Refresh</span>
          </button>
        </div>
      </nav>
    </aside>
  )
}
