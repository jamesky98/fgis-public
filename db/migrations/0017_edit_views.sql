-- 0017 可編輯 view 與 INSTEAD OF 觸發器（決策紀錄第 9、17 條；編輯情境說明 1～5、7）
--
-- 寫入路徑（決策第 17 條修訂，使用者決定）：編輯頁 → 後端 /api/edit/（編輯者以上）→ 以 fgis_app 寫入 edit.landmark、edit.building。
-- 後端在交易內 set_config('fgis.user', 帳號, true)：異動紀錄、updated_by 記到登入的編輯者。GeoServer、Martin 唯讀。
-- 一次儲存由觸發器拆進各表，在同一個交易內完成；任何一步失敗整筆不存（決策第 9 條）。
-- 觸發器以擁有者身分執行（SECURITY DEFINER），fgis_app 只能寫這兩個 view、碰不到 core 的表。
--
-- 規則（每一條都有冒煙測試與改壞開關，db/tests/core_smoke.sql 第 92 項起）：
--   - 必須有操作者（fgis.user）：沒有就拒絕，不記成資料庫帳號。
--   - 版本號：更新時 base_version 必填「編輯前讀到的版本號」，沒填或不符就拒絕（view 讀出永遠是 NULL，不會被「原樣送回」騙過）。
--   - 一筆的任何部分（名稱、分類、關聯、位置）有變動，圖徵的版本號 +1，而且一次儲存只 +1。
--   - 刪除不刪資料：地標改為歇業、建物改為已消失，填結束日期，結束「坐落於」（決策第 4 條、情境 4）。
--     只有歇業、已消失算「結束」；改成規劃中、興建中、不明不填結束日期。重新營業時清掉結束日期。
--   - 建物標成已消失時，還有營業中的地標坐落於它或以它為範圍，就擋下並列出（使用者決定）。
--   - 改名把舊名存成歷史名稱（情境 1）。
--   - 同一個建物面只能當一個營業中地標的範圍（與 core.v_landmark_face、pub.building 同一個規則）；重新營業時也檢查。
--   - 設施分區不能以建物為範圍（0010、情境 7）；只有設施分區能設所屬主體，主體不能是設施分區（不會循環）。
--   - 匯入時自動配對、待確認的「坐落於」：編輯者儲存這一筆就視為確認；被否決的配對不算坐落於（使用者決定）。
--   - 位置、形狀與原值相差 1 mm 以內不算變動（經緯度往返的誤差，決策第 1 條）。
--   - 「今天」以臺灣時區取（CLAUDE.md 第六節）。
-- 合併（情境 6）不經過 view：後端呼叫 edit.merge_landmarks（第 5 節）；合併時記一筆 core.merge_record，
-- 解除合併（情境 8，使用者決定第一輪就做）依這筆紀錄把搬過去的東西搬回來（edit.unmerge_landmarks）。
-- 設施分區（情境 7）：主分類改離設施分區時自動結束「屬於」；主體要歇業時底下還有使用中的設施分區就擋下並列出，
-- 編輯者也可以選「全部一起歇業」（edit.close_with_parts；使用者決定）。
--
-- 審查（2026-10-09，db-migration-reviewer）後的修正已併入：view 不呼叫查詢者身分的函式（H1）、ON CONFLICT 寫明欄位（H2）、
-- 觸發器固定 fgis.change_log／defer_village／source（M1）、狀態轉換（M2）、版本號一次只 +1 與名稱沒改不寫（M3）、
-- 地標點直接輸出 rep_point（M4）、範圍面加鎖（M7）、改讀 v_landmark_face（M8）、新增時不接受客戶端指定 id（M6）。
-- 第二輪審查（同日）：別的圖徵造成的變動也讓這一筆版本號 +1（H-1：否則拿舊畫面整筆送回會把別人的修改改回去）、
-- 被否決的配對重選同一棟會恢復（M-1）、只有範圍面的地標改關係時以原代表點建主點（M-2）、
-- 刪除改由後端以狀態更新送出並比對版本號、已不顯示的不能再刪（M-3）、不能連到不顯示的建物或主體（M-4）、
-- 鎖改用 FOR NO KEY UPDATE（L-4）、去掉高程（L-6）、函式固定 fgis.bump_feature（L-7）、合併的細節（L-2）。

SET LOCAL fgis.source = 'seed:0017';
SET LOCAL fgis.reason = '0017 可編輯 view（決策紀錄第 9、17 條）';

-- ============================================================
-- 1. 核心觸發器的兩處調整
-- ============================================================
-- 版本號：一筆的其他部分變動時也要 +1。core.trg_touch 的「實質變動」只看 core.feature 那一列；
-- edit 觸發器改了分類、關聯、位置時，以 fgis.bump_feature＝該圖徵 id 要求遞增（只對那一個 id 有效）
CREATE OR REPLACE FUNCTION core.trg_touch() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_TABLE_NAME = 'feature' AND COALESCE(current_setting('fgis.village_refresh', true), '') <> 'on' THEN
    IF TG_OP = 'INSERT' THEN
      NEW.village_code := NULL;
      NEW.rep_point    := NULL;
    ELSIF NEW.village_code IS DISTINCT FROM OLD.village_code THEN
      RAISE EXCEPTION 'village_code 由系統依幾何計算，不可手動修改（圖徵 %）', NEW.id;
    ELSIF NEW.rep_point IS DISTINCT FROM OLD.rep_point THEN
      RAISE EXCEPTION 'rep_point 由系統依幾何計算，不可手動修改（圖徵 %）', NEW.id;
    END IF;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.created_at := now();
    NEW.created_by := core.current_actor();
    NEW.updated_at := NEW.created_at;
    NEW.updated_by := NEW.created_by;
    NEW.version    := 1;
  ELSE
    NEW.created_at := OLD.created_at;
    NEW.created_by := OLD.created_by;
    IF core.row_payload(to_jsonb(NEW)) IS DISTINCT FROM core.row_payload(to_jsonb(OLD))
       OR (TG_TABLE_NAME = 'feature' AND current_setting('fgis.bump_feature', true) = NEW.id::text) THEN
      NEW.updated_at := now();
      NEW.updated_by := core.current_actor();
      NEW.version    := OLD.version + 1;
    ELSE
      -- 只有衍生欄位變動：不算使用者修改，不動版本號，避免編輯者被誤判並發衝突
      NEW.updated_at := OLD.updated_at;
      NEW.updated_by := OLD.updated_by;
      NEW.version    := OLD.version;
    END IF;
  END IF;
  RETURN NEW;
END
$$;

-- 完整性檢查（0004、0010）延到交易結束才執行，那時的身分是送出交易的角色（fgis_app），它讀不到 core 的表，
-- 提交時會 permission denied。檢查只讀不寫，改以擁有者身分執行（之後的合併也一樣受益）
ALTER FUNCTION core.trg_feature_integrity() SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp;

-- ============================================================
-- 2. 共用小函式（只在 edit 觸發器內以擁有者身分呼叫）
-- ============================================================
CREATE SCHEMA IF NOT EXISTS edit;
REVOKE ALL ON SCHEMA edit FROM PUBLIC;

