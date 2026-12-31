-- 0134 定位檔的目標坐標系統（決策紀錄第 1 條 F2）
-- 控制點的目標坐標（points 的 x、y）原本一律是 3826；離 121°E 約 90 度的地方 3826 算不回來，臺灣以外改用 UTM，跨太寬用 3857。
-- 1. core.plane_crs_ok：平面坐標能用的坐標系統。同後端 crs.ts 的 isPlaneSrid、前端 localCoord.ts 的 isPlaneSrid。
-- 2. core.georef_record 加 srid：以前存的都是 3826（預設值就是正確值，不用回填）。
-- 3. edit.georef_put 收 srid（沒帶＝3826，舊版的頁面還開著時照舊能存）；georef_json、georef_list 回 srid。
--    以生效中的定義代換（georef_put 是 0123、另兩支是 0106），不照抄原文。
-- 冒煙測試第 346 項；改壞開關 georef_srid_unchecked、georef_srid_update_lost、georef_srid_default_utm、georef_json_no_srid、georef_list_no_srid、plane_crs_any。

SET LOCAL fgis.source = 'seed:0134';
SET LOCAL fgis.reason = '0134 定位檔記錄目標坐標系統';

CREATE FUNCTION core.plane_crs_ok(p integer) RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(p IN (3826, 3857) OR p BETWEEN 32601 AND 32660 OR p BETWEEN 32701 AND 32760, false)
$$;
COMMENT ON FUNCTION core.plane_crs_ok(integer) IS '臨時圖層、對位的平面坐標能用的坐標系統：臺灣 3826、其他地方 UTM、跨太寬 3857（決策紀錄第 1 條 F2）';
REVOKE ALL ON FUNCTION core.plane_crs_ok(integer) FROM PUBLIC;
-- CHECK 以寫入的角色執行；定位檔只由 edit.georef_put（SECURITY DEFINER）寫，不用另外授權

ALTER TABLE core.georef_record ADD COLUMN srid integer NOT NULL DEFAULT 3826;
ALTER TABLE core.georef_record ADD CONSTRAINT georef_record_srid_ok CHECK (core.plane_crs_ok(srid));
COMMENT ON COLUMN core.georef_record.srid IS '控制點目標坐標（points 的 x、y）的坐標系統：3826、UTM、3857（0134）';

-- 文字代換：要剛好出現一次，否則整支退回（同 0133）
CREATE FUNCTION pg_temp.sub1(fn text, a text, b text) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE def text := replace(pg_get_functiondef(fn::regprocedure), E'\r', '');
BEGIN
  IF (length(def) - length(replace(def, a, ''))) / length(a) <> 1 THEN
    RAISE EXCEPTION '0134：% 裡「%」不是恰好出現 1 次', fn, a;
  END IF;
  EXECUTE replace(def, a, b);
END $f$;

DO $$
BEGIN
  PERFORM pg_temp.sub1('core.georef_json(core.georef_record)', '''vector'', r.vector,', '''vector'', r.vector, ''srid'', r.srid,');
  PERFORM pg_temp.sub1('edit.georef_list(text, text)', '''vector'', r.vector,', '''vector'', r.vector, ''srid'', r.srid,');
  PERFORM pg_temp.sub1('edit.georef_put(text, jsonb)', '  v_vec jsonb;', E'  v_vec jsonb;\n  v_srid integer := 3826;');
  PERFORM pg_temp.sub1('edit.georef_put(text, jsonb)', '  v_problem := core.georef_points_problem(',
    E'  -- 目標坐標系統（0134）；沒帶是 3826\n'
    '  IF p_rec ? ''srid'' THEN\n'
    '    v_srid := CASE WHEN p_rec ->> ''srid'' ~ ''^[0-9]{4,5}$'' THEN (p_rec ->> ''srid'')::integer END;\n'
    '    IF NOT core.plane_crs_ok(v_srid) THEN\n'
    '      RAISE EXCEPTION ''目標坐標系統要是 3826、UTM（326xx、327xx）、3857 其中之一'' USING ERRCODE = ''22023'';\n'
    '    END IF;\n'
    '  END IF;\n'
    '  v_problem := core.georef_points_problem(');
  PERFORM pg_temp.sub1('edit.georef_put(text, jsonb)', 'vector, method, points, origin)', 'vector, method, points, srid, origin)');
  PERFORM pg_temp.sub1('edit.georef_put(text, jsonb)', 'p_rec ->> ''method'', p_rec -> ''points'',', 'p_rec ->> ''method'', p_rec -> ''points'', v_srid,');
  PERFORM pg_temp.sub1('edit.georef_put(text, jsonb)', 'points = EXCLUDED.points,', 'points = EXCLUDED.points, srid = EXCLUDED.srid,');
END $$;
