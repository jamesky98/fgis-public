// 篩選第二期「地圖只顯示符合的」（0092）：瀏覽頁、編輯頁共用的狀態。
// 勾選（mapOnly）與最後一次篩選的條件（applied，FilterPanel 送來）都有時，依地圖畫面向後端要符合的，交給地圖淡化不符合的。
// 狀態留在頁面（不在面板裡）：關掉面板仍有效，地圖上顯示「篩選中」可一鍵取消
import { computed, onBeforeUnmount, ref, shallowRef, watch } from 'vue'
import type { FeatureLike } from 'ol/Feature'
import { createFilterApi } from './filter'
import { createMapFilter, isDimmed, mapFilterText, type Bbox, type FilterCond, type MapFilterState, type MapMatch } from './filterMap'

export function useMapFilter(edit: boolean, deps: {
  getViewBox: () => Bbox | undefined
  /** 套到地圖（MapView 的 setFilterMatch）；編輯頁另外重畫自己的圖層 */
  apply: (m: MapMatch | null) => void
}) {
  const api = createFilterApi(edit)
  const mapOnly = ref(false)
  const applied = shallowRef<FilterCond | null>(null)
  const state = shallowRef<MapFilterState>({ kind: 'off' })
  let match: MapMatch | null = null
  const ctl = createMapFilter({
    fetch: (q) => api.inView(q),
    apply: (m) => {
      match = m
      deps.apply(m)
    },
    state: (s) => (state.value = s),
  })
  watch([mapOnly, applied], ([on, c]) => ctl.set(on && c ? c : null, deps.getViewBox()))
  onBeforeUnmount(() => ctl.dispose())
  return {
    mapOnly,
    applied,
    state,
    text: computed(() => mapFilterText(state.value)),
    /** 地圖停下來（MapView 的 view 事件） */
    moved: () => ctl.moved(deps.getViewBox()),
    cancel: () => (mapOnly.value = false),
    /** 編輯頁自己的圖層用同一個判斷 */
    dim: (f: FeatureLike) => isDimmed(match, f),
  }
}
