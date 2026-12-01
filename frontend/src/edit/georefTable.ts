// 控制點表的計算（開發期程第 4 項 3b；決策紀錄第 35 條 2026-11-05 補充「介面」）：哪些點參與、用哪個方法、殘差、偏離（最小中位數法）、翻摺、
// 表格上方的說明文字。不碰瀏覽器；畫面在 GeorefPanel.vue，狀態在 georefSession.ts。
import { t } from '@/shared/i18n'
import { effectiveMethod, fitTransform, foldCheck, GeorefError, METHOD_NAMES, MIN_POINTS, orientationSign, residuals, toPlane, trendDeviation, TREND_MIN_POINTS, type FoldResult, type GcpMethod, type Pt, type Transform } from './georef'
import { cross, DuplicateSourceError, fitPwAffine, type Box, type Tri } from './pwaffine'

/** 下拉選單的方法：TPS 等，影像帶坐標時另有「檔案坐標」（不用控制點）；向量檔是分段仿射（3c2） */
export type AlignMethod = GcpMethod | 'file' | 'pwaffine'
/** 方法的名稱（訊息、執行對位的對話窗用） */
export const methodName = (m: AlignMethod): string => (m === 'file' ? t('edit.georef.fileCoordinates') : m === 'pwaffine' ? t('edit.georef.piecewiseAffine') : METHOD_NAMES[m])
/** 向量檔的方法選單：目前只有分段仿射（使用者 2026-11-05：保留下拉選單，之後加方法不改版面） */
export const VECTOR_METHOD_OPTIONS: { value: AlignMethod; label: string }[] = [
  { value: 'pwaffine', label: t('edit.georef.piecewiseAffineZeroResidualsControl') },
]
export const ALIGN_METHOD_OPTIONS: { value: AlignMethod; label: string }[] = [
  { value: 'tps', label: t('edit.georef.tpsThinPlateSplineDefault') },
  { value: 'affine', label: t('edit.georef.affine') },
  { value: 'helmert', label: t('edit.georef.similarityHelmert') },
  { value: 'projective', label: t('edit.georef.projective') },
  { value: 'file', label: t('edit.georef.fileCoordinatesImageSOwn') },
]

/**
 * 一個控制點：目標是 EPSG:3826（目標還沒點的是 null）。來源：影像是 GDAL 像素坐標（col＝欄、row＝列，y 向下）；
 * 向量檔（3c2）是平面坐標（col＝x、row＝y，y 向上；本地坐標或讀入時轉成的 3826）。欄位名稱沿用影像的，交換檔與系統的格式不用分兩套
 */
export type Gcp = {
  no: number
  col: number
  row: number
  x: number | null
  y: number | null
  enabled: boolean
  /** 來源（交換檔的 from）：在影像上點的或手動輸入 */
  srcFrom: 'image' | 'input'
  dstFrom: 'map' | 'input'
  /** 備註（交換檔與系統都存；畫面還沒有欄位） */
  note?: string
}
export const isComplete = (g: Gcp): g is Gcp & { x: number; y: number } => g.x !== null && g.y !== null

type T = Pick<Transform, 'forward' | 'inverse'>
export type Analysis = {
  /** 參與計算的點（啟用、兩端都有） */
  used: number[]
  transform: T | null
  /** 實際用的方法（點數不夠時退回的）；沒有轉換是 null */
  methodUsed: AlignMethod | null
  error: string | null
  res: Record<number, number | null>
  /** 偏離整體趨勢多少（最小中位數法，georef.ts 的 trendDeviation） */
  dev: Record<number, number | null>
  /** 偏離超過門檻的點號 */
  over: number[]
  fold: FoldResult | null
  /** 翻摺附近的兩個點號（錯誤訊息用） */
  foldNear: number[]
  countText: string
  devNote: string
  foldNote: string
  /** 向量檔的三角網（畫三角網、虛擬控制點用）；影像沒有 */
  mesh?: Mesh | null
  /** 側邊欄「錯誤點檢查」的彙整（使用者 2026-11-22 的版面：點數、偏離、翻摺各一行，最下面一行是方法要注意的地方） */
  summary: CheckSummary
}

