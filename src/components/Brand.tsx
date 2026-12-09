import { Link } from 'react-router-dom'

export function Brand({
  inverse = false,
  compact = false,
}: {
  inverse?: boolean
  compact?: boolean
}) {
  return (
    <Link
      className={`brand${inverse ? ' brand-inverse' : ''}${compact ? ' brand-compact' : ''}`}
      to="/"
      aria-label="CLYVORA"
    >
      <img
        className="brand-horizontal"
        src="/clyvora-logo.svg"
        alt="CLYVORA"
      />
      <img
        className="brand-emblem"
        src="/clyvora-emblem.svg"
        alt=""
        aria-hidden="true"
      />
    </Link>
  )
}
