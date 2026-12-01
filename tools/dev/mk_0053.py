"""產生 db/migrations/0053_water_line_cut_join.sql（決策紀錄第 23 條 2026-10-25 補充：水系線的截斷、接合；23-3）。

edit.unmerge_landmarks 要加一段檢查：從 0047 原樣複製本體，再做「恰好一次」的替換（替換不到或不只一處就中止）。
截斷、接合是新函式，直接寫在這裡。
用法：python tools/dev/mk_0053.py
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
S47 = (ROOT / 'db/migrations/0047_water_edit.sql').read_text(encoding='utf-8').replace('\r\n', '\n')


def block(src: str, start: str, end: str) -> str:
    i = src.index(start)
    j = src.index(end, i) + len(end)
    return src[i:j]


def once(text: str, a: str, b: str) -> str:
    n = text.count(a)
    if n != 1:
        raise SystemExit(f'替換「{a[:60]}」出現 {n} 次（必須恰好 1 次）')
    return text.replace(a, b)


unmerge = block(S47, 'CREATE OR REPLACE FUNCTION edit.unmerge_landmarks(p_merge_id bigint, p_keep_base integer)', '\n$$;\n')
unmerge = once(unmerge,
    """    RAISE EXCEPTION '被合併的那一筆已經不是「已合併」，無法自動解除';
  END IF;
""",
    """    RAISE EXCEPTION '被合併的那一筆已經不是「已合併」，無法自動解除';
  END IF;
  -- 0053：合併時搬過來的線、面有的已經不在保留者身上（被接合、拆開走了），搬回去會少一塊：不自動解除
  IF EXISTS (SELECT 1 FROM unnest(r.moved_geom_ids) m (gid)
             WHERE NOT EXISTS (SELECT 1 FROM core.feature_geom fg WHERE fg.feature_id = r.keep_id AND fg.geom_id = m.gid)) THEN
    RAISE EXCEPTION '合併之後，搬過來的線或面有的被接合或拆開過，已經不是合併時的樣子，不能自動解除合併';
  END IF;
""")

HEAD = """-- 0053 水系線的截斷、接合（決策紀錄第 23 條 2026-10-25 補充；開發期程 23-3）
-- 由 tools/dev/mk_0053.py 產生（edit.unmerge_landmarks 從 0047 原樣複製再加一段檢查）。
--
-- 使用者決定（2026-10-25）：
--   1. 截斷：在線上點斷開點，一條線變成同一筆水系的兩條線；斷點之後順著畫線方向接下去的段一起變成新的那條
--   2. 接合：兩條相連的線合成一條；不同筆的線也可以，先把後選那條的水系合併進先選的（後端在同一個交易裡先呼叫 edit.merge_water）
--   3. 方向對不起來時以先選的為準，後選的自動反轉
-- 形狀由編輯頁算（預覽與存檔用同一份結果），這裡只檢查「沒有改到形狀」：與原本的 Hausdorff 距離、總長度在容許誤差內
-- （容許誤差＝共端點容許距離 edit.shared_vertex_m 與形狀變動判定 edit.geom_moved_m 較大者：斷點是在地圖坐標上插的，
--  轉回 3826 後不一定剛好在原本的直線上）。反轉方向照一般的改形狀（edit.water_line，0049 的變動判定會算成修改），這裡不用做。

SET LOCAL fgis.source = 'seed:0053';
SET LOCAL fgis.reason = '0053 水系線的截斷、接合（決策紀錄第 23 條 2026-10-25 補充）';

-- 形狀 p_gid 是不是水系（沒被合併）的線；是的話回傳那一列連結
CREATE OR REPLACE FUNCTION edit.water_line_link(p_gid bigint, p_what text) RETURNS core.feature_geom
LANGUAGE plpgsql AS $$
DECLARE l core.feature_geom%ROWTYPE;
BEGIN
  SELECT fg.* INTO l FROM core.feature_geom fg
  WHERE fg.geom_id = p_gid AND fg.role = 'centerline' AND core.is_water(fg.feature_id)
  ORDER BY fg.feature_id LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION '形狀 % 不是水系的線，不能%', p_gid, p_what;
  END IF;
  IF (SELECT status FROM core.feature WHERE id = l.feature_id) = 'merged' THEN
    RAISE EXCEPTION '這條線所屬的水系已經被合併，不能%', p_what;
  END IF;
  RETURN l;
END
$$;

-- ============================================================
-- 1. 截斷：p_keep 留在原本的形狀、p_take 另存一個新形狀（同一筆水系、同樣的單線標記與比例尺）；回傳新形狀的 id
-- ============================================================
CREATE OR REPLACE FUNCTION edit.cut_water_line(p_gid bigint, p_base integer, p_keep geometry, p_take geometry)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  l    core.feature_geom%ROWTYPE;
  og   geometry;
  kg   geometry;
  tg   geometry;
  tol  numeric := GREATEST(core.setting_value('edit.shared_vertex_m'), core.setting_value('edit.geom_moved_m'));
  ngid bigint;
