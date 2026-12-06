import { useCallback, useEffect, useMemo, useState } from 'react'
import { useLocation } from 'react-router-dom'
import { useTranslation } from 'react-i18next'
import { isCloudEnabled } from '../services/supabase'
import {
  checkAccessCode,
  clearStoredCode,
  normalizeAccessCode,
  readStoredCode,
  redeemAccessCode,
  writeStoredCode,
} from '../services/accessCardService'
import './AccessGate.css'
import TutorialVideo from './TutorialVideo'
import TutorialGuide from './TutorialGuide'
import DraggableBadge from './DraggableBadge'

const BADGE_POS_KEY = 'pindou-access-badge-position'

function readBadgePosition() {
  try {
    const raw = localStorage.getItem(BADGE_POS_KEY)
    if (!raw) return null
    const parsed = JSON.parse(raw)
    if (Number.isFinite(parsed.x) && Number.isFinite(parsed.y)) {
      return { x: parsed.x, y: parsed.y }
    }
  } catch {
    // localStorage 不可用或数据损坏时退回默认位置
  }
  return null
}

function saveBadgePosition(position) {
  if (!position) return
  try {
    localStorage.setItem(BADGE_POS_KEY, JSON.stringify(position))
  } catch {
    // 隐私模式下写不进去也不影响角标显示
  }
}

// 这些路径不进卡密门禁:管理员登录/后台(后台自身有 AdminGate),以及公开分享页。
const OPEN_PATHS = ['/login', '/admin']
function isOpenPath(pathname) {
  return OPEN_PATHS.some(p => pathname === p || pathname.startsWith(`${p}/`)) || pathname.startsWith('/share/')
}

function formatDuration(seconds, t) {
  const s = Math.max(0, Math.floor(Number(seconds) || 0))
  const d = Math.floor(s / 86400)
  const h = Math.floor((s % 86400) / 3600)
  const m = Math.floor((s % 3600) / 60)
  const sec = s % 60
  if (d > 0) return `${d}${t('accessGate.days')} ${h}${t('accessGate.hours')}`
  if (h > 0) return `${h}${t('accessGate.hours')} ${m}${t('accessGate.minutes')}`
  return `${m}${t('accessGate.minutes')} ${sec}${t('accessGate.seconds')}`
}

function formatDateTime(value) {
  if (!value) return '—'
  const date = new Date(value)
  if (Number.isNaN(date.getTime())) return '—'
  try {
    return date.toLocaleString()
  } catch {
    return String(value)
  }
}

/**
 * 全站卡密门禁。
 * 服务端 RPC 是唯一权威:每次进入、每分钟、切回前台都会重新校验;
 * 本地只记住「当前用的是哪张卡」,到期即清空并锁住全部工具页面。
 */
