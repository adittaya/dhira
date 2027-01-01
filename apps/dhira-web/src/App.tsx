/**
 * Dhira frontend — main application with routing.
 * Follows DeepSeek Harness layout exactly with Dhira branding.
 */

import { useState } from 'react'
import { Routes, Route, Navigate } from 'react-router-dom'
import { Sidebar } from './components/Sidebar'
import { Header } from './components/Header'
import { Dashboard } from './pages/Dashboard'
import { Workers } from './pages/Workers'
import { Storage } from './pages/Storage'
import { Settings } from './pages/Settings'

export default function App() {
  return (
    <div className="app">
      <Sidebar />
      <div className="app-body">
        <Header />
        <div className="main-content">
          <div className="main-scroll">
            <Routes>
              <Route path="/" element={<Dashboard />} />
              <Route path="/workers" element={<Workers />} />
              <Route path="/storage" element={<Storage />} />
              <Route path="/settings" element={<Settings />} />
              <Route path="*" element={<Navigate to="/" replace />} />
            </Routes>
          </div>
        </div>
      </div>
    </div>
  )
}
