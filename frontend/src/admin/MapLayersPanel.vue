<script setup lang="ts">
// 圖層（0072；決策紀錄第 33 條）：管理者新增圖層（界線、控制點、管線…）、把主要分類指定給圖層、排全部圖層的套疊順序。
// 規則在資料庫（內建的圖層不能停用、收哪些主要分類固定；一個主要分類只在一個圖層；還收著主要分類的圖層不能停用）。
// 新圖層共用一支圖磚函式，新增後不用重啟服務；地圖頁面重新整理後生效。
// 圖層之間的共端點連動（0079；使用者 2026-11-05）：同一個圖層內一律連動，不同圖層在這裡勾，存在資料庫（core.layer_link）。
import { t } from '@/shared/i18n'
import { computed, onMounted, reactive, ref } from 'vue'
import { fmtTime, layerPairs, moveLayer, type AdminApi, type LayerPair, type MainLayerRow, type MapLayerRow } from './api'

const props = defineProps<{ api: AdminApi }>()

const layers = ref<MapLayerRow[]>([])
const mains = ref<MainLayerRow[]>([])
const pairs = ref<LayerPair[]>([])
const busy = ref(false)
const notice = ref<{ text: string; error: boolean } | null>(null)
/** 名稱與預設開關的編輯中值（代碼 → 值） */
const edits = reactive<Record<string, { name: string; nameEn: string; defaultOn: boolean }>>({})
const draft = reactive({ code: '', name: '', nameEn: '', defaultOn: true })

/** 由上而下（畫面上最上面的是疊在最上層的） */
const topDown = computed(() => [...layers.value].sort((a, b) => b.order - a.order))
const usable = computed(() => layers.value.filter((l) => !l.builtin && l.active))
const layerName = (code: string | null) => layers.value.find((l) => l.code === code)?.name ?? code ?? ''
const mainsOf = (code: string) => mains.value.filter((m) => m.layer === code)

async function load() {
  try {
    const r = await props.api.mapLayers()
    layers.value = r.layers
    mains.value = r.mains
    for (const l of r.layers) edits[l.code] = { name: l.name, nameEn: l.nameEn ?? '', defaultOn: l.defaultOn }
    pairs.value = layerPairs(await props.api.layerLinks())
  } catch (e) {
    notice.value = { text: t('admin.layers.couldNotLoadLayers', { message: (e as Error).message }), error: true }
  }
}

async function run(done: string, fn: () => Promise<unknown>, after = t('admin.layers.takesEffectWhenMapPages')) {
  busy.value = true
  notice.value = null
  try {
    await fn()
    notice.value = { text: `${done}${t('common.paren', { text: after })}`, error: false }
    await load()
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = false
  }
}

const changed = (l: MapLayerRow) => edits[l.code] && (edits[l.code].name.trim() !== l.name || edits[l.code].defaultOn !== l.defaultOn
  || edits[l.code].nameEn.trim() !== (l.nameEn ?? ''))
// 英文名稱（0109）：空白＝清掉（英文介面顯示中文名稱）
const save = (l: MapLayerRow) => run(t('admin.layers.updated', { code: edits[l.code].name.trim() }),
  () => props.api.saveMapLayer(l.code, edits[l.code].name.trim(), edits[l.code].defaultOn, edits[l.code].nameEn.trim()))
const move = (l: MapLayerRow, dir: 1 | -1) => run(t('admin.layers.moved', { l: l.name, dir: dir > 0 ? t('admin.layers.up') : t('admin.layers.down') }), () => props.api.setMapLayerOrder(moveLayer(layers.value, l.code, dir)))
const setActive = (l: MapLayerRow, active: boolean) => run(active ? t('admin.codes.restored', { l: l.name }) : t('admin.codes.retired', { l: l.name }), () => props.api.setMapLayerActive(l.code, active))
const setMain = (m: MainLayerRow, v: string) =>
  run(v ? t('admin.layers.nowDrawn', { m: m.name, v: layerName(v) }) : t('admin.layers.hasNoLayerNotVisible', { m: m.name }), () => props.api.setMainLayer(m.code, v || null))

const setLink = (p: LayerPair, on: boolean) =>
  run(t('admin.layers.sharedEndpointLinkingBetween', { on: on ? t('admin.layers.turned') : t('admin.layers.turnedOff'), aName: p.aName, bName: p.bName }), () => props.api.setLayerLink(p.a, p.b, on), t('admin.layers.takesEffectWhenEditingPage'))

const CODE = /^[a-z][a-z0-9_]{1,29}$/
const draftOk = computed(() => CODE.test(draft.code) && !layers.value.some((l) => l.code === draft.code) && draft.name.trim() !== '')
async function add() {
  const name = draft.name.trim()
  await run(t('admin.layers.addedLayerTopNextAssign', { name }), () => props.api.saveMapLayer(draft.code, name, draft.defaultOn, draft.nameEn.trim() || null))
  if (!notice.value?.error) Object.assign(draft, { code: '', name: '', defaultOn: true })
}

