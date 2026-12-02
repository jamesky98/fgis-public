-- 0130 改存 4326 之前的共用函式（開發期程第 23 項 A 階段；決策紀錄第 1 條 2026-12-02 定案）
--
-- 儲存坐標系要從 3826 改成 4326（一站涵蓋全世界）。轉換本身在下一階段；這支先放共用函式，
-- 讓量測與平面運算只寫一處，之後把各函式裡的 ST_Area、ST_Length、ST_Snap 等換成這些。
-- 這些函式不論輸入是 3826 還是 4326 都對（先轉 4326 再算；已經是 4326 時 ST_Transform 不動）。
--
-- 1. core.local_srid(geom)：平面運算（吸附、共端點、形狀變動判定）用的當地投影。
--    臺灣（含金門、馬祖、澎湖）用 3826（金門長度誤差 +0.081%，決策紀錄第 1 條）；其他地方用所在的 UTM 帶（北半球 326NN、南半球 327NN）。
--    依幾何外框的中心判斷；跨帶的大範圍幾何仍用中心那一帶（吸附只處理局部，誤差可接受）。
-- 2. core.len_m、area_m、perim_m、dist_m：量測一律走 geography（WGS84 橢球；精度實測見決策紀錄第 1 條 2026-12-02）。
-- 3. auth.app_user.local_srid：使用者選的「操作用當地坐標系統」（使用者 2026-12-02：存帳號偏好）。
--    NULL＝自動（臺灣 3826、其他地方依地圖中心的 UTM 帶，由前端判斷）；可選 3826、3828、UTM 各帶。
--    只影響畫面上的坐標顯示、輸入與臨時圖層的預設坐標系；系統圖徵與資料庫一律是經緯度。
--
-- 冒煙測試第 335～337 項；改壞開關 local_srid_no_taiwan、area_planar、local_crs_any。

SET LOCAL fgis.source = 'seed:0130';
SET LOCAL fgis.reason = '0130 改存 4326 之前的共用函式';

-- ============================================================
-- 1. 平面運算用的當地投影
-- ============================================================
CREATE OR REPLACE FUNCTION core.local_srid_at(p_lon double precision, p_lat double precision) RETURNS integer
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog AS $$
  -- 臺灣的範圍只寫在這裡（core.local_srid 與前端的「自動」都照它）
  SELECT CASE
    WHEN p_lon BETWEEN 118.0 AND 122.5 AND p_lat BETWEEN 21.5 AND 26.5 THEN 3826
    ELSE (CASE WHEN p_lat >= 0 THEN 32600 ELSE 32700 END)
         + least(60, greatest(1, floor((p_lon + 180) / 6)::integer + 1))
  END
$$;

CREATE OR REPLACE FUNCTION core.local_srid(p_geom geometry) RETURNS integer
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public AS $$
  SELECT core.local_srid_at(ST_X(c), ST_Y(c))
  FROM (SELECT ST_Centroid(ST_Envelope(ST_Transform(p_geom, 4326))) AS c) s
$$;

-- 轉到當地投影（平面運算前）；算完用 ST_Transform(…, 4326) 轉回
CREATE OR REPLACE FUNCTION core.to_local(p_geom geometry) RETURNS geometry
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public AS $$
  SELECT ST_Transform(p_geom, core.local_srid(p_geom))
$$;

-- ============================================================
-- 2. 量測（公尺、平方公尺；geography）
-- ============================================================
CREATE OR REPLACE FUNCTION core.len_m(p_geom geometry) RETURNS double precision
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public AS $$
  SELECT ST_Length(ST_Transform(p_geom, 4326)::geography)
$$;

CREATE OR REPLACE FUNCTION core.area_m(p_geom geometry) RETURNS double precision
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public AS $$
  SELECT ST_Area(ST_Transform(p_geom, 4326)::geography)
$$;

CREATE OR REPLACE FUNCTION core.perim_m(p_geom geometry) RETURNS double precision
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public AS $$
  SELECT ST_Perimeter(ST_Transform(p_geom, 4326)::geography)
$$;

CREATE OR REPLACE FUNCTION core.dist_m(a geometry, b geometry) RETURNS double precision
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, public AS $$
  SELECT ST_Distance(ST_Transform(a, 4326)::geography, ST_Transform(b, 4326)::geography)
$$;

-- ============================================================
-- 3. 帳號偏好：操作用的當地坐標系統
-- ============================================================
CREATE OR REPLACE FUNCTION core.local_crs_ok(p integer) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog AS $$
  SELECT p IN (3826, 3828) OR p BETWEEN 32601 AND 32660 OR p BETWEEN 32701 AND 32760
$$;

ALTER TABLE auth.app_user ADD COLUMN IF NOT EXISTS local_srid integer;
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'auth.app_user'::regclass AND conname = 'app_user_local_srid_ok') THEN
    ALTER TABLE auth.app_user ADD CONSTRAINT app_user_local_srid_ok CHECK (local_srid IS NULL OR core.local_crs_ok(local_srid));
  END IF;
END $$;
COMMENT ON COLUMN auth.app_user.local_srid IS '操作用的當地坐標系統（0130；NULL＝自動：臺灣 3826、其他地方依地圖中心的 UTM 帶）。只影響畫面上的坐標與臨時圖層的預設，資料庫一律經緯度';

-- ============================================================
-- 權限
-- ============================================================
REVOKE ALL ON FUNCTION core.local_srid_at(double precision, double precision) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.local_srid(geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.to_local(geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.len_m(geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.area_m(geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.perim_m(geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.dist_m(geometry, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION core.local_crs_ok(integer) FROM PUBLIC;
-- 後端（fgis_app）直接改 auth.app_user.local_srid：CHECK 裡的函式以寫入者的身分執行，要給執行權（同 0108 的 locale）
GRANT EXECUTE ON FUNCTION core.local_crs_ok(integer) TO fgis_app;
