// 系統寄的信（0125；決策紀錄第 46 條）：純文字，繁體中文與英文兩份。
// 語言照收件人帳號的介面語言；還沒有帳號的（申請者、被邀請者）照當時操作者的介面語言（使用者決定第 8 點）。
// en 開頭的用英文，其他（含沒設定）用繁體中文：後台上傳的其他語言檔只給畫面用，信件沒有那些語言的樣板。
// 兩份的種類與參數要一樣（mail.test.ts 檢查）。

export type MailKind =
  | 'email_verify' | 'application_verify' | 'application_new' | 'application_approved'
  | 'application_rejected' | 'invite' | 'password_reset' | 'test'
  | 'review_submitted' | 'review_approved' | 'review_returned'
  | 'identity_linked' | 'identity_unlinked'

export type MailParams = {
  email_verify: { name: string; email: string; link: string }
  application_verify: { name: string; username: string; link: string }
  application_new: { name: string; username: string; displayName: string; note: string; link: string }
  application_approved: { name: string; username: string; link: string }
  application_rejected: { name: string; username: string }
  invite: { inviter: string; groups: string; until: string; link: string }
  password_reset: { name: string; username: string; link: string }
  test: { name: string; at: string }
  // 審查流程（0139；決策紀錄第 49 條第 8 節）：summary＝送審說明或匯入的說明（沒有時空字串）
  review_submitted: { name: string; editor: string; batch: number; summary: string; nOps: number; link: string }
  review_approved: { name: string; batch: number; reviewer: string; link: string }
  review_returned: { name: string; batch: number; reviewer: string; reason: string; link: string }
  // 外部登入的綁定與解除（0141；決策紀錄第 50 條）：provider＝Google
  identity_linked: { name: string; username: string; provider: string; at: string; link: string }
  identity_unlinked: { name: string; username: string; provider: string; at: string; link: string }
}

export type MailLang = 'zh-TW' | 'en'
export const mailLang = (locale: string | null | undefined): MailLang => (locale?.toLowerCase().startsWith('en') ? 'en' : 'zh-TW')

type Tpl<K extends MailKind> = (p: MailParams[K]) => { subject: string; text: string }
type Templates = { [K in MailKind]: Tpl<K> }

const SIGN_ZH = '\n\n——\n地標圖徵 Web 地圖（fGIS）系統自動寄出，請不要直接回覆這封信。'
const SIGN_EN = '\n\n--\nSent automatically by the fGIS landmark map. Please do not reply to this message.'

