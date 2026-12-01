<script setup lang="ts">
// 帳號管理（決策紀錄第 19 條）：新增、改名稱與群組、停用／啟用、重設密碼、解除鎖定。不刪帳號（資料庫不給刪）。
// 權限給群組、帳號加入群組（0115；決策紀錄第 44 條），只有進階管理者能用這一頁。
// 保護規則在資料庫（0115）：不能停用自己、不能拿掉自己的進階管理權限、至少留一個使用中的進階管理者、
// 不能給出比自己多的權限、不能改權限比自己多的帳號；擋下時把原因顯示出來（前端不先猜，規則只在資料庫）。
// 會影響別人能不能登入的動作（停用、重設密碼）按兩下才執行（不用 window.confirm：自動化測試會被擋，畫面也不一致）。
import { t } from '@/shared/i18n'
import { computed, onMounted, reactive, ref } from 'vue'
import { PERMISSIONS, groupName, permName } from '@/shared/auth'
import { fmtTime, isLocked, type AdminApi, type AdminUser, type GroupRow } from './api'
import GroupPickDialog from './GroupPickDialog.vue'
import SignupsPanel from './SignupsPanel.vue'

const props = defineProps<{ api: AdminApi; me: string }>()

const users = ref<AdminUser[]>([])
const groups = ref<GroupRow[]>([])
const loading = ref(false)
const busy = ref(false)
const notice = ref<{ text: string; error: boolean } | null>(null)
/** 剛建立或剛重設的臨時密碼：只顯示這一次，離開或關掉就看不到了 */
const temp = ref<{ username: string; password: string; created: boolean } | null>(null)
const confirming = ref<{ id: number; action: 'disable' | 'reset' } | null>(null)
/** 每一列正在改的名稱（沒改的不送）；群組在對話窗改，按儲存就送 */
const drafts = reactive<Record<number, { displayName: string }>>({})
/** 選群組的對話窗：new＝新增帳號的表單，數字＝那個帳號 */
const picking = ref<'new' | number | null>(null)
/** 依群組篩選帳號：all＝全部、none＝沒有群組、數字＝群組 id */
const groupFilter = ref<'all' | 'none' | number>('all')
const form = reactive({ username: '', displayName: '', groups: [] as number[] })

const activeAdmins = computed(() => users.value.filter((u) => u.permissions.includes('admin_r') && u.status === 'active').length)
/** 新增帳號預設放進內建的「檢視者」 */
const defaultGroups = () => groups.value.filter((g) => g.code === 'viewer').map((g) => g.id)
const sameSet = (a: readonly number[], b: readonly number[]) => a.length === b.length && a.every((x) => b.includes(x))
/** 群組 id → 群組（標籤照群組清單的順序） */
const groupsOf = (ids: readonly number[]) => groups.value.filter((g) => ids.includes(g.id))
const shownUsers = computed(() => {
  const f = groupFilter.value
  if (f === 'all') return users.value
  if (f === 'none') return users.value.filter((u) => !u.groups.length)
  return users.value.filter((u) => u.groups.includes(f))
})
const pickUser = computed(() => (typeof picking.value === 'number' ? users.value.find((u) => u.id === picking.value) ?? null : null))
// 照權限的固定順序列（與群組對話窗、群組分頁相同），不照資料庫回來的順序
const permList = (u: AdminUser) => PERMISSIONS.filter((p) => u.permissions.includes(p)).map(permName).join(t('common.listSep'))

/** 載入時就建好（不在畫面渲染中寫入響應式資料） */
function draftOf(u: AdminUser) {
  return drafts[u.id]
}
function dirty(u: AdminUser) {
  const d = drafts[u.id]
  return !!d && d.displayName.trim() !== u.displayName
}

async function load() {
  loading.value = true
  try {
    const [list, gs] = await Promise.all([props.api.users(), props.api.groups()])
    for (const k of Object.keys(drafts)) delete drafts[Number(k)]
    for (const u of list) drafts[u.id] = { displayName: u.displayName }
    const first = !groups.value.length
    groups.value = gs
    if (first && !form.groups.length) form.groups = defaultGroups()
    // 篩選的群組被刪掉了：回到全部
    if (typeof groupFilter.value === 'number' && !gs.some((g) => g.id === groupFilter.value)) groupFilter.value = 'all'
    users.value = list
  } catch (e) {
    notice.value = { text: t('admin.users.couldNotLoadAccounts', { message: (e as Error).message }), error: true }
  } finally {
    loading.value = false
  }
}

