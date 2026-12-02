# NOTICE

fGIS（圖徵 Web GIS）
Copyright (C) 2026 許展祥

名稱說明：本專案與農業部林業及自然保育署的「FGIS」地理資訊系統、美國威斯康辛州自然資源廳（Wisconsin DNR）的「Forestry GIS（fGIS）」都無關，不是它們的延伸或官方版本；fGIS 的 f 是圖徵（Feature）。
This project is not affiliated with the "FGIS" geographic information system of the Forestry and Nature Conservation Agency (Ministry of Agriculture, Taiwan) or with "Forestry GIS (fGIS)" by the Wisconsin Department of Natural Resources, nor is it an extension or official version of either. The f in fGIS stands for Feature.

## 1. 授權

本程式以 GNU Affero General Public License 第 3 版授權（`AGPL-3.0-only`，不自動適用之後的新版），全文見 `LICENSE`。
This program is licensed under the GNU Affero General Public License version 3 only (`AGPL-3.0-only`); see `LICENSE`.

修改後的版本放在網路上給人使用時，必須把修改後的完整原始碼提供給所有使用者（AGPL-3.0 第 13 條）。
不想公開修改後原始碼的使用方式（例如封閉的商用服務），可以向著作權人取得商用授權。

## 2. 附加條件（AGPL-3.0 第 7 條）／Additional terms under section 7

> 這一節的附加條件是著作權人自己擬的，**尚未經過法律專業人士審閱，之後可能修訂**；`LICENSE` 的 AGPL-3.0 原文不受影響。
> The additional terms in this section were drafted by the copyright holder and **have not yet been reviewed by a legal
> professional; they may be revised later**. The AGPL-3.0 text in `LICENSE` is not affected.

1. 第 7 條第 (b) 款：畫面上的「fGIS」標示與原始碼連結（各頁標題前面的 fGIS 標誌、標題列右上角的「關於與原始碼」選單（圓圈問號按鈕，
   選單裡的「關於」與「公開原始碼」）、「關於」頁的程式授權一節）必須保留，修改後的版本也要在相同位置顯示，且原始碼連結要指向該修改版本的原始碼。
   Section 7(b): the "fGIS" mark and the source code link shown on screen (the fGIS logo before the page title, the "About and
   source code" menu at the upper right of the title bar (the circled question mark button with its "About" and "Public source code" items), and the software license section of the About page) must be preserved
   in modified versions, and the source code link must point to the source code of the modified version.
2. 第 7 條第 (c) 款：修改後的版本必須標示為修改版，並與原版區別；不得表示或暗示為本專案的官方版本，或由原著作權人背書。
   （著作權人不主張「fGIS」名稱的專用權：在本專案之前已有其他系統使用這個名稱，見本檔開頭的名稱說明。）
   Section 7(c): modified versions must be marked as modified and distinguished from the original. They may not state or imply
   that they are an official version of this project or are endorsed by the original copyright holder.
   (The copyright holder does not claim exclusive rights to the name "fGIS", which other systems used before this project;
   see the name note at the top of this file.)

## 3. 夾帶的第三方資料／Third-party data included in this repository

下列資料不是本程式的著作，依各自原本的授權：

| 位置 | 內容 | 來源與授權 |
|---|---|---|
| `db/migrations/0109_names_en.sql` | 鄉鎮市區、村里的英文名稱 | 內政部國土測繪中心（鄉鎮市區界線 TOWN_MOI_1120317、村里界圖 VILLAGE_NLSC_121_1150817），政府資料開放授權條款第 1 版 |
| `db/migrations/` 的分類樹（`core.feature_type`） | 參考內政部《地形資料分類架構》（103 年 11 月）的分類與代碼 | 內政部 103 年 6 月 20 日台內地字第 1030180493 號函訂頒的分類規則；政府頒訂的規則，原則上公開（著作權法第 9 條第 1 項）。只引用分類與代碼，不含原件 |
| `db/migrations/0006_seed_reference.sql` | OpenStreetMap 標籤（鍵＝值）對照 | OpenStreetMap Wiki「Map features」（2026-10-08 快照） |

政府資料開放授權條款的顯名聲明：

1. 內政部國土測繪中心 2023 鄉鎮市區界線(TWD97經緯度) TOWN_MOI_1120317；內政部國土測繪中心 2026 村里界圖TWD97(121分帶) VILLAGE_NLSC_121_1150817
2. 此開放資料依政府資料開放授權條款 (Open Government Data License) 進行公眾釋出，使用者於遵守本條款各項規定之前提下，得利用之。
3. 政府資料開放授權條款：https://data.gov.tw/license

地圖資料（建物、道路、水系、地標等）不包含在本程式內；營運網站時的資料來源與授權見網站的「關於」頁（`/about/#sources`）。

## 4. 第三方軟體／Third-party software

- 前端：建置時產生 `third-party-licenses.txt`（`frontend/build/thirdPartyLicenses.ts`），列出打進產物的套件與授權全文。
- 後端：相依套件與授權檔在 `backend/node_modules` 各套件目錄內。
- 服務（以官方映像獨立執行，未修改）：PostgreSQL（PostgreSQL License）、PostGIS（GPL-2.0）、GeoServer（GPL-2.0）、
  Martin（MIT／Apache-2.0）、nginx（BSD-2-Clause）、cloudflared（Apache-2.0）。散布整套映像時，GPL 元件的原始碼請指向各自的上游。

## 5. 貢獻

目前不接受外部的修改（pull request）。之後開放時會另外訂貢獻者協議（CLA）。
