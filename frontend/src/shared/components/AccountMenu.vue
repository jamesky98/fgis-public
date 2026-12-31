<script setup lang="ts">
// 標題列的帳號選單（使用者 2026-11-24：手機上標題列太擠，「登入者、修改密碼、登入／登出」整合成一組功能選單）：
// 人像圖示按鈕，展開後列出登入者（顯示名稱與角色）、後台（管理者）、變更密碼、登出；訪客時是「訪客（只能瀏覽）」與登入。
// 清單用 Teleport 放到 body、fixed 定位在按鈕下方（同 LanguageMenu）：標題列的 overflow 裁不到。按 Esc、點外面就關。
// 編輯頁另外帶「我的定位檔」（georefFiles；使用者 2026-11-24 從圖層欄的功能按鈕搬來）。
import { nextTick, onBeforeUnmount, ref } from 'vue'
import { CircleUser, FileText, Fingerprint, KeyRound, LogIn, LogOut, Mail, Ruler, Settings } from '@lucide/vue'
import { t } from '@/shared/i18n'

const props = withDefaults(defineProps<{
  /** 登入者；null＝訪客。email、emailPending：確認過的、待確認的（0125） */
  user: { displayName: string; roleName: string; isAdmin: boolean; email?: string | null; emailPending?: string | null } | null
  /** 選單裡列「我的定位檔」（編輯頁） */
  georefFiles?: boolean
  /** 選單裡列「email」（0125；頁面要接 email 事件） */
  canEmail?: boolean
  /** 選單裡列「當地坐標系統」（有地圖的頁面；要接 local-crs 事件） */
  canLocalCrs?: boolean
  /** 選單裡列「登入方式」（綁定 Google，0141；頁面要接 identity 事件） */
  canIdentity?: boolean
}>(), { georefFiles: false, canEmail: false, canLocalCrs: false, canIdentity: false })
const emit = defineEmits<{ login: []; change: []; logout: []; 'georef-files': []; email: []; 'local-crs': []; identity: [] }>()

const open = ref(false)
const btn = ref<HTMLButtonElement | null>(null)
const menu = ref<HTMLDivElement | null>(null)
const pos = ref({ top: 0, right: 0 })

function place() {
  const r = btn.value?.getBoundingClientRect()
  if (r) pos.value = { top: r.bottom + 4, right: Math.max(4, window.innerWidth - r.right) }
}
function onPointerDown(e: PointerEvent) {
  const el = e.target as Node
  if (!menu.value?.contains(el) && !btn.value?.contains(el)) close()
}
function onKey(e: KeyboardEvent) {
  if (e.key === 'Escape') {
    close()
    btn.value?.focus()
  }
}
function close() {
  open.value = false
  document.removeEventListener('pointerdown', onPointerDown, true)
  document.removeEventListener('keydown', onKey)
  window.removeEventListener('resize', place)
}
async function toggle() {
  if (open.value) return close()
  place()
  open.value = true
  document.addEventListener('pointerdown', onPointerDown, true)
  document.addEventListener('keydown', onKey)
  window.addEventListener('resize', place)
  await nextTick()
  menu.value?.querySelector<HTMLElement>('[role="menuitem"]')?.focus()
}
onBeforeUnmount(close)

function pick(what: 'login' | 'change' | 'logout' | 'georef-files' | 'email' | 'local-crs' | 'identity') {
  close()
  if (what === 'login') emit('login')
  else if (what === 'change') emit('change')
  else if (what === 'email') emit('email')
  else if (what === 'local-crs') emit('local-crs')
  else if (what === 'identity') emit('identity')
  else if (what === 'georef-files') emit('georef-files')
  else emit('logout')
}

const label = () => (props.user ? t('common.labeled', { label: t('browse.account'), text: props.user.displayName }) : t('browse.guest'))
</script>

