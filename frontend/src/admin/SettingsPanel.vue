<script setup lang="ts">
// 系統參數（0019 core.app_setting；決策紀錄第 17、19 條）：只能改值，上下限與說明由 migration 決定。
// 範圍檢查以資料庫為準（admin.set_setting），這裡先擋明顯超出的，訊息比較早出現。
// 「個人預設」的參數（例如吸附距離）：這裡改的是預設值，編輯者在編輯頁自己調的不受影響。
import { t } from '@/shared/i18n'
import { onMounted, reactive, ref } from 'vue'
import { fmtTime, type AdminApi, type Setting } from './api'

const props = defineProps<{ api: AdminApi }>()

const settings = ref<Setting[]>([])
/** 輸入框的值：type=number 的 v-model 可能給數字，也可能給字串（清空時是空字串） */
const values = reactive<Record<string, string | number>>({})
const busy = ref(false)
const notice = ref<{ text: string; error: boolean } | null>(null)

async function load() {
  try {
    const list = await props.api.settings()
    for (const s of list) values[s.key] = String(s.value)
    settings.value = list
  } catch (e) {
    notice.value = { text: t('admin.settings.couldNotLoadSettings', { message: (e as Error).message }), error: true }
  }
}

const parsed = (s: Setting) => {
  const raw = values[s.key]
  return raw === undefined || raw === null || String(raw).trim() === '' ? NaN : Number(raw)
}
const changed = (s: Setting) => parsed(s) !== s.value
const outOfRange = (s: Setting) => {
  const v = parsed(s)
  return !Number.isFinite(v) || v < s.minValue || v > s.maxValue
}

async function save(s: Setting) {
  busy.value = true
  notice.value = null
  try {
    await props.api.setSetting(s.key, parsed(s))
    notice.value = { text: t('admin.settings.updatedEditingPageUsesAfter', { description: s.description, s: parsed(s), unit: s.unit }), error: false }
    await load()
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = false
  }
}

onMounted(load)
</script>

<template>
  <section class="flex flex-col gap-3" data-testid="settings-panel">
    <p v-if="notice" :class="notice.error ? 'text-error' : 'text-success'" role="status" data-testid="settings-notice">{{ notice.text }}</p>
    <div class="overflow-x-auto">
      <table class="min-w-max text-sm">
        <thead>
          <tr class="border-b border-base-content/20 text-left">
            <th class="px-2 py-1">{{ t('admin.settings.setting') }}</th><th class="px-2 py-1">{{ t('admin.settings.value') }}</th><th class="px-2 py-1">{{ t('admin.settings.range') }}</th><th class="px-2 py-1">{{ t('admin.settings.applies') }}</th>
            <th class="px-2 py-1">{{ t('admin.layers.lastChanged') }}</th><th class="px-2 py-1"></th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="s in settings" :key="s.key" class="border-b border-base-content/10 align-top" :data-testid="`setting-${s.key}`">
            <td class="max-w-md px-2 py-1">
              <div>{{ s.description }}</div>
              <div class="font-mono text-xs text-base-content/60">{{ s.key }}</div>
              <div v-if="s.key.startsWith('map.density_') && s.key !== 'map.density_quiet_min' && s.key !== 'map.density_period_days'"
                   class="text-xs text-base-content/70" :data-testid="`density-hint-${s.key}`">
                {{ t('admin.settings.canAlsoChangedAppearanceLevels') }}</div>
            </td>
            <td class="px-2 py-1 whitespace-nowrap">
              <input v-model="values[s.key]" type="number" step="any"
                     class="w-28 rounded border bg-base-100 px-1" :class="outOfRange(s) ? 'border-error' : 'border-base-content/30'"
                     :aria-invalid="outOfRange(s)" :data-testid="`value-${s.key}`" />
              {{ s.unit }}
            </td>
            <td class="px-2 py-1 whitespace-nowrap">{{ t('common.range', { from: s.minValue, to: s.maxValue }) }}</td>
            <td class="px-2 py-1">{{ s.scope === 'personal' ? t('admin.settings.defaultEditorsCanAdjustTheir') : t('admin.settings.everyone') }}</td>
            <td class="px-2 py-1">{{ fmtTime(s.updatedAt) }}<span v-if="s.updatedBy" class="text-base-content/60">{{ t('common.sep') }}{{ s.updatedBy }}</span></td>
            <td class="px-2 py-1">
              <button v-if="changed(s)" type="button" class="btn-solid rounded px-2" :disabled="busy || outOfRange(s)"
                      :data-testid="`save-${s.key}`" @click="save(s)">{{ t('edit.save') }}</button>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    <p class="text-xs text-base-content/70">{{ t('admin.settings.everyChangeRecordedChangeLog') }}</p>
  </section>
</template>
