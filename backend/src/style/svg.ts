// 上傳的 SVG 圖示的清理（0048；決策紀錄第 19 條 2026-10-23 補充「樣式擴充」）。
// 使用者決定：SVG 存資料庫、當單色圖示用前景色上色。這裡把上傳的 SVG 重新組成一份「只有圖形」的 SVG：
//   - 只留畫形狀的元素（svg、g、path、circle、ellipse、rect、polygon、polyline、line）與它們的幾何屬性；
//     其他元素連同內容拿掉（script、style、defs、image、use、foreignObject、title、metadata…），屬性只留白名單
//   - 顏色一律改成 currentColor（none 保留）：前端用樣式的 color 上色；多色圖示會變單色（使用者選）
//   - 屬性值只能是數字、空白與少數符號；transform 只認 matrix／translate／scale／rotate／skewX／skewY
//   - 不認 DTD、實體、CDATA（XXE、十億笑聲）；不是 <svg> 開頭直接拒絕
// 輸出是新組出來的字串（不是在原文上刪改），原文裡藏的東西不會漏過去。資料庫還會再擋一次（core.map_icon_svg_ok）。

export type SvgResult = { svg: string; removed: string[] } | { error: string }

const SHAPES = new Set(['svg', 'g', 'path', 'circle', 'ellipse', 'rect', 'polygon', 'polyline', 'line'])
const PAINT = ['fill', 'stroke']
const COMMON = ['transform', 'fill', 'stroke', 'stroke-width', 'stroke-linecap', 'stroke-linejoin', 'stroke-miterlimit',
  'fill-rule', 'clip-rule', 'opacity', 'fill-opacity', 'stroke-opacity']
const OWN: Record<string, string[]> = {
  svg: ['viewBox', 'width', 'height'],
  g: [],
  path: ['d'],
  circle: ['cx', 'cy', 'r'],
  ellipse: ['cx', 'cy', 'rx', 'ry'],
  rect: ['x', 'y', 'width', 'height', 'rx', 'ry'],
  polygon: ['points'],
  polyline: ['points'],
  line: ['x1', 'y1', 'x2', 'y2'],
}
/** 數值、路徑資料、點列：數字、字母（路徑指令、e 指數）、空白、逗點、正負號、小數點、% */
const PLAIN = /^[A-Za-z0-9\s.,+\-%]*$/
const TRANSFORM = /^\s*((matrix|translate|scale|rotate|skewX|skewY)\s*\([0-9eE\s.,+-]*\)\s*,?\s*)+$/
const KEYWORD = /^(butt|round|square|miter|bevel|nonzero|evenodd|inherit)$/

export const MAX_INPUT = 100_000
export const MAX_OUTPUT = 20_000

function cleanValue(name: string, v: string): string | null {
  const t = v.trim()
  if (PAINT.includes(name)) return t === 'none' ? 'none' : 'currentColor'
  if (name === 'transform') return TRANSFORM.test(t) ? t.replace(/\s+/g, ' ') : null
  if (name === 'stroke-linecap' || name === 'stroke-linejoin' || name === 'fill-rule' || name === 'clip-rule') return KEYWORD.test(t) ? t : null
  return PLAIN.test(t) && t.length <= 15_000 ? t.replace(/\s+/g, ' ') : null
}

