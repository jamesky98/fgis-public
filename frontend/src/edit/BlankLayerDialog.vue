<script setup lang="ts">
// 新增空的臨時圖層（使用者 2026-11-25「讓使用者從零開始建立向量檔」）：取名稱就建立；
// 之前從零建過、存在這台瀏覽器的（工作檔的鍵 blank- 開頭）列在下面，可以接著編輯或丟掉（丟掉要按兩下）。
// 已經在地圖上的那幾個不列（不能同一個開兩份）。
import { t } from '@/shared/i18n'
import { computed, onMounted, ref } from 'vue'
import { blankKeyOf, blankNameProblem } from './vectorImport'
import { deleteWork, listWorks, type WorkSummary } from './workStore'

// 時間照工作檔對話窗（WorkStoreDialog）的寫法：台灣時間
const fmtTime = (iso: string) => new Date(iso).toLocaleString('zh-TW', { timeZone: 'Asia/Taipei', hour12: false, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' })

const props = defineProps<{ openShas: readonly string[]; crsName: string }>()
const emit = defineEmits<{ create: [name: string]; resume: [key: string]; close: [] }>()

const name = ref('')
const saved = ref<(WorkSummary & { name: string })[] | null>(null)
const failed = ref(false)
const confirmDrop = ref<string | null>(null)
const input = ref<HTMLInputElement>()

const problem = computed(() => (name.value.trim() ? blankNameProblem(name.value) : null))

async function load() {
  const all = await listWorks()
  failed.value = all === null
  saved.value = (all ?? []).flatMap((w) => {
    const b = blankKeyOf(w.key)
    return b && !props.openShas.includes(b.sha256) ? [{ ...w, name: b.name }] : []
  })
}
async function drop(key: string) {
  await deleteWork(key)
  confirmDrop.value = null
  await load()
}
function create() {
  if (blankNameProblem(name.value)) return
  emit('create', name.value.trim())
}

onMounted(() => {
  input.value?.focus()
  void load()
})
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-labelledby="blank-layer-title"
         data-testid="blank-layer-dialog" @keydown.esc="emit('close')">
      <div class="flex max-h-[85dvh] w-full max-w-md flex-col gap-3 rounded border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-xl">
        <div class="flex items-center gap-2">
          <h2 id="blank-layer-title" class="text-base font-semibold">{{ t('edit.blank.title') }}</h2>
          <button type="button" class="ms-auto rounded px-1 text-base-content/70 hover:bg-base-content/10" :aria-label="t('common.close')" @click="emit('close')">✕</button>
        </div>
        <p class="text-xs text-base-content/80">{{ t('edit.blank.introCrs', { crs: crsName }) }}</p>
        <form class="flex flex-col gap-1" @submit.prevent="create">
          <label class="flex flex-col gap-1">{{ t('edit.blank.name') }}
            <input ref="input" v-model="name" maxlength="60" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" data-testid="blank-name" />
          </label>
          <p v-if="problem" class="text-xs text-error" data-testid="blank-name-problem">{{ problem }}</p>
          <div class="flex justify-end gap-2">
            <button type="button" class="rounded border border-base-content/30 px-3 py-1" @click="emit('close')">{{ t('common.cancel') }}</button>
            <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="!name.trim() || !!problem" data-testid="blank-create">{{ t('edit.blank.create') }}</button>
          </div>
        </form>

        <section class="flex min-h-0 flex-col gap-1 border-t border-base-content/15 pt-2" data-testid="blank-saved">
          <h3 class="font-semibold">{{ t('edit.blank.savedTitle') }}</h3>
          <p v-if="saved === null" class="text-base-content/60">{{ t('common.loading') }}</p>
          <p v-else-if="failed" class="text-error">{{ t('edit.blank.cannotRead') }}</p>
          <p v-else-if="!saved.length" class="text-base-content/60">{{ t('edit.blank.noneSaved') }}</p>
          <ul v-else class="min-h-0 overflow-auto">
            <li v-for="w in saved" :key="w.key" class="flex flex-wrap items-center gap-2 border-b border-base-content/10 py-1" :data-testid="`blank-saved-${w.name}`">
              <span class="min-w-0 flex-1 break-all">{{ w.name }}
                <span class="block text-xs text-base-content/60">{{ t('edit.blank.savedAt', { at: fmtTime(w.savedAt), fields: w.fields }) }}</span>
              </span>
              <button type="button" class="rounded border border-base-content/30 px-2" :data-testid="`blank-resume-${w.name}`" @click="emit('resume', w.key)">{{ t('edit.blank.resume') }}</button>
              <button v-if="confirmDrop !== w.key" type="button" class="rounded border border-base-content/30 px-2" @click="confirmDrop = w.key">{{ t('edit.blank.discard') }}</button>
              <button v-else type="button" class="rounded border border-error px-2 text-error" :data-testid="`blank-discard-${w.name}`" @click="drop(w.key)">{{ t('edit.blank.confirmDiscard') }}</button>
            </li>
          </ul>
        </section>
      </div>
    </div>
  </Teleport>
</template>
