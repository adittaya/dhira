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
