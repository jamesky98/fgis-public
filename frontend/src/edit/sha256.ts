// SHA-256（檔案辨識：參考影像 3a、向量檔 3c1；決策紀錄第 35 條）：Web Worker 分塊算（sha256.worker.ts），
// 獨立一個小檔，讀入向量檔的對話窗用它時不會把讀影像的 geotiff 一起拉進來。
import { t } from '@/shared/i18n'
/** SHA-256（Web Worker 分塊算，回報進度 0～1） */
export function sha256(file: File, onProgress: (p: number) => void): Promise<string> {
  return new Promise((resolve, reject) => {
    const w = new Worker(new URL('./sha256.worker.ts', import.meta.url), { type: 'module' })
    w.onmessage = (e: MessageEvent<{ progress?: number; hash?: string; error?: string }>) => {
      if (e.data.progress !== undefined) onProgress(e.data.progress)
      if (e.data.hash) { w.terminate(); resolve(e.data.hash) }
      if (e.data.error) { w.terminate(); reject(new Error(e.data.error)) }
    }
    w.onerror = (e) => { w.terminate(); reject(new Error(e.message || t('edit.refImage.computingSha256Failed2'))) }
    w.postMessage({ file })
  })
}