const ATTR = /([A-Za-z_:][-\w:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)')/g
const TOKEN = /<!--[\s\S]*?-->|<\?[\s\S]*?\?>|<!\[CDATA\[|<!\w|<\/\s*([A-Za-z][\w:.-]*)\s*>|<\s*([A-Za-z][\w:.-]*)((?:\s+[^<>]*?)?)\s*(\/?)>|<|[^<]+/g

export function sanitizeSvg(input: string): SvgResult {
  if (typeof input !== 'string' || !input.trim()) return { error: '沒有 SVG 內容' }
  if (input.length > MAX_INPUT) return { error: `SVG 太大（${Math.round(input.length / 1024)} KB；上限 ${MAX_INPUT / 1000} KB）` }
  const removed = new Set<string>()
  const out: string[] = []
  /** 目前開著的元素：留下的（輸出了開頭標籤）或拿掉的（連內容一起丟） */
  const stack: { name: string; kept: boolean }[] = []
  let skipping = 0
  let sawRoot = false
  let rootClosed = false
  TOKEN.lastIndex = 0
  for (let m = TOKEN.exec(input); m; m = TOKEN.exec(input)) {
    const tok = m[0]
    if (tok.startsWith('<!--') || tok.startsWith('<?')) continue
    if (tok === '<![CDATA[' || /^<!\w/.test(tok)) return { error: 'SVG 不能有 DOCTYPE、實體宣告或 CDATA' }
    if (tok === '<') return { error: 'SVG 格式不正確（有沒有關閉的 <）' }
    if (!tok.startsWith('<')) {
      // 文字：只允許空白（title、desc 的文字在拿掉的元素裡，不會走到這）
      if (tok.trim() && !skipping) return { error: 'SVG 的圖形之間不能有文字' }
      continue
    }
    const close = m[1]
    if (close) {
      const top = stack.pop()
      if (!top || top.name !== close.toLowerCase()) return { error: `SVG 的標籤沒有對上（</${close}>）` }
      if (!top.kept) skipping--
      else out.push(`</${top.name}>`)
      if (!stack.length) rootClosed = true
      continue
    }
    const name = m[2].toLowerCase()
    const selfClose = m[4] === '/'
    if (rootClosed) return { error: 'SVG 只能有一個 <svg> 根元素' }
    if (!sawRoot) {
      if (name !== 'svg') return { error: '不是 SVG（第一個標籤要是 <svg>）' }
      sawRoot = true
    }
    if (skipping || !SHAPES.has(name) || (name === 'svg' && stack.length)) {
      removed.add(name)
      if (!selfClose) {
        stack.push({ name, kept: false })
        skipping++
      }
      continue
    }
    const allowed = [...COMMON, ...OWN[name]]
    const attrs: string[] = []
    const attrSrc = m[3] ?? ''
    ATTR.lastIndex = 0
    for (let a = ATTR.exec(attrSrc); a; a = ATTR.exec(attrSrc)) {
      const an = a[1]
      const av = a[2] ?? a[3] ?? ''
      if (!allowed.includes(an)) {
        // 命名空間宣告（xmlns、xmlns:xlink）不算拿掉：根元素一律重新加上 SVG 的 xmlns，列出來會讓人以為圖示少了東西（2026-10-23 NAS 實測）
        if (an !== 'xmlns' && !an.startsWith('xmlns:')) removed.add(`${name} 的 ${an}`)
        continue
      }
      const cv = cleanValue(an, av)
      if (cv === null) {
        removed.add(`${name} 的 ${an}（值不認得）`)
        continue
      }
      attrs.push(`${an}="${cv}"`)
    }
    if (name === 'svg') {
      // 根元素一定要有 viewBox（前端依它算大小與外框寬）；沒有時由 width、height 補
      const vb = attrs.find((x) => x.startsWith('viewBox='))
      const num = (k: string) => Number(attrs.find((x) => x.startsWith(`${k}=`))?.slice(k.length + 2, -1).replace(/px$/, ''))
      const keep = attrs.filter((x) => !/^(width|height|viewBox)=/.test(x))
      let viewBox = vb?.slice(9, -1)
      if (!viewBox && num('width') > 0 && num('height') > 0) viewBox = `0 0 ${num('width')} ${num('height')}`
      if (!viewBox || viewBox.split(/[\s,]+/).filter(Boolean).length !== 4 || viewBox.split(/[\s,]+/).some((x) => !Number.isFinite(Number(x)))) {
        return { error: 'SVG 要有 viewBox（或 width、height）' }
      }
      attrs.length = 0
      attrs.push('xmlns="http://www.w3.org/2000/svg"', `viewBox="${viewBox}"`, ...keep)
    }
    out.push(`<${name}${attrs.length ? ' ' + attrs.join(' ') : ''}${selfClose ? '/' : ''}>`)
    if (!selfClose) stack.push({ name, kept: true })
    else if (!stack.length) rootClosed = true
  }
  if (!sawRoot) return { error: '不是 SVG（沒有 <svg>）' }
  if (stack.length) return { error: 'SVG 的標籤沒有關閉' }
  const svg = out.join('')
  if (!/<(path|circle|ellipse|rect|polygon|polyline|line)[\s/>]/.test(svg)) return { error: '清理後沒有任何圖形（只支援 path、circle、rect 等基本形狀）' }
  if (svg.length > MAX_OUTPUT) return { error: `清理後仍太大（${Math.round(svg.length / 1024)} KB；上限 ${MAX_OUTPUT / 1000} KB）` }
  return { svg, removed: [...removed] }
}
