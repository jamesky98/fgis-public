-- 相鄰建物共端點的實際差距（唯讀量測；決策紀錄第 17 條補充「待驗證：相鄰建物的共端點實際差多少」）
--
-- 目的：系統參數 edit.shared_vertex_m（共端點容許距離，預設 1 cm）是否合適。
--   1. 端點對端點：每棟建物的每個頂點，找別棟建物最近的頂點（0.5 m 內），看距離分布。
--      落在容許距離內的會被當成同一點、一起移動；比容許距離大一點點的就會漏掉（拖了留下縫）。
--   2. 端點落在別棟的邊上（不是別棟的頂點）：T 字形，吸到邊上加頂點那個功能會碰到的情況。
--   3. 例子：差距落在 1 cm～10 cm 的頂點，附編輯頁網址（#map=縮放/緯度/經度），可以直接打開看。
--
-- 範圍：以一點為中心的正方形（預設臺中車站、邊長 1 km）。中心可從瀏覽頁網址的 #map=縮放/緯度/經度 抄。
--   -v lat=24.1373 -v lon=120.6869 -v half=500（半邊長，公尺）-v near=0.5（找鄰棟的最遠距離，公尺）
-- 建物：主分類 STR.BLD 或它的房屋型態細類（0033）、狀態為顯示中（ref.feature_status.is_visible）的範圍面。
-- 不改任何資料：只建暫存表（ON COMMIT DROP），最後 ROLLBACK。
--
-- 執行（NAS，部署目錄的 deploy/ 下）：
--   sudo /usr/local/bin/docker compose -f compose.yaml -f compose.dev.yaml exec -T postgis \
--     sh -c 'psql -X -q -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < ../tools/check/shared_vertex_gap.sql
-- 換中心點：sh -c 的 psql 後面加 -v lat=… -v lon=…（放在單引號裡面）。
--
-- 注意：「端點對端點」以頂點為單位計數，A 的點找到 B、B 的點也找到 A，所以一對共點通常算兩次；看比例即可。
-- 進度：每一步開始時以 \warn 印出 [n/6]（標準錯誤輸出）。docker exec -T 時 psql 的標準輸出是管線、會被緩衝，
-- 結果表要到程式結束才一起出現（2026-10-11 實測：跑完前畫面一片空白）；標準錯誤輸出不緩衝，進度會即時出現。
-- \timing 的每步耗時跟結果表一起在最後出現。
--
-- 2026-10-11 第一版：畫面空白到結束（標準輸出被緩衝，見踩過的坑），結果其實都跑出來了（試作分析紀錄 A09）。
-- 同時預防性改寫：找最近頂點原本用「ORDER BY <-> LIMIT 1」再加 ST_DWithin 篩選，0.5 m 內沒有別棟頂點的點可能一路掃到全部頂點
-- （推論，未實測）；改為只用 ST_DWithin 取候選（空間索引，通常只有幾個），再依距離排序取第一個。

\set ON_ERROR_STOP on
\if :{?lat}
\else
\set lat 24.1373
\endif
\if :{?lon}
\else
\set lon 120.6869
\endif
\if :{?half}
\else
\set half 500
\endif
\if :{?near}
\else
\set near 0.5
\endif

\timing on
BEGIN;
SET LOCAL statement_timeout = '15min';

\warn '[1/6] 讀取範圍內的建物…'

-- 範圍內的建物範圍面（存的是經緯度，轉到當地投影算公尺；頂點往返差不到 0.00001 mm）
CREATE TEMP TABLE t_bld ON COMMIT DROP AS
SELECT fg.feature_id AS bid, ST_Transform(g.geom, core.local_srid_at(:lon, :lat)) AS geom
FROM core.feature_geom fg
JOIN core.geom g ON g.id = fg.geom_id
JOIN core.feature f ON f.id = fg.feature_id
JOIN ref.feature_status s ON s.code = f.status AND s.is_visible
JOIN core.feature_class c ON c.feature_id = f.id AND c.is_primary AND (c.type_code = 'STR.BLD' OR c.type_code LIKE 'STR.BLD.%')
WHERE fg.role = 'footprint'
  AND g.geom && core.expand_m(ST_SetSRID(ST_MakePoint(:lon, :lat), 4326), :half);
CREATE INDEX ON t_bld USING gist (geom);
ANALYZE t_bld;

\warn '[2/6] 拆出頂點、建索引…'
-- 每棟的頂點（環的閉合點與起點相同，去重）
CREATE TEMP TABLE t_v ON COMMIT DROP AS
SELECT DISTINCT b.bid, ST_X((d).geom) AS x, ST_Y((d).geom) AS y
FROM t_bld b, LATERAL ST_DumpPoints(b.geom) d;
ALTER TABLE t_v ADD COLUMN pt geometry(Point);
UPDATE t_v SET pt = ST_SetSRID(ST_MakePoint(x, y), core.local_srid_at(:lon, :lat));
CREATE INDEX ON t_v USING gist (pt);
ANALYZE t_v;

