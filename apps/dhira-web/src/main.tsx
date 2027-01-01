/**
 * Dhira frontend entry point.
 * Rebranded from DeepSeek Harness web app to Dhira.
 */

import React from 'react'
import ReactDOM from 'react-dom/client'
import { BrowserRouter } from 'react-router-dom'
import App from './App'
import { applyBranding } from './config/branding'

// Apply Dhira branding CSS custom properties
applyBranding()

ReactDOM.createRoot(document.getElementById('root') as HTMLElement).render(
  <React.StrictMode>
    <BrowserRouter>
      <App />
    </BrowserRouter>
  </React.StrictMode>,
)
