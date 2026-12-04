import { describe, it, expect, beforeAll, afterEach, vi } from 'vitest'
import { render, screen, cleanup, fireEvent } from '@testing-library/react'
import TutorialVideo from './TutorialVideo'
import i18n from '../i18n'

// 回归契约:教程视频折叠区不影响卡密输入,视频缺失时优雅提示而非白屏。

beforeAll(async () => {
  await i18n.changeLanguage('zh-CN')
})

afterEach(cleanup)

describe('TutorialVideo', () => {
  it('默认收起,点击按钮才展开播放器', () => {
    render(<TutorialVideo />)
    const toggle = screen.getByRole('button', { name: /观看使用教程/ })
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
    expect(document.querySelector('video')).toBe(null)

    fireEvent.click(toggle)
    expect(screen.getByRole('button', { name: /观看使用教程/ }).getAttribute('aria-expanded')).toBe('true')
    expect(document.querySelector('video')).toBeTruthy()
  })

  it('视频加载失败时显示提示,不抛错', () => {
    render(<TutorialVideo />)
    fireEvent.click(screen.getByRole('button', { name: /观看使用教程/ }))
    const video = document.querySelector('video')

    expect(() => fireEvent.error(video)).not.toThrow()
    expect(screen.getByText(/教程视频尚未上传/)).toBeTruthy()
    expect(document.querySelector('video')).toBe(null)
  })

  it('再次点击收起时暂停播放', () => {
    render(<TutorialVideo />)
    const pause = vi.fn()
    fireEvent.click(screen.getByRole('button', { name: /观看使用教程/ }))
    const video = document.querySelector('video')
    video.pause = pause

    fireEvent.click(screen.getByRole('button', { name: /观看使用教程/ }))
    expect(pause).toHaveBeenCalled()
    expect(document.querySelector('video')).toBe(null)
  })
})
