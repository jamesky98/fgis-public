-- 0003 核心資料表（設計見 docs/designs/資料表設計.md；決策紀錄第 3～11 條）
--   ref  ：參考資料與代碼表（CodeList：可新增代碼，不寫死在 CHECK）
--   core ：圖徵、幾何（連結式）、分類、關聯、名稱、外部識別碼、顯示設定、樣式、異動紀錄、匯入衝突
-- 觸發器與函式在 0004；對外 view 在 0005；參考資料內容在 0006。
-- 所有幾何一律 EPSG:3826、2D（決策紀錄第 1 條）。

CREATE EXTENSION IF NOT EXISTS postgis;
CREATE SCHEMA IF NOT EXISTS ref;
CREATE SCHEMA IF NOT EXISTS core;

-- 與 docs/designs/資料來源紀錄.md 同步（D01…），讓每筆幾何可追溯
CREATE TABLE IF NOT EXISTS core.data_source (
  code        text PRIMARY KEY,
  title       text NOT NULL,
  version     text,
  url         text,
  license     text,
  acquired_at timestamptz,
  sha256      text,
  note        text
);

-- ============================================================
-- ref：代碼表
-- ============================================================

-- 圖徵狀態；is_visible = 對外 view 是否顯示
CREATE TABLE IF NOT EXISTS ref.feature_status (
  code       text PRIMARY KEY,
  name_zh    text NOT NULL,
  is_visible boolean NOT NULL DEFAULT false,
  sort_order integer
);
INSERT INTO ref.feature_status (code, name_zh, is_visible, sort_order) VALUES
  ('planned',            '規劃',          false, 10),
  ('under_construction', '興建中',        false, 20),
  ('active',             '使用中',        true,  30),
  ('inactive',           '停用／歇業',    false, 40),
  ('demolished',         '已消失',        false, 50),
  ('merged',             '已合併',        false, 60),
  ('unknown',            '不明',          false, 90)
ON CONFLICT (code) DO NOTHING;

-- 幾何角色與允許的幾何型別（ST_GeometryType 的值）
CREATE TABLE IF NOT EXISTS ref.geom_role (
  code          text PRIMARY KEY,
  name_zh       text NOT NULL,
  allowed_types text[] NOT NULL
);
INSERT INTO ref.geom_role (code, name_zh, allowed_types) VALUES
  ('footprint', '範圍（建物面）', '{ST_Polygon,ST_MultiPolygon}'),
  ('site',      '區塊範圍',       '{ST_Polygon,ST_MultiPolygon}'),
  ('anchor',    '主點',           '{ST_Point}'),
  ('entrance',  '入口點',         '{ST_Point}')
ON CONFLICT (code) DO NOTHING;

-- 圖徵之間的關聯類型
CREATE TABLE IF NOT EXISTS ref.relation_type (
  code    text PRIMARY KEY,
  name_zh text NOT NULL,
  note    text
);
INSERT INTO ref.relation_type (code, name_zh, note) VALUES
  ('located_in',   '坐落於',     '承租地標 → 建物'),
  ('within_site',  '位於區塊內', '建物 → 校園、園區等區塊類地標'),
  ('successor_of', '接續',       '遷址、改名後的新圖徵 → 舊圖徵'),
  ('merged_into',  '合併至',     '被合併的圖徵 → 保留的圖徵')
ON CONFLICT (code) DO NOTHING;

-- 地標與建物的預設配對方式（決策紀錄第 6 條）
CREATE TABLE IF NOT EXISTS ref.link_policy (
  code    text PRIMARY KEY,
  name_zh text NOT NULL
);
INSERT INTO ref.link_policy (code, name_zh) VALUES
  ('footprint',  '專用建物（共用建物範圍）'),
  ('located_in', '承租（坐落於建物）'),
  ('site',       '區塊（範圍為區塊面）'),
  ('none',       '無')
ON CONFLICT (code) DO NOTHING;

