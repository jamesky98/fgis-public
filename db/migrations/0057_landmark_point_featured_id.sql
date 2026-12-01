-- 0057 修正 0056：pub.landmark_point 第三段（重要的建物）的 id 改取自 core.featured_landmark（決策紀錄第 12 條 2026-10-28 補充）
--
-- 症狀（2026-10-28 部署 0056 後驗收）：搜尋「地標」連續 4 次 3 秒逾時、回 500（部署前 1 秒內）；「店」照舊 0.6 秒。
-- 搜尋「地標」命中地標分類的根節點，每個候選地標都以 pub.landmark_point WHERE id = … 查一次。
-- 第三段輸出的 id 是 OFFSET 0 子查詢（vb）的欄位，id 條件推不進去：每個候選都要把全部重要地標的 v_visible_feature
-- 與 pub.building 算一遍。改成輸出 fb.feature_id，條件直接用 featured_landmark 的主鍵篩，命中的才往下查。
-- 結果不變（vb.id = fb.feature_id），其餘與 0056 相同。
--
-- 改壞開關：冒煙測試第 206 項（bld_point_off、bld_point_past_face 照舊適用）；速度由部署驗收的搜尋「地標」把關。

SET LOCAL fgis.source = 'seed:0057';
SET LOCAL fgis.reason = '0057 重要建物的點：id 條件推得進第三段（搜尋逾時）';

CREATE OR REPLACE VIEW pub.landmark_point AS
SELECT
  vf.id,
  vf.name,
  sn.short_name,
  pt.code                                AS type_code,
  COALESCE(vf.display_rank, d.sort_key)          AS sort_key,
  COALESCE(fl.min_zoom, an.min_zoom, d.min_zoom) AS min_zoom,
  COALESCE(an.max_zoom, d.max_zoom)              AS max_zoom,
  COALESCE(fl.label_min_zoom, d.label_min_zoom)  AS label_min_zoom,
  d.label_field,
  d.style_key,
  left(vf.village_code, 5)               AS county_code,
  left(vf.village_code, 8)               AS town_code,
  vf.village_code,
  (an.feature_id IS NULL)                AS is_derived,
  vf.rep_point                           AS geom,
  (fl.feature_id IS NOT NULL)            AS is_featured
-- 候選先分兩段（結果不變，pt 的判斷照舊）：主分類是地標的（與 0054 之前同一條路），以及主分類不是地標、但有指定分類主點的（極少數，
-- 由部分索引 feature_geom_typed_idx 出發）。2026-10-28 NAS 試跑：不先篩時圖磚範圍內每一棟建物都要先查主點，z14 由 0.21 s 變 0.30 s；
-- 寫成一個 OR 條件時規劃器改成整張 feature_class 循序掃描，z16 由 0.026 s 變 0.13 s（踩過的坑第二節）
FROM (
  SELECT * FROM core.v_visible_feature WHERE is_landmark
  UNION ALL
  -- 從這一小撮出發、逐筆以主鍵查（OFFSET 0 不讓規劃器攤平）：攤平時它會先把圖磚範圍內的圖徵全掃一遍（空間索引的筆數估得太低）
  SELECT x.* FROM (SELECT DISTINCT g.feature_id FROM core.feature_geom g WHERE g.role = 'anchor' AND g.type_code IS NOT NULL) tg
  CROSS JOIN LATERAL (SELECT * FROM core.v_visible_feature v WHERE v.id = tg.feature_id OFFSET 0) x
  WHERE x.is_landmark IS NOT TRUE
) vf
LEFT JOIN LATERAL (
  SELECT a.feature_id, a.min_zoom, a.max_zoom, COALESCE(a.type_code, vf.primary_type) AS type_code FROM core.feature_geom a
  WHERE a.feature_id = vf.id AND a.role = 'anchor'
  ORDER BY a.geom_id LIMIT 1
) an ON true
LEFT JOIN LATERAL (
  SELECT CASE WHEN an.feature_id IS NOT NULL THEN CASE WHEN split_part(an.type_code, '.', 1) = 'LMK' THEN an.type_code END
              WHEN vf.is_landmark THEN vf.primary_type END AS code
) pt ON true
LEFT JOIN core.featured_landmark fl ON fl.feature_id = vf.id
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vf.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
LEFT JOIN core.v_type_display_resolved d
       ON d.role = 'anchor'
      AND d.type_code = pt.code
WHERE vf.rep_point IS NOT NULL
  AND pt.code IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th
                  WHERE th.code = pt.code)
UNION ALL
-- 第三段（0056）：重要的建物，畫到建物面開始標名稱的前一級。從重要地標清單（幾十筆）出發逐筆查，不掃建物。
-- id 要取自 fb（0057）：取自 OFFSET 0 的 vb 時，外面的 id 條件推不進來，每查一筆都要把整份清單算一遍
SELECT
  fb.feature_id,
  vb.name,
  sb.short_name,
  vb.primary_type,
  COALESCE(vb.display_rank, db.sort_key),
  COALESCE(fb.min_zoom, db.min_zoom),
  LEAST(db.max_zoom, (COALESCE(bf.label_min_zoom, 25) - 1)::smallint),
  COALESCE(fb.label_min_zoom, db.label_min_zoom),
  db.label_field,
  db.style_key,
  left(vb.village_code, 5),
  left(vb.village_code, 8),
  vb.village_code,
  true,
  vb.rep_point,
  true
FROM core.featured_landmark fb
CROSS JOIN LATERAL (SELECT * FROM core.v_visible_feature v WHERE v.id = fb.feature_id OFFSET 0) vb
-- 在建物圖層（看得到、分類沒有設成不顯示）、而且名稱不是由地標類的主點標的
JOIN LATERAL (SELECT b.label_min_zoom FROM pub.building b WHERE b.id = vb.id AND NOT b.has_landmark_point LIMIT 1) bf ON true
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = vb.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sb ON true
JOIN core.v_type_display_resolved db ON db.role = 'anchor' AND db.type_code = vb.primary_type
WHERE vb.is_landmark IS NOT TRUE
  AND vb.rep_point IS NOT NULL;
