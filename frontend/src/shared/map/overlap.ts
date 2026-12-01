// 圖面點選疊著好幾個圖徵時（開發期程第 12 項；使用者 2026-11-01 決定）：點下去照舊選最上層；疊著兩筆以上時，
// 在點的位置旁邊列出全部，滑過即時畫外框（outline.ts），點清單換選那一筆。瀏覽頁、編輯頁都用。
// 同一筆圖徵只列一次（使用者選）：地標點與它的區塊、河川的線與河道面、跨圖磚切開的同一棟，取最上層的那個形狀
import { t } from '@/shared/i18n'
import { fetchOutline, type Outline } from './outline'

/**
 * 點選清單上的名稱（0107；決策紀錄第 40 條）：英文介面先用英文名稱（圖磚的 label_en、name_en），其他語言先用主要名稱（label、name），
 * 都沒有就用另一種
 */
export function featureName(p: Record<string, unknown>, english: boolean): string | null {
  const ok = (v: unknown): v is string => typeof v === 'string' && v !== ''
  const order = english ? [p.label_en, p.name_en, p.label, p.name] : [p.label, p.name, p.label_en, p.name_en]
  return (order.find(ok) as string | undefined) ?? null
}

export type OverlapItem<T> = {
  /** 清單的鍵：有圖徵 id 時 f＋id，沒有時用點到的順序 */
  key: string
  featureId: number | null
  /** 名稱（沒有時「（沒有名稱）」） */
  title: string
  /** 圖層與編號 */
  sub: string
  /** 選這一筆時交給原本點選流程的東西（瀏覽頁的 PickedFeature、編輯頁的 OpenLayers Feature） */
  pick: T
}

export type OverlapRules<T> = {
  /** 圖徵 id；同一個 id 只列一次 */
  featureId(c: T): number | null
  /** 疊放順序（小的在上面）；負數＝不能選，不列 */
  rank(c: T): number
  name(c: T): string | null | undefined
  layerName(c: T): string
}

/** 點到的候選 → 清單：依疊放順序（同一層照點到的順序），同一筆只留最上層那一個；第一筆就是「照舊選最上層」的那一筆 */
export function overlapItems<T>(cands: readonly T[], rules: OverlapRules<T>): OverlapItem<T>[] {
  const ranked = cands
    .map((c, i) => ({ c, i, r: rules.rank(c) }))
    .filter((x) => x.r >= 0)
    .sort((a, b) => a.r - b.r || a.i - b.i)
  const seen = new Set<number>()
  const out: OverlapItem<T>[] = []
  for (const { c, i } of ranked) {
    const raw = rules.featureId(c)
    const id = raw !== null && Number.isFinite(raw) ? raw : null
    if (id !== null) {
      if (seen.has(id)) continue
      seen.add(id)
    }
    const name = rules.name(c)?.trim()
    out.push({
      key: id !== null ? `f${id}` : `i${i}`,
      featureId: id,
      title: name || t('common.noName'),
      sub: id !== null ? `${rules.layerName(c)}${t('common.sep')}#${id}` : rules.layerName(c),
      pick: c,
    })
  }
  return out
}

/** 共用形狀的另一筆（0088）：清單上要怎麼列、選它時交給點選流程的東西 */
export type SharerItem<T> = { featureId: number; title: string | null; sub: string; pick: T }

/**
 * 共用的形狀（0088，路口面 → 連結它的道路；使用者 2026-11-11「重疊清單也列出連結它的道路」）：
 * 插在那一筆後面；已經在清單上的同一筆不重複列。第一筆（照舊選最上層的那一筆）不變
 */
export function withSharers<T>(items: readonly OverlapItem<T>[], sharersOf: (it: OverlapItem<T>) => SharerItem<T>[]): OverlapItem<T>[] {
  const seen = new Set(items.map((i) => i.featureId).filter((id): id is number => id !== null))
  const out: OverlapItem<T>[] = []
  for (const it of items) {
    out.push(it)
    for (const s of sharersOf(it)) {
      if (seen.has(s.featureId)) continue
      seen.add(s.featureId)
      out.push({ key: `f${s.featureId}`, featureId: s.featureId, title: s.title?.trim() || t('common.noName'), sub: s.sub, pick: s.pick })
    }
  }
  return out
}

/** 清單滑過時取外框：同一筆只向後端取一次（清單開著的這段時間）；取不到（地圖上看不到、網路錯誤）回 null */
export function outlineCache(fetcher: (id: number) => Promise<Outline | null> = fetchOutline) {
  const m = new Map<number, Promise<Outline | null>>()
  return {
    get(id: number): Promise<Outline | null> {
      let p = m.get(id)
      if (!p) {
        p = fetcher(id).catch(() => null)
        m.set(id, p)
      }
      return p
    },
    clear: () => m.clear(),
  }
}
