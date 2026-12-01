// 屬性頁籤第 2 區「分類與形狀」的樹（22-4a 第二步，0063；決策紀錄第 26 條 2026-10-29 方案 C、「a2 的範圍」）：
// 每個分類（主分類在前）一個節點，底下是這個分類允許的形狀種類（點、線、面，各列它的形狀）與屬性欄位。
// 形狀依「有效分類」放（沒設分類的跟著主分類，0054）。這裡只把資料攤平成一列一列（導引線的格子同關係樹），畫面在 ClassShapeTree.vue。
import { locale, t } from '@/shared/i18n'
import type { AttrField, ClassAttrs } from '@/shared/attrs'
import { isSharedShape, sharedOwner, type Shape } from '@/shared/edit/api'
import type { GuideCell } from './relationTree'

export type ShapeKind = 'pt' | 'ln' | 'ar'
/** 表單上的一個分類（還沒存的也算：主分類改了，樹就照新的分類列）。主分類一定有一筆：還沒選時 code 是空字串（那一列放選單） */
export type ClassEntry = { code: string; label: string; isPrimary: boolean }

export type ClassRow = {
  key: string
  level: number
  cells: GuideCell[]
  kind: 'class' | 'group' | 'shape' | 'attrs' | 'field' | 'empty'
  label: string
  note: string
  count: number | null
  expandable: boolean
  open: boolean
  muted: boolean
  /** 分類那一列 */
  cls: ClassEntry | null
  /** 形狀群組、形狀那一列：點、線、面 */
  shapeKind: ShapeKind | null
  /** 形狀那一列：角色的標籤（主點、出入口、區塊、建物面、一般、單線、面） */
  tag: string
  shape: Shape | null
  /** 群組列的「＋」文字；空字串＝沒有 */
  add: string
  /** 欄位那一列 */
  attrClass: ClassAttrs | null
  field: AttrField | null
  /** 形狀那一列：在地圖上點到的就是它（點區塊選到它的地標時，a3） */
  hit: boolean
  /** 形狀那一列：可以在這裡拿掉（地標的區塊，a3；按儲存才生效） */
  removable: boolean
}

export type ClassTreeInput = {
  classes: ClassEntry[]
  /** 分類允許的形狀角色（edit.options 的 roles，0063） */
  roles: (code: string) => string[]
  /** null＝還沒讀到或新增中（不列形狀） */
  shapes: Shape[] | null
  /** 分類屬性（0043）；null＝新增中或還沒讀到 */
  attrs: ClassAttrs[] | null
  /** 主分類各形狀種類的「＋」（依現況，由編輯頁決定，例如地標還沒有區塊時是「＋ 增加區塊」） */
  adds: Partial<Record<ShapeKind, string>>
  closed: ReadonlySet<string>
  /** 新增中：形狀、屬性存檔後才列 */
  isNew: boolean
  /** 在地圖上點到的形狀（a3：點區塊時選它的地標，樹上標出那個區塊） */
  highlight?: number | null
  /** 哪些形狀可以在這裡拿掉（a3：地標的區塊） */
  removable?: (s: Shape) => boolean
}

const KIND_OF_ROLE: Record<string, ShapeKind> = { anchor: 'pt', entrance: 'pt', centerline: 'ln', surface: 'ar', site: 'ar', footprint: 'ar' }
const KIND_NAME: Record<ShapeKind, string> = { pt: t('edit.class.point'), ln: t('edit.class.line'), ar: t('edit.class.face') }

/** 形狀那一列的角色標籤 */
export function shapeTag(s: Shape): string {
  switch (s.role) {
    case 'anchor': return t('edit.class.anchorPoint')
    case 'entrance': return t('edit.class.entrance')
    case 'site': return t('edit.class.block')
    case 'footprint': return t('edit.class.buildingFace')
    case 'centerline': return s.asShape ? t('edit.class.singleLine') : t('edit.class.normal')
    case 'surface': return s.typeCode?.startsWith('WTR') ? t('edit.class.riverFace') : t('edit.class.face2')
    default: return s.roleName
  }
}

/** 形狀那一列的說明：幾塊、多大（面積 m²、長度 m，在 3826 上量） */
/**
 * 共用的面（0088，路口面）：道路底下的只能看，按眼睛換選畫它的那筆（路口）；路口自己的那個註明道路一起連結、不能做形狀操作
 */
export function sharedNote(s: Shape): string {
  const owner = sharedOwner(s)
  if (owner) return t('edit.class.sharedJunctionFaceViewOnly', { id: owner.name ?? `#${owner.id}` })
  if (isSharedShape(s)) return t('edit.class.sharedLinkedRoadsVerticesCan', { n: s.sharedWith!.length })
  return ''
}

