<script setup lang="ts">
// 後台設定與管理（決策紀錄第 19 條）：有管理權限的帳號使用。進這一頁由 nginx 擋（沒有 admin 權限導回首頁），
// 後台 API 由後端再擋一次。帳號、群組與機敏資料只有進階管理者（admin_r）能管（0115、0117；決策紀錄第 44 條），沒有的不顯示那三個分頁。
// 分頁記在網址的 #（重新整理後停在同一頁）。
import { t } from '@/shared/i18n'
import LanguageMenu from '@/shared/components/LanguageMenu.vue'
import AppLogo from '@/shared/components/AppLogo.vue'
import SiteLinks from '@/shared/components/SiteLinks.vue'
import AccountMenu from '@/shared/components/AccountMenu.vue'
import LoginDialog from '@/shared/components/LoginDialog.vue'
import AccountMailDialog from '@/shared/components/AccountMailDialog.vue'
import IdentityDialog from '@/shared/components/IdentityDialog.vue'
import { Map as MapIcon, SquarePen } from '@lucide/vue'
import { computed, onMounted, ref } from 'vue'
import { accountLabel, can, useAuth } from '@/shared/auth'
import { createAdminApi } from './api'
import UsersPanel from './UsersPanel.vue'
import GroupsPanel from './GroupsPanel.vue'
import SettingsPanel from './SettingsPanel.vue'
import FeaturedPanel from './FeaturedPanel.vue'
import TypesPanel from './TypesPanel.vue'
import StylesPanel from './StylesPanel.vue'
import CodeListsPanel from './CodeListsPanel.vue'
import MapLayersPanel from './MapLayersPanel.vue'
import DensityPanel from './DensityPanel.vue'
import LanguagesPanel from './LanguagesPanel.vue'
import SensitivePanel from './SensitivePanel.vue'

const ALL_TABS = [
  { key: 'users', label: t('admin.accounts') },
  { key: 'groups', label: t('admin.groups.tab') },   // 0115：決策紀錄第 44 條
  { key: 'sensitive', label: t('admin.sens.tab') },   // 0117：決策紀錄第 44 條 P2
  { key: 'settings', label: t('admin.systemSettings') },
  { key: 'featured', label: t('admin.importantLandmarks') },
  { key: 'density', label: t('admin.appearanceLevels') },   // 0095：決策紀錄第 38 條 D2
  { key: 'types', label: t('admin.categories') },
  { key: 'codes', label: t('admin.codeLists') },
  { key: 'styles', label: t('admin.styles') },
  { key: 'layers', label: t('browse.layers') },   // 0072：決策紀錄第 33 條
  { key: 'languages', label: t('admin.languages') },   // 0108：決策紀錄第 40 條「修改」
] as const
type TabKey = (typeof ALL_TABS)[number]['key']
/** 帳號、群組與機敏資料的分頁：只有進階管理者 */
const ACCOUNT_TABS: readonly TabKey[] = ['users', 'groups', 'sensitive']

const api = createAdminApi()
const auth = useAuth()
const user = auth.user
const tab = ref<TabKey>('users')

const accountAdmin = computed(() => can(user.value, 'admin_r'))
const TABS = computed(() => ALL_TABS.filter((tb) => accountAdmin.value || !ACCOUNT_TABS.includes(tb.key)))