-- 幾何建置方式：0～11 沿用臺灣通用電子地圖 SOURCE 代碼，另加本專案的來源
CREATE TABLE IF NOT EXISTS ref.geom_method (
  code    text PRIMARY KEY,
  name_zh text NOT NULL
);
INSERT INTO ref.geom_method (code, name_zh) VALUES
  ('0',  '立體製圖'),            ('1',  '地測'),
  ('2',  '航拍正射數化'),        ('3',  '引用 1/1,000 地形圖'),
  ('4',  '引用門牌系統圖資'),    ('5',  '引用 1/5,000 GIS 資料庫資料'),
  ('6',  '引用其他圖資'),        ('7',  '測繪車'),
  ('8',  '設計／竣工圖資'),      ('9',  '衛照正射數化'),
  ('10', '引用國土利用現況調查成果'), ('11', 'ADS 立體製圖'),
  ('osm',             'OpenStreetMap'),
  ('tc_bld',          '臺中市建物 GIS 圖資'),
  ('manual_digitize', '人工數化（編輯頁）')
ON CONFLICT (code) DO NOTHING;

-- 村里界（決策紀錄第 5 條：觸發器依代表點填村里代碼）
-- 未編定村里（國土測繪中心 NOTE='未編定村里'）的代碼含英文字母（如 66000120S01）、名稱空白 → village_name 存 NULL
CREATE TABLE IF NOT EXISTS ref.village (
  village_code char(11) PRIMARY KEY,
  county_name  text NOT NULL,
  town_name    text NOT NULL,
  village_name text,
  note         text,
  geom         geometry(MultiPolygon, 3826) NOT NULL,
  source_code  text REFERENCES core.data_source (code)
);
CREATE INDEX IF NOT EXISTS village_geom_gix ON ref.village USING gist (geom);

-- ============================================================
-- core：分類
-- ============================================================

-- 外部分類體系（版本必填：分類會改版）
CREATE TABLE IF NOT EXISTS core.classification_scheme (
  code    text PRIMARY KEY,
  name    text NOT NULL,
  version text NOT NULL,
  url     text,
  note    text
);

-- 自訂分類樹；代碼以點分隔表示階層（決策紀錄第 3 條、資料表設計第 6 節第 4 題）
CREATE TABLE IF NOT EXISTS core.feature_type (
  code         text PRIMARY KEY CHECK (code ~ '^[A-Z0-9_]+(\.[A-Z0-9_]+)*$'),
  parent_code  text REFERENCES core.feature_type (code),
  name_zh      text NOT NULL,
  name_en      text,
  default_link text NOT NULL DEFAULT 'none' REFERENCES ref.link_policy (code),
  is_anchor    boolean NOT NULL DEFAULT false,   -- 主力：同建物內優先取得範圍
  allowed_geom text[] NOT NULL DEFAULT '{}',      -- 空陣列＝沿用上層
  sort_order   integer,
  is_active    boolean NOT NULL DEFAULT true,
  note         text,
  -- 頂層沒有上層；下層代碼必須以上層代碼加「.」開頭
  CHECK ((parent_code IS NULL) = (strpos(code, '.') = 0)),
  CHECK (parent_code IS NULL OR (left(code, length(parent_code) + 1) = parent_code || '.'
                                 AND strpos(substr(code, length(parent_code) + 2), '.') = 0))
);

-- 內部分類 ↔ 外部代碼；外部代碼可用 `鍵=*` 表示該鍵的其餘值（匯入程式的退路）
CREATE TABLE IF NOT EXISTS core.feature_type_mapping (
  scheme_code       text NOT NULL REFERENCES core.classification_scheme (code),
  external_code     text NOT NULL,
  feature_type_code text NOT NULL REFERENCES core.feature_type (code),
  external_label    text,
  match_kind        text NOT NULL DEFAULT 'exact'
                    CHECK (match_kind IN ('exact', 'broader', 'narrower', 'related')),
  note              text,
  PRIMARY KEY (scheme_code, external_code, feature_type_code)
);

-- ============================================================
-- core：樣式與顯示設定（決策紀錄第 8 條）
-- ============================================================

