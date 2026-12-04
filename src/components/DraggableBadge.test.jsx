import { describe, it, expect, vi, afterEach } from 'vitest'
import { render, screen, fireEvent, cleanup } from '@testing-library/react'
import DraggableBadge from './DraggableBadge'

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
})

const badge = () => screen.getByRole('button', { name: '剩余时长' })

const mockRect = () => {
  vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue({
    left: 16, top: 120, right: 116, bottom: 150, width: 100, height: 30,
    x: 16, y: 120, toJSON: () => {},
  })
}

const drag = (element, fromX, fromY, toX, toY) => {
  fireEvent.pointerDown(element, { pointerId: 1, pointerType: 'mouse', button: 0, clientX: fromX, clientY: fromY })
  fireEvent.pointerMove(element, { pointerId: 1, pointerType: 'mouse', clientX: toX, clientY: toY })
  fireEvent.pointerUp(element, { pointerId: 1, pointerType: 'mouse', clientX: toX, clientY: toY })
}

describe('DraggableBadge 可拖动角标', () => {
  it('无保存位置时由 CSS 决定默认位置', () => {
    render(<DraggableBadge ariaLabel="剩余时长">7天</DraggableBadge>)
    expect(badge().style.left).toBe('')
    expect(badge().style.top).toBe('')
  })

  it('有保存位置时应用绝对坐标', () => {
    render(<DraggableBadge ariaLabel="剩余时长" position={{ x: 200, y: 300 }}>7天</DraggableBadge>)
    expect(badge().style.left).toBe('200px')
    expect(badge().style.top).toBe('300px')
  })

  it('拖动后按位移更新位置', () => {
    mockRect()
    const onChange = vi.fn()
    render(<DraggableBadge ariaLabel="剩余时长" onChange={onChange}>7天</DraggableBadge>)
    drag(badge(), 20, 125, 120, 225)
    const last = onChange.mock.calls.at(-1)[0]
    expect(last).toEqual({ x: 116, y: 220 })
  })

  it('拖出视口时把位置钳制在边界内', () => {
    mockRect()
    const onChange = vi.fn()
    render(<DraggableBadge ariaLabel="剩余时长" onChange={onChange}>7天</DraggableBadge>)
    drag(badge(), 20, 125, 5000, 5000)
    const last = onChange.mock.calls.at(-1)[0]
    expect(last.x).toBeLessThanOrEqual(window.innerWidth)
    expect(last.y).toBeLessThanOrEqual(window.innerHeight)
    expect(last.x).toBeGreaterThanOrEqual(0)
    expect(last.y).toBeGreaterThanOrEqual(0)
  })

  it('未拖动的点击正常打开详情', () => {
    const onClick = vi.fn()
    render(<DraggableBadge ariaLabel="剩余时长" onClick={onClick}>7天</DraggableBadge>)
    fireEvent.click(badge())
    expect(onClick).toHaveBeenCalledTimes(1)
  })

  it('拖动后松手不误触详情弹窗', () => {
    mockRect()
    const onClick = vi.fn()
    render(<DraggableBadge ariaLabel="剩余时长" onClick={onClick}>7天</DraggableBadge>)
    drag(badge(), 20, 125, 120, 225)
    fireEvent.click(badge())
    expect(onClick).not.toHaveBeenCalled()
  })
})
