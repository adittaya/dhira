/**
 * Dhira branding configuration.
 * Replaces DeepSeek Harness branding with Dhira throughout the frontend.
 */

export const BRAND = {
  // Project identity
  name: 'Dhira',
  shortName: 'Dhira',
  description: 'DeepSeek Harness-compatible backend management console',

  // URLs
  website: 'https://github.com/adittaya/dhira',
  repo: 'https://github.com/adittaya/dhira.git',

  // Color palette (Dhira — deep slate blue with cyan accent)
  colors: {
    primary: '#0f172a',      // Deep slate (backgrounds, headers)
    primaryLight: '#1e293b', // Slightly lighter slate
    secondary: '#06b6d4',    // Cyan accent (buttons, links, highlights)
    secondaryHover: '#0891b2',
    accent: '#22d3ee',       // Light cyan (glows, borders)
    success: '#10b981',      // Emerald (healthy, online)
    warning: '#f59e0b',      // Amber (degraded, pending)
    error: '#ef4444',        // Red (errors, offline)
    textPrimary: '#f8fafc',  // Near-white text on dark
    textSecondary: '#cbd5e1', // Muted text
    textMuted: '#94a3b8',    // Secondary muted text
    border: '#334155',       // Subtle borders
  },

  // Typography
  fonts: {
    heading: 'Inter, system-ui, -apple-system, sans-serif',
    body: 'Inter, system-ui, -apple-system, sans-serif',
    mono: 'ui-monospace, SFMono-Regular, Menlo, monospace',
  },

  // Spacing
  spacing: {
    xs: '0.5rem',
    sm: '0.75rem',
    md: '1rem',
    lg: '1.5rem',
    xl: '2rem',
  },

  // Border radius
  radius: {
    sm: '0.375rem',
    md: '0.5rem',
    lg: '0.75rem',
    full: '9999px',
  },
} as const

export type BrandColors = typeof BRAND.colors

// CSS custom properties for use in styled-components or inline styles
export function applyBranding(root: HTMLElement = document.documentElement): void {
  root.style.setProperty('--dhira-primary', BRAND.colors.primary)
  root.style.setProperty('--dhira-primary-light', BRAND.colors.primaryLight)
  root.style.setProperty('--dhira-secondary', BRAND.colors.secondary)
  root.style.setProperty('--dhira-secondary-hover', BRAND.colors.secondaryHover)
  root.style.setProperty('--dhira-accent', BRAND.colors.accent)
  root.style.setProperty('--dhira-success', BRAND.colors.success)
  root.style.setProperty('--dhira-warning', BRAND.colors.warning)
  root.style.setProperty('--dhira-error', BRAND.colors.error)
  root.style.setProperty('--dhira-text-primary', BRAND.colors.textPrimary)
  root.style.setProperty('--dhira-text-secondary', BRAND.colors.textSecondary)
  root.style.setProperty('--dhira-text-muted', BRAND.colors.textMuted)
  root.style.setProperty('--dhira-border', BRAND.colors.border)
  root.style.setProperty('--dhira-radius-md', BRAND.radius.md)
  root.style.setProperty('--dhira-radius-lg', BRAND.radius.lg)
}
