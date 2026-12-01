<script setup lang="ts">
// 屬性頁籤第 2 區「分類與形狀」（22-4a 第二步，0063；設計稿方案 C https://claude.ai/artifact/2TeNUMn8UiruShA8NMv1hg）：
// 主分類、次要分類照舊用下拉選單（樹的第一層），底下是分類允許的形狀種類與形狀、屬性欄位（兩欄對齊）。
// 取代原本面板上的主分類、次要分類與「分類屬性」（使用者 2026-10-29：拿掉舊的，只留樹）。按面板的「儲存」時一起存。
// 只負責畫與收集表單；資料、顯示與修改形狀在 App.vue
import { t } from '@/shared/i18n'
import { computed } from 'vue'
import { CircleDot, Eye, Hexagon, ListTree, Pencil, Plus, Spline, Tag, X } from '@lucide/vue'
import { missingRequired, type AttrField, type AttrForm, type ClassAttrs } from '@/shared/attrs'
import type { Shape } from '@/shared/edit/api'
import type { ClassRow, ShapeKind } from './classTree'

/** 下拉選單的一個選項 */
export type TypeChoice = { code: string; label: string; depth: number; selectable: boolean }

const primary = defineModel<string>('primary', { required: true })
const extras = defineModel<string[]>('extras', { default: () => [] })
const attrForm = defineModel<AttrForm>('attrForm', { required: true })
const props = withDefaults(defineProps<{
  rows: ClassRow[]
  /** 主分類的選項；allowEmpty：可以不選（建物的型態不明） */
  choices: TypeChoice[]
  allowEmpty?: string
  /** 次要分類的選項；null＝這一類不能有次要分類（建物、水系目前） */
  extraChoices: TypeChoice[] | null
  attrClasses: ClassAttrs[] | null
  loading: boolean
  error: string | null
  typesChanged: boolean
  /** 這個形狀能不能在這裡直接修改（屬於目前選的那一筆、有現成的修改工具） */
  editable: (s: Shape) => boolean
  /** 0122：沒有 feat_edit（只能看）：分類、屬性不能改，沒有加減形狀與分類的按鈕；顯示對象照常 */
  readonly?: boolean
}>(), { readonly: false })
const emit = defineEmits<{
  toggle: [key: string]
  show: [shape: Shape]
  edit: [shape: Shape]
  add: [kind: ShapeKind]
  /** 拿掉這個形狀（a3：地標的區塊；按儲存才生效） */
  remove: [shape: Shape]
}>()

const ICON = { pt: CircleDot, ln: Spline, ar: Hexagon }
const COLOR: Record<ShapeKind, string> = { pt: 'text-primary', ln: 'text-info', ar: 'text-teal-700' }
const nameOf = (list: TypeChoice[], code: string) => list.find((t) => t.code === code)?.label.split(' › ').pop() ?? code
const addable = computed(() =>
  (props.extraChoices ?? []).filter((t) => t.code !== primary.value && !extras.value.includes(t.code) && t.selectable))
function addExtra(e: Event) {
  const el = e.target as HTMLSelectElement
  if (el.value) extras.value = [...extras.value, el.value]
  el.value = ''
}
const removeExtra = (code: string) => { extras.value = extras.value.filter((c) => c !== code) }
const missing = computed(() => (props.attrClasses ? missingRequired(props.attrClasses, attrForm.value) : []))

// 屬性欄位（與原本的分類屬性表單（ClassAttrsForm.vue，0043，已拿掉）相同的做法：直接改表單物件裡的那一格；連續輸入時不要每次換新物件，見踩過的坑）
const val = (c: ClassAttrs, f: AttrField) => attrForm.value[c.typeCode]?.[String(f.id)] ?? ''
function set(c: ClassAttrs, f: AttrField, v: string) {
  const row = attrForm.value[c.typeCode] ?? (attrForm.value[c.typeCode] = {})
  row[String(f.id)] = v
}
/** 代碼表裡沒有（選項停用了）但已填的值：照樣列出，免得一打開表單就被清掉 */
const staleCode = (c: ClassAttrs, f: AttrField) => {
  const v = val(c, f)
  return v !== '' && !(f.items ?? []).some((i) => i.code === v) ? v : null
}
const fid = (r: ClassRow) => `cls-f-${r.attrClass!.typeCode}-${r.field!.id}`
</script>

