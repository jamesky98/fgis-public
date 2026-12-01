// 屬性頁籤第 3 區「關係」樹（22-4a 第一步，0061；決策紀錄第 26 條 2026-10-29「22-4 的分期與屬性頁籤的『關係』樹」）：
// 這一筆是根，底下是坐落於（地標）／坐落在這棟的（建物）、歸屬於、底下的、歷史四個群組。
// 這裡只把資料攤平成一列一列（含點虛線導引線的格子），畫面在 RelationTree.vue；規則在資料庫（edit.feature_relations 等）。
import { dbName, t } from '@/shared/i18n'
import type { RelationItem, Relations } from '@/shared/edit/api'

export type GroupKey = 'located' | 'occupants' | 'parents' | 'children' | 'history'
export type RowIcon = 'self' | 'folder' | 'landmark' | 'building' | 'water' | 'other' | 'history' | 'none'

/** 一格導引線：v＝直線（top 到 bottom 或只到一半）、h＝橫線 */
export type GuideCell = { v: 'none' | 'full' | 'half'; h: boolean }

export type TreeRow = {
  key: string
  level: number
  cells: GuideCell[]
  kind: 'root' | 'group' | 'item' | 'empty'
  group: GroupKey | null
  icon: RowIcon
  label: string
  note: string
  count: number | null
  /** 有下層、可以收合 */
  expandable: boolean
  open: boolean
  /** 灰色（歷史、已結束、待解除） */
  muted: boolean
  /** 待解除（存檔時才生效）：畫刪除線 */
  pendingUnlink: boolean
  item: RelationItem | null
  /** 群組列的「＋」說明；空字串＝沒有 */
  addHint: string
  /** 群組列的文字按鈕（標為重複…、取消重複…）；空字串＝沒有 */
  action: string
  canShow: boolean
  canUnlink: boolean
  unlinkHint: string
}

/** 地標的坐落於（還沒存的表單狀態）：坐落於誰、還是以區塊為範圍（區塊與坐落於只能擇一，0046） */
export type LocatedState = { mode: 'none' | 'located_in' | 'site' | 'footprint'; buildingId: number | null; buildingName: string }

export type TreeInput = {
  relations: Relations
  /** 地標才有：表單上的坐落於（存檔前改了就照表單） */
  located: LocatedState | null
  /** 建物：待解除的住戶（地標 id） */
  pendingUnlink: ReadonlySet<number>
  /** 收起來的群組 */
  closed: ReadonlySet<string>
}

const HISTORY_LABEL: Record<string, { out: string; in: string }> = {
  successor_of: { out: t('edit.relation.continues'), in: t('edit.relation.continued') },
  split_from: { out: t('edit.relation.split'), in: t('edit.relation.splitOff') },
  merged_into: { out: t('edit.relation.mergedInto'), in: t('edit.relation.merged') },
  duplicate_of: { out: t('edit.relation.duplicate'), in: t('edit.relation.markedDuplicates') },
  // 0062：已結束的 Group（單位歇業時自動結束、手動解除）
  grouped_in: { out: t('edit.relation.belonged'), in: t('edit.relation.wasBelow') },
}

function iconOf(it: RelationItem): RowIcon {
  return it.kind === 'landmark' || it.kind === 'building' || it.kind === 'water' ? it.kind : 'other'
}

/** 一個對象那一列的說明：分類、狀態不是使用中時加上狀態 */
function noteOf(it: RelationItem): string {
  return [dbName('types', it.typeCode, it.typeName), it.status !== 'active' ? dbName('statuses', it.status, it.statusName) ?? it.status : null]
    .filter(Boolean).join(t('common.sep'))
}

type Node = Omit<TreeRow, 'level' | 'cells' | 'expandable' | 'open'> & { kids: Node[] }

function node(key: string, kind: Node['kind'], label: string, opt: Partial<Node> = {}): Node {
  return { key, kind, label, group: null, icon: 'none', note: '', count: null, muted: false, pendingUnlink: false, item: null,
    addHint: '', action: '', canShow: false, canUnlink: false, unlinkHint: '', kids: [], ...opt }
}

