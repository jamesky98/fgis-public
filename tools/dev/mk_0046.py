"""產生 db/migrations/0046_site_edit.sql：開放地標區塊的編輯（使用者 2026-10-18；決策紀錄第 17 條補充「開放地標區塊的編輯」）。
edit.set_link、edit.landmark、edit.trg_landmark 從 0017 複製，edit.options 從 0033 複製，只改需要的地方；每一處替換都必須恰好出現一次。

    .venv\\Scripts\\python -I -X utf8 tools\\dev\\mk_0046.py
"""
import pathlib
import re
import sys

MIG = pathlib.Path(__file__).resolve().parents[2] / 'db' / 'migrations'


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


# ---------------------------------------------------------------- edit.set_link：不再擋區塊（區塊那一端由 edit.set_site 先處理）
link = block('0017_edit_views.sql', 'CREATE OR REPLACE FUNCTION edit.set_link(', r'^\$\$;\s*$')
link = rep(link, """  IF p_new_mode = 'none' THEN
    p_new_bid := NULL;   -- 沒有關係時建物 id 沒有意義
  END IF;""", """  IF p_new_mode IN ('none', 'site') THEN
    p_new_bid := NULL;   -- 沒有關係、以區塊為範圍時，建物 id 沒有意義
  END IF;""", 'set_link none')
link = rep(link, "RAISE EXCEPTION '與建物的關係只能是 none、located_in、footprint（收到 %）', p_new_mode;",
           "RAISE EXCEPTION '與建物的關係只能是 none、located_in、footprint、site（收到 %）', p_new_mode;", 'set_link modes')
link = rep(link, """  IF p_old_mode = 'site' OR p_new_mode = 'site' THEN
    RAISE EXCEPTION '以區塊為範圍的地標，與建物的關係不能在這裡修改';
  END IF;
""", """  -- 0046：區塊的連上、拿掉已由 edit.set_site 先做（要形狀）；這裡照常處理建物那一端：
  -- 改成區塊時結束坐落於、拿掉範圍連結（區塊與坐落於、範圍三選一，同 link_mode）
""", 'set_link site')

# ---------------------------------------------------------------- edit.landmark：加 site_geom（只寫：新畫的區塊形狀）
view = block('0017_edit_views.sql', 'CREATE OR REPLACE VIEW edit.landmark AS', r"^WHERE f\.status <> 'merged';\s*$")
view = rep(view, "  f.rep_point   AS geom ", "  f.rep_point   AS geom,", 'view geom')
view = rep(view, """
FROM core.feature f
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND (pc.type_code = 'LMK' OR pc.type_code LIKE 'LMK.%')""", """
  NULL::geometry AS site_geom                    -- 0046：與建物的關係改成區塊時，新畫的區塊形狀（只寫；改既有區塊的形狀用 edit.site）
FROM core.feature f
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND (pc.type_code = 'LMK' OR pc.type_code LIKE 'LMK.%')""", 'view site_geom')

# ---------------------------------------------------------------- edit.trg_landmark：先處理區塊，再處理建物那一端
trg = block('0017_edit_views.sql', 'CREATE OR REPLACE FUNCTION edit.trg_landmark() RETURNS trigger', r'^\$\$;\s*$')
trg = rep(trg, """    PERFORM edit.set_anchor(fid, NEW.geom);
    PERFORM edit.set_link(fid, 'none', NEW.link_mode, NULL, NEW.building_id);""", """    PERFORM edit.set_anchor(fid, NEW.geom);
    PERFORM edit.set_site(fid, 'none', NEW.link_mode, NEW.site_geom);   -- 0046
    PERFORM edit.set_link(fid, 'none', NEW.link_mode, NULL, NEW.building_id);""", 'trg insert')
