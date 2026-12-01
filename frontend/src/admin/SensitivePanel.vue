<script setup lang="ts">
// 機敏資料（0117、0118；決策紀錄第 44 條 P2、P3）：只有進階管理者（admin_r）能用這一頁。
// 設了機敏的分類（細類跟著）、圖層（依主要分類算：同一主要分類的另一層也跟著）的圖徵，只有進階檢視者（view_r）看得到；
// 受限的屬性欄位，值只有進階檢視者看得到。逐筆的標記在編輯頁設（進階編輯者）。
// 設成機敏前先查影響幾筆，按一下確認才送出（不用 window.confirm）。規則與權限在資料庫，擋下時顯示資料庫的原因。
// 分類、受限欄位兩個清單框的高度上限是固定值（使用者 2026-11-26「大約一般螢幕的 1/3 高」；每列實測 26 px）：
// 手機 240 px（9 列；375×812 的手機扣掉瀏覽器列約 700 px 可見），桌機（寬 ≥ 768）320 px（12 列；1920×1080 的瀏覽器內約 950 px）。超過在框內捲動
import { dbName, t } from '@/shared/i18n'
import { computed, onMounted, ref } from 'vue'
import { attrFieldTree, typeSensitivity, typeTree, type AdminApi, type AttrField, type MapLayerRow, type SensitiveImpact, type SensitiveSettings, type TypeRow } from './api'

const props = defineProps<{ api: AdminApi }>()

const settings = ref<SensitiveSettings | null>(null)
const types = ref<TypeRow[]>([])
const layers = ref<MapLayerRow[]>([])
const loading = ref(false)
const busy = ref(false)
const notice = ref<{ text: string; error: boolean } | null>(null)
const q = ref('')
/** 等待確認的「設成機敏」：先查好影響筆數 */
const pending = ref<{ kind: 'type' | 'layer'; code: string; name: string; impact: SensitiveImpact } | null>(null)

const tree = computed(() => typeTree(types.value))
const typeSet = computed(() => new Set(settings.value?.types ?? []))
const layerSet = computed(() => new Set(settings.value?.layers ?? []))
const attrSet = computed(() => new Set(settings.value?.attrs ?? []))
const typeName = (row: TypeRow) => dbName('types', row.code, row.nameZh)
const layerName = (l: { code: string; name: string }) => dbName('layers', l.code, l.name)
const layerNameOf = (code: string) => {
  const l = layers.value.find((x) => x.code === code)
  return l ? layerName(l) : code
}
/** 分類清單：有搜尋字時只列名稱或代碼相符的（連同上層，看得出在哪裡） */
const shownTypes = computed(() => {
  const k = q.value.trim().toLowerCase()
  if (!k) return tree.value.ordered
  const hit = new Set<string>()
  for (const row of tree.value.ordered) {
    if (row.code.toLowerCase().includes(k) || typeName(row).toLowerCase().includes(k) || row.nameZh.includes(k)) {
      hit.add(row.code)
      for (const a of tree.value.ancestors(row.code)) hit.add(a)
    }
  }
  return tree.value.ordered.filter((row) => hit.has(row.code))
})
const sensOf = (code: string) => typeSensitivity(code, tree.value.ancestors(code), typeSet.value)

// 受限欄位：搜尋框打欄位名稱或分類名稱（使用者 2026-11-26：分類很多時下拉選單不好找）；沒打字列出已設成受限的
const attrQ = ref('')
const byCode = computed(() => new Map(types.value.map((row) => [row.code, row])))
const typeNameOf = (code: string) => {
  const row = byCode.value.get(code)
  return row ? typeName(row) : code
}
const attrRows = computed(() => attrFieldTree(settings.value?.fields ?? [], attrQ.value, {
  name: typeNameOf, ancestors: (c) => tree.value.ancestors(c), subtree: (c) => tree.value.subtree(c),
  ordered: tree.value.ordered.map((row) => row.code), depth: (c) => tree.value.depth(c),
}))
const nRestricted = computed(() => (settings.value?.fields ?? []).filter((f) => attrSet.value.has(f.id)).length)
const fieldName = (f: AttrField) => dbName('attrs', f.id, f.name) ?? f.name

