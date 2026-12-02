// 關於頁的切換列與網址（開發期程第 21 項；使用者 2026-12-02 在白板定案的布局）：
// 沒有錨點＝首頁（主視覺放大）；有錨點就切到那一項、主視覺縮成橫條。
// 既有的連結（地圖右下角 #sources、申請表單 #privacy、#terms）照舊有效：落在所屬的項目再捲到該節

export const TABS = ['intro', 'help', 'sources', 'license', 'legal'] as const
export type Tab = (typeof TABS)[number]

export const HELP_CHAPTERS = ['start', 'browse', 'edit', 'admin', 'faq'] as const
export type HelpChapter = (typeof HELP_CHAPTERS)[number]

/** 錨點不是項目本身、而是項目裡的一節時，屬於哪一項 */
const SECTION_TAB: Record<string, Tab> = {
  privacy: 'legal',
  terms: 'legal',
  ...Object.fromEntries(HELP_CHAPTERS.map((c) => [`help-${c}`, 'help' as Tab])),
}

export interface Route {
  /** null＝首頁 */
  tab: Tab | null
  /** 切過去之後要捲到的元素 id；null＝捲到最上面 */
  anchor: string | null
}

export function parseHash(hash: string): Route {
  let id = hash.startsWith('#') ? hash.slice(1) : hash
  try { id = decodeURIComponent(id) } catch { /* 留原樣 */ }
  if (!id) return { tab: null, anchor: null }
  if ((TABS as readonly string[]).includes(id)) return { tab: id as Tab, anchor: null }
  const tab = SECTION_TAB[id]
  if (tab) return { tab, anchor: id }
  return { tab: null, anchor: null }
}

/** 「回到地圖」：從同網站的編輯頁或後台點過來就回那一頁，其他一律回瀏覽頁 */
export function backHref(referrer: string, origin: string): string {
  if (!referrer) return '/'
  let u: URL
  try { u = new URL(referrer) } catch { return '/' }
  if (u.origin !== origin) return '/'
  if (u.pathname.startsWith('/edit/') || u.pathname.startsWith('/admin/')) return u.pathname
  return '/'
}
