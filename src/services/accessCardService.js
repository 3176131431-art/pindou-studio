import { supabase, isCloudEnabled } from './supabase'

// 卡密服务的薄封装。所有状态判定以服务端 RPC 返回为准,本地只保存「当前使用的是哪张卡」。
export const ACCESS_CODE_STORAGE_KEY = 'bead_studio_access_code'

/** 与 SQL 中 normalize_access_code 保持一致:去空格/连字符,统一大写。 */
export function normalizeAccessCode(code) {
  if (typeof code !== 'string') return ''
  return code.toUpperCase().replace(/[^A-Z0-9]/g, '')
}

export function readStoredCode() {
  try {
    return localStorage.getItem(ACCESS_CODE_STORAGE_KEY) || ''
  } catch {
    return ''
  }
}

export function writeStoredCode(code) {
  const normalized = normalizeAccessCode(code)
  try {
    if (normalized) localStorage.setItem(ACCESS_CODE_STORAGE_KEY, normalized)
    else localStorage.removeItem(ACCESS_CODE_STORAGE_KEY)
  } catch {
    // 隐私模式等禁用存储的场景:本次会话内仍可用,只是刷新后需重新输入
  }
  return normalized
}

export function clearStoredCode() {
  try {
    localStorage.removeItem(ACCESS_CODE_STORAGE_KEY)
  } catch {
    // 忽略
  }
}

function normalizeResult(data, fallbackReason = 'NETWORK') {
  if (!data || typeof data !== 'object') return { ok: false, reason: fallbackReason }
  return {
    ok: Boolean(data.ok),
    reason: data.reason || (data.ok ? 'OK' : fallbackReason),
    message: data.message || '',
    code: data.code || '',
    activatedAt: data.activatedAt || null,
    expiresAt: data.expiresAt || null,
    permanent: Boolean(data.permanent),
    remainingSeconds: typeof data.remainingSeconds === 'number' ? data.remainingSeconds : null,
    reused: Boolean(data.reused),
    cards: Array.isArray(data.cards) ? data.cards : null,
    codes: Array.isArray(data.codes) ? data.codes : null,
  }
}

function rpcError(error) {
  const msg = String(error?.message || error || '网络错误')
  // Supabase/PostgREST 的 401/403 通常是 RLS 或函数权限缺失,给管理员可操作的提示
  if (/JWT|permission|not authorized|401|403/i.test(msg)) {
    return { ok: false, reason: 'FORBIDDEN', message: '权限校验失败,请联系管理员检查数据库权限配置' }
  }
  return { ok: false, reason: 'NETWORK', message: msg }
}

/** 兑换卡密。currentCode 为正在使用的旧卡,用于在未到期时叠加时长。 */
export async function redeemAccessCode(code, currentCode = '') {
  if (!isCloudEnabled()) return { ok: false, reason: 'NOT_CONFIGURED', message: '云服务未配置' }
  const normalized = normalizeAccessCode(code)
  if (!normalized) return { ok: false, reason: 'INVALID', message: '请输入卡密' }
  const { data, error } = await supabase.rpc('redeem_access_code', {
    p_code: normalized,
    p_current_code: normalizeAccessCode(currentCode) || null,
  })
  if (error) return rpcError(error)
  return normalizeResult(data)
}

/** 只读校验卡密状态,不激活。 */
export async function checkAccessCode(code) {
  if (!isCloudEnabled()) return { ok: false, reason: 'NOT_CONFIGURED', message: '云服务未配置' }
  const normalized = normalizeAccessCode(code)
  if (!normalized) return { ok: false, reason: 'INVALID', message: '请输入卡密' }
  const { data, error } = await supabase.rpc('check_access_code', { p_code: normalized })
  if (error) return rpcError(error)
  return normalizeResult(data)
}

/** 管理员:生成卡密。 */
export async function adminCreateAccessCards({ count, days, note, prefix }) {
  if (!isCloudEnabled()) return { ok: false, reason: 'NOT_CONFIGURED', message: '云服务未配置' }
  const { data, error } = await supabase.rpc('admin_create_access_cards', {
    p_count: count,
    p_duration_days: days,
    p_note: note || null,
    p_prefix: prefix || 'PD',
  })
  if (error) return rpcError(error)
  return normalizeResult(data)
}

/** 管理员:卡密列表。 */
export async function adminListAccessCards() {
  if (!isCloudEnabled()) return { ok: false, reason: 'NOT_CONFIGURED', message: '云服务未配置' }
  const { data, error } = await supabase.rpc('admin_list_access_cards')
  if (error) return rpcError(error)
  return normalizeResult(data)
}

/** 管理员:停用/启用卡密。 */
export async function adminSetAccessCardStatus(code, status) {
  if (!isCloudEnabled()) return { ok: false, reason: 'NOT_CONFIGURED', message: '云服务未配置' }
  const { data, error } = await supabase.rpc('admin_set_access_card_status', {
    p_code: normalizeAccessCode(code),
    p_status: status,
  })
  if (error) return rpcError(error)
  return normalizeResult(data)
}

/** 管理员:直接延长卡密时长。 */
export async function adminExtendAccessCard(code, days) {
  if (!isCloudEnabled()) return { ok: false, reason: 'NOT_CONFIGURED', message: '云服务未配置' }
  const { data, error } = await supabase.rpc('admin_extend_access_card', {
    p_code: normalizeAccessCode(code),
    p_days: days,
  })
  if (error) return rpcError(error)
  return normalizeResult(data)
}

/** 管理员:批量删除卡密。返回删除数量。 */
export async function adminDeleteAccessCards(codes) {
  if (!isCloudEnabled()) return { ok: false, reason: 'NOT_CONFIGURED', message: '云服务未配置' }
  const normalized = (Array.isArray(codes) ? codes : [])
    .map(normalizeAccessCode)
    .filter(Boolean)
  if (normalized.length === 0) return { ok: false, reason: 'INVALID', message: '请先选择卡密' }
  const { data, error } = await supabase.rpc('admin_delete_access_cards', {
    p_codes: normalized,
  })
  if (error) return rpcError(error)
  const result = normalizeResult(data)
  if (typeof data?.deleted === 'number') result.deleted = data.deleted
  return result
}
