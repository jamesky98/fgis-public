<script setup lang="ts">
// 逐筆的機敏標記（0117；決策紀錄第 44 條 P2）：屬性面板「基本資料」底下一區。
// 編輯者都看得到這一筆是不是機敏、因為什麼（自己標的、分類、圖層）；只有進階編輯者（edit_r）能改自己的標記。
// 不跟表單一起存：勾了就送（後端與資料庫再擋一次權限），結果以回應為準。分類或圖層是機敏的，取消逐筆標記仍是機敏。
import { dbName, t } from '@/shared/i18n'
import { ref, watch } from 'vue'
import type { FeatureSensitive, createEditApi } from '@/shared/edit/api'

const props = defineProps<{ api: ReturnType<typeof createEditApi>; featureId: number; canMark: boolean }>()

const state = ref<FeatureSensitive | null>(null)
const error = ref<string | null>(null)
const busy = ref(false)

async function load(id: number) {
  state.value = null
  error.value = null
  try {
    const s = await props.api.featureSensitive(id)
    if (id === props.featureId) state.value = s
  } catch (e) {
    if (id === props.featureId) error.value = (e as Error).message
  }
}
watch(() => props.featureId, load, { immediate: true })

async function setMark(on: boolean) {
  busy.value = true
  error.value = null
  try {
    state.value = await props.api.setFeatureSensitive(props.featureId, on)
  } catch (e) {
    error.value = (e as Error).message
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <section class="prop-grid" :aria-label="t('edit.sens.title')" data-testid="sens-mark">
    <div class="prop-section">{{ t('edit.sens.title') }}</div>
    <p v-if="error" class="prop-full text-error" role="alert">{{ error }}</p>
    <template v-else-if="state">
      <label class="prop-full inline-flex items-center gap-1" :title="canMark ? '' : t('edit.sens.onlyAdvancedEditors')">
        <input type="checkbox" :checked="state.mark" :disabled="!canMark || busy" data-testid="sens-mark-box"
               @change="setMark(($event.target as HTMLInputElement).checked)" />
        {{ t('edit.sens.markThis') }}
      </label>
      <p class="prop-full text-xs" :class="state.effective ? 'text-warning' : 'text-base-content/70'" data-testid="sens-mark-state">
        <template v-if="!state.effective">{{ t('edit.sens.public') }}</template>
        <template v-else>
          {{ t('edit.sens.sensitive') }}
          <template v-if="state.types.length">{{ t('edit.sens.byTypes', { types: state.types.map((x) => dbName('types', x.code, x.name)).join(t('common.listSep')) }) }}</template>
          <template v-if="state.layers.length">{{ t('edit.sens.byLayers', { layers: state.layers.map((x) => dbName('layers', x.code, x.name)).join(t('common.listSep')) }) }}</template>
        </template>
      </p>
      <p v-if="!canMark" class="prop-full text-xs text-base-content/60">{{ t('edit.sens.onlyAdvancedEditors') }}</p>
    </template>
  </section>
</template>
