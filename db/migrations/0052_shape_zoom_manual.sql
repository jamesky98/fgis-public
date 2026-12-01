-- 0052 換成面的級別可以每筆手動指定（決策紀錄第 24 條 2026-10-24 補充）
-- 由 tools/dev/mk_0052.py 產生（edit.water、edit.trg_water 從 0047 原樣複製再改幾行；core.v_shape_zoom、core.v_line_area 從 0051）。
--
-- 問題（0051 部署後實測，試作分析紀錄 A12）：河川的寬度估不準——水利署的河道面輪廓曲折、OSM 的中心線不在河道中間，
-- 四種估法都偏（筏子溪目視約 55 m，算出 26.1、72.5、26.3、10.9 m）；寬的河 z13～15 只是一條細線。道路四種估法一致。
-- 使用者決定（2026-10-24）：每筆可以手動指定換成面的級別，在編輯頁的屬性面板改；面的形狀改了也保留手動值。
--   1. core.feature.shape_zoom：手動指定的級別（NULL＝依寬度自動算）；改了照一般的圖徵異動記紀錄、清圖磚快取
--   2. core.v_shape_zoom：zoom＝手動值，沒有才用自動算的（auto_zoom，分類的面出現級是下限）；手動值不受下限限制
--   3. 面的出現級直接用 core.v_shape_zoom 的級別（0051 是「分類的出現級」與它較大者，手動指定低於下限時中間會空一級）
--   4. edit.water 加 shape_zoom（可改，z10～z22）、shape_zoom_auto、shape_width_m（只讀，編輯頁顯示）
-- 交通的編輯做好之前，道路只能自動算（edit 只有水系）。

SET LOCAL fgis.source = 'seed:0052';
SET LOCAL fgis.reason = '0052 換成面的級別可以每筆手動指定（決策紀錄第 24 條 2026-10-24 補充）';

ALTER TABLE core.feature ADD COLUMN IF NOT EXISTS shape_zoom smallint;
ALTER TABLE core.feature DROP CONSTRAINT IF EXISTS feature_shape_zoom_range;
ALTER TABLE core.feature ADD CONSTRAINT feature_shape_zoom_range CHECK (shape_zoom BETWEEN 0 AND 24);
COMMENT ON COLUMN core.feature.shape_zoom IS
  '手動指定：從第幾級開始畫面、中心線縮小時畫到前一級（NULL＝依面的寬度自動算，core.v_shape_zoom；0052、決策紀錄第 24 條）';

-- 換成面的級別：手動指定優先（0051 的本體，加 auto_zoom、manual_zoom 兩欄）
CREATE OR REPLACE VIEW core.v_shape_zoom AS
SELECT w.feature_id, w.width_m,
       COALESCE((SELECT f.shape_zoom FROM core.feature f WHERE f.id = w.feature_id), GREATEST(ds.min_zoom, LEAST(24, GREATEST(0, ceil(ln(143010 * s.value / w.width_m) / ln(2))))))::smallint AS zoom,
       GREATEST(ds.min_zoom, LEAST(24, GREATEST(0, ceil(ln(143010 * s.value / w.width_m) / ln(2)))))::smallint AS auto_zoom,
       (SELECT f.shape_zoom FROM core.feature f WHERE f.id = w.feature_id) AS manual_zoom
FROM core.feature_shape_width w
CROSS JOIN (SELECT value FROM core.app_setting WHERE key = 'map.surface_min_px') s
JOIN core.feature_class pc ON pc.feature_id = w.feature_id AND pc.is_primary
LEFT JOIN core.type_display_eff ds ON ds.type_code = pc.type_code AND ds.role = 'surface'
WHERE EXISTS (SELECT 1 FROM core.feature_geom c WHERE c.feature_id = w.feature_id AND c.role = 'centerline' AND NOT c.as_shape);

