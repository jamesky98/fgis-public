// 會改變狀態的請求的來源檢查（CSRF 第二道；第一道是 cookie 的 SameSite=Lax）。
// 放行：與請求的 Host 同一個主機與埠（同源），或在允許清單（PUBLIC_ORIGIN、EXTRA_ALLOWED_ORIGINS）裡。
// 同源以 Host 判斷：nginx 以 $http_host 原樣轉送，Cloudflare Tunnel 也保留使用者連的網域，
// 所以區網 IP、對外 IP（會變）、No-IP、Cloudflare 的網域都不必逐一登記。
// 別的網站送出的 Origin 是它自己的網址，與 Host 對不上；只有非瀏覽器的程式能偽造 Host，而它們本來就不受 CSRF 影響。

/** Host 標頭去掉協定的預設埠（URL 的 host 本來就不含預設埠）：https://a.com 與 Host「a.com:443」是同一個 */
function normalizeHost(host: string, protocol: string): string {
  const h = host.trim().toLowerCase()
  const dflt = protocol === 'https:' ? ':443' : protocol === 'http:' ? ':80' : null
  return dflt && h.endsWith(dflt) ? h.slice(0, -dflt.length) : h
}

/** 允許清單的寫法：去掉結尾斜線、空白，空字串不算 */
export function parseOriginList(raw: string | undefined): string[] {
  return (raw ?? '').split(',').map((s) => s.trim().replace(/\/+$/, '')).filter(Boolean)
}

export function originAllowed(origin: string, host: string | undefined, allowed: readonly string[]): boolean {
  if (allowed.includes(origin)) return true
  let url: URL
  try {
    url = new URL(origin)
  } catch {
    return false // 包含 "null"（沙箱 iframe、file://）
  }
  if (url.protocol !== 'http:' && url.protocol !== 'https:') return false
  if (!host) return false
  return url.host.toLowerCase() === normalizeHost(host, url.protocol)
}
