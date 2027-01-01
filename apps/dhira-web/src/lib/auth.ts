/**
 * Dhira authentication helpers.
 *
 * Google OAuth credentials (GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET) live ONLY
 * in Cloudflare — never in Render or Codespaces. The frontend uses the Google
 * Sign-In JavaScript SDK client-side, which requires only the public
 * GOOGLE_CLIENT_ID. Token exchange and session handling are proxied through
 * Cloudflare so the secret never reaches this frontend.
 */

export const GOOGLE_CLIENT_ID = import.meta.env.VITE_GOOGLE_CLIENT_ID || ''

export const AUTH = {
  /** Google OAuth login URL — handled by Cloudflare worker/proxy. */
  googleLoginUrl: `${import.meta.env.VITE_AUTH_BASE_URL || ''}/auth/google/login`,
  /** Google OAuth callback URL — handled by Cloudflare worker/proxy. */
  googleCallbackUrl: `${import.meta.env.VITE_AUTH_BASE_URL || ''}/auth/google/callback`,
}

/**
 * Store session token in localStorage (client-side only).
 */
export function setSessionToken(token: string): void {
  if (typeof localStorage !== 'undefined') {
    localStorage.setItem('dhira_token', token)
  }
}

/**
 * Retrieve session token.
 */
export function getSessionToken(): string | null {
  if (typeof localStorage !== 'undefined') {
    return localStorage.getItem('dhira_token')
  }
  return null
}

/**
 * Clear session token (logout).
 */
export function clearSessionToken(): void {
  if (typeof localStorage !== 'undefined') {
    localStorage.removeItem('dhira_token')
  }
}

/**
 * Check if a user is currently signed in (has a token).
 */
export function isAuthenticated(): boolean {
  return getSessionToken() !== null
}

/**
 * Initialize Google Sign-In SDK client-side.
 * Only the client ID is needed here — the client secret stays in Cloudflare.
 */
export function initGoogleSignIn(onSuccess: (credential: string) => void): void {
  if (typeof window === 'undefined' || !GOOGLE_CLIENT_ID) return

  // Load Google Identity Services SDK
  const script = document.createElement('script')
  script.src = 'https://accounts.google.com/gsi/client'
  script.async = true
  script.defer = true
  script.onload = () => {
    ;(window as unknown as { google?: { accounts: { identity: { initializeClient: (config: { client_id: string; callback: (cred: { credential: string }) => void }) => void; renderButton: (element: HTMLElement, config: { theme: string; size: string; width: string }) => void } } } }).google.accounts.id.initializeClient({
      client_id: GOOGLE_CLIENT_ID,
      callback: (cred: { credential: string }) => onSuccess(cred.credential),
    })

    const btnContainer = document.getElementById('google-signin-button')
    if (btnContainer) {
      ;(window as unknown as { google?: { accounts: { identity: { renderButton: (element: HTMLElement, config: { theme: string; size: string; width: string }) => void } } } }).google.accounts.id.renderButton(btnContainer, {
        theme: 'outline',
        size: 'large',
        width: '100%',
      })
    }
  }
  document.head.appendChild(script)
}