CREATE TABLE IF NOT EXISTS core.map_style (
  style_key  text PRIMARY KEY,
  kind       text NOT NULL CHECK (kind IN ('fill', 'line', 'symbol')),
  style      jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(style) = 'object'),
  version    integer NOT NULL DEFAULT 1,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by text
);

CREATE TABLE IF NOT EXISTS core.feature_type_display (
  type_code      text NOT NULL REFERENCES core.feature_type (code),
  role           text NOT NULL REFERENCES ref.geom_role (code),
  tile_layer     text NOT NULL CHECK (tile_layer IN ('building', 'landmark_point', 'landmark_area')),
  min_zoom       smallint NOT NULL DEFAULT 0  CHECK (min_zoom BETWEEN 0 AND 24),
  max_zoom       smallint NOT NULL DEFAULT 24 CHECK (max_zoom BETWEEN 0 AND 24),
  sort_key       smallint NOT NULL DEFAULT 100,  -- 排擠優先序，小者優先
  z_order        smallint NOT NULL DEFAULT 0,    -- 面的繪製順序，大者在上
  label_min_zoom smallint CHECK (label_min_zoom BETWEEN 0 AND 24),
  label_field    text NOT NULL DEFAULT 'name' CHECK (label_field IN ('name', 'short')),
  style_key      text REFERENCES core.map_style (style_key),
  rules          jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(rules) = 'object'),
  PRIMARY KEY (type_code, role),
  CHECK (min_zoom <= max_zoom)
);

-- ============================================================
-- core：圖徵
-- ============================================================

CREATE TABLE IF NOT EXISTS core.feature (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name           text,
  status         text NOT NULL DEFAULT 'active' REFERENCES ref.feature_status (code),
  -- 存在時間與精確度（Y／M／D：可只到年或年月）
  exist_from      date,
  exist_from_prec char(1) CHECK (exist_from_prec IN ('Y', 'M', 'D')),
  exist_to        date,
  exist_to_prec   char(1) CHECK (exist_to_prec IN ('Y', 'M', 'D')),
  village_code   char(11) REFERENCES ref.village (village_code),  -- 觸發器填寫，不可手動改
  attrs          jsonb NOT NULL DEFAULT '{}',
  display_rank   smallint,                                        -- NULL＝沿用分類 sort_key
  provenance     jsonb NOT NULL DEFAULT '{}',                     -- 欄位來源（決策第 11 條）
  version        integer NOT NULL DEFAULT 1,                      -- 編輯並發檢查（決策第 9 條）
  created_at     timestamptz NOT NULL DEFAULT now(),
  created_by     text,
  updated_at     timestamptz NOT NULL DEFAULT now(),
  updated_by     text,
  CHECK ((exist_from IS NULL) = (exist_from_prec IS NULL)),
  CHECK ((exist_to IS NULL) = (exist_to_prec IS NULL)),
  CHECK (exist_to IS NULL OR exist_from IS NULL OR exist_to >= exist_from),
  CHECK (jsonb_typeof(attrs) = 'object'),
  CHECK (jsonb_typeof(provenance) = 'object'),
  -- view 會把 floors_above 轉成整數：非數字值會讓整個查詢失敗，在寫入時就擋下
  CHECK (attrs -> 'floors_above' IS NULL OR jsonb_typeof(attrs -> 'floors_above') IN ('number', 'null'))
);
CREATE INDEX IF NOT EXISTS feature_village_idx ON core.feature (village_code);
CREATE INDEX IF NOT EXISTS feature_status_idx ON core.feature (status);