const ZH: Templates = {
  email_verify: (p) => ({
    subject: '[fGIS] 確認你的 email',
    text: `${p.name} 你好：\n\n你在 fGIS 填了這個 email（${p.email}）。請在 24 小時內點下面的連結確認：\n\n${p.link}\n\n`
      + '確認之後才會收到系統通知，也才能用這個 email 重設密碼。如果不是你填的，不用理會這封信。' + SIGN_ZH,
  }),
  application_verify: (p) => ({
    subject: '[fGIS] 確認你的帳號申請',
    text: `${p.name} 你好：\n\n你在 fGIS 申請了帳號「${p.username}」。請在 24 小時內點下面的連結確認 email，申請才會送給管理者：\n\n${p.link}\n\n`
      + '24 小時內沒有確認，申請會自動刪除。如果不是你申請的，不用理會這封信。' + SIGN_ZH,
  }),
  application_new: (p) => ({
    subject: `[fGIS] 新的帳號申請：${p.username}`,
    text: `${p.name} 你好：\n\n有一件新的帳號申請等待核准：\n\n帳號：${p.username}\n顯示名稱：${p.displayName}\n申請說明：${p.note}\n\n`
      + `到後台的帳號分頁核准或拒絕：\n${p.link}\n\n沒處理的申請 30 天後自動刪除。` + SIGN_ZH,
  }),
  application_approved: (p) => ({
    subject: '[fGIS] 你的帳號申請已核准',
    text: `${p.name} 你好：\n\n你申請的帳號「${p.username}」已經核准，現在可以用申請時設的密碼登入：\n\n${p.link}` + SIGN_ZH,
  }),
  application_rejected: (p) => ({
    subject: '[fGIS] 你的帳號申請沒有通過',
    text: `${p.name} 你好：\n\n你申請的帳號「${p.username}」沒有通過核准，申請的資料已經刪除。有疑問請聯絡系統管理者。` + SIGN_ZH,
  }),
  invite: (p) => ({
    subject: '[fGIS] 邀請你建立帳號',
    text: `你好：\n\n${p.inviter} 邀請你在 fGIS 建立帳號，建好就能使用（會加入：${p.groups}）。請點下面的連結，自己設帳號與密碼：\n\n${p.link}\n\n`
      + `連結在 ${p.until} 之前有效，只能用一次。如果你不認識邀請你的人，不用理會這封信。` + SIGN_ZH,
  }),
  password_reset: (p) => ({
    subject: '[fGIS] 重設密碼',
    text: `${p.name} 你好：\n\n有人要重設 fGIS 帳號「${p.username}」的密碼。如果是你，請在 1 小時內點下面的連結設定新密碼：\n\n${p.link}\n\n`
      + '連結只能用一次；設好新密碼後，所有裝置都要重新登入。如果不是你要求的，不用理會這封信，密碼不會改變。' + SIGN_ZH,
  }),
  test: (p) => ({
    subject: '[fGIS] 測試信',
    text: `${p.name} 你好：\n\n這是從 fGIS 後台寄出的測試信（${p.at}）。收到就表示系統寄信的設定沒有問題。` + SIGN_ZH,
  }),
  review_submitted: (p) => ({
    subject: `[fGIS] 待審：第 ${p.batch} 批（${p.editor}）`,
    text: `${p.name} 你好：\n\n${p.editor} 送審了第 ${p.batch} 批修改（${p.nOps} 次存檔）。`
      + (p.summary ? `\n說明：${p.summary}` : '') + `\n\n到編輯頁的「審查」頁籤看前後對照、核可或退回：\n${p.link}` + SIGN_ZH,
  }),
  review_approved: (p) => ({
    subject: `[fGIS] 第 ${p.batch} 批已核可`,
    text: `${p.name} 你好：\n\n你送審的第 ${p.batch} 批修改已由 ${p.reviewer} 核可，現在已經生效。\n\n${p.link}` + SIGN_ZH,
  }),
  review_returned: (p) => ({
    subject: `[fGIS] 第 ${p.batch} 批被退回`,
    text: `${p.name} 你好：\n\n你送審的第 ${p.batch} 批修改被 ${p.reviewer} 退回，原因：\n\n${p.reason}\n\n`
      + `到編輯頁的「審查」頁籤看原因，修改後再送審，或放棄這一批：\n${p.link}` + SIGN_ZH,
  }),
  identity_linked: (p) => ({
    subject: `[fGIS] 你的帳號綁定了 ${p.provider} 登入`,
    text: `${p.name} 你好：\n\n你的 fGIS 帳號「${p.username}」在 ${p.at} 綁定了一個 ${p.provider} 帳號，之後可以用它登入。\n\n`
      + `如果不是你做的，請馬上用登入畫面的「忘記密碼」重設密碼：重設後所有裝置都會登出，這個綁定也會解除。\n${p.link}` + SIGN_ZH,
  }),
  identity_unlinked: (p) => ({
    subject: `[fGIS] 你的帳號解除了 ${p.provider} 登入`,
    text: `${p.name} 你好：\n\n你的 fGIS 帳號「${p.username}」在 ${p.at} 解除了 ${p.provider} 登入，之後請用帳號密碼登入。\n\n`
      + `如果不是你做的，請馬上用登入畫面的「忘記密碼」重設密碼。\n${p.link}` + SIGN_ZH,
  }),
}

