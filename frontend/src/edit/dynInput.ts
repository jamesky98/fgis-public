// 移動、複製時游標旁的輸入框（使用者 2026-11-24：「仿照 AutoCAD 操作模式，在游標附近顯示一個輸入框，支援輸入並解析 x,y 的方式」）。
// 照 AutoCAD 的動態輸入：點基準點時打的是絕對坐標；點目的點時打的預設是相對（位移），# 開頭是絕對、@ 開頭也是相對；
// 只打一個數字＝沿著基準點到游標的方向走那麼遠（AutoCAD 的直接距離輸入）。坐標一律是 TWD97 TM2（公尺）。
import { t } from '@/shared/i18n'

export type DynStage = 'base' | 'dest'
export type DynResult =
  | { kind: 'abs'; x: number; y: number }
  | { kind: 'rel'; dx: number; dy: number }
  | { kind: 'dist'; d: number }
  | { error: string }

const NUM = /^[-+]?(\d+\.?\d*|\.\d+)$/

/** 解析輸入的文字（全形的逗號、數字、空白也收） */
export function parseDynInput(raw: string, stage: DynStage): DynResult {
  const s = raw
    .replace(/[０-９]/g, (c) => String.fromCharCode(c.charCodeAt(0) - 0xfee0))
    .replace(/[，、]/g, ',').replace(/．/g, '.').replace(/－/g, '-').replace(/＠/g, '@').replace(/＃/g, '#')
    .replace(/\s+/g, '')
  if (!s) return { error: t('edit.dyn.empty') }
  let mode: 'abs' | 'rel' | null = null
  let body = s
  if (body[0] === '@' || body[0] === '#') {
    mode = body[0] === '@' ? 'rel' : 'abs'
    body = body.slice(1)
  }
  const parts = body.split(',')
  if (parts.length === 1) {
    if (mode || !NUM.test(parts[0])) return { error: t('edit.dyn.format') }
    if (stage === 'base') return { error: t('edit.dyn.baseNeedsXY') }
    const d = Number(parts[0])
    return d ? { kind: 'dist', d } : { error: t('edit.dyn.zero') }
  }
  if (parts.length !== 2 || !parts.every((p) => NUM.test(p))) return { error: t('edit.dyn.format') }
  const [a, b] = parts.map(Number)
  if (stage === 'base') {
    if (mode === 'rel') return { error: t('edit.dyn.baseNoRelative') }
    return { kind: 'abs', x: a, y: b }
  }
  return mode === 'abs' ? { kind: 'abs', x: a, y: b } : { kind: 'rel', dx: a, dy: b }
}

/** 游標旁輸入框開始打字的按鍵（數字、正負號、小數點、逗號、@、#） */
export const DYN_START = /^[0-9.,@#+-]$/