function fromHash(): TabKey {
  const h = location.hash.replace(/^#/, '')
  return (TABS.value.find((t) => t.key === h)?.key ?? TABS.value[0].key) as TabKey
}
function go(k: TabKey) {
  tab.value = k
  history.replaceState(null, '', `#${k}`)
}

const isAdmin = computed(() => can(user.value, 'admin') && !user.value!.mustChangePassword)

// 帳號選單（同瀏覽頁、編輯頁）：變更密碼、email、登出
const pwDialog = ref(false)
const mailOpen = ref(false)
const identityOpen = ref(false)
async function logout() {
  await auth.logout()
  window.location.assign('/')
}

onMounted(async () => {
  window.addEventListener('hashchange', () => (tab.value = fromHash()))
  await auth.refresh()
  // 登入狀態確定之後才知道有沒有帳號與群組的分頁
  tab.value = fromHash()
})
</script>

<template>
  <!-- 外框固定為視窗高度、只有內容區（main）捲動：頁籤列不會被捲走（使用者 2026-11-18）。
       分頁要占滿內容區時（重要地標的地圖）用 h-full -->
  <div class="flex h-dvh flex-col bg-base-100 text-base-content">
    <header class="flex flex-wrap items-center gap-x-3 gap-y-2 border-b border-base-content/15 px-4 py-2">
      <h1 class="flex items-center gap-2 text-lg font-semibold"><AppLogo />{{ t('admin.administration') }}</h1>
      <!-- 圖示按鈕，順序同瀏覽頁、編輯頁：語言 → 換頁 → 帳號選單（使用者 2026-11-30） -->
      <div class="ms-auto flex items-center gap-2 text-sm" data-testid="account">
        <LanguageMenu :logged-in="!!user" />
        <a v-if="can(user, 'edit')" href="/edit/" class="inline-flex size-8 items-center justify-center rounded border border-base-content/30 bg-base-100 text-base-content hover:bg-base-content/10"
           :title="t('browse.toEdit')" :aria-label="t('browse.toEdit')" data-testid="to-edit"><SquarePen :size="17" aria-hidden="true" /></a>
        <a href="/" class="inline-flex size-8 items-center justify-center rounded border border-base-content/30 bg-base-100 text-base-content hover:bg-base-content/10"
           :title="t('edit.backMap')" :aria-label="t('edit.backMap')" data-testid="to-browse"><MapIcon :size="17" aria-hidden="true" /></a>
        <AccountMenu v-if="user" :user="{ displayName: user.displayName, roleName: accountLabel(user), isAdmin: can(user, 'admin'), email: user.email, emailPending: user.emailPending }"
                     can-email can-identity @identity="identityOpen = true" @email="mailOpen = true" @change="pwDialog = true" @logout="logout" />
        <SiteLinks />
      </div>
    </header>

    <LoginDialog v-if="pwDialog" mode="change" @close="pwDialog = false" @done="pwDialog = false" />
    <IdentityDialog v-if="identityOpen" @close="identityOpen = false" />
    <AccountMailDialog v-if="mailOpen" mode="email" @close="mailOpen = false" @done="mailOpen = false" @login="mailOpen = false" />

    <nav class="flex flex-wrap gap-1 border-b border-base-content/15 px-4 pt-2" role="tablist">
      <button v-for="tb in TABS" :key="tb.key" type="button" role="tab" :aria-selected="tab === tb.key"
              class="rounded-t border border-b-0 px-3 py-1 text-sm"
              :class="tab === tb.key ? 'border-base-content/30 bg-base-100 font-semibold' : 'border-transparent text-base-content/70 hover:text-base-content'"
              :data-testid="`tab-${tb.key}`" @click="go(tb.key)">{{ tb.label }}</button>
    </nav>

    <main class="min-h-0 flex-1 overflow-auto p-4">
      <p v-if="!auth.ready.value" class="text-base-content/70">{{ t('common.loading') }}</p>
      <p v-else-if="!isAdmin" class="text-error" role="alert">
        {{ t('admin.onlyAdministratorsCanUseAdministration', { mustChangePassword: user?.mustChangePassword ? t('admin.pleaseChangeYourPasswordFirst') : '' }) }}<a href="/" class="underline">{{ t('edit.backMap') }}</a>
      </p>
      <template v-else>
        <UsersPanel v-if="tab === 'users'" :api="api" :me="user!.username" />
        <GroupsPanel v-else-if="tab === 'groups'" :api="api" :mine="user!.permissions" />
        <SensitivePanel v-else-if="tab === 'sensitive'" :api="api" />
        <SettingsPanel v-else-if="tab === 'settings'" :api="api" />
        <FeaturedPanel v-else-if="tab === 'featured'" :api="api" />
        <DensityPanel v-else-if="tab === 'density'" :api="api" />
        <TypesPanel v-else-if="tab === 'types'" :api="api" />
        <StylesPanel v-else-if="tab === 'styles'" :api="api" />
        <CodeListsPanel v-else-if="tab === 'codes'" :api="api" />
        <MapLayersPanel v-else-if="tab === 'layers'" :api="api" />
        <LanguagesPanel v-else-if="tab === 'languages'" :api="api" />
      </template>
    </main>
  </div>
</template>
