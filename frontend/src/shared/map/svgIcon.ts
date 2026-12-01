// 上傳的點圖示（0048；決策紀錄第 19 條 2026-10-23 補充「樣式擴充」）。
// 資料庫存的是後端清理過的單色 SVG（顏色都是 currentColor 或 none）。畫的時候依樣式組一份新的 SVG：
//   下層：同一份圖形用外框色畫，再用「向外擴張」濾鏡（feMorphology dilate）往外長一圈 → 圖示外面一圈外框色
//   上層：同一份圖形，用圖示色（color）
// 擴張不管是面還是線條畫的圖示都一樣寬（2026-10-23 實測：原本用「描粗邊」，線條畫的圖示外框幾乎看不到）；
// viewBox 四周多留擴張的寬度，外框不會被切掉。
// 使用者選「圖示色＋圖示外框色」（不加底板）、「當單色圖示，用前景色上色」。
// 濾鏡是這裡組的（不是上傳的內容），上傳的 SVG 不能有 url(、<style>（資料庫擋）。

/** SVG 的 viewBox 與根元素裡面的內容；格式不對回 null */
export function parseIconSvg(svg: string): { viewBox: [number, number, number, number]; inner: string } | null {
  const m = /^\s*<svg\b([^>]*)>([\s\S]*)<\/svg>\s*$/i.exec(svg)
  if (!m) return null
  const vb = /\bviewBox="([^"]+)"/.exec(m[1])?.[1].trim().split(/[\s,]+/).map(Number)
  if (!vb || vb.length !== 4 || vb.some((x) => !Number.isFinite(x)) || vb[2] <= 0 || vb[3] <= 0) return null
  return { viewBox: vb as [number, number, number, number], inner: m[2] }
}

const HEX = /^#[0-9a-fA-F]{6}$/

/**
 * 組出要畫的 SVG：px 是畫面上的邊長（px），outlinePx 是外框露出來的寬度（px）。
 * 外框寬換算成 viewBox 的單位（同一份圖示畫大畫小，外框在畫面上一樣寬）
 */
export function composeIconSvg(svg: string, opts: { color: string; outline: string; px: number; outlinePx?: number }): string | null {
  const p = parseIconSvg(svg)
  if (!p || !HEX.test(opts.color) || !HEX.test(opts.outline)) return null
  const [x, y, w, h] = p.viewBox
  const out = opts.outlinePx ?? 1.5
  // 留邊後整個 viewBox 的邊長＝原本＋兩邊各 r；r 是外框在 viewBox 裡的寬度（畫面上 out px）
  const side = Math.max(w, h)
  const r = +((side * out) / (opts.px - 2 * out)).toFixed(3)
  const vb = [x - r, y - r, w + 2 * r, h + 2 * r].map((v) => +v.toFixed(3)).join(' ')
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="${vb}" width="${opts.px}" height="${opts.px}">`
    + `<defs><filter id="o" x="-50%" y="-50%" width="200%" height="200%"><feMorphology operator="dilate" radius="${r}"/></filter></defs>`
    + `<g filter="url(#o)" color="${opts.outline}" fill="currentColor">${p.inner}</g>`
    + `<g color="${opts.color}" fill="currentColor">${p.inner}</g></svg>`
}

export const iconDataUrl = (svg: string) => `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`
