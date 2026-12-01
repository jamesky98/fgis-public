<script setup lang="ts">
// 屬性頁籤第 3 區「關係」樹（22-4a 第一步，0061；設計稿 https://claude.ai/artifact/2TeNUMn8UiruShA8NMv1hg）：
// 這一筆是根；方框收合、點虛線導引線；每一列右邊是「顯示對象」與「解除」（Lucide 的 Link2Off，決策紀錄第 26 條）。
// 只負責畫與送出事件，讀資料、點選對象、存檔在 App.vue
import { t } from '@/shared/i18n'
import { Building2, CircleCheck, Eye, Folder, History, Link2Off, MapPin, Plus, Waves } from '@lucide/vue'
import type { GroupKey, TreeRow } from './relationTree'

defineProps<{
  rows: TreeRow[]
  loading: boolean
  error: string | null
  /** 等編輯者確定的操作（例如「把『甲』加為父圖徵？」）；null＝沒有 */
  pending: { text: string; ready: boolean } | null
  /** 不能操作的原因（有沒存的修改、忙碌中）；null＝可以 */
  blocked: string | null
}>()
const emit = defineEmits<{
  toggle: [key: string]
  show: [row: TreeRow]
  unlink: [row: TreeRow]
  add: [group: GroupKey]
  action: [group: GroupKey]
  confirm: []
  cancel: []
}>()

const ICON = { self: CircleCheck, folder: Folder, landmark: MapPin, building: Building2, water: Waves, other: MapPin, history: History, none: null }
const COLOR: Record<string, string> = {
  self: 'text-primary', landmark: 'text-primary', building: 'text-base-content/70', water: 'text-info', other: 'text-base-content/60',
  history: 'text-base-content/40', none: '',
}
const FOLDER: Record<GroupKey, string> = {
  located: 'text-teal-700', occupants: 'text-teal-700', parents: 'text-green-700', children: 'text-green-700', history: 'text-base-content/40',
}
function iconClass(r: TreeRow) {
  return r.icon === 'folder' && r.group ? FOLDER[r.group] : COLOR[r.icon]
}
</script>

<template>
  <section class="rel-tree rounded border border-base-content/20 text-sm" :aria-label="t('edit.relation.relations')" data-testid="relation-tree">
    <h3 class="border-b border-base-content/15 bg-base-200/40 px-2 py-1.5 font-semibold">
      {{ t('edit.relation.relations') }}<span class="ms-2 text-xs font-normal text-base-content/60">{{ t('edit.relation.locatedGroupHistory') }}</span>
    </h3>
    <p v-if="loading" class="px-2 py-1 text-base-content/60">{{ t('edit.class.loading') }}</p>
    <p v-else-if="error" class="px-2 py-1 text-error">{{ error }}</p>
    <div v-else role="tree" :aria-label="t('edit.relation.relations')" class="py-1">
      <div v-for="r in rows" :key="r.key" role="treeitem" :aria-level="r.level" :aria-expanded="r.expandable ? r.open : undefined"
           class="rel-row flex min-h-[26px] items-center gap-1 px-2" :class="r.kind === 'root' ? 'bg-primary/10' : ''" :data-testid="`rel-${r.key}`">
        <span v-for="(c, i) in r.cells" :key="i" aria-hidden="true" class="rel-cell">
          <span v-if="c.v !== 'none'" class="rel-v" :class="c.v === 'half' ? 'rel-half' : ''" />
          <span v-if="c.h" class="rel-h" :class="r.expandable ? '' : 'rel-h-long'" />
        </span>
        <button v-if="r.expandable" type="button" class="rel-box" :aria-label="`${r.open ? t('edit.class.collapse') : t('edit.class.expand')}${r.label}`" @click="emit('toggle', r.key)">
          {{ r.open ? '−' : '+' }}
        </button>
        <component :is="ICON[r.icon]" v-if="ICON[r.icon]" :size="16" class="shrink-0" :class="iconClass(r)" aria-hidden="true" />
        <span class="min-w-0 shrink truncate ps-0.5"
              :class="[r.kind === 'group' || r.kind === 'root' ? 'font-semibold' : '', r.muted ? 'text-base-content/50' : '',
                       r.kind === 'empty' ? 'italic' : '', r.pendingUnlink ? 'line-through' : '']">{{ r.label }}</span>
        <span v-if="r.count !== null" class="shrink-0 rounded-full bg-base-200 px-1.5 text-xs">{{ r.count }}</span>
        <span class="min-w-0 flex-1 truncate text-xs text-base-content/60">{{ r.note }}</span>
        <button v-if="r.canShow" type="button" class="rel-btn text-primary" :title="t('edit.class.show')" :aria-label="t('edit.relation.show', { label: r.label })"
                :data-testid="`rel-show-${r.key}`" @click="emit('show', r)">
          <Eye :size="14" aria-hidden="true" />
        </button>
        <button v-if="r.canUnlink" type="button" class="rel-btn" :title="r.unlinkHint" :aria-label="t('edit.relation.removeRelation', { label: r.label })" :disabled="!!blocked"
                :data-testid="`rel-unlink-${r.key}`" @click="emit('unlink', r)">
          <Link2Off :size="14" aria-hidden="true" />
        </button>
        <button v-if="r.addHint && r.group" type="button" class="rel-btn" :title="r.addHint" :aria-label="r.addHint" :disabled="!!blocked"
                :data-testid="`rel-add-${r.group}`" @click="emit('add', r.group)">
          <Plus :size="14" aria-hidden="true" />
        </button>
        <button v-if="r.action && r.group" type="button" class="shrink-0 rounded border border-base-content/25 bg-base-100 px-2 py-0.5 text-xs"
                :disabled="!!blocked" :data-testid="`rel-action-${r.group}`" @click="emit('action', r.group)">{{ r.action }}</button>
      </div>
    </div>
    <div v-if="pending" class="flex flex-wrap items-center gap-2 border-t border-warning/60 px-2 py-1.5" role="status" data-testid="rel-pending">
      <span class="min-w-0 flex-1">{{ pending.text }}</span>
      <button type="button" class="btn-solid rounded px-2 py-0.5" :disabled="!pending.ready" data-testid="rel-confirm" @click="emit('confirm')">{{ t('edit.refImage.ok') }}</button>
      <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" data-testid="rel-cancel" @click="emit('cancel')">{{ t('common.cancel') }}</button>
    </div>
    <p v-else-if="blocked" class="border-t border-base-content/15 px-2 py-1 text-xs text-base-content/60">{{ blocked }}</p>
  </section>
</template>

<style scoped>
/* 導引線：每一層一格 18px；直線、橫線都是點虛線（使用者 2026-10-29 選） */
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
.rel-btn {
  flex: 0 0 auto; width: 26px; height: 24px; display: inline-flex; align-items: center; justify-content: center;
  border: 1px solid color-mix(in oklab, var(--color-base-content) 25%, transparent); border-radius: 4px; background: var(--color-base-100);
}
.rel-btn:disabled { opacity: 0.4; cursor: not-allowed; }
</style>
