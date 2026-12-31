<script setup lang="ts">
// 帳號申請、邀請連結（0124；決策紀錄第 45 條）：放在帳號分頁上方，只有進階管理者看得到這一頁。
// 規則（核准成檢視者、邀請不能給比自己多的權限、7 天、一次性）都在資料庫；擋下時把原因顯示出來。
// 拒絕、作廢按兩下才執行（同帳號分頁，不用 window.confirm）。
// 0125（決策紀錄第 46 條）：只列 email 確認過的申請；核准、拒絕寄信通知申請者；邀請填了 email 就寄邀請信（email 寄完不存）。
// 上方「系統寄信」：設定狀態、最近的寄信紀錄（不含收件地址）、寄測試信給自己
import { locale, t } from '@/shared/i18n'
import { computed, onMounted, ref } from 'vue'
import { groupName } from '@/shared/auth'
import { inviteState, inviteUrl, type AdminApi, type GroupRow, type InviteRow, type MailKind, type MailStatus, type SignupList } from './api'
import GroupPickDialog from './GroupPickDialog.vue'

const props = defineProps<{ api: AdminApi; groups: readonly GroupRow[] }>()
const emit = defineEmits<{ changed: [] }>()

const list = ref<SignupList | null>(null)
const invites = ref<InviteRow[]>([])
const busy = ref(false)
const notice = ref<{ text: string; error: boolean } | null>(null)
const confirming = ref<{ kind: 'reject' | 'revoke'; id: number } | null>(null)
/** 剛產生的邀請連結：只顯示這一次 */
const fresh = ref<{ url: string; expiresAt: string } | null>(null)
const picking = ref(false)
const inviteGroups = ref<number[]>([])
const inviteNote = ref('')
const inviteEmail = ref('')
const mail = ref<MailStatus | null>(null)
/** 寄信紀錄的種類名稱（語言檔 admin.mail.kind.*） */
const KIND_KEYS: Record<MailKind, string> = {
  email_verify: 'admin.mail.kindEmailVerify', application_verify: 'admin.mail.kindApplicationVerify', application_new: 'admin.mail.kindApplicationNew',
  application_approved: 'admin.mail.kindApproved', application_rejected: 'admin.mail.kindRejected', invite: 'admin.mail.kindInvite',
  password_reset: 'admin.mail.kindReset', test: 'admin.mail.kindTest',
  identity_linked: 'admin.mail.kindIdentityLinked', identity_unlinked: 'admin.mail.kindIdentityUnlinked',
}
const kindName = (k: MailKind) => t(KIND_KEYS[k] ?? k)
/** 用過、作廢、過期的也列出來（預設只列還能用的） */
const showAll = ref(false)

const when = (iso: string) => new Date(iso).toLocaleString(locale(), { timeZone: 'Asia/Taipei', hour12: false })
const groupsOf = (ids: readonly number[]) => props.groups.filter((g) => ids.includes(g.id))
const shownInvites = computed(() => (showAll.value ? invites.value : invites.value.filter((r) => inviteState(r) === 'usable')))
const stateName = (r: InviteRow) => {
  switch (inviteState(r)) {
    case 'usable': return t('admin.signup.stateUsable')
    case 'used': return t('admin.signup.stateUsed', { username: r.usedBy ?? '' })
    case 'revoked': return t('admin.signup.stateRevoked', { username: r.revokedBy ?? '' })
    default: return t('admin.signup.stateExpired')
  }
}

async function load() {
  try {
    const [s, inv, m] = await Promise.all([props.api.signups(), props.api.invites(), props.api.mail().catch(() => null)])
    list.value = s
    invites.value = inv
    mail.value = m
  } catch (e) {
    notice.value = { text: t('admin.signup.couldNotLoad', { message: (e as Error).message }), error: true }
  }
}

async function run(text: string, fn: () => Promise<unknown>, changed = false) {
  busy.value = true
  notice.value = null
  try {
    await fn()
    notice.value = { text, error: false }
    await load()
    if (changed) emit('changed')
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = false
    confirming.value = null
  }
}

