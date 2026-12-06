import { useState } from 'react'
import { useTranslation } from 'react-i18next'
import './TutorialVideo.css'
import './TutorialGuide.css'

/**
 * 卡密门禁的「图文教程」折叠区。
 * 用内联 SVG 画步骤示意图,不额外加载图片,不依赖视频是否上传成功。
 */
const STEP_ART = {
  card: (
    <svg viewBox="0 0 240 140" xmlns="http://www.w3.org/2000/svg" aria-hidden="true">
      <rect width="240" height="140" rx="12" fill="#FFF7E6" />
      <rect x="24" y="34" width="126" height="74" rx="9" fill="#FFFFFF" stroke="#F5A623" strokeWidth="2" />
      <path d="M96 34v74" stroke="#F5A623" strokeWidth="2" strokeDasharray="5 4" />
      <rect x="36" y="56" width="48" height="8" rx="4" fill="#F5A623" opacity="0.45" />
      <text x="36" y="88" fontSize="16" fontWeight="700" fill="#E08A00">PD-••••</text>
      <rect x="166" y="46" width="48" height="48" rx="10" fill="#FFE0B2" stroke="#F5A623" strokeWidth="2" />
      <rect x="178" y="60" width="24" height="18" rx="3" fill="#FFFFFF" stroke="#E08A00" strokeWidth="1.5" />
      <rect x="184" y="54" width="24" height="18" rx="3" fill="#FFFFFF" stroke="#E08A00" strokeWidth="1.5" />
    </svg>
  ),
  redeem: (
    <svg viewBox="0 0 240 140" xmlns="http://www.w3.org/2000/svg" aria-hidden="true">
      <rect width="240" height="140" rx="12" fill="#EAF3FF" />
      <rect x="20" y="48" width="118" height="44" rx="9" fill="#FFFFFF" stroke="#90A4AE" strokeWidth="2" />
      <text x="32" y="76" fontSize="15" fontWeight="700" fill="#546E7A">PD-••••</text>
      <path d="M148 70h26" stroke="#1976D2" strokeWidth="3" strokeLinecap="round" />
      <polygon points="170,64 180,70 170,76" fill="#1976D2" />
      <circle cx="204" cy="70" r="22" fill="#1976D2" />
      <path d="M194 70l7 7 13-15" stroke="#FFFFFF" strokeWidth="4" fill="none" strokeLinecap="round" strokeLinejoin="round" />
    </svg>
  ),
  upload: (
    <svg viewBox="0 0 240 140" xmlns="http://www.w3.org/2000/svg" aria-hidden="true">
      <rect width="240" height="140" rx="12" fill="#F1F8E9" />
      <rect x="20" y="30" width="74" height="80" rx="8" fill="#FFFFFF" stroke="#9E9E9E" strokeWidth="2" />
      <circle cx="43" cy="52" r="7" fill="#FFCA28" />
      <path d="M26 101l22-25 15 15 12-11 15 21z" fill="#81C784" />
      <path d="M104 70h24" stroke="#43A047" strokeWidth="3" strokeLinecap="round" />
      <polygon points="124,64 134,70 124,76" fill="#43A047" />
      {Array.from({ length: 4 }).map((_, row) =>
        Array.from({ length: 5 }).map((_, col) => (
          <rect
            key={`${row}-${col}`}
            x={146 + col * 15}
            y={42 + row * 15}
            width="13"
            height="13"
            rx="2"
            fill={['#EF9A9A', '#90CAF9', '#A5D6A7', '#FFE082', '#CE93D8'][(row + col) % 5]}
          />
        ))
      )}
    </svg>
  ),
  export: (
    <svg viewBox="0 0 240 140" xmlns="http://www.w3.org/2000/svg" aria-hidden="true">
      <rect width="240" height="140" rx="12" fill="#F3E5F5" />
      <rect x="26" y="22" width="80" height="80" rx="7" fill="#FFFFFF" stroke="#9575CD" strokeWidth="2" />
      {Array.from({ length: 4 }).map((_, row) =>
        Array.from({ length: 4 }).map((_, col) => (
          <rect
            key={`${row}-${col}`}
            x={34 + col * 17}
            y={30 + row * 17}
            width="14"
            height="14"
            rx="2"
            fill={['#EF9A9A', '#90CAF9', '#A5D6A7', '#FFE082'][(row + col) % 4]}
          />
        ))
      )}
      <path d="M136 36v50" stroke="#7E57C2" strokeWidth="3" strokeLinecap="round" />
      <polygon points="129,80 143,80 136,92" fill="#7E57C2" />
      <rect x="120" y="98" width="32" height="8" rx="4" fill="#7E57C2" opacity="0.35" />
      <rect x="164" y="98" width="32" height="8" rx="4" fill="#7E57C2" opacity="0.35" />
    </svg>
  ),
  clock: (
    <svg viewBox="0 0 240 140" xmlns="http://www.w3.org/2000/svg" aria-hidden="true">
      <rect width="240" height="140" rx="12" fill="#E0F2F1" />
      <circle cx="76" cy="70" r="40" fill="#FFFFFF" stroke="#26A69A" strokeWidth="3" />
      <path d="M76 70V46M76 70l18 11" stroke="#26A69A" strokeWidth="4" strokeLinecap="round" fill="none" />
      <circle cx="76" cy="70" r="4" fill="#26A69A" />
      <rect x="136" y="50" width="66" height="40" rx="14" fill="#FFFFFF" stroke="#26A69A" strokeWidth="2" />
      <text x="169" y="76" textAnchor="middle" fontSize="17" fontWeight="700" fill="#00897B">12d</text>
      <circle cx="212" cy="36" r="12" fill="#26A69A" />
      <path d="M212 30v12M206 36h12" stroke="#FFFFFF" strokeWidth="2.5" strokeLinecap="round" />
    </svg>
  ),
}

const STEPS = [
  { art: 'card', titleKey: 'guideStep1Title', textKey: 'guideStep1Text' },
  { art: 'redeem', titleKey: 'guideStep2Title', textKey: 'guideStep2Text' },
  { art: 'upload', titleKey: 'guideStep3Title', textKey: 'guideStep3Text' },
  { art: 'export', titleKey: 'guideStep4Title', textKey: 'guideStep4Text' },
  { art: 'clock', titleKey: 'guideStep5Title', textKey: 'guideStep5Text' },
]

export default function TutorialGuide() {
  const { t } = useTranslation()
  const [open, setOpen] = useState(false)

  return (
    <div className="tutorial-video guide-wrap">
      <button
        type="button"
        className="tutorial-toggle"
        onClick={() => setOpen(prev => !prev)}
        aria-expanded={open}
        aria-controls="tutorial-guide-panel"
      >
        <span className={`tutorial-chevron ${open ? 'is-open' : ''}`} aria-hidden="true">▸</span>
        <span>{t('accessGate.guideToggle')}</span>
      </button>

      {open && (
        <div id="tutorial-guide-panel" className="tutorial-panel">
          <ol className="guide-steps">
            {STEPS.map((step, index) => (
              <li className="guide-step" key={step.art}>
                <span className="guide-step-num" aria-hidden="true">{index + 1}</span>
                <div className="guide-step-art">{STEP_ART[step.art]}</div>
                <div className="guide-step-body">
                  <h4>{t(`accessGate.${step.titleKey}`)}</h4>
                  <p>{t(`accessGate.${step.textKey}`)}</p>
                </div>
              </li>
            ))}
          </ol>
        </div>
      )}
    </div>
  )
}
