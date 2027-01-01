/**
 * Stat card — follows DeepSeek Harness stat card design exactly.
 */

import { TrendingUp, TrendingDown } from 'lucide-react'

interface StatCardProps {
  label: string
  value: string | number
  trend?: 'positive' | 'negative' | null
  trendLabel?: string
}

export function StatCard({ label, value, trend, trendLabel }: StatCardProps) {
  const TrendIcon = trend === 'positive' ? TrendingUp : trend === 'negative' ? TrendingDown : null

  return (
    <div className="stat-card">
      <div className="stat-label">{label}</div>
      <div className="stat-value">{value}</div>
      {trend && TrendIcon && trendLabel && (
        <div className={`stat-trend ${trend}`}>
          <TrendIcon size={12} />
          {trendLabel}
        </div>
      )}
    </div>
  )
}
