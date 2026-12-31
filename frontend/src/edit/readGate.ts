// 編輯頁讀圖層的關卡（決策紀錄第 49 條第 15 點「十」）：進頁面時地圖掛好讀一次，地圖第一次停下（moveend）又讀一次，範圍完全相同。
// 自動觸發的（地圖停下、圖層清單讀到）和正在讀或剛讀完的那一次一樣就不送；存檔、按鈕等主動要求的一律照送（資料可能已經變了）。

/** 這次要讀什麼：圖層、範圍、含不含歇業，任一不同就是不同的一次 */
export function readKey(layers: string[], bbox: number[], inactive: boolean): string {
  return JSON.stringify([layers, bbox.map((v) => v.toFixed(6)), inactive])
}

export function createReadGate() {
  let last: string | null = null
  return {
    /** 要送出就回 true，並記住這一次；auto＝自動觸發的 */
    begin(key: string, auto: boolean): boolean {
      if (auto && key === last) return false
      last = key
      return true
    },
    /** 讀失敗、或地圖上的資料被清掉（縮得太小）：下一次一定要讀 */
    reset() {
      last = null
    },
  }
}