<template>
  <section class="cls-tree rounded border border-base-content/20 text-sm" :aria-label="t('edit.class.categoryShape')" data-testid="class-tree">
    <h3 class="border-b border-base-content/15 bg-base-200/40 px-2 py-1.5 font-semibold">
      {{ t('edit.class.categoryShape') }}<span class="ms-2 text-xs font-normal text-base-content/60">{{ t('edit.class.categoryShapeAttributes') }}</span>
    </h3>
    <p v-if="typesChanged" class="px-2 pt-1 text-xs text-warning" data-testid="attrs-types-changed">
      {{ t('edit.class.categoryChangedFieldsNewCategory') }}
    </p>
    <p v-if="error" class="px-2 py-1 text-error" role="alert">{{ error }}</p>
    <div role="tree" :aria-label="t('edit.class.categoryShape')" class="py-1">
      <div v-for="r in rows" :key="r.key" role="treeitem" :aria-level="r.level" :aria-expanded="r.expandable ? r.open : undefined"
           class="cls-row flex items-center gap-1 px-2" :class="[r.kind === 'class' ? (r.cls?.isPrimary ? 'bg-primary/10' : 'bg-base-200/50') : '',
                                                               r.kind === 'field' ? 'min-h-[30px]' : 'min-h-[26px]', r.hit ? 'outline outline-2 -outline-offset-2 outline-warning' : '']"
           :data-testid="`cls-${r.key}`">
        <span v-for="(c, i) in r.cells" :key="i" aria-hidden="true" class="rel-cell">
          <span v-if="c.v !== 'none'" class="rel-v" :class="c.v === 'half' ? 'rel-half' : ''" />
          <span v-if="c.h" class="rel-h" :class="r.expandable ? '' : 'rel-h-long'" />
        </span>
        <button v-if="r.expandable" type="button" class="rel-box" :aria-label="`${r.open ? t('edit.class.collapse') : t('edit.class.expand')}${r.label}`" @click="emit('toggle', r.key)">
          {{ r.open ? '−' : '+' }}
        </button>
        <Tag v-if="r.kind === 'class'" :size="16" class="shrink-0 text-primary" aria-hidden="true" />
        <component :is="ICON[r.shapeKind]" v-else-if="r.shapeKind" :size="16" class="shrink-0" :class="COLOR[r.shapeKind]" aria-hidden="true" />
        <ListTree v-else-if="r.kind === 'attrs'" :size="16" class="shrink-0" :class="r.muted ? 'text-base-content/30' : 'text-base-content/60'" aria-hidden="true" />
        <span v-if="r.tag" class="shrink-0 rounded bg-base-200 px-1.5 text-xs leading-4">{{ r.tag }}</span>

        <!-- 分類：主分類是下拉，次要分類是名稱＋拿掉 -->
        <template v-if="r.kind === 'class' && r.cls">
          <span class="w-16 shrink-0 font-semibold">{{ r.label }}</span>
          <select v-if="r.cls.isPrimary" v-model="primary" class="min-w-0 flex-1" :aria-label="t('edit.class.primaryCategory')" data-testid="cls-primary" :required="!allowEmpty" :disabled="readonly">
            <option value="" :disabled="!allowEmpty">{{ allowEmpty ?? t('edit.bare.choose') }}</option>
            <option v-for="ty in choices" :key="ty.code" :value="ty.code" :disabled="!ty.selectable && ty.code !== primary">
              {{ '　'.repeat(ty.depth) }}{{ ty.label.split(' › ').pop() }}{{ ty.selectable ? '' : t('edit.class.beingReorganizedPleaseChangeCategory') }}
            </option>
          </select>
          <template v-else>
            <span class="min-w-0 flex-1 truncate">{{ nameOf(extraChoices ?? [], r.cls.code) }}</span>
            <button v-if="!readonly" type="button" class="cls-btn" :title="t('edit.class.removeSecondaryCategory', { code: nameOf(extraChoices ?? [], r.cls.code) })"
                    :aria-label="t('edit.class.removeSecondaryCategory2', { code: nameOf(extraChoices ?? [], r.cls.code) })" :data-testid="`cls-remove-${r.cls.code}`" @click="removeExtra(r.cls.code)">
              <X :size="12" aria-hidden="true" />
            </button>
          </template>
        </template>

        <!-- 屬性欄位：欄位名稱固定寬度、輸入框拉滿 -->
        <template v-else-if="r.kind === 'field' && r.field && r.attrClass">
          <label class="w-24 shrink-0 truncate" :for="fid(r)" :title="r.field.note ?? r.field.name">
            {{ r.field.name }}<span v-if="r.field.required" class="text-warning">＊</span>
          </label>
          <select v-if="r.field.dataType === 'bool'" :id="fid(r)" class="min-w-0 flex-1" :value="val(r.attrClass, r.field)"
                  :data-testid="`attr-input-${r.field.code}`" :disabled="readonly" @change="set(r.attrClass, r.field, ($event.target as HTMLSelectElement).value)">
            <option value="">{{ t('edit.class.notFilled') }}</option><option value="true">{{ t('common.yes') }}</option><option value="false">{{ t('common.no') }}</option>
          </select>
          <select v-else-if="r.field.dataType === 'code'" :id="fid(r)" class="min-w-0 flex-1" :value="val(r.attrClass, r.field)"
                  :data-testid="`attr-input-${r.field.code}`" :disabled="readonly" @change="set(r.attrClass, r.field, ($event.target as HTMLSelectElement).value)">
            <option value="">{{ t('edit.class.notFilled') }}</option>
            <option v-for="i in r.field.items ?? []" :key="i.code" :value="i.code">{{ i.name }}</option>
            <option v-if="staleCode(r.attrClass, r.field)" :value="staleCode(r.attrClass, r.field)!">{{ t('edit.class.retiredOption', { field: r.field.label ?? staleCode(r.attrClass, r.field) }) }}</option>
          </select>
          <input v-else-if="r.field.dataType === 'date'" :id="fid(r)" type="date" class="min-w-0 flex-1" :value="val(r.attrClass, r.field)"
                 :data-testid="`attr-input-${r.field.code}`" :disabled="readonly" @input="set(r.attrClass, r.field, ($event.target as HTMLInputElement).value)" />
          <input v-else-if="r.field.dataType === 'number' || r.field.dataType === 'integer'" :id="fid(r)" type="number" class="min-w-0 flex-1"
                 :step="r.field.dataType === 'integer' ? 1 : 'any'" :min="r.field.minValue ?? undefined" :max="r.field.maxValue ?? undefined"
                 :value="val(r.attrClass, r.field)" :data-testid="`attr-input-${r.field.code}`" :disabled="readonly"
                 @input="set(r.attrClass, r.field, ($event.target as HTMLInputElement).value)" />
          <input v-else :id="fid(r)" class="min-w-0 flex-1" :value="val(r.attrClass, r.field)" :maxlength="r.field.maxLength ?? 500"
                 :data-testid="`attr-input-${r.field.code}`" :disabled="readonly" @input="set(r.attrClass, r.field, ($event.target as HTMLInputElement).value)" />
          <span v-if="r.field.unit" class="shrink-0 text-xs text-base-content/60">{{ r.field.unit }}</span>
        </template>

        <template v-else>
          <span class="min-w-0 shrink truncate ps-0.5" :class="[r.kind === 'group' || r.kind === 'attrs' ? 'font-semibold' : '', r.muted ? 'text-base-content/50' : '',
                                                                 r.kind === 'empty' ? 'italic' : '']">{{ r.label }}</span>
          <span v-if="r.count !== null" class="shrink-0 rounded-full bg-base-200 px-1.5 text-xs">{{ r.count }}</span>
          <span class="min-w-0 flex-1 truncate text-xs text-base-content/60">{{ r.kind === 'attrs' && loading ? t('edit.class.loading') : r.note }}</span>
          <template v-if="r.kind === 'shape' && r.shape">
            <button type="button" class="cls-btn text-primary" :title="t('edit.class.show')" :aria-label="t('edit.class.showShape', { label: r.label })" :data-testid="`cls-show-${r.shape.geomId}`"
                    @click="emit('show', r.shape)">
              <Eye :size="14" aria-hidden="true" />
            </button>
            <button v-if="editable(r.shape)" type="button" class="cls-btn" :title="t('edit.class.editShapeMap')" :aria-label="t('edit.class.editShape', { label: r.label })"
                    :data-testid="`cls-edit-${r.shape.geomId}`" @click="emit('edit', r.shape)">
              <Pencil :size="13" aria-hidden="true" />
            </button>
            <button v-if="r.removable && !readonly" type="button" class="cls-btn" :title="t('edit.class.removeTakesEffectWhenYou', { tag: r.tag })" :aria-label="t('edit.class.remove', { tag: r.tag, label: r.label })"
                    :data-testid="`cls-remove-shape-${r.shape.geomId}`" @click="emit('remove', r.shape)">
              <X :size="12" aria-hidden="true" />
            </button>
          </template>
          <button v-if="r.add && r.shapeKind && !readonly" type="button" class="shrink-0 rounded border border-base-content/25 bg-base-100 px-2 py-0.5 text-xs"
                  :data-testid="`cls-add-${r.shapeKind}`" @click="emit('add', r.shapeKind)">
            <Plus :size="12" class="inline" aria-hidden="true" />{{ r.add.replace(/^＋\s*/, '') }}
          </button>
        </template>
      </div>
    </div>
    <div v-if="extraChoices && !readonly" class="flex items-center gap-2 border-t border-base-content/15 px-2 py-1.5">
      <label class="shrink-0 text-xs" for="cls-add-extra">{{ t('edit.class.addSecondaryCategory') }}</label>
      <select id="cls-add-extra" class="min-w-0 flex-1" data-testid="cls-add-extra" @change="addExtra">
        <option value="">{{ t('edit.class.chooseCategory') }}</option>
        <option v-for="t in addable" :key="t.code" :value="t.code">{{ '　'.repeat(t.depth) }}{{ t.label.split(' › ').pop() }}</option>
      </select>
    </div>
    <p v-if="missing.length" class="px-2 pb-1 text-xs text-warning" data-testid="attrs-missing">{{ t('edit.class.requiredFieldsNotFilledYet', { missing: missing.join(t('common.listSep')) }) }}</p>
  </section>