onMounted(load)
</script>

<template>
  <section class="flex flex-col gap-4" data-testid="map-layers-panel">
    <p v-if="notice" :class="notice.error ? 'text-error' : 'text-success'" role="status" data-testid="layers-notice">{{ notice.text }}</p>

    <div>
      <h2 class="mb-1 font-semibold">{{ t('admin.layers.stackingOrder') }}</h2>
      <p class="mb-2 text-sm text-base-content/75">
        {{ t('admin.layers.upperLayersDrawnTopWhen') }}
      </p>
      <div class="overflow-x-auto">
        <table class="min-w-max text-sm">
          <thead>
            <tr class="border-b border-base-content/20 text-left">
              <th class="px-2 py-1">{{ t('admin.layers.order') }}</th><th class="px-2 py-1">{{ t('browse.layer') }}</th><th class="px-2 py-1">{{ t('admin.layers.defaultMapPage') }}</th>
              <th class="px-2 py-1">{{ t('admin.layers.mainCategories') }}</th><th class="px-2 py-1">{{ t('admin.layers.lastChanged') }}</th><th class="px-2 py-1"></th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="(l, i) in topDown" :key="l.code" class="border-b border-base-content/10 align-top"
                :class="l.active ? '' : 'text-base-content/50'" :data-testid="`layer-row-${l.code}`">
              <td class="px-2 py-1 whitespace-nowrap">
                <button type="button" class="rounded border border-base-content/30 bg-base-100 px-1.5" :disabled="busy || i === 0"
                        :aria-label="t('admin.layers.moveUp', { l: l.name })" :data-testid="`layer-up-${l.code}`" @click="move(l, 1)">↑</button>
                <button type="button" class="ms-1 rounded border border-base-content/30 bg-base-100 px-1.5" :disabled="busy || i === topDown.length - 1"
                        :aria-label="t('admin.layers.moveDown', { l: l.name })" :data-testid="`layer-down-${l.code}`" @click="move(l, -1)">↓</button>
              </td>
              <td class="px-2 py-1">
                <input v-if="edits[l.code]" v-model="edits[l.code].name" class="w-40 rounded border border-base-content/30 bg-base-100 px-1" maxlength="30"
                       :aria-label="t('admin.layers.name', { code: l.code })" :data-testid="`layer-name-${l.code}`" />
                <input v-if="edits[l.code]" v-model="edits[l.code].nameEn" class="mt-0.5 block w-40 rounded border border-base-content/30 bg-base-100 px-1 text-xs"
                       maxlength="100" :placeholder="t('edit.feature.englishName')" :aria-label="t('admin.layers.englishNameOf', { code: l.code })"
                       :data-testid="`layer-name-en-${l.code}`" />
                <div class="font-mono text-xs text-base-content/60">{{ l.code }}<span v-if="l.builtin">{{ t('admin.layers.built') }}</span><span v-if="!l.active">{{ t('admin.layers.retired') }}</span></div>
              </td>
              <td class="px-2 py-1">
                <label v-if="edits[l.code]" class="flex items-center gap-1">
                  <input v-model="edits[l.code].defaultOn" type="checkbox" class="checkbox checkbox-sm" :data-testid="`layer-on-${l.code}`" />{{ t('admin.layers.on') }}
                </label>
              </td>
              <td class="px-2 py-1">
                <template v-if="l.builtin">—</template>
                <template v-else-if="mainsOf(l.code).length">{{ mainsOf(l.code).map((m) => m.name).join(t('common.listSep')) }}</template>
                <span v-else class="text-warning">{{ t('admin.layers.noneYetNothingMap') }}</span>
              </td>
              <td class="px-2 py-1">{{ fmtTime(l.updatedAt) }}<span v-if="l.updatedBy" class="text-base-content/60">{{ t('common.sep') }}{{ l.updatedBy }}</span></td>
              <td class="px-2 py-1 whitespace-nowrap">
                <button v-if="changed(l)" type="button" class="btn-solid rounded px-2" :disabled="busy || !edits[l.code].name.trim()"
                        :data-testid="`layer-save-${l.code}`" @click="save(l)">{{ t('edit.save') }}</button>
                <button v-if="!l.builtin && l.active" type="button" class="ms-1 rounded border border-base-content/30 bg-base-100 px-2"
                        :disabled="busy || mainsOf(l.code).length > 0" :title="mainsOf(l.code).length ? t('admin.layers.stillHoldsMainCategoriesMove') : ''"
                        :data-testid="`layer-off-${l.code}`" @click="setActive(l, false)">{{ t('admin.codes.retire') }}</button>
                <button v-if="!l.active" type="button" class="ms-1 rounded border border-base-content/30 bg-base-100 px-2" :disabled="busy"
                        :data-testid="`layer-restore-${l.code}`" @click="setActive(l, true)">{{ t('admin.codes.restore') }}</button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>

    <form class="flex flex-wrap items-end gap-2 rounded border border-base-content/20 p-2 text-sm" :aria-label="t('admin.layers.addLayer')" data-testid="layer-add" @submit.prevent="draftOk && add()">
      <h3 class="w-full font-semibold">{{ t('admin.layers.addLayer') }}</h3>
      <label class="flex flex-col">
        <span class="text-xs text-base-content/75">{{ t('admin.layers.codeLowercaseLettersDigitsUnderscores') }}</span>
        <input v-model.trim="draft.code" class="w-48 rounded border border-base-content/30 bg-base-100 px-1 font-mono" maxlength="30" data-testid="layer-add-code" />
      </label>
      <label class="flex flex-col">
        <span class="text-xs text-base-content/75">{{ t('query.field.name') }}</span>
        <input v-model="draft.name" class="w-40 rounded border border-base-content/30 bg-base-100 px-1" maxlength="30" data-testid="layer-add-name" />
      </label>
      <label class="flex flex-col">
        <span class="text-xs text-base-content/75">{{ t('edit.feature.englishName') }}</span>
        <input v-model="draft.nameEn" class="w-40 rounded border border-base-content/30 bg-base-100 px-1" maxlength="100" data-testid="layer-add-name-en" />
      </label>
      <label class="flex items-center gap-1 pb-0.5">
        <input v-model="draft.defaultOn" type="checkbox" class="checkbox checkbox-sm" />{{ t('admin.layers.defaultMapPage2') }}
      </label>
      <button type="submit" class="btn-solid rounded px-3 py-0.5" :disabled="busy || !draftOk" data-testid="layer-add-submit">{{ t('admin.lang.add') }}</button>
    </form>

    <div>
      <h2 class="mb-1 font-semibold">{{ t('admin.layers.sharedEndpointLinking') }}</h2>
      <p class="mb-2 text-sm text-base-content/75">
        {{ t('admin.layers.whenEditingVerticesSharedNeighboring') }}
      </p>
      <table class="min-w-max text-sm" data-testid="layer-links">
        <thead>
          <tr class="border-b border-base-content/20 text-left">
            <th class="px-2 py-1">{{ t('browse.layers') }}</th><th class="px-2 py-1">{{ t('admin.layers.linked') }}</th><th class="px-2 py-1">{{ t('admin.layers.lastChanged') }}</th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="p in pairs" :key="`${p.a}:${p.b}`" class="border-b border-base-content/10" :data-testid="`layer-link-${p.a}-${p.b}`">
            <td class="px-2 py-1">{{ p.aName }} ↔ {{ p.bName }}</td>
            <td class="px-2 py-1">
              <label class="flex items-center gap-1">
                <input type="checkbox" class="checkbox checkbox-sm" :checked="p.on" :disabled="busy"
                       :aria-label="t('admin.layers.sharedEndpointLinkingBetween2', { aName: p.aName, bName: p.bName })" @change="setLink(p, ($event.target as HTMLInputElement).checked)" />{{ t('admin.layers.moveTogether') }}
              </label>
            </td>
            <td class="px-2 py-1">
              <template v-if="p.updatedAt">{{ fmtTime(p.updatedAt) }}<span v-if="p.updatedBy" class="text-base-content/60">{{ t('common.sep') }}{{ p.updatedBy }}</span></template>
            </td>
          </tr>
        </tbody>
      </table>
    </div>

    <div>
      <h2 class="mb-1 font-semibold">{{ t('admin.layers.whichLayerDrawsEachMain') }}</h2>
      <p class="mb-2 text-sm text-base-content/75">
        {{ t('admin.layers.mainCategoryCanOnlyOne') }}
      </p>
      <table class="min-w-max text-sm">
        <thead>
          <tr class="border-b border-base-content/20 text-left">
            <th class="px-2 py-1">{{ t('admin.layers.mainCategory') }}</th><th class="px-2 py-1">{{ t('admin.layers.features') }}</th><th class="px-2 py-1">{{ t('browse.layer') }}</th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="m in mains" :key="m.code" class="border-b border-base-content/10" :data-testid="`main-row-${m.code}`">
            <td class="px-2 py-1">{{ m.name }}<span class="ms-1 font-mono text-xs text-base-content/60">{{ m.code }}</span></td>
            <td class="px-2 py-1 text-end">{{ m.nFeatures.toLocaleString() }}</td>
            <td class="px-2 py-1">
              <span v-if="m.builtin" class="text-base-content/70">{{ t('admin.layers.builtLayer') }}</span>
              <select v-else :value="m.layer ?? ''" class="select select-sm min-w-48" :disabled="busy" :data-testid="`main-layer-${m.code}`"
                      @change="setMain(m, ($event.target as HTMLSelectElement).value)">
                <option value="">{{ t('admin.layers.noLayerNotVisibleMap') }}</option>
                <option v-for="l in usable" :key="l.code" :value="l.code">{{ l.name }}</option>
              </select>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
  </section>
</template>
