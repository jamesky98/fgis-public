// SHA-256（參考影像的檔案辨識，決策紀錄第 35 條）：瀏覽器內建的 crypto.subtle 要整檔載入記憶體，500 MB 的影像會撐爆；
// 這裡在 Web Worker 用 hash-wasm 分塊算，每塊回報進度。
import { createSHA256 } from 'hash-wasm'

const CHUNK = 8 * 1024 * 1024

self.onmessage = async (e: MessageEvent<{ file: File }>) => {
  const file = e.data.file
  try {
    const h = await createSHA256()
    h.init()
    for (let off = 0; off < file.size; off += CHUNK) {
      h.update(new Uint8Array(await file.slice(off, off + CHUNK).arrayBuffer()))
      self.postMessage({ progress: Math.min(1, (off + CHUNK) / file.size) })
    }
    self.postMessage({ hash: h.digest('hex') })
  } catch (err) {
    self.postMessage({ error: (err as Error).message })
  }
}
