// 對位模式左邊的來源影像與中間的主地圖之間的分隔條（使用者 2026-11-22：「來源影像和主地圖視窗的分割比例要可以調整……做個可以拖曳的捲簾」）。
// 比例＝來源影像佔兩個窗格合計寬度的比例；記在個人設定（editSettings.ts 的 georefSplit），下次進對位模式沿用。
// 兩邊都留最少 15%：窄到看不見就找不回分隔條，也點不到控制點。

export const SPLIT_DEFAULT = 0.5
export const SPLIT_MIN = 0.15
export const SPLIT_MAX = 0.85
/** 鍵盤（左右方向鍵）一次調多少 */
export const SPLIT_STEP = 0.05

/** 夾到範圍內、存到 0.1%；不是有限數字回預設 */
export function clampSplit(v: unknown): number {
  if (typeof v !== 'number' || !Number.isFinite(v)) return SPLIT_DEFAULT
  return Math.round(Math.min(SPLIT_MAX, Math.max(SPLIT_MIN, v)) * 1000) / 1000
}

/** 游標的 x 換成比例：left＝來源影像窗格的左緣、right＝主地圖窗格的右緣（螢幕像素） */
export function splitAt(x: number, left: number, right: number): number {
  if (!(right > left)) return SPLIT_DEFAULT
  return clampSplit((x - left) / (right - left))
}

/** 鍵盤調整：ArrowLeft／ArrowRight 一次 5%，Home／End 到最窄／最寬；其他鍵回 null（不處理） */
export function splitByKey(v: number, key: string): number | null {
  if (key === 'ArrowLeft') return clampSplit(v - SPLIT_STEP)
  if (key === 'ArrowRight') return clampSplit(v + SPLIT_STEP)
  if (key === 'Home') return SPLIT_MIN
  if (key === 'End') return SPLIT_MAX
  return null
}