-- 臺灣的「今天」（容器時區通常是 UTC，台灣 00:00～08:00 會少一天）。參數讓測試能用固定時間
CREATE OR REPLACE FUNCTION core.today_tw(p_at timestamptz DEFAULT now()) RETURNS date
LANGUAGE sql STABLE AS $$ SELECT (p_at AT TIME ZONE 'Asia/Taipei')::date $$;

CREATE OR REPLACE FUNCTION core.is_building(p_id bigint) RETURNS boolean
LANGUAGE sql STABLE AS $$
  SELECT EXISTS (SELECT 1 FROM core.feature_class
                 WHERE feature_id = p_id AND is_primary AND (type_code = 'STR.BLD' OR type_code LIKE 'STR.BLD.%'))
$$;

-- 與 core.v_visible_feature.is_landmark 同一個定義（主分類在 LMK 之下）
CREATE OR REPLACE FUNCTION core.is_landmark(p_id bigint) RETURNS boolean
LANGUAGE sql STABLE AS $$
  SELECT EXISTS (SELECT 1 FROM core.feature_class
                 WHERE feature_id = p_id AND is_primary AND (type_code = 'LMK' OR type_code LIKE 'LMK.%'))
$$;

CREATE OR REPLACE FUNCTION core.building_footprint(p_building bigint) RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT geom_id FROM core.feature_geom WHERE feature_id = p_building AND role = 'footprint' ORDER BY geom_id LIMIT 1
$$;

CREATE OR REPLACE FUNCTION edit.require_actor() RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF NULLIF(current_setting('fgis.user', true), '') IS NULL THEN
    RAISE EXCEPTION '缺少操作者（fgis.user）：編輯必須以登入的編輯者身分送出';
  END IF;
END
$$;

-- 「結束」的狀態：填結束日期、結束坐落於。其他不顯示的狀態（規劃中、興建中、不明）不算結束
CREATE OR REPLACE FUNCTION edit.is_terminal(p_status text) RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$ SELECT p_status IN ('inactive', 'demolished') $$;

CREATE OR REPLACE FUNCTION edit.is_visible(p_status text) RETURNS boolean
LANGUAGE sql STABLE AS $$ SELECT COALESCE((SELECT is_visible FROM ref.feature_status WHERE code = p_status), false) $$;

CREATE OR REPLACE FUNCTION edit.check_status(p_new text, p_old text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF p_old = 'merged' THEN
    RAISE EXCEPTION '已合併的圖徵不能再修改';
  END IF;
  IF p_new = 'merged' THEN
    RAISE EXCEPTION '「已合併」只能經由合併功能設定';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM ref.feature_status WHERE code = p_new) THEN
    RAISE EXCEPTION '狀態不存在：%', p_new;
  END IF;
END
$$;

-- 一筆的其他部分變動時，讓圖徵版本號 +1（見第 1 節）。
-- 正在儲存的這一筆（fgis.edit_self）不在過程中逐次 +1，由觸發器最後統一判斷（一次儲存只 +1）；p_self＝那次統一的 +1
CREATE OR REPLACE FUNCTION edit.bump_version(p_id bigint, p_self boolean DEFAULT false) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF NOT p_self AND p_id::text = current_setting('fgis.edit_self', true) THEN
    RETURN;
  END IF;
  PERFORM set_config('fgis.bump_feature', p_id::text, true);
  UPDATE core.feature SET updated_at = now() WHERE id = p_id;
  PERFORM set_config('fgis.bump_feature', '', true);
END
$$;

