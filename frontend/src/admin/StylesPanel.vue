<script setup lang="ts">
// 樣式管理（後台第 3 階段；決策紀錄第 19 條補充）。樣式存在資料庫（core.map_style），前端從 /api/map-style 讀：
// 這裡改了，使用者重新整理地圖就看到（不必部署；樣式在前端套用，也不必重產圖磚）。
// 內容的規則在資料庫（core.map_style_valid）；這裡的表單只產生合規的內容，預覽用地圖同一支樣式函式畫。
// 0048（使用者 2026-10-23）：點可用上傳的 SVG 圖示（單色，用圖示色上色）、圖示外框色與大小；面、線的線型、填充透明度、
// 下層寬線（雙線）；線的流向箭頭（第 23 條：水系中心線）。圖示在這一頁下方上傳、刪除。
import { serverText, t } from '@/shared/i18n'
import { computed, onMounted, reactive, ref, watch } from 'vue'
import type { MapStyleEntry } from '@/shared/map/mapStyle'
import { composeIconSvg, iconDataUrl } from '@/shared/map/svgIcon'
import { SYSTEM_STYLE_USES } from '@/shared/map/outline'
import StylePreview from './StylePreview.vue'
import {
  DASH_NAMES, ICON_NAMES, ROLE_NAMES, buildStyle, fmtTime, sameStyle, styleToForm,
  type AdminApi, type IconRow, type StyleForm, type StyleKind, type StyleRow,
} from './api'

const props = defineProps<{ api: AdminApi }>()

const styles = ref<StyleRow[]>([])
const icons = ref<IconRow[]>([])
const selected = ref<string | null>(null)
const busy = ref(false)
const notice = ref<{ text: string; error: boolean } | null>(null)
const confirmDelete = ref(false)
const cur = computed(() => styles.value.find((s) => s.styleKey === selected.value) ?? null)
/** 圖示代碼 → SVG（預覽用） */
const iconMap = computed(() => Object.fromEntries(icons.value.map((i) => [i.iconKey, i.svg])))

/** 編輯中的內容（表單），存檔前不影響地圖 */
const draft = reactive<StyleForm>(styleToForm('symbol', {}))
const newStyle = reactive({ key: '', kind: 'symbol' as StyleKind })

function fromStyle(s: StyleRow) {
  Object.assign(draft, styleToForm(s.kind, s.style))
}

/** 表單 → 樣式內容（只放資料庫認得的欄位；api.ts 的 buildStyle） */
const toStyle = (kind: StyleKind) => buildStyle(kind, draft)

/** 「用在：便利商店（點）、…」；系統樣式（0066 的選取外框）寫用途 */
const usedLabel = (s: StyleRow) =>
  [SYSTEM_STYLE_USES[s.styleKey], ...s.usedBy.map((u) => `${u.name}${t('common.paren', { text: ROLE_NAMES[u.role] ?? u.role })}`)].filter(Boolean).join(t('common.listSep'))
const inUse = (s: StyleRow) => s.usedBy.length > 0 || s.styleKey in SYSTEM_STYLE_USES
const entryOf = (s: StyleRow) => ({ kind: s.kind, style: s.style }) as MapStyleEntry

const previewEntry = computed<MapStyleEntry | null>(() => (cur.value ? ({ kind: cur.value.kind, style: toStyle(cur.value.kind) } as MapStyleEntry) : null))
// 不看欄位順序（資料庫的 jsonb 會重排欄位）
const dirty = computed(() => !!cur.value && !sameStyle(toStyle(cur.value.kind), cur.value.style))

async function load() {
  try {
    ;[styles.value, icons.value] = await Promise.all([props.api.styles(), props.api.icons()])
    if (!selected.value || !styles.value.some((s) => s.styleKey === selected.value)) selected.value = styles.value[0]?.styleKey ?? null
    if (cur.value) fromStyle(cur.value)
  } catch (e) {
    notice.value = { text: t('admin.styles.couldNotLoadStyles', { message: (e as Error).message }), error: true }
  }
}
watch(selected, () => {
  confirmDelete.value = false
  if (cur.value) fromStyle(cur.value)
})

async function run(text: string, fn: () => Promise<unknown>) {
  busy.value = true
  notice.value = null
  try {
    const r = await fn()
    notice.value = { text: typeof r === 'string' ? r : text, error: false }
    await load()
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = false
    confirmDelete.value = false
  }
}