async function load() {
  loading.value = true
  try {
    const [s, ty, ml] = await Promise.all([props.api.sensitive(), props.api.types(), props.api.mapLayers()])
    settings.value = s
    types.value = ty
    layers.value = ml.layers
  } catch (e) {
    notice.value = { text: t('admin.sens.couldNotLoad', { message: (e as Error).message }), error: true }
  } finally {
    loading.value = false
  }
}

async function run(text: string, fn: () => Promise<SensitiveSettings>) {
  busy.value = true
  notice.value = null
  try {
    settings.value = await fn()
    notice.value = { text, error: false }
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = false
    pending.value = null
  }
}

/** 打開：先查影響筆數、等確認；關掉：直接送 */
async function toggle(kind: 'type' | 'layer', code: string, name: string, on: boolean) {
  if (!on) return run(t('admin.sens.turnedOff', { name }), () => props.api.setSensitive(kind, code, false))
  busy.value = true
  notice.value = null
  try {
    pending.value = { kind, code, name, impact: await props.api.sensitiveImpact(kind, code) }
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = false
  }
}
function confirmOn() {
  const p = pending.value!
  return run(t('admin.sens.turnedOn', { name: p.name, n: p.impact.features }), () => props.api.setSensitive(p.kind, p.code, true))
}
function toggleAttr(f: AttrField, on: boolean) {
  const name = fieldName(f)
  return run(on ? t('admin.sens.attrRestricted', { name }) : t('admin.sens.attrOpened', { name }), () => props.api.setSensitive('attr', f.id, on))
}

onMounted(load)
</script>

