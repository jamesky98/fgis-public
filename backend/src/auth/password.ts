// 密碼：argon2id 雜湊（PHC 字串，參數與鹽都在字串裡）。
import { hash, verify } from '@node-rs/argon2'

// argon2id（Algorithm.Argon2id = 2）；記憶體 19 MiB、2 輪是 OWASP 建議的下限
const OPTIONS = { algorithm: 2, memoryCost: 19456, timeCost: 2, parallelism: 1 } as const

export const MIN_PASSWORD_LENGTH = 10

export function hashPassword(password: string): Promise<string> {
  return hash(password, OPTIONS)
}

export async function verifyPassword(passwordHash: string, password: string): Promise<boolean> {
  try {
    return await verify(passwordHash, password)
  } catch {
    return false // 雜湊格式錯誤當成不符，不讓例外變成「登入成功」或 500
  }
}

/** 不存在的帳號也做一次雜湊比對，回應時間才不會洩漏「帳號存不存在」 */
let dummyHash: Promise<string> | undefined
export async function burnPasswordCheck(password: string): Promise<void> {
  dummyHash ??= hashPassword('fgis-dummy-password-for-timing')
  await verifyPassword(await dummyHash, password)
}

/** 密碼規則；回傳問題說明（給使用者看），沒問題回傳 null */
export function passwordProblem(password: string, username: string): string | null {
  if (password.length < MIN_PASSWORD_LENGTH) return `密碼至少 ${MIN_PASSWORD_LENGTH} 個字元`
  if (password.toLowerCase().includes(username.toLowerCase())) return '密碼不可包含帳號名稱'
  if (/^(.)\1+$/.test(password)) return '密碼不可是同一個字元重複'
  return null
}
