"""產生 db/migrations/0049_single_line.sql（決策紀錄第 23 條：單線道路、單線水與中心線分開顯示）。

0047 的 edit.add_water_geom、edit.split_water 要改幾行：從 0047 原樣複製函式本體，再做「恰好一次」的替換
（替換不到或不只一處就中止），避免手抄時漏改或改錯。
用法：python tools/dev/mk_0049.py
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SRC = (ROOT / 'db/migrations/0047_water_edit.sql').read_text(encoding='utf-8').replace('\r\n', '\n')


def block(start: str) -> str:
    i = SRC.index(start)
    j = SRC.index('\n$$;\n', i) + len('\n$$;\n')
    return SRC[i:j]


def once(text: str, a: str, b: str) -> str:
    n = text.count(a)
    if n != 1:
        raise SystemExit(f'替換「{a[:60]}」出現 {n} 次（必須恰好 1 次）')
    return text.replace(a, b)


add_geom = once(block('CREATE OR REPLACE FUNCTION edit.add_water_geom('),
    "  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (p_id, gid, p_role);",
    "  -- 0049（第 23 條第 5 點）：只畫一條線的水系（還沒有面）預設當單線；之後畫了面由編輯頁提醒取消，這裡不自動改\n"
    "  INSERT INTO core.feature_geom (feature_id, geom_id, role, as_shape)\n"
    "  VALUES (p_id, gid, p_role, p_role = 'centerline'\n"
    "          AND NOT EXISTS (SELECT 1 FROM core.feature_geom s WHERE s.feature_id = p_id AND s.role = 'surface'));")

split = block('CREATE OR REPLACE FUNCTION edit.split_water(')
split = once(split, "  grole  text;\n", "  grole  text;\n  gshape boolean;\n")
split = once(split,
    "    SELECT fg.role INTO grole FROM core.feature_geom fg\n",
    "    SELECT fg.role, fg.as_shape INTO grole, gshape FROM core.feature_geom fg\n")
split = once(split,
    "      INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (nid, ngid, grole);",
    "      -- 0049：拆出去的那幾段沿用原本的「單線」標記\n"
    "      INSERT INTO core.feature_geom (feature_id, geom_id, role, as_shape) VALUES (nid, ngid, grole, gshape);")

HEAD = (ROOT / 'tools/dev/mk_0049_head.sql').read_text(encoding='utf-8').replace('\r\n', '\n')
TAIL = (ROOT / 'tools/dev/mk_0049_tail.sql').read_text(encoding='utf-8').replace('\r\n', '\n')

out = HEAD.rstrip('\n') + '\n\n' + '''-- ============================================================
-- 9. 編輯：新畫的水系線預設當單線（只有線、還沒有面時）；拆開時拆出去的段沿用標記
--    （0047 的兩個函式原樣複製，只改這幾行：tools/dev/mk_0049.py）
-- ============================================================
''' + add_geom + '\n' + split + '\n' + TAIL.lstrip('\n')
(ROOT / 'db/migrations/0049_single_line.sql').write_text(out, encoding='utf-8', newline='\n')
print('寫好 db/migrations/0049_single_line.sql')
