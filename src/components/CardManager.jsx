import { useCallback, useEffect, useState } from 'react'
import { useTranslation } from 'react-i18next'
import {
  adminCreateAccessCards,
  adminDeleteAccessCards,
  adminExtendAccessCard,
  adminListAccessCards,
  adminSetAccessCardStatus,
} from '../services/accessCardService'
import './CardManager.css'

function displayDate(value, t) {
  if (!value) return t('admin.cards.neverActivated')
  const date = new Date(value)
  if (Number.isNaN(date.getTime())) return '—'
  try {
    return date.toLocaleString()
  } catch {
    return String(value)
  }
}

function isExpired(card) {
  // 永久卡(durationDays = 0)永不过期
  if (card.durationDays === 0) return false
  const expiresAt = card.expiresAt
  return !expiresAt || new Date(expiresAt).getTime() <= Date.now()
}

/** 后台「卡密管理」标签页:生成、查看、停用/启用、延长时长。 */
export default function CardManager() {
  const { t } = useTranslation()
  const [cards, setCards] = useState([])
  const [loading, setLoading] = useState(true)
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  const [count, setCount] = useState(10)
  const [days, setDays] = useState(7)
  const [permanent, setPermanent] = useState(false)
  const [prefix, setPrefix] = useState('PD')
  const [note, setNote] = useState('')
  const [generated, setGenerated] = useState([])
  // 批量删除:勾选的卡密 code 集合 + 二次确认开关
  const [selected, setSelected] = useState(() => new Set())
  const [confirmDelete, setConfirmDelete] = useState(false)

  const load = useCallback(async () => {
    setLoading(true)
    setError('')
    const result = await adminListAccessCards()
    if (result.ok && result.cards) setCards(result.cards)
    else setError(result.message || t('admin.cards.loadFailed'))
    setSelected(new Set())
    setConfirmDelete(false)
    setLoading(false)
  }, [t])

  useEffect(() => {
    load()
  }, [load])

  const handleGenerate = async event => {
    event.preventDefault()
    setBusy(true)
    setError('')
    setMessage('')
    setGenerated([])
    const result = await adminCreateAccessCards({
      count: Number(count),
      days: permanent ? 0 : Math.max(1, Number(days) || 1),
      note,
      prefix,
    })
    if (result.ok) {
      const codes = result.codes || []
      setGenerated(codes)
      setMessage(t('admin.cards.generateSuccess', { count: codes.length }))
      await load()
    } else {
      setError(result.message || t('admin.cards.actionFailed'))
    }
    setBusy(false)
  }

  const handleToggle = async card => {
    setBusy(true)
    setError('')
    setMessage('')
    const next = card.status === 'active' ? 'disabled' : 'active'
    const result = await adminSetAccessCardStatus(card.code, next)
    if (result.ok) {
      setMessage(`${card.code}: ${t(next === 'active' ? 'admin.cards.enable' : 'admin.cards.disable')}`)
      await load()
    } else {
      setError(result.message || t('admin.cards.actionFailed'))
    }
    setBusy(false)
  }

  const handleExtend = async (card, amount) => {
    setBusy(true)
    setError('')
    setMessage('')
    const result = await adminExtendAccessCard(card.code, amount)
    if (result.ok) {
      setMessage(t('admin.cards.extendSuccess', { code: card.code, days: amount }))
      await load()
    } else {
      setError(result.message || t('admin.cards.actionFailed'))
    }
    setBusy(false)
  }

  const handleCopyAll = async () => {
    const text = generated.join('\n')
    if (!text || !navigator.clipboard?.writeText) return
    try {
      await navigator.clipboard.writeText(text)
      setMessage(t('admin.cards.copied'))
    } catch {
      setError(t('admin.cards.copyFailed'))
    }
  }

  // ── 批量删除 ────────────────────────────────────────────
  const toggleSelect = code => {
    setSelected(prev => {
      const next = new Set(prev)
      if (next.has(code)) next.delete(code)
      else next.add(code)
      return next
    })
    setConfirmDelete(false)
  }

  const allSelected = cards.length > 0 && selected.size === cards.length
  const toggleSelectAll = () => {
    setSelected(allSelected ? new Set() : new Set(cards.map(card => card.code)))
    setConfirmDelete(false)
  }

  const handleBulkDelete = async () => {
    const codes = [...selected]
    if (codes.length === 0) return
    setBusy(true)
    setError('')
    setMessage('')
    const result = await adminDeleteAccessCards(codes)
    if (result.ok) {
      setMessage(
        t('admin.cards.deleteSuccess', { count: result.deleted ?? codes.length })
      )
      setConfirmDelete(false)
      await load()
    } else {
      setError(result.message || t('admin.cards.actionFailed'))
    }
    setBusy(false)
  }

  return (
    <div className="card-manager">
      <h3>{t('admin.cards.title')}</h3>
      <p className="card-manager-hint">{t('admin.cards.subtitle')}</p>

      <form className="card-manager-form" onSubmit={handleGenerate}>
        <label>
          {t('admin.cards.count')}
          <input type="number" min="1" max="200" value={count} onChange={e => setCount(e.target.value)} />
        </label>
        <div className="card-manager-days card-manager-wide">
          <span className="card-manager-days-label">
            {t('admin.cards.days')}
            <strong className="card-manager-days-value">
              {permanent ? t('admin.cards.permanent') : `${days || 1}${t('admin.cards.daysUnit')}`}
            </strong>
          </span>
          <div className="card-manager-slider-row">
            <input
              className="card-manager-days-slider"
              type="range"
              min="1"
              max="365"
              step="1"
              value={Math.min(365, Math.max(1, Number(days) || 1))}
              onChange={e => setDays(e.target.value)}
              disabled={permanent}
              aria-label={t('admin.cards.days')}
            />
            <input
              className="card-manager-days-exact"
              type="number"
              min="1"
              max="3650"
              value={days}
              onChange={e => setDays(e.target.value)}
              disabled={permanent}
              aria-label={t('admin.cards.daysExact')}
            />
          </div>
          <div className="card-manager-presets">
            {[1, 7, 30, 90, 365].map(n => (
              <button
                key={n}
                type="button"
                className={`card-manager-preset${!permanent && Number(days) === n ? ' active' : ''}`}
                disabled={permanent}
                onClick={() => setDays(String(n))}
              >
                {n}{t('admin.cards.daysUnit')}
              </button>
            ))}
            <label className="card-manager-checkbox">
              <input
                type="checkbox"
                checked={permanent}
                onChange={e => setPermanent(e.target.checked)}
              />
              {t('admin.cards.permanentOption')}
            </label>
          </div>
        </div>
        <label>
          {t('admin.cards.prefix')}
          <input value={prefix} onChange={e => setPrefix(e.target.value)} maxLength={8} />
        </label>
        <label className="card-manager-wide">
          {t('admin.cards.note')}
          <input value={note} onChange={e => setNote(e.target.value)} placeholder={t('admin.cards.noteHint')} />
        </label>
        <button className="admin-btn" type="submit" disabled={busy}>
          {busy ? t('admin.cards.generating') : t('admin.cards.generate')}
        </button>
      </form>

      {generated.length > 0 && (
        <div className="card-manager-generated">
          <div className="card-manager-generated-head">
            <strong>{t('admin.cards.generatedTitle')}</strong>
            <button className="admin-btn secondary" onClick={handleCopyAll}>{t('admin.cards.copyAll')}</button>
          </div>
          <textarea readOnly value={generated.join('\n')} rows={Math.min(12, generated.length)} />
        </div>
      )}

      {(message || error) && (
        <p className={error ? 'card-manager-error' : 'card-manager-message'}>{error || message}</p>
      )}

      <div className="card-manager-list-head">
        <strong>{t('admin.cards.listTitle')}</strong>
        <div className="card-manager-bulk-actions">
          {cards.length > 0 && (
            <label className="card-manager-check-inline">
              <input type="checkbox" checked={allSelected} onChange={toggleSelectAll} />
              {t('admin.cards.selectAll')}
            </label>
          )}
          {selected.size > 0 && !confirmDelete && (
            <button className="admin-btn danger" onClick={() => setConfirmDelete(true)}>
              {t('admin.cards.deleteSelected', { count: selected.size })}
            </button>
          )}
          <button className="admin-btn secondary" onClick={load} disabled={loading}>
            {loading ? '…' : t('admin.cards.refresh')}
          </button>
        </div>
      </div>

      {confirmDelete && selected.size > 0 && (
        <div className="card-manager-confirm">
          <span>{t('admin.cards.deleteConfirm', { count: selected.size })}</span>
          <div className="card-manager-actions">
            <button className="admin-btn danger" disabled={busy} onClick={handleBulkDelete}>
              {busy ? t('admin.cards.deleting') : t('admin.cards.confirmDelete')}
            </button>
            <button className="admin-btn secondary" disabled={busy} onClick={() => setConfirmDelete(false)}>
              {t('admin.cancel')}
            </button>
          </div>
        </div>
      )}

      {loading ? (
        <p className="card-manager-hint">{t('admin.cards.loading')}</p>
      ) : cards.length === 0 ? (
        <p className="card-manager-hint">{t('admin.cards.empty')}</p>
      ) : (
        <div className="card-manager-scroll">
          <table className="card-manager-table">
            <thead>
              <tr>
                <th aria-label={t('admin.cards.selectAll')}>
                  <input type="checkbox" checked={allSelected} onChange={toggleSelectAll} />
                </th>
                <th>{t('admin.cards.code')}</th>
                <th>{t('admin.cards.duration')}</th>
                <th>{t('admin.cards.status')}</th>
                <th>{t('admin.cards.activatedAt')}</th>
                <th>{t('admin.cards.expiresAt')}</th>
                <th>{t('admin.cards.redeemedCount')}</th>
                <th>{t('admin.cards.note')}</th>
                <th>{t('admin.cards.actions')}</th>
              </tr>
            </thead>
            <tbody>
              {cards.map(card => (
                <tr key={card.code} className={selected.has(card.code) ? 'selected' : ''}>
                  <td>
                    <input
                      type="checkbox"
                      checked={selected.has(card.code)}
                      onChange={() => toggleSelect(card.code)}
                      aria-label={card.code}
                    />
                  </td>
                  <td><code>{card.code}</code></td>
                  <td>
                    {card.durationDays === 0
                      ? t('admin.cards.permanent')
                      : `${card.durationDays}${t('admin.cards.daysUnit')}`}
                  </td>
                  <td>
                    <span className={card.status === 'active' ? 'card-status active' : 'card-status'}>
                      {t(card.status === 'active' ? 'admin.cards.active' : 'admin.cards.disabledStatus')}
                    </span>
                    {card.status === 'active' && isExpired(card) && (
                      <span className="card-status expired">· {t('admin.cards.expired')}</span>
                    )}
                  </td>
                  <td>{displayDate(card.activatedAt, t)}</td>
                  <td>
                    {card.durationDays === 0
                      ? t('admin.cards.permanent')
                      : displayDate(card.expiresAt, t)}
                  </td>
                  <td>{card.redeemedCount ?? 0}</td>
                  <td>{card.note || '—'}</td>
                  <td>
                    <div className="card-manager-actions">
                      <button className="admin-btn secondary" disabled={busy} onClick={() => handleToggle(card)}>
                        {t(card.status === 'active' ? 'admin.cards.disable' : 'admin.cards.enable')}
                      </button>
                      <button className="admin-btn secondary" disabled={busy || card.durationDays === 0} onClick={() => handleExtend(card, 7)}>
                        {t('admin.cards.extend', { days: 7 })}
                      </button>
                      <button className="admin-btn secondary" disabled={busy || card.durationDays === 0} onClick={() => handleExtend(card, 30)}>
                        {t('admin.cards.extend', { days: 30 })}
                      </button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  )
}
