<script setup lang="ts">
// 登入與改密碼對話框。帳號由管理者建立、邀請連結建立，或公開申請經管理者核准（0124；決策紀錄第 45 條，canApply 時顯示「申請帳號」）；
// 管理者建立的第一次登入一定要先改臨時密碼（後端也擋，決策紀錄第 15 條）。
import { computed, ref, watch } from 'vue'
import { GoogleSignupNeeded, useAuth, type GoogleSignup } from '../auth'
import { t } from '@/shared/i18n'
import GoogleButton from './GoogleButton.vue'
import GoogleSignupForm from './GoogleSignupForm.vue'

// canForgot：顯示「忘記密碼？」（0125；寄重設連結到確認過的 email，只有瀏覽頁有這個對話窗）
const props = withDefaults(defineProps<{ mode: 'login' | 'change'; notice?: string; canApply?: boolean; canForgot?: boolean }>(), { canApply: false, canForgot: false })
const emit = defineEmits<{ close: []; done: []; apply: []; forgot: [] }>()

const auth = useAuth()
const username = ref('')
const password = ref('')
const current = ref('')
const next = ref('')
const confirm = ref('')
const error = ref('')
const busy = ref(false)
// 須改密碼時不能關閉（關了也什麼都不能做）
const forced = computed(() => props.mode === 'change' && auth.user.value?.mustChangePassword === true)

watch(() => props.mode, () => (error.value = ''))

async function submitLogin() {
  error.value = ''
  busy.value = true
  try {
    const u = await auth.login(username.value.trim(), password.value)
    password.value = ''
    if (!u.mustChangePassword) emit('done')
    // 須改密碼：父元件依 user.mustChangePassword 切換到改密碼表單
  } catch (e) {
    error.value = e instanceof Error ? e.message : String(e)
  } finally {
    busy.value = false
  }
}

/** Google 按鈕拿到的 ID token（0141）：後端驗過、而且綁定過才登入；失敗後重畫按鈕（換新的 nonce） */
const googleAttempt = ref(0)
/** 沒有帳號、可以用 Google 建立（0142）：換成建立帳號的表單 */
const creating = ref<{ credential: string; info: GoogleSignup } | null>(null)
async function googleLogin(credential: string) {
  error.value = ''
  busy.value = true
  try {
    const u = await auth.googleLogin(credential)
    if (!u.mustChangePassword) emit('done')
  } catch (e) {
    if (e instanceof GoogleSignupNeeded) creating.value = { credential, info: e.signup }
    else error.value = e instanceof Error ? e.message : String(e)
    googleAttempt.value++
  } finally {
    busy.value = false
  }
}

async function submitChange() {
  error.value = ''
  if (next.value !== confirm.value) {
    error.value = t('login.mismatch')
    return
  }
  busy.value = true
  try {
    await auth.changePassword(current.value, next.value)
    current.value = next.value = confirm.value = ''
    emit('done')
  } catch (e) {
    error.value = e instanceof Error ? e.message : String(e)
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <!-- 浮動面板：base-100 當底、base-content 當字（CLAUDE.md 第七節 FlyonUI 主題色） -->
  <div class="fixed inset-0 z-50 flex items-center justify-center bg-base-content/40 p-4" role="dialog" aria-modal="true">
    <div class="w-full max-w-sm rounded-lg border border-base-content/20 bg-base-100 p-5 text-base-content shadow-lg">
      <GoogleSignupForm v-if="mode === 'login' && creating" :credential="creating.credential" :info="creating.info"
                        @done="emit('done')" @back="creating = null" />
      <template v-else-if="mode === 'login'">
        <h2 class="mb-3 text-lg font-semibold">{{ t('login.title') }}</h2>
        <p v-if="notice" class="mb-3 text-sm" data-testid="login-notice">{{ notice }}</p>
        <form class="flex flex-col gap-3" data-testid="login-form" @submit.prevent="submitLogin">
          <label class="flex flex-col gap-1 text-sm">
            {{ t('login.username') }}
            <input v-model="username" name="username" autocomplete="username" required
                   class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
          </label>
          <label class="flex flex-col gap-1 text-sm">
            {{ t('login.password') }}
            <input v-model="password" name="password" type="password" autocomplete="current-password" required
                   class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
          </label>
          <p v-if="error" class="text-sm text-error" role="alert">{{ error }}</p>
          <div class="flex justify-end gap-2">
            <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm" @click="emit('close')">{{ t('common.cancel') }}</button>
            <button type="submit" :disabled="busy" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm font-semibold disabled:opacity-50">
              {{ busy ? t('login.busy') : t('login.title') }}
            </button>
          </div>
          <p v-if="canForgot" class="text-right text-sm">
            <button type="button" class="underline" data-testid="open-forgot" @click="emit('forgot')">{{ t('mail.forgotLink') }}</button>
          </p>
          <p v-if="canApply" class="text-right text-sm">
            {{ t('signup.noAccount') }}
            <button type="button" class="underline" data-testid="open-apply" @click="emit('apply')">{{ t('signup.applyTitle') }}</button>
          </p>
        </form>
        <GoogleButton :key="googleAttempt" class="mt-4" text="signin_with" @credential="googleLogin">
          <p class="mb-3 border-t border-base-content/15 pt-3 text-center text-xs text-base-content/70">{{ t('google.or') }}</p>
        </GoogleButton>
      </template>

      <template v-else>
        <h2 class="mb-3 text-lg font-semibold">{{ t('login.changeTitle') }}</h2>
        <p v-if="forced" class="mb-3 text-sm" data-testid="must-change">{{ t('login.mustChange') }}</p>
        <form class="flex flex-col gap-3" data-testid="change-form" @submit.prevent="submitChange">
          <label class="flex flex-col gap-1 text-sm">
            {{ t('login.current') }}
            <input v-model="current" name="current" type="password" autocomplete="current-password" required
                   class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
          </label>
          <label class="flex flex-col gap-1 text-sm">
            {{ t('login.next') }}
            <input v-model="next" name="next" type="password" autocomplete="new-password" required minlength="10"
                   class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
          </label>
          <label class="flex flex-col gap-1 text-sm">
            {{ t('login.confirm') }}
            <input v-model="confirm" name="confirm" type="password" autocomplete="new-password" required
                   class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
          </label>
          <p v-if="error" class="text-sm text-error" role="alert">{{ error }}</p>
          <div class="flex justify-end gap-2">
            <button v-if="!forced" type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm" @click="emit('close')">{{ t('common.cancel') }}</button>
            <button type="submit" :disabled="busy" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm font-semibold disabled:opacity-50">
              {{ busy ? t('common.saving') : t('login.changeTitle') }}
            </button>
          </div>
        </form>
      </template>
    </div>
  </div>
</template>