-- 別的圖徵在 view 裡的值由這個幾何決定（建物的「以這棟為範圍的地標」、地標的代表點）：一起讓版本號 +1，
-- 拿舊畫面整筆送回時才會被版本號擋下，不會安靜地把別人的修改改回去（審查 H-1）。依 id 順序上鎖，避免死結
CREATE OR REPLACE FUNCTION edit.bump_sharers(p_geom bigint, p_except bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE x bigint;
BEGIN
  FOR x IN SELECT DISTINCT feature_id FROM core.feature_geom WHERE geom_id = p_geom AND feature_id <> p_except ORDER BY 1 LOOP
    PERFORM edit.bump_version(x);
  END LOOP;
END
$$;

CREATE OR REPLACE FUNCTION edit.check_version(p_id bigint, p_base integer) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE v integer;
BEGIN
  IF p_base IS NULL THEN
    RAISE EXCEPTION '缺少 base_version（編輯前讀到的版本號）；請重新載入後再編輯';
  END IF;
  SELECT version INTO v FROM core.feature WHERE id = p_id FOR NO KEY UPDATE;
  IF v IS DISTINCT FROM p_base THEN
    RAISE EXCEPTION '這筆資料已被其他人修改（目前版本 %，你編輯的是版本 %），請重新載入後再編輯', v, p_base;
  END IF;
END
$$;

-- 幾何統一成 3826（SRID 為 0 視為 3826；經緯度由後端標成 4326）
CREATE OR REPLACE FUNCTION edit.to_3826(g geometry) RETURNS geometry
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN g IS NULL THEN NULL
              WHEN ST_SRID(g) = 0 THEN ST_SetSRID(ST_Force2D(g), 3826)
              WHEN ST_SRID(g) = 3826 THEN ST_Force2D(g)
              ELSE ST_Transform(ST_Force2D(g), 3826) END
$$;

-- 位置或形狀是否真的動了：相差 1 mm 以內不算（經緯度往返的誤差，決策第 1 條）
CREATE OR REPLACE FUNCTION edit.geom_moved(a geometry, b geometry) RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN a IS NULL AND b IS NULL THEN false
              WHEN a IS NULL OR b IS NULL THEN true
              ELSE ST_HausdorffDistance(edit.to_3826(a), edit.to_3826(b)) > 0.001 END
$$;

-- 次要分類的標準寫法：去空白、去重複、排序（只換順序不算修改）
CREATE OR REPLACE FUNCTION edit.norm_types(p text, p_exclude text DEFAULT NULL) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT string_agg(DISTINCT btrim(x), ',' ORDER BY btrim(x))
  FROM unnest(string_to_array(COALESCE(p, ''), ',')) x
  WHERE btrim(x) <> '' AND btrim(x) IS DISTINCT FROM btrim(p_exclude)
$$;

-- 改名：舊名存成歷史名稱
CREATE OR REPLACE FUNCTION edit.keep_old_name(p_id bigint, p_old text, p_new text) RETURNS boolean
LANGUAGE plpgsql AS $$
BEGIN
  IF p_new IS NOT DISTINCT FROM p_old THEN
    RETURN false;
  END IF;
  IF p_old IS NOT NULL THEN
    INSERT INTO core.feature_name (feature_id, name, name_type, valid_to) VALUES (p_id, p_old, 'historical', core.today_tw());
  END IF;
  RETURN true;
END
$$;

-- 簡稱：舊的結束、新的開始
CREATE OR REPLACE FUNCTION edit.set_short_name(p_id bigint, p_old text, p_new text) RETURNS boolean
LANGUAGE plpgsql AS $$
BEGIN
  -- 先比原值（舊簡稱前後有空白時，原樣送回不算修改），有變才修剪
  IF p_new IS NOT DISTINCT FROM p_old THEN
    RETURN false;
  END IF;
  p_new := NULLIF(btrim(p_new), '');
  IF p_new IS NOT DISTINCT FROM p_old THEN
    RETURN false;
  END IF;
  UPDATE core.feature_name SET valid_to = core.today_tw()
  WHERE feature_id = p_id AND name_type = 'short' AND valid_to IS NULL;
  IF p_new IS NOT NULL THEN
    INSERT INTO core.feature_name (feature_id, name, name_type) VALUES (p_id, p_new, 'short');
  END IF;
  RETURN true;
END
$$;

-- 分類：主分類一個（地標類）、次要分類以逗號分隔
CREATE OR REPLACE FUNCTION edit.set_classes(p_id bigint, p_primary text, p_extra text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  extra text[];
  bad   text;
BEGIN
  p_primary := NULLIF(btrim(p_primary), '');
  IF p_primary IS NULL THEN
    RAISE EXCEPTION '請選擇主分類';
  END IF;
  IF NOT (p_primary = 'LMK' OR p_primary LIKE 'LMK.%') THEN
    RAISE EXCEPTION '地標的主分類必須是地標類（收到 %）', p_primary;
  END IF;
  extra := COALESCE(string_to_array(edit.norm_types(p_extra, p_primary), ','), '{}');
  SELECT string_agg(c, '、') INTO bad FROM unnest(extra || p_primary) c
  WHERE NOT EXISTS (SELECT 1 FROM core.feature_type t WHERE t.code = c);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '分類代碼不存在：%', bad;
  END IF;
  DELETE FROM core.feature_class WHERE feature_id = p_id AND type_code <> p_primary AND NOT (type_code = ANY (extra));
  UPDATE core.feature_class SET is_primary = false WHERE feature_id = p_id AND is_primary AND type_code <> p_primary;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (p_id, p_primary, true)
  ON CONFLICT (feature_id, type_code) DO UPDATE SET is_primary = true WHERE NOT core.feature_class.is_primary;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary)
  SELECT p_id, c, false FROM unnest(extra) c
  ON CONFLICT (feature_id, type_code) DO NOTHING;
END
$$;

-- 這個建物面能不能當 p_landmark 的範圍：不能已是別的營業中地標的範圍（core.v_landmark_face，與 pub.building 同一個規則）。
-- 先鎖住這個面：兩個交易同時把不同地標連上同一個面時，第二個會等第一個提交再檢查
CREATE OR REPLACE FUNCTION edit.check_face_free(p_landmark bigint, p_geom bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE other text;
BEGIN
  PERFORM 1 FROM core.geom WHERE id = p_geom FOR NO KEY UPDATE;
  SELECT COALESCE(f.name, '#' || f.id) INTO other
  FROM core.v_landmark_face lf JOIN core.feature f ON f.id = lf.feature_id
  WHERE lf.geom_id = p_geom AND lf.role = 'footprint' AND lf.feature_id <> p_landmark
  ORDER BY lf.feature_id LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '這棟建物已是「%」的範圍（同一個建物面不能當兩個營業中地標的範圍）', other;
  END IF;
END
$$;

-- 地標以某建物面為範圍：主分類要允許範圍面（設施分區不行），面不能已被別的營業中地標使用
CREATE OR REPLACE FUNCTION edit.link_footprint(p_landmark bigint, p_geom bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  tname text;
  ptype text;
BEGIN
  SELECT t.name_zh, fc.type_code INTO tname, ptype
  FROM core.feature_class fc JOIN core.feature_type t ON t.code = fc.type_code
  WHERE fc.feature_id = p_landmark AND fc.is_primary;
  IF NOT ('footprint' = ANY (COALESCE(core.type_allowed_roles(ptype), '{}'))) THEN
    RAISE EXCEPTION '「%」不能以建物為範圍（設施分區只需要點位；主體已經以這棟建物為範圍）', tname;
  END IF;
  IF edit.is_visible((SELECT status FROM core.feature WHERE id = p_landmark)) THEN
    PERFORM edit.check_face_free(p_landmark, p_geom);
  END IF;
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (p_landmark, p_geom, 'footprint')
  ON CONFLICT (feature_id, geom_id) DO NOTHING;
  PERFORM edit.bump_sharers(p_geom, p_landmark);   -- 建物的「以這棟為範圍的地標」變了（H-1）
END
$$;

-- 圖徵至少要有一個幾何，否則地圖上看不到（代表點為 NULL）
CREATE OR REPLACE FUNCTION edit.check_has_geom(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id) THEN
    RAISE EXCEPTION '這樣改之後「%」沒有任何位置（地圖上會看不到），請先給它一個點',
      (SELECT COALESCE(name, '#' || id) FROM core.feature WHERE id = p_id);
  END IF;
END
$$;

-- 結束坐落於
CREATE OR REPLACE FUNCTION edit.end_located_in(p_id bigint, p_date date) RETURNS void
LANGUAGE sql AS $$
  UPDATE core.feature_relation SET valid_to = GREATEST(p_date, COALESCE(valid_from, p_date))
  WHERE from_feature = p_id AND rel_type = 'located_in' AND valid_to IS NULL
$$;

-- 地標與建物的關係：none（無）／located_in（坐落於）／footprint（範圍：專用整棟）。區塊（site）不在這裡改
CREATE OR REPLACE FUNCTION edit.set_link(p_id bigint, p_old_mode text, p_new_mode text, p_old_bid bigint, p_new_bid bigint)
RETURNS boolean
LANGUAGE plpgsql AS $$
DECLARE
  nfp integer;
  g   bigint;
BEGIN
  p_new_mode := COALESCE(NULLIF(btrim(p_new_mode), ''), 'none');
  IF p_new_mode = 'none' THEN
    p_new_bid := NULL;   -- 沒有關係時建物 id 沒有意義
  END IF;
  IF p_new_mode IS NOT DISTINCT FROM p_old_mode AND p_new_bid IS NOT DISTINCT FROM p_old_bid THEN
    RETURN false;
  END IF;
  IF p_new_mode NOT IN ('none', 'located_in', 'footprint', 'site') THEN
    RAISE EXCEPTION '與建物的關係只能是 none、located_in、footprint（收到 %）', p_new_mode;
  END IF;
  IF p_old_mode = 'site' OR p_new_mode = 'site' THEN
    RAISE EXCEPTION '以區塊為範圍的地標，與建物的關係不能在這裡修改';
  END IF;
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

-- 自動配對、待確認的坐落於：編輯者儲存這一筆就視為確認（使用者決定）
CREATE OR REPLACE FUNCTION edit.confirm_link(p_id bigint) RETURNS boolean
LANGUAGE plpgsql AS $$
BEGIN
  UPDATE core.feature_relation SET review_status = 'confirmed'
  WHERE from_feature = p_id AND rel_type = 'located_in' AND valid_to IS NULL AND review_status IN ('auto', 'pending');
  RETURN FOUND;
END
$$;

-- 所屬主體（設施分區，情境 7）：只有設施分區能設；主體是另一個不是設施分區的地標（不會循環）
CREATE OR REPLACE FUNCTION edit.set_part_of(p_id bigint, p_old bigint, p_new bigint) RETURNS boolean
LANGUAGE plpgsql AS $$
BEGIN
  IF p_new IS NOT DISTINCT FROM p_old THEN
    RETURN false;
  END IF;
  IF p_new IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM core.feature_class WHERE feature_id = p_id AND is_primary AND type_code = 'LMK.PART') THEN
      RAISE EXCEPTION '只有「設施分區」能設定所屬主體';
    END IF;
    IF p_new = p_id OR NOT core.is_landmark(p_new)
       OR NOT edit.is_visible((SELECT status FROM core.feature WHERE id = p_new FOR NO KEY UPDATE))   -- 與主體歇業排隊
       OR EXISTS (SELECT 1 FROM core.feature_class WHERE feature_id = p_new AND is_primary AND type_code = 'LMK.PART') THEN
      RAISE EXCEPTION '所屬主體必須是另一個使用中、不是設施分區的地標（收到 %）', p_new;
    END IF;
  END IF;
  UPDATE core.feature_relation SET valid_to = GREATEST(core.today_tw(), COALESCE(valid_from, core.today_tw()))
  WHERE from_feature = p_id AND rel_type = 'part_of' AND valid_to IS NULL;
  IF p_new IS NOT NULL THEN
    INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
    VALUES (p_id, p_new, 'part_of', core.today_tw(), 'confirmed');
  END IF;
  RETURN true;
END
$$;

-- 主點：只有一個圖徵用的點直接移動；與別的圖徵共用時另建一個點，不連帶移動別人。建置方式記為人工數化
CREATE OR REPLACE FUNCTION edit.set_anchor(p_id bigint, p_geom geometry) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  gid bigint;
  ng  bigint;
BEGIN
  p_geom := edit.to_3826(p_geom);
  IF p_geom IS NULL OR GeometryType(p_geom) <> 'POINT' THEN
    RAISE EXCEPTION '地標的位置必須是一個點';
  END IF;
  SELECT geom_id INTO gid FROM core.feature_geom WHERE feature_id = p_id AND role = 'anchor' ORDER BY geom_id LIMIT 1;
  IF gid IS NOT NULL AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE geom_id = gid AND feature_id <> p_id) THEN
    UPDATE core.geom SET geom = p_geom, method_code = 'manual_digitize' WHERE id = gid;
    RETURN;
  END IF;
  INSERT INTO core.geom (geom, method_code) VALUES (p_geom, 'manual_digitize') RETURNING id INTO ng;
  IF gid IS NULL THEN
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (p_id, ng, 'anchor');
  ELSE
    UPDATE core.feature_geom SET geom_id = ng WHERE feature_id = p_id AND geom_id = gid AND role = 'anchor';
  END IF;
END
$$;

-- 地標顯示／不顯示改變時，它的範圍面在建物那邊的「以這棟為範圍的地標」跟著變（H-1）
CREATE OR REPLACE FUNCTION edit.bump_face_sharers(p_landmark bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE g bigint;
BEGIN
  FOR g IN SELECT geom_id FROM core.feature_geom WHERE feature_id = p_landmark AND role = 'footprint' ORDER BY 1 LOOP
    PERFORM edit.bump_sharers(g, p_landmark);
  END LOOP;
END
$$;

-- 地標要變成不顯示（歇業等）時，底下還有使用中的設施分區：擋下並列出，由編輯者逐筆處理（使用者決定）
CREATE OR REPLACE FUNCTION edit.check_no_active_parts(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE names text;
BEGIN
  PERFORM 1 FROM core.feature WHERE id = p_id FOR NO KEY UPDATE;   -- 與「設為屬於它」排隊
  SELECT string_agg(COALESCE(vf.name, '#' || vf.id), '、' ORDER BY vf.id) INTO names
  FROM core.feature_relation r JOIN core.v_visible_feature vf ON vf.id = r.from_feature
  WHERE r.to_feature = p_id AND r.rel_type = 'part_of' AND r.valid_to IS NULL;
  IF names IS NOT NULL THEN
    RAISE EXCEPTION '底下還有使用中的設施分區，請先處理（歇業，或改成獨立地標）：%', names;
  END IF;
END
$$;

-- 建物要結束（已消失）時，還有營業中的地標坐落於它或以它為範圍：擋下並列出（使用者決定）
CREATE OR REPLACE FUNCTION edit.check_building_free(p_building bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE names text;
BEGIN
  PERFORM 1 FROM core.feature WHERE id = p_building FOR NO KEY UPDATE;   -- 與「連上這棟」排隊（審查 L-3）
  SELECT string_agg(DISTINCT COALESCE(vf.name, '#' || vf.id), '、') INTO names
  FROM core.v_visible_feature vf
  WHERE vf.is_landmark AND vf.id <> p_building
    AND (EXISTS (SELECT 1 FROM core.feature_relation r
                 WHERE r.from_feature = vf.id AND r.to_feature = p_building AND r.rel_type = 'located_in'
                   AND r.valid_to IS NULL AND r.review_status <> 'rejected')
         OR EXISTS (SELECT 1 FROM core.v_landmark_face lf
                    WHERE lf.feature_id = vf.id AND lf.role = 'footprint' AND lf.geom_id = core.building_footprint(p_building)));
  IF names IS NOT NULL THEN
    RAISE EXCEPTION '這棟建物還有營業中的地標，請先處理（歇業或改到別棟）：%', names;
  END IF;
END
$$;

-- ============================================================
-- 3. edit.landmark：地標（點）。已合併的不列出（它已經是另一筆的一部分）
--    view 以擁有者權限讀表；不在 view 裡呼叫函式（函式以查詢者 fgis_app 身分執行，讀不到 core；審查 H1）
-- ============================================================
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
  f.rep_point   AS geom                           -- 代表點＝有主點時就是主點（core.feature_rep_point 的優先序）；用得到空間索引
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
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS t10_edit ON edit.landmark;
CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.landmark
  FOR EACH ROW EXECUTE FUNCTION edit.trg_landmark();

-- ============================================================
-- 4. edit.building：建物形狀（面）。形狀可能與專用整棟的地標共用（情境 2）
-- ============================================================
CREATE OR REPLACE VIEW edit.building AS
SELECT
  f.id,
  f.name,
  f.attrs ->> 'house_type'                       AS house_type,
  f.attrs ->> 'structure'                        AS structure,
  CASE WHEN jsonb_typeof(f.attrs -> 'floors_above') = 'number'
       THEN round((f.attrs ->> 'floors_above')::numeric)::int END AS floors_above,
  (lb.feature_id IS NOT NULL)                    AS is_landmark_building,
  f.status,
  fo.footprint_of,                                -- 以這棟建物為範圍的營業中地標（可修改：連上／拿掉）
  sh.shared_by,                                   -- 共用這個形狀的其他圖徵（只讀；改形狀前提示）
  f.version,
  NULL::integer                                  AS base_version,   -- 更新時必填：編輯前讀到的版本號
  f.updated_at,
  f.updated_by,
  g.geom
FROM core.feature f
JOIN core.feature_class pc ON pc.feature_id = f.id AND pc.is_primary AND (pc.type_code = 'STR.BLD' OR pc.type_code LIKE 'STR.BLD.%')
JOIN core.feature_geom fg ON fg.feature_id = f.id AND fg.role = 'footprint'
JOIN core.geom g ON g.id = fg.geom_id
LEFT JOIN core.feature_class lb ON lb.feature_id = f.id AND lb.type_code = 'LMK.BLDG' AND NOT lb.is_primary
LEFT JOIN LATERAL (
  SELECT lf.feature_id AS footprint_of FROM core.v_landmark_face lf
  WHERE lf.geom_id = g.id AND lf.role = 'footprint' AND lf.feature_id <> f.id
  ORDER BY lf.feature_id LIMIT 1
) fo ON true
LEFT JOIN LATERAL (
  SELECT string_agg(COALESCE(x.name, '#' || x.id), '、' ORDER BY x.id) AS shared_by
  FROM core.feature_geom o JOIN core.feature x ON x.id = o.feature_id
  WHERE o.geom_id = g.id AND o.feature_id <> f.id
) sh ON true
WHERE f.status <> 'merged';

CREATE OR REPLACE FUNCTION edit.trg_building() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  fid     bigint;
  gid     bigint;
  v0      integer;
  changed boolean := false;
  nm      text;
  ng      geometry;
  rm      text[] := '{}';
  patch   jsonb := '{}';
  et      date;
BEGIN
  PERFORM edit.require_actor();
  IF TG_OP = 'INSERT' THEN
    ng := edit.to_3826(NEW.geom);
    IF ng IS NULL OR GeometryType(ng) NOT IN ('POLYGON', 'MULTIPOLYGON') THEN
      RAISE EXCEPTION '請在地圖上畫出建物的形狀（面）';
    END IF;
    IF NOT ST_IsValid(ng) THEN
      RAISE EXCEPTION '形狀無效：%（請修正後再存）', ST_IsValidReason(ng);
    END IF;
    PERFORM edit.check_status(COALESCE(NEW.status, 'active'), NULL);
    et := CASE WHEN edit.is_terminal(COALESCE(NEW.status, 'active')) THEN core.today_tw() END;
    INSERT INTO core.feature (name, status, attrs, exist_to, exist_to_prec)
    VALUES (NULLIF(btrim(NEW.name), ''), COALESCE(NEW.status, 'active'),
            jsonb_strip_nulls(jsonb_build_object('house_type', NULLIF(btrim(NEW.house_type), ''),
                                                 'structure', NULLIF(btrim(NEW.structure), ''),
                                                 'floors_above', NEW.floors_above)),
            et, CASE WHEN et IS NOT NULL THEN 'D' END)
    RETURNING id INTO fid;
    PERFORM set_config('fgis.edit_self', fid::text, true);
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (fid, 'STR.BLD', true);
    IF NEW.is_landmark_building THEN
      INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (fid, 'LMK.BLDG', false);
    END IF;
    INSERT INTO core.geom (geom, method_code) VALUES (ng, 'manual_digitize') RETURNING id INTO gid;
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (fid, gid, 'footprint');
    IF NEW.footprint_of IS NOT NULL THEN
      IF NOT core.is_landmark(NEW.footprint_of) THEN
        RAISE EXCEPTION '以這棟建物為範圍的必須是地標（收到 %）', NEW.footprint_of;
      END IF;
      PERFORM edit.link_footprint(NEW.footprint_of, gid);
      PERFORM edit.bump_version(NEW.footprint_of);   -- 地標的「與建物的關係」變了（H-1）
    END IF;
    NEW.id := fid;
    NEW.version := (SELECT version FROM core.feature WHERE id = fid);
    RETURN NEW;
  END IF;

  fid := OLD.id;
  PERFORM set_config('fgis.edit_self', fid::text, true);
  IF TG_OP = 'DELETE' THEN
    -- 刪除不刪資料：改為已消失；還有營業中的地標在裡面就擋下；已不顯示的不能再刪（審查 M-3）
    PERFORM edit.check_status('demolished', OLD.status);
    IF NOT edit.is_visible(OLD.status) THEN
      RAISE EXCEPTION '目前狀態是「%」，不能再刪除；要改狀態請用修改', (SELECT name_zh FROM ref.feature_status WHERE code = OLD.status);
    END IF;
    PERFORM edit.check_building_free(fid);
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
  gid := core.building_footprint(fid);
  nm := CASE WHEN NEW.name IS DISTINCT FROM OLD.name THEN NULLIF(btrim(NEW.name), '') ELSE OLD.name END;
  IF NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN
    PERFORM edit.check_building_free(fid);
  END IF;
  -- 屬性：只動改了的鍵，與名稱、狀態在同一條 UPDATE 內合併（版本號只 +1；不讀出整份再寫回，CLAUDE.md 第二節）
  IF NEW.house_type IS DISTINCT FROM OLD.house_type THEN
    IF NULLIF(btrim(NEW.house_type), '') IS NULL THEN rm := rm || 'house_type'::text;
    ELSE patch := patch || jsonb_build_object('house_type', btrim(NEW.house_type)); END IF;
  END IF;
  IF NEW.structure IS DISTINCT FROM OLD.structure THEN
    IF NULLIF(btrim(NEW.structure), '') IS NULL THEN rm := rm || 'structure'::text;
    ELSE patch := patch || jsonb_build_object('structure', btrim(NEW.structure)); END IF;
  END IF;
  IF NEW.floors_above IS DISTINCT FROM OLD.floors_above THEN
    IF NEW.floors_above IS NULL THEN rm := rm || 'floors_above'::text;
    ELSE patch := patch || jsonb_build_object('floors_above', NEW.floors_above); END IF;
  END IF;
  UPDATE core.feature
  SET name = nm,
      status = NEW.status,
      attrs = (attrs - rm) || patch,
      exist_to = CASE WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN COALESCE(exist_to, core.today_tw())
                      WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN NULL
                      ELSE exist_to END,
      exist_to_prec = CASE WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_terminal(NEW.status) THEN COALESCE(exist_to_prec, 'D')
                           WHEN NEW.status IS DISTINCT FROM OLD.status AND edit.is_visible(NEW.status) AND NOT edit.is_visible(OLD.status) THEN NULL
                           ELSE exist_to_prec END
  WHERE id = fid;
  changed := edit.keep_old_name(fid, OLD.name, nm) OR changed;
  -- 地標性建物（決策第 10 條）
  IF NEW.is_landmark_building IS DISTINCT FROM OLD.is_landmark_building THEN
    IF NEW.is_landmark_building THEN
      INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (fid, 'LMK.BLDG', false)
      ON CONFLICT (feature_id, type_code) DO NOTHING;
    ELSE
      DELETE FROM core.feature_class WHERE feature_id = fid AND type_code = 'LMK.BLDG' AND NOT is_primary;
    END IF;
    changed := true;
  END IF;
  -- 以這棟建物為範圍的地標（情境 5、7：多棟建物的主體逐棟連上）
  IF NEW.footprint_of IS DISTINCT FROM OLD.footprint_of THEN
    IF OLD.footprint_of IS NOT NULL THEN
      DELETE FROM core.feature_geom WHERE feature_id = OLD.footprint_of AND geom_id = gid AND role = 'footprint';
      PERFORM edit.check_has_geom(OLD.footprint_of);
      PERFORM edit.bump_version(OLD.footprint_of);
    END IF;
    IF NEW.footprint_of IS NOT NULL THEN
      IF NOT core.is_landmark(NEW.footprint_of) THEN
        RAISE EXCEPTION '以這棟建物為範圍的必須是地標（收到 %）', NEW.footprint_of;
      END IF;
      PERFORM edit.link_footprint(NEW.footprint_of, gid);
      -- 改為範圍後，原本「坐落於」這棟的關係結束
      UPDATE core.feature_relation SET valid_to = GREATEST(core.today_tw(), COALESCE(valid_from, core.today_tw()))
      WHERE from_feature = NEW.footprint_of AND to_feature = fid AND rel_type = 'located_in' AND valid_to IS NULL;
      PERFORM edit.bump_version(NEW.footprint_of);
    END IF;
    changed := true;
  END IF;
  -- 形狀：共用的形狀只存一份，建物與專用整棟的地標同時看到新形狀（情境 2）
  IF edit.geom_moved(OLD.geom, NEW.geom) THEN
    ng := edit.to_3826(NEW.geom);
    IF GeometryType(ng) NOT IN ('POLYGON', 'MULTIPOLYGON') THEN
      RAISE EXCEPTION '建物的形狀必須是面';
    END IF;
    IF NOT ST_IsValid(ng) THEN
      RAISE EXCEPTION '形狀無效：%（請修正後再存）', ST_IsValidReason(ng);
    END IF;
    UPDATE core.geom SET geom = ng, method_code = 'manual_digitize' WHERE id = gid;
    PERFORM edit.bump_sharers(gid, fid);   -- 只有範圍面的地標，代表點跟著動（H-1）
    changed := true;
  END IF;
  IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN
    PERFORM edit.bump_version(fid, true);
  END IF;
  RETURN NEW;
END
$$;

DROP TRIGGER IF EXISTS t10_edit ON edit.building;
CREATE TRIGGER t10_edit INSTEAD OF INSERT OR UPDATE OR DELETE ON edit.building
  FOR EACH ROW EXECUTE FUNCTION edit.trg_building();

-- ============================================================
-- 5. 合併紀錄：合併搬了哪些東西，解除合併時照這份搬回去（情境 8）
-- ============================================================
CREATE TABLE IF NOT EXISTS core.merge_record (
  id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  keep_id            bigint NOT NULL REFERENCES core.feature (id),
  drop_id            bigint NOT NULL REFERENCES core.feature (id),
  merged_at          timestamptz NOT NULL DEFAULT now(),
  merged_by          text NOT NULL,
  drop_status        text NOT NULL,          -- 被合併者原本的狀態、結束日期
  drop_exist_to      date,
  drop_exist_to_prec char(1),
  added_classes      text[] NOT NULL DEFAULT '{}',    -- 這次才加給保留者的分類（原本就有的不算）
  added_name_ids     bigint[] NOT NULL DEFAULT '{}',  -- 這次加給保留者的名稱列
  moved_external     jsonb NOT NULL DEFAULT '[]',     -- 搬給保留者的外部識別碼 [[scheme, external_id, source_code], …]
  moved_parts        bigint[] NOT NULL DEFAULT '{}',  -- 改屬於保留者的設施分區
  ended_relation_ids bigint[] NOT NULL DEFAULT '{}',  -- 這次結束的關係（被合併者的坐落於、屬於；保留者屬於被合併者）
  merged_into_id     bigint REFERENCES core.feature_relation (id),
  undone_at          timestamptz,
  undone_by          text,
  CHECK (keep_id <> drop_id),
  CHECK ((undone_at IS NULL) = (undone_by IS NULL))
);
-- 同一筆被合併者，未解除的合併只能有一筆
CREATE UNIQUE INDEX IF NOT EXISTS merge_record_active_drop_uq ON core.merge_record (drop_id) WHERE undone_at IS NULL;
CREATE INDEX IF NOT EXISTS merge_record_keep_idx ON core.merge_record (keep_id);
DROP TRIGGER IF EXISTS t90_change_log ON core.merge_record;
CREATE TRIGGER t90_change_log AFTER INSERT OR UPDATE OR DELETE ON core.merge_record
  FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('id');

-- ============================================================
-- 5. 合併重複的地標（情境 6，審計新村）：後端 POST /api/edit/merge 呼叫
--    保留者 keep、被合併者 drop。被合併者不刪除：狀態改為已合併、建立「合併至」關聯（決策第 4 條）。
--    1. 勾選的分類加為保留者的次要分類（只能從被合併者的分類裡選）。
--    2. 被合併者的名稱存成保留者的別名；它的其他名稱也搬過去（簡稱改記為別名），已有同名同類的不重複加。
--    3. 外部識別碼（OSM 等）全部搬到保留者：重新匯入時兩個來源都對得回保留者，不會又冒出第二筆。
--    4. 屬於被合併者的設施分區改為屬於保留者；被合併者自己的坐落於、所屬主體結束。
--    5. 兩筆都要比對版本號（編輯者看到的是哪個版本）。
--    被合併者的幾何、範圍連結留在它自己身上（歷史）；它不再顯示，範圍面也就不再算它的。
-- ============================================================
CREATE OR REPLACE FUNCTION edit.merge_landmarks(p_keep bigint, p_drop bigint, p_add_classes text[], p_keep_base integer, p_drop_base integer)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  bad    text;
  today  date := core.today_tw();
  kname  text;
  x      bigint;
  d      core.feature%ROWTYPE;
  a_cls  text[];
  a_name bigint[];
  m_ext  jsonb;
  m_part bigint[] := '{}';
  e1     bigint[];
  e2     bigint[];
  mi     bigint;
BEGIN
  PERFORM edit.require_actor();
  IF p_keep IS NULL OR p_drop IS NULL OR p_keep = p_drop THEN
    RAISE EXCEPTION '請選兩個不同的地標合併';
  END IF;
  IF NOT core.is_landmark(p_keep) OR NOT core.is_landmark(p_drop) THEN
    RAISE EXCEPTION '只有地標能合併';
  END IF;
  -- 依 id 順序上鎖，兩個人同時對調合併同一對時不會互卡；上鎖後才檢查狀態
  PERFORM edit.check_version(LEAST(p_keep, p_drop), CASE WHEN p_keep < p_drop THEN p_keep_base ELSE p_drop_base END);
  PERFORM edit.check_version(GREATEST(p_keep, p_drop), CASE WHEN p_keep < p_drop THEN p_drop_base ELSE p_keep_base END);
  IF EXISTS (SELECT 1 FROM core.feature WHERE id IN (p_keep, p_drop) AND status = 'merged') THEN
    RAISE EXCEPTION '其中一筆已經被合併過';
  END IF;
  -- 保留者是設施分區時，被合併者底下的設施分區不能改屬於它（主體不能是設施分區）
  IF EXISTS (SELECT 1 FROM core.feature_class WHERE feature_id = p_keep AND is_primary AND type_code = 'LMK.PART')
     AND EXISTS (SELECT 1 FROM core.feature_relation WHERE to_feature = p_drop AND rel_type = 'part_of' AND valid_to IS NULL) THEN
    RAISE EXCEPTION '被合併的那一筆底下有設施分區，保留的不能是設施分區：請對調保留哪一筆';
  END IF;

  -- 1. 分類
  SELECT string_agg(c, '、') INTO bad FROM unnest(COALESCE(p_add_classes, '{}')) c
  WHERE NOT EXISTS (SELECT 1 FROM core.feature_class WHERE feature_id = p_drop AND type_code = c);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION '要加給保留者的分類必須是被合併那一筆的分類：%', bad;
  END IF;
  SELECT * INTO d FROM core.feature WHERE id = p_drop;
  WITH ins AS (
    INSERT INTO core.feature_class (feature_id, type_code, is_primary)
    SELECT p_keep, c, false FROM unnest(COALESCE(p_add_classes, '{}')) c
    ON CONFLICT (feature_id, type_code) DO NOTHING
    RETURNING type_code
  ) SELECT COALESCE(array_agg(type_code), '{}') INTO a_cls FROM ins;

  -- 2. 名稱
  SELECT name INTO kname FROM core.feature WHERE id = p_keep;
  WITH ins AS (
  INSERT INTO core.feature_name (feature_id, name, name_type, lang, valid_from, valid_to)
  SELECT DISTINCT p_keep, nm.name, nm.name_type, nm.lang, nm.valid_from, nm.valid_to
  FROM (
    SELECT f.name, 'alias'::text AS name_type, NULL::text AS lang, NULL::date AS valid_from, NULL::date AS valid_to
    FROM core.feature f WHERE f.id = p_drop AND f.name IS NOT NULL
    UNION ALL
    SELECT n.name, CASE WHEN n.name_type = 'short' THEN 'alias' ELSE n.name_type END, n.lang, n.valid_from, n.valid_to
    FROM core.feature_name n WHERE n.feature_id = p_drop
  ) nm
  WHERE nm.name IS DISTINCT FROM kname
    AND NOT EXISTS (SELECT 1 FROM core.feature_name k WHERE k.feature_id = p_keep AND k.name = nm.name AND k.name_type = nm.name_type)
  RETURNING id
  ) SELECT COALESCE(array_agg(id), '{}') INTO a_name FROM ins;

  -- 3. 外部識別碼
  WITH u AS (
    UPDATE core.external_id SET feature_id = p_keep WHERE feature_id = p_drop
    RETURNING scheme, external_id, source_code
  ) SELECT COALESCE(jsonb_agg(jsonb_build_array(scheme, external_id, source_code)), '[]') INTO m_ext FROM u;

  -- 4. 關聯
  -- 設施分區改屬於保留者：結束舊關係、建新關係（舊的留在關聯表，不只在異動紀錄）；版本號 +1（H-1）
  FOR x IN SELECT from_feature FROM core.feature_relation
           WHERE to_feature = p_drop AND rel_type = 'part_of' AND valid_to IS NULL AND from_feature <> p_keep ORDER BY 1 LOOP
    UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
    WHERE from_feature = x AND to_feature = p_drop AND rel_type = 'part_of' AND valid_to IS NULL;
    IF NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = x AND to_feature = p_keep AND rel_type = 'part_of' AND valid_to IS NULL) THEN
      INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
      VALUES (x, p_keep, 'part_of', today, 'confirmed');
    END IF;
    m_part := m_part || x;
    PERFORM edit.bump_version(x);
  END LOOP;
  WITH u AS (
    UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
    WHERE from_feature = p_drop AND rel_type IN ('located_in', 'part_of') AND valid_to IS NULL
    RETURNING id
  ) SELECT COALESCE(array_agg(id), '{}') INTO e1 FROM u;
  -- 保留者若原本屬於被合併者，這個關係也沒有意義了
  WITH u AS (
    UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
    WHERE from_feature = p_keep AND to_feature = p_drop AND valid_to IS NULL
    RETURNING id
  ) SELECT COALESCE(array_agg(id), '{}') INTO e2 FROM u;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
  VALUES (p_drop, p_keep, 'merged_into', today, 'confirmed')
  RETURNING id INTO mi;

  -- 5. 被合併者：已合併，填結束日期
  UPDATE core.feature SET status = 'merged', exist_to = COALESCE(exist_to, today),
                          exist_to_prec = CASE WHEN exist_to IS NULL THEN 'D' ELSE exist_to_prec END
  WHERE id = p_drop;
  PERFORM edit.bump_face_sharers(p_drop);   -- 被合併者不再顯示，它的範圍面回到建物（H-1）
  PERFORM edit.bump_version(p_keep);

  -- 6. 合併紀錄（解除合併用）
  INSERT INTO core.merge_record (keep_id, drop_id, merged_by, drop_status, drop_exist_to, drop_exist_to_prec,
                                 added_classes, added_name_ids, moved_external, moved_parts, ended_relation_ids, merged_into_id)
  VALUES (p_keep, p_drop, core.current_actor(), d.status, d.exist_to, d.exist_to_prec,
          a_cls, a_name, m_ext, m_part, e1 || e2, mi);
END
$$;

-- ============================================================
-- 5b. 解除合併（情境 8）：依合併紀錄把搬過去的東西搬回來，被合併者恢復原本的狀態。
--     合併之後又被別人改過的部分不動（例如設施分區已改屬於別的主體、外部識別碼已被匯入搬走）。
--     只比對保留者的版本號（被合併者已合併，編輯頁看不到它）。
-- ============================================================
CREATE OR REPLACE FUNCTION edit.unmerge_landmarks(p_merge_id bigint, p_keep_base integer)
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  r     core.merge_record%ROWTYPE;
  today date := core.today_tw();
  x     bigint;
  g     bigint;
  rel   core.feature_relation%ROWTYPE;
BEGIN
  PERFORM edit.require_actor();
  SELECT * INTO r FROM core.merge_record WHERE id = p_merge_id FOR NO KEY UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION '找不到這次合併（%）', p_merge_id;
  END IF;
  IF r.undone_at IS NOT NULL THEN
    RAISE EXCEPTION '這次合併已經解除過了';
  END IF;
  PERFORM edit.check_version(r.keep_id, p_keep_base);
  IF (SELECT status FROM core.feature WHERE id = r.drop_id FOR NO KEY UPDATE) IS DISTINCT FROM 'merged' THEN
    RAISE EXCEPTION '被合併的那一筆已經不是「已合併」，無法自動解除';
  END IF;

  -- 1. 被合併者恢復原本的狀態；恢復顯示時，它的範圍面不能已被別的地標使用
  UPDATE core.feature SET status = r.drop_status, exist_to = r.drop_exist_to, exist_to_prec = r.drop_exist_to_prec
  WHERE id = r.drop_id;
  IF edit.is_visible(r.drop_status) THEN
    FOR g IN SELECT geom_id FROM core.feature_geom WHERE feature_id = r.drop_id AND role = 'footprint' ORDER BY 1 LOOP
      PERFORM edit.check_face_free(r.drop_id, g);
    END LOOP;
  END IF;
  UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
  WHERE id = r.merged_into_id AND valid_to IS NULL;

  -- 2. 這次加給保留者的分類、名稱拿掉（保留者後來把它改成主分類的不動）
  DELETE FROM core.feature_class WHERE feature_id = r.keep_id AND type_code = ANY (r.added_classes) AND NOT is_primary;
  DELETE FROM core.feature_name WHERE feature_id = r.keep_id AND id = ANY (r.added_name_ids);

  -- 3. 外部識別碼搬回（還在保留者身上的才搬）
  UPDATE core.external_id e SET feature_id = r.drop_id
  FROM jsonb_array_elements(r.moved_external) m
  WHERE e.feature_id = r.keep_id AND e.scheme = m ->> 0 AND e.external_id = m ->> 1 AND e.source_code = m ->> 2;

  -- 4. 設施分區改回屬於被合併者（還屬於保留者的才改）
  FOREACH x IN ARRAY r.moved_parts LOOP
    UPDATE core.feature_relation SET valid_to = GREATEST(today, COALESCE(valid_from, today))
    WHERE from_feature = x AND to_feature = r.keep_id AND rel_type = 'part_of' AND valid_to IS NULL;
    IF FOUND THEN
      INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
      VALUES (x, r.drop_id, 'part_of', today, 'confirmed');
      PERFORM edit.bump_version(x);
    END IF;
  END LOOP;

  -- 5. 合併時結束的關係重新建立（對象仍在使用中、目前沒有同樣的有效關係才建）
  FOR rel IN SELECT * FROM core.feature_relation WHERE id = ANY (r.ended_relation_ids) ORDER BY id LOOP
    IF edit.is_visible((SELECT status FROM core.feature WHERE id = rel.to_feature))
       AND NOT EXISTS (SELECT 1 FROM core.feature_relation
                       WHERE from_feature = rel.from_feature AND to_feature = rel.to_feature AND rel_type = rel.rel_type AND valid_to IS NULL) THEN
      INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status, evidence)
      VALUES (rel.from_feature, rel.to_feature, rel.rel_type, today, rel.review_status, rel.evidence);
    END IF;
  END LOOP;

  UPDATE core.merge_record SET undone_at = now(), undone_by = core.current_actor() WHERE id = p_merge_id;
  PERFORM edit.bump_face_sharers(r.drop_id);   -- 被合併者的範圍面回到地標（H-1）
  PERFORM edit.bump_version(r.keep_id);
  PERFORM edit.bump_version(r.drop_id);
  RETURN r.drop_id;
END
$$;

-- ============================================================
-- 5c. 主體與設施分區一起歇業（使用者決定）：主體要歇業時，底下還有使用中的設施分區，
--     編輯者可選「逐一處理」或「全部一起歇業」。一起歇業時，送來的分區清單必須與目前一致
--     （編輯者確認的就是這些；剛有人加了新分區時要重新確認，不誤關別人的）。同一個交易：全部成功或全部不存。
-- ============================================================
CREATE OR REPLACE FUNCTION edit.active_parts_of(p_id bigint)
RETURNS TABLE (id bigint, name text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT vf.id, vf.name
  FROM core.feature_relation r JOIN core.v_visible_feature vf ON vf.id = r.from_feature
  WHERE r.to_feature = p_id AND r.rel_type = 'part_of' AND r.valid_to IS NULL
  ORDER BY vf.id
$$;

CREATE OR REPLACE FUNCTION edit.close_with_parts(p_id bigint, p_base integer, p_parts bigint[])
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
SET fgis.change_log = 'full' SET fgis.defer_village = 'off' SET fgis.village_refresh = 'off' SET fgis.source = 'manual'
SET fgis.bump_feature = '' SET fgis.edit_self = ''
AS $$
DECLARE
  cur bigint[];
  x   bigint;
BEGIN
  PERFORM edit.require_actor();
  PERFORM edit.check_version(p_id, p_base);   -- 鎖住主體：期間沒有人能把新分區設為屬於它
  IF (SELECT status FROM core.feature WHERE id = p_id) IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION '這一筆已經不是使用中';
  END IF;
  SELECT COALESCE(array_agg(a.id ORDER BY a.id), '{}') INTO cur FROM edit.active_parts_of(p_id) a;
  IF cur IS DISTINCT FROM (SELECT COALESCE(array_agg(DISTINCT v ORDER BY v), '{}') FROM unnest(COALESCE(p_parts, '{}')) v) THEN
    RAISE EXCEPTION '底下的設施分區剛有變動，請重新確認要一起歇業的清單';
  END IF;
  -- 經由 view 改狀態：與編輯者一筆一筆歇業的規則完全相同（填結束日期、結束坐落於、異動紀錄）
  FOREACH x IN ARRAY cur LOOP
    UPDATE edit.landmark SET status = 'inactive', base_version = (SELECT version FROM core.feature WHERE id = x) WHERE id = x;
  END LOOP;
  UPDATE edit.landmark SET status = 'inactive', base_version = (SELECT version FROM core.feature WHERE id = p_id) WHERE id = p_id;
END
$$;

-- 保留者身上還沒解除的合併（編輯頁列出、可解除）
CREATE OR REPLACE FUNCTION edit.merges_of(p_keep bigint)
RETURNS TABLE (merge_id bigint, drop_id bigint, drop_name text, merged_at timestamptz, merged_by text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT m.id, m.drop_id, f.name, m.merged_at, m.merged_by
  FROM core.merge_record m JOIN core.feature f ON f.id = m.drop_id
  WHERE m.keep_id = p_keep AND m.undone_at IS NULL
  ORDER BY m.merged_at
$$;

-- ============================================================
-- 6. 編輯頁的選單：地標分類（含是否允許以建物為範圍）、狀態。以擁有者身分讀 core、ref（fgis_app 讀不到）
-- ============================================================
CREATE OR REPLACE FUNCTION edit.options() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$
  SELECT jsonb_build_object(
    'types', (SELECT jsonb_agg(jsonb_build_object(
                'code', t.code, 'name', t.name_zh, 'parent', t.parent_code,
                'allowsFootprint', 'footprint' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}')))
              ORDER BY t.code)
              FROM core.feature_type t WHERE t.is_active AND (t.code = 'LMK' OR t.code LIKE 'LMK.%')),
    'statuses', (SELECT jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name_zh, 'visible', s.is_visible) ORDER BY s.sort_order)
                 FROM ref.feature_status s WHERE s.code <> 'merged')
  )
$$;

-- ============================================================
-- 7. 權限：只有後端（fgis_app）能讀寫這兩個 view、呼叫合併；GeoServer、Martin 碰不到 edit
-- ============================================================
GRANT USAGE ON SCHEMA edit TO fgis_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON edit.landmark, edit.building TO fgis_app;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA edit FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA edit REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.merge_landmarks(bigint, bigint, text[], integer, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.options() TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.unmerge_landmarks(bigint, integer) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.merges_of(bigint) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.active_parts_of(bigint) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.close_with_parts(bigint, integer, bigint[]) TO fgis_app;