export default function AccessGate({ children }) {
  const location = useLocation()
  const { t } = useTranslation()
  const cloudEnabled = isCloudEnabled()

  const [phase, setPhase] = useState(cloudEnabled ? 'checking' : 'granted')
  const [grant, setGrant] = useState(null)
  const [code, setCode] = useState('')
  const [renewCode, setRenewCode] = useState('')
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')
  const [busy, setBusy] = useState(false)
  const [detailsOpen, setDetailsOpen] = useState(false)
  const [now, setNow] = useState(() => Date.now())
  const [badgePos, setBadgePos] = useState(readBadgePosition)

  const verify = useCallback(
    async candidate => {
      const normalized = normalizeAccessCode(candidate)
      if (!normalized) {
        setGrant(null)
        setPhase('locked')
        return
      }
      const result = await checkAccessCode(normalized)
      if (result.ok) {
        setGrant({
          code: normalized,
          expiresAt: result.expiresAt,
          activatedAt: result.activatedAt,
          permanent: result.permanent,
        })
        setPhase('granted')
      } else {
        clearStoredCode()
        setGrant(null)
        setPhase('locked')
        setError(result.message || t('accessGate.errorHint'))
      }
    },
    [t]
  )

  useEffect(() => {
    if (!cloudEnabled) {
      setPhase('granted')
      return
    }
    const stored = readStoredCode()
    if (stored) verify(stored)
    else setPhase('locked')
  }, [cloudEnabled, verify])

  useEffect(() => {
    if (phase !== 'granted' || !grant?.code) return undefined
    const timer = setInterval(() => verify(grant.code), 60_000)
    const onVisible = () => {
      if (document.visibilityState === 'visible') verify(grant.code)
    }
    document.addEventListener('visibilitychange', onVisible)
    return () => {
      clearInterval(timer)
      document.removeEventListener('visibilitychange', onVisible)
    }
  }, [phase, grant?.code, verify])

  useEffect(() => {
    if (phase !== 'granted') return undefined
    const timer = setInterval(() => setNow(Date.now()), 1000)
    return () => clearInterval(timer)
  }, [phase])

  const isPermanent = Boolean(grant?.permanent)

  const remaining = useMemo(() => {
    if (isPermanent || !grant?.expiresAt) return 0
    return Math.max(0, Math.floor((new Date(grant.expiresAt).getTime() - now) / 1000))
  }, [grant?.expiresAt, isPermanent, now])

  useEffect(() => {
    if (phase === 'granted' && grant && !isPermanent && remaining <= 0) {
      clearStoredCode()
      setGrant(null)
      setPhase('locked')
      setError(t('accessGate.lockedTitle'))
      setDetailsOpen(false)
    }
  }, [phase, grant, isPermanent, remaining, t])

  const handleRedeem = async event => {
    event.preventDefault()
    const normalized = normalizeAccessCode(code)
    if (!normalized || busy) return
    setBusy(true)
    setError('')
    setNotice('')
    const result = await redeemAccessCode(normalized, readStoredCode())
    if (result.ok) {
      const storedCode = writeStoredCode(result.code || normalized)
      setGrant({
        code: storedCode,
        expiresAt: result.expiresAt,
        activatedAt: result.activatedAt,
        permanent: result.permanent,
      })
      setCode('')
      setPhase('granted')
      setNotice(result.message || '')
    } else {
      setError(result.message || t('accessGate.errorHint'))
    }
    setBusy(false)
  }

  const handleRenew = async event => {
    event.preventDefault()
    const normalized = normalizeAccessCode(renewCode)
    if (!normalized || busy) return
    setBusy(true)
    setError('')
    setNotice('')
    const result = await redeemAccessCode(normalized, readStoredCode())
    if (result.ok) {
      const storedCode = writeStoredCode(result.code || normalized)
      setGrant({
        code: storedCode,
        expiresAt: result.expiresAt,
        activatedAt: result.activatedAt,
        permanent: result.permanent,
      })
      setRenewCode('')
      setNotice(result.message || '')
    } else {
      setError(result.message || t('accessGate.errorHint'))
    }
    setBusy(false)
  }

  const handleCopy = async () => {
    if (!grant?.code || !navigator.clipboard?.writeText) return
    try {
      await navigator.clipboard.writeText(grant.code)
      setNotice(t('accessGate.copied'))
    } catch {
      setError(t('accessGate.copyFailed'))
    }
  }

  const handleBadgeMove = position => {
    setBadgePos(position)
    saveBadgePosition(position)
  }

  const handleResetBadge = () => {
    setBadgePos(null)
    try {
      localStorage.removeItem(BADGE_POS_KEY)
    } catch {
      // 忽略隐私模式下的存储异常
    }
  }

  if (isOpenPath(location.pathname)) return children

  if (phase === 'granted') {
    return (
      <>
        {children}
        <DraggableBadge
          position={badgePos}
          onChange={handleBadgeMove}
          onClick={() => setDetailsOpen(true)}
          className="access-badge-draggable"
          ariaLabel={t('accessGate.viewDetails')}
        >
          <span className="access-badge-dot" />
          <span>
            {isPermanent
              ? t('accessGate.permanentBadge')
              : t('accessGate.badge', { time: formatDuration(remaining, t) })}
          </span>
        </DraggableBadge>
        {detailsOpen && (
          <div className="access-modal-overlay" onClick={() => setDetailsOpen(false)}>
            <div className="access-modal" role="dialog" aria-modal="true" onClick={e => e.stopPropagation()}>
              <div className="access-modal-head">
                <h3>{t('accessGate.renewTitle')}</h3>
                <button className="access-modal-close" onClick={() => setDetailsOpen(false)} aria-label={t('accessGate.close')}>
                  ×
                </button>
              </div>
              <dl className="access-summary">
                <dt>{t('accessGate.currentCard')}</dt>
                <dd>
                  <code>{grant?.code}</code>
                  <button className="access-copy" onClick={handleCopy}>{t('accessGate.copy')}</button>
                </dd>
                <dt>{t('accessGate.expiresAt')}</dt>
                <dd>{isPermanent ? t('accessGate.permanent') : formatDateTime(grant?.expiresAt)}</dd>
                <dt>{t('accessGate.remaining')}</dt>
                <dd>{isPermanent ? t('accessGate.permanent') : formatDuration(remaining, t)}</dd>
              </dl>
              <button type="button" className="access-reset-badge" onClick={handleResetBadge}>
                {t('accessGate.resetBadgePosition')}
              </button>
              <form onSubmit={handleRenew} className="access-form">
                <label htmlFor="access-renew-code">{t('accessGate.newCardLabel')}</label>
                <input
                  id="access-renew-code"
                  value={renewCode}
                  onChange={e => setRenewCode(e.target.value)}
                  placeholder={t('accessGate.placeholder')}
                  autoComplete="off"
                  spellCheck={false}
                />
                <button type="submit" disabled={busy || !renewCode.trim()}>
                  {busy ? t('accessGate.redeeming') : t('accessGate.renew')}
                </button>
              </form>
              <p className="access-hint">{t('accessGate.renewHint')}</p>
              {(notice || error) && (
                <p className={error ? 'access-error' : 'access-notice'}>{error || notice}</p>
              )}
              <TutorialGuide />
              <TutorialVideo />
            </div>
          </div>
        )}
      </>
    )
  }

  return (
    <div className="access-gate">
      <div className="access-card">
        <div className="access-brand">
          <span className="access-brand-mark" aria-hidden="true">▦</span>
          <span>拼豆Studio</span>
        </div>
        {phase === 'checking' ? (
          <div className="access-checking">
            <span className="access-spinner" aria-hidden="true" />
            <p>{t('accessGate.checking')}</p>
          </div>
        ) : (
          <>
            <h1>{t('accessGate.title')}</h1>
            <p className="access-subtitle">{t('accessGate.subtitle')}</p>
            <form onSubmit={handleRedeem} className="access-form">
              <label htmlFor="access-code">{t('accessGate.label')}</label>
              <input
                id="access-code"
                value={code}
                onChange={e => setCode(e.target.value)}
                placeholder={t('accessGate.placeholder')}
                autoComplete="off"
                autoFocus
                spellCheck={false}
              />
              <button type="submit" disabled={busy || !code.trim()}>
                {busy ? t('accessGate.redeeming') : t('accessGate.redeem')}
              </button>
            </form>
            <TutorialGuide />
            <TutorialVideo />
            <p className="access-hint">{t('accessGate.adminHint')}</p>
            {(notice || error) && (
              <p className={error ? 'access-error' : 'access-notice'}>{error || notice}</p>
            )}
          </>
        )}
      </div>
    </div>
  )
}