-- 分類（一對多）；每個圖徵恰好一個主分類：「至多一個」由部分唯一索引保證，「至少一個」由 0004 的延遲檢查保證
CREATE TABLE IF NOT EXISTS core.feature_class (
  feature_id bigint NOT NULL REFERENCES core.feature (id) ON DELETE CASCADE,
  type_code  text NOT NULL REFERENCES core.feature_type (code),
  is_primary boolean NOT NULL DEFAULT false,
  src        text NOT NULL DEFAULT 'manual',
  PRIMARY KEY (feature_id, type_code),
  -- 至多一個主分類；可延遲，對調主分類時（先設新、再取消舊）不會因列的順序報錯
  CONSTRAINT feature_class_one_primary EXCLUDE USING btree (feature_id WITH =) WHERE (is_primary)
    DEFERRABLE INITIALLY IMMEDIATE
);
CREATE INDEX IF NOT EXISTS feature_class_type_idx ON core.feature_class (type_code);

-- 其他名稱（主要顯示名稱在 feature.name）
CREATE TABLE IF NOT EXISTS core.feature_name (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  feature_id bigint NOT NULL REFERENCES core.feature (id) ON DELETE CASCADE,
  name       text NOT NULL,
  name_type  text NOT NULL CHECK (name_type IN ('short', 'alias', 'historical', 'brand', 'en')),
  lang       text,
  valid_from date,
  valid_to   date,
  src        text NOT NULL DEFAULT 'manual'
);
CREATE INDEX IF NOT EXISTS feature_name_feature_idx ON core.feature_name (feature_id);

-- 外部識別碼：重新匯入時靠它找回原圖徵
CREATE TABLE IF NOT EXISTS core.external_id (
  scheme      text NOT NULL,        -- TC_BLD、OSM、TEMAP_MARKID、ADDR_ID…
  external_id text NOT NULL,
  source_code text NOT NULL REFERENCES core.data_source (code),
  feature_id  bigint NOT NULL REFERENCES core.feature (id) ON DELETE CASCADE,
  src         text NOT NULL DEFAULT 'manual',
  PRIMARY KEY (scheme, external_id, source_code)
);
CREATE INDEX IF NOT EXISTS external_id_feature_idx ON core.external_id (feature_id);

-- ============================================================
-- core：幾何（連結式，決策紀錄第 6 條）
-- ============================================================

CREATE TABLE IF NOT EXISTS core.geom (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  geom         geometry(Geometry, 3826) NOT NULL
               CHECK (ST_GeometryType(geom) IN ('ST_Point', 'ST_Polygon', 'ST_MultiPolygon'))
               CHECK (ST_NDims(geom) = 2)
               CHECK (ST_IsValid(geom)),
  source_code  text REFERENCES core.data_source (code),
  method_code  text REFERENCES ref.geom_method (code),
  position_def smallint CHECK (position_def IN (0, 1, 2)),  -- 0 位置明確、1 受遮蔽但位置已知、2 受遮蔽但位置未知
  survey_date  date,
  survey_prec  char(1) CHECK (survey_prec IN ('Y', 'M', 'D')),
  provenance   jsonb NOT NULL DEFAULT '{}',
  version      integer NOT NULL DEFAULT 1,
  created_at   timestamptz NOT NULL DEFAULT now(),
  created_by   text,
  updated_at   timestamptz NOT NULL DEFAULT now(),
  updated_by   text,
  CHECK ((survey_date IS NULL) = (survey_prec IS NULL)),
  CHECK (jsonb_typeof(provenance) = 'object')
);
CREATE INDEX IF NOT EXISTS geom_gix ON core.geom USING gist (geom);

-- 圖徵以角色連結幾何；同一個幾何可被多個圖徵連結（建物與專用該建物的地標共用建物面）
CREATE TABLE IF NOT EXISTS core.feature_geom (
  feature_id bigint NOT NULL REFERENCES core.feature (id) ON DELETE CASCADE,
  geom_id    bigint NOT NULL REFERENCES core.geom (id),
  role       text NOT NULL REFERENCES ref.geom_role (code),
  min_zoom   smallint CHECK (min_zoom BETWEEN 0 AND 24),  -- NULL＝沿用 feature_type_display
  max_zoom   smallint CHECK (max_zoom BETWEEN 0 AND 24),
  src        text NOT NULL DEFAULT 'manual',
  PRIMARY KEY (feature_id, geom_id, role),
  CHECK (min_zoom IS NULL OR max_zoom IS NULL OR min_zoom <= max_zoom)
);
CREATE INDEX IF NOT EXISTS feature_geom_geom_idx ON core.feature_geom (geom_id);
CREATE UNIQUE INDEX IF NOT EXISTS feature_geom_one_role_uq ON core.feature_geom (feature_id, geom_id);