trg = rep(trg, """  changed := edit.set_link(fid, OLD.link_mode, NEW.link_mode, OLD.building_id, NEW.building_id) OR changed;""",
          """  -- 0046：區塊先（拿掉區塊時要先有主點，set_link 最後檢查圖徵還有沒有位置）
  changed := edit.set_site(fid, OLD.link_mode, NEW.link_mode, NEW.site_geom) OR changed;
  changed := edit.set_link(fid, OLD.link_mode, NEW.link_mode, OLD.building_id, NEW.building_id) OR changed;""", 'trg update')
trg = rep(trg, """  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN""", """  -- 0046：同上，區塊（例如以區塊為範圍的學校改成設施分區）
  IF EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = fid AND role = 'site')
     AND NOT ('site' = ANY (COALESCE(core.type_allowed_roles(ptype), '{}'))) THEN
    RAISE EXCEPTION '「%」不能以區塊為範圍：請先把與建物的關係改成「無」或「坐落於」（設施分區只需要點位）',
      (SELECT name_zh FROM core.feature_type WHERE code = ptype);
  END IF;
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN""", 'trg type check')

# ---------------------------------------------------------------- edit.options：分類能不能以區塊為範圍
opts = block('0033_building_types.sql', 'CREATE OR REPLACE FUNCTION edit.options() RETURNS jsonb', r'^\$\$;\s*$')
opts = rep(opts, """                'allowsFootprint', 'footprint' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),""",
           """                'allowsFootprint', 'footprint' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),
                'allowsSite', 'site' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),   -- 0046""", 'options')

