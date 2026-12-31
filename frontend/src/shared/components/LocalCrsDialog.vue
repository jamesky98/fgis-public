<script setup lang="ts">
// 選操作用的當地坐標系統（決策紀錄第 1 條；使用者 2026-12-02）：存在帳號。地圖資料一律是經緯度，這裡只影響
// 輸入與顯示的坐標、移動的位移，以及臨時圖層讀入與輸出的預設坐標系統。存好立刻生效，不用重新整理。
import { computed, ref } from 'vue'
import { t } from '@/shared/i18n'
import { useAuth } from '@/shared/auth'
import { activeSrid, isUtm, localPref, sridLabel, utmCentral } from '../map/localCoord'

const props = defineProps<{ /** 地圖中心（經度、緯度）：說明在這裡實際用哪一個 */ center: [number, number] }>()
const emit = defineEmits<{ close: [] }>()
const auth = useAuth()

type Kind = 'auto' | '3826' | '3828' | 'utm'
const p = localPref.value
const kind = ref<Kind>(p === null ? 'auto' : isUtm(p) ? 'utm' : (String(p) as Kind))
// 還沒選過 UTM：先給地圖中心那一帶
const zone = ref(p !== null && isUtm(p) ? p % 100 : Math.min(60, Math.floor((props.center[0] + 180) / 6) + 1))
const south = ref(p !== null && isUtm(p) ? p >= 32700 : props.center[1] < 0)
const pref = computed<number | null>(() => (kind.value === 'auto' ? null : kind.value === 'utm' ? (south.value ? 32700 : 32600) + zone.value : Number(kind.value)))
const here = computed(() => activeSrid(props.center[0], props.center[1], pref.value))
const meridian = (z: number) => {
  const c = utmCentral(32600 + z)
  return `${Math.abs(c)}°${c < 0 ? 'W' : 'E'}`
}

const busy = ref(false)
const error = ref('')
async function save() {
  busy.value = true
  error.value = ''
  try {
    await auth.setLocalSrid(pref.value)
    emit('close')
  } catch (e) {
    error.value = (e as Error).message
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <Teleport to="body">
    <div class="fixed inset-0 z-[1000] flex items-center justify-center bg-black/40 p-4" role="dialog" aria-modal="true" aria-labelledby="local-crs-title"
         data-testid="local-crs-dialog" @keydown.esc="!busy && emit('close')">
      <form class="flex max-h-full w-full max-w-md flex-col gap-3 overflow-y-auto rounded border border-base-content/20 bg-base-100 p-4 text-sm text-base-content shadow-xl" @submit.prevent="save">
        <h2 id="local-crs-title" class="text-base font-semibold">{{ t('localCrs.title') }}</h2>
        <p class="text-base-content/75">{{ t('localCrs.intro') }}</p>
        <fieldset class="flex flex-col gap-2">
          <legend class="sr-only">{{ t('localCrs.title') }}</legend>
          <label class="flex gap-2"><input v-model="kind" type="radio" value="auto" class="radio radio-xs mt-0.5" data-testid="local-crs-auto" />
            <span>{{ t('localCrs.auto') }}<span class="block text-xs text-base-content/70">{{ t('localCrs.autoNote') }}</span></span></label>
          <label class="flex gap-2"><input v-model="kind" type="radio" value="3826" class="radio radio-xs mt-0.5" data-testid="local-crs-3826" />
            <span>{{ sridLabel(3826) }}<span class="block text-xs text-base-content/70">{{ t('localCrs.taiwanOnly') }}</span></span></label>
          <label class="flex gap-2"><input v-model="kind" type="radio" value="3828" class="radio radio-xs mt-0.5" data-testid="local-crs-3828" />
            <span>{{ sridLabel(3828) }}<span class="block text-xs text-base-content/70">{{ t('localCrs.twd67Note') }}</span></span></label>
          <label class="flex gap-2"><input v-model="kind" type="radio" value="utm" class="radio radio-xs mt-0.5" data-testid="local-crs-utm" />
            <span>{{ t('localCrs.utm') }}</span></label>
          <div v-if="kind === 'utm'" class="ms-6 flex flex-wrap items-center gap-2">
            <select v-model.number="zone" class="select select-sm w-44" :aria-label="t('localCrs.zone')" data-testid="local-crs-zone">
              <option v-for="z in 60" :key="z" :value="z">{{ t('localCrs.zoneOption', { z, meridian: meridian(z) }) }}</option>
            </select>
            <select v-model="south" class="select select-sm w-32" :aria-label="t('localCrs.hemisphere')" data-testid="local-crs-south">
              <option :value="false">{{ t('localCrs.north') }}</option>
              <option :value="true">{{ t('localCrs.south') }}</option>
            </select>
          </div>
        </fieldset>
        <p class="rounded border border-base-content/15 bg-base-content/5 px-2 py-1.5" role="status" data-testid="local-crs-here">
          {{ t('localCrs.here', { crs: sridLabel(here) }) }}
          <span v-if="pref !== null && here !== pref" class="block text-warning">{{ t('localCrs.notHere', { crs: sridLabel(pref) }) }}</span>
        </p>
        <p v-if="error" class="text-error" role="alert">{{ error }}</p>
        <div class="flex justify-end gap-2">
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1" :disabled="busy" @click="emit('close')">{{ t('common.cancel') }}</button>
          <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy" data-testid="local-crs-save">{{ t('common.save') }}</button>
        </div>
      </form>
    </div>
  </Teleport>
</template>