/** 核准、拒絕的結果加上通知寄出了沒有（0125）；寄不出去不影響核准、拒絕，只是標成錯誤讓人看到 */
async function decide(text: string, fn: () => Promise<{ mailed: boolean; mailError: string | null }>, changed: boolean) {
  let extra = ''
  let failed = false
  await run(text, async () => {
    const r = await fn()
    if (r.mailed) extra = t('admin.mail.notified')
    else if (r.mailError) {
      extra = t('admin.mail.notNotified', { error: r.mailError })
      failed = true
    }
  }, changed)
  if (extra && notice.value && !notice.value.error) notice.value = { text: notice.value.text + t('common.sep') + extra, error: failed }
}
const approve = (id: number, username: string) => decide(t('admin.signup.approved', { username }), () => props.api.approveSignup(id), true)
const reject = (id: number, username: string) => decide(t('admin.signup.rejected', { username }), () => props.api.rejectSignup(id), false)
async function mailTest() {
  busy.value = true
  notice.value = null
  try {
    notice.value = { text: (await props.api.mailTest()).message, error: false }
    mail.value = await props.api.mail()
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
    mail.value = await props.api.mail().catch(() => mail.value)
  } finally {
    busy.value = false
  }
}
const revoke = (id: number) => run(t('admin.signup.revokedDone'), () => props.api.revokeInvite(id))

async function createInvite() {
  let mailText = ''
  let mailFailed = false
  await run(t('admin.signup.inviteCreated'), async () => {
    const to = inviteEmail.value.trim()
    const r = await props.api.createInvite([...inviteGroups.value], inviteNote.value.trim() || null, to || null, locale())
    fresh.value = { url: inviteUrl(window.location.origin, r.token), expiresAt: r.expiresAt }
    inviteNote.value = ''
    inviteEmail.value = ''
    if (r.mail?.sent) mailText = t('admin.mail.inviteSent', { email: to })
    else if (r.mail) {
      mailText = t('admin.mail.inviteNotSent', { error: r.mail.error ?? '' })
      mailFailed = true
    }
  })
  if (mailText && notice.value && !notice.value.error) notice.value = { text: notice.value.text + t('common.sep') + mailText, error: mailFailed }
}

async function copyLink() {
  if (!fresh.value) return
  try {
    await navigator.clipboard.writeText(fresh.value.url)
    notice.value = { text: t('admin.signup.linkCopied'), error: false }
  } catch {
    notice.value = { text: t('admin.users.couldNotCopyAutomaticallyPlease'), error: true }
  }
}

onMounted(() => {
  inviteGroups.value = props.groups.filter((g) => g.code === 'viewer').map((g) => g.id)
  void load()
})
</script>

