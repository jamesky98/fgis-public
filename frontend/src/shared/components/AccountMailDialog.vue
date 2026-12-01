<script setup lang="ts">
// 帳號的 email 與忘記密碼（0125；決策紀錄第 46 條）：
//   email  填或改 email（寄確認信，點了才生效）；還沒填的帳號一定要先填（forced：關不掉，後端也擋）
//   forgot 忘記密碼：輸入帳號或 email，有確認過 email 的帳號才會收到信（回應一律同一句，不透露帳號是否存在）
//   reset  信裡的重設連結 /#reset=…：設新密碼（所有裝置都要重新登入）
//   verify 信裡的確認連結 /#verify=…：顯示結果
import { computed, onMounted, ref } from 'vue'
import { useAuth } from '../auth'
import { t } from '@/shared/i18n'

const props = defineProps<{ mode: 'email' | 'forgot' | 'reset' | 'verify'; token?: string }>()
const emit = defineEmits<{ close: []; done: []; login: [] }>()

const auth = useAuth()
const email = ref(auth.user.value?.emailPending ?? auth.user.value?.email ?? '')
const who = ref('')
const password = ref('')
const confirm = ref('')
const error = ref('')
const busy = ref(false)
/** 送出後的說明（顯示後只剩關閉／登入鈕） */
const doneText = ref('')
/** reset：連結對應的帳號；verify：確認中 */
const resetUser = ref('')
const checking = ref(props.mode === 'reset' || props.mode === 'verify')

const forced = computed(() => props.mode === 'email' && auth.user.value?.mustSetEmail === true)
const title = computed(() => {
  switch (props.mode) {
    case 'email': return t('mail.emailTitle')
    case 'forgot': return t('mail.forgotTitle')
    case 'reset': return t('mail.resetTitle')
    default: return t('mail.verifyTitle')
  }
})

onMounted(async () => {
  if (props.mode !== 'reset' && props.mode !== 'verify') return
  try {
    if (!props.token) throw new Error(props.mode === 'reset' ? t('mail.resetInvalid') : t('mail.verifyInvalid'))
    if (props.mode === 'reset') resetUser.value = (await auth.resetCheck(props.token)).username
    else doneText.value = (await auth.verifyEmail(props.token)).message
  } catch (e) {
    error.value = e instanceof Error ? e.message : String(e)
  } finally {
    checking.value = false
  }
})

async function run(fn: () => Promise<string>) {
  error.value = ''
  busy.value = true
  try {
    doneText.value = await fn()
  } catch (e) {
    error.value = e instanceof Error ? e.message : String(e)
  } finally {
    busy.value = false
  }
}

const submitEmail = () => run(async () => (await auth.setEmail(email.value.trim())).message)
const submitForgot = () => run(() => auth.forgotPassword(who.value.trim()))
async function submitReset() {
  if (password.value !== confirm.value) {
    error.value = t('login.mismatch')
    return
  }
  await run(async () => {
    await auth.resetConfirm(props.token!, password.value)
    password.value = confirm.value = ''
    return t('mail.resetDone')
  })
}
</script>