function save() {
  const s = cur.value!
  return run(t('admin.styles.updatedStyleUsersSeeAfter', { styleKey: s.styleKey }), () => props.api.setStyle(s.styleKey, toStyle(s.kind)))
}
function add() {
  const key = newStyle.key.trim()
  const kind = newStyle.kind
  // 從預設內容開始（新增後再調）
  const base: Record<StyleKind, Record<string, unknown>> = {
    symbol: { icon: 'dot', color: '#5b6b7b', text: { color: '#1f2933', halo: '#ffffff', size: 12 } },
    fill: { fill: '#cccccc', stroke: '#888888', strokeWidth: 1 },
    line: { stroke: '#888888', strokeWidth: 1 },
  }
  return run(t('admin.styles.addedStyleChooseCategoryS', { key }), async () => {
    await props.api.addStyle(key, kind, base[kind])
    newStyle.key = ''
    selected.value = key
  })
}
function remove() {
  const s = cur.value!
  return run(t('admin.styles.deletedStyle', { styleKey: s.styleKey }), async () => {
    await props.api.deleteStyle(s.styleKey)
    selected.value = null
  })
}

// ---------------------------------------------------------------- 圖示（0048）
const newIcon = reactive({ key: '', name: '', svg: '', file: '' })
const iconConfirm = ref<string | null>(null)
async function pickIconFile(e: Event) {
  const f = (e.target as HTMLInputElement).files?.[0]
  newIcon.file = f?.name ?? ''
  newIcon.svg = f ? await f.text() : ''
  if (f && !newIcon.key) newIcon.key = f.name.replace(/\.svg$/i, '').toLowerCase().replace(/[^a-z0-9_.]+/g, '_').replace(/^_+|_+$/g, '')
}
function uploadIcon() {
  const key = newIcon.key.trim()
  return run('', async () => {
    const r = await props.api.saveIcon(key, newIcon.name.trim(), newIcon.svg)
    newIcon.key = ''
    newIcon.name = ''
    newIcon.svg = ''
    newIcon.file = ''
    return t('admin.styles.savedIconChooseUnderStyle', { key, n: r.removed.length ? t('admin.styles.removedWhileCleaning', { removed: r.removed.map(serverText).join(t('common.listSep')) }) : '' })
  })
}
function removeIcon(key: string) {
  return run(t('admin.styles.deletedIcon', { key }), async () => {
    await props.api.deleteIcon(key)
    iconConfirm.value = null
  })
}
/** 圖示清單的小圖：用深灰色＋白色外框畫 */
const iconThumb = (svg: string) => {
  const c = composeIconSvg(svg, { color: '#334155', outline: '#ffffff', px: 28 })
  return c ? iconDataUrl(c) : ''
}

onMounted(load)
</script>

