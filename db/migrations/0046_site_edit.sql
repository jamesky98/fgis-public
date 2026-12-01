-- 0046 開放地標區塊的編輯（使用者 2026-10-18；決策紀錄第 17 條補充「開放地標區塊的編輯」；編輯情境說明情境 9）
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
CREATE OR REPLACE FUNCTION edit.set_link(p_id bigint, p_old_mode text, p_new_mode text, p_old_bid bigint, p_new_bid bigint)
RETURNS boolean
LANGUAGE plpgsql AS $$
DECLARE
  nfp integer;
  g   bigint;
BEGIN
  p_new_mode := COALESCE(NULLIF(btrim(p_new_mode), ''), 'none');
  IF p_new_mode IN ('none', 'site') THEN
    p_new_bid := NULL;   -- 沒有關係、以區塊為範圍時，建物 id 沒有意義
  END IF;
  IF p_new_mode IS NOT DISTINCT FROM p_old_mode AND p_new_bid IS NOT DISTINCT FROM p_old_bid THEN
    RETURN false;
  END IF;
  IF p_new_mode NOT IN ('none', 'located_in', 'footprint', 'site') THEN
    RAISE EXCEPTION '與建物的關係只能是 none、located_in、footprint、site（收到 %）', p_new_mode;
  END IF;
  -- 0046：區塊的連上、拿掉已由 edit.set_site 先做（要形狀）；這裡照常處理建物那一端：
  -- 改成區塊時結束坐落於、拿掉範圍連結（區塊與坐落於、範圍三選一，同 link_mode）
  IF p_new_mode IN ('located_in', 'footprint') THEN
    -- 只能連到使用中的建物（已消失的建物連上去，會以地標範圍重新畫出來；審查 M-4）。
    -- 鎖住建物列：同時有人把這棟標成已消失時，兩邊排隊，不會一邊檢查「沒有地標」一邊連上（審查 L-3）
    IF p_new_bid IS NULL OR NOT core.is_building(p_new_bid)
       OR NOT edit.is_visible((SELECT status FROM core.feature WHERE id = p_new_bid FOR NO KEY UPDATE)) THEN
      RAISE EXCEPTION '請指定使用中的建物（建物 % 不存在或已不使用）', COALESCE(p_new_bid::text, '（未填）');
    END IF;
  END IF;
  -- 範圍有多棟建物（情境 7 的主體）：不在這裡全部拿掉，請到建物那邊逐棟調整
  SELECT count(*) INTO nfp FROM core.feature_geom WHERE feature_id = p_id AND role = 'footprint';
  IF nfp > 1 THEN
    RAISE EXCEPTION '這個地標的範圍有 % 棟建物，請在建物那邊逐棟調整', nfp;
  END IF;
  -- 只有範圍面、沒有主點的地標：拿掉範圍前，以目前的代表點建主點（畫面上看到的點就是它；審查 M-2）
  IF nfp > 0 AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id AND role = 'anchor') THEN
    PERFORM edit.set_anchor(p_id, (SELECT rep_point FROM core.feature WHERE id = p_id));
  END IF;
  -- 結束不再成立的「坐落於」
  UPDATE core.feature_relation SET valid_to = GREATEST(core.today_tw(), COALESCE(valid_from, core.today_tw()))
  WHERE from_feature = p_id AND rel_type = 'located_in' AND valid_to IS NULL
    AND (p_new_mode <> 'located_in' OR to_feature <> p_new_bid);
  -- 拿掉範圍連結（連結而已，建物面本身屬於建物，不動）；那棟建物的「以這棟為範圍的地標」變了（H-1）
  FOR g IN DELETE FROM core.feature_geom WHERE feature_id = p_id AND role = 'footprint' RETURNING geom_id LOOP
    PERFORM edit.bump_sharers(g, p_id);
  END LOOP;
  IF p_new_mode = 'located_in' THEN
    -- 之前被否決的同一個配對：編輯者重新選了它，就是確認（審查 M-1；有效中的同一對只能有一筆）
    UPDATE core.feature_relation SET review_status = 'confirmed'
    WHERE from_feature = p_id AND to_feature = p_new_bid AND rel_type = 'located_in' AND valid_to IS NULL
      AND review_status <> 'confirmed';
    IF NOT EXISTS (
         SELECT 1 FROM core.feature_relation
         WHERE from_feature = p_id AND to_feature = p_new_bid AND rel_type = 'located_in' AND valid_to IS NULL) THEN
      INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
      VALUES (p_id, p_new_bid, 'located_in', core.today_tw(), 'confirmed');
    END IF;
  ELSIF p_new_mode = 'footprint' THEN
    PERFORM edit.link_footprint(p_id, core.building_footprint(p_new_bid));
  END IF;
  PERFORM edit.check_has_geom(p_id);
  RETURN true;
