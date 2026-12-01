<script setup lang="ts">
// 新增沒有幾何的圖徵（22-4c 第二步 c2，0070 edit.create_bare；決策紀錄第 32 條）：名稱、分類兩欄。
// 兩個入口共用（使用者 2026-11-01 選兩種都要）：編輯操作頁籤的「新增沒有形狀的圖徵…」、關係「歸屬於」的「新增沒有形狀的上級…」
// （這時 childName 是面板上那一筆，新增的同時以 Group 收它）。送出、錯誤訊息在 App.vue
import { t } from '@/shared/i18n'
import { computed, ref } from 'vue'
import type { TypeChoice } from './ClassShapeTree.vue'

const props = defineProps<{
  /** 分類選項（地標、水系；建物不在裡面：建物一定要有建物面） */
  choices: TypeChoice[]
  /** 預設的分類（從關係新增上級時用那一筆的主分類） */
  initialType?: string
  /** 從關係新增上級：新增的同時收這一筆 */
  childName?: string | null
  busy: boolean
}>()
const emit = defineEmits<{ create: [name: string, typeCode: string]; cancel: [] }>()

const name = ref('')
const typeCode = ref(props.initialType && props.choices.some((c) => c.code === props.initialType && c.selectable) ? props.initialType : '')
const ready = computed(() => name.value.trim() !== '' && typeCode.value !== '')
</script>

<template>
  <form class="flex flex-col gap-1.5 rounded border border-base-content/20 px-2 py-1.5 text-sm" :aria-label="t('edit.bare.addFeatureWithoutShape')" data-testid="bare-create"
        @submit.prevent="ready && emit('create', name.trim(), typeCode)">
    <h3 class="font-semibold">{{ childName ? t('edit.bare.addParentWithoutShape') : t('edit.bare.addFeatureWithoutShape') }}</h3>
    <p class="text-xs text-base-content/75">
      {{ t('edit.bare.mapDoesNotDrawShape') }}<template v-if="childName">{{ t('edit.bare.onceAddedBelongs', { childName }) }}</template>
    </p>
    <label class="flex items-center gap-2">
      <span class="w-10 shrink-0">{{ t('query.field.name') }}</span>
      <input v-model="name" class="input input-sm min-w-0 flex-1" maxlength="200" data-testid="bare-name" />
    </label>
    <label class="flex items-center gap-2">
      <span class="w-10 shrink-0">{{ t('filter.type') }}</span>
      <select v-model="typeCode" class="select select-sm min-w-0 flex-1" data-testid="bare-type">
        <option value="" disabled>{{ t('edit.bare.choose') }}</option>
        <option v-for="c in choices" :key="c.code" :value="c.code" :disabled="!c.selectable">{{ '　'.repeat(c.depth) }}{{ c.label.split(' › ').pop() }}</option>
      </select>
    </label>
    <div class="flex gap-2">
      <button type="submit" class="btn-solid rounded px-3 py-0.5" :disabled="busy || !ready" data-testid="bare-submit">{{ t('admin.lang.add') }}</button>
      <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-0.5" data-testid="bare-cancel" @click="emit('cancel')">{{ t('common.cancel') }}</button>
    </div>
  </form>
</template>
