/// <reference types="vite/client" />

/** 建置的版本（vite.config.ts 的 define；publish.ps1 設成 commit 的短雜湊，本機是 dev） */
declare const __FGIS_REV__: string

/** 語言檔（vite.config.ts 的 fgis-locale-yaml）：只留譯文 {索引: 譯文} */
declare module '*.yaml' {
  const messages: Record<string, string>
  export default messages
}
