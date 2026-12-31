// 帳號的「操作用當地坐標系統」（auth.app_user.local_srid，0130；null＝自動，沒登入也是自動）。
// 獨立一個檔：登入狀態（auth.ts）寫、地圖的換算（map/localCoord.ts）讀；後台也會載入 auth.ts，不要因此帶進 proj4 與 OpenLayers。
import { ref } from 'vue'

export const localPref = ref<number | null>(null)