-- 面的出現級直接用 core.v_shape_zoom（0051 的本體，只改這一行）
CREATE OR REPLACE VIEW core.v_line_area AS
SELECT vf.id, g.id AS geom_id, vf.name, vf.primary_type AS type_code, fg.role, split_part(vf.primary_type, '.', 1) AS main_code,
       CASE WHEN fg.role = 'surface'
            THEN COALESCE((SELECT sz.zoom FROM core.v_shape_zoom sz WHERE sz.feature_id = vf.id), fg.min_zoom, d.min_zoom)
            ELSE COALESCE(fg.min_zoom, d.min_zoom) END::smallint AS min_zoom,
       COALESCE(fg.max_zoom, d.max_zoom) AS max_zoom,
       (d.z_order + COALESCE(lv.z_offset, 0))::smallint AS z_order, d.sort_key, d.style_key, d.label_min_zoom, d.label_field,
       vf.attrs ->> 'level' AS level, vf.village_code, g.geom
FROM core.v_visible_feature vf
JOIN core.feature_geom fg ON fg.feature_id = vf.id AND fg.role IN ('centerline', 'surface')
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.v_type_display_resolved d ON d.type_code = vf.primary_type AND d.role = fg.role
LEFT JOIN ref.feature_level lv ON lv.code = vf.attrs ->> 'level'
WHERE split_part(vf.primary_type, '.', 1) IN ('TRN', 'WTR')
  AND NOT EXISTS (SELECT 1 FROM core.v_type_hidden th WHERE th.code = vf.primary_type);

-- 編輯頁：水系加三欄（0047 的本體）
CREATE OR REPLACE VIEW edit.water AS
SELECT
  f.id,
  f.name,
  sn.short_name,
  pc.type_code,
  sc.extra_types,
  f.status,
  ln.n_lines,                                     -- 有幾條線、幾個面（只讀；編輯頁顯示）
  ln.n_areas,
  f.version,
  NULL::integer  AS base_version,                 -- 更新時必填：編輯前讀到的版本號
  f.updated_at,
  f.updated_by,
  f.rep_point    AS geom,                         -- 代表點（範圍查詢用）
  NULL::geometry AS new_line,                     -- 新增時畫的線、面（只寫；之後改形狀用 edit.water_line、edit.water_area）
  NULL::geometry AS new_area,
  f.shape_zoom,                                   -- 0052：手動指定的換成面級別（NULL＝自動）
  sz.auto_zoom   AS shape_zoom_auto,              -- 依寬度算的（只讀；沒有中心線或沒有面時 NULL）
  round(sz.width_m::numeric, 1)::double precision AS shape_width_m
FROM core.feature f
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND (pc.type_code = 'WTR' OR pc.type_code LIKE 'WTR.%')
LEFT JOIN LATERAL (
  SELECT string_agg(c.type_code, ',' ORDER BY c.type_code) AS extra_types
  FROM core.feature_class c WHERE c.feature_id = f.id AND NOT c.is_primary
) sc ON true
LEFT JOIN LATERAL (
  SELECT n.name AS short_name FROM core.feature_name n
  WHERE n.feature_id = f.id AND n.name_type = 'short' AND n.valid_to IS NULL
  ORDER BY n.id LIMIT 1
) sn ON true
LEFT JOIN LATERAL (
  SELECT count(*) FILTER (WHERE fg.role = 'centerline')::int AS n_lines, count(*) FILTER (WHERE fg.role = 'surface')::int AS n_areas
  FROM core.feature_geom fg WHERE fg.feature_id = f.id
) ln ON true
LEFT JOIN core.v_shape_zoom sz ON sz.feature_id = f.id
WHERE f.status <> 'merged';