/** ok：沒問題（綠勾）；warn：有問題（橘色，算進問題數）；wait：還不能判斷（點數不夠、還沒有轉換，灰色） */
export type CheckState = 'ok' | 'warn' | 'wait'
export type CheckLine = { state: CheckState; text: string }
export type CheckSummary = {
  count: CheckLine
  dev: CheckLine
  fold: CheckLine
  /** 「翻摺」（影像）或「翻面」（向量檔） */
  foldLabel: string
  /** 這個方法要注意的地方（例如殘差一律為零時要看偏離）；沒有是 null */
  tip: string | null
  /** warn 的行數 */
  problems: number
}

/** 「啟用 6 點」；有停用的點時加上共幾點 */
function enabledText(done: number, n: number): string {
  return done === n ? t('edit.georef.pointsUse', { n }) : t('edit.georef.pointsUseTotal', { n, done })
}
/** 「；#7 還沒點目標」 */
function missingText(gcps: Gcp[]): string {
  const nos = gcps.filter((g) => !isComplete(g)).map((g) => g.no)
  return nos.length ? t('edit.georef.hasNoTargetYet', { nos: nos.join(t('common.listSep') + '#') }) : ''
}
/** 偏離超過門檻的點：最多列 3 點，其餘寫「等 N 點」 */
function overText(over: number[], dev: Record<number, number | null>, limit: number): string {
  const list = over.slice(0, 3).map((no) => t('edit.georef.offM', { no, no2: fmtM(dev[no] ?? 0) })).join(t('common.listSep'))
  return t('edit.georef.thresholdMMayMisplacedArea', { list, n: over.length > 3 ? t('edit.georef.more', { n: over.length }) : '', limit: fmtM(limit) })
}
function summarize(count: CheckLine, dev: CheckLine, fold: CheckLine, foldLabel: string, tip: string | null): CheckSummary {
  return { count, dev, fold, foldLabel, tip, problems: [count, dev, fold].filter((l) => l.state === 'warn').length }
}

/** 三角網（向量檔）：點的前 nReal 個是真的控制點（點號在 realNos），後面是虛擬的 */
export type Mesh = { src: Pt[]; dst: Pt[]; nReal: number; realNos: number[]; tris: Tri[]; flipped: number[] }

const fmtM = (v: number) => v.toFixed(2)

/**
 * 算一次：method 是選單上選的；fileT 是影像帶的坐標（沒有是 null）；limit 是系統參數 edit.georef_outlier_m；
 * size 給了才做翻摺檢查（影像的像素寬高）
 */