HEAD = """-- 0046 開放地標區塊的編輯（使用者 2026-10-18；決策紀錄第 17 條補充「開放地標區塊的編輯」；編輯情境說明情境 9）
--
-- 1. 一個地標只有一個區塊面（多塊用 MultiPolygon）：core.feature_geom 加唯一索引。
-- 2. edit.site：地標的區塊形狀（id＝地標 id）。只能改形狀（geom＋base_version）；共用的區塊面只存一份，
--    改了共用的地標一起看到新形狀，版本號都加一（同建物面與專用整棟的地標）。新增、拿掉區塊在地標那邊。
-- 3. edit.landmark 加 site_geom（只寫）：與建物的關係改成「區塊」時新畫的形狀；edit.set_site 連上新區塊、
--    或拿掉區塊（只解除連結，區塊面留在 core.geom；沒有主點時先以代表點建主點）。
--    edit.set_link 不再擋區塊，照常處理建物那一端（改成區塊時結束坐落於、拿掉範圍）。
-- 4. edit.options 加 allowsSite（設施分區不能以區塊為範圍）。
-- 區塊互相重疊不檢查（使用者決定）。共端點連動不在資料庫：前端依圖層開關決定，後端逐筆比對版本號。
-- 函式本體由 tools/dev/mk_0046.py 從 0017、0033 複製後修改產生。

SET LOCAL fgis.source = 'seed:0046';
SET LOCAL fgis.reason = '0046 開放地標區塊的編輯';

-- ============================================================
-- 1. 一個地標只有一個區塊面
-- ============================================================
DO $$
DECLARE n integer;
BEGIN
  SELECT count(*) INTO n FROM (SELECT feature_id FROM core.feature_geom WHERE role = 'site' GROUP BY feature_id HAVING count(*) > 1) x;
  IF n > 0 THEN
    RAISE EXCEPTION '0046：有 % 個地標連了不只一個區塊面，請先合成一個（MultiPolygon）再套用', n;
  END IF;
END $$;
CREATE UNIQUE INDEX IF NOT EXISTS feature_geom_one_site ON core.feature_geom (feature_id) WHERE role = 'site';

-- ============================================================
-- 2. 共用函式
-- ============================================================

-- 面的形狀檢查（區塊；之後的水系面、交通面也用）：轉成 3826、必須是面、必須有效
CREATE OR REPLACE FUNCTION edit.check_area(p_geom geometry, p_what text) RETURNS geometry
LANGUAGE plpgsql AS $$
DECLARE ng geometry := edit.to_3826(p_geom);
BEGIN
  IF ng IS NULL OR GeometryType(ng) NOT IN ('POLYGON', 'MULTIPOLYGON') THEN
    RAISE EXCEPTION '%的形狀必須是面', p_what;
  END IF;
  IF NOT ST_IsValid(ng) THEN
    RAISE EXCEPTION '形狀無效：%（請修正後再存）', ST_IsValidReason(ng);
  END IF;
  RETURN ng;
END
$$;

-- 改區塊的形狀：共用的區塊面只存一份，共用的地標版本號一起 +1（拿舊畫面整筆送回時才會被擋，審查 H-1 的做法）。
-- 相差 1 mm 以內不算修改（edit.geom_moved，系統參數 edit.geom_moved_m）
CREATE OR REPLACE FUNCTION edit.set_site_shape(p_id bigint, p_geom geometry) RETURNS boolean
LANGUAGE plpgsql AS $$
DECLARE
  gid bigint;
  og  geometry;
  ng  geometry;
BEGIN
  SELECT geom_id INTO gid FROM core.feature_geom WHERE feature_id = p_id AND role = 'site';
  IF gid IS NULL THEN
    RAISE EXCEPTION '這個地標沒有區塊範圍';
  END IF;
  ng := edit.check_area(p_geom, '區塊');
  SELECT geom INTO og FROM core.geom WHERE id = gid FOR NO KEY UPDATE;
  IF NOT edit.geom_moved(og, ng) THEN
    RETURN false;
  END IF;
  UPDATE core.geom SET geom = ng, method_code = 'manual_digitize' WHERE id = gid;
  PERFORM edit.bump_sharers(gid, p_id);
  RETURN true;
END
$$;

-- 區塊的連上與拿掉（與建物的關係 link_mode 的區塊那一端；建物那一端在 edit.set_link）。
-- 改成區塊：還沒有區塊就以 p_geom 建一個（必填）；已經有區塊又給了形狀就改形狀。
-- 從區塊改成別的：解除連結，區塊面留在 core.geom（歷史；共用的地標照常使用）；沒有主點時先以目前的代表點建主點，地圖上不會消失
CREATE OR REPLACE FUNCTION edit.set_site(p_id bigint, p_old_mode text, p_new_mode text, p_geom geometry) RETURNS boolean
LANGUAGE plpgsql AS $$
DECLARE
  gid   bigint;
  ptype text;
  g     bigint;
BEGIN
  p_new_mode := COALESCE(NULLIF(btrim(p_new_mode), ''), 'none');
  IF p_new_mode = 'site' THEN
    SELECT geom_id INTO gid FROM core.feature_geom WHERE feature_id = p_id AND role = 'site';
    IF gid IS NOT NULL THEN
      -- 已經有區塊：給了形狀才改（SQL 的 AND 不保證先算左邊，分開寫）
      IF p_geom IS NULL THEN
        RETURN false;
      END IF;
      RETURN edit.set_site_shape(p_id, p_geom);
    END IF;
    IF p_geom IS NULL THEN
      RAISE EXCEPTION '請在地圖上畫出區塊的範圍（面）';
    END IF;
    SELECT type_code INTO ptype FROM core.feature_class WHERE feature_id = p_id AND is_primary;
    IF NOT ('site' = ANY (COALESCE(core.type_allowed_roles(ptype), '{}'))) THEN
      RAISE EXCEPTION '「%」不能以區塊為範圍（設施分區只需要點位）', (SELECT name_zh FROM core.feature_type WHERE code = ptype);
    END IF;
    INSERT INTO core.geom (geom, method_code) VALUES (edit.check_area(p_geom, '區塊'), 'manual_digitize') RETURNING id INTO gid;
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (p_id, gid, 'site');
    RETURN true;
  END IF;
  IF p_old_mode IS DISTINCT FROM 'site' THEN
    RETURN false;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id AND role = 'anchor') THEN
    PERFORM edit.set_anchor(p_id, (SELECT rep_point FROM core.feature WHERE id = p_id));
  END IF;
  FOR g IN DELETE FROM core.feature_geom WHERE feature_id = p_id AND role = 'site' RETURNING geom_id LOOP
    PERFORM edit.bump_sharers(g, p_id);
  END LOOP;
  RETURN true;
END
$$;

-- ============================================================
-- 3. 地標：與建物的關係可以改成區塊、從區塊改成別的
-- ============================================================
"""

