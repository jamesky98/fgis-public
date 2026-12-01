# 安全性問題回報／Security policy

## 回報方式

發現安全性問題（例如繞過登入或權限、讀到不該讀的資料、注入、可以執行任意程式）時，**請不要開公開的 Issue**，
那樣在修好之前大家都看得到。請改用下面任一種方式私下告訴我：

1. 寄信到 jamesky98@gmail.com，主旨開頭寫「[fGIS 安全性]」。
2. 在 GitHub 這個 repo 的 Security 分頁用「Report a vulnerability」私下回報。

回報時請盡量附上：

1. 問題的說明，以及可能造成的影響。
2. 重現的步驟（用到的網址、請求內容、帳號的權限等級）。
3. 你測試的版本（commit 編號）與部署方式。

這是個人維護、以技術研究與交流為目的的專案，沒有固定的回覆時限，我會盡快處理。
修好之後會在 commit 說明裡註明；你同意的話，也會註明是你回報的。

## 範圍

- 適用：這個 repo 裡的程式（前端、後端、資料庫的 migration、部署腳本）。
- 只支援最新版：請先用 `main` 的最新版本確認問題還在。
- 請在自己部署的環境測試。不要對別人架設的網站（包括作者的示範或測試網站）做自動化掃描、大量請求、
  阻斷服務，或讀取、修改、刪除別人的資料。
- 使用的第三方軟體（PostgreSQL、PostGIS、GeoServer、Martin、nginx 等）本身的問題，請回報給各自的專案。

## Reporting a vulnerability

Please **do not open a public issue** for security problems. Report them privately instead:

1. Email jamesky98@gmail.com with a subject starting with "[fGIS security]", or
2. use "Report a vulnerability" on the Security tab of this repository.

Please include a description and impact, steps to reproduce, and the version (commit) and deployment you tested.
This is a personal project for technical research and exchange, so there is no guaranteed response time.
Only the latest `main` is supported. Test only on your own deployment: do not scan, flood or access data on
sites run by others, including the author's demo or test site. Report issues in third-party software
(PostgreSQL, PostGIS, GeoServer, Martin, nginx, …) to those projects.