async function run(text: string, fn: () => Promise<unknown>) {
  busy.value = true
  notice.value = null
  try {
    await fn()
    notice.value = { text, error: false }
    await load()
  } catch (e) {
    notice.value = { text: (e as Error).message, error: true }
  } finally {
    busy.value = false
    confirming.value = null
  }
}

async function create() {
  const u = { username: form.username.trim().toLowerCase(), displayName: form.displayName.trim(), groups: [...form.groups] }
  await run(t('admin.users.addedAccount', { username: u.username }), async () => {
    const r = await props.api.createUser(u)
    temp.value = { username: r.user.username, password: r.tempPassword, created: true }
    form.username = ''
    form.displayName = ''
    form.groups = defaultGroups()
  })
}

function save(u: AdminUser) {
  return run(t('admin.users.updated', { username: u.username }), () => props.api.updateUser(u.id, { displayName: drafts[u.id].displayName.trim() }))
}

async function picked(ids: number[]) {
  const target = picking.value
  if (target === 'new') {
    form.groups = ids
    picking.value = null
    return
  }
  const u = pickUser.value
  if (!u) return
  if (sameSet(ids, u.groups)) {
    picking.value = null
    return
  }
  await run(t('admin.users.groupsUpdated', { username: u.username }), () => props.api.updateUser(u.id, { groups: ids }))
  // 資料庫擋下（例如越權）時對話窗留著，原因顯示在上方
  if (!notice.value?.error) picking.value = null
}

function setStatus(u: AdminUser, status: 'active' | 'disabled') {
  return run(status === 'disabled' ? t('admin.users.disabledSignedOut', { username: u.username }) : t('admin.users.enabled', { username: u.username }), () => props.api.updateUser(u.id, { status }))
}

function reset(u: AdminUser) {
  return run(t('admin.users.resetPasswordSignedOutAll', { username: u.username }), async () => {
    temp.value = { username: u.username, password: await props.api.resetPassword(u.id), created: false }
  })
}

function unlock(u: AdminUser) {
  return run(t('admin.users.unlocked', { username: u.username }), () => props.api.unlock(u.id))
}

async function copyTemp() {
  if (!temp.value) return
  try {
    await navigator.clipboard.writeText(temp.value.password)
    notice.value = { text: t('admin.users.temporaryPasswordCopied'), error: false }
  } catch {
    notice.value = { text: t('admin.users.couldNotCopyAutomaticallyPlease'), error: true }
  }
}

onMounted(load)
</script>