BEGIN
  PERFORM edit.require_actor();
  l := edit.water_line_link(p_gid, '截斷');
  PERFORM edit.check_geom_version(p_gid, p_base);
  SELECT geom INTO og FROM core.geom WHERE id = p_gid;
  kg := edit.check_line(p_keep, '截斷後留下的那條線');
  tg := edit.check_line(p_take, '截斷出來的那條線');
  IF ST_HausdorffDistance(ST_Collect(kg, tg), og) > tol
     OR abs(ST_Length(kg) + ST_Length(tg) - ST_Length(og)) > tol THEN
    RAISE EXCEPTION '截斷後的兩條線和原本的線對不起來（截斷時不能改形狀；請重新載入後再截斷）';
  END IF;
  UPDATE core.geom SET geom = kg, method_code = 'manual_digitize' WHERE id = p_gid;
  INSERT INTO core.geom (geom, source_code, method_code)
  SELECT tg, g.source_code, 'manual_digitize' FROM core.geom g WHERE g.id = p_gid
  RETURNING id INTO ngid;
  INSERT INTO core.feature_geom (feature_id, geom_id, role, min_zoom, max_zoom, src, as_shape)
  VALUES (l.feature_id, ngid, 'centerline', l.min_zoom, l.max_zoom, l.src, l.as_shape);
  PERFORM edit.touch_feature(l.feature_id);
  RETURN ngid;
END
$$;

-- ============================================================
-- 2. 接合：同一筆水系的兩條線（p_a 先選、p_b 後選）合成一條，存在 p_a；p_b 的連結拿掉（形狀留著，異動有紀錄）。
--    不同筆的由後端先呼叫 edit.merge_water 合併成同一筆
-- ============================================================
CREATE OR REPLACE FUNCTION edit.join_water_lines(p_a bigint, p_a_base integer, p_b bigint, p_b_base integer, p_geom geometry)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  la  core.feature_geom%ROWTYPE;
  lb  core.feature_geom%ROWTYPE;
  ga  geometry;
  gb  geometry;
  g   geometry;
  sv  numeric := core.setting_value('edit.shared_vertex_m');
  tol numeric := GREATEST(core.setting_value('edit.shared_vertex_m'), core.setting_value('edit.geom_moved_m'));
  gap float8;
BEGIN
  PERFORM edit.require_actor();
  IF p_a IS NULL OR p_b IS NULL OR p_a = p_b THEN
    RAISE EXCEPTION '請選另一條線來接合';
  END IF;
  la := edit.water_line_link(p_a, '接合');
  lb := edit.water_line_link(p_b, '接合');
  IF la.feature_id <> lb.feature_id THEN
    RAISE EXCEPTION '兩條線不是同一筆水系：不同筆的要先合併';
  END IF;
  -- 依 id 順序上鎖（同合併）
  PERFORM edit.check_geom_version(LEAST(p_a, p_b), CASE WHEN p_a < p_b THEN p_a_base ELSE p_b_base END);
  PERFORM edit.check_geom_version(GREATEST(p_a, p_b), CASE WHEN p_a < p_b THEN p_b_base ELSE p_a_base END);
  SELECT geom INTO ga FROM core.geom WHERE id = p_a;
  SELECT geom INTO gb FROM core.geom WHERE id = p_b;
  SELECT min(ST_Distance(x.p, y.p)) INTO gap
  FROM (SELECT ST_StartPoint(d.geom) AS p FROM ST_Dump(ga) d UNION ALL SELECT ST_EndPoint(d.geom) FROM ST_Dump(ga) d) x
  CROSS JOIN (SELECT ST_StartPoint(d.geom) AS p FROM ST_Dump(gb) d UNION ALL SELECT ST_EndPoint(d.geom) FROM ST_Dump(gb) d) y;
  IF gap IS NULL OR gap > sv THEN
    RAISE EXCEPTION '兩條線的端點沒有接在一起（最近相距 % m，要在 % m 以內）：先把端點拖到一起（吸附）再接合', round(gap::numeric, 3), sv;
  END IF;
  g := edit.check_line(p_geom, '接合後的線');
  IF ST_NumGeometries(g) <> ST_NumGeometries(ga) + ST_NumGeometries(gb) - 1 THEN
    RAISE EXCEPTION '接合後應該是 % 段（現在 % 段）：請重新載入後再接合', ST_NumGeometries(ga) + ST_NumGeometries(gb) - 1, ST_NumGeometries(g);
  END IF;
  IF ST_HausdorffDistance(g, ST_Collect(ga, gb)) > tol
     OR abs(ST_Length(g) - ST_Length(ga) - ST_Length(gb)) > tol THEN
    RAISE EXCEPTION '接合後的線和原本的兩條對不起來（接合時不能改形狀；請重新載入後再接合）';
  END IF;
  UPDATE core.geom SET geom = g, method_code = 'manual_digitize' WHERE id = p_a;
  DELETE FROM core.feature_geom WHERE feature_id = lb.feature_id AND geom_id = p_b AND role = 'centerline';
  PERFORM edit.touch_feature(la.feature_id);
END
$$;

-- ============================================================
-- 3. 解除合併：搬過來的線、面有的被接合、拆開走了就不自動解除（0047 的本體，加一段檢查）
-- ============================================================
"""

TAIL = """
REVOKE ALL ON FUNCTION edit.water_line_link(bigint, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.cut_water_line(bigint, integer, geometry, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.join_water_lines(bigint, integer, bigint, integer, geometry) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.cut_water_line(bigint, integer, geometry, geometry) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.join_water_lines(bigint, integer, bigint, integer, geometry) TO fgis_app;
"""

out = HEAD + unmerge + TAIL
dst = ROOT / 'db/migrations/0053_water_line_cut_join.sql'
dst.write_text(out, encoding='utf-8', newline='\n')
print(f'wrote {dst.relative_to(ROOT)} ({len(out.splitlines())} lines)')
