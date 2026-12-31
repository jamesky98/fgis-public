"""匯入腳本共用：整理好的 3826 幾何寫進資料庫前轉成儲存坐標系 4326（0131；決策紀錄第 1 條）。

規則同 0131 轉換既有資料時：3826 的直線在經緯度上不是直線，超過 500 m 的邊先等分加點（1 km 約差 1 cm、5 km 24 cm）；
轉換後自相交的面修成有效的面、去掉小於 1 平方公分的碎屑；極短的線段轉成同一點時最後一點往東移約 0.001 mm；修不好就中止，不丟資料。
建成暫存函式（連線結束就消失），在 COPY 之後、INSERT 之前呼叫 create(cur)，SQL 裡寫 TO_STORE。
"""

TO_STORE = "pg_temp.to_store_3826(ST_SetSRID(ST_GeomFromWKB(decode(geom, 'hex')), 3826))"

_SQL = """
CREATE OR REPLACE FUNCTION pg_temp.to_store_3826(g geometry) RETURNS geometry LANGUAGE plpgsql IMMUTABLE AS $f$
DECLARE r geometry; v geometry;
BEGIN
  IF g IS NULL THEN RETURN NULL; END IF;
  r := ST_Transform(CASE WHEN ST_Dimension(g) = 0 THEN g ELSE ST_Segmentize(g, 500) END, 4326);
  IF ST_IsValid(r) THEN RETURN r; END IF;
  IF ST_Dimension(g) = 1 THEN
    SELECT ST_Collect(CASE WHEN ST_IsValid(d.geom) THEN d.geom
                           ELSE ST_SetPoint(d.geom, ST_NPoints(d.geom) - 1, ST_Translate(ST_EndPoint(d.geom), 1e-11, 0)) END ORDER BY d.path) INTO v
    FROM ST_Dump(r) d;
    IF GeometryType(g) = 'LINESTRING' THEN v := ST_GeometryN(v, 1); END IF;
  ELSE
    SELECT ST_Multi(ST_Collect(d.geom ORDER BY d.path)) INTO v
    FROM ST_Dump(ST_CollectionExtract(ST_MakeValid(r), 3)) d WHERE core.area_m(d.geom) >= 0.0001;
    IF GeometryType(g) = 'POLYGON' AND ST_NumGeometries(v) = 1 THEN v := ST_GeometryN(v, 1); END IF;
  END IF;
  IF v IS NULL OR NOT ST_IsValid(v) THEN
    RAISE EXCEPTION '轉成經緯度後修不好的形狀（%，在 % 附近）', GeometryType(g), ST_AsText(ST_Centroid(ST_Envelope(g)), 1);
  END IF;
  RETURN v;
END $f$
"""


def create(cur):
    """資料庫還沒有 0131（幾何欄位是 3826）時中止：寫進去會報 SRID 不符，先說清楚"""
    cur.execute("SELECT srid FROM geometry_columns WHERE f_table_schema = 'core' AND f_table_name = 'geom' AND f_geometry_column = 'geom'")
    row = cur.fetchone()
    if not row or row[0] != 4326:
        raise SystemExit(f'core.geom 的坐標系統是 {row[0] if row else "（沒有這個表）"}，不是 4326：先部署 migration 0131')
    cur.execute(_SQL)
