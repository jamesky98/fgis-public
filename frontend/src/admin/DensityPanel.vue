<script setup lang="ts">
// 依密度決定出現級（0093、0095；決策紀錄第 38 條 D2）：選算法與參數 → 預覽（算一次、不寫入，和地圖現在的比）→ 套用並整批重算。
// 參數就是系統參數（core.app_setting），「系統參數」分頁也能改（使用者 2026-11-18：兩邊都能改）；上下限在資料庫檢查。
// 改了參數或分類的範圍（「分類」分頁）之後要整批重算才會用上：狀態列會提示。
// 自動重算（0096，D3）：存檔後安靜幾分鐘重算附近、每幾天排程；規則在資料庫（core.density_tick），這裡顯示狀態、改兩個參數。
import { t } from '@/shared/i18n'
import { computed, onMounted, reactive, ref } from 'vue'
import {
  DENSITY_ALGOS, DENSITY_PARAMS, RUN_SOURCES, fmtTime,
  type AdminApi, type DensityParamKey, type DensityParams, type DensityPreview, type DensityRun, type DensityStatus,
} from './api'

const props = defineProps<{ api: AdminApi }>()

const status = ref<DensityStatus | null>(null)
const runs = ref<DensityRun[]>([])
const form = reactive<{ algo: number; params: Record<DensityParamKey, string | number> }>({
  algo: 0, params: { grid_px: '', grid_icons: '', grid_chars: '', label_px: '', dist_px: '' },
})
const preview = ref<DensityPreview | null>(null)
/** 預覽時的表單（算法＋參數）；表單改了就要重新預覽才能套用 */
const previewKey = ref('')
const busy = ref<'' | 'preview' | 'apply'>('')
const confirmApply = ref(false)
const notice = ref<{ text: string; error: boolean } | null>(null)

const settingOf = (k: DensityParamKey) => status.value?.settings.find((s) => s.key === DENSITY_PARAMS.find((p) => p.key === k)!.setting)
const shownParams = computed(() => DENSITY_PARAMS.filter((p) => p.algos.includes(form.algo)))
const parsed = (k: DensityParamKey) => {
  const v = form.params[k]
  return String(v).trim() === '' ? NaN : Number(v)
}
const outOfRange = (k: DensityParamKey) => {
  const s = settingOf(k)
  const v = parsed(k)
  return !s || !Number.isFinite(v) || v < s.minValue || v > s.maxValue
}
const formParams = (): DensityParams => Object.fromEntries(shownParams.value.map((p) => [p.key, parsed(p.key)]))
const formKey = () => JSON.stringify([form.algo, formParams()])
const formValid = computed(() => shownParams.value.every((p) => !outOfRange(p.key)))
const formChanged = computed(() => {
  const s = status.value
  if (!s) return false
  return form.algo !== s.algo || shownParams.value.some((p) => parsed(p.key) !== s.params[p.key])
})
const canApply = computed(() => formValid.value && (form.algo === 0 || (preview.value !== null && previewKey.value === formKey())))

async function load() {
  try {
    const [s, r] = await Promise.all([props.api.densityStatus(), props.api.densityRuns()])
    status.value = s
    runs.value = r
    form.algo = s.algo
    for (const p of DENSITY_PARAMS) form.params[p.key] = s.params[p.key] ?? ''
    for (const k of AUTO_KEYS) autoForm[k] = s.settings.find((x) => x.key === k)?.value ?? ''
  } catch (e) {
    notice.value = { text: t('admin.density.couldNotLoad', { message: (e as Error).message }), error: true }
  }
}

async function runPreview() {
  if (form.algo === 0 || !formValid.value) return
  busy.value = 'preview'
  notice.value = null
  confirmApply.value = false
  const key = formKey()
  try {
    preview.value = await props.api.densityPreview(form.algo, formParams())
    previewKey.value = key
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = ''
  }
}