<template>
  <span class="inline-flex">
    <button ref="btn" type="button" aria-haspopup="menu" :aria-expanded="open" :aria-label="label()" :title="label()"
            class="inline-flex h-8 items-center gap-1 rounded border border-base-content/30 bg-base-100 px-1.5 text-base-content hover:bg-base-content/10"
            data-testid="account-menu" @click="toggle">
      <CircleUser :size="18" aria-hidden="true" />
      <!-- 寬螢幕帶名稱；手機只有圖示（選單裡有名稱） -->
      <span v-if="user" class="hidden max-w-32 truncate text-sm sm:inline" data-testid="account-name">{{ user.displayName }}</span>
    </button>
    <Teleport to="body">
      <div v-if="open" ref="menu" role="menu" :aria-label="t('browse.account')" data-testid="account-list"
           class="fixed z-[2000] min-w-52 rounded border border-base-content/20 bg-base-100 py-1 text-sm text-base-content shadow-lg"
           :style="{ top: `${pos.top}px`, right: `${pos.right}px` }">
        <div class="border-b border-base-content/15 px-3 pt-1 pb-2" data-testid="account-who">
          <template v-if="user">
            <div class="font-semibold">{{ user.displayName }}</div>
            <div class="text-xs text-base-content/70">{{ user.roleName }}</div>
            <div v-if="user.email" class="text-xs text-base-content/70" data-testid="account-email">{{ user.email }}</div>
            <div v-if="user.emailPending" class="text-xs text-warning" data-testid="account-email-pending">{{ t('mail.pendingShort', { email: user.emailPending }) }}</div>
          </template>
          <div v-else class="text-base-content/70">{{ t('browse.guest') }}</div>
        </div>
        <template v-if="user">
          <a v-if="user.isAdmin" href="/admin/" role="menuitem" class="acc-item" data-testid="account-admin">
            <Settings :size="15" aria-hidden="true" />{{ t('browse.toAdmin') }}
          </a>
          <button v-if="georefFiles" type="button" role="menuitem" class="acc-item" :title="t('edit.layers.myGeoreferenceFilesListDelete')" data-testid="account-georef-files" @click="pick('georef-files')">
            <FileText :size="15" aria-hidden="true" />{{ t('edit.georefFiles.myGeoreferenceFiles') }}
          </button>
          <button v-if="canLocalCrs" type="button" role="menuitem" class="acc-item" data-testid="account-local-crs" @click="pick('local-crs')">
            <Ruler :size="15" aria-hidden="true" />{{ t('localCrs.title') }}
          </button>
          <button v-if="canEmail" type="button" role="menuitem" class="acc-item" data-testid="account-email-item" @click="pick('email')">
            <Mail :size="15" aria-hidden="true" />{{ t('mail.emailTitle') }}
          </button>
          <button v-if="canIdentity" type="button" role="menuitem" class="acc-item" data-testid="account-identity" @click="pick('identity')">
            <Fingerprint :size="15" aria-hidden="true" />{{ t('google.title') }}
          </button>
          <button type="button" role="menuitem" class="acc-item" data-testid="account-change" @click="pick('change')">
            <KeyRound :size="15" aria-hidden="true" />{{ t('login.changeTitle') }}
          </button>
          <button type="button" role="menuitem" class="acc-item" data-testid="account-logout" @click="pick('logout')">
            <LogOut :size="15" aria-hidden="true" />{{ t('browse.logout') }}
          </button>
        </template>
        <button v-else type="button" role="menuitem" class="acc-item" data-testid="account-login" @click="pick('login')">
          <LogIn :size="15" aria-hidden="true" />{{ t('login.title') }}
        </button>
      </div>
    </Teleport>
  </span>
</template>

<style scoped>
.acc-item {
  display: flex;
  width: 100%;
  align-items: center;
  gap: 0.5rem;
  padding: 0.35rem 0.75rem;
  text-align: left;
}
.acc-item:hover,
.acc-item:focus {
  outline: none;
  background: color-mix(in oklab, var(--color-base-content) 10%, transparent);
}
</style>
