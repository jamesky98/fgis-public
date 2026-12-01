-- 0102 後端（fgis_app）進得了 tile schema：0100 只給了 martin_ro 用 schema 的權限，後端呼叫 tile.build_next()、tile.status() 回
-- 「permission denied for schema tile」，背景補做一格都沒做（2026-11-20 部署 0bbc539 後 /api/health 的 tileBuild.lastError）。
-- 冒煙測試第 268 項原本只用 has_function_privilege 查函式權限——它不看 schema 的 USAGE，所以沒抓到；
-- 改成實際以 fgis_app、martin_ro 的身分呼叫（CLAUDE.md 第四節：驗證要用最低權限帳號實際打），改壞開關 tile_app_no_schema。
GRANT USAGE ON SCHEMA tile TO fgis_app;
