<script setup lang="ts">
// Google 的登入按鈕（0141；決策紀錄第 50 條）：套件 @jamesky98/google-login-vue 接上本站的 API、語言與樣式。
// 網站沒設定 Client ID 時整塊不顯示（含前面的分隔線，放在預設 slot）；選好帳號後由 credential 事件交出 ID token
import { GoogleButton, type GoogleButtonState } from '@jamesky98/google-login-vue'
import { locale, t } from '@/shared/i18n'
import { createAuthApi } from '../auth'

defineProps<{ text: 'signin_with' | 'continue_with' }>()
const emit = defineEmits<{ credential: [string]; state: [GoogleButtonState] }>()
const loadConfig = () => createAuthApi().googleConfig()
</script>

<template>
  <GoogleButton :load-config="loadConfig" :text="text" :locale="locale()" data-testid="google-login"
                @credential="emit('credential', $event)" @state="emit('state', $event)">
    <template #default><slot /></template>
    <template #failed>
      <p class="text-xs text-base-content/70" data-testid="google-failed">{{ t('google.loadFailed') }}</p>
    </template>
  </GoogleButton>
</template>