export function shapeNote(s: Shape): string {
  const n = (v: number) => v.toLocaleString(locale())
  if (s.kind === 'ar') return [s.parts > 1 ? t('edit.class.parts', { parts: s.parts }) : '', s.size !== null ? `${n(s.size)} m²` : ''].filter(Boolean).join(t('common.sep'))
  if (s.kind === 'ln') return [s.parts > 1 ? t('edit.class.sections', { parts: s.parts }) : '', s.size !== null ? `${n(s.size)} m` : ''].filter(Boolean).join(t('common.sep'))
  return ''
}

type Node = Omit<ClassRow, 'level' | 'cells' | 'expandable' | 'open'> & { kids: Node[] }

function node(key: string, kind: Node['kind'], label: string, opt: Partial<Node> = {}): Node {
  return { key, kind, label, note: '', count: null, muted: false, cls: null, shapeKind: null, tag: '', shape: null, add: '',
    attrClass: null, field: null, hit: false, removable: false, kids: [], ...opt }
}

export function classRows(input: ClassTreeInput): ClassRow[] {
  const codes = new Set(input.classes.map((c) => c.code))
  // 形狀放在它的有效分類底下：自己設了分類而且表單上還有那個分類的照它；其餘跟著主分類
  const shapesOf = (c: ClassEntry): Shape[] => (input.shapes ?? []).filter((s) =>
    s.ownType && s.typeCode && codes.has(s.typeCode) ? s.typeCode === c.code : c.isPrimary)
  const roots = input.classes.map((c) => {
    if (!c.code) return node('none', 'class', t('edit.class.primaryCategory'), { cls: c, kids: [node('none:hint', 'empty', t('edit.class.choosePrimaryCategoryFirstPossible'), { muted: true })] })
    const mine = shapesOf(c)
    const allowed = new Set(input.roles(c.code).map((r) => KIND_OF_ROLE[r]).filter(Boolean))
    for (const s of mine) allowed.add(s.kind)   // 資料裡已經有的種類照樣列（分類改了、規則改了的舊資料）
    const groups = (['pt', 'ln', 'ar'] as ShapeKind[]).filter((k) => allowed.has(k)).map((k) => {
      const list = mine.filter((s) => s.kind === k)
      return node(`${c.code}:${k}`, 'group', KIND_NAME[k], {
        shapeKind: k, count: input.isNew || input.shapes === null ? null : list.length,
        note: input.isNew ? t('edit.class.listedAfterSaving') : input.shapes === null ? '' : list.length ? '' : t('edit.class.noneYet'),
        add: c.isPrimary && !input.isNew ? input.adds[k] ?? '' : '',
        kids: list.map((s) => node(`${c.code}:${k}:${s.geomId}`, 'shape', `#${s.geomId}`, {
          shapeKind: k, tag: shapeTag(s), shape: s, note: [input.highlight === s.geomId ? t('edit.class.clicked') : '', shapeNote(s), sharedNote(s)].filter(Boolean).join(t('common.sep')),
          hit: input.highlight === s.geomId, removable: input.removable?.(s) ?? false })),
      })
    })
    const ac = input.attrs?.find((a) => a.typeCode === c.code) ?? null
    const fields = ac?.fields ?? []
    const attrs = fields.length
      ? node(`${c.code}:attrs`, 'attrs', t('filter.attrs'), { count: fields.length,
          kids: fields.map((f) => node(`${c.code}:f${f.id}`, 'field', f.name, { attrClass: ac, field: f })) })
      : node(`${c.code}:attrs`, 'attrs', t('filter.attrs'), { muted: true,
          note: input.isNew ? t('edit.class.appearsAfterSaving') : input.attrs === null ? '' : ac ? t('edit.class.categoryHasNoAttributeFields') : t('edit.class.categoryChangedAppearsAfterSaving') })
    return node(c.code, 'class', c.isPrimary ? t('edit.class.primaryCategory') : t('edit.class.secondaryCategory'), { cls: c, kids: [...groups, attrs] })
  })

  const rows: ClassRow[] = []
  const walk = (n: Node, depth: number, more: boolean[]) => {
    const open = !input.closed.has(n.key)
    const cells: GuideCell[] = []
    for (let d = 1; d < depth; d++) cells.push({ v: more[d - 1] ? 'full' : 'none', h: false })
    if (depth > 0) cells.push({ v: more[depth - 1] ? 'full' : 'half', h: true })
    const { kids, ...rest } = n
    rows.push({ ...rest, level: depth + 1, cells, expandable: kids.length > 0, open })
    if (open) kids.forEach((k, i) => walk(k, depth + 1, [...more, i < kids.length - 1]))
  }
  roots.forEach((r) => walk(r, 0, []))
  return rows
}