export function relationRows(input: TreeInput): TreeRow[] {
  const r = input.relations
  const self = r.self
  const item = (g: GroupKey, it: RelationItem, opt: Partial<Node> = {}): Node =>
    node(`${g}:${it.relId ?? it.id}`, 'item', it.name ?? `#${it.id}`, { group: g, icon: iconOf(it), note: noteOf(it), item: it, canShow: true, ...opt })
  const groups: Node[] = []
  if (self.kind === 'landmark' && input.located) {
    const l = input.located
    const kids = l.mode === 'located_in' && l.buildingId !== null
      ? [node('located:b', 'item', l.buildingName || t('edit.relation.building', { buildingId: l.buildingId }), {
          group: 'located', icon: 'building', canShow: true, canUnlink: true, unlinkHint: t('edit.relation.removeNoLongerLocatedBuilding'),
          item: { id: l.buildingId, name: l.buildingName || null, status: 'active', statusName: null, version: 0, typeCode: null, typeName: null, kind: 'building' } })]
      : []
    groups.push(node('located', 'group', t('edit.relation.located'), {
      group: 'located', icon: 'folder', count: kids.length, kids,
      note: l.mode === 'site' ? t('edit.relation.usesBlockExtentBlockLocated') : t('edit.relation.spaceWhichBuilding'),
      addHint: l.mode === 'site' ? '' : kids.length ? t('edit.relation.chooseAnotherBuildingOnlyOne') : t('edit.relation.chooseBuildingOnlyOne'),
    }))
  }
  if (self.kind === 'building') {
    const kids = r.occupants.map((it) => {
      const p = input.pendingUnlink.has(it.id)
      return item('occupants', it, { canUnlink: !p, pendingUnlink: p, muted: p,
        note: p ? t('edit.relation.removedSavedTogetherWhenYou') : noteOf(it), unlinkHint: t('edit.relation.removeFeatureNoLongerLocated') })
    })
    groups.push(node('occupants', 'group', t('edit.relation.locatedBuilding'), { group: 'occupants', icon: 'folder', count: kids.length, kids,
      note: t('edit.relation.addLandmarkChooseBuildingLandmark') }))
  }
  groups.push(node('parents', 'group', t('edit.relation.belongs'), { group: 'parents', icon: 'folder', count: r.parents.length,
    note: t('edit.relation.groupParentFeatures'), addHint: t('edit.relation.addParentFeatureClickMap'), action: t('edit.relation.addParentWithoutShape'),   // 0070：台灣大道、組織這類沒有幾何的
    kids: r.parents.map((it) => item('parents', it, { canUnlink: true, unlinkHint: t('edit.relation.removeFeatureNoLongerBelongs') })) }))
  groups.push(node('children', 'group', t('edit.relation.below'), { group: 'children', icon: 'folder', count: r.children.length,
    note: t('edit.relation.childFeaturesAppear2Levels'), addHint: t('edit.relation.addChildFeatureClickMap'),
    kids: r.children.map((it) => item('children', it, { canUnlink: true, unlinkHint: t('edit.relation.removeNoLongerBelongsFeature') })) }))
  groups.push(node('history', 'group', t('edit.relation.history'), { group: 'history', icon: 'folder', count: r.history.length, muted: true,
    note: t('edit.relation.continuesSplitMergedIntoDuplicate'), action: self.status === 'duplicate' ? t('edit.relation.undoDuplicate') : t('edit.relation.markDuplicate'),
    kids: r.history.map((it) => {
      const lb = HISTORY_LABEL[it.relType ?? '']?.[it.dir ?? 'out'] ?? it.relType ?? ''
      return item('history', it, { icon: 'history', muted: true, label: t('common.labeled', { label: lb, text: it.name ?? `#${it.id}` }),
        note: [noteOf(it), it.validFrom ? t('edit.relation.from', { validFrom: it.validFrom }) : '', it.validTo ? t('edit.relation.until', { validTo: it.validTo }) : ''].filter(Boolean).join(t('common.sep')) })
    }) }))
  const root = node('self', 'root', self.name ?? `#${self.id}`, { icon: 'self', note: t('edit.relation.feature', { typeName: dbName('types', self.typeCode, self.typeName) ?? '' }), kids: groups })

  const rows: TreeRow[] = []
  const walk = (n: Node, depth: number, more: boolean[]) => {
    // 沒有內容的群組：放一列「沒有」
    const kids = n.kids.length ? n.kids : n.kind === 'group' ? [node(`${n.key}:none`, 'empty', t('edit.georef.none'), { muted: true })] : []
    const open = !input.closed.has(n.key)
    const cells: GuideCell[] = []
    for (let d = 1; d < depth; d++) cells.push({ v: more[d - 1] ? 'full' : 'none', h: false })
    if (depth > 0) cells.push({ v: more[depth - 1] ? 'full' : 'half', h: true })
    const { kids: _k, ...rest } = n
    rows.push({ ...rest, level: depth + 1, cells, expandable: n.kids.length > 0, open })
    if (open || !n.kids.length) kids.forEach((k, i) => walk(k, depth + 1, [...more, i < kids.length - 1]))
  }
  walk(root, 0, [])
  return rows
}
