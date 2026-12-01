"""產生 db/migrations/0044_building_attrs.sql：建物的結構、地上樓層搬成「房屋」分類的屬性欄位（決策紀錄第 20 條 2026-10-18 補充第 4 點）。
view 與觸發器函式的本體從最新的 migration 複製（0007 的 v_visible_feature、0033 的 edit.building 與 edit.trg_building、0035 的 pub.building），
只換掉讀寫 feature.attrs 的那幾段；每一處替換都必須恰好出現一次，否則中止（換錯地方比沒換更糟）。

    .venv\\Scripts\\python -I -X utf8 tools\\dev\\mk_0044.py
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
MIG = ROOT / 'db' / 'migrations'


def block(fname, start, end_pat):
    s = (MIG / fname).read_text(encoding='utf-8')
    i = s.index(start)
    m = re.compile(end_pat, re.M).search(s, i)
    return s[i:m.end()]


def rep(s, a, b, what):
    n = s.count(a)
    if n != 1:
        sys.exit(f'{what}：「{a[:60]}」出現 {n} 次（必須恰好 1 次）')
    return s.replace(a, b)


KS = "(SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure')"
KF = "(SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'floors_above')"

# 1. core.v_visible_feature：最後加一欄主分類那一列的屬性（CREATE OR REPLACE VIEW 只能在最後加欄）
vvf = block('0007_rep_point_tiles.sql', 'CREATE OR REPLACE VIEW core.v_visible_feature AS', r';\s*$')
vvf = rep(vvf, "       (fc.type_code = 'LMK' OR fc.type_code LIKE 'LMK.%') AS is_landmark\n",
          "       (fc.type_code = 'LMK' OR fc.type_code LIKE 'LMK.%') AS is_landmark,\n"
          "       fc.attrs AS primary_attrs   -- 0044：主分類那一條路徑的屬性（鍵是欄位編號）\n", 'v_visible_feature')

# 2. pub.building：結構、地上樓層改讀主分類的屬性（欄位名稱、型別不變：GeoServer、圖磚、一致性驗收照舊）
pb = block('0035_building_types_fix.sql', 'CREATE OR REPLACE VIEW pub.building AS', r';\s*$')
pb = rep(pb, """  vf.attrs ->> 'structure'            AS structure,
  CASE WHEN jsonb_typeof(vf.attrs -> 'floors_above') = 'number'
       THEN round((vf.attrs ->> 'floors_above')::numeric)::int END AS floors_above,""",
         f"""  vf.primary_attrs ->> {KS} AS structure,
  (vf.primary_attrs ->> {KF})::int AS floors_above,""", 'pub.building')

# 3. edit.building：同上，讀主分類那一列（pc）的屬性
eb = block('0033_building_types.sql', 'CREATE OR REPLACE VIEW edit.building AS', r';\s*$')
eb = rep(eb, """  f.attrs ->> 'structure'                        AS structure,
  CASE WHEN jsonb_typeof(f.attrs -> 'floors_above') = 'number'
       THEN round((f.attrs ->> 'floors_above')::numeric)::int END AS floors_above,""",
         f"""  pc.attrs ->> {KS} AS structure,
  (pc.attrs ->> {KF})::int AS floors_above,""", 'edit.building')

# 4. edit.trg_building：新增時寫進主分類那一列；修改時只改有變的鍵（一條 UPDATE、觸發器檢查值）。feature.attrs 不再寫
tb = block('0033_building_types.sql', 'CREATE OR REPLACE FUNCTION edit.trg_building() RETURNS trigger', r'^\$\$;\s*$')
tb = rep(tb, """    INSERT INTO core.feature (name, status, attrs, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'),
            jsonb_strip_nulls(jsonb_build_object('structure', NULLIF(btrim(NEW.structure), ''),
                                                 'floors_above', NEW.floors_above)),
            et, CASE WHEN et IS NOT NULL THEN 'D' END)""",
         """    INSERT INTO core.feature (name, status, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'), et, CASE WHEN et IS NOT NULL THEN 'D' END)""", 'trg_building INSERT feature')
tb = rep(tb, """    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (fid, core.house_type_class(NEW.house_type), true);""",
         f"""    -- 0044：結構、地上樓層是「房屋」的屬性欄位，值存在主分類那一列（觸發器 t05_attrs 檢查代碼表與範圍）
    INSERT INTO core.feature_class (feature_id, type_code, is_primary, attrs)
    VALUES (fid, core.house_type_class(NEW.house_type), true,
            jsonb_strip_nulls(jsonb_build_object({KS}, NULLIF(btrim(NEW.structure), ''), {KF}, NEW.floors_above)));""",
         'trg_building INSERT class')
tb = rep(tb, """  IF NEW.structure IS DISTINCT FROM OLD.structure THEN
    IF NULLIF(btrim(NEW.structure), '') IS NULL THEN rm := rm || 'structure'::text;
    ELSE patch := patch || jsonb_build_object('structure', btrim(NEW.structure)); END IF;
  END IF;
  IF NEW.floors_above IS DISTINCT FROM OLD.floors_above THEN
    IF NEW.floors_above IS NULL THEN rm := rm || 'floors_above'::text;
    ELSE patch := patch || jsonb_build_object('floors_above', NEW.floors_above); END IF;
  END IF;""",
         f"""  -- 0044：結構、地上樓層改寫主分類那一列的屬性（null＝清除）；只動改了的鍵，在一條 UPDATE 內合併
  IF NEW.structure IS DISTINCT FROM OLD.structure THEN
    patch := patch || jsonb_build_object({KS}, NULLIF(btrim(NEW.structure), ''));
  END IF;
  IF NEW.floors_above IS DISTINCT FROM OLD.floors_above THEN
    patch := patch || jsonb_build_object({KF}, NEW.floors_above);
  END IF;
  IF patch <> '{{}}' THEN
    UPDATE core.feature_class SET attrs = attrs || patch WHERE feature_id = fid AND is_primary;
    changed := true;
  END IF;""", 'trg_building UPDATE attrs')
tb = rep(tb, "      attrs = (attrs - rm) || patch,\n", '', 'trg_building UPDATE feature')
tb = rep(tb, "  rm      text[] := '{}';\n", '', 'trg_building DECLARE rm')

HEAD = """-- 0044 建物的結構、地上樓層搬成「房屋」分類的屬性欄位（決策紀錄第 20 條 2026-10-18 補充第 4 點；使用者決定這一輪一起搬）
--
-- 1. 代碼表「房屋結構」（臺中市建物資料 B1C：1 木造、2 磚造、3 鐵架搭建、4 R.C.（及鋼骨）、5 其他；決策紀錄第 7 條）。
-- 2. 「房屋」（STR.BLD）的欄位：結構（代碼表）、地上樓層（整數 0～200 層）。房屋型態本來就是分類（0033），不是欄位。
-- 3. 既有的值從 feature.attrs 搬到主分類那一列的 attrs（鍵是欄位編號），搬完從 feature.attrs 拿掉（只留一份）。
-- 4. pub.building、edit.building 的 structure、floors_above 欄位名稱與型別不變，改讀新的位置：GeoServer、圖磚、
--    一致性驗收、編輯 API 不用改。edit.trg_building 改寫新的位置。core.v_visible_feature 最後加 primary_attrs 一欄。
-- 本體由 tools/dev/mk_0044.py 從 0007、0033、0035 複製後替換產生（不要手改這個檔：改產生程式再重新產生）。

SET LOCAL fgis.source = 'seed:0044';
SET LOCAL fgis.reason = '0044 建物屬性搬成分類屬性欄位';

-- ============================================================
-- 1. 代碼表與欄位
-- ============================================================
INSERT INTO core.code_list (code, name_zh, note) VALUES
  ('building_structure', '房屋結構', '臺中市建物資料 B1C 房屋結構碼（決策紀錄第 7 條）')
ON CONFLICT (code) DO NOTHING;
INSERT INTO core.code_list_item (list_code, code, name_zh, sort_order) VALUES
  ('building_structure', '1', '木造', 10), ('building_structure', '2', '磚造', 20), ('building_structure', '3', '鐵架搭建', 30),
  ('building_structure', '4', 'R.C.（及鋼骨）', 40), ('building_structure', '5', '其他', 50)
ON CONFLICT (list_code, code) DO NOTHING;
INSERT INTO core.type_attr_def (type_code, code, name_zh, data_type, code_list, sort_order, note) VALUES
  ('STR.BLD', 'structure', '結構', 'code', 'building_structure', 10, '臺中市建物資料 B1C')
ON CONFLICT (type_code, code) DO NOTHING;
INSERT INTO core.type_attr_def (type_code, code, name_zh, data_type, unit, min_value, max_value, sort_order, note) VALUES
  ('STR.BLD', 'floors_above', '地上樓層', 'integer', '層', 0, 200, 20, '臺中市建物資料 B1D（0 存成沒填）')
ON CONFLICT (type_code, code) DO NOTHING;

-- ============================================================
-- 2. 搬資料：feature.attrs → 主分類那一列（只有主分類是房屋或它的細類的）
-- ============================================================
DO $$
DECLARE ks text; kf text; n_class bigint; n_feat bigint; t0 timestamptz := clock_timestamp();
BEGIN
  SELECT id::text INTO ks FROM core.type_attr_def WHERE type_code = 'STR.BLD' AND code = 'structure';
  SELECT id::text INTO kf FROM core.type_attr_def WHERE type_code = 'STR.BLD' AND code = 'floors_above';
  CREATE TEMP TABLE t0044 ON COMMIT DROP AS
  SELECT f.id, jsonb_strip_nulls(jsonb_build_object(
           ks, f.attrs -> 'structure',
           kf, CASE WHEN jsonb_typeof(f.attrs -> 'floors_above') = 'number' THEN to_jsonb(round((f.attrs ->> 'floors_above')::numeric)::int) END)) AS a
  FROM core.feature f
  JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary AND (fc.type_code = 'STR.BLD' OR fc.type_code LIKE 'STR.BLD.%')
  WHERE f.attrs ?| ARRAY['structure', 'floors_above'];
  UPDATE core.feature_class fc SET attrs = fc.attrs || t.a
  FROM t0044 t WHERE fc.feature_id = t.id AND fc.is_primary AND t.a <> '{}';
  GET DIAGNOSTICS n_class = ROW_COUNT;
  UPDATE core.feature f SET attrs = f.attrs - 'structure' - 'floors_above' FROM t0044 t WHERE f.id = t.id;
  GET DIAGNOSTICS n_feat = ROW_COUNT;
  RAISE NOTICE '0044：% 筆建物的屬性搬到分類，% 筆圖徵拿掉舊鍵（%）', n_class, n_feat, clock_timestamp() - t0;
END $$;

"""
TAIL = """

-- ============================================================
-- 4. 驗收：建物的 feature.attrs 沒有舊鍵；不是建物卻有這兩個鍵的列出來（不搬、不擋）
-- ============================================================
DO $$
DECLARE n_left bigint; n_other bigint;
BEGIN
  SELECT count(*) INTO n_left FROM core.feature f
  JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary AND (fc.type_code = 'STR.BLD' OR fc.type_code LIKE 'STR.BLD.%')
  WHERE f.attrs ?| ARRAY['structure', 'floors_above'];
  IF n_left > 0 THEN
    RAISE EXCEPTION '0044：還有 % 筆建物的 feature.attrs 有 structure／floors_above', n_left;
  END IF;
  SELECT count(*) INTO n_other FROM core.feature f WHERE f.attrs ?| ARRAY['structure', 'floors_above'];
  IF n_other > 0 THEN
    RAISE NOTICE '0044：% 筆不是建物的圖徵 feature.attrs 有 structure／floors_above，沒有搬（請查）', n_other;
  END IF;
END $$;
"""

out = (HEAD + "-- ============================================================\n-- 3. view 與觸發器改讀寫新的位置\n"
       "-- ============================================================\n" + vvf + "\n\n" + pb + "\n\n" + eb + "\n\n" + tb + TAIL)
(MIG / '0044_building_attrs.sql').write_text(out, encoding='utf-8')
print('ok', len(out))