export function analyze(method: AlignMethod, gcps: Gcp[], fileT: T | null, limit: number, size?: { width: number; height: number }): Analysis {
  const done = gcps.filter(isComplete)
  const use = done.filter((g) => g.enabled)
  const src: Pt[] = use.map((g) => toPlane(g.col, g.row))
  const dst: Pt[] = use.map((g) => [g.x, g.y])
  const n = use.length
  const res: Record<number, number | null> = {}
  const dev: Record<number, number | null> = {}
  for (const g of gcps) { res[g.no] = null; dev[g.no] = null }

  let countText = t('edit.georef.controlPointsUse', { n: gcps.length, n2: n })
  if (gcps.length !== done.length) countText = t('edit.georef.controlPointsMoreWithoutTarget', { n: done.length, done: gcps.length - done.length, n2: n })
  let transform: T | null = null
  let methodUsed: AlignMethod | null = null
  let error: string | null = null
  // 彙整的「點數」一行與方法提醒（和 countText 在同一個分支裡定，不另寫一套判斷）
  const base = enabledText(done.length, n)
  const missing = missingText(gcps)
  let count: CheckLine = { state: 'ok', text: base }
  let tip: string | null = null

  if (method === 'file') {
    if (!fileT) error = t('edit.georef.imageHasNoCoordinatesSo')
    else { transform = fileT; methodUsed = 'file' }
    countText += t('edit.georef.fileCoordinatesNotFittedControl')
    tip = t('edit.georef.fileCoordinatesNotFittedControl2')
  } else if (method === 'pwaffine') {
    error = t('edit.georef.piecewiseAffineOnlyVectorFiles')   // 影像的選單沒有這一項；交換檔帶進來時擋下
  } else {
    const m = effectiveMethod(method, n)
    const need = t('edit.georef.needsLeastPoints', { method: METHOD_NAMES[method], method2: MIN_POINTS[method] })
    if (m === null) {
      if (fileT) {
        transform = fileT
        methodUsed = 'file'
        countText += t('edit.georef.usingFileCoordinatesNow', { need })
        count = { state: 'wait', text: t('edit.georef.usingFileCoordinatesNow2', { base, need }) }
      } else {
        countText += t('edit.georef.leastPointsNeededPreviewNeeds', { helmert: MIN_POINTS.helmert, method: METHOD_NAMES[method], method2: MIN_POINTS[method] })
        count = { state: 'wait', text: t('edit.georef.leastPointsNeededPreviewNeeds2', { base, helmert: MIN_POINTS.helmert, method: METHOD_NAMES[method], method2: MIN_POINTS[method] }) }
      }
    } else {
      try {
        transform = fitTransform(method, src, dst)
        methodUsed = m
      } catch (e) {
        if (!(e instanceof GeorefError)) throw e
        error = e.message
      }
      if (m !== method) {
        countText += t('edit.georef.previewingSimilarityTransformationNow', { need })
        count = { state: 'wait', text: t('edit.georef.previewingSimilarityTransformationNow2', { base, need }) }
      } else {
        count = { state: 'ok', text: t('edit.georef.needsLeast', { base, method: METHOD_NAMES[method], method2: MIN_POINTS[method] }) }
        if (method === 'projective' && n === 4) { countText += t('edit.georef.exactly4PointsProjectiveResiduals'); tip = t('edit.georef.exactly4PointsProjectiveResiduals2') }
        else if (method === 'tps') { countText += t('edit.georef.tpsResidualsAlwaysZeroLook'); tip = t('edit.georef.tpsResidualsAlwaysZeroLook2') }
        else if (n === MIN_POINTS[method]) { countText += t('edit.georef.exactlyPointsResidualsZero', { n }); tip = t('edit.georef.exactlyPointsResidualsZeroAdd', { n }) }
      }
    }
  }
  count = error ? { state: 'warn', text: error } : { ...count, text: count.text + missing }

  if (transform) residuals({ method: 'tps', ...transform }, src, dst).forEach((r, i) => { res[use[i].no] = r })

  // 偏離：和多數點的整體趨勢差多少（最小中位數法；投影用投影、其他用仿射；檔案坐標不擬合，看殘差即可）
  let devNote: string
  let devLine: CheckLine
  const over: number[] = []
  const model = method === 'projective' ? 'projective' : 'affine'
  const trendName = model === 'projective' ? t('edit.georef.projective2') : t('edit.georef.affine2')
  if (method === 'file') {
    devNote = t('edit.georef.deviationFileCoordinatesNotFitted')
    devLine = { state: 'wait', text: t('edit.georef.fileCoordinatesNotFittedJust') }
  } else if (n < TREND_MIN_POINTS[model]) {
    devNote = t('edit.georef.deviationNeedsLeastPointsUse', { model: TREND_MIN_POINTS[model], n })
    devLine = { state: 'wait', text: t('edit.georef.needsLeastPointsUseNow', { model: TREND_MIN_POINTS[model], n }) }
  } else {
    const d = trendDeviation(model, src, dst)
    if (!d) {
      devNote = t('edit.georef.deviationControlPointsAlmostStraight')
      devLine = { state: 'wait', text: t('edit.georef.controlPointsAlmostStraightLine') }
    } else {
      d.forEach((r, i) => {
        dev[use[i].no] = r
        if (r > limit) over.push(use[i].no)
      })
      devNote = over.length
        ? t('edit.georef.deviatesTrendMostPointsMore', { over: over.join(t('common.listSep') + '#'), trendName, limit: fmtM(limit) })
        : t('edit.georef.deviationAllWithinMCompared', { limit: fmtM(limit), trendName })
      devLine = over.length
        ? { state: 'warn', text: overText(over, dev, limit) }
        : { state: 'ok', text: t('edit.georef.allWithinMComparedTrend', { limit: fmtM(limit), trendName }) }
    }
  }

  // 翻摺：整體方向以仿射為準（整張鏡像的影像不算）
  let fold: FoldResult | null = null
  const foldNear: number[] = []
  let foldNote = t('edit.georef.foldingNoTransformationYet')
  let foldLine: CheckLine = { state: 'wait', text: t('edit.georef.noTransformationYet') }
  if (transform && size) {
    fold = foldCheck(transform.forward, size.width, size.height, orientationSign(src, dst))
    if (fold.folded && fold.at) {
      const at = fold.at
      foldNear.push(...use.map((g, i) => ({ no: g.no, d: Math.hypot(src[i][0] - at[0], src[i][1] - at[1]) }))
        .sort((a, b) => a.d - b.d).slice(0, 2).map((x) => x.no).sort((a, b) => a - b))
      const where = foldNear.length ? t('edit.georef.near', { foldNear: foldNear.join(t('common.listSep') + '#') }) : t('edit.georef.somewhere')
      foldNote = t('edit.georef.foldingImageFoldsAboutExtent', { where, ratio: (fold.ratio * 100).toFixed(1) })
      foldLine = { state: 'warn', text: t('edit.georef.imageFoldsAboutExtentUsually', { where, ratio: (fold.ratio * 100).toFixed(1) }) }
    } else {
      foldNote = t('edit.georef.foldingNone')
      foldLine = { state: 'ok', text: t('edit.georef.none') }
    }
  }
  if (error) { foldNote = t('edit.georef.foldingNoTransformationCanComputed'); foldLine = { state: 'wait', text: t('edit.georef.noTransformationCanComputed') } }
  const summary = summarize(count, devLine, foldLine, t('edit.georef.folding'), transform ? tip : null)
  return { used: use.map((g) => g.no), transform, methodUsed, error, res, dev, over, fold, foldNear, countText, devNote, foldNote, summary }
}