SITE = """
-- ============================================================
-- 4. edit.site：地標的區塊形狀（id＝地標 id；一個地標只有一個區塊）。只改形狀，其他欄位只讀
--    從 core.feature_geom 出發：範圍查詢用得到 core.geom 的空間索引
-- ============================================================
CREATE OR REPLACE VIEW edit.site AS
SELECT
  f.id,
  f.name,
  pc.type_code,
  f.status,
  fg.geom_id,
  sh.shared_by,                                   -- 共用這個區塊面的其他地標（只讀；改形狀前提示）
  f.version,
  NULL::integer AS base_version,                  -- 更新時必填：編輯前讀到的版本號（地標的版本號）
  f.updated_at,
  f.updated_by,
  g.geom
FROM core.feature_geom fg
JOIN core.geom g ON g.id = fg.geom_id
JOIN core.feature f ON f.id = fg.feature_id
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND (pc.type_code = 'LMK' OR pc.type_code LIKE 'LMK.%')
LEFT JOIN LATERAL (
  SELECT string_agg(COALESCE(x.name, '#' || x.id), '、' ORDER BY x.id) AS shared_by
  FROM core.feature_geom o JOIN core.feature x ON x.id = o.feature_id
  WHERE o.geom_id = fg.geom_id AND o.feature_id <> f.id AND x.status <> 'merged'
) sh ON true
WHERE fg.role = 'site' AND f.status <> 'merged';

CREATE OR REPLACE FUNCTION edit.trg_site() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  fid bigint;
  v0  integer;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'INSERT' THEN
    RAISE EXCEPTION '區塊要在地標那邊新增：與建物的關係選「區塊」，再在地圖上畫出範圍';
  END IF;
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION '要拿掉區塊，請在地標那邊把與建物的關係改成別的（區塊面保留為歷史）';
  END IF;
  fid := OLD.id;
  PERFORM set_config('fgis.edit_self', fid::text, true);
  PERFORM edit.check_version(fid, NEW.base_version);
  IF NEW.id IS DISTINCT FROM OLD.id OR NEW.geom_id IS DISTINCT FROM OLD.geom_id THEN
    RAISE EXCEPTION 'id 不可修改';
  END IF;
  -- 只改形狀；名稱、分類、狀態在地標那邊改（這裡的其他欄位不理會）
  SELECT version INTO v0 FROM core.feature WHERE id = fid;
  IF edit.set_site_shape(fid, NEW.geom) AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS t10_edit ON edit.site;
CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.site
  FOR EACH ROW EXECUTE FUNCTION edit.trg_site();

-- ============================================================
-- 5. 選單
-- ============================================================
"""

TAIL = """
-- ============================================================
-- 6. 權限：同其他 edit view 給後端四種權限，新增、刪除由觸發器擋下並說明要在地標那邊做（沒有權限時只會看到 permission denied）；
--    新函式不給 PUBLIC（schema 的預設權限收不回，踩過的坑第四節）
-- ============================================================
GRANT SELECT, INSERT, UPDATE, DELETE ON edit.site TO fgis_app;
REVOKE ALL ON FUNCTION edit.check_area(geometry, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.set_site_shape(bigint, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.set_site(bigint, text, text, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.trg_site() FROM PUBLIC;
"""

out = HEAD + link + '\n\n' + view + '\n\n' + trg + '\n' + SITE + opts + '\n' + TAIL
(MIG / '0046_site_edit.sql').write_text(out, encoding='utf-8', newline='\n')
print('寫入', MIG / '0046_site_edit.sql', len(out), '字元')
