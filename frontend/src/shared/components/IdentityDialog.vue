<script setup lang="ts">
// 登入方式（0141；決策紀錄第 50 條）：綁定、解除自己的 Google 帳號。
// 綁定：先按 Google 的按鈕選帳號，再輸入一次目前的密碼（別人借用開著的電腦時不能偷綁）；密碼打錯不必重選帳號
import { computed, onMounted, ref } from 'vue'
import { createAuthApi, type Identity } from '../auth'
import { t } from '@/shared/i18n'
import GoogleButton from './GoogleButton.vue'

const emit = defineEmits<{ close: [] }>()
const api = createAuthApi()
const list = ref<Identity[] | null>(null)
/** 沒有密碼（用 Google 建立的，0142）：不能解除，說明怎麼設密碼 */
const noPassword = ref(false)
const google = computed(() => list.value?.find((x) => x.provider === 'google') ?? null)
const credential = ref('')
const password = ref('')
const error = ref('')
const done = ref('')
const busy = ref(false)
const confirming = ref(false)
const off = ref(false)
/** 失敗後重畫按鈕（重新拿 nonce） */
const attempt = ref(0)

async function run(fn: () => Promise<void>) {
  error.value = done.value = ''
  busy.value = true
  try {
    await fn()
  } catch (e) {
    error.value = e instanceof Error ? e.message : String(e)
  } finally {
    busy.value = false
  }
}
onMounted(() => run(async () => {
  const r = await api.identities()
  list.value = r.identities
  noPassword.value = r.hasPassword === false
}))

function picked(c: string) {
  error.value = done.value = ''
  credential.value = c
}
function repick() {
  credential.value = password.value = error.value = ''
  attempt.value++
}
const link = () => run(async () => {
  list.value = await api.linkGoogle(credential.value, password.value)
  credential.value = password.value = ''
  attempt.value++
  done.value = t('google.linked')
})
const unlink = () => run(async () => {
  confirming.value = false
  list.value = await api.unlinkGoogle()
  done.value = t('google.unlinked')
})
</script>

<template>
  <!-- 浮動面板：base-100 當底、base-content 當字（CLAUDE.md 第七節 FlyonUI 主題色） -->
  <div class="fixed inset-0 z-50 flex items-center justify-center bg-base-content/40 p-4" role="dialog" aria-modal="true" data-testid="identity-dialog">
    <div class="flex max-h-full w-full max-w-sm flex-col gap-3 overflow-y-auto rounded-lg border border-base-content/20 bg-base-100 p-5 text-base-content shadow-lg">
      <h2 class="text-lg font-semibold">{{ t('google.title') }}</h2>
      <p v-if="done" class="text-sm" role="status" data-testid="identity-done">{{ done }}</p>

      <template v-if="google">
        <p class="text-sm" data-testid="identity-google">{{ google.email ? t('google.boundTo', { email: google.email }) : t('google.bound') }}</p>
        <p v-if="noPassword" class="text-sm" data-testid="identity-no-password">{{ t('google.noPassword') }}</p>
        <div v-else class="flex justify-end gap-2">
          <template v-if="confirming">
            <span class="me-auto self-center text-sm">{{ t('google.unlinkAsk') }}</span>
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm" @click="confirming = false">{{ t('common.cancel') }}</button>
          </template>
          <button type="button" :disabled="busy" class="rounded border border-error/60 bg-base-100 px-3 py-1 text-sm text-error disabled:opacity-50"
                  data-testid="identity-unlink" @click="confirming ? unlink() : (confirming = true)">{{ t('google.unlink') }}</button>
        </div>
      </template>

      <template v-else-if="list">
        <form v-if="credential" class="flex flex-col gap-3" data-testid="identity-form" @submit.prevent="link">
          <p class="text-sm">{{ t('google.enterPassword') }}</p>
          <label class="flex flex-col gap-1 text-sm">
            {{ t('login.current') }}
            <input v-model="password" name="current" type="password" autocomplete="current-password" required
                   class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
          </label>
          <div class="flex justify-end gap-2">
            <button type="button" class="me-auto text-sm underline" @click="repick">{{ t('google.repick') }}</button>
            <button type="submit" :disabled="busy" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm font-semibold disabled:opacity-50">
              {{ busy ? t('common.saving') : t('google.link') }}
            </button>
          </div>
        </form>
        <p v-else-if="off" class="text-sm" data-testid="identity-off">{{ t('google.off') }}</p>
        <GoogleButton v-else :key="attempt" text="continue_with" @credential="picked" @state="off = $event === 'off'">
          <p class="mb-3 text-sm">{{ t('google.intro') }}</p>
        </GoogleButton>
      </template>

      <p v-if="error" class="text-sm text-error" role="alert">{{ error }}</p>
      <div class="flex justify-end">
        <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm" data-testid="identity-close" @click="emit('close')">{{ t('common.close') }}</button>
      </div>
    </div>
  </div>
</template>
