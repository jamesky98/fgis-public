-- 0105 定位檔：列出、刪除自己存過的（開發期程第 4 項 3b2 的「還沒做的」；使用者 2026-11-21「先做 B，刪除和列出自己存過的定位檔」）
--
-- 0098 只有讀一份、存一份（edit.georef_get、edit.georef_put）；沒有刪除，實機驗收存的測試定位檔刪不掉（決策紀錄第 35 條）。
-- 一樣只給後端（fgis_app）呼叫、擁有者由後端依登入者傳入，只碰得到自己的；刪除由 core.georef_record 的 t90_change_log 記進異動紀錄（舊內容整份留著）。
-- 冒煙測試第 273 項（列出只有自己的、新的在前、不帶控制點；刪別人的刪不到；刪除有異動紀錄；權限）；
-- 改壞開關 georef_list_any_owner、georef_delete_any_owner。

-- 列出：新的在前；不帶控制點本身（只有點數、啟用的點數），清單用
CREATE OR REPLACE FUNCTION edit.georef_list(p_owner text, p_kind text) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT COALESCE(jsonb_agg(
           jsonb_build_object(
             'kind', r.kind, 'sha256', r.sha256, 'fileName', r.file_name, 'fileSize', r.file_size, 'width', r.width, 'height', r.height,
             'method', r.method,
             'pointCount', jsonb_array_length(r.points),
             'enabledCount', (SELECT count(*) FROM jsonb_array_elements(r.points) e WHERE (e ->> 'enabled')::boolean),
             'origin', r.origin,
             'createdAt', to_char(r.created_at AT TIME ZONE 'Asia/Taipei', 'YYYY-MM-DD"T"HH24:MI:SS') || '+08:00',
             'updatedAt', to_char(r.updated_at AT TIME ZONE 'Asia/Taipei', 'YYYY-MM-DD"T"HH24:MI:SS') || '+08:00')
           ORDER BY r.updated_at DESC, r.id DESC), '[]'::jsonb)
  FROM core.georef_record r
  WHERE r.owner = p_owner AND r.kind = p_kind
$$;
COMMENT ON FUNCTION edit.georef_list(text, text) IS '自己存過的定位檔（新的在前；不帶控制點）；後端呼叫，擁有者＝登入者';

-- 刪除一份：刪到了回 true，沒有（或不是自己的）回 false
CREATE OR REPLACE FUNCTION edit.georef_delete(p_owner text, p_kind text, p_sha256 text) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  DELETE FROM core.georef_record r
  WHERE r.owner = p_owner AND r.kind = p_kind AND r.sha256 = lower(p_sha256);
  RETURN FOUND;
END
$$;
COMMENT ON FUNCTION edit.georef_delete(text, text, text) IS '刪除自己的一份定位檔（異動紀錄由觸發器記）；後端呼叫，擁有者＝登入者';

REVOKE ALL ON FUNCTION edit.georef_list(text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION edit.georef_delete(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION edit.georef_list(text, text) TO fgis_app;
GRANT EXECUTE ON FUNCTION edit.georef_delete(text, text, text) TO fgis_app;