/** 執行對位的錯誤訊息（翻摺）：設計稿 4b「影像在 #3、#5 之間折疊」 */
export function foldMessage(a: Analysis): { title: string; detail: string } {
  const near = a.foldNear
  return near.length === 2
    ? { title: t('edit.georef.imageFoldsBetween', { near: near[0], near2: near[1] }), detail: t('edit.georef.theseTwoPointsOppositeOrder') }
    : { title: t('edit.georef.imageFoldsOverSomewhere'), detail: t('edit.georef.someControlPointsOppositeRelative') }
}

/**
 * 向量檔（3c2）：分段仿射。box 是資料外框（來源坐標）。真的控制點殘差一律為零，點錯看偏離（同影像的最小中位數法、仿射趨勢）；
 * 翻摺改成看三角形翻面（決策紀錄第 35 條「顯示三角網」：翻面是錯誤，同影像的翻摺）
 */
export function analyzeVector(gcps: Gcp[], limit: number, box: Box): Analysis {
  const done = gcps.filter(isComplete)
  const use = done.filter((g) => g.enabled)
  const src: Pt[] = use.map((g) => [g.col, g.row])
  const dst: Pt[] = use.map((g) => [g.x, g.y])
  const n = use.length
  const res: Record<number, number | null> = {}
  const dev: Record<number, number | null> = {}
  for (const g of gcps) { res[g.no] = null; dev[g.no] = null }
  let countText = gcps.length !== done.length
    ? t('edit.georef.controlPointsMoreWithoutTarget', { n: done.length, done: gcps.length - done.length, n2: n })
    : t('edit.georef.controlPointsUse', { n: gcps.length, n2: n })
  let transform: T | null = null
  let methodUsed: AlignMethod | null = null
  let error: string | null = null
  let mesh: Mesh | null = null
  const base = enabledText(done.length, n)
  let count: CheckLine = { state: 'wait', text: t('edit.georef.piecewiseAffineNeedsLeast3', { base }) }
  if (n < 3) {
    countText += t('edit.georef.piecewiseAffineNeedsLeast32')
  } else {
    try {
      const f = fitPwAffine(src, dst, box)
      transform = { forward: f.forward, inverse: f.inverse }
      methodUsed = 'pwaffine'
      mesh = { src: f.src, dst: f.dst, nReal: f.nReal, realNos: use.map((g) => g.no), tris: f.tris, flipped: f.flipped }
      countText += t('edit.georef.piecewiseAffineResidualsAlwaysZero')
      count = { state: 'ok', text: t('edit.georef.least3VirtualPoints', { base, n: f.src.length - f.nReal }) }
    } catch (e) {
      if (e instanceof DuplicateSourceError) error = t('edit.georef.sourcePointsSamePositionDisable', { no: use[e.i].no, no2: use[e.j].no })
      else if (e instanceof GeorefError) error = e.message
      else throw e
    }
  }
  count = error ? { state: 'warn', text: error } : { ...count, text: count.text + missingText(gcps) }
  if (transform) residuals({ method: 'affine', ...transform }, src, dst).forEach((r, i) => { res[use[i].no] = r })

  let devNote: string
  let devLine: CheckLine
  const over: number[] = []
  if (n < TREND_MIN_POINTS.affine) {
    devNote = t('edit.georef.deviationNeedsLeastPointsUse2', { affine: TREND_MIN_POINTS.affine, n })
    devLine = { state: 'wait', text: t('edit.georef.needsLeastPointsUseNow2', { affine: TREND_MIN_POINTS.affine, n }) }
  } else {
    const d = trendDeviation('affine', src, dst)
    if (!d) {
      devNote = t('edit.georef.deviationControlPointsAlmostStraight')
      devLine = { state: 'wait', text: t('edit.georef.controlPointsAlmostStraightLine') }
    } else {
      d.forEach((r, i) => {
        dev[use[i].no] = r
        if (r > limit) over.push(use[i].no)
      })
      devNote = over.length
        ? t('edit.georef.deviatesAffineTrendMostPoints', { over: over.join(t('common.listSep') + '#'), limit: fmtM(limit) })
        : t('edit.georef.deviationAllWithinMCompared2', { limit: fmtM(limit) })
      devLine = over.length
        ? { state: 'warn', text: overText(over, dev, limit) }
        : { state: 'ok', text: t('edit.georef.allWithinMComparedAffine', { limit: fmtM(limit) }) }
    }
  }

  // 翻面：三角形在地圖端的方向和整體相反（或壓成一直線）
  let fold: FoldResult | null = null
  const foldNear: number[] = []
  let foldNote = t('edit.georef.flipsNoTransformationYet')
  let foldLine: CheckLine = { state: 'wait', text: t('edit.georef.noTransformationYet') }
  if (mesh) {
    const m = mesh
    const total = m.tris.reduce((a, t) => a + Math.abs(cross(m.src[t[0]], m.src[t[1]], m.src[t[2]])), 0)
    let bad = 0
    let worst = -1
    let at: Pt | null = null
    for (const i of m.flipped) {
      const t = m.tris[i]
      const a = Math.abs(cross(m.src[t[0]], m.src[t[1]], m.src[t[2]]))
      bad += a
      if (a > worst) { worst = a; at = [(m.src[t[0]][0] + m.src[t[1]][0] + m.src[t[2]][0]) / 3, (m.src[t[0]][1] + m.src[t[1]][1] + m.src[t[2]][1]) / 3] }
    }
    fold = { folded: m.flipped.length > 0, ratio: total ? bad / total : 0, at }
    if (fold.folded && at) {
      const p = at
      foldNear.push(...m.realNos.map((no, i) => ({ no, d: Math.hypot(m.src[i][0] - p[0], m.src[i][1] - p[1]) }))
        .sort((x, y) => x.d - y.d).slice(0, 2).map((x) => x.no).sort((x, y) => x - y))
      const outer = m.flipped.some((i) => m.tris[i].some((k) => k >= m.nReal))
      const flipText = t('edit.georef.trianglesFlipped', { n: foldNear.length ? t('edit.georef.near', { foldNear: foldNear.join(t('common.listSep') + '#') }) : t('edit.georef.somewhere'), flipped: m.flipped.length })
        + (outer ? t('edit.georef.includingOuterRingPointsNear') : '')
      foldNote = t('edit.georef.flips', { flipText })
      foldLine = { state: 'warn', text: flipText }
    } else {
      foldNote = t('edit.georef.flipsNone')
      foldLine = { state: 'ok', text: t('edit.georef.none') }
    }
  }
  if (error) { foldNote = t('edit.georef.flipsNoTransformationCanComputed'); foldLine = { state: 'wait', text: t('edit.georef.noTransformationCanComputed') } }
  const summary = summarize(count, devLine, foldLine, t('edit.georef.flips2'), transform ? t('edit.georef.piecewiseAffineResidualsAlwaysZero2') : null)
  return { used: use.map((g) => g.no), transform, methodUsed, error, res, dev, over, fold, foldNear, countText, devNote, foldNote, mesh, summary }
}

/** 執行對位的錯誤訊息（向量檔的翻面） */
export function flipMessage(a: Analysis): { title: string; detail: string } {
  const near = a.foldNear
  return near.length === 2
    ? { title: t('edit.georef.vectorsFlipNear', { near: near[0], near2: near[1] }), detail: t('edit.georef.controlPointsAreaOppositeOrder') }
    : { title: t('edit.georef.vectorsFlipSomewhere'), detail: t('edit.georef.someControlPointsOppositeRelative2') }
}
