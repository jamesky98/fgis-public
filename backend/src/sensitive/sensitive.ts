// 機敏標記的設定（0117；決策紀錄第 44 條 P2）。規則、權限都在資料庫：
//   分類、圖層、受限欄位要進階管理者（admin.set_type_sensitive／set_layer_sensitive／set_attr_restricted），
//   逐筆要進階編輯者（edit.set_feature_sensitive）；函式以 p_actor 查權限（auth.require_permission），這裡先擋一次只是給清楚的回應。
// 有效值（哪幾筆是機敏）由觸發器維護在 core.feature_sensitive，這裡只讀。
import type pg from 'pg'
import { readAs } from '../sensScope.js'
import { editTx } from '../review/review.js'
import { LAYER_CODE, TYPE_CODE } from '../admin/admin.js'

export type SensitiveKind = 'type' | 'layer' | 'attr'

export type SensitiveSettings = {
  /** 自己設了機敏的分類（細類跟著，不列） */
  types: string[]
  /** 設了機敏的圖層（依主要分類算：同一主要分類的另一層也跟著） */
  layers: string[]
  /** 受限的屬性欄位編號 */
  attrs: number[]
  /** 目前有效機敏的圖徵筆數 */
  features: number
  /** 全部的屬性欄位（欄位定義在 typeCode，細類也有）：後台以搜尋框找 */
  fields: AttrField[]
}
export type AttrField = { id: number; code: string; name: string; typeCode: string; state: 'active' | 'retired' }

export type SensitiveImpact = { features: number; otherLayers: string[] }

/** 一筆圖徵的機敏狀態與原因（編輯頁的屬性面板）；effective＝最後算出來是不是機敏 */
export type NamedCode = { code: string; name: string }
export type FeatureSensitive = { mark: boolean; effective: boolean; types: NamedCode[]; layers: NamedCode[] }

export interface SensitiveRepo {
  settings(): Promise<SensitiveSettings>
  impact(kind: 'type' | 'layer', code: string): Promise<SensitiveImpact>
  set(actor: string, kind: SensitiveKind, code: string, on: boolean): Promise<void>
  /** 沒有這筆回 null */
  feature(id: number, actor?: string): Promise<FeatureSensitive | null>
  /** 回傳改完後的有效值 */
  setFeature(actor: string, id: number, on: boolean): Promise<boolean>
}

export class SensitiveError extends Error {
  constructor(message: string, readonly status: 400 | 403 | 404) {
    super(message)
  }
}

export const SENSITIVE_KINDS: readonly SensitiveKind[] = ['type', 'layer', 'attr']

/** 網址的種類與代碼 → 檢查過的值；不對回錯誤訊息 */
export function parseSensitiveTarget(kind: string, code: string): { kind: SensitiveKind; code: string } | { error: string } {
  if (kind === 'type') return TYPE_CODE.test(code) ? { kind, code } : { error: '分類代碼不正確' }
  if (kind === 'layer') return LAYER_CODE.test(code) ? { kind, code } : { error: '圖層代碼不正確' }
  if (kind === 'attr') return /^[1-9][0-9]{0,8}$/.test(code) ? { kind, code } : { error: '屬性欄位編號不正確' }
  return { error: '機敏設定的種類只能是分類、圖層或屬性欄位' }
}

/** 請求內容的 on（要明確給 true／false：沒帶不能當成關掉） */
export function parseOn(body: unknown): boolean | { error: string } {
  const on = (body as { on?: unknown } | null)?.on
  return typeof on === 'boolean' ? on : { error: '要給 on（true 或 false）' }
}

function toSensitiveError(e: unknown): unknown {
  const err = e as { code?: string; message?: string }
  // 權限不夠：auth.require_permission 以 check_violation 擋（訊息「…只有進階…能改」）
  if (err?.code === '23514' && /只有進階/.test(err.message ?? '')) return new SensitiveError(err.message!, 403)
  if (err?.code === '23514' || err?.code === 'P0001') return new SensitiveError(err.message ?? '資料不符合規則', 400)
  if (err?.code === 'P0002') return new SensitiveError(err.message ?? '找不到', 404)
  return e
}

const REASON: Record<SensitiveKind, [string, string]> = {
  type: ['後台：分類設成機敏', '後台：分類取消機敏'],
  layer: ['後台：圖層設成機敏', '後台：圖層取消機敏'],
  attr: ['後台：屬性欄位設成受限', '後台：屬性欄位取消受限'],
}
const SETTER: Record<SensitiveKind, string> = {
  type: 'SELECT admin.set_type_sensitive($1, $2, $3)',
  layer: 'SELECT admin.set_layer_sensitive($1, $2, $3)',
  attr: 'SELECT admin.set_attr_restricted($1, $2::integer, $3)',
}

export class PgSensitiveRepo implements SensitiveRepo {
  constructor(private readonly pool: pg.Pool) {}

  private async tx<T>(actor: string, reason: string, fn: (c: pg.PoolClient) => Promise<T>): Promise<T> {
    const c = await this.pool.connect()
    try {
      await c.query('BEGIN')
      await c.query(`SELECT core.set_actor($1), set_config('fgis.reason', $2, true)`, [actor, reason])   // 0120
      const r = await fn(c)
      await c.query('COMMIT')
      return r
    } catch (e) {
      await c.query('ROLLBACK').catch(() => {})
      throw toSensitiveError(e)
    } finally {
      c.release()
    }
  }

  async settings(): Promise<SensitiveSettings> {
    const j = (await this.pool.query('SELECT admin.sensitive_settings() AS j')).rows[0].j
    return { types: j.types, layers: j.layers, attrs: j.attrs.map(Number), features: Number(j.features), fields: j.fields }
  }

  async impact(kind: 'type' | 'layer', code: string): Promise<SensitiveImpact> {
    try {
      const j = (await this.pool.query('SELECT admin.sensitive_impact($1, $2) AS j', [kind, code])).rows[0].j
      return { features: Number(j.features), otherLayers: j.otherLayers }
    } catch (e) {
      throw toSensitiveError(e)
    }
  }

  async set(actor: string, kind: SensitiveKind, code: string, on: boolean): Promise<void> {
    await this.tx(actor, REASON[kind][on ? 0 : 1], (c) => c.query(SETTER[kind], [actor, code, on]))
  }

  async feature(id: number, actor?: string): Promise<FeatureSensitive | null> {
    return ((await readAs(this.pool, actor, 'SELECT edit.feature_sensitive($1) AS j', [id])).rows[0]?.j as FeatureSensitive | null) ?? null
  }

  // 逐筆標記是圖徵的修改：經過 editTx（審查開關打開時記成操作、核可後才生效；0139 R4）
  async setFeature(actor: string, id: number, on: boolean): Promise<boolean> {
    return editTx(this.pool, actor, async (c) =>
      (await c.query('SELECT edit.set_feature_sensitive($1, $2, $3) AS j', [actor, id, on])).rows[0].j as boolean,
    { reason: on ? '編輯：標成機敏' : '編輯：取消機敏標記', toError: toSensitiveError })
  }
}
