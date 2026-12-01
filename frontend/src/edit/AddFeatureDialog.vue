<script setup lang="ts">
// 新增圖徵對話窗（使用者 2026-11-24：圖層清單的［＋］欄拿掉，改成右側儲存列的［新增］統一新增圖徵，「可以選擇哪種類型」）。
// 由上而下：選種類（照圖層清單的群組，例如「交通 › 中心線」；沒有形狀的圖徵在最後）→ 有分類的先選分類（同原本按［＋］後的「先選分類」）→
// ［在地圖上畫］。地標照舊先放點、再在屬性面板選分類。隱藏中的圖層、放大不夠時不能選，寫原因。
import { computed, ref, watch } from 'vue'
import { t } from '@/shared/i18n'
import type { Kind } from '@/shared/edit/api'
import type { LayerGroup } from './layerPanel'
import type { RowKey } from './editSettings'

const props = defineProps<{
  groups: LayerGroup[]
  /** 能不能開始畫（放大到能編輯的級數、系統參數讀到了） */
  canAdd: boolean
  /** 這一列顯示中嗎（隱藏的圖層不能新增） */
  shown: (key: RowKey) => boolean
  /** 這一種可以選的分類（地標回 null：放點後再選） */
  choices: (kind: Kind) => { code: string; label: string }[] | null
  /** 預設的分類（只有一個、建物預設「建物（型態不明）」） */
  preset: (kind: Kind) => string
}>()
const emit = defineEmits<{ close: []; draw: [kind: Kind, code: string | null]; bare: [] }>()

type Item = { id: string; kind: Kind; label: string; note?: string; reason: string | null }
const items = computed<Item[]>(() =>
  props.groups.flatMap((g) => g.rows.filter((r) => r.add).map((r) => {
    const label = g.rows.length > 1 || g.title !== r.title ? `${g.title} › ${r.title}` : r.title
    const reason = !props.shown(r.key) ? t('edit.layers.hiddenTurnFirst', { title: label }) : !props.canAdd ? t('edit.layers.zoomEditableLevelAdd') : null
    return { id: r.key, kind: r.add!, label, note: r.note, reason }
  })),
)
const BARE = '__bare__'
const pick = ref<string>(items.value.find((i) => !i.reason)?.id ?? BARE)
const item = computed(() => items.value.find((i) => i.id === pick.value) ?? null)
const list = computed(() => (item.value ? props.choices(item.value.kind) : null))
const code = ref('')
watch(item, (it) => (code.value = it ? props.preset(it.kind) : ''), { immediate: true })

const ready = computed(() => pick.value === BARE || (!!item.value && !item.value.reason && (list.value === null || !!code.value)))
function ok() {
  if (!ready.value) return
  if (pick.value === BARE) emit('bare')
  else if (item.value) emit('draw', item.value.kind, list.value === null ? null : code.value)
}
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-labelledby="add-feature-title"
         data-testid="add-feature-dialog" @keydown.esc="emit('close')">
      <form class="flex max-h-[85vh] w-full max-w-md flex-col gap-3 overflow-auto rounded-lg border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-lg"
            @submit.prevent="ok">
        <div class="flex items-center">
          <h2 id="add-feature-title" class="flex-1 text-base font-semibold">{{ t('edit.add.title') }}</h2>
          <button type="button" class="rounded px-1.5 text-base-content/70 hover:bg-base-content/10" :aria-label="t('common.close')" @click="emit('close')">✕</button>
        </div>
        <fieldset class="flex flex-col gap-0.5">
          <legend class="mb-1 font-medium">{{ t('edit.add.kind') }}</legend>
          <label v-for="i in items" :key="i.id" class="flex items-start gap-2 rounded px-1 py-0.5" :class="i.reason ? 'text-base-content/50' : 'hover:bg-base-content/5'"
                 :title="i.reason ?? undefined">
            <input v-model="pick" type="radio" name="add-kind" class="radio radio-xs mt-0.5" :value="i.id" :disabled="!!i.reason" :data-testid="`add-kind-${i.id}`" />
            <span>{{ i.label }}<span v-if="i.note" class="ms-1 text-xs text-base-content/60">{{ t('common.paren', { text: i.note }) }}</span>
              <span v-if="i.reason" class="block text-xs">{{ i.reason }}</span></span>
          </label>
          <label class="mt-1 flex items-start gap-2 rounded border-t border-base-content/10 px-1 pt-1.5 hover:bg-base-content/5">
            <input v-model="pick" type="radio" name="add-kind" class="radio radio-xs mt-0.5" :value="BARE" data-testid="add-kind-bare" />
            <span>{{ t('edit.add.bare') }}<span class="block text-xs text-base-content/60">{{ t('edit.add.bareNote') }}</span></span>
          </label>
        </fieldset>
        <label v-if="item && list" class="flex flex-col gap-1">
          <span class="font-medium">{{ t('filter.type') }}</span>
          <select v-model="code" class="select select-sm" data-testid="add-type">
            <option value="" disabled>{{ t('edit.chooseCategory') }}</option>
            <option v-for="c in list" :key="c.code" :value="c.code">{{ c.label }}</option>
          </select>
          <span v-if="!list.length" class="text-xs text-error">{{ t('edit.add.noCategory') }}</span>
        </label>
        <p v-else-if="item" class="text-xs text-base-content/70">{{ t('edit.add.landmarkNote') }}</p>
        <div class="flex justify-end gap-2">
          <button type="button" class="rounded border border-base-content/30 px-3 py-1" @click="emit('close')">{{ t('common.cancel') }}</button>
          <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="!ready" data-testid="add-ok">{{ pick === BARE ? t('edit.add.next') : t('edit.drawMap') }}</button>
        </div>
      </form>
    </div>
  </Teleport>
</template>