\warn '[3/6] 每個頂點找別棟最近的頂點（0.5 m 內）…'
-- 每個頂點：別棟最近的頂點（near 以內）。只用 ST_DWithin 取候選（不要用 <-> 排序，見檔頭）
CREATE TEMP TABLE t_nn ON COMMIT DROP AS
SELECT v.bid, v.x, v.y, v.pt, n.other, n.d
FROM t_v v
CROSS JOIN LATERAL (
  SELECT w.bid AS other, ST_Distance(v.pt, w.pt) AS d
  FROM t_v w
  WHERE w.bid <> v.bid AND ST_DWithin(v.pt, w.pt, :near)
  ORDER BY 2
  LIMIT 1
) n;
CREATE INDEX ON t_nn (bid, x, y);
ANALYZE t_nn;

CREATE FUNCTION pg_temp.gap_bin(d float8) RETURNS int LANGUAGE sql IMMUTABLE AS $f$
  SELECT CASE WHEN d = 0 THEN 0 WHEN d <= 1e-6 THEN 1 WHEN d <= 1e-4 THEN 2 WHEN d <= 1e-3 THEN 3
              WHEN d <= 0.01 THEN 4 WHEN d <= 0.02 THEN 5 WHEN d <= 0.05 THEN 6 WHEN d <= 0.1 THEN 7 ELSE 8 END
$f$;
CREATE FUNCTION pg_temp.gap_label(k int) RETURNS text LANGUAGE sql IMMUTABLE AS $f$
  SELECT (ARRAY['0（完全相同）', '0～0.001 mm', '0.001～0.1 mm', '0.1～1 mm', '1 mm～1 cm（預設容許內）',
                '1～2 cm', '2～5 cm', '5～10 cm', '10～50 cm'])[k + 1]
$f$;

\warn '[4/6] 統計…'
\echo
\echo '== 範圍摘要'
SELECT format('%s, %s', :lat, :lon) AS "中心（緯度, 經度）", :half * 2 || ' m' AS "邊長",
       (SELECT count(*) FROM t_bld) AS "建物數",
       (SELECT count(*) FROM t_v) AS "頂點數",
       (SELECT count(*) FROM t_nn) AS "別棟頂點在 0.5 m 內的頂點",
       (SELECT count(DISTINCT bid) FROM t_nn WHERE d <= 0.01) AS "有共點（1 cm 內）的建物";

\echo
\echo '== 1. 端點對端點：到別棟最近頂點的距離（只列 0.5 m 內的）'
SELECT pg_temp.gap_label(k) AS "距離", n AS "頂點數",
       round(100.0 * n / sum(n) OVER (), 2) AS "%",
       round(100.0 * sum(n) OVER (ORDER BY k) / sum(n) OVER (), 2) AS "累積 %"
FROM (SELECT pg_temp.gap_bin(d) AS k, count(*) AS n FROM t_nn GROUP BY 1) t
ORDER BY k;

\echo
\warn '[5/6] 找落在別棟邊上的頂點（T 字形）…'
\echo '== 2. 端點落在別棟的邊上、但附近（1 cm 內）沒有別棟的頂點（T 字形）：到別棟邊界的距離'
WITH t AS (
  SELECT v.bid, e.other, e.d
  FROM t_v v
  CROSS JOIN LATERAL (
    SELECT b.bid AS other, ST_Distance(v.pt, ST_Boundary(b.geom)) AS d
    FROM t_bld b
    WHERE b.bid <> v.bid AND ST_DWithin(v.pt, b.geom, :near)
    ORDER BY 2
    LIMIT 1
  ) e
  WHERE e.d <= :near
    AND NOT EXISTS (SELECT 1 FROM t_nn n WHERE n.bid = v.bid AND n.x = v.x AND n.y = v.y AND n.d <= 0.01)
)
SELECT pg_temp.gap_label(pg_temp.gap_bin(d)) AS "到邊界的距離", count(*) AS "頂點數"
FROM t GROUP BY pg_temp.gap_bin(d) ORDER BY pg_temp.gap_bin(d);

\echo
\warn '[6/6] 列例子…'
\echo '== 3. 例子：差距 1 cm～10 cm 的頂點（每一級最多 5 個；網址加在編輯頁後面可以直接看）'
SELECT pg_temp.gap_label(k) AS "距離", bid AS "建物", other AS "鄰棟", round(d::numeric, 4) AS "距離 m",
       format('/edit/#map=22/%s/%s', round(ST_Y(ll)::numeric, 7), round(ST_X(ll)::numeric, 7)) AS "編輯頁網址"
FROM (
  SELECT n.*, pg_temp.gap_bin(n.d) AS k, ST_Transform(n.pt, 4326) AS ll,
         row_number() OVER (PARTITION BY pg_temp.gap_bin(n.d) ORDER BY n.bid, n.d) AS rn
  FROM t_nn n
  WHERE n.d > 0.01 AND n.d <= 0.1
) s
WHERE rn <= 5
ORDER BY k, d;

ROLLBACK;
\warn '完成（已 ROLLBACK，沒有留下任何資料）'
