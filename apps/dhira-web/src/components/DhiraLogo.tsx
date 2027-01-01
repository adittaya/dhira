/**
 * Dhira brand mark — "D" monogram.
 * Follows DeepSeek's brand mark pattern with Dhira styling.
 */

import { type SVGProps } from 'react'

export function DhiraLogo({ size = 24, className }: { size?: number; className?: string }) {
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 24 24"
      fill="none"
      xmlns="http://www.w3.org/2000/svg"
      className={className}
    >
      <rect
        width="20"
        height="20"
        x="2"
        y="2"
        rx="6"
        fill="url(#dhira-gradient)"
        stroke="rgba(255,255,255,0.1)"
        strokeWidth="1"
      />
      <path
        d="M8 8h8v8H8z"
        fill="#0f172a"
      />
      <defs>
        <linearGradient id="dhira-gradient" x1="0%" y1="0%" x2="100%" y2="100%">
          <stop offset="0%" stopColor="#06b6d4" />
          <stop offset="100%" stopColor="#22d3ee" />
        </linearGradient>
      </defs>
    </svg>
  )
}

export function BrandMark({ size = 32, className }: { size?: number; className?: string }) {
  return (
    <div
      className={className}
      style={{
        width: size,
        height: size,
        background: 'linear-gradient(135deg, #06b6d4, #22d3ee)',
        borderRadius: '0.5rem',
        display: 'flex',
        alignItems: 'center',
        justifyContent: 'center',
        color: '#0f172a',
        fontWeight: 800,
        fontSize: size * 0.35,
      }}
    >
      D
    </div>
  )
}

export function NavIcon({ className }: { className?: string }) {
  return <DhiraLogo size={20} className={className} />
}
