-- 0010 主體與子設施：「屬於」關聯、「設施分區」分類（決策紀錄第 3 條補充）
--
-- 例：中友百貨（主體，百貨）與中友百貨 A／B／C 棟（子設施）。子設施本身就是大家在用的名稱（「約在中友 C 棟」），
-- 但縮小時只該看到主體：子設施的主分類為「設施分區」（z17 起出現），原本的機能列為次要分類（百貨），搜尋仍找得到。
--
-- 規則：
--   - 子設施 → 主體以 part_of 關聯連結（feature_relation）。
--   - 子設施只能有主點或出入口，不能連建物面或區塊面（allowed_geom）：主體已把各棟建物面連為範圍，
--     子設施再連一次會讓同一個面在 landmark_area 畫兩次。
--   - 主體與子設施的分類規則只寫在資料（feature_type、feature_type_display），圖磚函式不必改。
--   - 幾何角色改為只看主分類（見檔尾）：否則子設施的次要分類（百貨）會讓上一條限制失效。

SET LOCAL fgis.source = 'seed:0010';
SET LOCAL fgis.reason = '0010 主體與子設施（決策紀錄第 3 條補充）';

INSERT INTO ref.relation_type (code, name_zh, note) VALUES
  ('part_of', '屬於', '子設施 → 主體（百貨分館、醫院院區大樓、大學各館舍）')
ON CONFLICT (code) DO NOTHING;

INSERT INTO core.feature_type (code, parent_code, name_zh, name_en, default_link, is_anchor, allowed_geom, sort_order) VALUES
  ('LMK.PART', 'LMK', '設施分區', 'Facility part', 'none', false, '{anchor,entrance}', 90)
ON CONFLICT (code) DO NOTHING;

-- 顯示設定：明寫而不靠繼承 LMK 的預設——子設施「放大才出現」是這個分類存在的理由，LMK 預設日後調整時不該連帶改變
INSERT INTO core.feature_type_display
  (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key) VALUES
  ('LMK.PART', 'anchor', 'landmark_point', 17, 24, 60, 0, 17, 'name', 'lmk.point.default')
ON CONFLICT (type_code, role) DO NOTHING;

-- ============================================================
-- 幾何角色只看主分類（原本：任何一個分類允許就放行）
-- ============================================================
-- 原規則下，子設施的次要分類（例如百貨，屬地標，允許範圍面）會讓 allowed_geom 的限制失效：
-- 子設施照樣連得上主體的建物面，同一個面在 landmark_area 畫兩次。
-- 幾何角色反映的是「它是什麼」（一棟樓、一個點、一個園區），由主分類決定；次要分類描述功能，不影響形體。

-- 先確認既有資料符合新規則；不符合就中止，不留下違規資料（列出前 10 筆）
-- 鎖住兩張表（只擋寫入），預檢到換函式之間不會有別的交易用舊規則寫入
LOCK TABLE core.feature_geom, core.feature_class IN SHARE MODE;
DO $$
DECLARE
  n bigint;
  sample text;
BEGIN
  SELECT count(*), string_agg(x.feature_id || ':' || x.role, ', ') FILTER (WHERE x.rn <= 10)
  INTO n, sample
  FROM (
    -- 允許角色先對每個分類算一次（約 60 個），不在 33 萬筆連結上逐列遞迴
    WITH t AS (SELECT code, COALESCE(core.type_allowed_roles(code), '{}') AS roles FROM core.feature_type)
    SELECT fg.feature_id, fg.role, row_number() OVER () AS rn
    FROM core.feature_geom fg
    JOIN core.feature_class fc ON fc.feature_id = fg.feature_id AND fc.is_primary
    JOIN t ON t.code = fc.type_code
    WHERE NOT (fg.role = ANY (t.roles))
  ) x;
  IF n > 0 THEN
    RAISE EXCEPTION '既有 % 筆幾何連結的角色不被主分類允許，改規則前要先處理（圖徵:角色）：%', n, sample;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION core.check_feature_integrity(p_id bigint) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
  n   integer;
  bad text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM core.feature WHERE id = p_id) THEN
    RETURN;
  END IF;
  SELECT count(*) INTO n FROM core.feature_class WHERE feature_id = p_id AND is_primary;
  IF n <> 1 THEN
    RAISE EXCEPTION '圖徵 % 必須恰好有一個主分類（目前 % 個）', p_id, n;
  END IF;
  -- 幾何角色由主分類決定（0010）
  SELECT fg.role INTO bad
  FROM core.feature_geom fg
  WHERE fg.feature_id = p_id
    AND NOT EXISTS (
      SELECT 1 FROM core.feature_class fc
      WHERE fc.feature_id = p_id AND fc.is_primary AND fg.role = ANY (COALESCE(core.type_allowed_roles(fc.type_code), '{}'))
    )
  LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION '圖徵 % 的主分類不允許幾何角色 %', p_id, bad;
  END IF;
  -- 建物恰好一個範圍面（pub.building 以 id 為主鍵）
  IF EXISTS (SELECT 1 FROM core.feature_class fc
             WHERE fc.feature_id = p_id AND fc.is_primary
               AND (fc.type_code = 'STR.BLD' OR fc.type_code LIKE 'STR.BLD.%')) THEN
    SELECT count(*) INTO n FROM core.feature_geom WHERE feature_id = p_id AND role = 'footprint';
    IF n <> 1 THEN
      RAISE EXCEPTION '建物圖徵 % 必須恰好有一個範圍面（目前 % 個）', p_id, n;
    END IF;
  END IF;
END
$$;
