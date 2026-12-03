import { beforeEach, describe, expect, it } from 'vitest'
import {
  ACCESS_CODE_STORAGE_KEY,
  clearStoredCode,
  normalizeAccessCode,
  readStoredCode,
  writeStoredCode,
} from './accessCardService'

describe('accessCardService · 卡密规范化与本地存储', () => {
  beforeEach(() => {
    localStorage.clear()
  })

  it('卡密去空格、去连字符并统一大写,与 SQL 口径一致', () => {
    expect(normalizeAccessCode(' pd-ab12-cd34-ef56 ')).toBe('PDAB12CD34EF56')
    expect(normalizeAccessCode('pd ab12 cd34')).toBe('PDAB12CD34')
    expect(normalizeAccessCode(null)).toBe('')
    expect(normalizeAccessCode(123)).toBe('')
  })

  it('写入时规范化,读取时返回规范化后的卡密', () => {
    expect(writeStoredCode(' pd-4f2a-91bc-77de ')).toBe('PD4F2A91BC77DE')
    expect(readStoredCode()).toBe('PD4F2A91BC77DE')
    expect(localStorage.getItem(ACCESS_CODE_STORAGE_KEY)).toBe('PD4F2A91BC77DE')
  })

  it('清空卡密后不再有本地凭证', () => {
    writeStoredCode('PD4F2A91BC77DE')
    clearStoredCode()
    expect(readStoredCode()).toBe('')
  })

  it('写入空卡密等价于删除', () => {
    writeStoredCode('PD4F2A91BC77DE')
    writeStoredCode('   ')
    expect(readStoredCode()).toBe('')
  })
})