<template>
  <section class="flex flex-col gap-4" data-testid="users-panel">
    <p v-if="notice" :class="notice.error ? 'text-error' : 'text-success'" role="status" data-testid="users-notice">{{ notice.text }}</p>

    <!-- 帳號申請、邀請連結（0124）：核准後帳號清單跟著重新載入 -->
    <SignupsPanel v-if="groups.length" :api="api" :groups="groups" @changed="load" />

    <!-- 臨時密碼：只顯示這一次 -->
    <div v-if="temp" class="rounded border-2 border-warning bg-base-100 p-3" data-testid="temp-password">
      <p class="mb-1 font-semibold">{{ t('admin.users.temporaryPasswordShownOnlyOnce', { created: temp.created ? t('admin.users.newAccount') : t('admin.users.passwordReset'), username: temp.username }) }}</p>
      <p class="mb-2 flex flex-wrap items-center gap-2">
        <code class="rounded bg-base-200 px-2 py-1 text-lg select-all" data-testid="temp-password-value">{{ temp.password }}</code>
        <button type="button" class="rounded border border-base-content/30 px-2 py-1" @click="copyTemp">{{ t('edit.refImage.copy') }}</button>
      </p>
      <p class="text-sm text-base-content/80">{{ t('admin.users.givePersonSecurelyPersonPhone') }}</p>
      <button type="button" class="mt-2 underline" @click="temp = null">{{ t('admin.users.iHaveGivenThemClose') }}</button>
    </div>

    <!-- 新增帳號 -->
    <form class="flex flex-wrap items-end gap-2 rounded border border-base-content/15 p-3" data-testid="user-create" @submit.prevent="create">
      <h3 class="basis-full font-semibold">{{ t('admin.users.addAccount') }}</h3>
      <label class="flex flex-col text-sm">{{ t('admin.users.usernameLowercaseLettersDigits') }}
        <input v-model="form.username" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="32" required data-testid="new-username" />
      </label>
      <label class="flex flex-col text-sm">{{ t('admin.users.displayName') }}
        <input v-model="form.displayName" class="rounded border border-base-content/30 bg-base-100 px-2 py-1" maxlength="50" required data-testid="new-display-name" />
      </label>
      <div class="flex flex-col text-sm" data-testid="new-groups">{{ t('admin.users.groups') }}
        <div class="flex flex-wrap items-center gap-1 py-1">
          <span v-for="g in groupsOf(form.groups)" :key="g.id" class="rounded-full bg-primary/15 px-2" :data-testid="`new-tag-${g.code}`">{{ groupName(g) }}</span>
          <span v-if="!form.groups.length" class="text-base-content/60">{{ t('perm.noGroup') }}</span>
          <button type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" data-testid="new-groups-pick" @click="picking = 'new'">{{ t('admin.users.pickGroups') }}</button>
        </div>
      </div>
      <button type="submit" class="btn-solid rounded px-3 py-1" :disabled="busy" data-testid="user-create-submit">{{ t('admin.users.addCreateTemporaryPassword') }}</button>
    </form>

    <!-- 帳號清單 -->
    <label class="flex items-center gap-2 text-sm">{{ t('admin.users.filterByGroup') }}
      <select v-model="groupFilter" class="rounded border border-base-content/30 bg-base-100 px-1 py-0.5" data-testid="users-group-filter">
        <option value="all">{{ t('admin.users.allGroups', { n: users.length }) }}</option>
        <option v-for="g in groups" :key="g.id" :value="g.id">{{ groupName(g) }}{{ t('common.paren', { text: String(users.filter((u) => u.groups.includes(g.id)).length) }) }}</option>
        <option value="none">{{ t('perm.noGroup') }}{{ t('common.paren', { text: String(users.filter((u) => !u.groups.length).length) }) }}</option>
      </select>
    </label>
    <div class="overflow-x-auto">
      <table class="min-w-max text-sm" data-testid="users-table">
        <thead>
          <tr class="border-b border-base-content/20 text-left">
            <th class="px-2 py-1">{{ t('login.username') }}</th><th class="px-2 py-1">{{ t('admin.users.displayName') }}</th><th class="px-2 py-1">{{ t('mail.email') }}</th><th class="px-2 py-1">{{ t('admin.users.groups') }}</th><th class="px-2 py-1">{{ t('filter.status') }}</th>
            <th class="px-2 py-1">{{ t('admin.users.lastSign') }}</th><th class="px-2 py-1">{{ t('admin.layers.lastChanged') }}</th><th class="px-2 py-1">{{ t('admin.lang.actions') }}</th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="u in shownUsers" :key="u.id" class="border-b border-base-content/10 align-top" :data-testid="`user-${u.username}`">
            <td class="px-2 py-1 font-mono">{{ u.username }}<span v-if="u.username === me" class="ms-1 text-xs text-base-content/60">{{ t('admin.users.you') }}</span></td>
            <td class="px-2 py-1">
              <input v-model="draftOf(u).displayName" class="w-36 rounded border border-base-content/30 bg-base-100 px-1" maxlength="50" />
            </td>
            <!-- email（0125）：本人填、確認後才生效；管理者只看不改 -->
            <td class="px-2 py-1 text-xs" :data-testid="`email-${u.username}`">
              <div v-if="u.email">{{ u.email }}</div>
              <div v-if="u.emailPending" class="text-warning">{{ t('mail.pendingShort', { email: u.emailPending }) }}</div>
              <div v-if="!u.email && !u.emailPending" class="text-base-content/60">{{ t('admin.mail.noEmail') }}</div>
            </td>
            <td class="px-2 py-1" :data-testid="`groups-${u.username}`">
              <div class="flex max-w-80 flex-wrap items-center gap-1">
                <span v-for="g in groupsOf(u.groups)" :key="g.id" class="rounded-full bg-primary/15 px-2" :data-testid="`tag-${u.username}-${g.code}`">{{ groupName(g) }}</span>
                <button type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" :data-testid="`pick-${u.username}`" @click="picking = u.id">{{ t('admin.users.pickGroups') }}</button>
              </div>
              <div class="text-xs text-base-content/70" :data-testid="`perms-${u.username}`">
                {{ u.permissions.length ? t('admin.users.permissionsAre', { list: permList(u) }) : t('admin.users.noPermission') }}
              </div>
            </td>
            <td class="px-2 py-1">
              <span :class="u.status === 'active' ? '' : 'text-base-content/60'">{{ u.status === 'active' ? t('admin.users.active') : t('admin.users.disabled') }}</span>
              <span v-if="u.mustChangePassword" class="ms-1 text-xs text-warning">{{ t('admin.users.mustChangePassword') }}</span>
              <span v-if="isLocked(u)" class="ms-1 text-xs text-error">{{ t('admin.users.locked') }}</span>
            </td>
            <td class="px-2 py-1">{{ fmtTime(u.lastLoginAt) }}</td>
            <td class="px-2 py-1">{{ fmtTime(u.updatedAt) }}<span v-if="u.updatedBy" class="text-base-content/60">{{ t('common.sep') }}{{ u.updatedBy }}</span></td>
            <td class="px-2 py-1">
              <div class="flex flex-wrap gap-1">
                <button v-if="dirty(u)" type="button" class="btn-solid rounded px-2" :disabled="busy" :data-testid="`save-${u.username}`" @click="save(u)">{{ t('edit.save') }}</button>
                <template v-if="u.status === 'active'">
                  <button v-if="confirming?.id !== u.id || confirming.action !== 'disable'" type="button" class="rounded border border-base-content/30 px-2"
                          :disabled="busy || u.username === me" :title="u.username === me ? t('admin.users.youCannotDisableYourself') : ''" @click="confirming = { id: u.id, action: 'disable' }">{{ t('admin.users.disable') }}</button>
                  <button v-else type="button" class="rounded border border-error px-2 text-error" :disabled="busy" :data-testid="`disable-${u.username}`" @click="setStatus(u, 'disabled')">{{ t('admin.users.confirmDisableSignsThemOut') }}</button>
                </template>
                <button v-else type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" @click="setStatus(u, 'active')">{{ t('admin.users.enable') }}</button>
                <button v-if="confirming?.id !== u.id || confirming.action !== 'reset'" type="button" class="rounded border border-base-content/30 px-2"
                        :disabled="busy" @click="confirming = { id: u.id, action: 'reset' }">{{ t('admin.users.resetPassword') }}</button>
                <button v-else type="button" class="rounded border border-warning px-2" :disabled="busy" :data-testid="`reset-${u.username}`" @click="reset(u)">{{ t('admin.users.confirmResetSignsThemOut') }}</button>
                <button v-if="isLocked(u)" type="button" class="rounded border border-base-content/30 px-2" :disabled="busy" @click="unlock(u)">{{ t('admin.users.unlock') }}</button>
              </div>
            </td>
          </tr>
        </tbody>
      </table>
      <p v-if="loading" class="p-2 text-base-content/70">{{ t('common.loading') }}</p>
      <p v-else-if="!shownUsers.length" class="p-2 text-base-content/70">{{ t('admin.users.noAccountsInGroup') }}</p>
    </div>
    <GroupPickDialog v-if="picking !== null" :groups="groups" :busy="busy"
                     :selected="picking === 'new' ? form.groups : pickUser?.groups ?? []"
                     :title="picking === 'new' ? t('admin.users.groupsOfNew') : t('admin.users.groupsOf', { username: pickUser?.username ?? '' })"
                     :ok-label="picking === 'new' ? t('admin.users.useGroups') : t('edit.save')"
                     @ok="picked" @close="picking = null" />
    <p class="text-xs text-base-content/70">
      {{ t('admin.users.activeAdvancedAdmins', { activeAdmins }) }}
    </p>
  </section>
</template>
