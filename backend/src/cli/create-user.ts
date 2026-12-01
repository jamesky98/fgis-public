// 建立帳號（第一個管理者用這支；之後可在後台建立）。由使用者在部署主機上執行：
//   docker compose ... exec backend node dist/cli/create-user.js --username admin --name 系統管理者 --group sysadmin
// 群組（0115）：viewer（檢視者）、editor（編輯者）、admin（管理者）、sysadmin（系統管理者，能管帳號與群組）或後台建的群組代碼。
// 舊的 --role viewer|editor|admin 照舊接受：admin 換成 sysadmin（0115 以前的管理者能管帳號，搬移時也是放進系統管理者）。
// 只能替剛建好、還沒有群組的帳號指定（auth.cli_set_group）；之後在後台改。
// 產生一組隨機的臨時密碼並印出「一次」；帳號設為須改密碼，第一次登入後一定要改（auth.app_user.must_change_password）。
// 帳號已存在就中止，不覆寫（重設密碼另外做）。
import { randomBytes } from 'node:crypto'
import pg from 'pg'
import { hashPassword } from '../auth/password.js'

function arg(name: string): string | undefined {
  const i = process.argv.indexOf(`--${name}`)
  return i >= 0 ? process.argv[i + 1] : undefined
}

const username = arg('username')?.trim().toLowerCase()
const displayName = arg('name')?.trim()
const LEGACY: Record<string, string> = { viewer: 'viewer', editor: 'editor', admin: 'sysadmin' }
const roleArg = arg('role')
const group = arg('group')?.trim() ?? (roleArg ? LEGACY[roleArg] : undefined)
if (!username || !displayName || !group || !/^[a-z][a-z0-9_]{1,29}$/.test(group)) {
  console.error('用法：create-user --username <帳號> --name <顯示名稱> --group viewer|editor|admin|sysadmin|<群組代碼>')
  process.exit(2)
}
// 只為了給清楚的提示；規則的唯一真相是資料庫的 CHECK（migration 0015）
if (!/^[a-z0-9][a-z0-9._-]{2,31}$/.test(username)) {
  console.error('帳號格式：3～32 個字元，小寫英數字與 . _ -，以英數字開頭')
  process.exit(2)
}

const tempPassword = randomBytes(12).toString('base64url') // 16 個字元
const pool = new pg.Pool({ max: 1, application_name: 'fgis-create-user' })
const client = await pool.connect()
try {
  await client.query('BEGIN')
  await client.query(`SELECT set_config('fgis.user', 'cli:create-user', true), set_config('fgis.reason', '建立帳號', true)`)
  const exists = await client.query(`SELECT 1 FROM auth.app_user WHERE username = $1`, [username])
  if (exists.rowCount) {
    console.error(`帳號 ${username} 已存在，未變更`)
    await client.query('ROLLBACK')
    process.exitCode = 1
  } else {
    const { rows } = await client.query<{ id: string }>(
      `INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ($1, $2, true) RETURNING id`,
      [username, displayName],
    )
    await client.query(`INSERT INTO auth.password_credential (user_id, password_hash) VALUES ($1, $2)`, [
      rows[0].id,
      await hashPassword(tempPassword),
    ])
    // 群組不存在時資料庫丟「找不到帳號或群組」，整個交易回滾（不會留下沒有群組的帳號）
    await client.query(`SELECT auth.cli_set_group($1, $2)`, [username, group])
    await client.query('COMMIT')
    console.log(`已建立帳號 ${username}（群組 ${group}）。臨時密碼只顯示這一次：`)
    console.log(tempPassword)
    console.log('第一次登入後必須改密碼。')
  }
} catch (e) {
  await client.query('ROLLBACK')
  throw e
} finally {
  client.release()
  await pool.end()
}
