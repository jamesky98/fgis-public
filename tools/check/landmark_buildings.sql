-- 既有「地標性建物」逐棟檢視（唯讀；決策紀錄第 20 條補充：地標性建物改成退路、古蹟建物改用次要分類「古蹟」、
-- 2026-10-27 起不適用：0054 取消「地標性建物」（決策紀錄第 22 條補充），也拿掉了本檔用到的 core.v_cross_secondary；只在 0054 之前的資料庫能跑。
-- 車站站體視是否已有車站地標而定）。試作時以 OSM 標籤自動給了 49 棟（決策第 10 條：車站站體約 20、historic=building 約 29）。
--
-- 每一棟列出：名稱、外部識別碼（OSM）、是否已有地標以它的建物面為範圍（例如車站共用站體）、
-- 50 公尺內最近的車站地標、50 公尺內最近的古蹟地標，以及建議的處理：
--   - 已有地標以它為範圍：拿掉「地標性建物」（那個地標已經畫點，留著會在地圖上出現兩個點）
--   - 50 公尺內有車站地標：同上，並考慮讓車站地標以這棟為範圍
--   - 名稱像古蹟、或 50 公尺內有古蹟地標：次要分類改為「古蹟及紀念性場所」
--   - 其他：維持「地標性建物」（退路）
-- 建議只是依規則猜的，由使用者逐棟確認後，再寫成 db/seed 套用（圖徵 id 是資料庫專屬的，不放 migration）。
-- 不改任何資料。
--
-- 執行（NAS，部署目錄的 deploy/ 下）：
--   sudo /usr/local/bin/docker compose -f compose.yaml -f compose.dev.yaml exec -T postgis \
--     sh -c 'psql -X -q -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < ../tools/check/landmark_buildings.sql
\pset footer off
WITH b AS (
  SELECT f.id, f.name, f.status, fg.geom_id, g.geom,
         (SELECT string_agg(e.scheme || ':' || e.external_id, '、' ORDER BY e.scheme) FROM core.external_id e WHERE e.feature_id = f.id) AS ext
  FROM core.feature f
  JOIN core.feature_class s ON s.feature_id = f.id AND s.type_code = 'LMK.BLDG' AND NOT s.is_primary
  JOIN core.feature_geom fg ON fg.feature_id = f.id AND fg.role = 'footprint'
  JOIN core.geom g ON g.id = fg.geom_id
), x AS (
  SELECT b.*,
    (SELECT string_agg(COALESCE(l.name, '#' || l.id), '、') FROM core.feature_geom o JOIN core.feature l ON l.id = o.feature_id
     WHERE o.geom_id = b.geom_id AND o.feature_id <> b.id AND o.role = 'footprint') AS footprint_of,
    (SELECT format('%s（%s m）', l.name, round(core.dist_m(l.rep_point, b.geom)::numeric, 1))
     FROM core.feature l JOIN core.feature_class c ON c.feature_id = l.id AND c.is_primary
     JOIN core.type_ancestor a ON a.type_code = c.type_code AND a.ancestor = 'LMK.9960100'
     WHERE l.status = 'active' AND l.rep_point && core.expand_m(b.geom, 50) AND core.dwithin_m(l.rep_point, b.geom, 50) ORDER BY core.dist_m(l.rep_point, b.geom) LIMIT 1) AS near_station,
    (SELECT format('%s（%s m）', l.name, round(core.dist_m(l.rep_point, b.geom)::numeric, 1))
     FROM core.feature l JOIN core.feature_class c ON c.feature_id = l.id AND c.is_primary AND c.type_code = 'LMK.PUB.HERITAGE'
     WHERE l.status = 'active' AND l.id <> b.id AND l.rep_point && core.expand_m(b.geom, 50) AND core.dwithin_m(l.rep_point, b.geom, 50) ORDER BY core.dist_m(l.rep_point, b.geom) LIMIT 1) AS near_heritage
  FROM b
)
SELECT id AS "#", name AS "名稱", status AS "狀態", ext AS "外部識別碼",
       footprint_of AS "以它為範圍的地標", near_station AS "50 m 內的車站", near_heritage AS "50 m 內的古蹟",
       CASE
         WHEN footprint_of IS NOT NULL THEN '拿掉地標性建物（已有地標畫點）'
         WHEN near_station IS NOT NULL THEN '拿掉地標性建物，考慮讓車站以這棟為範圍'
         WHEN near_heritage IS NOT NULL OR name ~ '(驛|州廳|市役所|舊|古|故居|宿舍|紀念|祠|館)' THEN '改為次要分類「古蹟及紀念性場所」'
         ELSE '維持地標性建物（退路）'
       END AS "建議"
FROM x
ORDER BY "建議", name;
