/**
 * Dhira frontend — main application with routing.
 * Rebranded from DeepSeek Harness web app.
 */

import { useState, useEffect } from 'react'
import { Routes, Route, Navigate, useNavigate, useLocation } from 'react-router-dom'
import { Navbar } from './components/Navbar'
import { Login } from './pages/Login'
import { Dashboard } from './pages/Dashboard'
import { Workers } from './pages/Workers'
import { Storage } from './pages/Storage'
import { Settings } from './pages/Settings'
import { isAuthenticated, clearSessionToken } from './lib/auth'

function ProtectedRoute({ children }: { children: React.ReactNode }) {
  const navigate = useNavigate()
  const location = useLocation()
  const [checking, setChecking] = useState(true)

  useEffect(() => {
    if (isAuthenticated()) {
      setChecking(false)
    } else {
      setChecking(false)
      navigate(`/login?next=${encodeURIComponent(location.pathname)}`, { replace: true })
    }
  }, [navigate, location.pathname])

  if (checking) return null
  return <>{children}</>
}

export default function App() {
  return (
    <div className="app">
      <Navbar />
      <div className="app-content">
        <Routes>
          <Route path="/login" element={<Login />} />
          <Route path="/" element={<ProtectedRoute><Dashboard /></ProtectedRoute>} />
          <Route path="/workers" element={<ProtectedRoute><Workers /></ProtectedRoute>} />
          <Route path="/storage" element={<ProtectedRoute><Storage /></ProtectedRoute>} />
          <Route path="/settings" element={<ProtectedRoute><Settings /></ProtectedRoute>} />
          <Route path="*" element={<Navigate to="/" replace />} />
        </Routes>
      </div>
    </div>
  )
}
