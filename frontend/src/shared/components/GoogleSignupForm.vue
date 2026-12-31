<script setup lang="ts">
// 用 Google 建立檢視者帳號（0142；決策紀錄第 50 條第 5 節）：登入對話窗裡，沒有帳號的人選好 Google 帳號後出現。
// 名稱預先填好、可以改；按「建立」才建（不會一登入就自動建）。同一個 ID token 再送一次，由後端重新驗
import { ref } from 'vue'
import { useAuth, type GoogleSignup } from '../auth'
import { t } from '@/shared/i18n'

const props = defineProps<{ credential: string; info: GoogleSignup }>()
const emit = defineEmits<{ done: []; back: [] }>()

const auth = useAuth()
const username = ref(props.info.username)
const displayName = ref(props.info.displayName)
const error = ref('')
const busy = ref(false)

async function submit() {
  error.value = ''
  busy.value = true
  try {
    await auth.googleSignup(props.credential, { username: username.value.trim(), displayName: displayName.value.trim() })
    emit('done')
  } catch (e) {
    error.value = e instanceof Error ? e.message : String(e)
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <h2 class="mb-3 text-lg font-semibold">{{ t('google.signupTitle') }}</h2>
  <form class="flex flex-col gap-3" data-testid="google-signup-form" @submit.prevent="submit">
    <p class="text-sm">{{ info.email ? t('google.signupIntro', { email: info.email }) : t('google.signupIntroNoEmail') }}</p>
    <label class="flex flex-col gap-1 text-sm">
      {{ t('signup.username') }}
      <input v-model="username" name="username" autocomplete="off" required minlength="3" maxlength="32"
             class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
      <span class="text-xs text-base-content/70">{{ t('signup.usernameHint') }}</span>
    </label>
    <label class="flex flex-col gap-1 text-sm">
      {{ t('signup.displayName') }}
      <input v-model="displayName" name="displayName" autocomplete="name" required maxlength="50"
             class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
    </label>
    <p class="text-xs text-base-content/70" data-testid="google-signup-privacy">{{ t('google.signupPrivacy') }}</p>
    <p class="text-xs text-base-content/70">
      {{ t('google.signupAgree') }}
      <a href="/about/#privacy" target="_blank" rel="noopener" class="text-primary hover:underline">{{ t('about.nav.privacy') }}</a>{{ t('common.sep') }}<a
         href="/about/#terms" target="_blank" rel="noopener" class="text-primary hover:underline">{{ t('about.nav.terms') }}</a>
    </p>
    <p v-if="error" class="text-sm text-error" role="alert">{{ error }}</p>
    <div class="flex justify-end gap-2">
      <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm" @click="emit('back')">{{ t('google.signupBack') }}</button>
      <button type="submit" :disabled="busy" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm font-semibold disabled:opacity-50">
        {{ busy ? t('common.saving') : t('signup.inviteSubmit') }}
      </button>
    </div>
  </form>
</template>