<template>
  <section class="flex flex-col gap-4" data-testid="sensitive-panel">
    <p class="text-sm text-base-content/80">{{ t('admin.sens.intro') }}</p>
    <p v-if="settings" class="text-sm" data-testid="sens-count">{{ t('admin.sens.count', { n: settings.features }) }}</p>
    <p v-if="notice" :class="notice.error ? 'text-error' : 'text-success'" role="status" data-testid="sens-notice">{{ notice.text }}</p>

    <!-- 設成機敏前的確認：影響筆數、跟著變成機敏的另一層 -->
    <div v-if="pending" class="flex flex-col gap-2 rounded border border-warning p-3 text-sm" role="alertdialog" data-testid="sens-confirm">
      <p>{{ t('admin.sens.confirmText', { name: pending.name, n: pending.impact.features }) }}</p>
      <p v-if="pending.impact.otherLayers.length" class="font-semibold" data-testid="sens-other-layers">
        {{ t('admin.sens.otherLayers', { layers: pending.impact.otherLayers.map(layerNameOf).join(t('common.listSep')) }) }}
      </p>
      <div class="flex gap-2">
        <button type="button" class="btn-solid rounded px-3 py-1" :disabled="busy" data-testid="sens-confirm-on" @click="confirmOn">{{ t('admin.sens.confirmOn') }}</button>
        <button type="button" class="rounded border border-base-content/30 px-3 py-1" :disabled="busy" @click="pending = null">{{ t('common.cancel') }}</button>
      </div>
    </div>

    <p v-if="loading" class="text-base-content/70">{{ t('common.loading') }}</p>
    <template v-else-if="settings">
      <!-- 圖層 -->
      <section class="flex flex-col gap-1">
        <h3 class="font-semibold">{{ t('admin.sens.layersTitle') }}</h3>
        <p class="text-xs text-base-content/70">{{ t('admin.sens.layersHint') }}</p>
        <div class="flex flex-wrap gap-x-4 gap-y-1 text-sm">
          <label v-for="l in layers" :key="l.code" class="inline-flex items-center gap-1">
            <input type="checkbox" :checked="layerSet.has(l.code)" :disabled="busy" :data-testid="`sens-layer-${l.code}`"
                   @change="toggle('layer', l.code, layerName(l), ($event.target as HTMLInputElement).checked); ($event.target as HTMLInputElement).checked = layerSet.has(l.code)" />
            {{ layerName(l) }}
          </label>
        </div>
      </section>

      <!-- 分類 -->
      <section class="flex flex-col gap-1">
        <h3 class="font-semibold">{{ t('admin.sens.typesTitle') }}</h3>
        <p class="text-xs text-base-content/70">{{ t('admin.sens.typesHint') }}</p>
        <input v-model="q" type="search" class="w-64 rounded border border-base-content/30 bg-base-100 px-2 py-1 text-sm"
               :placeholder="t('admin.sens.searchTypes')" data-testid="sens-type-search" />
        <div class="max-h-60 md:max-h-80 overflow-auto rounded border border-base-content/15">
          <table class="min-w-max text-sm">
            <tbody>
              <tr v-for="row in shownTypes" :key="row.code" class="border-b border-base-content/10" :data-testid="`sens-type-${row.code}`">
                <td class="py-0.5 pe-3" :style="{ paddingInlineStart: `${0.5 + tree.depth(row.code) * 1.25}rem` }">
                  <label class="inline-flex items-center gap-1">
                    <input type="checkbox" :checked="sensOf(row.code) !== 'off'" :disabled="busy || sensOf(row.code) === 'inherited'"
                           :data-testid="`sens-type-box-${row.code}`"
                           @change="toggle('type', row.code, typeName(row), ($event.target as HTMLInputElement).checked); ($event.target as HTMLInputElement).checked = sensOf(row.code) !== 'off'" />
                    {{ typeName(row) }}
                  </label>
                  <span v-if="sensOf(row.code) === 'inherited'" class="ms-1 text-xs text-base-content/60">{{ t('admin.sens.inherited') }}</span>
                </td>
                <td class="px-2 font-mono text-xs text-base-content/60">{{ row.code }}</td>
                <td class="px-2 text-end text-xs text-base-content/60">{{ tree.total(row.code) }}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>

      <!-- 受限的屬性欄位 -->
      <section class="flex flex-col gap-1">
        <h3 class="font-semibold">{{ t('admin.sens.attrsTitle') }}</h3>
        <p class="text-xs text-base-content/70">{{ t('admin.sens.attrsHint') }}</p>
        <input v-model="attrQ" type="search" class="w-80 max-w-full rounded border border-base-content/30 bg-base-100 px-2 py-1 text-sm"
               :placeholder="t('admin.sens.searchAttrs')" data-testid="sens-attr-search" />
        <p class="text-xs text-base-content/70" data-testid="sens-attr-count">{{ t('admin.sens.restrictedCount', { n: nRestricted }) }}</p>
        <p v-if="!attrRows.length" class="text-sm text-base-content/70">{{ attrQ.trim() ? t('admin.sens.noAttrMatch') : t('admin.sens.noFields') }}</p>
        <div v-else class="max-h-60 md:max-h-80 overflow-auto rounded border border-base-content/15">
          <table class="min-w-max text-sm">
            <tbody>
              <template v-for="r in attrRows" :key="r.kind === 'type' ? `t-${r.code}` : `f-${r.field.id}`">
                <tr v-if="r.kind === 'type'" class="border-b border-base-content/10" :data-testid="`sens-attr-type-${r.code}`">
                  <td class="py-0.5 pe-3" :class="r.owns ? 'font-semibold' : 'text-base-content/60'" :style="{ paddingInlineStart: `${0.5 + r.depth * 1.25}rem` }">
                    {{ typeNameOf(r.code) }}
                  </td>
                  <td class="px-2 font-mono text-xs text-base-content/60">{{ r.code }}</td>
                </tr>
                <tr v-else class="border-b border-base-content/10" :data-testid="`sens-attr-row-${r.field.id}`">
                  <td class="py-0.5 pe-3" :style="{ paddingInlineStart: `${0.5 + r.depth * 1.25}rem` }">
                    <label class="inline-flex items-center gap-1">
                      <input type="checkbox" :checked="attrSet.has(r.field.id)" :disabled="busy" :data-testid="`sens-attr-${r.field.id}`"
                             @change="toggleAttr(r.field, ($event.target as HTMLInputElement).checked)" />
                      {{ fieldName(r.field) }}
                    </label>
                    <span v-if="r.field.state === 'retired'" class="ms-1 text-xs text-base-content/60">{{ t('admin.sens.retired') }}</span>
                  </td>
                  <td class="px-2 font-mono text-xs text-base-content/60">{{ r.field.code }}</td>
                </tr>
              </template>
            </tbody>
          </table>
        </div>
      </section>
    </template>
  </section>
</template>