<template>
  <section class="flex flex-col gap-3 lg:flex-row" data-testid="styles-panel">
    <!-- 樣式清單 -->
    <div class="flex flex-col gap-2 lg:w-80">
      <button v-for="s in styles" :key="s.styleKey" type="button" class="flex flex-col gap-1 rounded border p-2 text-left text-sm"
              :class="selected === s.styleKey ? 'border-primary' : 'border-base-content/20'" :data-testid="`style-${s.styleKey}`" @click="selected = s.styleKey">
        <span class="font-mono">{{ s.styleKey }} <span class="text-xs text-base-content/60">{{ s.kind }}</span></span>
        <StylePreview :style-key="s.styleKey" :entry="entryOf(s)" :icons="iconMap" :width="200" :height="56" />
        <span class="text-xs text-base-content/70">{{ inUse(s) ? t('admin.styles.used', { s: usedLabel(s) }) : t('admin.styles.notUsedAnyCategory') }}</span>
      </button>
      <form class="flex flex-wrap items-end gap-2 rounded border border-base-content/15 p-2 text-sm" @submit.prevent="add">
        <span class="basis-full font-semibold">{{ t('admin.styles.addStyle') }}</span>
        <label class="flex flex-col">{{ t('admin.codes.code') }}<input v-model="newStyle.key" class="w-44 rounded border border-base-content/30 bg-base-100 px-2 py-1 font-mono" placeholder="lmk.point.school" required data-testid="new-style-key" /></label>
        <label class="flex flex-col">{{ t('admin.styles.kind') }}
          <select v-model="newStyle.kind" class="rounded border border-base-content/30 bg-base-100 px-1 py-1" data-testid="new-style-kind">
            <option value="symbol">{{ t('admin.styles.pointSymbol') }}</option><option value="fill">{{ t('admin.styles.faceFill') }}</option><option value="line">{{ t('admin.styles.lineLine') }}</option>
          </select>
        </label>
        <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy" data-testid="new-style-add">{{ t('admin.lang.add') }}</button>
      </form>
    </div>

    <div class="flex min-w-0 flex-1 flex-col gap-4 text-sm">
      <p v-if="notice" :class="notice.error ? 'text-error' : 'text-success'" role="status" data-testid="styles-notice">{{ notice.text }}</p>

      <!-- 編輯 -->
      <div v-if="cur && previewEntry" class="flex flex-col gap-3" data-testid="style-editor">
        <h3 class="text-base font-semibold"><span class="font-mono">{{ cur.styleKey }}</span>
          <span class="ms-2 text-sm font-normal text-base-content/60">{{ t('admin.styles.version', { version: cur.version, updatedAt: fmtTime(cur.updatedAt), updatedBy: cur.updatedBy ? `${t('common.sep')}${cur.updatedBy}` : '' }) }}</span></h3>
        <div class="flex flex-col gap-1"><span class="text-xs text-base-content/70">{{ t('admin.styles.previewUpdatesYouChangeMap') }}</span>
          <StylePreview :style-key="cur.styleKey" :entry="previewEntry" :icons="iconMap" :width="320" :height="96" /></div>

        <div v-if="cur.kind === 'symbol'" class="flex flex-wrap items-end gap-3" data-testid="symbol-form">
          <label class="flex flex-col">{{ t('admin.styles.icon') }}
            <select v-model="draft.icon" class="rounded border border-base-content/30 bg-base-100 px-1 py-1" data-testid="sym-icon">
              <option v-for="(n, k) in ICON_NAMES" :key="k" :value="k">{{ n }}</option>
              <option v-for="i in icons" :key="i.iconKey" :value="`svg:${i.iconKey}`">{{ t('admin.styles.uploaded', { nameZh: i.nameZh, iconKey: i.iconKey }) }}</option>
            </select></label>
          <label class="flex flex-col">{{ t('admin.styles.iconColor') }}<input v-model="draft.color" type="color" class="h-8 w-14" data-testid="sym-color" /></label>
          <label class="flex flex-col">{{ t('admin.styles.iconOutlineColor') }}
            <span class="flex items-center gap-1">
              <input :value="draft.outline || '#ffffff'" type="color" class="h-8 w-14" data-testid="sym-outline" @input="draft.outline = ($event.target as HTMLInputElement).value" />
              <button v-if="draft.outline" type="button" class="text-xs underline" @click="draft.outline = ''">{{ t('admin.styles.useDefaultWhite') }}</button>
            </span></label>
          <label class="flex flex-col">{{ t('admin.styles.iconSize840Px') }}
            <input v-model="draft.iconSize" type="number" min="8" max="40" class="w-20 rounded border border-base-content/30 bg-base-100 px-1" data-testid="sym-icon-size" /></label>
          <label class="flex flex-col">{{ t('admin.styles.nameColor') }}<input v-model="draft.textColor" type="color" class="h-8 w-14" /></label>
          <label class="flex flex-col">{{ t('admin.styles.nameHalo') }}<input v-model="draft.halo" type="color" class="h-8 w-14" /></label>
          <label class="flex flex-col">{{ t('admin.styles.nameFontSize824') }}<input v-model.number="draft.size" type="number" min="8" max="24" class="w-20 rounded border border-base-content/30 bg-base-100 px-1" data-testid="sym-size" /></label>
        </div>
        <div v-else class="flex flex-col gap-3" data-testid="fill-form">
          <div class="flex flex-wrap items-end gap-3">
            <label v-if="cur.kind === 'line'" class="flex items-center gap-1"><input v-model="draft.hasFill" type="checkbox" class="checkbox checkbox-xs" />{{ t('admin.styles.fillNotUsedLinesUsually') }}</label>
            <template v-if="cur.kind === 'fill' || draft.hasFill">
              <label class="flex flex-col">{{ t('admin.styles.fillColor') }}<input v-model="draft.fill" type="color" class="h-8 w-14" data-testid="fill-color" /></label>
              <label class="flex flex-col">{{ t('admin.styles.fillTransparency01000') }}
                <span class="flex items-center gap-2">
                  <input v-model.number="draft.fillTransparency" type="range" min="0" max="100" step="5" class="range range-xs w-32" data-testid="fill-transparency" />
                  <span class="w-10">{{ Number(draft.fillTransparency || 0) }}%</span>
                </span></label>
            </template>
          </div>
          <div class="flex flex-wrap items-end gap-3">
            <label v-if="cur.kind === 'fill'" class="flex items-center gap-1"><input v-model="draft.hasStroke" type="checkbox" class="checkbox checkbox-xs" />{{ t('admin.styles.drawOutline') }}</label>
            <template v-if="draft.hasStroke || cur.kind === 'line'">
              <label class="flex flex-col">{{ cur.kind === 'line' ? t('admin.styles.lineColor') : t('admin.styles.outlineColor') }}<input v-model="draft.stroke" type="color" class="h-8 w-14" /></label>
              <label class="flex flex-col">{{ cur.kind === 'line' ? t('admin.styles.lineWidth') : t('admin.styles.outlineWidth') }}{{ t('common.paren', { text: t('common.range', { from: 0, to: 10 }) }) }}<input v-model.number="draft.strokeWidth" type="number" min="0" max="10" step="0.5" class="w-20 rounded border border-base-content/30 bg-base-100 px-1" /></label>
              <label class="flex flex-col">{{ t('admin.styles.lineStyle') }}
                <select v-model="draft.dash" class="rounded border border-base-content/30 bg-base-100 px-1 py-1" data-testid="line-dash">
                  <option v-for="(n, k) in DASH_NAMES" :key="k" :value="k">{{ n }}</option>
                </select></label>
            </template>
          </div>
          <div class="flex flex-wrap items-end gap-3">
            <label class="flex items-center gap-1"><input v-model="draft.hasCasing" type="checkbox" class="checkbox checkbox-xs" data-testid="casing-on" />{{ t('admin.styles.lowerWideLineDoubleLine') }}</label>
            <template v-if="draft.hasCasing">
              <label class="flex flex-col">{{ t('admin.styles.lowerColor') }}<input v-model="draft.casingColor" type="color" class="h-8 w-14" /></label>
              <label class="flex flex-col">{{ t('admin.styles.lowerWidth020Empty') }}<input v-model="draft.casingWidth" type="number" min="0" max="20" step="0.5" class="w-20 rounded border border-base-content/30 bg-base-100 px-1" /></label>
            </template>
          </div>
          <div v-if="cur.kind === 'line'" class="flex flex-wrap items-end gap-3">
            <label class="flex items-center gap-1"><input v-model="draft.hasArrow" type="checkbox" class="checkbox checkbox-xs" data-testid="arrow-on" />{{ t('admin.styles.flowArrowsWaterCenterlines') }}</label>
            <template v-if="draft.hasArrow">
              <label class="flex flex-col">{{ t('admin.styles.arrowColor') }}<input v-model="draft.arrowColor" type="color" class="h-8 w-14" /></label>
              <label class="flex flex-col">{{ t('admin.styles.arrowHalo') }}
                <span class="flex items-center gap-1">
                  <input :value="draft.arrowHalo || '#ffffff'" type="color" class="h-8 w-14" @input="draft.arrowHalo = ($event.target as HTMLInputElement).value" />
                  <button v-if="draft.arrowHalo" type="button" class="text-xs underline" @click="draft.arrowHalo = ''">{{ t('admin.styles.noHalo') }}</button>
                </span></label>
              <label class="flex flex-col">{{ t('admin.styles.size830') }}<input v-model="draft.arrowSize" type="number" min="8" max="30" class="w-16 rounded border border-base-content/30 bg-base-100 px-1" /></label>
              <label class="flex flex-col">{{ t('admin.styles.spacing40400Px') }}<input v-model="draft.arrowSpacing" type="number" min="40" max="400" step="10" class="w-20 rounded border border-base-content/30 bg-base-100 px-1" /></label>
              <label class="flex flex-col">{{ t('admin.styles.offset2020Px') }}<input v-model="draft.arrowOffset" type="number" min="-20" max="20" class="w-16 rounded border border-base-content/30 bg-base-100 px-1" /></label>
            </template>
          </div>
        </div>

        <div class="flex flex-wrap items-center gap-2">
          <button type="button" class="btn-solid rounded px-3 py-1" :disabled="busy || !dirty" data-testid="style-save" @click="save">{{ t('edit.save') }}</button>
          <button v-if="dirty" type="button" class="rounded border border-base-content/30 px-3 py-1" @click="fromStyle(cur)">{{ t('admin.styles.revert') }}</button>
          <span class="text-xs text-base-content/70">{{ t('admin.styles.afterSavingUsersSeeWhen') }}</span>
        </div>

        <div class="flex flex-col gap-1 border-t border-base-content/15 pt-2">
          <span class="text-xs text-base-content/70">
            {{ cur.styleKey in SYSTEM_STYLE_USES ? t('admin.styles.usedSystemStylesCanOnly', { cur: usedLabel(cur) })
               : cur.usedBy.length ? t('admin.styles.usedChangeStyleGoDisplay', { cur: usedLabel(cur) }) : t('admin.styles.notUsedAnyCategoryCan') }}
          </span>
          <template v-if="!inUse(cur)">
            <button v-if="!confirmDelete" type="button" class="self-start rounded border border-base-content/30 px-2" @click="confirmDelete = true">{{ t('edit.feature.delete') }}</button>
            <button v-else type="button" class="self-start rounded border border-error px-2 text-error" :disabled="busy" data-testid="style-delete" @click="remove">{{ t('admin.styles.confirmDeleting', { styleKey: cur.styleKey }) }}</button>
          </template>
        </div>
      </div>

      <!-- 圖示（0048） -->
      <div class="flex flex-col gap-2 rounded border border-base-content/15 p-3" data-testid="icons-panel">
        <h3 class="font-semibold">{{ t('admin.styles.pointIconsUploadSvg') }}</h3>
        <p class="text-xs text-base-content/70">
          {{ t('admin.styles.uploadedSvgsUsedSingleColor') }}
        </p>
        <ul class="flex flex-wrap gap-2">
          <li v-for="i in icons" :key="i.iconKey" class="flex items-center gap-2 rounded border border-base-content/20 px-2 py-1" :data-testid="`icon-${i.iconKey}`">
            <img :src="iconThumb(i.svg)" alt="" width="28" height="28" class="rounded bg-[#f4f1ec]" />
            <span class="flex flex-col"><span>{{ i.nameZh }}</span><span class="font-mono text-xs text-base-content/60">{{ t('admin.styles.version2', { iconKey: i.iconKey, version: i.version }) }}</span>
              <span class="text-xs text-base-content/60">{{ i.usedBy.length ? t('admin.styles.used2', { usedBy: i.usedBy.join(t('common.listSep')) }) : t('admin.styles.notUsedAnyStyle') }}</span></span>
            <template v-if="!i.usedBy.length">
              <button v-if="iconConfirm !== i.iconKey" type="button" class="text-xs underline" @click="iconConfirm = i.iconKey">{{ t('edit.feature.delete') }}</button>
              <button v-else type="button" class="rounded border border-error px-1 text-xs text-error" :disabled="busy" :data-testid="`icon-delete-${i.iconKey}`" @click="removeIcon(i.iconKey)">{{ t('admin.codes.confirmDelete') }}</button>
            </template>
          </li>
          <li v-if="!icons.length" class="text-xs text-base-content/60">{{ t('admin.styles.noUploadedIconsYet') }}</li>
        </ul>
        <form class="flex flex-wrap items-end gap-2" data-testid="icon-upload" @submit.prevent="uploadIcon">
          <label class="flex flex-col">{{ t('admin.styles.svgFile') }}<input type="file" accept=".svg,image/svg+xml" class="text-xs" data-testid="icon-file" @change="pickIconFile" /></label>
          <label class="flex flex-col">{{ t('admin.codes.code') }}<input v-model="newIcon.key" class="w-36 rounded border border-base-content/30 bg-base-100 px-2 py-1 font-mono" placeholder="gas_station" required data-testid="icon-key" /></label>
          <label class="flex flex-col">{{ t('query.field.name') }}<input v-model="newIcon.name" class="w-36 rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="50" :placeholder="t('admin.styles.gasStation')" required data-testid="icon-name" /></label>
          <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy || !newIcon.svg" data-testid="icon-save">{{ t('admin.styles.upload') }}</button>
          <span class="text-xs text-base-content/60">{{ t('admin.styles.sameCodeIconUpdatedStyles') }}</span>
        </form>
      </div>
    </div>
  </section>
</template>