async function apply() {
  if (!canApply.value) return
  busy.value = 'apply'
  notice.value = null
  try {
    const r = await props.api.densityApply(form.algo, formParams())
    notice.value = {
      text: form.algo === 0
        ? t('admin.density.turnedOffMapGoesBack')
        : t('admin.density.appliedRecomputedFullChangesWritten', { changed: r.changed, seconds: r.seconds }),
      error: false,
    }
    preview.value = null
    previewKey.value = ''
    confirmApply.value = false
    await load()
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = ''
  }
}

// ---- 自動重算的兩個參數（安靜時間、排程週期）：就是系統參數，直接存
const autoForm = reactive<Record<string, string | number>>({ 'map.density_quiet_min': '', 'map.density_period_days': '' })
const AUTO_KEYS = ['map.density_quiet_min', 'map.density_period_days'] as const
const autoSetting = (k: string) => status.value?.settings.find((s) => s.key === k)
const autoBad = (k: string) => {
  const s = autoSetting(k)
  const v = Number(autoForm[k])
  return !s || String(autoForm[k]).trim() === '' || !Number.isInteger(v) || v < s.minValue || v > s.maxValue
}
const autoDirty = (k: string) => Number(autoForm[k]) !== autoSetting(k)?.value
async function saveAuto(k: string) {
  if (autoBad(k) || busy.value) return
  notice.value = null
  try {
    await props.api.setSetting(k, Number(autoForm[k]))
    notice.value = { text: t('admin.density.updated', { description: autoSetting(k)?.description }), error: false }
    await load()
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  }
}

const diff = (a: number, b: number) => (a === b ? `${a}` : `${a} → ${b}`)
const paramText = (p: DensityParams) =>
  DENSITY_PARAMS.filter((d) => p[d.key] !== undefined).map((d) => `${d.key} ${p[d.key]}`).join(t('common.listSep'))

onMounted(load)
</script>

