import { useRef, useState } from 'react'
import { useTranslation } from 'react-i18next'
import './TutorialVideo.css'

/**
 * 卡密门禁上的「观看教程」折叠区。
 *
 * 视频文件放在 public/tutorial.mp4 (线上地址 /tutorial.mp4)。
 * 可用 VITE_TUTORIAL_VIDEO_URL 覆盖为其他地址(如外链或改名)。
 * 文件缺失时显示友好提示,不影响卡密输入。
 */
const VIDEO_URL = import.meta.env.VITE_TUTORIAL_VIDEO_URL || '/tutorial.mp4'

export default function TutorialVideo() {
  const { t } = useTranslation()
  const [open, setOpen] = useState(false)
  const [status, setStatus] = useState('idle') // idle | ready | missing
  const videoRef = useRef(null)

  const toggle = () => {
    setOpen(prev => {
      const next = !prev
      if (!next && videoRef.current) {
        // 收起时暂停,避免关掉后仍在后台播放声音
        videoRef.current.pause?.()
      }
      return next
    })
  }

  const handleLoaded = () => setStatus('ready')
  const handleError = () => setStatus('missing')

  return (
    <div className="tutorial-video">
      <button
        type="button"
        className="tutorial-toggle"
        onClick={toggle}
        aria-expanded={open}
        aria-controls="tutorial-video-panel"
      >
        <span className={`tutorial-chevron ${open ? 'is-open' : ''}`} aria-hidden="true">▸</span>
        <span>{t('accessGate.tutorialToggle')}</span>
      </button>

      {open && (
        <div id="tutorial-video-panel" className="tutorial-panel">
          {status !== 'missing' && (
            <video
              ref={videoRef}
              className="tutorial-player"
              src={VIDEO_URL}
              controls
              preload="metadata"
              playsInline
              onLoadedMetadata={handleLoaded}
              onError={handleError}
            />
          )}
          {status === 'missing' && (
            <p className="tutorial-missing">{t('accessGate.tutorialMissing')}</p>
          )}
        </div>
      )}
    </div>
  )
}