END
$$;


CREATE OR REPLACE VIEW edit.landmark AS
SELECT
  f.id,
  f.name,
  sn.short_name,
  pc.type_code,
  sc.extra_types,
  f.status,
  f.exist_from,
  f.exist_from_prec,
  f.exist_to,
  f.exist_to_prec,
  lk.link_mode,
  lk.building_id,
  lk.link_review,                                 -- 坐落於的確認狀態：auto／pending＝自動配對待確認（只讀）
  po.part_of_id,
  f.version,
  NULL::integer AS base_version,                  -- 更新時必填：編輯前讀到的版本號
  f.updated_at,
  f.updated_by,
  f.rep_point   AS geom,                          -- 代表點＝有主點時就是主點（core.feature_rep_point 的優先序）；用得到空間索引
  NULL::geometry AS site_geom                    -- 0046：與建物的關係改成區塊時，新畫的區塊形狀（只寫；改既有區塊的形狀用 edit.site）
FROM core.feature f
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND (pc.type_code = 'LMK' OR pc.type_code LIKE 'LMK.%')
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
  SELECT CASE WHEN fp.geom_id IS NOT NULL THEN 'footprint'
              WHEN li.to_feature IS NOT NULL THEN 'located_in'
              WHEN EXISTS (SELECT 1 FROM core.feature_geom s WHERE s.feature_id = f.id AND s.role = 'site') THEN 'site'
              ELSE 'none' END AS link_mode,
         CASE WHEN fp.geom_id IS NOT NULL THEN fp.building_id ELSE li.to_feature END AS building_id,
         CASE WHEN fp.geom_id IS NULL THEN li.review_status END AS link_review
  FROM (SELECT 1) one
  LEFT JOIN LATERAL (
    SELECT fg.geom_id,
           (SELECT b.feature_id FROM core.feature_geom b
            JOIN core.feature_class bc ON bc.feature_id = b.feature_id AND bc.is_primary
                                       AND (bc.type_code = 'STR.BLD' OR bc.type_code LIKE 'STR.BLD.%')
            WHERE b.geom_id = fg.geom_id AND b.role = 'footprint' AND b.feature_id <> f.id
            ORDER BY b.feature_id LIMIT 1) AS building_id
    FROM core.feature_geom fg WHERE fg.feature_id = f.id AND fg.role = 'footprint'
    ORDER BY fg.geom_id LIMIT 1
  ) fp ON true
  LEFT JOIN LATERAL (
    SELECT r.to_feature, r.review_status FROM core.feature_relation r
    WHERE r.from_feature = f.id AND r.rel_type = 'located_in' AND r.valid_to IS NULL AND r.review_status <> 'rejected'
    ORDER BY r.id LIMIT 1
  ) li ON true
) lk ON true
LEFT JOIN LATERAL (
  SELECT r.to_feature AS part_of_id FROM core.feature_relation r
  WHERE r.from_feature = f.id AND r.rel_type = 'part_of' AND r.valid_to IS NULL
  ORDER BY r.id LIMIT 1
) po ON true
WHERE f.status <> 'merged';