<template>
  <section class="flex flex-col gap-4" data-testid="density-panel">
    <p v-if="notice" :class="notice.error ? 'text-error' : 'text-success'" role="status" data-testid="density-notice">{{ notice.text }}</p>

    <!-- 目前狀態 -->
    <div v-if="status" class="flex flex-col gap-1 rounded border border-base-content/15 p-3 text-sm" data-testid="density-status">
      <div>
        {{ t('admin.density.appearanceLevelsLandmarkPoints') }}<b data-testid="density-algo">{{ DENSITY_ALGOS[status.algo] }}</b>
        <template v-if="status.algo !== 0">{{ t('admin.density.mapDecidedDensity', { results: status.results }) }}</template>
      </div>
      <div v-if="status.lastFull" class="text-base-content/80">
        {{ t('admin.density.lastFullRecomputationItemsChanged', { finishedAt: fmtTime(status.lastFull.finishedAt), actor: status.lastFull.actor, nItems: status.lastFull.nItems, nChanged: status.lastFull.nChanged }) }}
      </div>
      <div v-if="status.needsRecompute" class="rounded border border-warning px-2 py-1" data-testid="density-stale">
        {{ t('admin.density.fullRecomputationNeededMapStill', { reasons: status.reasons.join(t('common.listSep')) }) }}
      </div>
    </div>

    <!-- 自動重算（0096） -->
    <div v-if="status?.auto" class="flex flex-col gap-1 rounded border border-base-content/15 p-3 text-sm" data-testid="density-auto">
      <h3 class="font-semibold">{{ t('admin.density.automaticRecomputation') }}</h3>
      <template v-if="status.algo === 0">
        <p class="text-base-content/70">{{ t('admin.density.algorithmOffNoAutomaticRecomputation') }}</p>
      </template>
      <template v-else>
        <p v-if="status.auto.lastError" class="rounded border border-error px-2 py-1 text-error" data-testid="density-auto-error">
          {{ t('admin.density.lastAutomaticRecomputationFailed', { lastErrorAt: fmtTime(status.auto.lastErrorAt), lastError: status.auto.lastError }) }}
        </p>
        <p v-if="status.auto.waitingForApply" class="rounded border border-warning px-2 py-1" data-testid="density-auto-waiting">
          {{ t('admin.density.savesWaitingRecomputedSinceBut', { pendingSince: fmtTime(status.auto.pendingSince) }) }}
        </p>
        <p v-else-if="status.auto.pendingSince" data-testid="density-auto-pending">
          {{ t('admin.density.savesWaitingRecomputedSinceMinutes', { pendingSince: fmtTime(status.auto.pendingSince), quietMin: status.auto.quietMin, dueAt: fmtTime(status.auto.dueAt) }) }}
        </p>
        <p v-else class="text-base-content/80" data-testid="density-auto-idle">{{ t('admin.density.noSavesWaitingRecomputed') }}</p>
        <p class="text-base-content/80">
          {{ t('admin.density.lastRecomputationAfterSaving') }}<template v-if="status.auto.lastSave">{{ t('admin.density.nearbyChanged', { finishedAt: fmtTime(status.auto.lastSave.finishedAt), region: status.auto.lastSave.region, nChanged: status.auto.lastSave.nChanged }) }}</template><template v-else>{{ t('edit.class.noneYet') }}</template>{{ t('admin.density.nextScheduleFullRecomputationOnly', { nextScheduleAt: fmtTime(status.auto.nextScheduleAt) }) }}
        </p>
      </template>
      <div class="flex flex-wrap items-center gap-x-4 gap-y-1">
        <label v-for="k in AUTO_KEYS" :key="k" class="flex items-center gap-1" :title="autoSetting(k)?.description">
          {{ k === 'map.density_quiet_min' ? t('admin.density.quietTimeAfterSaving') : t('admin.density.scheduleEvery') }}
          <input v-model="autoForm[k]" type="number" step="1" class="w-20 rounded border bg-base-100 px-1"
                 :class="autoBad(k) ? 'border-error' : 'border-base-content/30'" :data-testid="`density-auto-${k}`" @keydown.enter="saveAuto(k)" />
          {{ autoSetting(k)?.unit }}{{ k === 'map.density_quiet_min' ? t('admin.density.thenRecomputeNearby') : t('admin.density.checkEverythingOnce') }}
          <button v-if="autoDirty(k)" type="button" class="btn-solid rounded px-2" :disabled="autoBad(k)" @click="saveAuto(k)">{{ t('edit.save') }}</button>
        </label>
      </div>
    </div>

    <!-- 算法與參數 -->
    <div class="flex flex-col gap-2 rounded border border-base-content/15 p-3 text-sm" data-testid="density-form">
      <h3 class="font-semibold">{{ t('admin.density.algorithmParameters') }}</h3>
      <div class="flex flex-wrap gap-3" role="radiogroup" :aria-label="t('admin.density.algorithm')">
        <label v-for="(name, a) in DENSITY_ALGOS" :key="a" class="flex items-center gap-1">
          <input v-model.number="form.algo" type="radio" name="density-algo" :value="Number(a)" :data-testid="`density-algo-${a}`" />{{ name }}
        </label>
      </div>
      <p class="text-xs text-base-content/70">
        <template v-if="form.algo === 1">{{ t('admin.density.eachLevelViewDividedInto') }}</template>
        <template v-else-if="form.algo === 2">{{ t('admin.density.eachLevelPointDoesNot') }}</template>
        <template v-else>{{ t('admin.density.useCategoriesAppearanceNameLevels') }}</template>
        {{ t('admin.density.everythingDecidedOnlyBetweenCategory') }}
      </p>
      <table v-if="shownParams.length" class="min-w-max">
        <tbody>
          <tr v-for="p in shownParams" :key="p.key" class="align-top">
            <td class="max-w-md py-1 pe-3">
              <div>{{ settingOf(p.key)?.description }}</div>
              <div class="font-mono text-xs text-base-content/60">{{ settingOf(p.key)?.key }}</div>
            </td>
            <td class="py-1 whitespace-nowrap">
              <input v-model="form.params[p.key]" type="number" step="1"
                     class="w-24 rounded border bg-base-100 px-1" :class="outOfRange(p.key) ? 'border-error' : 'border-base-content/30'"
                     :aria-invalid="outOfRange(p.key)" :data-testid="`density-param-${p.key}`" />
              {{ settingOf(p.key)?.unit }}
              <span class="text-xs text-base-content/60">{{ t('common.paren', { text: t('common.range', { from: settingOf(p.key)?.minValue, to: settingOf(p.key)?.maxValue }) }) }}</span>
            </td>
          </tr>
        </tbody>
      </table>
      <div class="flex flex-wrap items-center gap-2">
        <button v-if="form.algo !== 0" type="button" class="rounded border border-base-content/30 px-3 py-1" :disabled="!!busy || !formValid"
                data-testid="density-preview" @click="runPreview">{{ busy === 'preview' ? t('admin.density.computingAbout3S') : t('edit.georef.preview') }}</button>
        <template v-if="!confirmApply">
          <button type="button" class="btn-solid rounded px-3 py-1" :disabled="!!busy || !canApply" data-testid="density-apply"
                  @click="confirmApply = true">{{ form.algo === 0 ? t('admin.density.applyOff') : t('admin.density.applyRecomputeFull') }}</button>
        </template>
        <template v-else>
          <span>{{ form.algo === 0 ? t('admin.density.mapGoesBackCategoryRules') : t('admin.density.theseParametersWillSavedWhole', { changed: preview ? t('admin.density.levelsMapWillChange', { changed: preview.changed }) : '' }) }}</span>
          <button type="button" class="btn-solid rounded px-3 py-1" :disabled="!!busy" data-testid="density-apply-confirm" @click="apply">
            {{ busy === 'apply' ? t('edit.working') : t('edit.refImage.ok') }}</button>
          <button type="button" class="px-2 underline" :disabled="!!busy" @click="confirmApply = false">{{ t('common.cancel') }}</button>
        </template>
        <span v-if="form.algo !== 0 && !canApply && formValid && !busy" class="text-xs text-base-content/70">{{ t('admin.density.pressPreviewFirstSeeHow') }}</span>
        <span v-else-if="!formChanged && !status?.needsRecompute && form.algo !== 0" class="text-xs text-base-content/70">{{ t('admin.density.sameCurrentSettings') }}</span>
      </div>
    </div>

    <!-- 預覽 -->
    <div v-if="preview" class="flex flex-col gap-2 rounded border border-primary/50 p-3 text-sm" data-testid="density-preview-result">
      <h3 class="font-semibold">{{ t('admin.density.preview', { algo: DENSITY_ALGOS[preview.algo], params: paramText(preview.params) }) }}</h3>
      <p data-testid="density-preview-summary">
        {{ t('admin.density.landmarkPointsMapAfterApplying', { items: preview.items }) }} <b>{{ preview.changed }}</b> {{ t('admin.density.changeLevelIconsEarlierLater', { earlier: preview.earlier, later: preview.later, labelEarlier: preview.labelEarlier, labelLater: preview.labelLater, seconds: preview.seconds }) }}
      </p>
      <div class="overflow-x-auto">
        <table class="min-w-max" data-testid="density-preview-zoom">
          <thead>
            <tr class="border-b border-base-content/20 text-left">
              <th class="px-2">{{ t('admin.density.level') }}</th><th class="px-2">{{ t('admin.density.appearLevelNowAfterApplying') }}</th><th class="px-2">{{ t('admin.density.namesLevelNowAfterApplying') }}</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="z in preview.zoom" :key="z.z" class="border-b border-base-content/10">
              <td class="px-2">z{{ z.z }}{{ z.z === 11 ? t('admin.density.earlier') : '' }}</td>
              <td class="px-2" :class="z.iconsNow !== z.iconsNew ? 'font-semibold' : ''">{{ diff(z.iconsNow, z.iconsNew) }}</td>
              <td class="px-2" :class="z.labelsNow !== z.labelsNew ? 'font-semibold' : ''">{{ diff(z.labelsNow, z.labelsNew) }}</td>
            </tr>
          </tbody>
        </table>
      </div>
      <details v-if="preview.changes.length" data-testid="density-preview-changes">
        <summary class="cursor-pointer">{{ t('admin.density.landmarksChangeLargestLevelDifference', { n: preview.changed > preview.changes.length ? t('admin.density.firstListed', { n: preview.changes.length }) : '' }) }}</summary>
        <div class="max-h-96 overflow-auto">
          <table class="min-w-max">
            <thead class="sticky top-0 bg-base-100">
              <tr class="border-b border-base-content/20 text-left">
                <th class="px-2">{{ t('query.field.name') }}</th><th class="px-2">{{ t('filter.type') }}</th><th class="px-2">{{ t('admin.density.township') }}</th><th class="px-2">{{ t('admin.density.appearanceLevel') }}</th><th class="px-2">{{ t('admin.density.nameLevel') }}</th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="c in preview.changes" :key="c.id" class="border-b border-base-content/10">
                <td class="px-2">{{ c.name ?? `#${c.id}` }}</td>
                <td class="px-2">{{ c.typeName ?? '—' }}</td>
                <td class="px-2">{{ c.townName ?? '—' }}</td>
                <td class="px-2">{{ diff(c.minNow, c.minNew) }}</td>
                <td class="px-2">{{ diff(c.labelNow, c.labelNew) }}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </details>
    </div>

    <!-- 地圖上各級的筆數（沒有預覽時） -->
    <div v-else-if="status" class="flex flex-col gap-1 rounded border border-base-content/15 p-3 text-sm" data-testid="density-zoom">
      <h3 class="font-semibold">{{ t('admin.density.landmarkPointsLevelMap') }}</h3>
      <table class="min-w-max">
        <thead>
          <tr class="border-b border-base-content/20 text-left"><th class="px-2">{{ t('admin.density.level') }}</th><th class="px-2">{{ t('admin.density.appearLevel') }}</th><th class="px-2">{{ t('admin.density.namesLevel') }}</th></tr>
        </thead>
        <tbody>
          <tr v-for="z in status.zoom" :key="z.z" class="border-b border-base-content/10">
            <td class="px-2">z{{ z.z }}{{ z.z === 11 ? t('admin.density.earlier') : '' }}</td><td class="px-2">{{ z.icons }}</td><td class="px-2">{{ z.labels }}</td>
          </tr>
        </tbody>
      </table>
    </div>

    <!-- 重算紀錄 -->
    <div class="flex flex-col gap-1 rounded border border-base-content/15 p-3 text-sm" data-testid="density-runs">
      <h3 class="font-semibold">{{ t('admin.density.recomputationLog') }}</h3>
      <p v-if="!runs.length" class="text-base-content/70">{{ t('admin.density.noRecomputationYet') }}</p>
      <div v-else class="overflow-x-auto">
        <table class="min-w-max">
          <thead>
            <tr class="border-b border-base-content/20 text-left">
              <th class="px-2">{{ t('admin.density.finished') }}</th><th class="px-2">{{ t('admin.density.source') }}</th><th class="px-2">{{ t('admin.density.algorithm') }}</th><th class="px-2">{{ t('admin.density.scope') }}</th>
              <th class="px-2">{{ t('admin.density.items') }}</th><th class="px-2">{{ t('admin.density.changed') }}</th><th class="px-2">{{ t('admin.density.operator') }}</th><th class="px-2">{{ t('admin.density.parameters') }}</th><th class="px-2">{{ t('admin.density.note') }}</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="r in runs" :key="r.id" class="border-b border-base-content/10">
              <td class="px-2">{{ r.finishedAt ? fmtTime(r.finishedAt) : t('admin.density.notFinished') }}</td>
              <td class="px-2">{{ RUN_SOURCES[r.source] ?? r.source }}</td>
              <td class="px-2">{{ DENSITY_ALGOS[r.algo] ?? r.algo }}</td>
              <td class="px-2">{{ r.note ? '—' : r.scopeIds === null ? t('admin.density.full') : t('admin.density.nearby', { scopeIds: r.scopeIds }) }}</td>
              <td class="px-2">{{ r.nItems ?? '—' }}</td>
              <td class="px-2">{{ r.nChanged ?? '—' }}</td>
              <td class="px-2">{{ r.actor }}</td>
              <td class="px-2 text-xs">{{ paramText(r.params) }}</td>
              <td class="px-2 text-xs">{{ r.note ?? '' }}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    <p class="text-xs text-base-content/70">
      {{ t('admin.density.whenLandmarksAddedChangedArea') }}
    </p>
  </section>
</template>
