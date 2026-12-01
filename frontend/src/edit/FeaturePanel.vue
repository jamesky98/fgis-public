<script setup lang="ts">
// 屬性頁籤的統一面板（22-4a 第三步，0064；決策紀錄第 26 條 2026-10-29「a3 的做法」）：地標、建物、水系同一個面板，
// 第 1 區「基本資料」所有種類都一樣（名稱、簡稱、狀態、存在時間），第 2 區「分類與形狀」、形狀操作、第 3 區「關係」由編輯頁放進預設的 slot。
// 規則在資料庫：這裡只收集表單，按頁籤上方的「儲存」（或表單裡按 Enter）才送出。取代 LandmarkPanel、BuildingPanel、WaterPanel。
import { t } from '@/shared/i18n'
import type { DatePrec, StatusOption } from '@/shared/edit/api'

/** 基本資料：三種表單（LandmarkForm、BuildingForm、WaterForm）都有這幾欄（0064） */
export type BasicFields = {
  name: string | null; shortName: string | null; status: string
  /** 英文名稱（0107；決策紀錄第 40 條）：通用編輯的表單才有 */
  nameEn?: string | null
  existFrom: string | null; existFromPrec: DatePrec | null; existTo: string | null; existToPrec: DatePrec | null
}

const form = defineModel<BasicFields>({ required: true })
const confirmDelete = defineModel<boolean>('confirmDelete', { default: false })
withDefaults(defineProps<{
  /** 圖層的名稱（地標、建物、水系）；新增時標題寫「新增…」 */
  kindLabel: string
  isNew: boolean
  version: number | null
  updatedBy: string | null
  statuses: StatusOption[]
  busy: boolean
  /** 基本資料底下的提醒（同名、自動配對待確認、共用的形狀…）；只提醒，不擋存檔 */
  notes: { key: string; text: string }[]
  loadError?: string | null
  /** 「刪除…」確認鈕的文字（地標改為歇業、建物與水系改為已消失）；null＝不能刪（新增中、已不是使用中） */
  deleteLabel: string | null
  /** 0122：沒有 feat_edit（只能看）：基本資料不能改、沒有刪除 */
  readonly?: boolean
}>(), { readonly: false, loadError: null })
const emit = defineEmits<{ save: []; remove: [] }>()
const PREC = [
  { v: 'D', label: t('edit.feature.day') },
  { v: 'M', label: t('edit.feature.month') },
  { v: 'Y', label: t('edit.feature.year') },
] as const
</script>

<template>
  <form class="flex flex-col gap-2 text-sm" data-testid="feature-form" @submit.prevent="emit('save')">
    <div class="flex items-baseline gap-2">
      <h2 class="font-semibold">{{ isNew ? t('edit.feature.add', { kindLabel }) : kindLabel }}</h2>
      <span v-if="!isNew && version !== null" class="text-xs text-base-content/60">{{ t('edit.feature.version', { version }) }}<template v-if="updatedBy">{{ t('common.sep') }}{{ updatedBy }}</template></span>
    </div>
    <p v-if="loadError" class="text-error" role="alert">{{ loadError }}</p>

    <!-- 第 1 區「基本資料」：所有種類都一樣（0064）；屬性格線 .prop-grid（使用者 2026-10-19） -->
    <fieldset class="contents" :disabled="readonly" data-testid="f-basic">
    <section class="prop-grid" :aria-label="t('edit.feature.basicData')">
      <div class="prop-section">{{ t('edit.feature.basicData') }}</div>
      <label class="prop-name" for="f-name">{{ t('query.field.name') }}</label>
      <div class="prop-value"><input id="f-name" v-model="form.name" maxlength="200" data-testid="f-name" /></div>
      <label class="prop-name" for="f-short" :title="t('edit.feature.usedWhenThereNotEnough')">{{ t('query.field.shortName') }}</label>
      <div class="prop-value"><input id="f-short" v-model="form.shortName" maxlength="50" :placeholder="t('edit.feature.usedWhenThereNotEnough')" data-testid="f-short" /></div>
      <!-- 英文名稱（0107；使用者 2026-11-23：主要名稱是當地語言，輔助名稱是英文）：英文介面的地圖標這個名稱，沒有就標主要名稱 -->
      <template v-if="form.nameEn !== undefined">
        <label class="prop-name" for="f-name-en" :title="t('edit.feature.mapEnglishInterfaceShowsName')">{{ t('edit.feature.englishName') }}</label>
        <div class="prop-value"><input id="f-name-en" v-model="form.nameEn" maxlength="200" lang="en" :placeholder="t('edit.feature.leaveEmptyIfNone')" data-testid="f-name-en" /></div>
      </template>
      <label class="prop-name" for="f-status">{{ t('filter.status') }}</label>
      <div class="prop-value">
        <select id="f-status" v-model="form.status" data-testid="f-status">
          <option v-for="s in statuses" :key="s.code" :value="s.code">{{ s.name }}</option>
        </select>
      </div>
      <label class="prop-name" for="f-from">{{ t('edit.feature.existenceStart') }}</label>
      <div class="prop-value">
        <input id="f-from" v-model="form.existFrom" type="date" data-testid="f-from" />
        <select v-model="form.existFromPrec" class="max-w-16" :disabled="!form.existFrom" :aria-label="t('edit.feature.precisionStartDate')">
          <option v-for="p in PREC" :key="p.v" :value="p.v">{{ p.label }}</option>
        </select>
      </div>
      <label class="prop-name" for="f-to">{{ t('edit.feature.existenceEnd') }}</label>
      <div class="prop-value">
        <input id="f-to" v-model="form.existTo" type="date" data-testid="f-to" />
        <select v-model="form.existToPrec" class="max-w-16" :disabled="!form.existTo" :aria-label="t('edit.feature.precisionEndDate')">
          <option v-for="p in PREC" :key="p.v" :value="p.v">{{ p.label }}</option>
        </select>
      </div>
      <p v-for="n in notes" :key="n.key" class="prop-full text-xs text-warning" :data-testid="`f-note-${n.key}`">{{ n.text }}</p>
    </section>
    </fieldset>

    <!-- 第 2 區「分類與形狀」、形狀操作、第 3 區「關係」：由編輯頁放進來 -->
    <slot />

    <!-- 儲存、取消在頁籤上方的常駐列（使用者 2026-10-19）；表單裡按 Enter 照樣儲存 -->
    <div v-if="deleteLabel && !readonly" class="mt-1 flex items-center gap-2">
      <button v-if="!confirmDelete" type="button" class="ms-auto px-2 py-1 text-error underline" @click="confirmDelete = true">{{ t('edit.feature.delete') }}</button>
      <button v-else type="button" class="ms-auto rounded border border-error px-2 py-1 text-error" :disabled="busy" data-testid="f-delete" @click="emit('remove')">
        {{ deleteLabel }}
      </button>
    </div>
  </form>
</template>
