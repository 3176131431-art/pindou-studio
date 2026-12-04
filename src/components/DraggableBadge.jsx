import { useRef, useState } from 'react'

const DRAG_THRESHOLD = 5

/**
 * 可拖动的浮角标。
 * position 为 null 时由 CSS 决定默认位置;拖动后回调 {x, y} 像素坐标,
 * 由调用方持久化。移动超过阈值才算拖动,否则视为普通点击。
 */
export default function DraggableBadge({ position, onChange, onClick, children, className = '', ariaLabel }) {
  const [dragging, setDragging] = useState(false)
  const dragRef = useRef(null)
  const movedRef = useRef(false)
  const posRef = useRef(position)

  const handlePointerDown = event => {
    if (event.pointerType === 'mouse' && event.button !== 0) return
    const rect = event.currentTarget.getBoundingClientRect()
    dragRef.current = {
      pointerId: event.pointerId,
      startX: event.clientX,
      startY: event.clientY,
      originX: rect.left,
      originY: rect.top,
    }
    movedRef.current = false
    posRef.current = position
    event.currentTarget.setPointerCapture?.(event.pointerId)
  }

  const handlePointerMove = event => {
    const drag = dragRef.current
    if (!drag || drag.pointerId !== event.pointerId) return
    const dx = event.clientX - drag.startX
    const dy = event.clientY - drag.startY
    if (!movedRef.current && Math.hypot(dx, dy) < DRAG_THRESHOLD) return
    if (!movedRef.current) setDragging(true)
    movedRef.current = true

    const element = event.currentTarget
    const maxX = Math.max(0, window.innerWidth - element.offsetWidth)
    const maxY = Math.max(0, window.innerHeight - element.offsetHeight)
    const next = {
      x: Math.min(maxX, Math.max(0, drag.originX + dx)),
      y: Math.min(maxY, Math.max(0, drag.originY + dy)),
    }
    posRef.current = next
    onChange?.(next)
  }

  const finishDrag = event => {
    const drag = dragRef.current
    if (!drag || drag.pointerId !== event.pointerId) return
    dragRef.current = null
    event.currentTarget.releasePointerCapture?.(event.pointerId)
    setDragging(false)
    // 最后一次 pointermove 可能未触发,这里补一次持久化
    if (movedRef.current) onChange?.(posRef.current)
  }

  const handleClick = event => {
    if (movedRef.current) {
      movedRef.current = false
      event.preventDefault()
      return
    }
    onClick?.(event)
  }

  const style = position
    ? { left: position.x, top: position.y, right: 'auto', bottom: 'auto' }
    : undefined

  return (
    <button
      type="button"
      className={`access-badge${dragging ? ' dragging' : ''}${className ? ` ${className}` : ''}`}
      style={style}
      onPointerDown={handlePointerDown}
      onPointerMove={handlePointerMove}
      onPointerUp={finishDrag}
      onPointerCancel={finishDrag}
      onClick={handleClick}
      aria-label={ariaLabel}
    >
      {children}
    </button>
  )
}
