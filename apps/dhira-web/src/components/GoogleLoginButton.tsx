/**
 * Google Sign-In button component.
 * Uses Google Identity Services SDK client-side.
 * Only GOOGLE_CLIENT_ID (public) is used here — the client secret stays in Cloudflare.
 */

import { useEffect, useRef } from 'react'
import { initGoogleSignIn } from '../lib/auth'

interface GoogleLoginButtonProps {
  onSuccess: (credential: string) => void
}

export function GoogleLoginButton({ onSuccess }: GoogleLoginButtonProps) {
  const btnRef = useRef<HTMLDivElement>(null)

  useEffect(() => {
    const handleCredential = (credential: string) => {
      onSuccess(credential)
    }

    // Store callback globally for the SDK to find
    ;(window as unknown as { __dhiraGoogleCallback?: (cred: string) => void }).__dhiraGoogleCallback = handleCredential

    // Initialize Google Sign-In
    const script = document.createElement('script')
    script.src = 'https://accounts.google.com/gsi/client'
    script.async = true
    script.defer = true
    script.onload = () => {
      const g = (window as unknown as { google?: { accounts: { identity: { initializeClient: (config: { client_id: string; callback: (cred: { credential: string }) => void }) => void; renderButton: (element: HTMLElement, config: { theme: string; size: string; width: string }) => void } } } }).google
      if (g?.accounts?.identity) {
        g.accounts.id.initializeClient({
          client_id: import.meta.env.VITE_GOOGLE_CLIENT_ID || '',
          callback: (cred: { credential: string }) => {
            handleCredential(cred.credential)
          },
        })

        if (btnRef.current) {
          g.accounts.id.renderButton(btnRef.current, {
            theme: 'outline',
            size: 'large',
            width: '100%',
            text: 'signin_with',
            shape: 'rectangular',
            logo_alignment: 'left',
          })
        }
      }
    }
    document.head.appendChild(script)

    return () => {
      document.head.removeChild(script)
    }
  }, [onSuccess])

  return (
    <div id="google-signin-button" ref={btnRef} />
  )
}
