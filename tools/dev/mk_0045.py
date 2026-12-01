"""產生 db/migrations/0045_attr_touch.sql：改分類屬性時更新圖徵的最後修改者與時間，不加版本號（使用者 2026-10-18 要求）。
函式本體從 0017（core.trg_touch）、0043（edit.patch_class_attrs）複製，只加新的那一段；每一處替換都必須恰好出現一次。

    .venv\\Scripts\\python -I -X utf8 tools\\dev\\mk_0045.py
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


touch = block('0017_edit_views.sql', 'CREATE OR REPLACE FUNCTION core.trg_touch() RETURNS trigger', r'^\$\$;\s*$')
touch = rep(touch, """      NEW.version    := OLD.version + 1;
    ELSE""", """      NEW.version    := OLD.version + 1;
    ELSIF TG_TABLE_NAME = 'feature' AND current_setting('fgis.touch_feature', true) = NEW.id::text THEN
      -- 0045：只改了分類屬性（值存在 feature_class）：更新最後修改者與時間，不動版本號
      -- （屬性有逐欄的衝突檢查；同一次存檔接著存基本資料時，版本號不能被屬性改掉，否則自己擋自己）
      NEW.updated_at := now();
      NEW.updated_by := core.current_actor();
      NEW.version    := OLD.version;
    ELSE""", 'trg_touch')

patch = block('0043_type_attrs.sql', 'CREATE OR REPLACE FUNCTION edit.patch_class_attrs(', r'^END \$\$;\s*$')
# 會更新 core.feature：core.trg_touch 要比較代表點（geometry），PostGIS 的運算子在 public（2026-10-18 試跑：
# search_path 只有 pg_catalog 時 operator is not unique: public.geometry = public.geometry）；與 edit 的觸發器相同寫法
patch = rep(patch, "LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$",
            "LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public, pg_temp AS $$", 'patch search_path')
patch = rep(patch, "DECLARE cur jsonb; k text; nm text;", "DECLARE cur jsonb; prev jsonb; k text; nm text;", 'patch DECLARE')
patch = rep(patch, """  SELECT attrs INTO cur FROM core.feature_class WHERE feature_id = p_id AND type_code = p_type FOR NO KEY UPDATE;""",
            """  SELECT attrs INTO cur FROM core.feature_class WHERE feature_id = p_id AND type_code = p_type FOR NO KEY UPDATE;
  prev := cur;""", 'patch SELECT')
patch = rep(patch, """  UPDATE core.feature_class SET attrs = attrs || p_patch WHERE feature_id = p_id AND type_code = p_type RETURNING attrs INTO cur;
  RETURN cur;""", """  UPDATE core.feature_class SET attrs = attrs || p_patch WHERE feature_id = p_id AND type_code = p_type RETURNING attrs INTO cur;
  -- 0045：真的改了才記最後修改者與時間（使用者 2026-10-18）；版本號不動（core.trg_touch 的 fgis.touch_feature）
  IF cur IS DISTINCT FROM prev THEN
    PERFORM set_config('fgis.touch_feature', p_id::text, true);
    UPDATE core.feature SET updated_at = now() WHERE id = p_id;
    PERFORM set_config('fgis.touch_feature', '', true);
  END IF;
  RETURN cur;""", 'patch UPDATE')

HEAD = """-- 0045 改分類屬性時更新圖徵的最後修改者與時間（使用者 2026-10-18 要求；決策紀錄第 20 條 2026-10-18 補充）
--
-- 0043 的 edit.patch_class_attrs 只改 feature_class.attrs，圖徵的 updated_by／updated_at 不變，編輯頁看不出誰改了屬性。
-- 改為：屬性真的有變時，以 fgis.touch_feature＝圖徵編號更新 core.feature 的 updated_at；core.trg_touch 遇到這個設定時
-- 更新最後修改者與時間，**不加版本號**——屬性有逐欄的衝突檢查；編輯頁同一次存檔先存屬性、再以編輯前的版本號存基本資料，
-- 版本號若被屬性改掉，基本資料就會被自己擋下（409）。比較過「也加版本號」（要讓前端改用新版本號再存基本資料，
-- 而且另一位只改基本資料的編輯者也會被擋）。
-- 函式本體由 tools/dev/mk_0045.py 從 0017、0043 複製後加上新的一段產生。

SET LOCAL fgis.source = 'seed:0045';
SET LOCAL fgis.reason = '0045 改屬性時更新最後修改者';

"""
(MIG / '0045_attr_touch.sql').write_text(HEAD + touch + '\n\n' + patch + '\n', encoding='utf-8', newline='\n')
print('ok')
