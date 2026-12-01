// 輔助點、輔助線、量距離（使用者要求，2026-10-11；決策紀錄第 17 條補充「聚合端點與輔助工具」）。
// 熟悉 CAD 的編輯者先在正確位置留下輔助點或輔助線，再把形狀的頂點拖過去吸附，用完清掉。
// 只在這次編輯：放在這個分頁的記憶體，不存資料庫、不存瀏覽器，重新整理就消失（使用者決定）。
// 顏色用洋紅（輔助）與青綠（量距離），與編輯中的形狀（橘）、建物（藍）分開。
import VectorSource from 'ol/source/Vector'
import VectorLayer from 'ol/layer/Vector'
import type { FeatureLike } from 'ol/Feature'
import { Fill, RegularShape, Stroke, Style, Text } from 'ol/style'

export type HelperKind = 'point' | 'line' | 'measure'

const HELPER = '#c2255c'
const MEASURE = '#0c8599'

const pointStyle = new Style({
  image: new RegularShape({ points: 4, radius: 9, radius2: 0, angle: Math.PI / 4, stroke: new Stroke({ color: HELPER, width: 2 }) }),
})
const lineStyle = new Style({ stroke: new Stroke({ color: HELPER, width: 1.5, lineDash: [8, 6] }) })

function measureStyle(f: FeatureLike): Style {
  return new Style({
    stroke: new Stroke({ color: MEASURE, width: 2, lineDash: [4, 4] }),
    text: new Text({
      text: (f.get('label') as string | undefined) ?? '',
      placement: 'line',
      overflow: true,
      font: '600 13px sans-serif',
      fill: new Fill({ color: MEASURE }),
      stroke: new Stroke({ color: '#ffffff', width: 4 }),
      offsetY: -10,
    }),
  })
}

export function helperStyle(f: FeatureLike): Style {
  const kind = f.get('helperKind') as HelperKind | undefined
  if (kind === 'measure') return measureStyle(f)
  return kind === 'point' ? pointStyle : lineStyle
}

export function createHelperLayer() {
  const source = new VectorSource()
  const layer = new VectorLayer({ source, zIndex: 70, style: helperStyle })
  layer.set('helper', true)
  return { source, layer }
}