<template>
  <section class="flex flex-col gap-3" data-testid="signups-panel">
    <p v-if="notice" :class="notice.error ? 'text-error' : 'text-success'" role="status" data-testid="signups-notice">{{ notice.text }}</p>

    <!-- 系統寄信（0125） -->
    <div v-if="mail" class="rounded border border-base-content/15 p-3" data-testid="mail-status">
      <h3 class="mb-1 font-semibold">{{ t('admin.mail.title') }}</h3>
      <p v-if="mail.enabled" class="text-sm">{{ t('admin.mail.enabled', { from: mail.from ?? '', origin: mail.linkOrigin }) }}</p>
      <p v-else class="text-sm text-warning" data-testid="mail-disabled">{{ t('admin.mail.disabled') }}</p>
      <p v-if="mail.lastError" class="text-sm text-error" data-testid="mail-last-error">
        {{ t('admin.mail.lastError', { at: mail.lastErrorAt ? when(mail.lastErrorAt) : '', error: mail.lastError }) }}
      </p>
      <p class="mt-1 flex flex-wrap items-center gap-2 text-sm">
        <button type="button" class="rounded border border-base-content/30 px-2 py-0.5" :disabled="busy || !mail.enabled" data-testid="mail-test"
                @click="mailTest">{{ t('admin.mail.test') }}</button>
        <span class="text-xs text-base-content/70">{{ t('admin.mail.testHelp') }}</span>
      </p>
      <details v-if="mail.log.length" class="mt-2 text-sm">
        <summary class="cursor-pointer">{{ t('admin.mail.logTitle', { n: mail.log.length }) }}</summary>
        <table class="mt-1 min-w-max text-xs">
          <tbody>
            <tr v-for="r in mail.log" :key="r.id" class="border-b border-base-content/10 align-top">
              <td class="px-2 py-0.5">{{ when(r.sentAt) }}</td>
              <td class="px-2 py-0.5">{{ kindName(r.kind) }}</td>
              <td class="px-2 py-0.5" :class="r.ok ? 'text-success' : 'text-error'">{{ r.ok ? t('admin.mail.ok') : t('admin.mail.failed', { error: r.error ?? '' }) }}</td>
            </tr>
          </tbody>
        </table>
        <p class="mt-1 text-xs text-base-content/70">{{ t('admin.mail.logHelp') }}</p>
      </details>
    </div>

    <!-- 待核准的申請 -->
    <div class="rounded border border-base-content/15 p-3" data-testid="signup-list">
      <h3 class="mb-1 font-semibold">{{ t('admin.signup.pendingTitle') }}</h3>
      <p v-if="list" class="mb-2 text-sm text-base-content/80">
        {{ list.open ? t('admin.signup.openNote', { n: list.applications.length, max: list.pendingMax }) : t('admin.signup.closedNote', { n: list.applications.length }) }}
        <a href="#settings" class="underline">{{ t('admin.signup.toSettings') }}</a>
      </p>
      <p v-if="list && !list.applications.length" class="text-sm text-base-content/70">{{ t('admin.signup.none') }}</p>
      <div v-else-if="list" class="overflow-x-auto">
        <table class="min-w-max text-sm">
          <thead>
            <tr class="border-b border-base-content/20 text-left">
              <th class="px-2 py-1">{{ t('login.username') }}</th>
              <th class="px-2 py-1">{{ t('admin.users.displayName') }}</th>
              <th class="px-2 py-1">{{ t('mail.email') }}</th>
              <th class="px-2 py-1">{{ t('admin.signup.note') }}</th>
              <th class="px-2 py-1">{{ t('admin.signup.appliedAt') }}</th>
              <th class="px-2 py-1"></th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="a in list.applications" :key="a.id" class="border-b border-base-content/10 align-top" :data-testid="`signup-${a.username}`">
              <td class="px-2 py-1 font-mono">{{ a.username }}</td>
              <td class="px-2 py-1">{{ a.displayName }}</td>
              <td class="px-2 py-1">{{ a.email ?? '' }}</td>
              <td class="max-w-xs px-2 py-1 whitespace-pre-wrap">{{ a.note }}</td>
              <td class="px-2 py-1">{{ when(a.appliedAt) }}</td>
              <td class="px-2 py-1 whitespace-nowrap">
                <button type="button" class="mr-1 rounded border border-base-content/30 px-2 py-0.5" :disabled="busy"
                        :data-testid="`approve-${a.username}`" @click="approve(a.id, a.username)">{{ t('admin.signup.approve') }}</button>
                <button v-if="confirming?.kind === 'reject' && confirming.id === a.id" type="button"
                        class="rounded border border-error px-2 py-0.5 text-error" :disabled="busy"
                        :data-testid="`reject-confirm-${a.username}`" @click="reject(a.id, a.username)">{{ t('admin.signup.rejectConfirm') }}</button>
                <button v-else type="button" class="rounded border border-base-content/30 px-2 py-0.5" :disabled="busy"
                        :data-testid="`reject-${a.username}`" @click="confirming = { kind: 'reject', id: a.id }">{{ t('admin.signup.reject') }}</button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <p class="mt-2 text-xs text-base-content/70">{{ t('admin.signup.pendingHelp') }}</p>
    </div>

    <!-- 邀請連結 -->
    <div class="rounded border border-base-content/15 p-3" data-testid="invite-section">
      <h3 class="mb-1 font-semibold">{{ t('admin.signup.inviteTitle') }}</h3>
      <p class="mb-2 text-sm text-base-content/80">{{ t('admin.signup.inviteHelp') }}{{ t('admin.mail.inviteHelp') }}</p>

      <!-- 剛產生的連結：只顯示這一次 -->
      <div v-if="fresh" class="mb-3 rounded border-2 border-warning bg-base-100 p-3" data-testid="invite-fresh">
        <p class="mb-1 font-semibold">{{ t('admin.signup.linkOnce', { until: when(fresh.expiresAt) }) }}</p>
        <p class="mb-2 flex flex-wrap items-center gap-2">
          <code class="rounded bg-base-200 px-2 py-1 text-sm break-all select-all" data-testid="invite-url">{{ fresh.url }}</code>
          <button type="button" class="rounded border border-base-content/30 px-2 py-1" @click="copyLink">{{ t('edit.refImage.copy') }}</button>
        </p>
        <button type="button" class="underline" @click="fresh = null">{{ t('admin.signup.linkDone') }}</button>
      </div>

      <form class="mb-3 flex flex-wrap items-end gap-2" data-testid="invite-create" @submit.prevent="createInvite">
        <div class="flex flex-col text-sm">{{ t('admin.users.groups') }}
          <div class="flex flex-wrap items-center gap-1 py-1">
            <span v-for="g in groupsOf(inviteGroups)" :key="g.id" class="rounded bg-base-content/10 px-1.5 py-0.5 text-xs">{{ groupName(g) }}</span>
            <button type="button" class="rounded border border-base-content/30 px-2 py-0.5 text-xs" data-testid="invite-groups"
                    @click="picking = true">{{ t('admin.users.pickGroups') }}</button>
          </div>
        </div>
        <label class="flex flex-col text-sm">{{ t('admin.signup.inviteNote') }}
          <input v-model="inviteNote" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="200" data-testid="invite-note" />
        </label>
        <label class="flex flex-col text-sm">{{ t('admin.mail.inviteEmail') }}
          <input v-model="inviteEmail" type="email" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="254"
                 :disabled="!mail?.enabled" :placeholder="mail?.enabled ? '' : t('admin.mail.inviteEmailOff')" data-testid="invite-email" />
        </label>
        <button type="submit" class="rounded border border-base-content/30 px-3 py-1" :disabled="busy || !inviteGroups.length"
                data-testid="invite-submit">{{ t('admin.signup.inviteCreate') }}</button>
      </form>

      <label class="mb-1 flex items-center gap-1 text-sm">
        <input v-model="showAll" type="checkbox" data-testid="invite-show-all" /> {{ t('admin.signup.showAll') }}
      </label>
      <p v-if="!shownInvites.length" class="text-sm text-base-content/70">{{ t('admin.signup.noInvites') }}</p>
      <div v-else class="overflow-x-auto">
        <table class="min-w-max text-sm">
          <thead>
            <tr class="border-b border-base-content/20 text-left">
              <th class="px-2 py-1">{{ t('admin.signup.inviteNote') }}</th>
              <th class="px-2 py-1">{{ t('admin.users.groups') }}</th>
              <th class="px-2 py-1">{{ t('admin.signup.createdBy') }}</th>
              <th class="px-2 py-1">{{ t('admin.signup.expiresAt') }}</th>
              <th class="px-2 py-1">{{ t('admin.signup.state') }}</th>
              <th class="px-2 py-1"></th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="r in shownInvites" :key="r.id" class="border-b border-base-content/10 align-top" :data-testid="`invite-${r.id}`">
              <td class="px-2 py-1">{{ r.note ?? '' }}</td>
              <td class="px-2 py-1">{{ groupsOf(r.groups).map(groupName).join(t('common.listSep')) }}</td>
              <td class="px-2 py-1">{{ r.createdBy }}{{ t('common.paren', { text: when(r.createdAt) }) }}</td>
              <td class="px-2 py-1">{{ when(r.expiresAt) }}</td>
              <td class="px-2 py-1">{{ stateName(r) }}<span v-if="r.mailedAt" class="ms-1 text-xs text-base-content/70">{{ t('admin.mail.mailedAt', { at: when(r.mailedAt) }) }}</span></td>
              <td class="px-2 py-1 whitespace-nowrap">
                <template v-if="inviteState(r) === 'usable'">
                  <button v-if="confirming?.kind === 'revoke' && confirming.id === r.id" type="button"
                          class="rounded border border-error px-2 py-0.5 text-error" :disabled="busy"
                          :data-testid="`revoke-confirm-${r.id}`" @click="revoke(r.id)">{{ t('admin.signup.revokeConfirm') }}</button>
                  <button v-else type="button" class="rounded border border-base-content/30 px-2 py-0.5" :disabled="busy"
                          :data-testid="`revoke-${r.id}`" @click="confirming = { kind: 'revoke', id: r.id }">{{ t('admin.signup.revoke') }}</button>
                </template>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>

    <GroupPickDialog v-if="picking" :title="t('admin.signup.inviteGroupsTitle')" :groups="groups" :selected="inviteGroups"
                     :ok-label="t('admin.users.useGroups')" @ok="(ids) => ((inviteGroups = ids), (picking = false))" @close="picking = false" />
  </section>
</template>