CREATE OR REPLACE FUNCTION edit.trg_landmark() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
-- 呼叫端不能藉工作階段設定改變這些規則（審查 M1）：完整異動紀錄、計算代表點、來源記為人工
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  fid      bigint;
  v0       integer;
  changed  boolean := false;
  nm       text;
  et       date;
  etp      char(1);
  ptype    text;
  g        bigint;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'INSERT' THEN
    IF NEW.geom IS NULL THEN
      RAISE EXCEPTION '請在地圖上點選位置';
    END IF;
    PERFORM edit.check_status(COALESCE(NEW.status, 'active'), NULL);
    -- id 一律由資料庫給（不接受客戶端指定，否則序號之後會撞號；審查 M6）
    et := CASE WHEN edit.is_terminal(COALESCE(NEW.status, 'active')) THEN COALESCE(NEW.exist_to, core.today_tw()) ELSE NEW.exist_to END;
    INSERT INTO core.feature (name, status, exist_from, exist_from_prec, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'),
            NEW.exist_from, CASE WHEN NEW.exist_from IS NOT NULL THEN COALESCE(NEW.exist_from_prec, 'D') END,
            et,             CASE WHEN et IS NOT NULL THEN COALESCE(NEW.exist_to_prec, 'D') END)
    RETURNING id INTO fid;
    PERFORM set_config('fgis.edit_self', fid::text, true);
    PERFORM edit.set_classes(fid, NEW.type_code, NEW.extra_types);
    PERFORM edit.set_short_name(fid, NULL, NEW.short_name);
    PERFORM edit.set_anchor(fid, NEW.geom);
    PERFORM edit.set_site(fid, 'none', NEW.link_mode, NEW.site_geom);   -- 0046
    PERFORM edit.set_link(fid, 'none', NEW.link_mode, NULL, NEW.building_id);
    PERFORM edit.set_part_of(fid, NULL, NEW.part_of_id);
    IF edit.is_terminal(COALESCE(NEW.status, 'active')) THEN
      PERFORM edit.end_located_in(fid, et);
    END IF;
    NEW.id := fid;
    NEW.version := (SELECT version FROM core.feature WHERE id = fid);
    RETURN NEW;
  END IF;

  fid := OLD.id;
  PERFORM set_config('fgis.edit_self', fid::text, true);
  IF TG_OP = 'DELETE' THEN
    -- 刪除不刪資料：改為歇業。已不顯示的（歇業、規劃中…）不能再刪：要改狀態請用修改（審查 M-3）。
    -- 後端的刪除是以狀態更新送出、比對版本號；這條路給其他直接寫 view 的用途
    PERFORM edit.check_status('inactive', OLD.status);
    IF NOT edit.is_visible(OLD.status) THEN
      RAISE EXCEPTION '目前狀態是「%」，不能再刪除；要改狀態請用修改', (SELECT name_zh FROM ref.feature_status WHERE code = OLD.status);
    END IF;
    PERFORM edit.check_no_active_parts(fid);
    et := core.today_tw();
    UPDATE core.feature SET status = 'inactive', exist_to = COALESCE(exist_to, et),
                            exist_to_prec = CASE WHEN exist_to IS NULL THEN 'D' ELSE exist_to_prec END
    WHERE id = fid;
    PERFORM edit.end_located_in(fid, et);
    PERFORM edit.bump_face_sharers(fid);
    RETURN OLD;
  END IF;

  -- UPDATE
  PERFORM edit.check_version(fid, NEW.base_version);
  IF NEW.id IS DISTINCT FROM OLD.id THEN
    RAISE EXCEPTION 'id 不可修改';
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    PERFORM edit.check_status(NEW.status, OLD.status);
    IF edit.is_visible(OLD.status) AND NOT edit.is_visible(NEW.status) THEN
      PERFORM edit.check_no_active_parts(fid);
    END IF;
  END IF;
  SELECT version INTO v0 FROM core.feature WHERE id = fid;
  -- 名稱只在真的改了才寫（舊名有前後空白時，原樣送回不算改名；審查 M3）
  nm := CASE WHEN NEW.name IS DISTINCT FROM OLD.name THEN NULLIF(btrim(NEW.name), '') ELSE OLD.name END;
  et := NEW.exist_to;
  etp := CASE WHEN NEW.exist_to IS NULL THEN NULL
              ELSE COALESCE(NEW.exist_to_prec, CASE WHEN NEW.exist_to IS NOT DISTINCT FROM OLD.exist_to THEN OLD.exist_to_prec END, 'D') END;
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN
    et := COALESCE(et, core.today_tw());           -- 歇業、已消失：補結束日期（情境 4）
    etp := COALESCE(etp, 'D');
  ELSIF NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN
    et := NULL;                                     -- 重新營業：清掉結束日期
    etp := NULL;
  END IF;
  -- 圖徵本身的欄位一條 UPDATE 寫完（版本號只 +1）
  UPDATE core.feature
  SET name = nm,
      status = NEW.status,
      exist_from = NEW.exist_from,
      exist_from_prec = CASE WHEN NEW.exist_from IS NULL THEN NULL
                             ELSE COALESCE(NEW.exist_from_prec, CASE WHEN NEW.exist_from IS NOT DISTINCT FROM OLD.exist_from THEN OLD.exist_from_prec END, 'D') END,
      exist_to = et,
      exist_to_prec = etp
  WHERE id = fid;
  changed := edit.keep_old_name(fid, OLD.name, nm) OR changed;
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN
    PERFORM edit.end_located_in(fid, et);
  END IF;
  IF btrim(NEW.type_code) IS DISTINCT FROM OLD.type_code
     OR edit.norm_types(NEW.extra_types, NEW.type_code) IS DISTINCT FROM edit.norm_types(OLD.extra_types, OLD.type_code) THEN
    PERFORM edit.set_classes(fid, NEW.type_code, NEW.extra_types);
    changed := true;
  END IF;
  changed := edit.set_short_name(fid, OLD.short_name, NEW.short_name) OR changed;
  -- 先移動點再改關係：只有範圍面的地標改成坐落於時，要先有點才不會「沒有任何位置」
  IF edit.geom_moved(OLD.geom, NEW.geom) THEN
    PERFORM edit.set_anchor(fid, NEW.geom);
    changed := true;
  END IF;
  -- 0046：區塊先（拿掉區塊時要先有主點，set_link 最後檢查圖徵還有沒有位置）
  changed := edit.set_site(fid, OLD.link_mode, NEW.link_mode, NEW.site_geom) OR changed;
  changed := edit.set_link(fid, OLD.link_mode, NEW.link_mode, OLD.building_id, NEW.building_id) OR changed;
  changed := edit.set_part_of(fid, OLD.part_of_id, NEW.part_of_id) OR changed;
  -- 主分類不再是設施分區：「屬於」自動結束，它就是獨立地標（使用者決定；關係留著當歷史）
  IF NOT EXISTS (SELECT 1 FROM core.feature_class WHERE feature_id = fid AND is_primary AND type_code = 'LMK.PART') THEN
    UPDATE core.feature_relation SET valid_to = GREATEST(core.today_tw(), COALESCE(valid_from, core.today_tw()))
    WHERE from_feature = fid AND rel_type = 'part_of' AND valid_to IS NULL;
    changed := FOUND OR changed;
  END IF;
  -- 重新營業：它的範圍面可能已被別的地標使用
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN
    FOR g IN SELECT geom_id FROM core.feature_geom WHERE feature_id = fid AND role = 'footprint' LOOP
      PERFORM edit.check_face_free(fid, g);
    END LOOP;
  END IF;
  IF edit.is_visible(NEW.status) IS DISTINCT FROM edit.is_visible(OLD.status) THEN
    PERFORM edit.bump_face_sharers(fid);
  END IF;
  -- 儲存即確認自動配對的坐落於（使用者決定）
  changed := edit.confirm_link(fid) OR changed;
  -- 主分類不允許範圍面卻還連著建物（例如改為設施分區）：立即給看得懂的訊息，不等提交時的完整性檢查
  SELECT type_code INTO ptype FROM core.feature_class WHERE feature_id = fid AND is_primary;
  IF EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = fid AND role = 'footprint')
     AND NOT ('footprint' = ANY (COALESCE(core.type_allowed_roles(ptype), '{}'))) THEN
    RAISE EXCEPTION '「%」不能以建物為範圍：請先把與建物的關係改成「無」或「坐落於」（設施分區只需要點位）',
      (SELECT name_zh FROM core.feature_type WHERE code = ptype);
  END IF;
  -- 0046：同上，區塊（例如以區塊為範圍的學校改成設施分區）
  IF EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = fid AND role = 'site')
     AND NOT ('site' = ANY (COALESCE(core.type_allowed_roles(ptype), '{}'))) THEN
    RAISE EXCEPTION '「%」不能以區塊為範圍：請先把與建物的關係改成「無」或「坐落於」（設施分區只需要點位）',
      (SELECT name_zh FROM core.feature_type WHERE code = ptype);
  END IF;
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;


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
CREATE OR REPLACE FUNCTION edit.options() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object(
    'types', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code,
                'allowsFootprint', 'footprint' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),
                'allowsSite', 'site' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')),   -- 0046
                'selectable', t.state = 'active', 'sort', t.sort_order)
              ORDER BY t.code)
              FROM core.feature_type t WHERE t.state IN ('active', 'sorting') AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')),
    -- 房屋型態（0033：是分類；編輯頁的選單）。代碼是臺中市建物資料的房屋型態碼，對照在 TC_BLD_B1B
    'houseTypes', (SELECT jsonb_agg(jsonb_build_object('code', m.external_code, 'name', t.name_zh, 'typeCode', t.code) ORDER BY m.external_code)
                   FROM core.feature_type_mapping m JOIN core.feature_type t ON t.code = m.feature_type_code
                   WHERE m.scheme_code = 'TC_BLD_B1B' AND t.state = 'active'),
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code <> 'merged'),
    'settings', (SELECT jsonb_object_agg(a.key, jsonb_build_object(
                   'value', a.value, 'min', a.min_value, 'max', a.max_value, 'unit', a.unit, 'personal', a.scope = 'personal'))
                 FROM core.app_setting a WHERE a.key LIKE 'edit.%')
  )
$$;


-- ============================================================
-- 6. 權限：同其他 edit view 給後端四種權限，新增、刪除由觸發器擋下並說明要在地標那邊做（沒有權限時只會看到 permission denied）；
--    新函式不給 PUBLIC（schema 的預設權限收不回，踩過的坑第四節）
-- ============================================================
GRANT SELECT, INSERT, UPDATE, DELETE ON edit.site TO fgis_app;
REVOKE ALL ON FUNCTION edit.check_area(geometry, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.set_site_shape(bigint, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.set_site(bigint, text, text, geometry) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.trg_site() FROM PUBLIC;
