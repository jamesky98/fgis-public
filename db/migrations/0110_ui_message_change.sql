-- 0110 語言檔的名詞變更紀錄（決策紀錄第 40 條「修改」第三次，使用者 2026-11-23）
--
-- 使用者：「語言檔YAML匯入時，比對有變動的名詞後，紀錄下是誰改的，之後追查時才查得到。」
-- 追查方式選「後台語言分頁加變更紀錄」、舊的「從現在開始記」（L1～L3 的上傳不補；要查時看 core.change_log 的整份前後內容）。
-- 1. core.ui_message_change：一個名詞的一次變更一列（語言、版本、索引、新增／修改／刪除、改前、改後、檔名、時間、修改者）。
--    比的是譯文（text）；只改英文對照（en）不算名詞變更（整份的前後內容照舊在 core.change_log）。
-- 2. 由觸發器寫（core.ui_language 的 messages 有變才寫；不論經由後台上傳或直接改 SQL）：修改者是 core.current_actor()。
--    不連到 core.ui_language：語言刪掉後紀錄照留。後端（fgis_app）不能直接讀寫這張表，只能經由 admin 函式讀。
-- 3. admin.ui_message_changes：後台「變更紀錄」的查詢（依索引或文字、修改者篩選，新的在前，分頁）；
--    admin.ui_message_change_actors：改過這個語言的人（篩選的選單）；admin.ui_message_change_counts：某一版新增、修改、刪除幾個（上傳後的提示）。
-- 冒煙測試第 288、289 項；改壞開關 ui_change_off、ui_change_en_counts、ui_change_filter_ignored、ui_change_app_delete。

SET LOCAL fgis.source = 'seed:0110';
SET LOCAL fgis.reason = '0110 語言檔的名詞變更紀錄（決策紀錄第 40 條）';

CREATE TABLE IF NOT EXISTS core.ui_message_change (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code       text NOT NULL,          -- 語言（不連到 core.ui_language）
  version    integer NOT NULL,       -- 改完的版本號（core.ui_language.version）
  key        text NOT NULL,
  op         char(1) NOT NULL CHECK (op IN ('I', 'U', 'D')),
  old_text   text,
  new_text   text,
  file_name  text,
  changed_at timestamptz NOT NULL DEFAULT now(),
  changed_by text
);
CREATE INDEX IF NOT EXISTS ui_message_change_code_idx ON core.ui_message_change (code, changed_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS ui_message_change_key_idx ON core.ui_message_change (code, key);
COMMENT ON TABLE core.ui_message_change IS
  '語言檔的名詞變更（0110）：一個名詞的一次變更一列；只比譯文（text），英文對照（en）的變更不算。由 core.ui_language 的觸發器寫';
REVOKE ALL ON TABLE core.ui_message_change FROM PUBLIC;

CREATE OR REPLACE FUNCTION core.trg_ui_message_change() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
  INSERT INTO core.ui_message_change (code, version, key, op, old_text, new_text, file_name, changed_by)
  SELECT NEW.code, NEW.version, COALESCE(a.k, b.k),
         CASE WHEN a.k IS NULL THEN 'I' WHEN b.k IS NULL THEN 'D' ELSE 'U' END,
         a.v ->> 'text', b.v ->> 'text', NEW.file_name, core.current_actor()
  FROM (SELECT e.key AS k, e.value AS v FROM jsonb_each(OLD.messages) e) a
  FULL JOIN (SELECT e.key AS k, e.value AS v FROM jsonb_each(NEW.messages) e) b ON a.k = b.k
  WHERE (a.v ->> 'text') IS DISTINCT FROM (b.v ->> 'text');   -- 改壞開關 ui_change_en_counts
  RETURN NULL;
END $$;
COMMENT ON FUNCTION core.trg_ui_message_change() IS '語言檔的內容改了：逐一比對譯文，新增、修改、刪除的名詞各記一列（0110）';
REVOKE ALL ON FUNCTION core.trg_ui_message_change() FROM PUBLIC;

DROP TRIGGER IF EXISTS t91_message_change ON core.ui_language;
CREATE TRIGGER t91_message_change AFTER UPDATE OF messages ON core.ui_language
  FOR EACH ROW WHEN (OLD.messages IS DISTINCT FROM NEW.messages)
  EXECUTE FUNCTION core.trg_ui_message_change();

-- 後台的查詢：q 比對索引、改前、改後（不分大小寫，部分相符）；by 是修改者（完全相同）；空白＝不限。新的在前
CREATE OR REPLACE FUNCTION admin.ui_message_changes(p_code text, p_q text, p_by text, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0)
RETURNS TABLE (id bigint, version integer, key text, op text, old_text text, new_text text, file_name text,
               changed_at timestamptz, changed_by text, total bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT c.id, c.version, c.key, c.op::text, c.old_text, c.new_text, c.file_name, c.changed_at, c.changed_by, count(*) OVER ()
  FROM core.ui_message_change c
  WHERE c.code = p_code
    AND (NULLIF(btrim(p_q), '') IS NULL                        -- 改壞開關 ui_change_filter_ignored
         OR strpos(lower(c.key), lower(btrim(p_q))) > 0
         OR strpos(lower(COALESCE(c.old_text, '')), lower(btrim(p_q))) > 0
         OR strpos(lower(COALESCE(c.new_text, '')), lower(btrim(p_q))) > 0)
    AND (NULLIF(p_by, '') IS NULL OR c.changed_by = p_by)
  ORDER BY c.changed_at DESC, c.id DESC
  LIMIT LEAST(GREATEST(COALESCE(p_limit, 50), 1), 200) OFFSET GREATEST(COALESCE(p_offset, 0), 0)
$$;

CREATE OR REPLACE FUNCTION admin.ui_message_change_actors(p_code text) RETURNS TABLE (changed_by text, n bigint, last_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT c.changed_by, count(*), max(c.changed_at) FROM core.ui_message_change c
  WHERE c.code = p_code AND c.changed_by IS NOT NULL
  GROUP BY c.changed_by ORDER BY max(c.changed_at) DESC
$$;

CREATE OR REPLACE FUNCTION admin.ui_message_change_counts(p_code text, p_version integer)
RETURNS TABLE (added bigint, changed bigint, removed bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
  SELECT count(*) FILTER (WHERE c.op = 'I'), count(*) FILTER (WHERE c.op = 'U'), count(*) FILTER (WHERE c.op = 'D')
  FROM core.ui_message_change c WHERE c.code = p_code AND c.version = p_version
$$;

REVOKE ALL ON FUNCTION admin.ui_message_changes(text, text, text, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.ui_message_change_actors(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin.ui_message_change_counts(text, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin.ui_message_changes(text, text, text, integer, integer), admin.ui_message_change_actors(text),
  admin.ui_message_change_counts(text, integer) TO fgis_app;
