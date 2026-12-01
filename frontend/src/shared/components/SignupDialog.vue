<script setup lang="ts">
// 申請帳號、用邀請連結建帳號（0124；決策紀錄第 45 條）。
// 公開申請：送出後要等管理者核准才能登入；邀請連結：建好就登入（群組照邀請給）。
// 帳號名稱的格式、重複、開關、上限都由後端與資料庫擋，這裡只先比對兩次密碼。
// 0125：兩種都要填 email；申請先寄確認信（點了才送給管理者），邀請建好帳號後寄確認信（帳號照常能用）
import { onMounted, ref } from 'vue'
import { groupName, useAuth, type InviteInfo } from '../auth'
import { locale, t } from '@/shared/i18n'

const props = defineProps<{ mode: 'apply' | 'invite'; token?: string }>()
const emit = defineEmits<{ close: []; done: [] }>()

const auth = useAuth()
const username = ref('')
const displayName = ref('')
const password = ref('')
const confirm = ref('')
const note = ref('')
const email = ref('')
const error = ref('')
const busy = ref(false)
/** 申請送出後的說明（顯示後只剩關閉鈕） */
const sent = ref('')
/** 邀請：查到的內容；查不到時 inviteError 有說明 */
const invite = ref<InviteInfo | null>(null)
const inviteError = ref('')
const checking = ref(props.mode === 'invite')

const when = (iso: string) => new Date(iso).toLocaleString(locale(), { timeZone: 'Asia/Taipei', hour12: false })

onMounted(async () => {
  if (props.mode !== 'invite') return
  try {
    if (!props.token) throw new Error(t('signup.inviteInvalid'))
    invite.value = await auth.inviteCheck(props.token)
  } catch (e) {
    inviteError.value = e instanceof Error ? e.message : String(e)
  } finally {
    checking.value = false
  }
})

async function submit() {
  error.value = ''
  if (password.value !== confirm.value) {
    error.value = t('signup.mismatch')
    return
  }
  busy.value = true
  try {
    const a = { username: username.value.trim(), displayName: displayName.value.trim(), password: password.value, email: email.value.trim() }
    if (props.mode === 'apply') {
      sent.value = await auth.apply({ ...a, note: note.value.trim() })
    } else {
      await auth.inviteAccept(props.token!, a)
      emit('done')
    }
    password.value = confirm.value = ''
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
    <div class="max-h-full w-full max-w-sm overflow-y-auto rounded-lg border border-base-content/20 bg-base-100 p-5 text-base-content shadow-lg">
      <h2 class="mb-3 text-lg font-semibold">{{ mode === 'apply' ? t('signup.applyTitle') : t('signup.inviteTitle') }}</h2>

      <p v-if="checking" class="text-sm">{{ t('signup.checking') }}</p>
      <template v-else-if="mode === 'invite' && inviteError">
        <p class="mb-3 text-sm text-error" role="alert" data-testid="invite-error">{{ inviteError }}</p>
        <div class="flex justify-end">
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm" @click="emit('close')">{{ t('common.close') }}</button>
        </div>
      </template>
      <template v-else-if="sent">
        <p class="mb-3 text-sm" data-testid="signup-sent">{{ sent }}</p>
        <div class="flex justify-end">
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm" @click="emit('close')">{{ t('common.close') }}</button>
        </div>
      </template>

      <form v-else class="flex flex-col gap-3" data-testid="signup-form" @submit.prevent="submit">
        <p v-if="mode === 'apply'" class="text-sm">{{ t('signup.applyIntro') }}</p>
        <p v-else-if="invite" class="text-sm" data-testid="invite-info">
          {{ t('signup.inviteIntro', { groups: invite.groups.map(groupName).join(t('common.listSep')), until: when(invite.expiresAt) }) }}
        </p>
        <label class="flex flex-col gap-1 text-sm">
          {{ t('signup.username') }}
          <input v-model="username" name="username" autocomplete="username" required minlength="3" maxlength="32"
                 class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
          <span class="text-xs text-base-content/70">{{ t('signup.usernameHint') }}</span>
        </label>
        <label class="flex flex-col gap-1 text-sm">
          {{ t('signup.displayName') }}
          <input v-model="displayName" name="displayName" autocomplete="name" required maxlength="50"
                 class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
        </label>
        <label class="flex flex-col gap-1 text-sm">
          {{ t('mail.email') }}
          <input v-model="email" name="email" type="email" autocomplete="email" required maxlength="254"
                 class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
          <span class="text-xs text-base-content/70">{{ mode === 'apply' ? t('signup.emailHelpApply') : t('signup.emailHelpInvite') }}</span>
        </label>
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
        <label v-if="mode === 'apply'" class="flex flex-col gap-1 text-sm">
          {{ t('signup.note') }}
          <textarea v-model="note" name="note" required maxlength="200" rows="2"
                    class="rounded border border-base-content/30 bg-base-100 px-2 py-1 text-base-content" />
        </label>
        <p v-if="mode === 'apply'" class="text-xs text-base-content/70" data-testid="signup-privacy">{{ t('signup.privacy') }}</p>
        <!-- 隱私權政策與服務條款（0128；決策紀錄第 47 條決定二第 4 點）：另開分頁，表單填到一半不會不見 -->
        <p v-if="mode === 'apply'" class="text-xs text-base-content/70" data-testid="signup-policies">
          {{ t('signup.agree') }}
          <a href="/about/#privacy" target="_blank" rel="noopener" class="text-primary hover:underline">{{ t('about.nav.privacy') }}</a>{{ t('common.sep') }}<a
             href="/about/#terms" target="_blank" rel="noopener" class="text-primary hover:underline">{{ t('about.nav.terms') }}</a>
        </p>
        <p v-if="error" class="text-sm text-error" role="alert">{{ error }}</p>
        <div class="flex justify-end gap-2">
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm" @click="emit('close')">{{ t('common.cancel') }}</button>
          <button type="submit" :disabled="busy" class="rounded border border-base-content/30 bg-base-100 px-3 py-1 text-sm font-semibold disabled:opacity-50">
            {{ busy ? t('common.saving') : mode === 'apply' ? t('signup.applySubmit') : t('signup.inviteSubmit') }}
          </button>
        </div>
      </form>
    </div>
  </div>
</template>
