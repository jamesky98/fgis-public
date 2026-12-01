-- 0020 聚合端點的半徑（決策紀錄第 17 條補充「聚合端點與輔助工具」）
--
-- 使用者要求（2026-10-11）：編輯者要能把很近的端點聚合成一點（數化時在很近的地方連點兩次造成的重複端點、
-- 或把這棟的角對齊到鄰棟的角）。點一個頂點當基準，這個半徑內的頂點都移到基準點、重複的去掉。
-- 半徑是系統參數（管理者改，與其他容許誤差同一張表，0019）。預設 5 cm：試作分析紀錄 A09 量到相鄰建物的共點
-- 95% 完全相同、差距 1～5 cm 的只有 0.5%，數化重複點（例：0.0102 m）在 5 cm 內；比相鄰建物間真正的縫（10 cm 以上居多）小。
-- edit.options() 已回傳全部 edit.* 參數，不用改。

SET LOCAL fgis.source = 'seed:0020';
SET LOCAL fgis.reason = '0020 聚合端點的半徑（決策紀錄第 17 條補充）';

INSERT INTO core.app_setting (key, value, min_value, max_value, unit, scope, description) VALUES
  ('edit.merge_vertex_m', 0.05, 0.001, 0.5, 'm', 'system', '聚合端點的半徑：點一個頂點當基準，這個距離內的頂點都移到基準點、重複的去掉')
ON CONFLICT (key) DO NOTHING;