const EN: Templates = {
  email_verify: (p) => ({
    subject: '[fGIS] Confirm your email address',
    text: `Hello ${p.name},\n\nThis email address (${p.email}) was entered for your fGIS account. Please confirm it within 24 hours by opening this link:\n\n${p.link}\n\n`
      + 'You will receive system notices and can reset your password with this address only after confirming. If this was not you, you can ignore this message.' + SIGN_EN,
  }),
  application_verify: (p) => ({
    subject: '[fGIS] Confirm your account application',
    text: `Hello ${p.name},\n\nYou applied for the fGIS account "${p.username}". Please confirm your email address within 24 hours by opening this link; the application is sent to the administrators only after that:\n\n${p.link}\n\n`
      + 'Applications not confirmed within 24 hours are deleted automatically. If this was not you, you can ignore this message.' + SIGN_EN,
  }),
  application_new: (p) => ({
    subject: `[fGIS] New account application: ${p.username}`,
    text: `Hello ${p.name},\n\nA new account application is waiting for approval:\n\nUsername: ${p.username}\nDisplay name: ${p.displayName}\nReason: ${p.note}\n\n`
      + `Approve or reject it on the Accounts tab of the administration page:\n${p.link}\n\nUnhandled applications are deleted automatically after 30 days.` + SIGN_EN,
  }),
  application_approved: (p) => ({
    subject: '[fGIS] Your account application was approved',
    text: `Hello ${p.name},\n\nYour application for the account "${p.username}" was approved. You can now sign in with the password you set when applying:\n\n${p.link}` + SIGN_EN,
  }),
  application_rejected: (p) => ({
    subject: '[fGIS] Your account application was not approved',
    text: `Hello ${p.name},\n\nYour application for the account "${p.username}" was not approved, and the application data has been deleted. Please contact the system administrator if you have questions.` + SIGN_EN,
  }),
  invite: (p) => ({
    subject: '[fGIS] You are invited to create an account',
    text: `Hello,\n\n${p.inviter} invites you to create an fGIS account that you can use right away (it will join: ${p.groups}). Open this link and choose your own username and password:\n\n${p.link}\n\n`
      + `The link is valid until ${p.until} and can be used only once. If you do not know the person who invited you, you can ignore this message.` + SIGN_EN,
  }),
  password_reset: (p) => ({
    subject: '[fGIS] Reset your password',
    text: `Hello ${p.name},\n\nSomeone asked to reset the password of the fGIS account "${p.username}". If this was you, open this link within 1 hour to set a new password:\n\n${p.link}\n\n`
      + 'The link can be used only once; after setting the new password, every device has to sign in again. If this was not you, you can ignore this message and your password stays the same.' + SIGN_EN,
  }),
  test: (p) => ({
    subject: '[fGIS] Test message',
    text: `Hello ${p.name},\n\nThis is a test message sent from the fGIS administration page (${p.at}). Receiving it means the mail settings work.` + SIGN_EN,
  }),
  review_submitted: (p) => ({
    subject: `[fGIS] Waiting for review: batch ${p.batch} (${p.editor})`,
    text: `Hello ${p.name},\n\n${p.editor} submitted batch ${p.batch} for review (${p.nOps} saves).`
      + (p.summary ? `\nNote: ${p.summary}` : '') + `\n\nCompare the changes, then approve or return them on the Review tab of the editing page:\n${p.link}` + SIGN_EN,
  }),
  review_approved: (p) => ({
    subject: `[fGIS] Batch ${p.batch} was approved`,
    text: `Hello ${p.name},\n\nBatch ${p.batch} that you submitted was approved by ${p.reviewer} and is now in effect.\n\n${p.link}` + SIGN_EN,
  }),
  review_returned: (p) => ({
    subject: `[fGIS] Batch ${p.batch} was returned`,
    text: `Hello ${p.name},\n\nBatch ${p.batch} that you submitted was returned by ${p.reviewer}. Reason:\n\n${p.reason}\n\n`
      + `See the reason on the Review tab of the editing page, then change and submit it again, or discard the batch:\n${p.link}` + SIGN_EN,
  }),
  identity_linked: (p) => ({
    subject: `[fGIS] ${p.provider} sign-in was linked to your account`,
    text: `Hello ${p.name},\n\nA ${p.provider} account was linked to your fGIS account "${p.username}" at ${p.at}. You can now sign in with it.\n\n`
      + `If this was not you, reset your password right away with "Forgot password" in the sign-in window: this signs out every device and removes the link.\n${p.link}` + SIGN_EN,
  }),
  identity_unlinked: (p) => ({
    subject: `[fGIS] ${p.provider} sign-in was removed from your account`,
    text: `Hello ${p.name},\n\n${p.provider} sign-in was removed from your fGIS account "${p.username}" at ${p.at}. Please sign in with your username and password from now on.\n\n`
      + `If this was not you, reset your password right away with "Forgot password" in the sign-in window.\n${p.link}` + SIGN_EN,
  }),
}

export const TEMPLATES: Record<MailLang, Templates> = { 'zh-TW': ZH, en: EN }

export function renderMail<K extends MailKind>(kind: K, locale: string | null | undefined, params: MailParams[K]): { subject: string; text: string } {
  return (TEMPLATES[mailLang(locale)][kind] as Tpl<K>)(params)
}

/** 信裡顯示的時間（台灣時間；決策紀錄：「今天」一律指定時區） */
export function mailTime(d: Date, locale: string | null | undefined): string {
  return new Intl.DateTimeFormat(mailLang(locale) === 'en' ? 'en-GB' : 'zh-TW', {
    timeZone: 'Asia/Taipei', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hour12: false,
  }).format(d) + (mailLang(locale) === 'en' ? ' (Taiwan time)' : '（台灣時間）')
}
