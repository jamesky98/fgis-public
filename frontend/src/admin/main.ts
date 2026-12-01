import { createApp } from 'vue'
import '@/styles/main.css'
import { initI18n, t } from '@/shared/i18n'

// 建置的版本（vite.config.ts），對外網址看得出跑的是哪一版
document.documentElement.dataset.rev = __FGIS_REV__
// 先決定介面語言、讀譯文，再載入畫面（模組裡的文字常數在載入時就翻好；決策紀錄第 40 條，L3）
await initI18n()
// 分頁標題跟著語言（index.html 裡的是讀到譯文之前的預設）
document.title = t('common.pageTitle', { site: t('browse.title'), page: t('admin.administration') })
const { default: App } = await import('./App.vue')
createApp(App).mount('#app')
