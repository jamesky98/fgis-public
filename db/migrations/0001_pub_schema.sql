-- pub：對服務（Martin、GeoServer）公開的 view 與圖磚函式都放這裡。
-- 兩個服務只讀 pub，不直接讀底表；過濾條件與比例尺規則寫在 pub 的 view／函式裡（資料庫是唯一真相）。
CREATE SCHEMA IF NOT EXISTS pub;

GRANT USAGE ON SCHEMA pub TO martin_ro, geoserver_rw;

-- 之後由擁有者（跑 migration 的角色）在 pub 建立的物件自動給讀取權
ALTER DEFAULT PRIVILEGES IN SCHEMA pub GRANT SELECT ON TABLES TO martin_ro, geoserver_rw;
ALTER DEFAULT PRIVILEGES IN SCHEMA pub GRANT EXECUTE ON FUNCTIONS TO martin_ro;
