// 政府資料開放授權條款第 1 版的顯名聲明（第 3 條第 (二) 項、附件；0128，決策紀錄第 47 條）。
// 三項依附件的範本：1. 提供機關、年份、資料名稱與版本；2. 依本條款釋出的說明；3. 條款網址。沒標示視為自始未取得授權，
// 所以文字照範本寫死，不放語言檔（譯者改了就不是範本）。中文介面用中文範本，其他介面用英文範本（附件本來就有兩種）。
import type { AttributionSource } from '@/shared/map/attribution'

export const OGDL_URL = 'https://data.gov.tw/license'

// i18n-ok: 授權條款附件的範本原文，不翻譯
const ZH = '此開放資料依政府資料開放授權條款 (Open Government Data License) 進行公眾釋出，使用者於遵守本條款各項規定之前提下，得利用之。'
const EN = 'The Open Data is made available to the public under the Open Government Data License, User can make use of it when complying to the condition and obligation of its terms.'

/** 顯名聲明的三行 */
export function ogdlNotice(s: AttributionSource, english: boolean): [string, string, string] {
  const name = [english ? s.titleEn ?? s.title : s.title, s.version].filter(Boolean).join(' ')
  const head = [english ? s.providerEn : s.provider, s.year == null ? null : String(s.year), name].filter(Boolean).join(' ')
  // i18n-ok: 範本第 3 項的固定文字
  return english ? [head, EN, `Open Government Data License: ${OGDL_URL}`] : [head, ZH, `政府資料開放授權條款：${OGDL_URL}`]
}