</template>

<style scoped>
/* 導引線與方框照關係樹（RelationTree.vue）：每一層一格 18px、點虛線 */
.rel-cell { position: relative; flex: 0 0 18px; align-self: stretch; }
.rel-v { position: absolute; left: 8px; top: 0; bottom: 0; border-left: 1px dotted color-mix(in oklab, var(--color-base-content) 45%, transparent); }
.rel-half { bottom: 50%; }
.rel-h { position: absolute; left: 8px; right: 0; top: 50%; border-top: 1px dotted color-mix(in oklab, var(--color-base-content) 45%, transparent); }
.rel-h-long { right: -6px; }
.rel-box {
  flex: 0 0 auto; width: 13px; height: 13px; margin-right: 4px; padding: 0; line-height: 10px; font-size: 11px; text-align: center;
  border: 1px solid color-mix(in oklab, var(--color-base-content) 45%, transparent); border-radius: 2px;
  background: var(--color-base-100); color: var(--color-base-content); font-family: ui-monospace, Consolas, monospace; cursor: pointer;
}
.cls-btn {
  flex: 0 0 auto; width: 26px; height: 24px; display: inline-flex; align-items: center; justify-content: center;
  border: 1px solid color-mix(in oklab, var(--color-base-content) 25%, transparent); border-radius: 4px; background: var(--color-base-100);
}
.cls-row select, .cls-row input { padding: 1px 4px; border: 1px solid color-mix(in oklab, var(--color-base-content) 25%, transparent); border-radius: 4px; background: var(--color-base-100); }
</style>
