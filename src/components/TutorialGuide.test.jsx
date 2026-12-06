import { describe, it, expect, beforeAll, afterEach } from 'vitest'
import { render, screen, cleanup, fireEvent } from '@testing-library/react'
import TutorialGuide from './TutorialGuide'
import i18n from '../i18n'

// 回归契约:图文教程默认收起,不阻塞卡密输入;展开显示五个步骤。

beforeAll(async () => {
  await i18n.changeLanguage('zh-CN')
})

afterEach(cleanup)

describe('TutorialGuide', () => {
  it('默认收起,展开后显示五步图文说明', () => {
    render(<TutorialGuide />)
    const toggle = screen.getByRole('button', { name: /查看图文教程/ })
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
    expect(screen.queryByText('拿到卡密')).toBe(null)

    fireEvent.click(toggle)
    expect(screen.getByText('拿到卡密')).toBeTruthy()
    expect(screen.getByText('看剩余时长 / 续卡')).toBeTruthy()
    expect(document.querySelectorAll('.guide-step').length).toBe(5)
    expect(document.querySelectorAll('.guide-step-art svg').length).toBe(5)
  })

  it('再次点击可收起,不留下步骤卡片', () => {
    render(<TutorialGuide />)
    fireEvent.click(screen.getByRole('button', { name: /查看图文教程/ }))
    fireEvent.click(screen.getByRole('button', { name: /查看图文教程/ }))
    expect(screen.queryByText('拿到卡密')).toBe(null)
    expect(document.querySelectorAll('.guide-step').length).toBe(0)
  })
})