-- ============================================================
-- core：圖徵之間的關聯
-- ============================================================

CREATE TABLE IF NOT EXISTS core.feature_relation (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  from_feature  bigint NOT NULL REFERENCES core.feature (id) ON DELETE CASCADE,
  to_feature    bigint NOT NULL REFERENCES core.feature (id) ON DELETE CASCADE,
  rel_type      text NOT NULL REFERENCES ref.relation_type (code),
  valid_from    date,
  valid_to      date,
  review_status text NOT NULL DEFAULT 'auto' CHECK (review_status IN ('auto', 'pending', 'confirmed', 'rejected')),
  evidence      jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(evidence) = 'object'),  -- 配對依據，例如 {"rule":"tenant","dist_m":1.4,"snapped":true}
  src           text NOT NULL DEFAULT 'manual',
  CHECK (from_feature <> to_feature),
  CHECK (valid_to IS NULL OR valid_from IS NULL OR valid_to >= valid_from)
);
-- 同一對圖徵的同一種關聯，有效中的只能有一筆
CREATE UNIQUE INDEX IF NOT EXISTS feature_relation_active_uq
  ON core.feature_relation (from_feature, to_feature, rel_type) WHERE valid_to IS NULL;
CREATE INDEX IF NOT EXISTS feature_relation_from_idx ON core.feature_relation (from_feature);
CREATE INDEX IF NOT EXISTS feature_relation_to_idx ON core.feature_relation (to_feature);

-- ============================================================
-- core：異動紀錄與匯入衝突
-- ============================================================

CREATE TABLE IF NOT EXISTS core.change_log (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  table_name text NOT NULL,
  row_key    jsonb NOT NULL,
  op         char(1) NOT NULL CHECK (op IN ('I', 'U', 'D')),
  old_row    jsonb,
  new_row    jsonb,
  changed_at timestamptz NOT NULL DEFAULT now(),
  changed_by text,
  source     text,   -- fgis.source（匯入批次）；人工為 manual
  reason     text    -- fgis.reason
);
CREATE INDEX IF NOT EXISTS change_log_key_idx ON core.change_log (table_name, row_key);
CREATE INDEX IF NOT EXISTS change_log_at_idx ON core.change_log (changed_at);

-- 衝突可能掛在圖徵欄位（feature_id）或幾何（geom_id，幾何可被多個圖徵共用）
CREATE TABLE IF NOT EXISTS core.import_conflict (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  feature_id     bigint REFERENCES core.feature (id) ON DELETE CASCADE,
  geom_id        bigint REFERENCES core.geom (id) ON DELETE CASCADE,
  path           text NOT NULL,   -- name、attrs.house_type、geom、survey_date…
  current_value  jsonb,
  current_src    text,
  incoming_value jsonb,
  incoming_src   text NOT NULL,
  detected_at    timestamptz NOT NULL DEFAULT now(),
  -- obsolete：之後的匯入值已與現值相同，衝突自然消失
  status         text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'take_incoming', 'keep_current', 'obsolete')),
  resolved_by    text,
  resolved_at    timestamptz,
  CHECK ((feature_id IS NULL) <> (geom_id IS NULL))
);
CREATE INDEX IF NOT EXISTS import_conflict_feature_idx ON core.import_conflict (feature_id);
CREATE INDEX IF NOT EXISTS import_conflict_geom_idx ON core.import_conflict (geom_id);
-- 同一欄位、同一來源系列的待處理衝突只留一筆（下一版 OSM 更新同一筆，不另外堆積）
-- 唯一鍵用到 core.src_family（0004 定義），所以這兩個索引建在 0004