CREATE OR REPLACE FUNCTION edit.trg_water() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  fid     bigint;
  v0      integer;
  changed boolean := false;
  nm      text;
  et      date;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'INSERT' THEN
    IF NEW.new_line IS NULL AND NEW.new_area IS NULL THEN
      RAISE EXCEPTION '請在地圖上畫出水系的線或面';
    END IF;
    PERFORM edit.check_status(COALESCE(NEW.status, 'active'), NULL);
    et := CASE WHEN edit.is_terminal(COALESCE(NEW.status, 'active')) THEN core.today_tw() END;
    INSERT INTO core.feature (name, status, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'), et, CASE WHEN et IS NOT NULL THEN 'D' END)
    RETURNING id INTO fid;
    PERFORM set_config('fgis.edit_self', fid::text, true);
    PERFORM edit.set_classes_main(fid, 'WTR', '水系', NEW.type_code, NEW.extra_types);
    PERFORM edit.set_short_name(fid, NULL, NEW.short_name);
    IF NEW.new_line IS NOT NULL THEN
      PERFORM edit.add_water_geom(fid, 'centerline', NEW.new_line);
    END IF;
    IF NEW.new_area IS NOT NULL THEN
      PERFORM edit.add_water_geom(fid, 'surface', NEW.new_area);
    END IF;
    NEW.id := fid;
    NEW.version := (SELECT version FROM core.feature WHERE id = fid);
    RETURN NEW;
  END IF;

  fid := OLD.id;
  PERFORM set_config('fgis.edit_self', fid::text, true);
  IF TG_OP = 'DELETE' THEN
    -- 刪除不刪資料：改為已消失；已不顯示的不能再刪（同建物）
    PERFORM edit.check_status('demolished', OLD.status);
    IF NOT edit.is_visible(OLD.status) THEN
      RAISE EXCEPTION '目前狀態是「%」，不能再刪除；要改狀態請用修改', (SELECT name_zh FROM ref.feature_status WHERE code = OLD.status);
    END IF;
    et := core.today_tw();
    UPDATE core.feature SET status = 'demolished', exist_to = COALESCE(exist_to, et),
                            exist_to_prec = CASE WHEN exist_to IS NULL THEN 'D' ELSE exist_to_prec END
    WHERE id = fid;
    RETURN OLD;
  END IF;

  -- UPDATE
  PERFORM edit.check_version(fid, NEW.base_version);
  IF NEW.id IS DISTINCT FROM OLD.id THEN
    RAISE EXCEPTION 'id 不可修改';
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    PERFORM edit.check_status(NEW.status, OLD.status);
  END IF;
  SELECT version INTO v0 FROM core.feature WHERE id = fid;
  nm := CASE WHEN NEW.name IS DISTINCT FROM OLD.name THEN NULLIF(btrim(NEW.name), '') ELSE OLD.name END;
  UPDATE core.feature
  SET name = nm,
      status = NEW.status,
      exist_to = CASE WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN COALESCE(exist_to, core.today_tw())
                      WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN NULL
                      ELSE exist_to END,
      exist_to_prec = CASE WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN COALESCE(exist_to_prec, 'D')
                           WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN NULL
                           ELSE exist_to_prec END
  WHERE id = fid;
  changed := edit.keep_old_name(fid, OLD.name, nm) OR changed;
  IF btrim(NEW.type_code) IS DISTINCT FROM OLD.type_code
     OR edit.norm_types(NEW.extra_types, NEW.type_code) IS DISTINCT FROM edit.norm_types(OLD.extra_types, OLD.type_code) THEN
    PERFORM edit.set_classes_main(fid, 'WTR', '水系', NEW.type_code, NEW.extra_types);
    changed := true;
  END IF;
  changed := edit.set_short_name(fid, OLD.short_name, NEW.short_name) OR changed;
  -- 0052：換成面的級別（手動；NULL＝自動）。面的形狀改了也保留（使用者 2026-10-24）
  IF NEW.shape_zoom IS DISTINCT FROM OLD.shape_zoom THEN
    IF NEW.shape_zoom IS NOT NULL AND NEW.shape_zoom NOT BETWEEN 10 AND 22 THEN
      RAISE EXCEPTION '換成面的級別要在 z10～z22 之間（空白＝依寬度自動算）';
    END IF;
    UPDATE core.feature SET shape_zoom = NEW.shape_zoom WHERE id = fid;
    changed := true;
  END IF;
  -- 給沒有線（或沒有面）的水系加一條線、一個面（例如只有中心線的河補上河道面）
  IF NEW.new_line IS NOT NULL THEN
    PERFORM edit.add_water_geom(fid, 'centerline', NEW.new_line);
    changed := true;
  END IF;
  IF NEW.new_area IS NOT NULL THEN
    PERFORM edit.add_water_geom(fid, 'surface', NEW.new_area);
    changed := true;
  END IF;
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;

