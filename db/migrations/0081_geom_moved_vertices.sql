-- 0081：形狀變動判定加上頂點數（決策紀錄第 34 條 U5b 部署的實測發現；踩過的坑第八節）
-- edit.geom_moved 只看 Hausdorff 距離（加上 0049 線的起終點）：在直邊上加一個頂點（交邊設點、共端點連動加在鄰棟的點）、
-- 刪掉直邊上多餘的頂點，形狀的範圍完全沒變、距離是 0，觸發器判定「沒有修改」就不寫幾何，API 照樣回成功。
-- 2026-10-09 做好交邊設點以來，在真資料上加在鄰棟的頂點從來沒有存進去（只在假後端驗過，假後端不做這個判斷）。
-- 這裡讓頂點數不同也算修改（ST_NPoints；面的閉合點兩邊都算，不影響比對）。
-- 原封不動送回（匯出再匯回、經緯度往返）頂點數不變，仍判定為沒有修改；呼叫端 check_shape／check_area／check_line
-- 都不增刪頂點，不會把沒改的形狀誤判成有改。點的頂點數一律是 1，地標不受影響。

CREATE OR REPLACE FUNCTION edit.geom_moved(a geometry, b geometry) RETURNS boolean
LANGUAGE sql STABLE AS $$
  SELECT CASE WHEN a IS NULL AND b IS NULL THEN false
              WHEN a IS NULL OR b IS NULL THEN true
              -- 0081：加了或刪了頂點（加在直邊上的點 Hausdorff 距離是 0）
              WHEN ST_NPoints(a) <> ST_NPoints(b) THEN true   -- 改壞開關 moved_ignores_vertices
              WHEN ST_HausdorffDistance(edit.to_3826(a), edit.to_3826(b)) > core.setting_value('edit.geom_moved_m') THEN true
              -- 0049：線反轉方向（或在頂點切成兩段）時 Hausdorff 距離是 0，另外比對各段的起點、終點
              WHEN ST_Dimension(a) = 1 AND ST_Dimension(b) = 1
                THEN edit.line_ends_changed(edit.to_3826(a), edit.to_3826(b), core.setting_value('edit.geom_moved_m'))
              ELSE false END
$$;