<template>
  <!-- 浮動面板：base-100 當底、base-content 當字（CLAUDE.md 第七節 FlyonUI 主題色） -->
  <div class="fixed inset-0 z-50 flex items-center justify-center bg-base-content/40 p-4" role="dialog" aria-modal="true" data-testid="mail-dialog">
    <div class="max-h-full w-full max-w-sm overflow-y-auto rounded-lg border border-base-content/20 bg-base-100 p-5 text-base-content shadow-lg">
      <h2 class="mb-3 text-lg font-semibold">{{ title }}</h2>

      <p v-if="checking" class="text-sm">{{ t('signup.checking') }}</p>

      <!-- 結果：確認過了、信寄出了、密碼改好了 -->
      <template v-else-if="doneText">
        <p class="mb-3 text-sm" role="status" data-testid="mail-done">{{ doneText }}</p>
        <div class="flex justify-end gap-2">
          <button v-if="mode === 'reset'" type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm font-semibold"
                  data-testid="mail-to-login" @click="emit('login')">{{ t('login.title') }}</button>
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm" @click="emit('done')">{{ t('common.close') }}</button>
        </div>
      </template>

      <!-- 連結失效 -->
      <template v-else-if="(mode === 'verify' || (mode === 'reset' && !resetUser)) && error">
        <p class="mb-3 text-sm text-error" role="alert" data-testid="mail-error">{{ error }}</p>
        <div class="flex justify-end gap-2">
          <button v-if="mode === 'reset'" type="button" class="underline text-sm" @click="emit('login')">{{ t('mail.forgotAgain') }}</button>
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm" @click="emit('close')">{{ t('common.close') }}</button>
        </div>
      </template>

      <form v-else-if="mode === 'email'" class="flex flex-col gap-3" data-testid="email-form" @submit.prevent="submitEmail">
        <p v-if="forced" class="text-sm" data-testid="must-set-email">{{ t('mail.mustSet') }}</p>
        <p v-else-if="auth.user.value?.email" class="text-sm">{{ t('mail.current', { email: auth.user.value.email }) }}</p>
        <p v-if="auth.user.value?.emailPending" class="text-sm text-warning" data-testid="email-pending">
          {{ t('mail.pending', { email: auth.user.value.emailPending }) }}
        </p>
        <label class="flex flex-col gap-1 text-sm">
          {{ t('mail.email') }}
          <input v-model="email" name="email" type="email" autocomplete="email" required maxlength="254"
                 class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
        </label>
        <p class="text-xs text-base-content/70">{{ t('mail.emailHelp') }}</p>
        <p v-if="error" class="text-sm text-error" role="alert">{{ error }}</p>
        <div class="flex justify-end gap-2">
          <button v-if="!forced" type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm" @click="emit('close')">{{ t('common.cancel') }}</button>
          <button type="submit" :disabled="busy" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm font-semibold disabled:opacity-50">
            {{ busy ? t('common.saving') : auth.user.value?.emailPending && email.trim().toLowerCase() === auth.user.value.emailPending ? t('mail.resend') : t('mail.send') }}
          </button>
        </div>
      </form>

      <form v-else-if="mode === 'forgot'" class="flex flex-col gap-3" data-testid="forgot-form" @submit.prevent="submitForgot">
        <p class="text-sm">{{ t('mail.forgotIntro') }}</p>
        <label class="flex flex-col gap-1 text-sm">
          {{ t('mail.who') }}
          <input v-model="who" name="who" autocomplete="username" required maxlength="254"
                 class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
        </label>
        <p class="text-xs text-base-content/70">{{ t('mail.forgotNoEmail') }}</p>
        <p v-if="error" class="text-sm text-error" role="alert">{{ error }}</p>
        <div class="flex justify-end gap-2">
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm" @click="emit('close')">{{ t('common.cancel') }}</button>
          <button type="submit" :disabled="busy" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm font-semibold disabled:opacity-50">
            {{ busy ? t('common.saving') : t('mail.forgotSubmit') }}
          </button>
        </div>
      </form>

      <form v-else-if="mode === 'reset'" class="flex flex-col gap-3" data-testid="reset-form" @submit.prevent="submitReset">
        <p class="text-sm" data-testid="reset-user">{{ t('mail.resetFor', { username: resetUser }) }}</p>
        <label class="flex flex-col gap-1 text-sm">
          {{ t('login.next') }}
          <input v-model="password" name="password" type="password" autocomplete="new-password" required minlength="10"
                 class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
        </label>
        <label class="flex flex-col gap-1 text-sm">
          {{ t('login.confirm') }}
          <input v-model="confirm" name="confirm" type="password" autocomplete="new-password" required
                 class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
        </label>
        <p class="text-xs text-base-content/70">{{ t('mail.resetHelp') }}</p>
        <p v-if="error" class="text-sm text-error" role="alert">{{ error }}</p>
        <div class="flex justify-end gap-2">
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm" @click="emit('close')">{{ t('common.cancel') }}</button>
          <button type="submit" :disabled="busy" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm font-semibold disabled:opacity-50">
            {{ busy ? t('common.saving') : t('mail.resetSubmit') }}
          </button>
        </div>
      </form>
    </div>
  </div>
</template>
