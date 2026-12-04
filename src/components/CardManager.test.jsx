import { describe, it, expect, beforeAll, afterEach, vi } from 'vitest'
import { render, screen, cleanup, fireEvent, act } from '@testing-library/react'
import CardManager from './CardManager'
import i18n from '../i18n'

vi.mock('../services/accessCardService', () => ({
  adminListAccessCards: vi.fn().mockResolvedValue({ ok: true, cards: [] }),
  adminCreateAccessCards: vi.fn().mockResolvedValue({ ok: true, codes: [] }),
  adminDeleteAccessCards: vi.fn().mockResolvedValue({ ok: true, deleted: 0 }),
  adminExtendAccessCard: vi.fn().mockResolvedValue({ ok: true }),
  adminSetAccessCardStatus: vi.fn().mockResolvedValue({ ok: true }),
}))

beforeAll(async () => {
  await i18n.changeLanguage('zh-CN')
})

afterEach(cleanup)

const valueText = () => document.querySelector('.card-manager-days-value')?.textContent

const setup = async () => {
  await act(async () => {
    render(<CardManager />)
  })
}

describe('卡密有效期滑块', () => {
  it('默认 7 天,滑块与数值显示同步', async () => {
    await setup()
    expect(screen.getByRole('slider', { name: '可用天数' }).value).toBe('7')
    expect(valueText()).toBe('7天')
  })

  it('点击快捷档位更新滑块和数值', async () => {
    await setup()
    fireEvent.click(screen.getByRole('button', { name: '30天' }))
    expect(screen.getByRole('slider', { name: '可用天数' }).value).toBe('30')
    expect(valueText()).toBe('30天')
  })

  it('拖动滑块更新数值显示和精确输入框', async () => {
    await setup()
    const slider = screen.getByRole('slider', { name: '可用天数' })
    fireEvent.change(slider, { target: { value: '90' } })
    expect(valueText()).toBe('90天')
    expect(document.querySelector('.card-manager-days-exact').value).toBe('90')
  })

  it('勾选永久卡后滑块与快捷档位禁用', async () => {
    await setup()
    fireEvent.click(screen.getByRole('checkbox', { name: '永久卡(不过期)' }))
    expect(screen.getByRole('slider', { name: '可用天数' }).disabled).toBe(true)
    expect(screen.getByRole('button', { name: '30天' }).disabled).toBe(true)
    expect(valueText()).toBe('永久')
  })
})
