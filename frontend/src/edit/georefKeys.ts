// 對位模式按住空白鍵比對預覽（使用者 2026-11-22 選方案 B＋D）的按鍵規則。獨立一個小檔：編輯頁一開始就要掛鍵盤事件，
// 不能為了它把延後載入的 georefSession.ts 整包拉進主程式。

/**
 * 按住空白鍵比對時，焦點在哪裡要讓空白鍵照常（2026-11-22 使用者回報：動過「預覽」勾選框或透明度拉桿之後，空白鍵就沒反應）。
 * 只有真的要打字的地方（文字、數字等輸入框、多行文字、可編輯的區塊）才讓空白照常；勾選框、拉桿、下拉選單、按鈕都一樣拿來比對
 * （原本把所有 <input>、<select> 都當成輸入框，點過勾選框、拉桿後焦點留在上面，空白鍵就被略過）
 */
const NOT_TEXT = new Set(['checkbox', 'radio', 'range', 'button', 'submit', 'reset', 'color', 'file', 'image'])
export function spaceIsTyping(t: { tagName?: string; type?: string; isContentEditable?: boolean } | null): boolean {
  if (!t) return false
  if (t.isContentEditable || t.tagName === 'TEXTAREA') return true
  return t.tagName === 'INPUT' && !NOT_TEXT.has((t.type ?? 'text').toLowerCase())
}
