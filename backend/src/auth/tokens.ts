// session 權杖：cookie 裡放隨機權杖，資料庫只存它的 SHA-256（資料庫外洩也拿不到可用的 cookie）。
import { createHash, randomBytes } from 'node:crypto'

export function newSessionToken(): string {
  return randomBytes(32).toString('base64url')
}

export function hashSessionToken(token: string): Buffer {
  return createHash('sha256').update(token, 'utf8').digest()
}
