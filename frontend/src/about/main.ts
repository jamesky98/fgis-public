import { createApp } from 'vue'
import '@/styles/main.css'
import { initI18n, t } from '@/shared/i18n'

// 「關於」頁（0128；決策紀錄第 47 條）：資料來源的顯名聲明、程式授權、隱私權政策、服務條款。訪客可看，不用登入
document.documentElement.dataset.rev = __FGIS_REV__
await initI18n()
document.title = t('common.pageTitle', { site: t('about.siteName'), page: t('about.pageName') })
const { default: App } = await import('./App.vue')
createApp(App).mount('#app')
