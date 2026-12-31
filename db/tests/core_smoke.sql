-- 核心資料表的冒煙測試（migration 0003～0058；第 169～175 項是地標區塊的編輯，0046；第 176～183 項是水系的編輯，0047；第 184～186 項是樣式擴充，0048；第 187～191 項是單線與中心線，0049；第 192 項是中心線在面的邊界切開，0050；第 193～195 項是縮小時的中心線、依寬度換成面、道路分四級，0051；第 196 項是換成面的級別手動指定，0052；第 197～199 項是水系線的截斷、接合，0053；第 200～204 項是幾何的分類，0054；第 205 項是拿掉範圍，0055；第 206～208 項是重要地標擴充到建物、交通、水系，0056；第 209、210 項是重複與 Group，0058）。第 92～119 項是編輯（0017），第 120～122 項是編輯的系統參數（0019、0020），
-- 第 123 項是服務帳號只能讀，第 124～126 項是收緊 M4（0021）。
-- 整個在一個交易內執行，最後 ROLLBACK：不在資料庫留下任何資料。
-- 每項輸出 PASS／FAIL；任何 FAIL 都要查。需以擁有者（superuser）執行，才能 SET ROLE 模擬服務帳號。
--
-- NAS 上執行（在部署目錄的 deploy/ 下）：
--   sudo /usr/local/bin/docker compose -f compose.yaml -f compose.dev.yaml exec -T postgis \
--     sh -c 'psql -X -q -U "$POSTGRES_USER" -d "$POSTGRES_DB"' < ../db/tests/core_smoke.sql

--
-- 故意改壞（CLAUDE.md 第八節：確認測試真的會變紅；一次只壞一處）：加上 -v break=<名稱>
--   no_integrity       關掉圖徵完整性延遲檢查       → 第 9 項應 FAIL
--   no_touch           關掉 feature 的 t10_touch     → 第 3（版本號）、7（村里代碼保護）、74（代表點保護）、75 項應 FAIL
--                      （75：第 74 項的手動修改沒被擋，代表點被改成 (0,0)）
--   no_village_trigger 關掉 feature_geom 的 t60_village → 第 12、70～73、75、84～87、89、91、92 項應 FAIL（第 70 項需 ref.village 有資料；
--                      測試圖徵沒有代表點，地圖上整個消失——這正是 defer_village 忘了重算的症狀）。
--                      2026-10-17 第一次完整跑：88、93～97 因前置資料建不起來是「無法驗證」，98～105 的編輯測試不依賴代表點，照樣通過；
--                      原本寫的「84～105」是 2026-10-09 的預期，之後沒有實跑過
--   no_geom_village_trigger 關掉 geom 的 t60_village    → 第 72 項（改形狀後代表點跟著更新）、75 項應 FAIL
--   rep_point_in_payload 代表點算成實質變動（0007 之前的 row_payload） → 第 3、72 項應 FAIL
--                      （3：建立測試資料時回填代表點就讓版本號 +1）
--   display_min_zoom_0 地標主點的出現比例尺改成 0     → 第 73 項（圖磚依比例尺篩選）應 FAIL
--   bldg_label_zoom_0  建物名稱的標註比例尺改成 0       → 第 77 項（z16 不標名稱）應 FAIL
--   bldg_label_dup     建物圖磚不排除已有地標點的建物     → 第 77 項（同一名稱不標兩次）應 FAIL
--   featured_min_zoom  landmark_point 的出現級不讀精選設定 → 第 78 項應 FAIL
--   featured_label     landmark_point 的名稱級不讀精選設定 → 第 78 項應 FAIL
--   featured_guard     圖層最小出現級不計精選設定（提前的級數整張回空） → 第 78 項應 FAIL
--                      （前提：資料裡沒有主點連結把 min_zoom 覆寫到 11 以下；有的話門檻仍會放行，這個開關就失效）
--   featured_invalid_blind 驗收查詢 v_featured_landmark_invalid 永遠回空 → 第 79 項應 FAIL
--   featured_path_off  低比例尺路徑（0011，只取精選）不取任何地標 → 第 78 項應 FAIL
--   group_delay_off    Group 的子圖徵不晚幾級出現（0058）   → 第 80 項（z16 只有父圖徵名稱）應 FAIL
--   group_parent_any   父圖徵已歇業時子圖徵也晚出現（0058） → 第 80 項應 FAIL
--   roles_any_class    幾何角色改回「任何一個分類允許就放行」（0010 之前） → 第 201 項應 FAIL
--   auth_public_read   開放 martin_ro 讀帳號資料             → 第 81 項應 FAIL
--   auth_grant_delete  給 fgis_app 刪除帳號的權限（帳號只能停用） → 第 82 項應 FAIL
--   password_log_hash  改密碼改用記整列的通用觸發器（雜湊進異動紀錄） → 第 83 項應 FAIL
--   search_all_status  搜尋不經 pub view、改讀全部地標（含歇業）  → 第 84、222 項應 FAIL
--   search_no_norm     搜尋不做正規化（台／臺、全形、大小寫、空白）→ 第 85 項應 FAIL
--   search_no_alias    搜尋不比對其他名稱                        → 第 86 項應 FAIL（0107 起英文名不在其他名稱，見 search_no_name_en）
--   search_no_name_en  搜尋不比對英文名稱（0107）                → 第 85 項應 FAIL
--   search_history_current 其他名稱只比對有效的（已失效的歷史名稱搜不到） → 第 86 項應 FAIL
--   search_no_class    搜尋不比對分類                            → 第 87 項應 FAIL
--   search_class_primary_only 分類只比對主分類                   → 第 87 項應 FAIL
--   search_no_subtree  分類不含下層分類                          → 第 87 項應 FAIL
--   search_class_building 分類比對到的建物也回傳                 → 第 87 項應 FAIL
--   search_rank_flat   搜尋不分比對等級                          → 第 88 項應 FAIL（第 127 項連帶 FAIL）
--   search_no_near     搜尋不依地圖中心距離排序                  → 第 88、127 項應 FAIL
--   search_near_tiers_split 後段（包含、分類相符）不併組、仍依級數排（0016 的排法） → 第 127 項應 FAIL
--   admin_guard_off    關掉帳號保護的觸發器（0023；0115 起只管「不能停用自己」） → 第 128 項應 FAIL
--   admin_guard_no_self 可以停用自己                               → 第 128 項應 FAIL
--                      （原本的 admin_guard_no_last「最後一個管理者也能停用」0115 起改成 perm_keep_admin_off、第 298 項）
--   admin_setting_no_range admin.set_setting 不檢查範圍（只剩表的 CHECK，訊息不說明範圍） → 第 129 項應 FAIL
--   admin_featured_any 精選不檢查是不是地圖上的地標                → 第 130 項應 FAIL
--   admin_public       後台函式開放給所有角色執行                  → 第 131 項應 FAIL
--   featured_issue_later_off    問題清單不標「延後出現」（0024）       → 第 132 項應 FAIL
--   featured_issue_noeffect_off 問題清單不標「沒有作用」               → 第 132 項應 FAIL
--   featured_page_no_town       分頁查詢不依鄉鎮市區篩選               → 第 132 項應 FAIL
--   featured_page_no_total      分頁查詢不回總筆數                     → 第 132 項應 FAIL
--   （featured_crowded_off 0095 拿掉：太擠改用密度判斷，見 featured_crowded_cell_off、featured_crowded_close_off）
--   featured_default_no_anchor  分類設定的出現級不看主點的覆寫（與 pub.landmark_point 不一致） → 第 133 項應 FAIL
--   featured_view_no_bbox       地圖模式的範圍查詢不看範圍（0025）     → 第 134 項應 FAIL
--   type_merge_no_alias         合併不留舊名稱（0027）                 → 第 135 項應 FAIL
--   search_no_type_alias        搜尋不比對分類的舊名稱（0026）         → 第 135 項應 FAIL
--   edit_allow_sorting          編輯時可以新設成整理中的分類（0026）   → 第 136 項應 FAIL
--   split_no_auto_retire        拆分移空後不自動淘汰（0027）           → 第 136 項應 FAIL
--   reclass_no_geom_check       移轉不檢查目的分類允許的形狀（0027）   → 第 136 項應 FAIL
--   type_hidden_off             「不在地圖上顯示」沒作用（core.v_type_hidden，0029） → 第 137 項應 FAIL
--   type_hidden_no_inherit      上層不顯示時下層照樣顯示（0029 的觸發器）→ 第 137 項應 FAIL
--   display_reset_no_guard      最上層的顯示設定也能拿掉（0027）       → 第 138 項應 FAIL
--   delete_type_in_use          有圖徵在用的分類也能刪（0027）         → 第 139 項應 FAIL
--   style_valid_off             樣式內容不檢查（0030）                 → 第 140 項應 FAIL
--   style_etag_static           樣式表的版本標記不隨內容變（0030）     → 第 140 項應 FAIL
--   style_delete_in_use         有分類在用的樣式也能刪（0030）         → 第 141 項應 FAIL
--   style_type_kind_off         分類選樣式不檢查種類（0030）           → 第 142 項應 FAIL
--   tree_check_off              關掉分類樹的檢查觸發器（0031）         → 第 143 項應 FAIL
--   ancestor_stale              分類的上層關係不隨改上層更新（0031）   → 第 144 項應 FAIL（第 137 項可能連帶）
--   line_min_zoom_0             交通中心線的出現級改成 0（0032）       → 第 145 項應 FAIL
--   line_view_no_hidden         交通、水系的 view 不排除不顯示的分類（0032） → 第 145 項應 FAIL
--   house_type_from_attr        pub.building 的房屋型態改讀屬性（0033 之前）→ 第 147 項應 FAIL
--   secondary_rule_off          跨主要分類的分類不檢查有沒有幾何代表（規則 A，0054；0033 起） → 第 148 項應 FAIL
--   reclass_no_max              後台移轉不檢查筆數上限（0033）         → 第 149 項應 FAIL
--   building_type_hidden_off    pub.building 不排除不顯示的房屋細類（0035） → 第 150 項應 FAIL
--   house_map_not_unique        房屋型態對照不保證一對一（0035）       → 第 150 項應 FAIL
--   house_type_any_state        編輯頁可選整理中／已淘汰的房屋細類（0035；0080 起是通用的 set_classes_main） → 第 150 項應 FAIL
--   search_jit_on               搜尋函式沒有關 JIT（0036）             → 第 151 項應 FAIL
--   search_rpc_default          搜尋函式沒有設 random_page_cost（0037） → 第 151 項應 FAIL
--   display_eff_stale           解析後的顯示設定表不隨改動更新（0037）  → 第 152 項應 FAIL（第 144 項可能連帶）
--   line_level_ignored          高架不調整繪製順序（0038）             → 第 153 項應 FAIL
--   tile_wide_off               交通線圖磚 z14 以下的路徑不取資料（0040） → 第 154 項應 FAIL（第 145 項可能連帶）
--   tile_narrow_off             交通線圖磚 z15 以上的路徑不取資料（0040） → 第 154 項應 FAIL
--   search_no_transport         搜尋不回傳交通（0041、0042）           → 第 155 項應 FAIL
--   attr_path_dup_off           屬性欄位不檢查同路徑重複（0043）       → 第 157 項應 FAIL
--   attr_immutable_off          屬性欄位建立後可改型別（0043）         → 第 157 項應 FAIL
--   attr_max_off                屬性值不檢查上限（0043）               → 第 158 項應 FAIL
--   attr_code_any               代碼型屬性不檢查代碼表（0043）         → 第 158 項應 FAIL
--   attr_path_any               屬性不檢查欄位在不在分類路徑上（0043） → 第 159 項應 FAIL
--   attr_keep_move_off          換分類時不在新路徑的值不移去保留（0043） → 第 160 項應 FAIL
--   attr_keep_delete_off        刪分類列時值不保留（0043）             → 第 160 項應 FAIL
--   attr_restore_off            用回分類時不放回保留的值（0043）       → 第 160 項應 FAIL
--   attr_api_hidden             api.feature_attrs 不限看得到的圖徵（0043） → 第 161 項應 FAIL
--   attr_patch_no_expect        寫屬性不比對編輯前的值（0043）         → 第 162 項應 FAIL
--   attr_delete_in_use          有值的屬性欄位可以刪（0043）           → 第 163 項應 FAIL
--   attr_grant_app              後端可以直接讀欄位定義表（0043）       → 第 164 項應 FAIL
--   attr_tiles_any              只改屬性也清圖磚快取（0043）           → 第 165 項應 FAIL
--   building_attr_view_off      pub.building 不讀分類屬性的結構（0044）  → 第 166、167 項應 FAIL
--   attr_touch_off              改屬性不更新最後修改者（0045）         → 第 168 項應 FAIL
--   attr_touch_bumps            改屬性也加版本號（0045）               → 第 168 項應 FAIL
--   （0083 拿掉區塊的舊路徑 edit.site、edit.set_site、edit.set_site_shape：site_link_no_geom_check、site_shape_no_version、
--     site_shape_no_sharers、site_type_any、site_type_change_any、site_unlink_no_anchor、site_unlink_off、site_view_delete、
--     site_one_index_off、site_grant_public 改的程式不在了；區塊 0083 起走通用的 edit.shape，由 shape_version_unchecked、
--     shape_role_unchecked、remove_last_shape_ok 等通用的開關驗，第 169～173 項跟著改寫）
--   site_valid_off              區塊形狀不檢查有效（0046；改由 core.geom 的 CHECK 擋，訊息看不懂） → 第 171 項應 FAIL
--   options_site_all            選單說每個分類都能以區塊為範圍（0046） → 第 175 項應 FAIL
--   water_no_geom_check         新增沒畫形狀不擋（0047；0077 起是 edit.feature） → 第 176 項應 FAIL
--   water_not_generic           水系沒有改走通用編輯（0077）           → 第 176、181、183、189、191、196、197、198、199、211、221、227、228 項應 FAIL（177～180 依賴 176，記為無法驗證）
--   water_geom_bumps_feature    改形狀也加圖徵的版本號（0047；0077 起是 edit.shape） → 第 177 項應 FAIL
--   water_line_delete           後端可以直接刪 edit.shape（0074 起沒有 DELETE 權限，要用 edit.remove_shape） → 第 178、234 項應 FAIL
--   water_no_history            改名不留舊名（0047；0077 起是 edit.feature） → 第 179 項應 FAIL
--   split_no_relation           拆開不建「拆自」關係（0047；0077 起是 edit.shape_split） → 第 180 項應 FAIL
--   split_keep_all              拆開可以把原本那筆的形狀全部拿走（0047；0077 起是 edit.shape_split） → 第 180 項應 FAIL
--   merge_no_dissolve           Merge 時後選那筆的面不併進保留那筆（0059） → 第 181 項應 FAIL
--   merge_no_relation           Merge 不記「合併至」（0059）           → 第 181 項應 FAIL
--   merge_group_parent_ok       被合併那筆底下還有 Group 子圖徵也不擋（0059） → 第 181 項應 FAIL
--   water_grant_public          單線預設的函式開放給所有角色（0077）   → 第 182 項應 FAIL
--   water_layer_split           水系的線、面分在兩個編輯圖層（0077）   → 第 183 項應 FAIL
--   style_dash_any              線型不檢查（0048）                     → 第 184 項應 FAIL
--   style_arrow_on_fill         流向箭頭也能放在面樣式（0048）         → 第 184 項應 FAIL
--   icon_svg_check_off          圖示的 SVG 不檢查（0048）              → 第 185 項應 FAIL
--   style_icon_missing_ok       樣式可以指到不存在的圖示（0048）       → 第 185 項應 FAIL
--   icon_delete_in_use          還有樣式在用的圖示可以刪（0048）       → 第 185 項應 FAIL
--   icons_not_in_api            樣式表不帶圖示（0048）                 → 第 185 項應 FAIL
--   icon_grant_public           存圖示的函式開放給所有角色（0048）     → 第 186 項應 FAIL
--   as_shape_any_role           面也能標成單線（0049）                 → 第 187 項應 FAIL
--   single_display_missing      水系沒有單線的顯示設定（0049）         → 第 187、188 項應 FAIL（0051 起連帶 194）
--   center_style_solid          水系中心線維持實線樣式（0049）         → 第 187 項應 FAIL
--   single_view_all_centerlines 單線的 view 收了所有中心線（0049）     → 第 188 項應 FAIL（0051 起連帶 194）
--   single_tile_empty           單線的圖磚永遠是空的（0049）           → 第 188 項應 FAIL（0051 起連帶 194）
--   moved_ignores_direction     線的變動判定不看方向（0049）           → 第 189 項應 FAIL
--   moved_ignores_vertices      加點、刪點不算形狀變動（0081）         → 第 238 項應 FAIL
--   landmark_not_generic        地標沒有改走通用編輯（0082）           → 第 119、218、239 項應 FAIL（0082 起全部一起歇業走 edit.feature，地標不能寫就擋）
--   transport_not_generic       交通沒有改走通用編輯（0085）           → 第 176、234、235、236、242 項應 FAIL
--   transport_role_max          交通的中心線又限最多 1 個（0085 拿掉）  → 第 242 項應 FAIL（第 234 項加的第二條自動標單線，上限依單線標記分開算，不受影響）
--   shape_at_line_bbox          形狀的顯示點：線又取外接範圍中心（0086）→ 第 243 項應 FAIL
--   shape_at_area_bbox          形狀的顯示點：面又取外接範圍中心（0086）→ 第 243 項應 FAIL
--   shared_face_twice           共用的路口面道路也畫（0087）           → 第 244 項應 FAIL
--   junction_zoom_own           路口面的出現級不取連結道路的（0087）   → 第 244 項應 FAIL
--   width_no_dissolve           面寬不先融合、各塊周長相加（0087）     → 第 244 項應 FAIL
--   width_keeps_cracks          面寬融合後不閉合接縫（0087）           → 第 244 項應 FAIL
--   junction_blocks_road        結束道路時路口也擋（0087）             → 第 244 項應 FAIL
--   junction_end_keeps_face     結束路口時道路的連結不拿掉（0087）     → 第 244 項應 FAIL
--   junction_cut_elevated       高架、地下的道路也參加路口（0087）     → 第 244 項應 FAIL
--   junction_cut_no_lv4         四級道路蓋在路口面上不扣（0087）       → 第 244 項應 FAIL
--   junction_joint_ok           只有 2 個方向也切（同一條路的接點）（0087）→ 第 244 項應 FAIL
--   junction_no_clip            路口面不限圓內（0087）                 → 第 244 項應 FAIL
--   junction_other_roads        路口面也用沒有交會的道路的重疊（0087） → 第 244 項應 FAIL
--   junction_name_variant       名稱不正規化（台／臺算兩條）（0087）   → 第 244 項應 FAIL
--   shared_link_ok              共用的面可以合併面等（0088）           → 第 245 項應 FAIL
--   shared_split_ok             共用的面可以拆開（0088）               → 第 245 項應 FAIL
--   shared_remove_ok            共用的面可以拿掉（0088）               → 第 245 項應 FAIL
--   shared_road_edit_ok         道路底下可以改共用的路口面（0088）     → 第 245 項應 FAIL
--   junction_expect_unchecked   切路口不比對預覽（0088）               → 第 245 項應 FAIL
--   sharers_include_self        共用者查詢連自己也列（0088）           → 第 245 項應 FAIL
--   search_no_junction          搜尋不回只有面的交通（路口）（0089）   → 第 246 項應 FAIL
--   search_junction_first       搜尋時路口不排在同一級的道路之後（0089）→ 第 246 項應 FAIL
--   merge_junction_msg_off      接合時被合併那筆有路口照舊的訊息（0089）→ 第 246 項應 FAIL
--   transport_area_tile_no_name 交通面的圖磚不帶名稱（0090）           → 第 247 項應 FAIL
--   water_area_tile_no_name     水系面的圖磚不帶名稱（0090）           → 第 247 項應 FAIL
--   filter_type_no_desc         篩選分類不含細類（0091；0092 起在 api.filter_where） → 第 248、249 項應 FAIL
--   filter_guest_attrs          訪客也能用屬性條件（0091；0092 起在 api.filter_where） → 第 248、249 項應 FAIL
--   filter_view_order_off       篩選不把地圖範圍內的排前面（0091）     → 第 248 項應 FAIL
--   filter_hidden_types         瀏覽頁也列不在地圖上顯示的分類（0091；0092 起在 api.filter_where） → 第 248、249 項應 FAIL
--   filter_secondary_class_off  篩選只看主要分類、次要分類符合的不列（0091；0092 起在 api.filter_where） → 第 248 項應 FAIL
--   filter_inview_bbox_off      畫面內符合的不看地圖範圍（0092，先找範圍內形狀的寫法） → 第 249 項應 FAIL
--   filter_inview_exists_bbox_off 畫面內符合的不看地圖範圍（0092，逐筆查的寫法） → 第 249 項應 FAIL
--   filter_inview_cap_off       畫面內符合的超過上限也照給（0092）     → 第 249 項應 FAIL
--   density_off_ignored         算法關閉時地圖也改用最晚級（0093）     → 第 250 項應 FAIL
--   density_width_flat          名稱的字寬全部算 1（半形不算 0.5）（0093） → 第 250 項應 FAIL
--   density_default_off         後台另設顯示設定的細類不補範圍（0093）  → 第 250 項應 FAIL
--   density_view_off            地圖不讀密度結果（0093）               → 第 251 項應 FAIL
--   density_view_any_algo       地圖讀別的算法算出的結果（0093）       → 第 251 項應 FAIL
--   density_lowpath_off         低比例尺路徑不取依密度提前的（0093）   → 第 251 項應 FAIL
--                               （前提：一般路徑的門檻高於 z12；資料裡有主點覆寫到 z12 以下時走一般路徑，這個開關就失效，第 251 項說明裡有門檻）
--   density_no_forced           到了最晚級也不出現（0093）             → 第 252 項應 FAIL
--   density_quota_off           格子配額不限圖示數（0093）             → 第 252 項應 FAIL
--   density_chars_quota_off     格子配額不限名稱字數（0093）           → 第 252 項應 FAIL
--   density_label_overlap_off   格子配額的名稱不檢查重疊（0093）       → 第 252 項應 FAIL
--   density_dist_off            排擠距離不看距離（0093）               → 第 252 項應 FAIL
--   density_rank_reverse        同一級裡 sort_key 大的優先（0093）     → 第 252 項應 FAIL
--   density_recompute_no_diff   重算時沒變的也寫（0093）               → 第 253 項應 FAIL
--   density_recompute_no_delete 重算時不刪已經不在地圖上的結果（0093） → 第 253 項應 FAIL
--   density_no_notify           密度結果表少了清快取的觸發器（0093）   → 第 110 項應 FAIL
--   tile_jit_on                 地標點圖磚函式沒有關 JIT（0094）       → 第 254 項應 FAIL
--   density_apply_no_recompute  後台套用只存參數、不重算（0095）       → 第 255 項應 FAIL
--   density_stale_params_blind  參數改過也不提示整批重算（0095；0096 起在 core.density_stale_reasons） → 第 255 項應 FAIL（第 258 項可能連帶）
--   density_stale_ranges_blind  分類範圍改過也不提示整批重算（0095；0096 起在 core.density_stale_reasons） → 第 255 項應 FAIL
--   density_preview_writes      預覽也寫進結果表（0095）               → 第 255 項應 FAIL
--   density_type_range_ignored  後台改分類範圍沒有寫進去（0095）       → 第 255 項應 FAIL
--   featured_issue_range_off    打開依密度時重要地標的問題仍和分類出現級比（0095） → 第 256 項應 FAIL
--   featured_crowded_cell_off   一格被重要地標占滿不算太擠（0095）     → 第 256 項應 FAIL
--   featured_crowded_close_off  重要地標貼太近不算太擠（0095）         → 第 256 項應 FAIL
--   density_near_all            局部重算把周邊一圈的結果也寫進去（0096） → 第 257 項應 FAIL
--   density_near_no_snapshot    局部重算不更新快照（0096）             → 第 257 項應 FAIL
--   density_tick_no_quiet       存檔後不等安靜時間就重算（0096）       → 第 258 項應 FAIL
--   density_tick_ignores_pending 參數改過還沒套用也照樣重算（0096）    → 第 258 項應 FAIL
--   density_schedule_never_skips 排程沒有異動也整批重算（0096）       → 第 258 項應 FAIL
--   georef_any_owner            讀定位檔不看擁有者，讀得到別人的（0098） → 第 259 項應 FAIL
--   georef_origin_dropped       一般的儲存把匯入時記的出處清掉（0098）   → 第 259 項應 FAIL
--   georef_no_log               定位檔沒有異動紀錄（0098）             → 第 259 項應 FAIL
--   georef_missing_no_passes    控制點沒有點號也過關（`<>` 遇到 NULL，0098） → 第 260 項應 FAIL
--   georef_no_range             來源點在影像外也過關（0098）           → 第 260 項應 FAIL
--   georef_app_reads_table      fgis_app 可以直接讀定位檔的表（0098）  → 第 261 項應 FAIL
--   georef_put_public           存定位檔的函式人人可執行（0098）       → 第 261 項應 FAIL
--   tile_filter_pushdown        地標面圖磚函式拿掉 OFFSET 0（0099）    → 第 262 項應 FAIL
--   line_single_eager           單線 view 的換面級改回攤平的 JOIN（0099） → 第 263 項應 FAIL
--   tile_cache_ignored          pub.tile_* 不看預先做好的（0100）      → 第 264 項應 FAIL
--   tile_dirty_off              改圖徵不標要重做的格（0100）           → 第 265 項應 FAIL
--   tile_dirty_no_relation      不連有關係的圖徵一起重做（0100）       → 第 265 項應 FAIL
--   tile_all_off                全面性的設定改了不全部重做（0100）     → 第 266 項應 FAIL
--   tile_build_empty            補做時每一格都當成空的（0100）         → 第 267 項應 FAIL
--   tile_cache_public           快取表人人可讀（0100）                 → 第 268 項應 FAIL
--   tile_sql_language           地標面的圖磚計算函式改回 LANGUAGE sql（0101） → 第 269 項應 FAIL
--   tile_mark_jit_on            標記要重做的格的函式沒有關 JIT（0100）  → 第 270 項應 FAIL
--   tile_app_no_schema          後端進不了 tile schema（0102 之前）     → 第 268 項應 FAIL
--   search_big_class_featured   搜尋：很多筆分類比對的查表不帶重要地標（0103） → 第 271 項應 FAIL
--   search_sql_language         搜尋函式改回 LANGUAGE sql（0104）       → 第 272 項應 FAIL
--   georef_list_any_owner       列出定位檔不看擁有者（0105）           → 第 273 項應 FAIL
--   georef_delete_any_owner     刪除定位檔不看擁有者（0105）           → 第 273 項應 FAIL
--   georef_vector_range         向量檔的來源點也檢查範圍（負的被擋，0106） → 第 274 項應 FAIL
--   georef_vector_info_unchecked 向量檔的檔案資訊不檢查（0106）         → 第 274 項應 FAIL
--   georef_vector_no_utm        讀入坐標系統不收 UTM（0132）            → 第 274 項應 FAIL
--   georef_vector_any_srs       讀入坐標系統什麼代碼都收（0132）        → 第 274 項應 FAIL
--   georef_list_no_vector       清單沒有向量檔的檔案資訊（0106）       → 第 274 項應 FAIL
--   georef_keep_off             存檔後不刪超過份數的（0106）           → 第 275 項應 FAIL
--   georef_keep_by_created      依建立時間刪（再存一次的舊份被擠掉，0106） → 第 275 項應 FAIL
--   georef_keep_all_owners      刪超過份數的不看擁有者（0106）         → 第 275 項應 FAIL
--   name_en_check_off           其他名稱又能存 en（0107）              → 第 276 項應 FAIL
--   name_en_tile_landmark       地標點的圖磚不帶英文名稱（0107）       → 第 277 項應 FAIL
--   name_en_tile_building       建物的圖磚不帶英文名稱（0107）         → 第 277 項應 FAIL
--   name_en_edit_ignored        通用編輯修改時不寫英文名稱（0107）     → 第 278 項應 FAIL
--   name_en_clone_lost          截斷、拆開的新一筆沒有英文名稱（0107） → 第 279 項應 FAIL
--   ui_messages_unchecked       語言檔的內容不檢查格式（0108）         → 第 280 項應 FAIL
--   ui_language_delete_base     繁體中文、英文也能刪（0108）           → 第 281 項應 FAIL
--   ui_language_seed_overwrite  初始內容覆蓋已有的語言檔（0108）       → 第 281 項應 FAIL
--   ui_locale_no_grant          後端改不了帳號的語言（0108）           → 第 282 項應 FAIL
--   status_name_en_missing      有狀態沒有英文名稱（0109）             → 第 283 項應 FAIL
--   i18n_names_all_towns        英文名稱對照回全國的鄉鎮市區（0109）   → 第 284 項應 FAIL
--   i18n_names_public           英文名稱對照開放給所有角色（0109）     → 第 284 項應 FAIL
--   attr_name_en_null_clears    後台修改時沒帶英文名稱就清掉（0109）   → 第 285 項應 FAIL
--   layer_name_en_null_clears   圖層修改時沒帶英文名稱就清掉（0109）   → 第 285 項應 FAIL
--   tile_names_still_all        只改英文名稱也全部重做圖磚（0109）     → 第 286 項應 FAIL
--   tile_names_ignore_all       全面設定表的更新都不重做圖磚（0109）   → 第 286 項應 FAIL
--   district_names_missing      少一個村里的英文名稱（0109）           → 第 287 項應 FAIL
--   ui_change_off               語言檔的內容改了不記名詞變更（0110）   → 第 288 項應 FAIL
--   ui_change_en_counts         只改英文對照也算名詞變更（0110）       → 第 288 項應 FAIL
--   ui_change_filter_ignored    變更紀錄的文字篩選沒作用（0110）       → 第 288 項應 FAIL
--   ui_change_app_delete        後端刪得掉名詞變更紀錄（0110）         → 第 289 項應 FAIL
--   landmark_area_tile_no_name  地標範圍與區塊的圖磚不帶名稱（0111）   → 第 290 項應 FAIL
--   export_role_open            匯出不檢查角色（0112）                 → 第 294 項應 FAIL
--   export_view_no_bbox         匯出「目前畫面」不看範圍（0112）       → 第 293 項應 FAIL
--   export_layer_filter_off     匯出不管選了哪些圖層（0112）           → 第 291 項應 FAIL
--   export_code_label_off       代碼型屬性不換成選項名稱（0112）       → 第 292 項應 FAIL
--   export_geojson_crs          匯出的幾何又附 crs（0113）             → 第 292 項應 FAIL
--   place_names_no_village      行政區名稱不給村里（0114）             → 第 295 項應 FAIL
--   perm_no_expand              進階不含一般（0115）                   → 第 296 項應 FAIL
--   perm_escalation_open        可以給出比自己多的權限（0115）         → 第 297 項應 FAIL
--   perm_keep_admin_off         最後一個進階管理者可以停用（0115）     → 第 298 項應 FAIL
--   perm_app_write              後端可以直接寫群組的表（0115）         → 第 299 項應 FAIL
--   perm_manage_over            可以改權限比自己多的帳號（0115）       → 第 300 項應 FAIL
--   perm_gis_no_view            GIS 運算不含檢視（0116）               → 第 301 項應 FAIL
--   sens_type_no_inherit        上層分類機敏、細類不跟著（0117）       → 第 302 項應 FAIL
--   sens_layer_off              圖層的機敏不算（0117）                 → 第 303 項應 FAIL
--   sens_mark_off               逐筆標記不算（0117）                   → 第 304 項應 FAIL
--   sens_set_open               誰都能設機敏（0117）                   → 第 305 項應 FAIL
--   sens_pub_open               pub 的地標點不過濾機敏（0118）         → 第 306 項應 FAIL
--   sens_api_open               api 讀的圖徵 view 不過濾機敏（0118）   → 第 307 項應 FAIL
--   sens_attr_open              受限欄位照樣列出（0118）               → 第 308 項應 FAIL
--   sens_tile_r_all             機敏圖磚沒有限定只看機敏的（0118）     → 第 309 項應 FAIL
--   sens_actor_scope            有進階檢視的操作者也只看公開的（0120） → 第 310 項應 FAIL
--   sens_edit_read_open         編輯頁依編號讀的函式不擋機敏（0120）   → 第 311 項應 FAIL
--   sens_guard_off              機敏圖徵誰都能改（0120）               → 第 312 項應 FAIL
--   sens_guard_after_off        一般編輯者能加機敏的分類（0120）       → 第 312 項應 FAIL
--   sens_attr_guard_off         受限欄位誰都能改（0120）               → 第 313 項應 FAIL
--   sens_comove_off             看不到的機敏形狀不跟著移（0120）       → 第 314 項應 FAIL
--   sens_stats_opts_off         機敏清單沒有自動分析與不縮表的設定（0121） → 第 315 項應 FAIL
--   split_no_edit_page          四種編輯權限都不算「能進編輯頁」（0122）   → 第 316 項應 FAIL
--   split_r_no_feat_edit        進階編輯者不含編輯系統圖徵（0122）         → 第 316、317 項應 FAIL
--   split_feat_edit_open        沒有編輯系統圖徵的帳號也能改（0122）       → 第 317 項應 FAIL
--   split_export_open           沒有匯出系統圖徵的帳號也能匯出（0122）     → 第 318 項應 FAIL
--   split_export_scope_view     只有進階檢視就匯得出機敏（0122）           → 第 318 項應 FAIL
--   split_export_sql_open       匯出的查詢本身不問 feat_export（0123）     → 第 319 項應 FAIL
--   split_georef_put_open       沒有編輯臨時圖層的帳號也能存定位檔（0123） → 第 320 項應 FAIL
--   split_georef_delete_open    沒有編輯臨時圖層的帳號也能刪定位檔（0123） → 第 320 項應 FAIL
--   signup_closed_open          公開申請關閉時也能申請（0124）             → 第 321 項應 FAIL
--   signup_cap_open             待核准的申請滿了也能申請（0124）           → 第 321 項應 FAIL
--   signup_name_dup             後台建帳號可以用申請中的名稱（0124）       → 第 321 項應 FAIL
--   signup_approve_any          不是進階管理者也能核准申請（0124）         → 第 322 項應 FAIL
--   invite_reuse                邀請連結可以用第二次（0124）               → 第 323 項應 FAIL
--   invite_expired_ok           過期的邀請連結也能用（0124）               → 第 323 項應 FAIL
--   invite_escalate             產生者被停用後邀請照樣能用（0124）         → 第 323 項應 FAIL
--   signup_setting_rebuilds     改申請的系統參數也讓圖磚全部重做（0124）   → 第 325 項應 FAIL
--   signup_tables_readable      後端能直接讀申請與邀請表（0124）           → 第 321、324 項應 FAIL
--   email_direct_ok             後端可以不經確認信直接寫 email（0125）     → 第 326 項應 FAIL
--   email_gate_off              沒填 email 也不用先填（0125）              → 第 326 項應 FAIL
--   email_token_reuse           確認連結可以用第二次（0125）               → 第 327 項應 FAIL
--   email_token_expired_ok      過期的確認連結也能用（0125）               → 第 327 項應 FAIL（第 329 項連帶：smoke-em-b 過期的連結被接受）
--   signup_unverified_listed    email 沒確認的申請也進待核准清單（0125）   → 第 328 項應 FAIL
--   signup_email_dup            申請可以用別的帳號的 email（0125）         → 第 328 項應 FAIL
--   reset_reuse                 重設密碼的連結可以用第二次（0125）         → 第 329 項應 FAIL
--   reset_keeps_sessions        重設密碼後其他裝置不登出（0125）           → 第 329 項應 FAIL
--   notify_all_users            通知寄給所有填了 email 的帳號（0125）      → 第 330 項應 FAIL
--   mail_tables_readable        後端能直接讀連結與寄信紀錄表（0125）       → 第 331 項應 FAIL
--   account_locale_dropped      核准、邀請建的帳號沒記介面語言（0126）     → 第 322、323 項應 FAIL
--   search_line_featured_off    搜尋時重要的道路不排前面（0127）           → 第 332 項應 FAIL
--   attribution_no_geom         來源標示不看幾何的來源（0128）             → 第 333 項應 FAIL
--   attribution_no_external     來源標示不看外部識別碼的來源（0128）       → 第 333 項應 FAIL
--   attribution_all_status      來源標示把不可見（規劃、歇業）的圖徵也算進來（0128） → 第 333 項應 FAIL
--   home_setting_rebuilds       改起始位置（view.*）的系統參數也讓圖磚全部重做（0129） → 第 334 項應 FAIL
--   local_srid_no_taiwan        當地投影不認臺灣、一律用 UTM（0130）              → 第 335 項應 FAIL
--   area_planar                 面積改成直接在輸入的坐標上算（4326 時單位變成平方度；0130） → 第 336 項應 FAIL
--   local_crs_any               帳號的當地坐標系統不檢查（0130）                  → 第 337 項應 FAIL
--   store_no_srid_ok            沒有坐標系統的幾何也收（0131）                    → 第 338 項應 FAIL
--   union_no_grid               融合失敗時不修正、不改用格子重算（0131）          → 第 341 項應 FAIL
--   dwithin_degrees             容許距離直接在經緯度上比（0131）                  → 第 339 項應 FAIL
--   near_key_degrees            依遠近排序不管緯度（0131）                        → 第 339 項應 FAIL
--   query_box_no_buffer         圖磚的查詢範圍北邊沒有緩衝（0131）                → 第 340 項應 FAIL
--   enqueue_extent              全部重做排整個外框的格（0133；0131 的做法）       → 第 266、342 項應 FAIL
--   enqueue_skips_cells         全部重做漏掉一部分有資料的格（0133）              → 第 266、342 項應 FAIL
--   enqueue_huge                特大的形狀也排格（0133）                          → 第 343 項應 FAIL
--   mark_huge                   存檔時展開特大形狀蓋到的格（0133）                → 第 343 項應 FAIL
--   search_near_taiwan          搜尋只在臺灣依遠近排（0133）                      → 第 344 項應 FAIL
--   tile_bounds_taiwan          圖磚來源的說明只有臺灣（0133）                    → 第 345 項應 FAIL
--   georef_srid_unchecked       不認得的目標坐標系統不擋（0134）                  → 第 346 項應 FAIL
--   georef_srid_update_lost     再存一次沒換目標坐標系統（0134）                  → 第 346 項應 FAIL
--   georef_srid_default_utm     沒帶目標坐標系統時不是 3826（0134）               → 第 346 項應 FAIL
--   georef_json_no_srid         讀定位檔沒帶目標坐標系統（0134）                  → 第 346 項應 FAIL
--   georef_list_no_srid         定位檔清單沒帶目標坐標系統（0134）                → 第 346 項應 FAIL
--   plane_crs_any               平面坐標系統收 TWD67、經緯度（0134）              → 第 346 項應 FAIL
--   import_check_writes         試算真的寫進去（0135）                            → 第 347 項應 FAIL
--   import_dup_off              試算不找疑似重複（0135）                          → 第 347 項應 FAIL
--   import_role_any             面一律當範圍（建物面），不看分類允許的形狀（0135） → 第 347 項應 FAIL
--   import_srid_any             不認得的坐標系統也收（0135）                      → 第 347 項應 FAIL
--   import_src_manual           匯入的來源記成 manual（0135）                     → 第 348 項應 FAIL
--   review_direct_write         審查流程打開時照樣可以直接寫入（0137）            → 第 354 項應 FAIL
--   review_replay_new_id        重做時新圖徵用新編號（0137）                      → 第 354 項應 FAIL
--   review_edit_submitted       送審後還能再加修改（0137）                        → 第 355 項應 FAIL
--   review_approve_noop         核可時沒有重做（0137）                            → 第 355 項應 FAIL
--   review_inline_rescan        參數值裡的 $n 被再換一次（0137）                  → 第 357 項應 FAIL
--   review_no_edit_page         只有審查權限進不了編輯頁（0138）                  → 第 358 項應 FAIL
--   review_import_writes        開關打開時匯入的列真的寫進去（0139）              → 第 359 項應 FAIL
--   review_import_noop          核可匯入時沒寫入暫存的列（0139）                  → 第 359 項應 FAIL
--   review_mail_self            送審的通知也寄給編輯者自己（0139）                → 第 360 項應 FAIL
--   review_mail_sens            機敏的批次也寄給沒有 review_r 的審查者（0139）    → 第 360 項應 FAIL
--   review_diff_as_caller       前後對照以審查者身分重做（0139）                  → 第 361 項應 FAIL
--   review_import_read          匯入批次清單改回 require_actor（0140）           → 第 362 項應 FAIL
--   import_info_anyone          撤銷回傳的批次資訊誰都看得到（0140）             → 第 363 項應 FAIL
--   identity_disabled_ok        停用的帳號照樣能用 Google 登入（0141）            → 第 364 項應 FAIL
--   identity_other_user         綁定清單列出別人的（0141）                        → 第 364 項應 FAIL
--   identity_last_ok            唯一的登入方式也能解除（0141）                    → 第 365 項應 FAIL
--   identity_table_readable     後端能直接讀外部帳號表（0141）                    → 第 366 項應 FAIL
--   identity_log_full           異動紀錄記整列（含識別碼與 email；0141）          → 第 366 項應 FAIL
--   identity_reset_keeps        忘記密碼重設後外部登入還在（0141）                → 第 367 項應 FAIL
--   gsignup_closed_open         沒開放時也能用 Google 建立帳號（0142）            → 第 368 項應 FAIL
--   gsignup_no_cap              用 Google 建立帳號沒有上限（0142）                → 第 368 項應 FAIL
--   gsignup_editor              用 Google 建立的進編輯者群組（0142）              → 第 368 項應 FAIL
--   gsignup_email_merge         email 和現有帳號相同也照建（0142）                → 第 369 項應 FAIL
--   gsignup_email_trusted       不能擔保的 email 直接算確認過（0142）             → 第 369 項應 FAIL
--   gsignup_disabled_again      停用的人用同一個 Google 再建一個（0142）          → 第 369 項應 FAIL
--   gsignup_reset_unlinks       第一次設密碼時解除 Google 綁定（0142）            → 第 370 項應 FAIL
--   view_shapes_by_id           超過上限時照編號留、不是靠近中心的（0143）      → 第 371 項應 FAIL
--   view_shapes_total_cut       總數只算留下來的（0143）                        → 第 371 項應 FAIL
--   view_shapes_inactive        沒勾也列出歇業、已消失的（0143）                → 第 371 項應 FAIL
--   view_shapes_merged          列出已合併的（0143）                            → 第 371 項應 FAIL
--   view_shapes_sens_open       總數把看不到的機敏圖徵也算進去（0143）          → 第 372 項應 FAIL
--   identity_stale_password     驗過密碼後密碼被換掉，照樣能綁（0141）          → 第 364 項應 FAIL
--   identity_clear_anyone       沒有權限的人也能清掉別人的外部登入（0141）        → 第 367 項應 FAIL
--   reimport_overwrite_manual   重新匯入蓋掉人工改過的欄位（0136）                → 第 351 項應 FAIL
--   reimport_attr_overwrite     重新匯入蓋掉人工改過的分類屬性（0136）            → 第 351 項應 FAIL
--   reimport_no_restore         撤銷時不還原更新前的值（0136）                    → 第 353 項應 FAIL
--   reimport_resolve_noop       採用新值只改狀態、沒寫進去（0136）                → 第 352 項應 FAIL
--   import_row_no_savepoint     一列錯整段退回（0135）                            → 第 348 項應 FAIL
--   import_undo_anyone          別人的批次也能撤銷（0135）                        → 第 349 項應 FAIL
--   import_undo_changed_ok      匯入後改過的也刪（0135）                          → 第 350 項應 FAIL
--   （0085 拿掉的開關：route_frozen_off、search_member_hidden 改的路線成員表不在了；generic_gate_open、options_water_lmk
--     0085 起內建圖層全部打開，沒有「還沒改走通用編輯」的對象）
--   located_in_ignored          修改時不寫坐落於（0082）               → 第 239 項應 FAIL
--   located_any_target          坐落於的對象不檢查是不是建物（0082）   → 第 239 項應 FAIL
--   located_with_site_ok        有區塊的也能設坐落於（0082）           → 第 239 項應 FAIL
--   site_with_located_ok        坐落於中的也能加區塊（0082）           → 第 239 項應 FAIL
--   save_no_confirm             存檔不確認自動配對的坐落於（0082）     → 第 239 項應 FAIL
--   options_no_role_layers      選單的分類沒有各角色的編輯圖層（0083） → 第 240 項應 FAIL
--   landmark_area_link_off      建物↔地標範圍沒有預設連動（0083）     → 第 240 項應 FAIL
--   single_tile_public          單線圖磚開放給所有角色（0049）         → 第 190 項應 FAIL
--   single_default_off          只畫線的新水系不預設單線（0049；0077 起是通用規則 edit.default_single） → 第 191 項應 FAIL
--   split_drops_single          拆出去的段不沿用單線標記（0049；0077 起是 edit.shape_split） → 第 191 項應 FAIL
--   cut_outside_not_single      面外那段不標單線（0050）               → 第 192 項應 FAIL
--   cut_no_orient               切開後不把方向轉回原本的（0050）       → 第 192 項應 FAIL
--   cut_min_ignored             面外只有毛邊也切（0050）               → 第 192 項應 FAIL
--   shape_width_stale           改面的形狀後寬度不重算（0051）         → 第 193 項應 FAIL（0052 起連帶 196）
--   shape_zoom_ignores_setting  換成面的級別不看系統參數（0051）       → 第 193 項應 FAIL
--   surface_zoom_floor_only     面的出現級只看分類、不看寬度（0051）   → 第 193 項應 FAIL（0052 起連帶 196）
--   shape_zoom_no_centerline    只有面的（池塘）也依寬度延後（0051）   → 第 193 項應 FAIL
--   overview_missing            縮小時不畫中心線（0051）               → 第 194 項應 FAIL（0052 起連帶 196）
--   overview_past_switch        縮小時的線畫到換成面的那一級（0051）   → 第 194 項應 FAIL（0052 起連帶 196）
--   road_zoom_kept              道路中心線還存著自己的出現級（0051）   → 第 195 項應 FAIL
--   road_not_regraded           有級別的道路留在市區道路（0051）       → 第 195 項應 FAIL
--   setting_no_notify           改系統參數不清圖磚快取（0051）         → 第 110 項應 FAIL
--   manual_ignored              手動指定的換成面級別沒有作用（0052）   → 第 196 項應 FAIL
--   manual_no_range             手動指定不檢查 z10～z22（0052）        → 第 196 項應 FAIL
--   manual_not_saved            編輯頁的手動值沒寫進圖徵（0052）       → 第 196 項應 FAIL
--   cut_no_length_check         截斷不檢查總長度（0053；0077 起是 edit.shape_cut） → 第 197 項應 FAIL
--   cut_drops_single            截斷出來的線不沿用單線標記（0053；0077 起是 edit.shape_cut） → 第 197 項應 FAIL
--   cut_same_feature            截斷出來的線留在同一筆（0059 之前；0077 起是 edit.shape_cut） → 第 197 項應 FAIL
--   cut_no_copy_names           截斷出來的那筆不複製名稱（0059）       → 第 197 項應 FAIL
--   cut_no_group                截斷出來的那筆不複製所屬的 Group（0059） → 第 197 項應 FAIL
--   join_keeps_b                接合後後選的線還連著（0053；0077 起是 edit.shape_join） → 第 198 項應 FAIL
--   join_no_drop_version        接合不同筆時不比對後選那筆的版本號（0059；0077 起是 edit.check_versions） → 第 199 項應 FAIL
--   lmk_bldg_active             地標性建物沒有淘汰（0054 之前）         → 第 200 項應 FAIL
--   lmk_point_prefilter_primary 地標點的先篩只看主分類（漏掉主點是古蹟的建物） → 第 77、148 項應 FAIL
--   lmk_footprint_allowed       地標類的分類允許 footprint（0055 之前）  → 第 205 項應 FAIL
--   （link_footprint_allowed：0083 拿掉 edit.link_footprint，「範圍」不在編輯頁了；第 98 項改驗地標加建物面擋下）
--   bld_point_off               重要建物不畫代表點（0056 之前）          → 第 206 項應 FAIL
--   bld_point_past_face         重要建物的點畫到建物面標名稱之後         → 第 206 項應 FAIL
--   line_featured_off           中心線的出現級不看重要地標               → 第 207 項應 FAIL
--   line_label_featured_off     中心線的名稱級不看重要地標               → 第 207 項應 FAIL
--   single_featured_off         單線的出現級不看重要地標                 → 第 207 項應 FAIL
--   tile_zoom_lines_off         圖層最小出現級只計入地標類的重要地標     → 第 207 項應 FAIL
--   set_featured_no_building    後台不能把建物設成重要地標（0056 之前）  → 第 208 項應 FAIL
--   brief_no_building           後台地圖點到建物查不到                   → 第 134 項應 FAIL
--   geom_role_by_primary        幾何角色改回依圖徵的主分類（0054 之前） → 第 201 項應 FAIL
--   fg_delete_unchecked         刪幾何連結不重新檢查（0054 之前）      → 第 201 項應 FAIL
--   building_style_by_primary   建物面的樣式依圖徵的主分類（0054 之前） → 第 202 項應 FAIL
--   landmark_face_any_class     主分類是地標的圖徵，所有面都算地標的面（0054 之前） → 第 202 項應 FAIL
--   building_face_count_off     不檢查建物面最多一個（0054；0059 起連唯一索引、0074 起連建物面的角色數量規則一起拿掉；0079 起只剩地標的角色數量規則；0082 起地標也不限，沒有對象了，不用再跑） → 第 202 項應 FAIL（0082 之前）
--   building_attrs_primary_only 建物面的屬性只讀主分類那一列（0054 之前） → 第 202 項應 FAIL
--   reclass_geom_class_off      後台合併分類時幾何的分類不跟著換（0054） → 第 204 項應 FAIL
--   one_shape_index_off         拿掉「同一種角色只有一個形狀」（0059 的唯一索引；0074 起是角色數量規則；0085 起測地標的主點） → 第 211、239 項應 FAIL（239 驗地標第二個主點擋）
--   split_dup_geom              拆開時同一個形狀可以列兩次（0059；0077 起是 edit.shape_split） → 第 211 項應 FAIL
--   dissolve_lines_no_merge     合成一個形狀時線不接起來（0059）       → 第 212 項應 FAIL
--   center_split_drops_outs     已有單線形狀時，切開的面外那段沒有併進去（0059） → 第 212 項應 FAIL
--   relations_no_history        關係樹不列歷史關係（0061）             → 第 213 項應 FAIL
--   group_self_unchecked        Group 的加入、解除不比對面板那一筆的版本號（0061） → 第 214 項應 FAIL
--   group_off_silent            解除不存在的 Group 關係不擋（0061）     → 第 214 項應 FAIL
--   dup_keeps_relations         標為重複時自己的歸屬於、坐落於不結束（0061） → 第 215 項應 FAIL
--   dup_children_ok             底下還有子圖徵也能標為重複（0061）     → 第 215 項應 FAIL
--   dup_unmark_keeps_end        取消重複不清掉結束日期（0061）         → 第 215 項應 FAIL
--   reject_ends_relation        從建物解除坐落於改成結束關係（不記否決；0061） → 第 216 項應 FAIL
--   reject_no_version           從建物解除坐落於不比對地標的版本號（0061） → 第 216 項應 FAIL
--   close_counts_buildings      父圖徵歇業時建物子圖徵也擋（0062）     → 第 218 項應 FAIL
--   parts_list_buildings        「全部一起歇業」的清單列出建物（0062） → 第 218 項應 FAIL
--   close_keeps_bldg_group      父圖徵歇業時建物的 Group 不結束（0062） → 第 218 項應 FAIL
--   history_no_group            關係樹的歷史不列已結束的 Group（0062） → 第 218 項應 FAIL
--   shapes_no_effective_type    形狀沒設分類時不沿用圖徵的主分類（0063） → 第 219 項應 FAIL
--   shapes_area_from_3857       形狀的面積改在 3857 上量（0063）       → 第 219 項應 FAIL
--   options_no_roles            選項的地標分類不帶允許的形狀角色（0063） → 第 220 項應 FAIL
--   building_short_ignored      修改時不寫簡稱（0064；0080 起是通用的 edit.trg_feature） → 第 221 項應 FAIL
--   building_from_ignored       修改時開始日期不寫（0064；0080 起是通用的 edit.trg_feature） → 第 221 項應 FAIL
--   water_from_ignored          水系修改時開始日期不寫（0064；0077 起是 edit.feature） → 第 221 項應 FAIL
--   building_close_no_date      改為已消失時不補結束日期（0064；0080 起是通用的 edit.trg_feature） → 第 221 項應 FAIL
--   search_no_id                搜尋不認「#編號」（0065）              → 第 222 項應 FAIL
--   search_id_bare              沒有 # 的純數字也當編號（0065）        → 第 222 項應 FAIL
--   locate_no_duplicate         編輯頁用編號找時不說重複於誰（0065）   → 第 223 項應 FAIL
--   locate_active_only          編輯頁用編號只找得到使用中的（0065）   → 第 223 項應 FAIL
--   outline_any_status          外框不看圖徵在不在地圖上（0066）       → 第 224 項應 FAIL
--   outline_child_any_status    外框的子圖徵不看在不在地圖上（0066）   → 第 224 項應 FAIL
--   outline_no_children         外框不帶 Group 子圖徵（0066）          → 第 224 項應 FAIL
--   select_style_deletable      選取外框的系統樣式可以刪（0066）       → 第 225 項應 FAIL
--   outline_no_point_style      外框的點不帶樣式代碼（0067）           → 第 226 項應 FAIL
--   outline_point_twice         地圖上有點的主點又回一次（0067）       → 第 226 項應 FAIL
--   merge_area_no_snap          合併面不先吸附（留縫，0068；0080 起是通用的 edit.shape_merge_area） → 第 227 項應 FAIL
--   merge_area_point_touch_ok   合併面只碰到一點也合（0068；0080 起是通用的 edit.shape_merge_area） → 第 227 項應 FAIL
--   merge_area_no_move_located  合併面不搬坐落於（0068）               → 第 227 項應 FAIL
--   merged_needs_shapes         已合併、沒有形狀的建物仍要建物面（0068） → 第 227 項應 FAIL
--   collect_no_move_located     併成多塊不搬坐落於（0069；0080 起是通用的 edit.shape_collect） → 第 228 項應 FAIL
--   split_building_take_all_ok  建物拆開可以全部拿走（0069；0080 起是通用的 edit.shape_split） → 第 229 項應 FAIL
--   split_building_no_copy      建物拆開不複製屬性（0069；0080 起是通用的 edit.shape_split） → 第 229 項應 FAIL
--   nogeom_shape_ok             沒有幾何的圖徵可以有形狀（0070）       → 第 230 項應 FAIL
--   nogeom_building_ok          沒有幾何的建物不擋（0070）             → 第 230 項應 FAIL
--   search_no_group             搜尋找不到沒有幾何的圖徵（0070）       → 第 230 項應 FAIL
--   members_any_status          成員不看在不在地圖上（0070）           → 第 230 項應 FAIL
--   locate_nogeom_no_pos        編號定位沒有幾何的沒有位置（0070）     → 第 230 項應 FAIL
--   bare_not_generic            沒有幾何的不能用通用編輯寫入（0078）   → 第 230、231 項應 FAIL
--   bare_new_name_empty_ok      新增沒有幾何的不填名稱也可以（0070；0078 起是 edit.trg_feature） → 第 230 項應 FAIL
--   bare_building_ok            沒有幾何的改成建物分類不先擋（0071；0078 起是 edit.trg_feature） → 第 231 項應 FAIL
--   bare_name_empty_ok          沒有幾何的名稱可以清空（0071；0078 起是 edit.trg_feature） → 第 231 項應 FAIL
--   bare_class_one_kind         沒有幾何的主分類只能在原本的主要分類底下（0071；0078 起是 edit.trg_feature） → 第 231 項應 FAIL
--   bare_end_with_members       有成員時可以改成歇業（0071；0078 起是 edit.trg_feature） → 第 231 項應 FAIL
--   bare_delete_with_members    有成員時可以刪除（0071；0078 起是 edit.trg_feature）               → 第 231 項應 FAIL
--   building_not_generic        建物沒有改走通用編輯（0079）           → 第 183、237 項應 FAIL
--   building_min_off            主分類是建物、沒有建物面也不擋（0079） → 第 10、237 項應 FAIL
--   building_part_single        pub.building 只取第一個建物面、不合成 Multi（0079） → 第 237 項應 FAIL
--   building_one_footprint      建物的建物面最多一個（0079 之前的角色數量規則） → 第 237 項應 FAIL
--   layer_link_any              圖層連動不檢查第一個圖層能不能設定（0079） → 第 237 項應 FAIL
--   options_no_layer_links      編輯頁的選單沒有圖層連動（0079）       → 第 237 項應 FAIL
--   extra_no_hidden             新圖層不排除不顯示的分類（0072）       → 第 232 項應 FAIL
--   extra_label_with_shape      面的名稱跟著形狀才出現（0072）         → 第 232 項應 FAIL
--   layer_main_builtin_ok       內建的主要分類可以改指圖層（0072）     → 第 232 項應 FAIL
--   layer_off_with_mains        還收著主要分類的圖層可以停用（0072）   → 第 232 項應 FAIL
--   search_no_extra             搜尋找不到新圖層的圖徵（0072）         → 第 232 項應 FAIL
--   extra_shape_no_name         新圖層的形狀不帶名稱（0073）           → 第 233 項應 FAIL
--   towns_touch                 搜尋的經過的區把相接也算進去（0073）   → 第 233 項應 FAIL
--   members_towns_touch         成員查詢的經過的區把相接也算進去（0073）→ 第 233 項應 FAIL
--   role_rule_off               不檢查角色數量的最多（0074）           → 第 211、239 項應 FAIL（0082 起地標的區塊、建物面不限，第 174、202 項不受影響；239 驗第二個主點）
--   role_min_off                不檢查角色數量的最少（0074）           → 第 234 項應 FAIL
--   shape_version_unchecked     改形狀不比對形狀的版本號（0074）       → 第 177、234 項應 FAIL
--   remove_last_shape_ok        可以拿掉最後一個形狀（0074）           → 第 234 項應 FAIL
--   end_status_fixed            結束時一律改成已消失、不看主要分類（0074）→ 第 234、235 項應 FAIL
--   options_no_layer_types      編輯頁的選單沒有新圖層與水系的分類（0075） → 第 183、203、220、235、239 項應 FAIL（203 0080 起、220 0077 起、239 0082 起都讀 layerTypes）
--   shape_room_off              角色數量有空位也當成沒有（0076：併成多塊收進 Multi、Merge 聯集） → 第 236 項應 FAIL
--   shape_main_any              跨兩筆的形狀操作不檢查主要分類（0076）  → 第 236 項應 FAIL
--   shape_cut_no_clone          截斷出來的新的一筆不複製屬性（0076）    → 第 236 項應 FAIL
--   shape_join_gap_ignored      接合不檢查端點接在一起（0076）          → 第 198、236 項應 FAIL
--   shape_collect_touch_ok      相接的面也能併成多塊（0076）            → 第 236 項應 FAIL
--   collect_line_touching_ok    端點相接的線也能併成多塊（0069；0077 起是 edit.shape_collect） → 第 228 項應 FAIL
--   main_change_ok              主分類可以改到別的主要分類（0074）     → 第 147、203、234 項應 FAIL（147、203 0080 起建物改分類也走它；
--                               原本的 building_type_any 改壞的 core.building_type_class 0084 拿掉）
--   shape_role_unchecked        加形狀不檢查分類允許的角色（0074；改由提交時的完整性檢查擋） → 第 234 項應 FAIL
--   occupants_unchecked         結束時不檢查坐落在它的使用中圖徵（0074）→ 第 102、234 項應 FAIL（102 0080 起建物拆除也走它；
--                               原本的 edit_demolish_unchecked 改壞的 edit.check_building_free 0083 拿掉）
--   search_public      搜尋函式開放給所有角色執行                → 第 89 項應 FAIL
--   search_no_escape   查詢字的 %、_ 不跳脫                      → 第 90 項應 FAIL
--   search_bypass_building_view 建物不經 pub.building、改讀全部建物（不看分類是否顯示） → 第 91 項應 FAIL
--   （第 92～119 項 0083 起經 edit.feature；下面這些開關改的是 edit.trg_feature、edit.set_located_in，原本是 edit.trg_landmark、edit.set_link）
--   edit_no_relation   新增地標時不建立與建物的關係          → 第 92 項應 FAIL（之後依賴它的項目可能連帶 FAIL 或無法驗證）
--   edit_source_spoof  觸發器不固定來源（呼叫端可假冒匯入來源） → 第 92 項應 FAIL
--   edit_integrity_invoker 完整性檢查改回查詢者身分（提交時 fgis_app 讀不到 core） → 第 92 項起應 FAIL
--   edit_no_history    改名不留舊名                          → 第 93 項應 FAIL
--   edit_no_version_check 版本號不符也放行                   → 第 94 項應 FAIL
--   edit_base_optional 沒填 base_version 也放行（NULL 被 <> 放過） → 第 94 項應 FAIL
--   edit_bump_twice    一次儲存版本號可能 +2                  → 第 93、95 項應 FAIL
--   edit_reorder_counts 次要分類只換順序也算修改             → 第 95 項應 FAIL
--   edit_delete_real   地標刪除時真的刪掉                    → 第 96 項應 FAIL
--   edit_reopen_keep_end 重新營業不清結束日期                → 第 97 項應 FAIL
--   edit_geom_exact    形狀相差一點點也算修改                → 第 101、121 項應 FAIL
--   edit_no_confirm    儲存不確認自動配對的坐落於            → 第 104 項應 FAIL
--   edit_no_actor      沒有操作者也能寫入                    → 第 105 項應 FAIL
--   edit_grant_core    fgis_app 可直接寫 core                → 第 105 項應 FAIL
--   today_tw_utc       「今天」改用 UTC                       → 第 106 項應 FAIL
--   options_footprint_all 選單說每個分類都能以建物為範圍     → 第 109 項應 FAIL
--   dup_status_menu    狀態選單列出「重複」（0058）            → 第 109 項應 FAIL
--   edit_rejected_stays 被否決的配對重選同一棟沒有恢復        → 第 112 項應 FAIL
--   edit_delete_inactive 已不顯示的地標還能「刪除」            → 第 114 項應 FAIL
--   edit_link_dead_building 可以坐落到已消失的建物            → 第 115 項應 FAIL
--   parts_orphan       父圖徵歇業時不檢查底下的 Group 子圖徵  → 第 117、218 項應 FAIL
--   parts_close_skip   「全部一起歇業」沒關掉子圖徵（父圖徵因此被擋） → 第 119、218、239 項應 FAIL（218 0062 起、239 0082 起也走全部一起歇業）
--   parts_close_unchecked 「全部一起歇業」不核對編輯者確認的清單 → 第 119 項應 FAIL
--   dup_status_free    一般的修改可以設成「重複」（0058）      → 第 209 項應 FAIL
--   group_cycle        Group 可以繞圈（0058）                  → 第 210 項應 FAIL
--   tiles_notify_missing 幾何連結表少了清快取的通知觸發器     → 第 110 項應 FAIL
--   options_no_settings 編輯頁的選單不帶系統參數               → 第 120 項應 FAIL
--   settings_ignored   形狀變動判定改回固定 1 mm（不讀參數）    → 第 121 項應 FAIL
--   settings_no_range  拿掉參數的上下限檢查                    → 第 122 項應 FAIL
--   settings_app_write 後端（fgis_app）可以直接改參數          → 第 122 項應 FAIL
--   svc_can_write      geoserver_rw 可以寫 pub.landmark_point     → 第 123 項應 FAIL
--   svc_col_update     geoserver_rw 可以改 pub.landmark_point 的一個欄位（欄位層級授權） → 第 123 項應 FAIL
--   svc_edit_exec      geoserver_rw 可以執行 edit.options()        → 第 123 項應 FAIL
--   m4_app_insert      後端可以直接寫異動紀錄（0021 之前）        → 第 124 項應 FAIL
--   m4_keys_current_user keys 模式改回判斷 current_user（擁有者身分下永遠成立） → 第 124 項應 FAIL
--   m4_actor_owner     沒設操作者時改回 core.current_actor（記成擁有者） → 第 124 項應 FAIL
--   m4_trigger_public  異動紀錄的觸發器函式人人可執行（可掛到暫存表偽造） → 第 125 項應 FAIL
--   m4_pw_public       改密碼紀錄的觸發器函式人人可執行         → 第 125 項應 FAIL
--   m4_role_none       呼叫者不排除 role＝none（正式環境會記成 none） → 第 126 項應 FAIL
--   m4_invoker         異動紀錄的觸發器改回查詢者身分（fgis_app 寫不進） → 第 82 項應 FAIL
--   m4_pw_invoker      改密碼紀錄的觸發器改回查詢者身分           → 第 83 項應 FAIL
--   rcache_epoch_off            設定改了快取照用（0144） → 第 375 項應 FAIL
--   rcache_unsaved_silent       寫到沒登記的表不吭聲（0144） → 第 376 項應 FAIL
--   rcache_no_guard             整批重做過的交易可以提交（0144） → 第 374 項應 FAIL
--   rcache_apply_no_guard       套上快取的交易可以提交（0144） → 第 374 項應 FAIL
--   rcache_ignore_change        正式資料改過仍用舊快取（0144） → 第 375 項應 FAIL
--   rcache_stamp_ignored        不看設定的版本（0144） → 第 375 項應 FAIL
--   rcache_rebase               同一列再改時換掉正式資料的樣子（0144） → 第 376 項應 FAIL
--   rcache_two_tabs             兩個分頁同時存都收（0144） → 第 376 項應 FAIL
--   rcache_submit_conflict      有衝突照樣送審（0144） → 第 375 項應 FAIL
--   rcache_skip_geom            套快取時漏掉幾何（0144） → 第 373 項應 FAIL
--   rcache_fires_triggers       套快取時觸發器照跑（0144） → 第 373 項應 FAIL
--   rcache_no_verify            送審時不比對快取（0144） → 第 377 項應 FAIL
--   rcache_keep_rows            核可後快取留著（0144） → 第 377 項應 FAIL
--   rcache_anyone_loads         別的編輯者也讀得到（0144） → 第 378 項應 FAIL
--   rcache_approve_no_lock      核可時不拿草稿的鎖（0144） → 第 379 項應 FAIL
--   rcache_closed_load          已核可的批次還去讀快取（0144） → 第 379 項應 FAIL
--   rcache_lock_import          匯入的批次也佔編輯者的鎖（0144） → 第 379 項應 FAIL
--   rcache_verify_time          比對時把修改時間也算不同（0144） → 第 377 項應 FAIL
--   trigger_when_geom           觸發器的 WHEN 直接比幾何（0145 之前的寫法） → 第 380 項應 FAIL
--   view_geom_distinct          view 裡直接比幾何（同類問題） → 第 380 項應 FAIL
--   check_geom_distinct         CHECK 裡直接比幾何（同類問題） → 第 380 項應 FAIL
--   index_geom_distinct         索引的條件直接比幾何（同類問題） → 第 380 項應 FAIL
--   restore_trigger_missing     t76_shape_width 不見了（還原漏掉的樣子） → 第 193、380 項應 FAIL
--   shape_width_always          形狀沒變也重算寬度（0145） → 第 381 項應 FAIL
--   tile_draft_record_marks     記操作時照樣標記圖磚（0146） → 第 382 項應 FAIL
--   tile_draft_guard_marks      套上、重做草稿時照樣標記圖磚（0146） → 第 382 項應 FAIL
--   tile_never_marks            正式的修改也不標記圖磚（0146） → 第 265、382 項應 FAIL
--   tile_build_locks_row        補做時一直鎖著佇列那一列（0146 之前） → 第 383 項應 FAIL
--   tile_build_ignores_change   做到一半又被改，照樣存舊的（0146） → 第 383 項應 FAIL
-- 0007 之前的 rep_point_invoker（代表點函式改回查詢者身分 → 第 12 項）已移除：
-- pub.landmark_point 改讀存下的 rep_point，不再呼叫函式，那個改壞方式測不到任何東西。
--
-- 第 75 項掃描全部圖徵（試作 31.7 萬筆約需數十秒）；加 -v skip_slow=1 略過（記為無法驗證）。
-- 逐一改壞全部開關、顯示進度與自動對照預期：sudo bash deploy/scripts/smoke-breaks.sh dev（見該檔檔頭）。
-- 以上預期於 2026-10-08 在 NAS 試作資料上實測相符（試作分析紀錄 A05、A06、A07；第 78～80 項與其改壞開關為 0013 版）。
-- 改壞的動作也在同一交易內，最後一併 ROLLBACK。

\set ON_ERROR_STOP on
BEGIN;

\if :{?break}
SELECT set_config('t.break', :'break', true) AS "故意改壞";
\else
SELECT set_config('t.break', '', true) AS "故意改壞（無）";
\endif
-- 0100：預先做好的圖磚先清掉（交易內，最後一起退回）。改壞開關改 view、函式不會觸發重做，留著快取會讓圖磚的檢查讀到改壞前的；
-- 快取本身的行為由第 264～268 項另外驗
DO $$ BEGIN IF to_regclass('tile.cache') IS NOT NULL THEN DELETE FROM tile.cache; DELETE FROM tile.queue; UPDATE tile.state SET all_requested_at = NULL; END IF; END $$;
-- 改壞用：把 view 定義裡的一段字串換掉後重建。那段字串必須恰好出現一次，否則報錯：
-- 找不到 → 改壞沒生效；出現多次 → 可能換到別處（2026-10-08 實際發生：featured_invalid_blind 換到 JOIN 條件，第 79 項照樣 PASS）
CREATE FUNCTION pg_temp.count_in(def text, a text) RETURNS int LANGUAGE sql IMMUTABLE AS $f$
  SELECT (length(def) - length(replace(def, a, ''))) / length(a)
$f$;
-- pub 圖徵 view 的本體：0118 起搬到 core.pubsrc_*（pub 的同名 view 只是機敏過濾的外殼），之前就是 pub 本身
CREATE FUNCTION pg_temp.pubsrc(v text) RETURNS text LANGUAGE sql AS $f$
  SELECT CASE WHEN to_regclass('core.pubsrc_' || v) IS NOT NULL THEN 'core.pubsrc_' || v ELSE 'pub.' || v END
$f$;
CREATE FUNCTION pg_temp.break_view(v text, a text, b text) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE def text := pg_get_viewdef(v::regclass, true);
BEGIN
  IF pg_temp.count_in(def, a) <> 1 THEN
    RAISE EXCEPTION '改壞失敗：% 的定義裡「%」出現 % 次（必須恰好 1 次）（定義：%）', v, a, pg_temp.count_in(def, a), def;
  END IF;
  EXECUTE format('CREATE OR REPLACE VIEW %s AS %s', v, replace(def, a, b));
END $f$;
-- 0100 起圖磚的計算函式搬到 tile（pub.tile_* 只先查快取）；還沒套用時在 pub
CREATE FUNCTION pg_temp.tile_fn(sig text) RETURNS text LANGUAGE sql STABLE AS $f$
  SELECT CASE WHEN to_regprocedure('tile.' || sig) IS NOT NULL THEN 'tile.' || sig ELSE 'pub.' || sig END
$f$;
-- 同上，對象是函式
CREATE FUNCTION pg_temp.break_func(fn text, a text, b text) RETURNS void LANGUAGE plpgsql AS $f$
DECLARE def text := pg_get_functiondef(fn::regprocedure);
BEGIN
  IF pg_temp.count_in(def, a) <> 1 THEN
    RAISE EXCEPTION '改壞失敗：% 的定義裡「%」出現 % 次（必須恰好 1 次）', fn, a, pg_temp.count_in(def, a);
  END IF;
  EXECUTE replace(def, a, b);
END $f$;
-- 「需要整批重算」的判斷在哪一支（0096 起抽成 core.density_stale_reasons；0095 在 admin.density_status）
CREATE FUNCTION pg_temp.density_stale_fn() RETURNS text LANGUAGE sql AS $f$
  SELECT CASE WHEN to_regprocedure('core.density_stale_reasons()') IS NOT NULL THEN 'core.density_stale_reasons()' ELSE 'admin.density_status()' END
$f$;
-- 篩選的條件組在哪一支（0092 起抽成 api.filter_where，清單與畫面內符合的共用；之前在 api.filter_features）
CREATE FUNCTION pg_temp.filter_cond_fn() RETURNS text LANGUAGE sql AS $f$
  SELECT CASE WHEN to_regprocedure('api.filter_where(jsonb,text)') IS NOT NULL THEN 'api.filter_where(jsonb,text)' ELSE 'api.filter_features(jsonb,text)' END
$f$;
DO $$
BEGIN
  CASE current_setting('t.break')
    WHEN '' THEN NULL;
    WHEN 'no_integrity'      THEN EXECUTE 'ALTER TABLE core.feature DISABLE TRIGGER t95_integrity';
    WHEN 'no_touch'          THEN EXECUTE 'ALTER TABLE core.feature DISABLE TRIGGER t10_touch';
    WHEN 'no_village_trigger' THEN EXECUTE 'ALTER TABLE core.feature_geom DISABLE TRIGGER t60_village';
    WHEN 'no_geom_village_trigger' THEN EXECUTE 'ALTER TABLE core.geom DISABLE TRIGGER t60_village';
    WHEN 'rep_point_in_payload' THEN EXECUTE $f$CREATE OR REPLACE FUNCTION core.row_payload(p_row jsonb) RETURNS jsonb
      LANGUAGE sql IMMUTABLE AS 'SELECT p_row - ''updated_at'' - ''updated_by'' - ''version'' - ''village_code'' - ''provenance'' - ''src'''$f$;
    WHEN 'bldg_label_zoom_0' THEN UPDATE core.feature_type_display SET label_min_zoom = 0 WHERE type_code = 'STR.BLD' AND role = 'footprint';
    -- 0107 起英文名稱（label_en）也有同一個條件：只拿掉主要名稱那一行的（後面接 THEN CASE）
    WHEN 'bldg_label_dup' THEN PERFORM pg_temp.break_func(pg_temp.tile_fn('tile_building(integer, integer, integer)'),
      CASE WHEN to_regclass('pub.feature_name_en') IS NULL THEN 'NOT b.has_landmark_point AND '
           ELSE E'CASE WHEN NOT b.has_landmark_point AND z >= COALESCE(b.label_min_zoom, 0)\n                THEN CASE' END,
      CASE WHEN to_regclass('pub.feature_name_en') IS NULL THEN ''
           ELSE E'CASE WHEN z >= COALESCE(b.label_min_zoom, 0)\n                THEN CASE' END);
    WHEN 'featured_min_zoom' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('landmark_point'),
      'COALESCE(fl.min_zoom, an.min_zoom, ', 'COALESCE(an.min_zoom, ');
    WHEN 'featured_label' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('landmark_point'),
      'COALESCE(fl.label_min_zoom,', 'COALESCE(NULL::smallint,');   -- 0093 起反解後逗號後面換行，不帶空白
    WHEN 'featured_guard' THEN PERFORM pg_temp.break_view('pub.tile_layer_zoom',
      'fl.min_zoom IS NOT NULL', 'false');
    WHEN 'featured_invalid_blind' THEN PERFORM pg_temp.break_view('core.v_featured_landmark_invalid',
      'NOT om.on_map', 'false');
    WHEN 'featured_path_off' THEN PERFORM pg_temp.break_func(pg_temp.tile_fn('tile_landmark_point(integer, integer, integer)'),
      'FROM pub.landmark_point WHERE is_featured', 'FROM pub.landmark_point WHERE is_featured AND false');
    WHEN 'group_delay_off' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('landmark_point'),
      $b$s.key = 'map.group_child_delay'$b$, $b$s.key = 'none'$b$);
    WHEN 'group_parent_any' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('landmark_point'), 'pas.is_visible', 'true');
    WHEN 'roles_any_class' THEN PERFORM pg_temp.break_func('core.check_feature_integrity(bigint)',
      'fc.feature_id = p_id AND fc.type_code = COALESCE(fg.type_code, pt) AND fg.role', 'fc.feature_id = p_id AND fg.role');
    WHEN 'auth_public_read' THEN EXECUTE 'GRANT USAGE ON SCHEMA auth TO martin_ro; GRANT SELECT ON auth.app_user TO martin_ro';
    WHEN 'auth_grant_delete' THEN EXECUTE 'GRANT DELETE ON auth.app_user TO fgis_app';
    WHEN 'password_log_hash' THEN EXECUTE 'DROP TRIGGER t90_password_log ON auth.password_credential;
      CREATE TRIGGER t90_password_log AFTER INSERT OR UPDATE ON auth.password_credential
        FOR EACH ROW EXECUTE FUNCTION core.trg_change_log(''user_id'')';
    WHEN 'search_all_status' THEN
      PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
        'JOIN core.v_visible_feature vf ON vf.id = b.fid',
        -- v_visible_feature 拿掉狀態篩選；要保留 primary_type（0041、0042 的分支會用到），不能直接換成 core.feature
        $b$JOIN (SELECT f.*, fc.type_code AS primary_type FROM core.feature f
                JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary) vf ON vf.id = b.fid$b$);
      PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
        'FROM pub.landmark_point lp WHERE lp.id = b.fid',
        $b$FROM (SELECT f.id, fc.type_code, NULL::smallint AS min_zoom, NULL::smallint AS label_min_zoom,
                false AS is_featured, NULL::smallint AS sort_key
                FROM core.feature f JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary AND fc.type_code LIKE 'LMK.%') lp
              WHERE lp.id = b.fid$b$);
    WHEN 'search_no_norm' THEN PERFORM pg_temp.break_func('core.search_norm(text)',
      $b$replace(replace(lower(normalize(t, NFKC)), ' ', ''), '台', '臺')$b$, 't');
    WHEN 'search_no_name_en' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      $b$WHERE f.name_en IS NOT NULL AND core.search_norm(f.name_en) LIKE '%' || p.pat || '%'$b$, $b$WHERE false$b$);
    WHEN 'name_en_check_off' THEN EXECUTE 'ALTER TABLE core.feature_name DROP CONSTRAINT feature_name_name_type_check';
    WHEN 'name_en_tile_landmark' THEN PERFORM pg_temp.break_func('tile.tile_landmark_point(integer, integer, integer)',
      'THEN (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = c.id)', 'THEN NULL::text');
    WHEN 'name_en_tile_building' THEN PERFORM pg_temp.break_func('tile.tile_building(integer, integer, integer)',
      'THEN (SELECT e.name_en FROM pub.feature_name_en e WHERE e.id = b.id)', 'THEN NULL::text');
    WHEN 'name_en_edit_ignored' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      $b$name_en = CASE WHEN NEW.name_en IS DISTINCT FROM OLD.name_en THEN NULLIF(btrim(NEW.name_en), '') ELSE OLD.name_en END$b$, 'name_en = OLD.name_en');
    WHEN 'name_en_clone_lost' THEN PERFORM pg_temp.break_func('edit.clone_feature(bigint)',
      'display_rank, shape_zoom, name_en
  FROM core.feature', 'display_rank, shape_zoom, NULL
  FROM core.feature');
    WHEN 'ui_messages_unchecked' THEN PERFORM pg_temp.break_func('core.ui_messages_ok(jsonb)',
      $b$IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RETURN false; END IF;$b$, 'RETURN true;');
    WHEN 'ui_language_delete_base' THEN EXECUTE 'DROP TRIGGER t20_keep_base ON core.ui_language';
    WHEN 'ui_language_seed_overwrite' THEN PERFORM pg_temp.break_func('admin.ui_language_seed(text, text, text, jsonb)',
      'ON CONFLICT (code) DO NOTHING;', 'ON CONFLICT (code) DO UPDATE SET messages = EXCLUDED.messages;');
    WHEN 'ui_locale_no_grant' THEN EXECUTE 'REVOKE EXECUTE ON FUNCTION core.ui_locale_ok(text) FROM fgis_app';
    -- 0109 資料庫裡的名稱加英文
    WHEN 'status_name_en_missing' THEN EXECUTE $b$UPDATE ref.feature_status SET name_en = NULL WHERE code = 'merged'$b$;
    WHEN 'i18n_names_all_towns' THEN PERFORM pg_temp.break_func('api.i18n_names()',
      'WHERE length(d.code) = 8 AND d.code IN (SELECT code FROM towns)', 'WHERE length(d.code) = 8');
    WHEN 'i18n_names_public' THEN EXECUTE 'GRANT EXECUTE ON FUNCTION api.i18n_names() TO PUBLIC';
    WHEN 'attr_name_en_null_clears' THEN PERFORM pg_temp.break_func('admin._name_en_set(text, text)',
      'WHEN p_new IS NULL THEN p_old', 'WHEN p_new IS NULL THEN NULL');
    WHEN 'layer_name_en_null_clears' THEN PERFORM pg_temp.break_func('admin.save_map_layer(text, text, boolean, text)',
      'name_en = admin._name_en_set(p_name_en, x.name_en)', 'name_en = EXCLUDED.name_en');
    WHEN 'tile_names_still_all' THEN PERFORM pg_temp.break_func('tile.trg_dirty_unless_names()', 'IF NOT EXISTS (', 'IF false AND NOT EXISTS (');
    WHEN 'tile_names_ignore_all' THEN PERFORM pg_temp.break_func('tile.trg_dirty_unless_names()', 'IF NOT EXISTS (', 'IF true OR NOT EXISTS (');
    WHEN 'district_names_missing' THEN EXECUTE $b$DELETE FROM ref.district_name_en WHERE code = '66000010001'$b$;
    -- 0110 語言檔的名詞變更紀錄
    WHEN 'ui_change_off' THEN EXECUTE 'DROP TRIGGER t91_message_change ON core.ui_language';
    WHEN 'ui_change_en_counts' THEN PERFORM pg_temp.break_func('core.trg_ui_message_change()',
      $b$WHERE (a.v ->> 'text') IS DISTINCT FROM (b.v ->> 'text');$b$, 'WHERE a.v IS DISTINCT FROM b.v;');
    WHEN 'ui_change_filter_ignored' THEN PERFORM pg_temp.break_func('admin.ui_message_changes(text, text, text, integer, integer)',
      $b$(NULLIF(btrim(p_q), '') IS NULL$b$, $b$(true OR NULLIF(btrim(p_q), '') IS NULL$b$);
    WHEN 'ui_change_app_delete' THEN EXECUTE 'GRANT SELECT, DELETE ON core.ui_message_change TO fgis_app';
    WHEN 'landmark_area_tile_no_name' THEN PERFORM pg_temp.break_func('tile.tile_landmark_area(integer, integer, integer)',
      'a.name AS name,', 'NULL::text AS name,');
    -- 0112 系統圖徵匯出
    WHEN 'export_role_open' THEN PERFORM pg_temp.break_func('api.export_geoms_sql(jsonb, text)', $b$IF p_role IS DISTINCT FROM 'editor' THEN$b$, 'IF false THEN');
    WHEN 'export_view_no_bbox' THEN PERFORM pg_temp.break_func('api.export_geoms_sql(jsonb, text)', $b$IF v_scope = 'view' THEN$b$, 'IF false THEN');
    WHEN 'export_layer_filter_off' THEN PERFORM pg_temp.break_func('api.export_geoms_sql(jsonb, text)', $b$IF jsonb_typeof(p -> 'layers') = 'array' THEN$b$, 'IF false THEN');
    WHEN 'export_code_label_off' THEN PERFORM pg_temp.break_func('api.export_features(jsonb, text)',
      'THEN COALESCE(to_jsonb(i.name_zh), kv.value) ELSE kv.value END', 'THEN kv.value ELSE kv.value END');
    WHEN 'export_geojson_crs' THEN PERFORM pg_temp.break_func('api.export_features(jsonb, text)', 'ST_AsGeoJSON(s.geom, 9, 0)', 'ST_AsGeoJSON(s.geom, 9, 2)');
    WHEN 'place_names_no_village' THEN PERFORM pg_temp.break_func('api.place_names()', 'FROM v WHERE v.village_name IS NOT NULL', 'FROM v WHERE false');
    -- 0115 權限與群組
    WHEN 'perm_no_expand' THEN PERFORM pg_temp.break_func('auth.expand_permissions(text[])', $b$UNION SELECT left(x, length(x) - 2) FROM s WHERE x LIKE '%\_r'$b$, 'UNION SELECT x FROM s WHERE false');
    WHEN 'perm_escalation_open' THEN PERFORM pg_temp.break_func('auth.require_grantable(text, text[])', 'IF NOT auth.expand_permissions(p_need) <@ mine THEN', 'IF false THEN');
    WHEN 'perm_keep_admin_off' THEN EXECUTE 'ALTER TABLE auth.app_user DISABLE TRIGGER t95_keep_admin; ALTER TABLE auth.user_group_member DISABLE TRIGGER t95_keep_admin; ALTER TABLE auth.group_permission DISABLE TRIGGER t95_keep_admin';
    WHEN 'perm_app_write' THEN EXECUTE 'GRANT INSERT ON auth.user_group_member TO fgis_app';
    WHEN 'perm_manage_over' THEN PERFORM pg_temp.break_func('admin.check_manage_user(text, bigint)', 'PERFORM auth.require_grantable(p_actor, auth.user_permissions(p_user));', 'NULL;');
    WHEN 'perm_gis_no_view' THEN PERFORM pg_temp.break_func('auth.expand_permissions(text[])',
      $b$'admin', 'gis', 'edit_r', 'review_r', 'admin_r', 'gis_r')$b$, $b$'admin', 'edit_r', 'review_r', 'admin_r')$b$);
    WHEN 'sens_type_no_inherit' THEN PERFORM pg_temp.break_func('core.trg_type_sensitive_refresh()',
      $b$(c.code = h.code OR left(c.code, length(h.code) + 1) = h.code || '.')$b$, '(c.code = h.code)');
    WHEN 'sens_layer_off' THEN EXECUTE $b$CREATE OR REPLACE VIEW core.v_sensitive_main AS SELECT t.code FROM core.feature_type t WHERE false$b$;
    WHEN 'sens_mark_off' THEN PERFORM pg_temp.break_view('core.v_sensitive_rule', 'WHERE f.sensitive_mark', 'WHERE false');
    WHEN 'sens_set_open' THEN PERFORM pg_temp.break_func('auth.require_permission(text, text, text)',
      'IF NOT p_need = ANY (auth.actor_permissions(p_actor)) THEN', 'IF false THEN');
    WHEN 'sens_pub_open' THEN EXECUTE 'CREATE OR REPLACE VIEW pub.landmark_point AS SELECT * FROM core.pubsrc_landmark_point';
    WHEN 'sens_api_open' THEN
      EXECUTE 'CREATE OR REPLACE VIEW core.v_feature_scoped AS SELECT f.* FROM core.feature f';
      EXECUTE 'CREATE OR REPLACE VIEW core.v_visible_scoped AS SELECT * FROM core.v_visible_feature';
    WHEN 'sens_attr_open' THEN
      EXECUTE 'CREATE OR REPLACE VIEW core.v_type_attr_def_scoped AS SELECT d.* FROM core.type_attr_def d';
      PERFORM pg_temp.break_func('core.drop_restricted(jsonb)', $b$core.sens_scope() = 'all' OR p IS NULL$b$, 'true OR p IS NULL');
      EXECUTE 'CREATE OR REPLACE VIEW core.v_restricted_attr_keys AS SELECT d.id::text AS k FROM core.type_attr_def d WHERE false';
    WHEN 'sens_tile_r_all' THEN EXECUTE 'ALTER FUNCTION pub.tile_r_landmark_point(integer, integer, integer) RESET fgis.sens_scope';
    WHEN 'sens_actor_scope' THEN PERFORM pg_temp.break_func('core.set_actor(text)', $b$'view_r' = ANY$b$, $b$'nobody' = ANY$b$);
    WHEN 'sens_edit_read_open' THEN PERFORM pg_temp.break_func('edit.hidden(bigint)', $b$core.sens_scope() <> 'all' AND$b$, 'false AND');
    WHEN 'sens_guard_off' THEN PERFORM pg_temp.break_func('core.sens_guard_check(bigint[])', 'AND EXISTS (SELECT 1 FROM unnest', 'AND false AND EXISTS (SELECT 1 FROM unnest');
    WHEN 'sens_guard_after_off' THEN PERFORM pg_temp.break_func('core.trg_sens_guard_after()', 'IF EXISTS (SELECT 1 FROM n JOIN', 'IF false AND EXISTS (SELECT 1 FROM n JOIN');
    WHEN 'sens_attr_guard_off' THEN PERFORM pg_temp.break_func('core.trg_restricted_guard()', 'IF hit THEN', 'IF false THEN');
    WHEN 'sens_comove_off' THEN PERFORM pg_temp.break_func('edit.comove_hidden(bigint,text,geometry,geometry)', 'UPDATE core.geom SET geom = ng WHERE id = r.id;', 'NULL;');
    WHEN 'sens_stats_opts_off' THEN EXECUTE 'ALTER TABLE core.feature_sensitive SET (autovacuum_analyze_threshold = 50, vacuum_truncate = on)';
    -- 0122 一般編輯拆成四種
    WHEN 'split_no_edit_page' THEN PERFORM pg_temp.break_func('auth.expand_permissions(text[])',
      $b$UNION SELECT 'edit' FROM s WHERE x IN ('temp_edit', 'temp_export', 'feat_edit', 'feat_export')$b$, $b$UNION SELECT 'edit' FROM s WHERE false$b$);
    WHEN 'split_r_no_feat_edit' THEN PERFORM pg_temp.break_func('auth.expand_permissions(text[])',
      $b$UNION SELECT 'feat_edit' FROM s WHERE x = 'edit_r'$b$, $b$UNION SELECT 'feat_edit' FROM s WHERE false$b$);
    WHEN 'split_feat_edit_open' THEN PERFORM pg_temp.break_func('edit.require_actor()',
      $b$AND NOT 'feat_edit' = ANY (auth.actor_permissions(actor)) THEN$b$, 'AND false THEN');
    WHEN 'split_export_open' THEN PERFORM pg_temp.break_func('api.export_begin(text)',
      $b$IF NOT 'feat_export' = ANY (auth.actor_permissions(p_actor)) THEN$b$, 'IF false THEN');
    WHEN 'split_export_scope_view' THEN PERFORM pg_temp.break_func('api.export_begin(text)', $b$CASE WHEN 'edit_r' = ANY$b$, $b$CASE WHEN 'view_r' = ANY$b$);
    WHEN 'split_export_sql_open' THEN PERFORM pg_temp.break_func('api.export_geoms_sql(jsonb, text)',
      $b$RAISE EXCEPTION '只有能匯出系統圖徵的帳號能匯出' USING ERRCODE = 'check_violation';$b$, 'NULL;');
    WHEN 'split_georef_put_open' THEN PERFORM pg_temp.break_func('edit.georef_put(text, jsonb)',
      $b$RAISE EXCEPTION '只有能編輯臨時圖層的帳號能改定位檔' USING ERRCODE = 'check_violation';$b$, 'NULL;');
    WHEN 'split_georef_delete_open' THEN PERFORM pg_temp.break_func('edit.georef_delete(text, text, text)',
      $b$RAISE EXCEPTION '只有能編輯臨時圖層的帳號能改定位檔' USING ERRCODE = 'check_violation';$b$, 'NULL;');
    WHEN 'signup_closed_open' THEN PERFORM pg_temp.break_func('auth.signup_apply(text, text, text, text, text, text, bytea)',
      $b$RAISE EXCEPTION '目前沒有開放申請帳號' USING ERRCODE = 'check_violation';$b$, 'NULL;');
    WHEN 'signup_cap_open' THEN PERFORM pg_temp.break_func('auth.signup_apply(text, text, text, text, text, text, bytea)',
      $b$RAISE EXCEPTION '目前待核准的申請已滿，請過幾天再試' USING ERRCODE = 'check_violation';$b$, 'NULL;');
    WHEN 'signup_name_dup' THEN PERFORM pg_temp.break_func('auth.trg_username_not_applied()',
      $b$RAISE EXCEPTION '這個帳號名稱有人申請中：請先處理那件申請' USING ERRCODE = 'unique_violation';$b$, 'NULL;');
    WHEN 'signup_approve_any' THEN PERFORM pg_temp.break_func('admin.signup_approve(text, bigint)',
      $b$PERFORM auth.require_grantable(p_actor, ARRAY(SELECT gp.permission FROM auth.group_permission gp WHERE gp.group_id = gid));$b$, 'NULL;');
    WHEN 'invite_reuse' THEN PERFORM pg_temp.break_func('auth.invite_redeem(bytea, text, text, text, text)',
      $b$IF i.id IS NULL OR (SELECT u.id FROM auth.invite_usable(p_token_hash) u) IS NULL THEN$b$, 'IF i.id IS NULL THEN');
    WHEN 'invite_expired_ok' THEN PERFORM pg_temp.break_func('auth.invite_usable(bytea)', 'AND i.expires_at > now()', 'AND true');
    WHEN 'invite_escalate' THEN PERFORM pg_temp.break_func('auth.invite_redeem(bytea, text, text, text, text)',
      $b$PERFORM auth.require_grantable(i.created_by, ARRAY(SELECT gp.permission FROM auth.group_permission gp WHERE gp.group_id = ANY (grp)));$b$, 'NULL;');
    WHEN 'signup_setting_rebuilds' THEN PERFORM pg_temp.break_func('auth.trg_setting_tile_dirty()', 'IF other THEN', 'IF true THEN');
    WHEN 'home_setting_rebuilds' THEN PERFORM pg_temp.break_func('auth.trg_setting_tile_dirty()', $b$AND k NOT LIKE 'view.%'$b$, '');
    WHEN 'local_srid_no_taiwan' THEN PERFORM pg_temp.break_func('core.local_srid_at(double precision, double precision)',
      'WHEN p_lon BETWEEN 118.0', 'WHEN false AND p_lon BETWEEN 118.0');
    WHEN 'area_planar' THEN PERFORM pg_temp.break_func('core.area_m(geometry)',
      'ST_Area(ST_Transform(p_geom, 4326)::geography)', 'ST_Area(ST_Transform(p_geom, 4326))');
    WHEN 'store_no_srid_ok' THEN PERFORM pg_temp.break_func('edit.to_store(geometry)', 'IF ST_SRID(g) = 0 THEN', 'IF false THEN');
    WHEN 'union_no_grid' THEN PERFORM pg_temp.break_func('core.union_safe(geometry)', 'FOR k IN 0 .. 4 LOOP', 'FOR k IN 0 .. 0 LOOP');
    WHEN 'dwithin_degrees' THEN PERFORM pg_temp.break_func('core.dwithin_m(geometry, geometry, double precision)',
      'ST_DWithin(ST_Transform(a, s), ST_Transform(b, s), tol)', 'ST_DWithin(a, b, tol)');
    WHEN 'near_key_degrees' THEN PERFORM pg_temp.break_func('core.near_key(geometry, geometry)', ' * cos(radians(public.ST_Y(c)))', '');
    WHEN 'query_box_no_buffer' THEN PERFORM pg_temp.break_func('pub.tile_query_box(integer, integer, integer)',
      'GREATEST(0, (y - 64.0 / 4096)::float8', 'GREATEST(0, y::float8');
    -- 外框太大時（第 342 項加了國外的點）照舊的做法會排幾千萬格：只排到 z12 就看得出來
    WHEN 'enqueue_extent' THEN EXECUTE $b$CREATE OR REPLACE FUNCTION tile.enqueue_all() RETURNS integer LANGUAGE plpgsql SET jit = off AS $x$
      DECLARE n integer; e geometry; BEGIN
        SELECT ST_SetSRID(ST_Extent(geom)::geometry, 4326) INTO e FROM core.geom;
        INSERT INTO tile.queue (z, x, y)
        SELECT z, x, y FROM generate_series(11, CASE WHEN ST_XMax(e) > 130 THEN 12 ELSE 17 END) z,
          generate_series(floor((ST_XMin(e) + 180) / 360 * 2 ^ z)::int, floor((ST_XMax(e) + 180) / 360 * 2 ^ z)::int) x,
          generate_series((0.35 * 2 ^ z)::int, (0.45 * 2 ^ z)::int) y
        WHERE pub.tile_query_box(z, x, y) && e;
        GET DIAGNOSTICS n = ROW_COUNT; RETURN n; END $x$ $b$;
    WHEN 'enqueue_skips_cells' THEN PERFORM pg_temp.break_func('tile.enqueue_all()', 'generate_series(0, 1) dy', 'generate_series(0, CASE WHEN t.z = 16 THEN 0 ELSE 1 END) dy');
    WHEN 'georef_srid_unchecked' THEN PERFORM pg_temp.break_func('edit.georef_put(text, jsonb)', 'IF NOT core.plane_crs_ok(v_srid) THEN', 'IF false THEN');
    WHEN 'georef_srid_update_lost' THEN PERFORM pg_temp.break_func('edit.georef_put(text, jsonb)', 'srid = EXCLUDED.srid,', '');
    WHEN 'georef_srid_default_utm' THEN PERFORM pg_temp.break_func('edit.georef_put(text, jsonb)', 'v_srid integer := 3826;', 'v_srid integer := 32651;');
    WHEN 'georef_json_no_srid' THEN PERFORM pg_temp.break_func('core.georef_json(core.georef_record)', '''srid'', r.srid,', '');
    WHEN 'georef_list_no_srid' THEN PERFORM pg_temp.break_func('edit.georef_list(text, text)', '''srid'', r.srid,', '');
    WHEN 'import_check_writes' THEN PERFORM pg_temp.break_func('edit.import_check(integer, text, jsonb)',
      $b$RAISE EXCEPTION USING ERRCODE = 'P0135', MESSAGE = 'ok';$b$, 'NULL;');
    WHEN 'import_dup_off' THEN PERFORM pg_temp.break_func('edit.import_dups(text, geometry, text, text)', ') d', ') d WHERE false');
    WHEN 'import_role_any' THEN PERFORM pg_temp.break_func('edit.import_role(text, geometry)', 'IF r = ANY (ok) THEN', 'IF true THEN');
    WHEN 'import_srid_any' THEN PERFORM pg_temp.break_func('edit.import_geom(jsonb, integer)', 'IF NOT (p_srid = 4326 OR core.plane_crs_ok(p_srid)) THEN', 'IF false THEN');
    WHEN 'rcache_epoch_off' THEN PERFORM pg_temp.break_func('core.trg_review_epoch()', 'UPDATE core.review_epoch SET n = n + 1;', 'NULL;');
    WHEN 'rcache_unsaved_silent' THEN PERFORM pg_temp.break_func('core.review_track_off()', 'WHERE w.value::bigint > COALESCE', 'WHERE false AND w.value::bigint > COALESCE');
    WHEN 'rcache_no_guard' THEN PERFORM pg_temp.break_func('edit._review_guard(bigint)', 'INSERT INTO core.review_guard (batch_id) VALUES (p_batch);', 'NULL;');
    WHEN 'rcache_apply_no_guard' THEN PERFORM pg_temp.break_func('core.review_apply(bigint)', 'INSERT INTO core.review_guard (batch_id) VALUES (p_batch);', 'NULL;');
    WHEN 'rcache_ignore_change' THEN PERFORM pg_temp.break_func('core._review_changed(bigint)', 'RETURN bad;', 'RETURN 0;');
    WHEN 'rcache_stamp_ignored' THEN PERFORM pg_temp.break_func('edit.review_load(bigint)', 'OR b.cache_stamp IS DISTINCT FROM st', '');
    WHEN 'rcache_rebase' THEN PERFORM pg_temp.break_func('core._review_rows_put(bigint, jsonb)', 'DO UPDATE SET val = EXCLUDED.val;', 'DO UPDATE SET val = EXCLUDED.val, base = EXCLUDED.base;');
    WHEN 'rcache_two_tabs' THEN PERFORM pg_temp.break_func('edit.review_save_op(text, jsonb, jsonb)', 'IF base_n IS DISTINCT FROM n THEN', 'IF false THEN');
    WHEN 'rcache_submit_conflict' THEN PERFORM pg_temp.break_func('edit.review_submit(bigint, text)', 'IF r ->> ''how'' = ''conflict'' THEN', 'IF false THEN');
    WHEN 'rcache_skip_geom' THEN PERFORM pg_temp.break_func('core._review_swap(bigint)', 'c.tbl = x.tbl) ORDER BY', 'c.tbl = x.tbl) AND x.tbl <> ''geom'' ORDER BY');
    WHEN 'rcache_fires_triggers' THEN PERFORM pg_temp.break_func('core._review_swap(bigint)', 'SET session_replication_role TO ''replica''', 'SET session_replication_role TO ''origin''');
    WHEN 'rcache_no_verify' THEN PERFORM pg_temp.break_func('edit._review_cache_put(bigint, jsonb, jsonb, text, integer)', 'd := d + m;', 'NULL;');
    WHEN 'rcache_keep_rows' THEN PERFORM pg_temp.break_func('core.trg_review_cache_drop()', 'DELETE FROM core.review_row WHERE batch_id = NEW.id;', 'NULL;');
    WHEN 'rcache_anyone_loads' THEN PERFORM pg_temp.break_func('edit.review_editor(bigint)', 'AND NOT edit.review_can_review(p_batch)', 'AND false');
    WHEN 'rcache_approve_no_lock' THEN PERFORM pg_temp.break_func('edit.review_approve(bigint)', 'PERFORM edit._review_lock_batch(p_batch);', 'NULL;');
    WHEN 'rcache_closed_load' THEN PERFORM pg_temp.break_func('edit.review_load(bigint)', 'IF b.status IN (''approved'', ''discarded'') THEN', 'IF false THEN');
    WHEN 'rcache_lock_import' THEN PERFORM pg_temp.break_func('edit.review_load(bigint)', 'IF b.kind = ''edit'' THEN', 'IF true THEN');
    WHEN 'tile_draft_record_marks' THEN PERFORM pg_temp.break_func('tile.trg_dirty()', 'current_setting(''fgis.replay_mode'', true) = ''record'' OR ', '');
    WHEN 'tile_draft_guard_marks' THEN PERFORM pg_temp.break_func('tile.trg_dirty()', ' OR EXISTS (SELECT 1 FROM core.review_guard) THEN', ' THEN');
    WHEN 'tile_never_marks' THEN PERFORM pg_temp.break_func('tile.trg_dirty()', ' OR EXISTS (SELECT 1 FROM core.review_guard) THEN', ' OR true THEN');
    WHEN 'tile_build_locks_row' THEN PERFORM pg_temp.break_func('tile.build_next()', 't.x = c.x AND t.y = c.y;
    EXIT WHEN', 't.x = c.x AND t.y = c.y FOR UPDATE;
    EXIT WHEN');
    WHEN 'tile_build_ignores_change' THEN PERFORM pg_temp.break_func('tile.build_next()', ' AND t.queued_at = seen;', ';');
    WHEN 'rcache_verify_time' THEN PERFORM pg_temp.break_func('edit._review_cache_put(bigint, jsonb, jsonb, text, integer)', 'at_re text := ''', 'at_re text := ''不會有');
    WHEN 'review_direct_write' THEN PERFORM pg_temp.break_func('edit.require_actor()', 'AND COALESCE(current_setting(''fgis.replay_mode'', true), '''') NOT IN (''record'', ''replay'', ''import'') THEN', 'AND false THEN');
    WHEN 'review_replay_new_id' THEN PERFORM pg_temp.break_func('core.trg_replay_id()', 'NEW.id := (q -> i ->> 1)::bigint;', 'NULL;');
    WHEN 'review_edit_submitted' THEN PERFORM pg_temp.break_func('edit.review_add_op(text, jsonb, jsonb, bigint[], boolean)', 'IF b.status = ''submitted'' THEN', 'IF false THEN');
    WHEN 'review_approve_noop' THEN PERFORM pg_temp.break_func('edit.review_approve(bigint)', 'PERFORM edit.review_replay(p_batch);', 'NULL;');
    WHEN 'review_no_edit_page' THEN PERFORM pg_temp.break_func('auth.expand_permissions(text[])',
      $b$UNION SELECT 'edit' FROM s WHERE x IN ('review', 'review_r')$b$, $b$UNION SELECT 'edit' FROM s WHERE false$b$);
    WHEN 'review_inline_rescan' THEN PERFORM pg_temp.break_func('core.review_inline(text, jsonb)',
      'out := out || m[1] || quote_nullable(p_params ->> (m[2]::integer - 1));
    rest := m[3];', 'out := out || m[1];
    rest := quote_nullable(p_params ->> (m[2]::integer - 1)) || m[3];');
    WHEN 'reimport_overwrite_manual' THEN PERFORM pg_temp.break_func('edit.import_field(bigint, text[], jsonb)', 'IF csrc IS NULL OR', 'IF true OR csrc IS NULL OR');
    WHEN 'reimport_attr_overwrite' THEN PERFORM pg_temp.break_func('edit.import_attr(bigint, text, text, jsonb, jsonb)', 'IF cur = ''null'' OR', 'IF true OR cur = ''null'' OR');
    WHEN 'reimport_no_restore' THEN PERFORM pg_temp.break_func('edit.import_undo(bigint)', 'IF it.before ? ''fields'' THEN', 'IF false THEN');
    WHEN 'reimport_resolve_noop' THEN PERFORM pg_temp.break_func('edit.import_resolve(bigint, bigint[], boolean)',
      'PERFORM edit.import_set_fields(fid, c.incoming_value);', 'NULL;');
    WHEN 'import_src_manual' THEN PERFORM pg_temp.break_func('core.current_src()', 'WHERE xid = pg_current_xact_id()', 'WHERE false');
    WHEN 'import_row_no_savepoint' THEN PERFORM pg_temp.break_func(
      CASE WHEN to_regprocedure('edit._import_row(core.import_batch, jsonb)') IS NULL THEN 'edit.import_rows(bigint, jsonb)' ELSE 'edit._import_row(core.import_batch, jsonb)' END,
      CASE WHEN to_regprocedure('edit._import_row(core.import_batch, jsonb)') IS NULL THEN 'EXCEPTION WHEN OTHERS THEN
      msg := edit.import_err(SQLERRM);' ELSE 'EXCEPTION WHEN OTHERS THEN
    msg := edit.import_err(SQLERRM);' END, '');
    WHEN 'review_import_writes' THEN PERFORM pg_temp.break_func('edit.import_rows(bigint, jsonb)',
      'RAISE EXCEPTION USING ERRCODE = ''P0139'', MESSAGE = ''staged'';', 'NULL;');
    WHEN 'review_import_noop' THEN PERFORM pg_temp.break_func('edit.import_run(bigint)', 'PERFORM edit._import_row(b, s.r);', 'NULL;');
    WHEN 'review_mail_self' THEN PERFORM pg_temp.break_func('edit.review_mail_to(bigint, text)', 'u.username <> b.editor', 'true');
    WHEN 'review_mail_sens' THEN PERFORM pg_temp.break_func('edit.review_mail_to(bigint, text)', 'AND (NOT b.sens OR ''review_r'' = ANY (auth.user_permissions(u.id)))', '');
    WHEN 'import_info_anyone' THEN PERFORM pg_temp.break_func('edit.import_batch_info(bigint)', 'IF NOT edit.import_can_manage(p_batch) THEN', 'IF false THEN');
    WHEN 'review_import_read' THEN PERFORM pg_temp.break_func('edit.import_batches(integer)', 'PERFORM edit.require_reader();', 'PERFORM edit.require_actor();');
    WHEN 'review_diff_as_caller' THEN PERFORM pg_temp.break_func('edit.review_replay_as_editor(bigint)', 'PERFORM core.set_actor(edit.review_editor(p_batch));', 'NULL;');
    WHEN 'import_undo_anyone' THEN PERFORM pg_temp.break_func('edit.import_can_manage(bigint)', 'OR ''gis'' = ANY', 'OR true OR ''gis'' = ANY');
    WHEN 'import_undo_changed_ok' THEN PERFORM pg_temp.break_func('edit.import_undo(bigint)',
      'AND (f.version <> it.f_version OR f.updated_at IS DISTINCT FROM it.f_updated)', 'AND false');
    WHEN 'plane_crs_any' THEN PERFORM pg_temp.break_func('core.plane_crs_ok(integer)', 'p IN (3826, 3857)', 'p IN (3826, 3857, 3828, 4326)');
    WHEN 'enqueue_huge' THEN PERFORM pg_temp.break_func('tile.enqueue_all()', 'AND NOT tile.huge(g.geom)', '');
    WHEN 'mark_huge' THEN PERFORM pg_temp.break_func('tile.mark(bigint[], geometry[])', 'IF big THEN', 'IF false THEN');
    WHEN 'search_near_taiwan' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      'near_lon BETWEEN -180 AND 180 AND near_lat BETWEEN -90 AND 90', 'near_lon BETWEEN 118 AND 124 AND near_lat BETWEEN 21 AND 27');
    WHEN 'tile_bounds_taiwan' THEN EXECUTE $b$COMMENT ON FUNCTION pub.tile_building(integer, integer, integer) IS '{"bounds":[118,21,124,27]}'$b$;
    WHEN 'local_crs_any' THEN PERFORM pg_temp.break_func('core.local_crs_ok(integer)',
      'SELECT p IN (3826, 3828)', 'SELECT true OR p IN (3826, 3828)');
    WHEN 'signup_tables_readable' THEN EXECUTE 'GRANT SELECT ON auth.signup_application, auth.signup_invite TO fgis_app';
    WHEN 'email_direct_ok' THEN PERFORM pg_temp.break_func('auth.trg_email_confirmed_only()',
      $b$RAISE EXCEPTION 'email 要經過確認信才能設定' USING ERRCODE = 'insufficient_privilege';$b$, 'NULL;');
    WHEN 'email_gate_off' THEN PERFORM pg_temp.break_func('auth.user_email_state(bigint)', 'u.email IS NULL AND p.email IS NULL', 'false');
    WHEN 'email_token_reuse' THEN PERFORM pg_temp.break_func('auth.email_verify(bytea)', 'OR t.used_at IS NOT NULL', 'OR false');
    WHEN 'email_token_expired_ok' THEN PERFORM pg_temp.break_func('auth.email_verify(bytea)', 'OR t.expires_at <= now()', 'OR false');
    WHEN 'signup_unverified_listed' THEN PERFORM pg_temp.break_func('admin.signup_list(text)', 'WHERE a.email_verified_at IS NOT NULL', 'WHERE true');
    WHEN 'signup_email_dup' THEN PERFORM pg_temp.break_func('auth.signup_apply(text, text, text, text, text, text, bytea)',
      $b$RAISE EXCEPTION '這個 email 已有帳號使用：忘記密碼可以用登入畫面的「忘記密碼」重設' USING ERRCODE = 'unique_violation';$b$, 'NULL;');
    WHEN 'reset_reuse' THEN PERFORM pg_temp.break_func('auth.reset_usable(bytea)', 'AND t.used_at IS NULL', 'AND true');
    WHEN 'reset_keeps_sessions' THEN PERFORM pg_temp.break_func('auth.reset_confirm(bytea, text)',
      'DELETE FROM auth.session s WHERE s.user_id = t.user_id;', 'NULL;');
    WHEN 'notify_all_users' THEN PERFORM pg_temp.break_func('auth.notify_recipients()', $b$AND 'admin_r' = ANY (auth.user_permissions(u.id))$b$, '');
    WHEN 'mail_tables_readable' THEN EXECUTE 'GRANT SELECT ON auth.email_token, auth.mail_log TO fgis_app';
    WHEN 'identity_disabled_ok' THEN PERFORM pg_temp.break_func('auth.identity_user(text, text)', 'AND u.status = ''active''', '');
    WHEN 'identity_other_user' THEN PERFORM pg_temp.break_func('auth.identity_list(bigint)', 'WHERE i.user_id = p_user_id', '');
    WHEN 'identity_last_ok' THEN PERFORM pg_temp.break_func('auth.identity_unlink(bigint, text)',
      $b$RAISE EXCEPTION '這是唯一的登入方式，不能解除' USING ERRCODE = 'check_violation';$b$, 'NULL;');
    WHEN 'gsignup_closed_open' THEN PERFORM pg_temp.break_func('auth.identity_signup(text, text, text, boolean, text, text, text, bytea)',
      $b$RAISE EXCEPTION '目前沒有開放用 Google 建立帳號' USING ERRCODE = 'check_violation';$b$, 'NULL;');
    WHEN 'gsignup_no_cap' THEN PERFORM pg_temp.break_func('auth.identity_signup(text, text, text, boolean, text, text, text, bytea)', '>= COALESCE(cap, 50)', '>= 1000000');
    WHEN 'gsignup_editor' THEN PERFORM pg_temp.break_func('auth.identity_signup(text, text, text, boolean, text, text, text, bytea)', $b$g.code = 'viewer'$b$, $b$g.code = 'editor'$b$);
    WHEN 'gsignup_email_merge' THEN PERFORM pg_temp.break_func('auth.identity_signup_state(text, text, text)', $b$THEN 'email_taken'$b$, $b$THEN 'ok'$b$);
    WHEN 'gsignup_email_trusted' THEN PERFORM pg_temp.break_func('auth.identity_signup(text, text, text, boolean, text, text, text, bytea)', 'CASE WHEN p_email_trusted THEN e END', 'e');
    WHEN 'gsignup_disabled_again' THEN PERFORM pg_temp.break_func('auth.identity_signup_state(text, text, text)', $b$THEN 'bound'$b$, $b$THEN 'ok'$b$);
    WHEN 'gsignup_reset_unlinks' THEN PERFORM pg_temp.break_func('auth.reset_confirm(bytea, text)', 'IF had_pw THEN', 'IF true THEN');
    WHEN 'view_shapes_by_id' THEN PERFORM pg_temp.break_func('edit.shapes_in_view(text[], double precision, double precision, double precision, double precision, boolean, integer)',
      $b$ORDER BY c.d, c.gid$b$, $b$ORDER BY c.gid$b$);
    WHEN 'view_shapes_total_cut' THEN PERFORM pg_temp.break_func('edit.shapes_in_view(text[], double precision, double precision, double precision, double precision, boolean, integer)',
      $b$count(*) OVER (PARTITION BY m.lay)::integer AS total$b$, $b$LEAST(count(*) OVER (PARTITION BY m.lay), p_limit)::integer AS total$b$);
    WHEN 'view_shapes_inactive' THEN PERFORM pg_temp.break_func('edit.shapes_in_view(text[], double precision, double precision, double precision, double precision, boolean, integer)',
      $b$(p_inactive OR f.status = 'active')$b$, $b$true$b$);
    WHEN 'view_shapes_merged' THEN PERFORM pg_temp.break_func('edit.shapes_in_view(text[], double precision, double precision, double precision, double precision, boolean, integer)',
      $b$f.status <> 'merged'$b$, $b$true$b$);
    WHEN 'view_shapes_sens_open' THEN PERFORM pg_temp.break_func('edit.shapes_in_view(text[], double precision, double precision, double precision, double precision, boolean, integer)',
      $b$core.sens_scope() <> 'all')$b$, $b$false)$b$);
    WHEN 'identity_stale_password' THEN PERFORM pg_temp.break_func('auth.identity_link(bigint, text, text, text, text)',
      $b$RAISE EXCEPTION '密碼剛剛換過，請重新登入再綁定' USING ERRCODE = 'insufficient_privilege';$b$, 'NULL;');
    WHEN 'identity_table_readable' THEN EXECUTE 'GRANT SELECT ON auth.external_identity TO fgis_app';
    WHEN 'identity_log_full' THEN EXECUTE $b$DROP TRIGGER t90_identity_log ON auth.external_identity;
      CREATE TRIGGER t90_identity_log AFTER INSERT OR UPDATE OR DELETE ON auth.external_identity FOR EACH ROW EXECUTE FUNCTION core.trg_change_log('user_id', 'provider')$b$;
    WHEN 'identity_reset_keeps' THEN PERFORM pg_temp.break_func('auth.reset_confirm(bytea, text)',
      'DELETE FROM auth.external_identity i WHERE i.user_id = t.user_id;', 'NULL;');
    WHEN 'identity_clear_anyone' THEN PERFORM pg_temp.break_func('admin.identity_clear(text, bigint)',
      'PERFORM admin.check_manage_user(p_actor, p_user_id);', 'NULL;');
    WHEN 'account_locale_dropped' THEN PERFORM pg_temp.break_func('auth.signup_create_user(text, text, text, bigint[], text)',
      'CASE WHEN core.ui_locale_ok(p_locale) THEN p_locale END', 'NULL');
    WHEN 'attribution_no_geom' THEN PERFORM pg_temp.break_func('api.map_attribution()',
      'WHERE gm.source_code IS NOT NULL', 'WHERE false');
    WHEN 'attribution_no_external' THEN PERFORM pg_temp.break_func('api.map_attribution()',
      'ON e.feature_id = v.id', 'ON false');
    WHEN 'attribution_all_status' THEN PERFORM pg_temp.break_func('api.map_attribution()',
      'FROM core.v_visible_scoped v
    JOIN core.feature_geom fg ON fg.feature_id = v.id
    JOIN core.geom gm', 'FROM (SELECT f.id, fc.type_code AS primary_type FROM core.feature f JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary) v
    JOIN core.feature_geom fg ON fg.feature_id = v.id
    JOIN core.geom gm');
    WHEN 'search_line_featured_off' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      'EXISTS (SELECT 1 FROM core.featured_landmark fl WHERE fl.feature_id = tl.id)', 'false');
    WHEN 'search_no_alias' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      $b$WHERE core.search_norm(fn.name) LIKE '%' || p.pat || '%'$b$, $b$WHERE false$b$);
    WHEN 'search_history_current' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      $b$WHERE core.search_norm(fn.name) LIKE '%' || p.pat || '%'$b$,
      $b$WHERE core.search_norm(fn.name) LIKE '%' || p.pat || '%' AND fn.valid_to IS NULL$b$);
    WHEN 'search_no_class' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      'JOIN core.feature_class fc ON fc.type_code = s.code', 'JOIN core.feature_class fc ON false');
    WHEN 'search_class_primary_only' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      'JOIN core.feature_class fc ON fc.type_code = s.code', 'JOIN core.feature_class fc ON fc.type_code = s.code AND fc.is_primary');
    -- 0031 起下層依分類樹（core.type_ancestor）展開
    WHEN 'search_no_subtree' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      'JOIN core.type_ancestor sub ON sub.ancestor = t.code', 'JOIN core.type_ancestor sub ON sub.ancestor = t.code AND sub.depth = 0');
    WHEN 'search_class_building' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      $b$FROM pub.building bd WHERE bd.id = b.fid AND b.match <> 'class'$b$, 'FROM pub.building bd WHERE bd.id = b.fid');
    WHEN 'search_rank_flat' THEN
      PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
        'ORDER BY CASE WHEN b.tier >= 5 THEN 5 ELSE b.tier END,', 'ORDER BY');
      PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
        'b.tier, k.is_featured DESC', 'k.is_featured DESC');
    WHEN 'search_near_tiers_split' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      'CASE WHEN b.tier >= 5 THEN 5 ELSE b.tier END', 'b.tier');
    WHEN 'admin_guard_off' THEN EXECUTE 'ALTER TABLE auth.app_user DISABLE TRIGGER t05_admin_guard';
    WHEN 'admin_guard_no_self' THEN PERFORM pg_temp.break_func('auth.trg_admin_guard()',
      $b$current_setting('fgis.user', true) = OLD.username THEN$b$, 'false THEN');
    WHEN 'admin_setting_no_range' THEN PERFORM pg_temp.break_func('admin.set_setting(text, numeric)',
      'IF p_value IS NULL OR p_value < s.min_value OR p_value > s.max_value THEN', 'IF false THEN');
    WHEN 'admin_featured_any' THEN PERFORM pg_temp.break_func('admin.set_featured(bigint, smallint, smallint, text)',
      'AND NOT EXISTS (SELECT 1 FROM pub.water_single ws WHERE ws.id = p_id) THEN', 'AND false THEN');
    WHEN 'admin_public' THEN EXECUTE 'GRANT EXECUTE ON FUNCTION admin.settings() TO PUBLIC';
    WHEN 'featured_issue_later_off' THEN PERFORM pg_temp.break_view('admin.v_featured', $b$'later'::text$b$, 'NULL::text');
    WHEN 'featured_issue_noeffect_off' THEN PERFORM pg_temp.break_view('admin.v_featured', $b$'no_effect'::text$b$, 'NULL::text');
    WHEN 'featured_page_no_town' THEN PERFORM pg_temp.break_func('admin.featured_page(text, text, text, text, text, integer, integer)',
      '(p_town IS NULL OR x.town_code = p_town)', 'true');
    WHEN 'featured_page_no_total' THEN PERFORM pg_temp.break_func('admin.featured_page(text, text, text, text, text, integer, integer)',
      'count(*) OVER () AS total', 'NULL::bigint AS total');
    WHEN 'featured_default_no_anchor' THEN PERFORM pg_temp.break_view('admin.v_featured',
      'COALESCE(an.min_zoom, d.min_zoom) AS min_zoom', 'd.min_zoom AS min_zoom');
    WHEN 'featured_view_no_bbox' THEN PERFORM pg_temp.break_func(
      'admin.featured_in_view(double precision, double precision, double precision, double precision, integer)',
      'WHERE x.rep_point && box.g', 'WHERE true');
    WHEN 'type_merge_no_alias' THEN PERFORM pg_temp.break_func('admin.merge_type(text, text)',
      E'INSERT INTO core.feature_type_alias (type_code, name, merged_from) VALUES (p_to, f.name_zh, p_from)
  ON CONFLICT DO NOTHING;', 'NULL;');
    WHEN 'search_no_type_alias' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      'WHERE al.type_code = t.code AND', 'WHERE false AND');
    WHEN 'edit_allow_sorting' THEN PERFORM pg_temp.break_func('edit.set_classes_main(bigint, text, text, text, text)',   -- 0083 起（edit.set_classes 拿掉）
      $b$JOIN core.feature_type t ON t.code = c AND t.state <> 'active'$b$, 'JOIN core.feature_type t ON false');
    WHEN 'split_no_auto_retire' THEN PERFORM pg_temp.break_func('admin.move_features(text, text, bigint[])',
      $b$IF f.state = 'sorting' AND left_ = 0 THEN$b$, 'IF false THEN');
    WHEN 'reclass_no_geom_check' THEN PERFORM pg_temp.break_func('admin._reclass(text, text, bigint[])',
      'AND NOT (fg.role = ANY (roles));', 'AND false;');
    -- 單一表的 view，pg_get_viewdef 印出來不帶別名（WHERE hidden_eff），2026-10-13 第一次寫成 t.hidden_eff 找不到
    WHEN 'type_hidden_off' THEN PERFORM pg_temp.break_view('core.v_type_hidden', 'WHERE hidden_eff', 'WHERE false');
    WHEN 'type_hidden_no_inherit' THEN PERFORM pg_temp.break_func('core.trg_type_hidden_refresh()',
      'WHERE a.type_code = c.code AND h.map_hidden', 'WHERE a.type_code = c.code AND a.depth = 0 AND h.map_hidden');
    WHEN 'tree_check_off' THEN EXECUTE 'ALTER TABLE core.feature_type DISABLE TRIGGER t05_tree_check';
    WHEN 'ancestor_stale' THEN EXECUTE 'ALTER TABLE core.feature_type DISABLE TRIGGER t70_ancestor_refresh';
    WHEN 'line_min_zoom_0' THEN UPDATE core.feature_type_display SET min_zoom = 0 WHERE type_code = 'TRN' AND role = 'centerline';
    WHEN 'line_view_no_hidden' THEN PERFORM pg_temp.break_view('core.v_line_area', 'th.code = COALESCE(fg.type_code, vf.primary_type)', 'false');
    WHEN 'house_type_from_attr' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('building_part'),   -- 0079 起本體在 pub.building_part
      'hm.external_code AS house_type', $b$(vf.attrs ->> 'house_type'::text) AS house_type$b$);
    WHEN 'secondary_rule_off' THEN PERFORM pg_temp.break_func('core.check_feature_integrity(bigint)',
      $b$AND split_part(s.type_code, '.', 1) <> split_part(pt, '.', 1)$b$, 'AND false');
    WHEN 'reclass_no_max' THEN PERFORM pg_temp.break_func('admin._reclass(text, text, bigint[])',
      $b$IF n > core.setting_value('admin.reclass_max') THEN$b$, 'IF false THEN');
    WHEN 'building_type_hidden_off' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('building_part'),   -- 0079 起本體在 pub.building_part
      'bh.code = COALESCE(fg.type_code, vf.primary_type)', 'false');
    WHEN 'house_map_not_unique' THEN EXECUTE 'DROP INDEX core.feature_type_mapping_b1b_type_uq';
    WHEN 'house_type_any_state' THEN PERFORM pg_temp.break_func('edit.set_classes_main(bigint, text, text, text, text)',   -- 0080 起建物走通用編輯
      $b$JOIN core.feature_type t ON t.code = c AND t.state <> 'active'$b$, 'JOIN core.feature_type t ON false');
    WHEN 'search_jit_on' THEN EXECUTE 'ALTER FUNCTION api.search_features(text, double precision, double precision, integer) RESET jit';
    WHEN 'search_rpc_default' THEN EXECUTE 'ALTER FUNCTION api.search_features(text, double precision, double precision, integer) RESET random_page_cost';
    WHEN 'line_level_ignored' THEN UPDATE ref.feature_level SET z_offset = 0 WHERE code = 'elevated';
    -- 兩條路徑的結果相同，只切換路徑測不出來：改成讓那一條取不到資料
    WHEN 'tile_wide_off' THEN PERFORM pg_temp.break_func(pg_temp.tile_fn('tile_transport_line(integer, integer, integer)'),
      'WHERE z BETWEEN l.min_zoom AND l.max_zoom OFFSET 0', 'WHERE false OFFSET 0');
    WHEN 'tile_narrow_off' THEN PERFORM pg_temp.break_func(pg_temp.tile_fn('tile_transport_line(integer, integer, integer)'),
      'WHERE c.geom && q AND z BETWEEN', 'WHERE false AND z BETWEEN');
    WHEN 'search_no_transport' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      $b$tl WHERE split_part(vf.primary_type, '.', 1) = 'TRN' AND tl.id = b.fid AND b.match <> 'class'$b$, 'tl WHERE false');
    WHEN 'attr_path_dup_off' THEN PERFORM pg_temp.break_func('core.trg_attr_def_rules()', 'IF dup IS NOT NULL THEN', 'IF false THEN');
    WHEN 'attr_immutable_off' THEN PERFORM pg_temp.break_func('core.trg_attr_def_rules()',
      $b$IF TG_OP = 'UPDATE' AND (NEW.type_code, NEW.code, NEW.data_type, NEW.code_list)$b$, $b$IF false AND (NEW.type_code, NEW.code, NEW.data_type, NEW.code_list)$b$);
    WHEN 'attr_max_off' THEN PERFORM pg_temp.break_func('core.attr_value_error(core.type_attr_def, jsonb)',
      'IF d.max_value IS NOT NULL AND n > d.max_value THEN', 'IF false THEN');
    WHEN 'attr_code_any' THEN PERFORM pg_temp.break_func('core.attr_value_error(core.type_attr_def, jsonb)',
      $b$IF NOT EXISTS (SELECT 1 FROM core.code_list_item i WHERE i.list_code = d.code_list AND i.code = s AND i.state = 'active') THEN$b$, 'IF false THEN');
    WHEN 'attr_path_any' THEN PERFORM pg_temp.break_func('core.trg_class_attrs()', 'IF NOT core.attr_on_path(d.id, NEW.type_code) THEN', 'IF false THEN');
    WHEN 'attr_keep_move_off' THEN PERFORM pg_temp.break_func('core.trg_class_attrs()',
      $b$IF TG_OP = 'UPDATE' AND moved AND NOT core.attr_on_path(k::integer, NEW.type_code) THEN$b$, 'IF false THEN');
    WHEN 'attr_keep_delete_off' THEN PERFORM pg_temp.break_func('core.trg_class_attrs_keep()', $b$IF OLD.attrs <> '{}' AND$b$, 'IF false AND');
    WHEN 'attr_restore_off' THEN PERFORM pg_temp.break_func('core.trg_class_attrs()', 'IF kept IS NOT NULL THEN', 'IF false THEN');
    WHEN 'attr_api_hidden' THEN PERFORM pg_temp.break_func('api.feature_attrs(bigint)',
      'WHERE EXISTS (SELECT 1 FROM core.v_visible_feature v WHERE v.id = p_id)', '');
    WHEN 'attr_patch_no_expect' THEN PERFORM pg_temp.break_func('edit.patch_class_attrs(bigint, text, jsonb, jsonb)',
      'IF NULLIF(cur -> k,', 'IF false AND NULLIF(cur -> k,');
    WHEN 'attr_delete_in_use' THEN PERFORM pg_temp.break_func('admin.delete_attr_def(integer)', 'IF admin._attr_in_use(p_id) THEN', 'IF false THEN');
    WHEN 'attr_grant_app' THEN EXECUTE 'GRANT SELECT ON core.type_attr_def TO fgis_app';
    WHEN 'attr_tiles_any' THEN EXECUTE 'DROP TRIGGER t99_tiles_notify ON core.feature_class;
      CREATE TRIGGER t99_tiles_notify AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON core.feature_class
        FOR EACH STATEMENT EXECUTE FUNCTION core.trg_tiles_notify()';
    WHEN 'attr_touch_off' THEN PERFORM pg_temp.break_func('edit.patch_class_attrs(bigint, text, jsonb, jsonb)',
      $b$PERFORM set_config('fgis.touch_feature', p_id::text, true);$b$, 'NULL;');
    WHEN 'attr_touch_bumps' THEN PERFORM pg_temp.break_func('edit.patch_class_attrs(bigint, text, jsonb, jsonb)',
      $b$PERFORM set_config('fgis.touch_feature', p_id::text, true);$b$, $b$PERFORM set_config('fgis.bump_feature', p_id::text, true);$b$);
    -- 結構的欄位編號查不到。pg_get_viewdef 會把子查詢的別名 d 改名（2026-10-18 實測變成 d_1），只換別名後面一定只出現一次的那段
    WHEN 'building_attr_view_off' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('building_part'),   -- 0079 起本體在 pub.building_part
      $b$'structure'::text)) AS structure$b$, $b$'zz_none'::text)) AS structure$b$);
    WHEN 'display_eff_stale' THEN
      EXECUTE 'ALTER TABLE core.feature_type DISABLE TRIGGER t75_display_refresh';
      EXECUTE 'ALTER TABLE core.feature_type_display DISABLE TRIGGER t75_display_refresh';
    WHEN 'display_reset_no_guard' THEN PERFORM pg_temp.break_func('admin.reset_type_display(text, text)',
      'IF NOT EXISTS (SELECT 1 FROM core.feature_type_display x', 'IF false AND NOT EXISTS (SELECT 1 FROM core.feature_type_display x');
    WHEN 'delete_type_in_use' THEN PERFORM pg_temp.break_func('admin.delete_type(text)',
      'IF EXISTS (SELECT 1 FROM core.feature_class WHERE type_code = p_code) THEN', 'IF false THEN');
    WHEN 'style_valid_off' THEN PERFORM pg_temp.break_func('core.map_style_valid(text, jsonb)',
      $b$WHEN p_style IS NULL OR jsonb_typeof(p_style) <> 'object' THEN false$b$, 'WHEN true THEN true');
    WHEN 'style_etag_static' THEN PERFORM pg_temp.break_func('api.map_style()', 'md5(s.j::text)', $b$'x'::text$b$);
    WHEN 'style_delete_in_use' THEN PERFORM pg_temp.break_func('admin.delete_style(text)', 'IF users IS NOT NULL THEN', 'IF false THEN');
    WHEN 'style_type_kind_off' THEN PERFORM pg_temp.break_func('admin.set_type_style(text, text, text)',
      $b$IF (p_role = 'anchor') <> (k = 'symbol') THEN$b$, 'IF false THEN');
    WHEN 'search_no_near' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      'THEN ST_SetSRID(ST_MakePoint(near_lon, near_lat), 4326) END AS near', 'THEN NULL::geometry END AS near');
    WHEN 'search_public' THEN EXECUTE 'GRANT USAGE ON SCHEMA api TO PUBLIC;
      GRANT EXECUTE ON FUNCTION api.search_features(text, double precision, double precision, integer) TO PUBLIC';
    WHEN 'search_no_escape' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      $b$replace(replace(replace(n.nq, E'\\', E'\\\\'), '%', E'\\%'), '_', E'\\_')$b$, 'n.nq');
    WHEN 'search_bypass_building_view' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      'FROM pub.building bd WHERE bd.id = b.fid',
      $b$FROM (SELECT f.id, 'STR.BLD'::text AS type_code, NULL::smallint AS min_zoom, NULL::smallint AS label_min_zoom
              FROM core.feature f JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary AND fc.type_code LIKE 'STR.BLD%') bd
            WHERE bd.id = b.fid$b$);
    WHEN 'edit_no_relation' THEN PERFORM pg_temp.break_func('edit.trg_feature()',   -- 0083 起（原本是 edit.trg_landmark 的 set_link）
      'PERFORM edit.set_located_in(fid, NEW.located_in);', 'NULL;');
    WHEN 'edit_source_spoof' THEN EXECUTE 'ALTER FUNCTION edit.trg_feature() RESET fgis.source';
    WHEN 'edit_integrity_invoker' THEN EXECUTE 'ALTER FUNCTION core.trg_feature_integrity() SECURITY INVOKER';
    WHEN 'edit_no_history' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      'changed := edit.keep_old_name(fid, OLD.name, nm) OR changed;', 'NULL;');
    WHEN 'edit_no_version_check' THEN PERFORM pg_temp.break_func('edit.check_version(bigint, integer)',
      'IF v IS DISTINCT FROM p_base THEN', 'IF false THEN');
    WHEN 'edit_base_optional' THEN
      PERFORM pg_temp.break_func('edit.check_version(bigint, integer)', 'IF p_base IS NULL THEN', 'IF false THEN');
      PERFORM pg_temp.break_func('edit.check_version(bigint, integer)', 'IF v IS DISTINCT FROM p_base THEN', 'IF v <> p_base THEN');
    WHEN 'edit_bump_twice' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      'IF changed AND (SELECT version FROM core.feature WHERE id = fid) = v0 THEN', 'IF changed THEN');
    WHEN 'edit_reorder_counts' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      'OR edit.norm_types(NEW.extra_types, NEW.type_code) IS DISTINCT FROM edit.norm_types(OLD.extra_types, OLD.type_code) THEN',
      'OR NEW.extra_types IS DISTINCT FROM OLD.extra_types THEN');
    WHEN 'edit_delete_real' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      'UPDATE core.feature SET status = st, exist_to = COALESCE(exist_to, et),',
      'DELETE FROM core.feature WHERE id = fid; UPDATE core.feature SET status = st, exist_to = COALESCE(exist_to, et),');
    WHEN 'edit_reopen_keep_end' THEN PERFORM pg_temp.break_func('edit.trg_feature()', 'et := NULL;', 'et := et;');
    WHEN 'edit_geom_exact' THEN PERFORM pg_temp.break_func('edit.geom_moved(geometry, geometry)',
      $b$> core.setting_value('edit.geom_moved_m')$b$, '> 0');
    WHEN 'edit_no_confirm' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      'changed := edit.confirm_link(fid) OR changed;', 'NULL;');
    WHEN 'edit_no_actor' THEN PERFORM pg_temp.break_func('edit.require_actor()',
      $b$IF NULLIF(current_setting('fgis.user', true), '') IS NULL THEN$b$, 'IF false THEN');
    WHEN 'edit_grant_core' THEN EXECUTE 'GRANT SELECT ON core.feature TO fgis_app; GRANT INSERT ON core.feature_name TO fgis_app';
    WHEN 'today_tw_utc' THEN PERFORM pg_temp.break_func('core.today_tw(timestamp with time zone)',
      $b$AT TIME ZONE 'Asia/Taipei'$b$, $b$AT TIME ZONE 'UTC'$b$);
    WHEN 'options_footprint_all' THEN PERFORM pg_temp.break_func('edit.options()',
      $b$'footprint' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}'))$b$, 'true');
    WHEN 'edit_rejected_stays' THEN PERFORM pg_temp.break_func('edit.set_located_in(bigint, bigint)',
      $b$AND review_status <> 'confirmed';$b$, $b$AND false;$b$);
    WHEN 'edit_delete_inactive' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      $b$RAISE EXCEPTION '目前狀態是「%」，不能再刪除；要改狀態請用修改', (SELECT name_zh FROM ref.feature_status WHERE code = OLD.status);$b$,
      'RETURN OLD;');
    WHEN 'edit_link_dead_building' THEN PERFORM pg_temp.break_func('edit.set_located_in(bigint, bigint)',
      'OR NOT edit.is_visible((SELECT status FROM core.feature WHERE id = p_bid FOR NO KEY UPDATE)) THEN', 'THEN');
    WHEN 'parts_orphan' THEN PERFORM pg_temp.break_func('edit.check_no_active_parts(bigint)',
      'IF names IS NOT NULL THEN', 'IF false THEN');
    WHEN 'dup_status_free' THEN PERFORM pg_temp.break_func('edit.check_status(text, text)',
      $b$IF p_new = 'duplicate' AND p_old IS DISTINCT FROM 'duplicate' THEN$b$, 'IF false THEN');
    WHEN 'dup_status_menu' THEN PERFORM pg_temp.break_func('edit.options()',
      $b$s.code NOT IN ('merged', 'duplicate')$b$, $b$s.code <> 'merged'$b$);
    WHEN 'group_cycle' THEN PERFORM pg_temp.break_func('core.trg_group_no_cycle()', 'IF EXISTS (', 'IF false AND EXISTS (');
    WHEN 'parts_close_skip' THEN PERFORM pg_temp.break_func('edit.close_with_parts(bigint, integer, bigint[])',
      'FOREACH x IN ARRAY cur LOOP', $b$FOREACH x IN ARRAY '{}'::bigint[] LOOP$b$);
    WHEN 'parts_close_unchecked' THEN PERFORM pg_temp.break_func('edit.close_with_parts(bigint, integer, bigint[])',
      'IF cur IS DISTINCT FROM', 'IF false AND cur IS DISTINCT FROM');
    WHEN 'tiles_notify_missing' THEN EXECUTE 'DROP TRIGGER t99_tiles_notify ON core.feature_geom';
    WHEN 'options_no_settings' THEN PERFORM pg_temp.break_func('edit.options()', $b$'settings', $b$, $b$'x_settings', $b$);
    WHEN 'settings_ignored' THEN PERFORM pg_temp.break_func('edit.geom_moved(geometry, geometry)',
      $b$> core.setting_value('edit.geom_moved_m')$b$, '> 0.001');
    WHEN 'settings_no_range' THEN EXECUTE 'ALTER TABLE core.app_setting DROP CONSTRAINT app_setting_range';
    WHEN 'settings_app_write' THEN EXECUTE 'GRANT SELECT, UPDATE ON core.app_setting TO fgis_app';
    WHEN 'svc_can_write' THEN EXECUTE 'GRANT INSERT ON pub.landmark_point TO geoserver_rw';
    WHEN 'm4_app_insert' THEN EXECUTE 'GRANT INSERT ON core.change_log TO fgis_app';
    WHEN 'm4_trigger_public' THEN EXECUTE 'GRANT EXECUTE ON FUNCTION core.trg_change_log() TO PUBLIC';
    WHEN 'm4_pw_public' THEN EXECUTE 'GRANT EXECUTE ON FUNCTION auth.trg_password_log() TO PUBLIC';
    WHEN 'svc_col_update' THEN EXECUTE 'GRANT UPDATE (name) ON pub.landmark_point TO geoserver_rw';
    WHEN 'svc_edit_exec' THEN EXECUTE 'GRANT USAGE ON SCHEMA edit TO geoserver_rw; GRANT EXECUTE ON FUNCTION edit.options() TO geoserver_rw';
    WHEN 'm4_role_none' THEN PERFORM pg_temp.break_func('core.caller_role()', $b$NULLIF(current_setting('role'), 'none')$b$, $b$current_setting('role')$b$);
    WHEN 'm4_invoker' THEN EXECUTE 'ALTER FUNCTION core.trg_change_log() SECURITY INVOKER';
    WHEN 'm4_pw_invoker' THEN EXECUTE 'ALTER FUNCTION auth.trg_password_log() SECURITY INVOKER';
    WHEN 'm4_keys_current_user' THEN PERFORM pg_temp.break_func('core.trg_change_log()',
      'WHERE rolname = caller), false)', 'WHERE rolname = current_user), false)');
    WHEN 'm4_actor_owner' THEN PERFORM pg_temp.break_func('core.trg_change_log()',
      $b$COALESCE(NULLIF(current_setting('fgis.user', true), ''), caller),$b$, 'core.current_actor(),');
    WHEN 'display_min_zoom_0' THEN UPDATE core.feature_type_display SET min_zoom = 0 WHERE type_code = 'LMK' AND role = 'anchor';
    WHEN 'site_valid_off' THEN PERFORM pg_temp.break_func('edit.check_area(geometry, text)', 'IF NOT ST_IsValid(ng) THEN', 'IF false THEN');
    WHEN 'options_site_all' THEN PERFORM pg_temp.break_func('edit.options()',
      $b$'site' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}'))$b$, 'true');
    WHEN 'water_no_geom_check' THEN PERFORM pg_temp.break_func('edit.trg_feature()', $b$RAISE EXCEPTION '請在地圖上畫出形狀';$b$, 'NULL;');
    WHEN 'water_not_generic' THEN PERFORM pg_temp.break_func('edit.generic_ready(text,boolean)', $b$p_main = 'WTR' OR NOT$b$, 'NOT');
    WHEN 'water_geom_bumps_feature' THEN PERFORM pg_temp.break_func('edit.trg_shape()', 'PERFORM edit.touch_feature(x);', 'PERFORM edit.bump_version(x);');
    WHEN 'water_line_delete' THEN EXECUTE 'GRANT DELETE ON edit.shape TO fgis_app';
    WHEN 'water_no_history' THEN PERFORM pg_temp.break_func('edit.trg_feature()', 'changed := edit.keep_old_name(fid, OLD.name, nm) OR changed;', 'NULL;');
    WHEN 'split_no_relation' THEN PERFORM pg_temp.break_func('edit.shape_split(bigint,integer,jsonb)',
      $b$  VALUES (nid, p_id, 'split_from', core.today_tw(), 'confirmed');$b$, $b$  SELECT nid, p_id, 'split_from', core.today_tw(), 'confirmed' WHERE false;$b$);
    WHEN 'split_keep_all' THEN PERFORM pg_temp.break_func('edit.shape_split(bigint,integer,jsonb)',
      'IF NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id) THEN', 'IF false THEN');
    WHEN 'merge_no_dissolve' THEN PERFORM pg_temp.break_func('edit.merge_into(bigint, bigint)',
      'SET geom = core.dissolve_shapes(l.role, ARRAY[geom, (SELECT x.geom FROM core.geom x WHERE x.id = l.geom_id)]),', 'SET geom = geom,');
    WHEN 'merge_no_relation' THEN PERFORM pg_temp.break_func('edit.merge_into(bigint, bigint)',
      $b$VALUES (p_drop, p_keep, 'merged_into', today, 'confirmed');$b$, $b$SELECT p_drop, p_keep, 'merged_into', today, 'confirmed' WHERE false;$b$);
    WHEN 'merge_group_parent_ok' THEN PERFORM pg_temp.break_func('edit.merge_into(bigint, bigint)',
      $b$IF EXISTS (SELECT 1 FROM core.feature_relation WHERE to_feature = p_drop AND rel_type = 'grouped_in' AND valid_to IS NULL) THEN$b$, 'IF false THEN');
    WHEN 'water_grant_public' THEN EXECUTE 'GRANT EXECUTE ON FUNCTION edit.default_single(bigint, text, text) TO PUBLIC';
    WHEN 'water_layer_split' THEN PERFORM pg_temp.break_func('core.shape_layer(text,text)',
      $b$WHEN 'WTR' THEN 'water'$b$, $b$WHEN 'WTR' THEN CASE WHEN p_role = 'surface' THEN 'water_area' ELSE 'water_line' END$b$);
    WHEN 'style_dash_any' THEN PERFORM pg_temp.break_func('core.map_style_valid(text, jsonb)',
      $b$p_style ->> 'dash' IN ('solid', 'dash', 'dot', 'dashdot')$b$, 'true');
    WHEN 'style_arrow_on_fill' THEN PERFORM pg_temp.break_func('core.map_style_valid(text, jsonb)',
      $b$OR (p_kind = 'line' AND k = 'arrow')$b$, $b$OR k = 'arrow'$b$);
    WHEN 'icon_svg_check_off' THEN PERFORM pg_temp.break_func('core.map_icon_svg_ok(text)',
      'length(p_svg) BETWEEN 20 AND 20000', 'true OR length(p_svg) BETWEEN 20 AND 20000');
    WHEN 'style_icon_missing_ok' THEN PERFORM pg_temp.break_func('core.trg_map_style_icon()',
      'AND NOT EXISTS (SELECT 1 FROM core.map_icon WHERE icon_key = k) THEN', 'AND false THEN');
    WHEN 'icon_delete_in_use' THEN PERFORM pg_temp.break_func('core.trg_map_style_icon()',
      $b$IF k IS NOT NULL AND (TG_OP = 'DELETE'$b$, $b$IF false AND (TG_OP = 'DELETE'$b$);
    WHEN 'icons_not_in_api' THEN PERFORM pg_temp.break_func('api.map_style()',
      $b$'icons', COALESCE($b$, $b$'icons', '{}'::jsonb, 'x', COALESCE($b$);
    WHEN 'icon_grant_public' THEN EXECUTE 'GRANT EXECUTE ON FUNCTION admin.save_icon(text, text, text) TO PUBLIC';
    -- 試跑時 0049 剛在同一個交易裡改過 feature_geom，延後的完整性檢查還沒跑，ALTER TABLE 會被擋
    -- （cannot ALTER TABLE because it has pending trigger events，2026-10-23 試跑）：先讓它跑完、改完再延後回去
    WHEN 'as_shape_any_role' THEN
      SET CONSTRAINTS core.t95_integrity IMMEDIATE;
      EXECUTE 'ALTER TABLE core.feature_geom DROP CONSTRAINT feature_geom_as_shape_role';
      SET CONSTRAINTS core.t95_integrity DEFERRED;
    WHEN 'single_display_missing' THEN EXECUTE $b$DELETE FROM core.feature_type_display WHERE role = 'single' AND type_code = 'WTR'$b$;
    WHEN 'center_style_solid' THEN EXECUTE $b$UPDATE core.feature_type_display SET style_key = 'wtr.river' WHERE role = 'centerline' AND type_code = 'WTR'$b$;
    WHEN 'single_view_all_centerlines' THEN PERFORM pg_temp.break_view('core.v_line_single', ' AND fg.as_shape', '');
    WHEN 'single_tile_empty' THEN PERFORM pg_temp.break_func(pg_temp.tile_fn('tile_water_single(integer, integer, integer)'), 'RETURN mvt;', 'RETURN NULL;');
    WHEN 'moved_ignores_direction' THEN PERFORM pg_temp.break_func('edit.geom_moved(geometry, geometry)',
      'WHEN ST_Dimension(a) = 1 AND ST_Dimension(b) = 1', 'WHEN false');
    WHEN 'landmark_not_generic' THEN PERFORM pg_temp.break_func('edit.generic_ready(text,boolean)', $b$OR p_main = 'LMK'$b$, 'OR false');
    WHEN 'transport_not_generic' THEN PERFORM pg_temp.break_func('edit.generic_ready(text,boolean)', $b$OR p_main = 'TRN'$b$, 'OR false');
    WHEN 'transport_role_max' THEN EXECUTE $b$INSERT INTO core.type_role_rule (type_code, role, max_n) VALUES ('TRN', 'centerline', 1)$b$;
    WHEN 'located_in_ignored' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      'changed := edit.set_located_in(fid, NEW.located_in) OR changed;', 'NULL;');
    WHEN 'located_any_target' THEN PERFORM pg_temp.break_func('edit.set_located_in(bigint,bigint)',
      'IF NOT core.is_building(p_bid)', 'IF false AND NOT core.is_building(p_bid)');
    WHEN 'located_with_site_ok' THEN PERFORM pg_temp.break_func('edit.set_located_in(bigint,bigint)',
      $b$IF EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id AND role = 'site') THEN$b$, 'IF false THEN');
    WHEN 'site_with_located_ok' THEN PERFORM pg_temp.break_func('core.check_feature_integrity(bigint)',
      'AND EXISTS (SELECT 1 FROM core.feature_relation r', 'AND false AND EXISTS (SELECT 1 FROM core.feature_relation r');
    WHEN 'save_no_confirm' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      'changed := edit.confirm_link(fid) OR changed;', 'NULL;');
    WHEN 'options_no_role_layers' THEN PERFORM pg_temp.break_func('edit.options()', $b$'roleLayers', $b$, $b$'x_roleLayers', $b$);
    WHEN 'landmark_area_link_off' THEN DELETE FROM core.layer_link WHERE layer_a = 'building' AND layer_b = 'landmark_area';
    WHEN 'moved_ignores_vertices' THEN PERFORM pg_temp.break_func('edit.geom_moved(geometry, geometry)',
      'ST_NPoints(a) <> ST_NPoints(b)', 'ST_NPoints(a) <> ST_NPoints(a)');   -- 第 238 項以 ST_NPoints 判斷 0081 套用了沒，替換後要還留著
    WHEN 'single_tile_public' THEN EXECUTE 'GRANT EXECUTE ON FUNCTION pub.tile_water_single(integer, integer, integer) TO PUBLIC';
    WHEN 'single_default_off' THEN PERFORM pg_temp.break_func('edit.add_shape(bigint,text,geometry,text,boolean)',
      'sh := COALESCE(p_as_shape, edit.default_single(p_id, p_role, p_type));', 'sh := COALESCE(p_as_shape, false);');
    WHEN 'split_drops_single' THEN PERFORM pg_temp.break_func('edit.shape_split(bigint,integer,jsonb)',
      'glink.src, glink.as_shape, glink.type_code)', 'glink.src, false, glink.type_code)');   -- 0059 起連結多帶比例尺、分類
    WHEN 'cut_outside_not_single' THEN PERFORM pg_temp.break_func('core.split_centerline_by_surface(bigint, numeric)',
      $b$VALUES (p_feature, gid, 'centerline', r.min_zoom, r.max_zoom, r.src, true)$b$, $b$VALUES (p_feature, gid, 'centerline', r.min_zoom, r.max_zoom, r.src, false)$b$);
    WHEN 'cut_no_orient' THEN PERFORM pg_temp.break_func('core.orient_like(geometry, geometry)',
      'THEN ST_Reverse(p.geom) ELSE p.geom END', 'THEN p.geom ELSE p.geom END');
    WHEN 'cut_min_ignored' THEN PERFORM pg_temp.break_func('core.split_centerline_by_surface(bigint, numeric)',
      'OR core.len_m(outs) < p_min_m THEN', 'THEN');
    WHEN 'shape_width_stale' THEN PERFORM pg_temp.break_func('core.trg_shape_width_geom()',
      'PERFORM core.refresh_shape_width(f);', 'NULL;');
    WHEN 'shape_zoom_ignores_setting' THEN PERFORM pg_temp.break_view('core.v_shape_zoom', 'SELECT app_setting.value', 'SELECT 4::numeric AS value');
    WHEN 'surface_zoom_floor_only' THEN PERFORM pg_temp.break_view('core.v_line_area', 'SELECT sz.zoom', 'SELECT NULL::smallint AS zoom');
    WHEN 'shape_zoom_no_centerline' THEN PERFORM pg_temp.break_view('core.v_shape_zoom', $b$c.role = 'centerline'::text$b$, 'true');
    WHEN 'overview_missing' THEN PERFORM pg_temp.break_view('core.v_line_single', 'AND NOT fg.as_shape', 'AND false');
    WHEN 'overview_past_switch' THEN PERFORM pg_temp.break_view('core.v_line_single', 'sz.zoom - 1', 'sz.zoom');
    WHEN 'road_zoom_kept' THEN EXECUTE $b$UPDATE core.feature_geom SET min_zoom = 15
      WHERE (feature_id, geom_id) = (SELECT fg.feature_id, fg.geom_id FROM core.feature_geom fg
                                     JOIN core.feature_class c ON c.feature_id = fg.feature_id AND c.is_primary
                                     WHERE c.type_code LIKE 'TRN.942%' AND fg.role = 'centerline' ORDER BY fg.geom_id LIMIT 1)$b$;
    WHEN 'road_not_regraded' THEN EXECUTE $b$UPDATE core.feature_class SET type_code = 'TRN.9420600'
      WHERE is_primary AND feature_id = (SELECT min(feature_id) FROM core.feature_class WHERE is_primary AND type_code = 'TRN.9420600.LV2')$b$;
    WHEN 'setting_no_notify' THEN EXECUTE 'DROP TRIGGER t99_tiles_notify ON core.app_setting';
    WHEN 'manual_ignored' THEN PERFORM pg_temp.break_view('core.v_shape_zoom', 'COALESCE((( SELECT f.shape_zoom', 'COALESCE((( SELECT NULL::smallint AS shape_zoom');
    WHEN 'manual_no_range' THEN PERFORM pg_temp.break_func('edit.trg_feature()', 'NEW.shape_zoom NOT BETWEEN 10 AND 22', 'false');
    WHEN 'manual_not_saved' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      'UPDATE core.feature SET shape_zoom = NEW.shape_zoom WHERE id = fid;', 'NULL;');
    WHEN 'cut_no_length_check' THEN PERFORM pg_temp.break_func('edit.shape_cut(bigint,bigint,integer,geometry,geometry)',
      'OR abs(core.len_m(kg) + core.len_m(tg) - core.len_m(og)) > tol THEN', 'THEN');
    WHEN 'cut_drops_single' THEN PERFORM pg_temp.break_func('edit.shape_cut(bigint,bigint,integer,geometry,geometry)',
      'l.src, l.as_shape, l.type_code);', 'l.src, false, l.type_code);');
    WHEN 'cut_same_feature' THEN PERFORM pg_temp.break_func('edit.shape_cut(bigint,bigint,integer,geometry,geometry)',
      $b$VALUES (nid, ngid, 'centerline', l.min_zoom$b$, $b$VALUES (p_id, ngid, 'centerline', l.min_zoom$b$);
    WHEN 'cut_no_copy_names' THEN PERFORM pg_temp.break_func('edit.clone_feature(bigint)',
      'FROM core.feature_name WHERE feature_id = p_id ORDER BY id;', 'FROM core.feature_name WHERE false;');
    WHEN 'cut_no_group' THEN PERFORM pg_temp.break_func('edit.clone_feature(bigint)',
      $b$AND rel_type = 'grouped_in' AND valid_to IS NULL;$b$, 'AND false;');
    WHEN 'join_no_drop_version' THEN PERFORM pg_temp.break_func('edit.check_versions(bigint,integer,bigint,integer)',
      'CASE WHEN p_a < p_b THEN p_b_base ELSE p_a_base END);', '(SELECT version FROM core.feature WHERE id = GREATEST(p_a, p_b)));');
    WHEN 'one_shape_index_off' THEN EXECUTE 'DROP INDEX IF EXISTS core.feature_geom_one_shape_uq';
      IF to_regclass('core.type_role_rule') IS NOT NULL THEN EXECUTE $b$DELETE FROM core.type_role_rule WHERE type_code = 'LMK' AND role = 'anchor'$b$; END IF;   -- 0074；0085 起交通不限，改測地標的主點
    WHEN 'split_dup_geom' THEN PERFORM pg_temp.break_func('edit.shape_split(bigint,integer,jsonb)',
      $b$IF (SELECT count(*) <> count(DISTINCT e ->> 'geomId') FROM jsonb_array_elements(p_take) e) THEN$b$, 'IF false THEN');
    WHEN 'relations_no_history' THEN PERFORM pg_temp.break_func('edit.feature_relations(bigint)',
      $b$WHERE rel_type IN ('successor_of', 'split_from', 'merged_into', 'duplicate_of')$b$, $b$WHERE false AND rel_type IN ('successor_of')$b$);
    WHEN 'close_counts_buildings' THEN PERFORM pg_temp.break_func('edit.check_no_active_parts(bigint)',
      $b$AND NOT (vf.primary_type = 'STR.BLD' OR vf.primary_type LIKE 'STR.BLD.%');$b$, ';');
    WHEN 'parts_list_buildings' THEN PERFORM pg_temp.break_func('edit.active_parts_of(bigint)',
      $b$AND NOT (vf.primary_type = 'STR.BLD' OR vf.primary_type LIKE 'STR.BLD.%')$b$, '');
    WHEN 'shapes_no_effective_type' THEN PERFORM pg_temp.break_func('edit.feature_shapes_all(bigint)',
      $b$'typeCode', COALESCE(fg.type_code, pc.type_code)$b$, $b$'typeCode', fg.type_code$b$);
    WHEN 'shapes_area_from_3857' THEN PERFORM pg_temp.break_func('edit.feature_shapes_all(bigint)',
      'round(core.area_m(g.geom)::numeric)', 'round(ST_Area(ST_Transform(g.geom, 3857))::numeric)');
    WHEN 'options_no_roles' THEN PERFORM pg_temp.break_func('edit.options()',
      $b$'roles', to_jsonb(COALESCE(core.type_allowed_roles(t.code), '{}')),                 -- 0063：允許的形狀角色（第 2 區的樹）$b$,
      $b$'roles', '[]'::jsonb,$b$);
    WHEN 'building_short_ignored' THEN PERFORM pg_temp.break_func('edit.trg_feature()',   -- 0080 起建物走通用編輯
      '  changed := edit.set_short_name(fid, OLD.short_name, NEW.short_name) OR changed;', '  NULL;');
    WHEN 'building_from_ignored' THEN PERFORM pg_temp.break_func('edit.trg_feature()', '      exist_from = NEW.exist_from,', '      exist_from = exist_from,');
    WHEN 'water_from_ignored' THEN PERFORM pg_temp.break_func('edit.trg_feature()', '      exist_from = NEW.exist_from,', '      exist_from = exist_from,');
    WHEN 'building_close_no_date' THEN PERFORM pg_temp.break_func('edit.trg_feature()', '    et := COALESCE(et, core.today_tw());', '    et := et;');
    WHEN 'search_no_id' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      'WHERE f.id = substring(q FROM', 'WHERE false AND f.id = substring(q FROM');
    WHEN 'search_id_bare' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      '[#＃]\s*([0-9]{1,18})', '[#＃]?\s*([0-9]{1,18})');
    WHEN 'locate_no_duplicate' THEN PERFORM pg_temp.break_func('edit.locate_feature(bigint)',
      'r.rel_type = ''duplicate_of'' AND', 'r.rel_type = ''x_none'' AND');
    WHEN 'locate_active_only' THEN PERFORM pg_temp.break_func('edit.locate_feature(bigint)', 'WHERE f.id = p_id', 'WHERE f.id = p_id AND f.status = ''active''');
    WHEN 'outline_any_status' THEN PERFORM pg_temp.break_func('api.feature_outline(bigint)',
      'SELECT vf.id FROM core.v_visible_feature vf WHERE vf.id = p_id AND NOT pub.type_hidden(vf.primary_type)', 'SELECT f.id FROM core.feature f WHERE f.id = p_id');
    WHEN 'outline_child_any_status' THEN PERFORM pg_temp.break_func('api.feature_outline(bigint)',
      'JOIN core.v_visible_feature vf ON vf.id = r.from_feature AND NOT pub.type_hidden(vf.primary_type)', 'JOIN core.feature vf ON vf.id = r.from_feature');
    WHEN 'outline_no_children' THEN PERFORM pg_temp.break_func('api.feature_outline(bigint)',
      'r.rel_type = ''grouped_in'' AND', 'r.rel_type = ''x_none'' AND');
    WHEN 'merge_area_no_snap' THEN PERFORM pg_temp.break_func('edit.shape_merge_area(bigint,bigint,integer,bigint,bigint,integer)', 'ST_Snap(l.da, l.ka, tol)', 'l.da');
    WHEN 'merge_area_point_touch_ok' THEN PERFORM pg_temp.break_func('edit.shape_merge_area(bigint,bigint,integer,bigint,bigint,integer)',
      'IF ST_NumGeometries(g) >= ST_NumGeometries(ka) + ST_NumGeometries(da) THEN', 'IF false THEN');
    WHEN 'merge_area_no_move_located' THEN PERFORM pg_temp.break_func('edit.redirect_incoming(bigint,bigint)',
      'rel_type IN (''located_in'', ''duplicate_of'') AND valid_to IS NULL', 'rel_type IN (''x_none'') AND valid_to IS NULL');
    WHEN 'merged_needs_shapes' THEN PERFORM pg_temp.break_func('core.check_feature_integrity(bigint)',
      'IF EXISTS (SELECT 1 FROM core.feature WHERE id = p_id AND status = ''merged'')', 'IF false AND EXISTS (SELECT 1 FROM core.feature WHERE id = p_id AND status = ''merged'')');
    WHEN 'collect_no_move_located' THEN PERFORM pg_temp.break_func('edit.shape_collect(bigint,bigint,integer,bigint,bigint,integer)',
      'n := edit.redirect_incoming(p_fk, p_fd);', 'n := 0;');
    WHEN 'nogeom_shape_ok' THEN PERFORM pg_temp.break_func('core.check_feature_integrity(bigint)',
      'RAISE EXCEPTION ''圖徵 % 設定成沒有幾何，不能有形狀', 'RAISE NOTICE ''圖徵 % 設定成沒有幾何，不能有形狀');
    WHEN 'nogeom_building_ok' THEN PERFORM pg_temp.break_func('core.check_feature_integrity(bigint)',
      'RAISE EXCEPTION ''圖徵 % 的主分類是建物，建物一定要有建物面', 'RAISE NOTICE ''圖徵 % 的主分類是建物，建物一定要有建物面');
    WHEN 'search_no_group' THEN PERFORM pg_temp.break_func('api.search_features(text,double precision,double precision,integer)',
      'WHERE f0.id = b.fid AND f0.no_geom) m', 'WHERE f0.id = b.fid AND false) m');
    WHEN 'members_any_status' THEN PERFORM pg_temp.break_func('api.feature_members(bigint)',
      'JOIN core.v_visible_feature cv ON cv.id = r.from_feature AND NOT pub.type_hidden(cv.primary_type)',
      'JOIN (SELECT ff.id, ff.name, fc.type_code AS primary_type FROM core.feature ff JOIN core.feature_class fc ON fc.feature_id = ff.id AND fc.is_primary) cv ON cv.id = r.from_feature');
    WHEN 'bare_not_generic' THEN PERFORM pg_temp.break_func('edit.generic_ready(text,boolean)',
      'COALESCE(p_no_geom, false)   -- 改壞開關 bare_not_generic', 'false');
    WHEN 'bare_new_name_empty_ok' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      $b$IF NULLIF(btrim(NEW.name), '') IS NULL THEN   -- 改壞開關 bare_new_name_empty_ok$b$, 'IF false THEN');
    WHEN 'bare_building_ok' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      $b$IF tc = 'STR.BLD' OR tc LIKE 'STR.BLD.%' THEN   -- 改壞開關 bare_building_ok$b$, 'IF false THEN');
    WHEN 'bare_name_empty_ok' THEN PERFORM pg_temp.break_func('edit.trg_feature()', 'IF OLD.no_geom AND nm IS NULL THEN', 'IF false THEN');
    WHEN 'bare_class_one_kind' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      $b$PERFORM edit.set_classes_main(fid, split_part(COALESCE(tc, ''), '.', 1), '圖徵', tc, NEW.extra_types);$b$,
      $b$PERFORM edit.set_classes_main(fid, OLD.main_code, '圖徵', tc, NEW.extra_types);$b$);
    WHEN 'bare_end_with_members' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      E'      PERFORM edit.check_no_active_parts(fid);\n      PERFORM edit.check_no_occupants(fid);', '      PERFORM edit.check_no_occupants(fid);');
    WHEN 'bare_delete_with_members' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      E'    PERFORM edit.check_no_active_parts(fid);\n    PERFORM edit.check_no_occupants(fid);\n    et := core.today_tw();',
      E'    PERFORM edit.check_no_occupants(fid);\n    et := core.today_tw();');
    WHEN 'building_not_generic' THEN PERFORM pg_temp.break_func('edit.generic_ready(text,boolean)', $b$OR p_main = 'STR'$b$, 'OR false');
    WHEN 'building_min_off' THEN PERFORM pg_temp.break_func('core.check_feature_integrity(bigint)',
      'AND n < 1 THEN   -- 改壞開關 building_min_off', 'AND false THEN');
    WHEN 'building_part_single' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('building'), 'COALESCE(m.geom, p.geom)', 'p.geom');
    WHEN 'building_one_footprint' THEN
      EXECUTE $b$INSERT INTO core.type_role_rule (type_code, role, max_n, note) VALUES ('STR', 'footprint', 1, '冒煙測試改壞開關 building_one_footprint')$b$;
    WHEN 'layer_link_any' THEN PERFORM pg_temp.break_func('admin.set_layer_link(text,text,boolean)',
      'IF NOT EXISTS (SELECT 1 FROM core.link_layers() c WHERE c.code = p_a)', 'IF false AND NOT EXISTS (SELECT 1 FROM core.link_layers() c WHERE c.code = p_a)');
    WHEN 'options_no_layer_links' THEN PERFORM pg_temp.break_func('edit.options()',
      $b$'layerLinks', edit.layer_links(),$b$, $b$'layerLinks', '[]'::jsonb,$b$);
    WHEN 'extra_no_hidden' THEN PERFORM pg_temp.break_view('core.v_extra', 'core.v_type_hidden th', '(SELECT * FROM core.v_type_hidden WHERE false) th');
    WHEN 'extra_label_with_shape' THEN PERFORM pg_temp.break_func(pg_temp.tile_fn('tile_extra(integer,integer,integer)'),
      'AND z >= s.label_min_zoom AND z <= s.max_zoom', 'AND z >= GREATEST(s.label_min_zoom, s.min_zoom) AND z <= s.max_zoom');
    WHEN 'layer_main_builtin_ok' THEN PERFORM pg_temp.break_func('core.trg_map_layer_main_check()', 'IF core.builtin_main(NEW.main_code) THEN', 'IF false THEN');
    WHEN 'layer_off_with_mains' THEN PERFORM pg_temp.break_func('core.trg_map_layer_check()', 'IF OLD.active AND NOT NEW.active THEN', 'IF false THEN');
    WHEN 'search_no_extra' THEN PERFORM pg_temp.break_func('api.search_features(text,double precision,double precision,integer)',
      $b$AND ex.id = b.fid AND b.match <> 'class'$b$, 'AND false');
    WHEN 'extra_shape_no_name' THEN PERFORM pg_temp.break_func(pg_temp.tile_fn('tile_extra(integer,integer,integer)'), 's.name AS name,', 'NULL::text AS name,');
    WHEN 'towns_touch' THEN PERFORM pg_temp.break_func('api.search_features(text,double precision,double precision,integer)',
      $b$ST_Relate(vt.geom, d.geom, 'T********')$b$, 'ST_Intersects(vt.geom, d.geom)');   -- 0085 起逐塊判斷
    WHEN 'members_towns_touch' THEN PERFORM pg_temp.break_func('api.feature_members(bigint)',
      $b$ST_Relate(vt.geom, shp.g, 'T********')$b$, 'ST_Intersects(vt.geom, shp.g)');
    WHEN 'shape_at_line_bbox' THEN PERFORM pg_temp.break_func('edit.feature_shapes_all(bigint)',
      'ST_LineInterpolatePoint(d.geom, 0.5)', 'ST_Centroid(ST_Envelope(g.geom))');
    WHEN 'shape_at_area_bbox' THEN PERFORM pg_temp.break_func('edit.feature_shapes_all(bigint)',
      'ELSE ST_PointOnSurface(g.geom) END', 'ELSE ST_Centroid(ST_Envelope(g.geom)) END');
    WHEN 'shared_face_twice' THEN PERFORM pg_temp.break_view('core.v_line_area', 'AND fg.drawn', 'AND true');
    WHEN 'junction_zoom_own' THEN PERFORM pg_temp.break_view('core.v_line_area', 'NOT o.drawn', 'false');
    WHEN 'width_no_dissolve' THEN PERFORM pg_temp.break_func('core.refresh_shape_width(bigint)',
      'SELECT 2 * ST_Area(u.g) / NULLIF(ST_Perimeter(u.g), 0) INTO w',
      'SELECT 2 * (SELECT sum(ST_Area(d.geom)) FROM ST_Dump(u.raw) d) / NULLIF((SELECT sum(ST_Perimeter(d.geom)) FROM ST_Dump(u.raw) d), 0) INTO w');
    WHEN 'width_keeps_cracks' THEN PERFORM pg_temp.break_func('core.refresh_shape_width(bigint)',
      $b$ST_Buffer(ST_Buffer(core.union_safe(c.raw), 0.01, 'join=mitre'), -0.01, 'join=mitre') AS g$b$, 'core.union_safe(c.raw) AS g');
    WHEN 'junction_blocks_road' THEN PERFORM pg_temp.break_func('edit.check_no_active_parts(bigint)',
      'AND NOT core.is_junction_of(vf.id, p_id)', 'AND true');
    WHEN 'junction_end_keeps_face' THEN PERFORM pg_temp.break_func('core.trg_junction_end()',
      'DELETE FROM core.feature_geom WHERE feature_id = l.road AND geom_id = l.geom_id;', 'NULL;');
    WHEN 'junction_cut_elevated' THEN PERFORM pg_temp.break_func('core.junction_road(bigint)',
      $b$COALESCE(NULLIF(vf.attrs ->> 'level', ''), 'ground') = 'ground'$b$, 'true');
    WHEN 'junction_cut_no_lv4' THEN PERFORM pg_temp.break_func('core.cut_junction(geometry,double precision)',
      'AND core.area_m(ST_Intersection(g.geom, j)) >= 0.5',
      $b$AND core.area_m(ST_Intersection(g.geom, j)) >= 0.5 AND (SELECT c.type_code FROM core.feature_class c WHERE c.feature_id = fg.feature_id AND c.is_primary) <> 'TRN.9420600.LV4'$b$);
    WHEN 'junction_joint_ok' THEN PERFORM pg_temp.break_func('core.cut_junction(geometry,double precision)',
      'IF COALESCE(arms, 0) < 3 THEN', 'IF false THEN');
    WHEN 'junction_no_clip' THEN PERFORM pg_temp.break_func('core.cut_junction(geometry,double precision)',
      'disk := ST_Buffer(p_pt, rad, 16);', 'disk := ST_Expand(p_pt, 300);');
    WHEN 'junction_other_roads' THEN PERFORM pg_temp.break_func('core.cut_junction(geometry,double precision)',
      'AND fg.feature_id = ANY (xr)   -- 改壞開關 junction_other_roads', 'AND core.junction_road(fg.feature_id)');
    WHEN 'junction_name_variant' THEN PERFORM pg_temp.break_func('core.cut_junction(geometry,double precision)',
      'GROUP BY core.search_norm(btrim(f.name))', 'GROUP BY btrim(f.name)');
    WHEN 'shared_link_ok' THEN PERFORM pg_temp.break_func('edit.shape_link(bigint,bigint,text)',
      'PERFORM edit.check_not_shared(p_gid, p_what);', 'NULL;');
    WHEN 'shared_split_ok' THEN PERFORM pg_temp.break_func('edit.shape_split(bigint,integer,jsonb)',
      $b$PERFORM edit.check_not_shared(gid, '拆開');$b$, 'NULL;');
    WHEN 'shared_remove_ok' THEN PERFORM pg_temp.break_func('edit.remove_shape(bigint,integer,bigint,integer)',
      $b$PERFORM edit.check_not_shared(p_gid, '拿掉');$b$, 'NULL;');
    WHEN 'shared_road_edit_ok' THEN PERFORM pg_temp.break_func('edit.trg_shape()', 'IF NOT OLD.drawn THEN', 'IF false THEN');
    WHEN 'junction_expect_unchecked' THEN PERFORM pg_temp.break_func('edit.cut_junction(double precision,double precision,jsonb)',
      'IF roads IS DISTINCT FROM want OR face IS NULL OR', 'IF false AND (roads IS DISTINCT FROM want OR face IS NULL) AND');
    WHEN 'sharers_include_self' THEN PERFORM pg_temp.break_func('api.feature_sharers(bigint)',
      'o.feature_id <> m.feature_id', 'true');
    WHEN 'search_no_junction' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      'FROM pub.transport_area ta WHERE', 'FROM pub.transport_area ta WHERE false AND');
    WHEN 'search_junction_first' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      'k.demote,', 'NOT k.demote,');
    WHEN 'merge_junction_msg_off' THEN PERFORM pg_temp.break_func('edit.merge_into(bigint,bigint)', 'IF jx IS NOT NULL THEN', 'IF false THEN');
    WHEN 'transport_area_tile_no_name' THEN PERFORM pg_temp.break_func(pg_temp.tile_fn('tile_transport_area(integer,integer,integer)'),
      'c.name AS name,', 'NULL::text AS name,');
    WHEN 'water_area_tile_no_name' THEN PERFORM pg_temp.break_func(pg_temp.tile_fn('tile_water_area(integer,integer,integer)'),
      'c.name AS name,', 'NULL::text AS name,');
    WHEN 'filter_type_no_desc' THEN PERFORM pg_temp.break_func(pg_temp.filter_cond_fn(),
      'WHERE a.ancestor = ANY (v_types);', 'WHERE a.ancestor = ANY (v_types) AND a.depth = 0;');
    WHEN 'filter_guest_attrs' THEN PERFORM pg_temp.break_func(pg_temp.filter_cond_fn(),
      $b$AND p_role = 'guest' THEN$b$, 'AND false THEN');
    WHEN 'filter_view_order_off' THEN PERFORM pg_temp.break_func('api.filter_features(jsonb,text)',
      'ORDER BY COALESCE($1::geometry IS NOT NULL AND c.rep_point && $1 AND ST_Intersects(c.rep_point, $1), false) DESC,', 'ORDER BY');
    WHEN 'filter_hidden_types' THEN PERFORM pg_temp.break_func(pg_temp.filter_cond_fn(),
      's.is_visible AND NOT pt.hidden_eff AND', 's.is_visible AND');
    WHEN 'filter_secondary_class_off' THEN PERFORM pg_temp.break_func(pg_temp.filter_cond_fn(),
      CASE WHEN pg_temp.filter_cond_fn() LIKE 'api.filter_where%' THEN 'WHERE NOT tc.is_primary AND tc.type_code = ANY (v_codes);'
           ELSE 'OR f.id = ANY (ARRAY(SELECT tc.feature_id' END,
      CASE WHEN pg_temp.filter_cond_fn() LIKE 'api.filter_where%' THEN 'WHERE false;'
           ELSE 'OR false AND f.id = ANY (ARRAY(SELECT tc.feature_id' END);
    WHEN 'filter_inview_bbox_off' THEN PERFORM pg_temp.break_func('api.filter_in_view(jsonb,text)',
      'UNION SELECT r.id FROM core.feature r WHERE r.rep_point && %1$L::geometry)', 'UNION SELECT r.id FROM core.feature r)');
    WHEN 'filter_inview_exists_bbox_off' THEN PERFORM pg_temp.break_func('api.filter_in_view(jsonb,text)',
      'AND (f.rep_point && %1$L::geometry OR EXISTS', 'AND (true OR EXISTS');
    WHEN 'filter_inview_cap_off' THEN PERFORM pg_temp.break_func('api.filter_in_view(jsonb,text)',
      'IF n > cap_ids THEN', 'IF false THEN');
    WHEN 'role_rule_off' THEN PERFORM pg_temp.break_func('core.check_feature_integrity(bigint)', 'WHERE r.max_n IS NOT NULL AND x.n > r.max_n', 'WHERE false');
    WHEN 'role_min_off' THEN PERFORM pg_temp.break_func('core.check_feature_integrity(bigint)', 'IF rr.n < rr.min_n THEN', 'IF false THEN');
    WHEN 'shape_version_unchecked' THEN PERFORM pg_temp.break_func('edit.trg_shape()', 'PERFORM edit.check_geom_version(OLD.id, NEW.base_version);', '');
    WHEN 'remove_last_shape_ok' THEN PERFORM pg_temp.break_func('edit.remove_shape(bigint,integer,bigint,integer)',
      'IF NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = p_id) THEN', 'IF false THEN');
    WHEN 'end_status_fixed' THEN PERFORM pg_temp.break_func('edit.end_status(text)',
      'COALESCE((SELECT s.status FROM core.main_end_status s WHERE s.main_code = p_main), ''demolished'')', '''demolished''');
    WHEN 'main_change_ok' THEN PERFORM pg_temp.break_func('edit.trg_feature()',
      $b$IF split_part(COALESCE(tc, ''), '.', 1) IS DISTINCT FROM OLD.main_code THEN$b$, 'IF false THEN');
    WHEN 'shape_role_unchecked' THEN PERFORM pg_temp.break_func('edit.add_shape(bigint,text,geometry,text,boolean)',
      $b$IF p_role IS NULL OR NOT (p_role = ANY (COALESCE(core.type_allowed_roles(et), '{}'))) THEN$b$, 'IF p_role IS NULL THEN');
    WHEN 'options_no_layer_types' THEN PERFORM pg_temp.break_func('edit.options()',
      'AND x.layer IS NOT NULL)', 'AND false)');
    WHEN 'shape_room_off' THEN PERFORM pg_temp.break_func('edit.role_room(bigint,text,boolean,integer)', 'true)   -- 改壞開關 shape_room_off', 'false)');
    WHEN 'shape_main_any' THEN PERFORM pg_temp.break_func('edit.shape_pair_check(bigint,bigint,text)',
      $b$IF split_part((SELECT type_code FROM core.feature_class WHERE feature_id = p_a AND is_primary), '.', 1)$b$,
      $b$IF false AND split_part((SELECT type_code FROM core.feature_class WHERE feature_id = p_a AND is_primary), '.', 1)$b$);
    WHEN 'shape_cut_no_clone' THEN PERFORM pg_temp.break_func('edit.shape_cut(bigint,bigint,integer,geometry,geometry)',
      'nid := edit.clone_feature(p_id);', 'INSERT INTO core.feature (name, status) VALUES (NULL, ''active'') RETURNING id INTO nid;');
    WHEN 'shape_join_gap_ignored' THEN PERFORM pg_temp.break_func('edit.shape_join(bigint,bigint,integer,bigint,bigint,integer,geometry,integer,integer)',
      'IF gap IS NULL OR gap > sv THEN', 'IF false THEN');
    WHEN 'shape_collect_touch_ok' THEN PERFORM pg_temp.break_func('edit.shape_collect(bigint,bigint,integer,bigint,bigint,integer)',
      'ELSIF core.dwithin_m(ka, da, sv) THEN', 'ELSIF false THEN');
    WHEN 'collect_line_touching_ok' THEN PERFORM pg_temp.break_func('edit.shape_collect(bigint,bigint,integer,bigint,bigint,integer)',
      'IF gap <= sv THEN', 'IF false THEN');
    WHEN 'occupants_unchecked' THEN PERFORM pg_temp.break_func('edit.check_no_occupants(bigint)', 'IF names IS NOT NULL THEN', 'IF false THEN');
    WHEN 'locate_nogeom_no_pos' THEN PERFORM pg_temp.break_func('edit.locate_feature(bigint)',
      'CASE WHEN f.no_geom THEN ST_Centroid(ST_Envelope(sh.g)) END', 'NULL::geometry');
    WHEN 'split_building_take_all_ok' THEN PERFORM pg_temp.break_func('edit.shape_split(bigint,integer,jsonb)', 'IF cardinality(parts) = n THEN', 'IF false THEN');
    WHEN 'split_building_no_copy' THEN PERFORM pg_temp.break_func('edit.shape_split(bigint,integer,jsonb)',
      'nid := edit.clone_feature(p_id);', 'INSERT INTO core.feature (name, status) VALUES (NULL, ''active'') RETURNING id INTO nid;');
    WHEN 'outline_no_point_style' THEN PERFORM pg_temp.break_func('api.feature_outline(bigint)', '''styleKey'', sh.style_key', '''x_style'', sh.style_key');
    WHEN 'outline_point_twice' THEN PERFORM pg_temp.break_func('api.feature_outline(bigint)', 'AND NOT (fg.role = ''anchor'' AND EXISTS', 'AND NOT (false AND EXISTS');
    WHEN 'select_style_deletable' THEN PERFORM pg_temp.break_func('admin.delete_style(text)', 'IF p_key LIKE ''sys.%'' THEN', 'IF false THEN');
    WHEN 'close_keeps_bldg_group' THEN EXECUTE 'ALTER TABLE core.feature DISABLE TRIGGER t50_end_building_groups';
    WHEN 'history_no_group' THEN PERFORM pg_temp.break_func('edit.feature_relations(bigint)',
      $b$OR (rel_type = 'grouped_in' AND valid_to IS NOT NULL)$b$, '');
    WHEN 'group_self_unchecked' THEN PERFORM pg_temp.break_func('edit.set_group(bigint, bigint, boolean, bigint, integer)',
      'PERFORM edit.check_version(p_self, p_self_base);', 'NULL;');
    WHEN 'group_off_silent' THEN PERFORM pg_temp.break_func('edit.set_group(bigint, bigint, boolean, bigint, integer)',
      $b$RAISE EXCEPTION '這兩筆之間沒有 Group 關係（可能已被別人解除），請重新載入';$b$, 'NULL;');
    WHEN 'dup_keeps_relations' THEN PERFORM pg_temp.break_func('edit.mark_duplicate(bigint, integer, bigint)',
      $b$WHERE from_feature = p_dup AND rel_type IN ('located_in', 'grouped_in') AND valid_to IS NULL;$b$, 'WHERE false;');
    WHEN 'dup_children_ok' THEN PERFORM pg_temp.break_func('edit.mark_duplicate(bigint, integer, bigint)',
      $b$SELECT count(*) INTO n FROM core.feature_relation WHERE to_feature = p_dup AND rel_type = 'grouped_in' AND valid_to IS NULL;$b$, 'n := 0;');
    WHEN 'dup_unmark_keeps_end' THEN PERFORM pg_temp.break_func('edit.unmark_duplicate(bigint, integer)',
      $b$UPDATE core.feature SET status = 'active', exist_to = NULL, exist_to_prec = NULL WHERE id = p_dup;$b$,
      $b$UPDATE core.feature SET status = 'active' WHERE id = p_dup;$b$);
    WHEN 'reject_ends_relation' THEN PERFORM pg_temp.break_func('edit.reject_occupant(bigint, bigint, integer)',
      $b$SET review_status = 'rejected'$b$, $b$SET review_status = 'rejected', valid_to = core.today_tw()$b$);
    WHEN 'reject_no_version' THEN PERFORM pg_temp.break_func('edit.reject_occupant(bigint, bigint, integer)',
      'PERFORM edit.check_version(p_landmark, p_landmark_base);', 'NULL;');
    WHEN 'dissolve_lines_no_merge' THEN PERFORM pg_temp.break_func('core.dissolve_shapes(text, geometry[])',
      'core.orient_like(ST_LineMerge(d.lines), d.lines)', 'core.orient_like(d.lines, d.lines)');
    WHEN 'center_split_drops_outs' THEN PERFORM pg_temp.break_func('core.split_centerline_by_surface(bigint, numeric)',
      $b$UPDATE core.geom SET geom = core.dissolve_shapes('centerline', ARRAY[geom, outs]) WHERE id = sg;$b$, 'NULL;');
    WHEN 'join_keeps_b' THEN PERFORM pg_temp.break_func('edit.shape_join(bigint,bigint,integer,bigint,bigint,integer,geometry,integer,integer)',
      'DELETE FROM core.feature_geom WHERE feature_id = p_fb AND geom_id = p_b;', 'NULL;');
    WHEN 'bld_point_off' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('landmark_point'), 'NOT b.has_landmark_point', 'false');
    WHEN 'bld_point_past_face' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('landmark_point'), 'bf.label_min_zoom', '25');
    WHEN 'line_featured_off' THEN PERFORM pg_temp.break_view('core.v_line_area',
      'COALESCE(fl.min_zoom, fg.min_zoom, d.min_zoom)', 'COALESCE(fg.min_zoom, d.min_zoom)');
    WHEN 'line_label_featured_off' THEN PERFORM pg_temp.break_view('core.v_line_area',
      'COALESCE(fl.label_min_zoom, d.label_min_zoom)', 'd.label_min_zoom');
    WHEN 'single_featured_off' THEN PERFORM pg_temp.break_view('core.v_line_single',
      'COALESCE(fl.min_zoom, fg.min_zoom, d.min_zoom)', 'COALESCE(fg.min_zoom, d.min_zoom)');
    WHEN 'tile_zoom_lines_off' THEN PERFORM pg_temp.break_view('pub.tile_layer_zoom', 'ml.main_code = ', $b$ml.main_code = 'LMK' AND ml.main_code = $b$);
    WHEN 'set_featured_no_building' THEN PERFORM pg_temp.break_func('admin.set_featured(bigint, smallint, smallint, text)',
      'AND NOT EXISTS (SELECT 1 FROM pub.building b WHERE b.id = p_id)', '');
    WHEN 'brief_no_building' THEN PERFORM pg_temp.break_func('admin.landmark_brief(bigint)', 'WHERE b.id = p_id', 'WHERE b.id = p_id AND false');
    WHEN 'lmk_footprint_allowed' THEN UPDATE core.feature_type SET allowed_geom = '{anchor,footprint,site,entrance}' WHERE code = 'LMK';
    WHEN 'lmk_point_prefilter_primary' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('landmark_point'),
      'g.type_code IS NOT NULL', 'false');
    WHEN 'lmk_bldg_active' THEN EXECUTE $b$UPDATE core.feature_type SET state = 'active' WHERE code = 'LMK.BLDG'$b$;
    WHEN 'geom_role_by_primary' THEN PERFORM pg_temp.break_func('core.check_feature_integrity(bigint)',
      'fc.type_code = COALESCE(fg.type_code, pt) AND fg.role', 'fc.type_code = pt AND fg.role');
    WHEN 'fg_delete_unchecked' THEN
      EXECUTE 'DROP TRIGGER t95_integrity ON core.feature_geom';
      EXECUTE 'CREATE CONSTRAINT TRIGGER t95_integrity AFTER INSERT OR UPDATE ON core.feature_geom
               DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION core.trg_feature_integrity()';
    WHEN 'building_style_by_primary' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('building_part'),   -- 0079 起本體在 pub.building_part
     
      $b$d.type_code = COALESCE(fg.type_code, vf.primary_type) AND d.role = 'footprint'::text$b$, $b$d.type_code = vf.primary_type AND d.role = 'footprint'::text$b$);
    WHEN 'landmark_face_any_class' THEN PERFORM pg_temp.break_view('core.v_landmark_face',
      $b$split_part(COALESCE(fg.type_code, vf.primary_type), '.'::text, 1) = 'LMK'::text$b$, 'vf.is_landmark');
    WHEN 'building_face_count_off' THEN
      -- 0079 起完整性檢查不再限建物面最多一個（建物可以好幾個），地標的建物面由角色數量規則擋（下面一起拿掉）
      IF pg_temp.count_in(pg_get_functiondef('core.check_feature_integrity(bigint)'::regprocedure), 'ELSIF n > 1 THEN') = 1 THEN
        PERFORM pg_temp.break_func('core.check_feature_integrity(bigint)', 'ELSIF n > 1 THEN', 'ELSIF false THEN');
      END IF;
      -- 0059 起同一種角色只有一個形狀的唯一索引也擋第二個建物面：一起拿掉才看得出完整性檢查的這一段
      EXECUTE 'DROP INDEX IF EXISTS core.feature_geom_one_shape_uq';
      IF to_regclass('core.type_role_rule') IS NOT NULL THEN EXECUTE $b$DELETE FROM core.type_role_rule WHERE role = 'footprint'$b$; END IF;   -- 0074
    WHEN 'building_attrs_primary_only' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('building_part'),   -- 0079 起本體在 pub.building_part
     
      'ba.type_code = fg.type_code', 'false');
    WHEN 'reclass_geom_class_off' THEN PERFORM pg_temp.break_func('admin._reclass(text, text, bigint[])',
      'UPDATE core.feature_geom fg SET type_code = p_to', 'UPDATE core.feature_geom fg SET type_code = fg.type_code');
    -- 0093 依密度決定出現級
    WHEN 'density_off_ignored' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('landmark_point'),
      'da.algo <> 0 AND d.auto_max_zoom', 'true AND d.auto_max_zoom');
    WHEN 'density_default_off' THEN EXECUTE 'DROP TRIGGER t10_density_range ON core.feature_type_display';
    WHEN 'density_width_flat' THEN EXECUTE $f$CREATE OR REPLACE FUNCTION core.label_width(t text) RETURNS double precision
      LANGUAGE sql IMMUTABLE AS 'SELECT core.label_chars(t)::double precision'$f$;
    WHEN 'density_view_off' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('landmark_point'),
      'COALESCE(az.min_zoom, ', 'COALESCE(NULL::smallint, ');
    WHEN 'density_view_any_algo' THEN PERFORM pg_temp.break_view(pg_temp.pubsrc('landmark_point'),
      'za.algo = da.algo', 'za.algo IS NOT NULL');
    WHEN 'density_lowpath_off' THEN PERFORM pg_temp.break_func(pg_temp.tile_fn('tile_landmark_point(integer, integer, integer)'),
      'WHERE NOT is_featured AND id IN', 'WHERE false AND id IN');
    WHEN 'density_no_forced' THEN PERFORM pg_temp.break_func('core.density_compute(integer, jsonb, bigint[])',
      'WHERE icon_z IS NULL AND late <= z;', 'WHERE icon_z IS NULL AND false;');
    WHEN 'density_quota_off' THEN PERFORM pg_temp.break_func('core.density_compute(integer, jsonb, bigint[])',
      'AND cand.rn <= gicon - cand.n', '');
    WHEN 'density_chars_quota_off' THEN PERFORM pg_temp.break_func('core.density_compute(integer, jsonb, bigint[])',
      'ok := cc + c.chars <= gchar;', 'ok := true;');
    WHEN 'density_label_overlap_off' THEN PERFORM pg_temp.break_func('core.density_compute(integer, jsonb, bigint[])',
      'IF ok AND fpx IS NOT NULL AND c.chars > 0 THEN', 'IF false THEN');
    WHEN 'density_dist_off' THEN PERFORM pg_temp.break_func('core.density_compute(integer, jsonb, bigint[])',
      'IF NOT EXISTS (SELECT 1 FROM pg_temp.dz_box b    -- 排擠距離的圖示', 'IF true OR NOT EXISTS (SELECT 1 FROM pg_temp.dz_box b    -- 排擠距離的圖示');
    WHEN 'density_rank_reverse' THEN PERFORM pg_temp.break_func('core.density_compute(integer, jsonb, bigint[])',
      'i.late, i.sort_key, i.chars', 'i.late, i.sort_key DESC, i.chars');
    WHEN 'density_recompute_no_diff' THEN PERFORM pg_temp.break_func('core.density_recompute(text, bigint[], integer)',
      'WHERE (za.min_zoom, za.label_min_zoom, za.algo, za.x, za.y) IS DISTINCT FROM', 'WHERE true OR (za.min_zoom, za.label_min_zoom, za.algo, za.x, za.y) IS DISTINCT FROM');
    WHEN 'density_recompute_no_delete' THEN PERFORM pg_temp.break_func('core.density_recompute(text, bigint[], integer)',
      'AND NOT EXISTS (SELECT 1 FROM pg_temp.dz_result r WHERE r.feature_id = za.feature_id)', 'AND false');
    WHEN 'density_no_notify' THEN EXECUTE 'DROP TRIGGER t99_tiles_notify ON core.feature_zoom_auto';
    -- 0094 圖磚函式關 JIT
    WHEN 'tile_jit_on' THEN EXECUTE 'ALTER FUNCTION pub.tile_landmark_point(integer, integer, integer) RESET jit';
    WHEN 'tile_filter_pushdown' THEN PERFORM pg_temp.break_func(pg_temp.tile_fn('tile_landmark_area(integer, integer, integer)'),
      'OFFSET 0  -- 0099', '-- 0099');
    WHEN 'line_single_eager' THEN PERFORM pg_temp.break_view('core.v_line_single', 'OFFSET 0) sz', ') sz');
    WHEN 'tile_cache_ignored' THEN PERFORM pg_temp.break_func('pub.tile_transport_line(integer, integer, integer)', 'IF FOUND THEN', 'IF false THEN');
    WHEN 'tile_dirty_off' THEN EXECUTE 'ALTER TABLE core.feature DISABLE TRIGGER t98_tile_dirty_u';
    WHEN 'tile_dirty_no_relation' THEN PERFORM pg_temp.break_func('tile.mark(bigint[], geometry[])', 'JOIN f ON r.from_feature = f.id', 'JOIN f ON false');
    WHEN 'tile_all_off' THEN EXECUTE 'ALTER TABLE ref.feature_level DISABLE TRIGGER t98_tile_dirty';
    WHEN 'tile_build_empty' THEN PERFORM pg_temp.break_func('tile.build_next()', 'empty := q IS NULL OR', 'empty := true OR');
    WHEN 'tile_cache_public' THEN EXECUTE 'GRANT SELECT ON tile.cache TO PUBLIC';
    WHEN 'tile_mark_jit_on' THEN EXECUTE 'ALTER FUNCTION tile.mark(bigint[], geometry[]) RESET jit';
    WHEN 'tile_app_no_schema' THEN EXECUTE 'REVOKE USAGE ON SCHEMA tile FROM fgis_app';
    WHEN 'search_sql_language' THEN EXECUTE $b$CREATE OR REPLACE FUNCTION api.search_features(q text, near_lon double precision DEFAULT NULL,
        near_lat double precision DEFAULT NULL, lim integer DEFAULT 10)
      RETURNS TABLE (kind text, id bigint, name text, matched_name text, match text, type_code text, type_name text, town_name text, village_name text,
        lon double precision, lat double precision, min_zoom smallint, label_min_zoom smallint, layer text, query_id bigint, geom_id bigint,
        min_lon double precision, min_lat double precision, max_lon double precision, max_lat double precision)
      LANGUAGE sql STABLE AS 'SELECT NULL::text, NULL::bigint, NULL::text, NULL::text, NULL::text, NULL::text, NULL::text, NULL::text, NULL::text,
        NULL::float8, NULL::float8, NULL::smallint, NULL::smallint, NULL::text, NULL::bigint, NULL::bigint, NULL::float8, NULL::float8, NULL::float8, NULL::float8 WHERE false'$b$;
    WHEN 'georef_list_any_owner' THEN PERFORM pg_temp.break_func('edit.georef_list(text, text)',
      'WHERE r.owner = p_owner AND r.kind = p_kind', 'WHERE r.kind = p_kind');
    WHEN 'georef_delete_any_owner' THEN PERFORM pg_temp.break_func('edit.georef_delete(text, text, text)',
      'WHERE r.owner = p_owner AND r.kind = p_kind', 'WHERE r.kind = p_kind');
    WHEN 'georef_vector_range' THEN PERFORM pg_temp.break_func('core.georef_points_problem(jsonb, integer, integer)',
      'IF p_width IS NOT NULL OR p_height IS NOT NULL THEN', 'IF true THEN');
    WHEN 'georef_vector_info_unchecked' THEN PERFORM pg_temp.break_func('core.georef_vector_problem(jsonb)',
      $b$IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RETURN '向量檔的檔案資訊要是物件'; END IF;$b$, 'RETURN NULL;');
    WHEN 'georef_vector_no_utm' THEN PERFORM pg_temp.break_func('core.georef_vector_problem(jsonb)',
      'THEN core.local_crs_ok((p ->> ''srs'')::integer)', 'THEN (p ->> ''srs'') IN (''3826'', ''3828'')');
    WHEN 'georef_vector_any_srs' THEN PERFORM pg_temp.break_func('core.georef_vector_problem(jsonb)',
      'THEN core.local_crs_ok((p ->> ''srs'')::integer)', 'THEN true');
    WHEN 'georef_list_no_vector' THEN PERFORM pg_temp.break_func('edit.georef_list(text, text)', $b$'vector', r.vector, $b$, '');
    WHEN 'georef_keep_off' THEN PERFORM pg_temp.break_func('core.georef_trim(text)', 'OFFSET v_keep', 'OFFSET 100000');
    WHEN 'georef_keep_by_created' THEN PERFORM pg_temp.break_func('core.georef_trim(text)', 'ORDER BY r.updated_at DESC, r.id DESC', 'ORDER BY r.created_at DESC, r.id DESC');
    WHEN 'georef_keep_all_owners' THEN PERFORM pg_temp.break_func('core.georef_trim(text)', 'WHERE r.owner = p_owner', 'WHERE true');
    WHEN 'search_big_class_featured' THEN PERFORM pg_temp.break_func('api.search_features(text, double precision, double precision, integer)',
      '(jj.j ->> 3)::boolean AS is_featured', 'false AS is_featured');
    WHEN 'tile_sql_language' THEN EXECUTE $b$CREATE OR REPLACE FUNCTION tile.tile_landmark_area(z integer, x integer, y integer) RETURNS bytea
      LANGUAGE sql STABLE PARALLEL SAFE SET jit = off AS 'SELECT NULL::bytea'$b$;
    -- 0095 依密度的後台
    WHEN 'density_apply_no_recompute' THEN PERFORM pg_temp.break_func('admin.density_apply(integer, jsonb)',
      $b$RETURN core.density_recompute('manual', NULL, p_algo);$b$, $b$RETURN jsonb_build_object('algo', p_algo);$b$);
    WHEN 'density_stale_params_blind' THEN PERFORM pg_temp.break_func(pg_temp.density_stale_fn(),
      'IF lf.params IS DISTINCT FROM v_params THEN', 'IF false THEN');
    WHEN 'density_stale_ranges_blind' THEN PERFORM pg_temp.break_func(pg_temp.density_stale_fn(),
      'IF lf.ranges_md5 IS DISTINCT FROM v_md5 THEN', 'IF false THEN');
    -- 0096 自動重算
    WHEN 'density_near_all' THEN PERFORM pg_temp.break_func('core.density_recompute_near(text, integer)',
      'WHERE r.feature_id IN (SELECT d.id FROM pg_temp.dz_ids d WHERE d.in_region);', 'WHERE true;');
    WHEN 'density_near_no_snapshot' THEN PERFORM pg_temp.break_func('core.density_recompute_near(text, integer)',
      'FROM pg_temp.dz_now n WHERE n.id IN (SELECT d.id FROM pg_temp.dz_ids d WHERE d.in_region);', 'FROM pg_temp.dz_now n WHERE false;');
    WHEN 'density_tick_no_quiet' THEN PERFORM pg_temp.break_func('core.density_tick(timestamptz)',
      'IF p_now - max_at < quiet THEN', 'IF false THEN');
    WHEN 'density_tick_ignores_pending' THEN PERFORM pg_temp.break_func('core.density_tick(timestamptz)',
      $b$RETURN jsonb_build_object('action', 'pending', 'reasons', to_jsonb(reasons));$b$, 'NULL;');
    WHEN 'density_schedule_never_skips' THEN PERFORM pg_temp.break_func('core.density_tick(timestamptz)',
      'IF need THEN', 'IF true THEN');
    WHEN 'density_preview_writes' THEN PERFORM pg_temp.break_func('admin.density_preview(integer, jsonb, bigint[])',
      'RETURN j;', $b$PERFORM core.density_recompute('test', p_ids, p_algo); RETURN j;$b$);
    WHEN 'density_type_range_ignored' THEN PERFORM pg_temp.break_func('admin.set_type_density(text, text, smallint, smallint, smallint)',
      'SET auto_min_zoom = EXCLUDED.auto_min_zoom, auto_max_zoom = EXCLUDED.auto_max_zoom, auto_label_max_zoom = EXCLUDED.auto_label_max_zoom',
      'SET auto_min_zoom = feature_type_display.auto_min_zoom');
    WHEN 'featured_issue_range_off' THEN PERFORM pg_temp.break_view('admin.v_featured', 'THEN d.auto_max_zoom', 'THEN NULL::smallint');
    WHEN 'featured_crowded_cell_off' THEN PERFORM pg_temp.break_func('admin.featured_crowded()',
      'HAVING count(*) >= prm.gicon', 'HAVING false');
    WHEN 'featured_crowded_close_off' THEN PERFORM pg_temp.break_func('admin.featured_crowded()',
      'WHERE abs(a.x - b.x) < prm.dpx * zz.m AND abs(a.y - b.y) < prm.dpx * zz.m', 'WHERE false');
    -- 0098 定位檔
    WHEN 'georef_any_owner' THEN PERFORM pg_temp.break_func('edit.georef_get(text, text, text)', 'r.owner = p_owner AND ', '');
    WHEN 'georef_origin_dropped' THEN PERFORM pg_temp.break_func('edit.georef_put(text, jsonb)',
      $b$CASE WHEN p_rec ? 'origin' THEN EXCLUDED.origin ELSE g.origin END$b$, 'EXCLUDED.origin');
    WHEN 'georef_no_log' THEN EXECUTE 'ALTER TABLE core.georef_record DISABLE TRIGGER t90_change_log';
    WHEN 'georef_missing_no_passes' THEN PERFORM pg_temp.break_func('core.georef_points_problem(jsonb, integer, integer)',
      $b$jsonb_typeof(e -> 'no') IS DISTINCT FROM 'number'$b$, $b$jsonb_typeof(e -> 'no') <> 'number'$b$);
    WHEN 'georef_no_range' THEN PERFORM pg_temp.break_func('core.georef_points_problem(jsonb, integer, integer)',
      'IF col < 0 OR rw < 0 OR', 'IF false AND');
    WHEN 'georef_app_reads_table' THEN EXECUTE 'GRANT SELECT ON core.georef_record TO fgis_app';
    WHEN 'georef_put_public' THEN EXECUTE 'GRANT EXECUTE ON FUNCTION edit.georef_put(text, jsonb) TO PUBLIC';
    WHEN 'trigger_when_geom' THEN
      EXECUTE 'DROP TRIGGER t76_shape_width ON core.geom';
      EXECUTE 'CREATE TRIGGER t76_shape_width AFTER UPDATE OF geom ON core.geom FOR EACH ROW WHEN (OLD.geom IS DISTINCT FROM NEW.geom) EXECUTE FUNCTION core.trg_shape_width_geom()';
    WHEN 'view_geom_distinct' THEN EXECUTE 'CREATE VIEW core.v_smoke_rp AS SELECT a.id FROM core.geom a JOIN core.geom b ON b.id = a.id AND a.geom IS DISTINCT FROM b.geom';
    WHEN 'check_geom_distinct' THEN EXECUTE 'ALTER TABLE core.geom ADD CONSTRAINT smoke_rp CHECK (NULLIF(geom, geom) IS NULL) NOT VALID';
    WHEN 'index_geom_distinct' THEN EXECUTE 'CREATE INDEX smoke_rp ON core.feature (id) WHERE rep_point IS DISTINCT FROM rep_point';
    WHEN 'restore_trigger_missing' THEN EXECUTE 'DROP TRIGGER t76_shape_width ON core.geom';
    WHEN 'shape_width_always' THEN
      EXECUTE 'DROP TRIGGER t76_shape_width ON core.geom';
      EXECUTE 'CREATE TRIGGER t76_shape_width AFTER UPDATE OF geom ON core.geom FOR EACH ROW EXECUTE FUNCTION core.trg_shape_width_geom()';
    ELSE RAISE EXCEPTION '不認得的 break：%', current_setting('t.break');
  END CASE;
END $$;

CREATE TEMP TABLE t_result (no int, item text, ok boolean, detail text) ON COMMIT DROP;

-- 依密度決定出現級（0093）：舊項目照分類規則寫，整個交易先關閉（打開時的情況在第 251、256 項；2026-11-18 起 NAS 是打開的）
UPDATE core.app_setting SET value = 0 WHERE key = 'map.density_algo';

-- 測試資料用 3826 的公尺寫（好讀、好算），存進資料庫前用 pg_temp.w 換成 4326（0131），讀出來量測用 pg_temp.m 換回 3826。
CREATE FUNCTION pg_temp.w(g geometry) RETURNS geometry LANGUAGE sql IMMUTABLE AS 'SELECT public.ST_Transform($1, 4326)';
CREATE FUNCTION pg_temp.m(g geometry) RETURNS geometry LANGUAGE sql IMMUTABLE AS 'SELECT public.ST_Transform($1, 3826)';
CREATE FUNCTION pg_temp.buf(g geometry, r float8, opt text DEFAULT 'quad_segs=8') RETURNS geometry LANGUAGE sql IMMUTABLE AS
  'SELECT pg_temp.w(public.ST_Buffer(pg_temp.m($1), $2, $3))';
CREATE FUNCTION pg_temp.buf(g geometry, r float8, q int) RETURNS geometry LANGUAGE sql IMMUTABLE AS
  'SELECT pg_temp.w(public.ST_Buffer(pg_temp.m($1), $2, $3))';
CREATE FUNCTION pg_temp.tr(g geometry, dx float8, dy float8) RETURNS geometry LANGUAGE sql IMMUTABLE AS
  'SELECT pg_temp.w(public.ST_Translate(pg_temp.m($1), $2, $3))';

-- 測試資料：臺中車站附近（3826）。建物一棟、坐落於它的地標兩個（便利商店、量販店；0055 起地標不再共用建物面，決策紀錄第 27 條）
SET LOCAL fgis.source = 'test:smoke';
DO $$
DECLARE
  b bigint; l bigint; d bigint; gb bigint; gl bigint; gd bigint;
BEGIN
  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_GeomFromText('POLYGON((217300 2669500,217340 2669500,217340 2669540,217300 2669540,217300 2669500))', 3826)), 'tc_bld')
  RETURNING id INTO gb;
  -- 0044 起樓層是「房屋」的分類屬性，不放 feature.attrs（第 167 項檢查建物沒有舊鍵）
  INSERT INTO core.feature (name) VALUES ('測試建物') RETURNING id INTO b;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (b, 'STR.BLD', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (b, gb, 'footprint');

  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('POINT(217310 2669510)', 3826)), 'osm') RETURNING id INTO gl;
  INSERT INTO core.feature (name) VALUES ('測試便利商店') RETURNING id INTO l;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (l, 'LMK.LIFE.CONV', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (l, gl, 'anchor');
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (l, b, 'located_in');

  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('POINT(217320 2669520)', 3826)), 'osm') RETURNING id INTO gd;
  INSERT INTO core.feature (name) VALUES ('測試量販店') RETURNING id INTO d;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (d, 'LMK.LIFE.HYPER', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (d, gd, 'anchor');
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (d, b, 'located_in');

  PERFORM set_config('t.b', b::text, true);
  PERFORM set_config('t.l', l::text, true);
  PERFORM set_config('t.d', d::text, true);
  PERFORM set_config('t.gb', gb::text, true);
END $$;
SET CONSTRAINTS ALL IMMEDIATE;   -- 讓延遲的完整性檢查現在就執行：測試資料本身必須通過
SET CONSTRAINTS ALL DEFERRED;
INSERT INTO t_result VALUES (1, '測試資料建立並通過完整性檢查', true, NULL);

-- 2. 欄位來源：匯入來源寫入的欄位記為 test:smoke
INSERT INTO t_result
SELECT 2, '欄位來源記錄匯入來源', provenance -> 'name' ->> 'src' = 'test:smoke', provenance::text
FROM core.feature WHERE id = current_setting('t.b')::bigint;

-- 3. 人工修改後來源變 manual，版本號遞增
SET LOCAL fgis.source = '';
UPDATE core.feature SET name = '測試建物（人工改名）' WHERE id = current_setting('t.b')::bigint;
INSERT INTO t_result
SELECT 3, '人工修改記為 manual、版本號 +1', provenance -> 'name' ->> 'src' = 'manual' AND version = 2,
       format('src=%s version=%s', provenance -> 'name' ->> 'src', version)
FROM core.feature WHERE id = current_setting('t.b')::bigint;

-- 4. 重新匯入不覆蓋人工修改 → 衝突；重跑不重複堆積；SQL NULL 不動
SET LOCAL fgis.source = 'test:smoke2';
DO $$
DECLARE r1 text; r2 text; r3 text; n int;
BEGIN
  r1 := core.apply_import_value(current_setting('t.b')::bigint, 'name', '"匯入的新名稱"');
  r2 := core.apply_import_value(current_setting('t.b')::bigint, 'name', '"匯入的新名稱"');
  r3 := core.apply_import_value(current_setting('t.b')::bigint, 'name', NULL);
  SELECT count(*) INTO n FROM core.import_conflict WHERE feature_id = current_setting('t.b')::bigint AND status = 'open';
  INSERT INTO t_result VALUES (4, '重新匯入不覆蓋人工修改、衝突不重複、SQL NULL 不動',
    r1 = 'conflict' AND r2 = 'conflict' AND r3 = 'skipped' AND n = 1, format('%s %s %s open=%s', r1, r2, r3, n));
END $$;

-- 5. 同系列來源可更新；值一致時舊衝突標為 obsolete
DO $$
DECLARE r1 text; r2 text;
BEGIN
  r1 := core.apply_import_value(current_setting('t.l')::bigint, 'name', '"測試便利商店（新版）"');  -- 原來源 test:smoke，同系列
  r2 := core.apply_import_value(current_setting('t.b')::bigint, 'name', '"測試建物（人工改名）"');   -- 與現值相同
  INSERT INTO t_result SELECT 5, '同系列可更新；值一致時衝突過時',
    r1 = 'updated' AND r2 = 'unchanged'
    AND NOT EXISTS (SELECT 1 FROM core.import_conflict WHERE feature_id = current_setting('t.b')::bigint AND status = 'open'),
    format('%s %s', r1, r2);
END $$;

-- 6. 來源為 manual 時匯入函式拒絕
DO $$
BEGIN
  PERFORM set_config('fgis.source', 'manual:x', true);
  PERFORM core.apply_import_value(current_setting('t.b')::bigint, 'name', '"x"');
  INSERT INTO t_result VALUES (6, '來源系列為 manual 時拒絕匯入', false, '沒有報錯');
EXCEPTION WHEN raise_exception THEN
  INSERT INTO t_result VALUES (6, '來源系列為 manual 時拒絕匯入', true, SQLERRM);
END $$;
SET LOCAL fgis.source = 'test:smoke';

-- 7. 村里代碼不可手動修改：用不存在的代碼更新。觸發器在外鍵檢查之前執行——
--    觸發器擋下（raise_exception）＝PASS；變成外鍵錯誤＝觸發器沒擋＝FAIL
DO $$
BEGIN
  UPDATE core.feature SET village_code = '99999999999' WHERE id = current_setting('t.b')::bigint;
  INSERT INTO t_result VALUES (7, '村里代碼不可手動修改', false, '沒有報錯');
EXCEPTION
  WHEN raise_exception THEN
    INSERT INTO t_result VALUES (7, '村里代碼不可手動修改', true, SQLERRM);
  WHEN foreign_key_violation THEN
    INSERT INTO t_result VALUES (7, '村里代碼不可手動修改', false, '觸發器沒擋，是外鍵擋下：' || SQLERRM);
END $$;

-- 7b. 村里代碼由幾何自動計算（ref.village 匯入後才能驗證）
INSERT INTO t_result
SELECT 70, '村里代碼由幾何自動計算',
       CASE WHEN (SELECT count(*) FROM ref.village) = 0 THEN NULL ELSE f.village_code IS NOT NULL END,
       CASE WHEN (SELECT count(*) FROM ref.village) = 0 THEN 'ref.village 尚無資料' ELSE coalesce(f.village_code, 'NULL') END
FROM core.feature f WHERE f.id = current_setting('t.b')::bigint;

-- 8. 角色與幾何型別：點不能當範圍
DO $$
DECLARE p bigint;
BEGIN
  SELECT geom_id INTO p FROM core.feature_geom WHERE feature_id = current_setting('t.l')::bigint AND role = 'anchor';
  -- 建物可以有建物面、點不行（0055 起地標都不能有 footprint，用建物才測得到幾何型別）
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (current_setting('t.b')::bigint, p, 'footprint');
  INSERT INTO t_result VALUES (8, '點不能當範圍角色', false, '沒有報錯');
EXCEPTION WHEN raise_exception THEN
  INSERT INTO t_result VALUES (8, '點不能當範圍角色', true, SQLERRM);
END $$;

-- 9. 沒有主分類的圖徵在完整性檢查時被擋
DO $$
BEGIN
  INSERT INTO core.feature (name) VALUES ('沒有分類');
  SET CONSTRAINTS ALL IMMEDIATE;
  INSERT INTO t_result VALUES (9, '沒有主分類被擋', false, '沒有報錯');
EXCEPTION WHEN raise_exception THEN
  INSERT INTO t_result VALUES (9, '沒有主分類被擋', true, SQLERRM);
END $$;
SET CONSTRAINTS ALL DEFERRED;

-- 10. 建物沒有範圍面被擋
DO $$
DECLARE f bigint;
BEGIN
  INSERT INTO core.feature (name) VALUES ('沒有形狀的建物') RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'STR.BLD', true);
  SET CONSTRAINTS ALL IMMEDIATE;
  INSERT INTO t_result VALUES (10, '建物沒有範圍面被擋', false, '沒有報錯');
EXCEPTION WHEN raise_exception THEN
  INSERT INTO t_result VALUES (10, '建物沒有範圍面被擋', true, SQLERRM);
END $$;
SET CONSTRAINTS ALL DEFERRED;

-- 11. 異動紀錄有寫入
INSERT INTO t_result
SELECT 11, '異動紀錄有寫入', count(*) > 0, count(*)::text || ' 筆'
FROM core.change_log WHERE row_key ->> 'id' = current_setting('t.b');

-- 12～14. 以服務帳號查 pub view（審查發現：view 呼叫的函式以查詢者身分執行）
DO $$
DECLARE nb int; np int; na int;
BEGIN
  SET LOCAL ROLE martin_ro;
  SELECT count(*) INTO nb FROM pub.building WHERE id = current_setting('t.b')::bigint;
  SELECT count(*) INTO np FROM pub.landmark_point WHERE id IN (current_setting('t.l')::bigint, current_setting('t.d')::bigint);
  SELECT count(*) INTO na FROM pub.landmark_area WHERE id = current_setting('t.d')::bigint;
  RESET ROLE;
  -- 0055 起量販店坐落於建物、不共用建物面：建物照常在建物圖層（1 筆），地標面圖層沒有量販店（0 筆）
  INSERT INTO t_result VALUES (12, 'martin_ro 可查 pub.landmark_point（2 個地標點）', np = 2, np::text);
  INSERT INTO t_result VALUES (13, '地標坐落於建物：建物照常在 building（0055 起沒有範圍）', nb = 1, nb::text);
  INSERT INTO t_result VALUES (14, '地標不再以建物面為範圍：landmark_area 沒有它（0055）', na = 0, na::text);
EXCEPTION WHEN insufficient_privilege THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (12, 'martin_ro 可查 pub.landmark_point', false, SQLERRM);
END $$;

-- 15. 量販店歇業後，建物照樣在 building（0055 起建物面一律由建物圖層畫）
UPDATE core.feature SET status = 'inactive' WHERE id = current_setting('t.d')::bigint;
DO $$
DECLARE nb int;
BEGIN
  SET LOCAL ROLE geoserver_rw;
  SELECT count(*) INTO nb FROM pub.building WHERE id = current_setting('t.b')::bigint;
  RESET ROLE;
  INSERT INTO t_result VALUES (15, '量販店歇業後建物仍在 building（geoserver_rw 查詢）', nb = 1, nb::text);
EXCEPTION WHEN insufficient_privilege THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (15, 'geoserver_rw 可查 pub.building', false, SQLERRM);
END $$;

\pset footer off
-- 71. 代表點快取（0007）：存下的與即時計算一致
INSERT INTO t_result
SELECT 71, '代表點快取與即時計算一致（3 個測試圖徵）',
       count(*) FILTER (WHERE f.rep_point IS NOT NULL AND ST_Equals(f.rep_point, core.feature_rep_point(f.id))) = 3,
       format('一致 %s／3', count(*) FILTER (WHERE f.rep_point IS NOT NULL AND ST_Equals(f.rep_point, core.feature_rep_point(f.id))))
FROM core.feature f
WHERE f.id IN (current_setting('t.b')::bigint, current_setting('t.l')::bigint, current_setting('t.d')::bigint);

-- 72. 改建物形狀後代表點跟著更新（geom 的 t60_village）；代表點是衍生欄位：
--     建物圖徵本身的版本號不變、不寫 core.feature 的異動紀錄（幾何的異動記在 core.geom）
DO $$
DECLARE before geometry; after geometry; v0 int; v1 int; c0 bigint; c1 bigint;
BEGIN
  SELECT rep_point, version INTO before, v0 FROM core.feature WHERE id = current_setting('t.b')::bigint;
  SELECT count(*) INTO c0 FROM core.change_log WHERE table_name = 'core.feature' AND row_key ->> 'id' = current_setting('t.b');
  UPDATE core.geom SET geom = pg_temp.tr(geom, 100, 0) WHERE id = current_setting('t.gb')::bigint;
  SELECT rep_point, version INTO after, v1 FROM core.feature WHERE id = current_setting('t.b')::bigint;
  SELECT count(*) INTO c1 FROM core.change_log WHERE table_name = 'core.feature' AND row_key ->> 'id' = current_setting('t.b');
  INSERT INTO t_result VALUES (72, '改建物形狀後代表點跟著更新；圖徵版本號、異動紀錄不變',
    after IS NOT NULL AND before IS NOT NULL AND abs(ST_X(pg_temp.m(after)) - ST_X(pg_temp.m(before)) - 100) < 0.001
    AND v1 = v0 AND c1 = c0,
    format('x 移動 %s；版本 %s→%s；異動紀錄 %s→%s', round((ST_X(pg_temp.m(after)) - ST_X(pg_temp.m(before)))::numeric, 3), v0, v1, c0, c1));
END $$;

-- 73. 圖磚函式依比例尺篩選（以 martin_ro 執行）。測試圖徵放在臺灣海峽海面：
--     A 便利商店（一般店家 z17 起）、B 量販店（主力 z14 起，另有區塊面 z13 起）、C 建物（z15 起）
--     先取基準：放測試資料之前這些圖磚必須是空的，否則結果不能歸因於測試資料 → 無法驗證
CREATE FUNCTION pg_temp.tile_of(px float8, py float8, z int, OUT tx int, OUT ty int) LANGUAGE sql AS $f$
  SELECT floor((ST_X(g) + 180) / 360 * 2 ^ z)::int,
         floor((1 - ln(tan(radians(ST_Y(g))) + 1 / cos(radians(ST_Y(g)))) / pi()) / 2 * 2 ^ z)::int
  FROM (SELECT ST_Transform(ST_SetSRID(ST_MakePoint(px, py), 3826), 4326) AS g) q
$f$;
DO $$
DECLARE
  ga bigint; gbb bigint; gs bigint; gc bigint; fa bigint; fb bigint; fc bigint;
  a14 record; a17 record; b14 record; b12 record; c14 record; c16 record;
  base int; la14 int; la17 int; lb14 int; ar12 int; ar14 int; bl14 int; bl16 int; ok boolean;
BEGIN
  SELECT * INTO a14 FROM pg_temp.tile_of(150000, 2600000, 14);
  SELECT * INTO a17 FROM pg_temp.tile_of(150000, 2600000, 17);
  SELECT * INTO b14 FROM pg_temp.tile_of(150000, 2500000, 14);
  SELECT * INTO b12 FROM pg_temp.tile_of(150000, 2500000, 12);
  SELECT * INTO c14 FROM pg_temp.tile_of(150000, 2550000, 14);
  SELECT * INTO c16 FROM pg_temp.tile_of(150000, 2550000, 16);

  -- 基準：各測試位置在「該層會出現」的比例尺下，放資料前就有內容 → 無法驗證
  base := COALESCE(length(pub.tile_landmark_point(17, a17.tx, a17.ty)), 0)
        + COALESCE(length(pub.tile_landmark_point(14, b14.tx, b14.ty)), 0)
        + COALESCE(length(pub.tile_landmark_area(14, b14.tx, b14.ty)), 0)
        + COALESCE(length(pub.tile_building(16, c16.tx, c16.ty)), 0);

  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(150000, 2600000), 3826)), 'osm') RETURNING id INTO ga;
  INSERT INTO core.feature (name) VALUES ('測試海上便利商店') RETURNING id INTO fa;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (fa, 'LMK.LIFE.CONV', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (fa, ga, 'anchor');

  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(150000, 2500000), 3826)), 'osm') RETURNING id INTO gbb;
  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(150000, 2500000), 3826), 100, 4)), 'osm') RETURNING id INTO gs;
  INSERT INTO core.feature (name) VALUES ('測試海上量販店') RETURNING id INTO fb;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (fb, 'LMK.LIFE.HYPER', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (fb, gbb, 'anchor'), (fb, gs, 'site');

  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(150000, 2550000), 3826), 20, 1)), 'tc_bld') RETURNING id INTO gc;
  INSERT INTO core.feature (name) VALUES ('測試海上建物') RETURNING id INTO fc;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (fc, 'STR.BLD', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (fc, gc, 'footprint');

  SET LOCAL ROLE martin_ro;
  la14 := COALESCE(length(pub.tile_landmark_point(14, a14.tx, a14.ty)), 0);
  la17 := COALESCE(length(pub.tile_landmark_point(17, a17.tx, a17.ty)), 0);
  lb14 := COALESCE(length(pub.tile_landmark_point(14, b14.tx, b14.ty)), 0);
  ar12 := COALESCE(length(pub.tile_landmark_area(12, b12.tx, b12.ty)), 0);
  ar14 := COALESCE(length(pub.tile_landmark_area(14, b14.tx, b14.ty)), 0);
  bl14 := COALESCE(length(pub.tile_building(14, c14.tx, c14.ty)), 0);
  bl16 := COALESCE(length(pub.tile_building(16, c16.tx, c16.ty)), 0);
  RESET ROLE;
  ok := la14 = 0 AND la17 > 0 AND lb14 > 0 AND ar12 = 0 AND ar14 > 0 AND bl14 = 0 AND bl16 > 0;
  INSERT INTO t_result VALUES (73, '圖磚依比例尺篩選（martin_ro）：便利 z14無z17有、量販 z14有、區塊面 z12無z14有、建物 z14無z16有',
    CASE WHEN base > 0 THEN NULL ELSE ok END,
    CASE WHEN base > 0 THEN format('測試位置已有資料（基準 %s bytes）', base)
         ELSE format('點 %s/%s/%s 面 %s/%s 建物 %s/%s', la14, la17, lb14, ar12, ar14, bl14, bl16) END);
EXCEPTION WHEN insufficient_privilege THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (73, '圖磚函式可由 martin_ro 執行', false, SQLERRM);
END $$;

-- 74. 代表點不可手動修改
DO $$
BEGIN
  UPDATE core.feature SET rep_point = pg_temp.w(ST_SetSRID(ST_MakePoint(0, 0), 3826)) WHERE id = current_setting('t.b')::bigint;
  INSERT INTO t_result VALUES (74, '代表點不可手動修改', false, '沒有報錯');
EXCEPTION WHEN raise_exception THEN
  INSERT INTO t_result VALUES (74, '代表點不可手動修改', true, SQLERRM);
END $$;

-- 77. 建物名稱標註（0008）：一般建物 z17 起才標；有地標點的建物（0054 起：某個主點的分類是地標類，例如古蹟；原本是地標性建物）由點標，建物面不標。
--     以圖磚內容是否含名稱字串判斷（MVT 的字串值以 UTF-8 原樣存放）；海面上的測試建物，名稱不會與真實資料重複
DO $$
DECLARE
  g1 bigint; g2 bigint; g3 bigint; f1 bigint; f2 bigint; t1_16 record; t1_17 record; t2_17 record;
  n1 bytea := convert_to('測試標註建物', 'UTF8');
  n2 bytea := convert_to('測試主點古蹟建物', 'UTF8');
  b1_16 bytea; b1_17 bytea; b2_17 bytea; p2_17 bytea;
BEGIN
  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(150000, 2450000), 3826), 20, 1)), 'tc_bld') RETURNING id INTO g1;
  INSERT INTO core.feature (name) VALUES ('測試標註建物') RETURNING id INTO f1;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f1, 'STR.BLD', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f1, g1, 'footprint');

  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(151000, 2450000), 3826), 20, 1)), 'tc_bld') RETURNING id INTO g2;
  INSERT INTO core.feature (name) VALUES ('測試主點古蹟建物') RETURNING id INTO f2;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f2, 'STR.BLD', true), (f2, 'LMK.PUB.HERITAGE', false);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f2, g2, 'footprint');
  INSERT INTO core.geom (geom) VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(151000, 2450000), 3826))) RETURNING id INTO g3;
  INSERT INTO core.feature_geom (feature_id, geom_id, role, type_code) VALUES (f2, g3, 'anchor', 'LMK.PUB.HERITAGE');   -- 0054：主點的分類是古蹟
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;    -- 被擋就在這一項 FAIL，不留給後面的測試
  SET CONSTRAINTS core.t95_integrity DEFERRED;

  SELECT * INTO t1_16 FROM pg_temp.tile_of(150000, 2450000, 16);
  SELECT * INTO t1_17 FROM pg_temp.tile_of(150000, 2450000, 17);
  SELECT * INTO t2_17 FROM pg_temp.tile_of(151000, 2450000, 17);
  SET LOCAL ROLE martin_ro;
  b1_16 := COALESCE(pub.tile_building(16, t1_16.tx, t1_16.ty), '');
  b1_17 := COALESCE(pub.tile_building(17, t1_17.tx, t1_17.ty), '');
  b2_17 := COALESCE(pub.tile_building(17, t2_17.tx, t2_17.ty), '');
  p2_17 := COALESCE(pub.tile_landmark_point(17, t2_17.tx, t2_17.ty), '');
  RESET ROLE;
  INSERT INTO t_result VALUES (77, '建物名稱 z16 不標、z17 標；有地標點的建物只由點標名稱（martin_ro）',
    length(b1_16) > 0 AND position(n1 IN b1_16) = 0 AND position(n1 IN b1_17) > 0
    AND length(b2_17) > 0 AND position(n2 IN b2_17) = 0 AND position(n2 IN p2_17) > 0,
    format('一般 z16 圖磚 %s B 含名=%s、z17 含名=%s；主點古蹟 建物面 %s B 含名=%s、地標點含名=%s',
           length(b1_16), position(n1 IN b1_16) > 0, position(n1 IN b1_17) > 0,
           length(b2_17), position(n2 IN b2_17) > 0, position(n2 IN p2_17) > 0));
EXCEPTION WHEN insufficient_privilege THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (77, '建物圖磚可由 martin_ro 執行', false, SQLERRM);
WHEN raise_exception THEN
  INSERT INTO t_result VALUES (77, '建物名稱標註：主點是古蹟的建物', false, SQLERRM);
END $$;

-- 78. 精選地標（0009）：海面上的測試便利商店（一般店家 z17 起出現與標名稱）設為精選 z11 出現、z12 標名稱。
--     z10 不出現、z11 出現但沒有名稱、z12 有名稱；view 的出現級／名稱級／is_featured 正確；寫入有異動紀錄
DO $$
DECLARE
  g bigint; f bigint; t10 record; t11 record; t12 record;
  nm bytea := convert_to('測試精選便利商店', 'UTF8');
  base int; l10 bytea; l11 bytea; l12 bytea; v record; nlog bigint;
BEGIN
  SELECT * INTO t10 FROM pg_temp.tile_of(150000, 2400000, 10);
  SELECT * INTO t11 FROM pg_temp.tile_of(150000, 2400000, 11);
  SELECT * INTO t12 FROM pg_temp.tile_of(150000, 2400000, 12);
  -- 基準：放資料前，z17 該處一般店家也看得到的層級就有內容 → 無法驗證
  base := COALESCE(length(pub.tile_landmark_point(17, (SELECT tx FROM pg_temp.tile_of(150000, 2400000, 17)),
                                                      (SELECT ty FROM pg_temp.tile_of(150000, 2400000, 17)))), 0)
        + COALESCE(length(pub.tile_landmark_point(11, t11.tx, t11.ty)), 0);

  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(150000, 2400000), 3826)), 'osm') RETURNING id INTO g;
  INSERT INTO core.feature (name) VALUES ('測試精選便利商店') RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'LMK.LIFE.CONV', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'anchor');
  INSERT INTO core.featured_landmark (feature_id, min_zoom, label_min_zoom, reason) VALUES (f, 11, 12, '冒煙測試');
  PERFORM set_config('t.featured', f::text, true);

  SELECT min_zoom, label_min_zoom, is_featured INTO v FROM pub.landmark_point WHERE id = f;
  SELECT count(*) INTO nlog FROM core.change_log WHERE table_name = 'core.featured_landmark' AND row_key ->> 'feature_id' = f::text;
  SET LOCAL ROLE martin_ro;
  l10 := COALESCE(pub.tile_landmark_point(10, t10.tx, t10.ty), '');
  l11 := COALESCE(pub.tile_landmark_point(11, t11.tx, t11.ty), '');
  l12 := COALESCE(pub.tile_landmark_point(12, t12.tx, t12.ty), '');
  RESET ROLE;
  INSERT INTO t_result VALUES (78, '精選地標提前顯示（martin_ro）：z10 不出現、z11 出現無名稱、z12 有名稱；異動紀錄',
    CASE WHEN base > 0 THEN NULL ELSE
      v.min_zoom = 11 AND v.label_min_zoom = 12 AND v.is_featured
      AND length(l10) = 0 AND length(l11) > 0 AND position(nm IN l11) = 0 AND position(nm IN l12) > 0 AND nlog = 1 END,
    CASE WHEN base > 0 THEN format('測試位置已有資料（基準 %s bytes）', base) ELSE
      format('view 出現 z%s 名稱 z%s 精選=%s；圖磚 z10 %s B、z11 %s B 含名=%s、z12 含名=%s；異動紀錄 %s',
             v.min_zoom, v.label_min_zoom, v.is_featured, length(l10), length(l11),
             position(nm IN l11) > 0, position(nm IN l12) > 0, nlog) END);
EXCEPTION WHEN insufficient_privilege THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (78, '精選地標圖磚可由 martin_ro 執行', false, SQLERRM);
END $$;

-- 79. 清單裡地圖上看不到的（已拆除的測試建物；0056 起看得到的建物可以是重要地標）會列在 v_featured_landmark_invalid
DO $$
DECLARE g bigint; f bigint;
BEGIN
  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(151000, 2400000), 3826), 15, 'quad_segs=1')), 'tc_bld') RETURNING id INTO g;
  INSERT INTO core.feature (name, status) VALUES ('冒煙已拆除的重要建物', 'demolished') RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'STR.BLD', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'footprint');
  INSERT INTO core.featured_landmark (feature_id, min_zoom, reason) VALUES (f, 12, '冒煙測試：不在地圖上');
  PERFORM set_config('t.gone_featured', f::text, true);
END $$;
INSERT INTO t_result
SELECT 79, '精選清單裡地圖上看不到的列在 v_featured_landmark_invalid（精選地標本身不列）',
       bool_or(feature_id = current_setting('t.gone_featured')::bigint)
       AND NOT COALESCE(bool_or(feature_id = NULLIF(current_setting('t.featured', true), '')::bigint), false)
       AND count(*) >= 1,
       format('列出 %s 筆；含已拆除的建物=%s、含精選地標=%s', count(*),
              COALESCE(bool_or(feature_id = current_setting('t.gone_featured')::bigint), false),
              COALESCE(bool_or(feature_id = NULLIF(current_setting('t.featured', true), '')::bigint), false))
FROM core.v_featured_landmark_invalid;
-- 檢查完移除（名稱含「冒煙」，留著會被第 132 項的名稱篩選算進去）
DELETE FROM core.featured_landmark WHERE feature_id = current_setting('t.gone_featured')::bigint;

-- 80. Group 的子圖徵晚幾級出現（0058，決策紀錄第 26 條；原本測設施分區，0010）：海面上的測試百貨（父圖徵，z15 標名稱）、
--     A 棟（子圖徵，也是百貨，晚 2 級：z17 才標名稱）、A 棟底下的美食街（孫層，不累加：也是 z17）；
--     父圖徵已歇業的子圖徵不延後（舊館 B 棟照百貨的設定，z15 標名稱）。測試點都放在基準點西邊 50～75 m：
--     基準點在 z16、z17 圖磚的東緣（0.98），原本往東 10～15 m 的點落到隔壁那張，只靠外擴 64/4096 被畫進來，
--     再遠一點就消失，看起來像「孫層沒延後到 z17」（2026-10-29 試跑）
CREATE FUNCTION pg_temp.t80_dept(p_name text, x float8, y float8, p_status text DEFAULT 'active') RETURNS bigint
LANGUAGE plpgsql AS $f$
DECLARE g bigint; f bigint;
BEGIN
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(x, y), 3826)), 'osm') RETURNING id INTO g;
  INSERT INTO core.feature (name, status, exist_to, exist_to_prec)
  VALUES (p_name, p_status, CASE WHEN p_status <> 'active' THEN core.today_tw() END, CASE WHEN p_status <> 'active' THEN 'D' END)
  RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'LMK.LIFE.DEPT', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'anchor');
  RETURN f;
END $f$;
DO $$
DECLARE
  gb bigint; fb bigint; fp bigint; fa bigint; fg bigint; fo bigint; fob bigint; t16 record; t17 record;
  np bytea := convert_to('測試海上百貨', 'UTF8');
  na bytea := convert_to('測試海上百貨A棟', 'UTF8');
  ng bytea := convert_to('測試海上美食街', 'UTF8');
  nb bytea := convert_to('測試海上舊館B棟', 'UTF8');
  base int; l16 bytea; l17 bytea;
BEGIN
  SELECT * INTO t16 FROM pg_temp.tile_of(150000, 2350000, 16);
  SELECT * INTO t17 FROM pg_temp.tile_of(150000, 2350000, 17);
  base := COALESCE(length(pub.tile_landmark_point(17, t17.tx, t17.ty)), 0);
  -- 百貨的顯示設定、晚幾級用預設值（NAS 上管理者可能改過；同一交易、最後回滾）
  UPDATE core.feature_type_display SET min_zoom = 14, label_min_zoom = 15 WHERE type_code = 'LMK.LIFE.DEPT' AND role = 'anchor';
  UPDATE core.app_setting SET value = 2 WHERE key = 'map.group_child_delay';

  -- 建物（父圖徵坐落於它）
  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(150000, 2350000), 3826), 40, 1)), 'tc_bld') RETURNING id INTO gb;
  INSERT INTO core.feature (name) VALUES ('測試海上百貨建物') RETURNING id INTO fb;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (fb, 'STR.BLD', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (fb, gb, 'footprint');
  fp := pg_temp.t80_dept('測試海上百貨', 149950, 2350010);
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (fp, fb, 'located_in');
  fa := pg_temp.t80_dept('測試海上百貨A棟', 149940, 2349990);
  fg := pg_temp.t80_dept('測試海上美食街', 149935, 2349985);
  fo := pg_temp.t80_dept('測試海上舊館', 149930, 2350000, 'inactive');
  fob := pg_temp.t80_dept('測試海上舊館B棟', 149925, 2349995);
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (fa, fp, 'grouped_in'), (fg, fa, 'grouped_in'), (fob, fo, 'grouped_in');

  SET LOCAL ROLE martin_ro;
  l16 := COALESCE(pub.tile_landmark_point(16, t16.tx, t16.ty), '');
  l17 := COALESCE(pub.tile_landmark_point(17, t17.tx, t17.ty), '');
  RESET ROLE;
  INSERT INTO t_result VALUES (80, 'Group 的子圖徵（martin_ro）：z16 只有父圖徵與「父圖徵已歇業」的子圖徵的名稱；z17 有子圖徵、孫層（不累加）的名稱',
    CASE WHEN base > 0 THEN NULL ELSE
      position(np IN l16) > 0 AND position(na IN l16) = 0 AND position(ng IN l16) = 0 AND position(nb IN l16) > 0
      AND position(na IN l17) > 0 AND position(ng IN l17) > 0 END,
    CASE WHEN base > 0 THEN format('測試位置已有資料（基準 %s bytes）', base) ELSE
      format('z16 父=%s 子=%s 孫=%s 舊館的子=%s；z17 子=%s 孫=%s',
             position(np IN l16) > 0, position(na IN l16) > 0, position(ng IN l16) > 0, position(nb IN l16) > 0,
             position(na IN l17) > 0, position(ng IN l17) > 0) END);
EXCEPTION WHEN insufficient_privilege THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (80, '圖磚函式可由 martin_ro 執行', false, SQLERRM);
END $$;

-- 81. 帳號資料（0015）：服務帳號讀不到（用 superuser 測不出來，要真的切換角色）
DO $$
DECLARE who text; denied int := 0; detail text := '';
BEGIN
  FOREACH who IN ARRAY ARRAY['martin_ro', 'geoserver_rw'] LOOP
    BEGIN
      EXECUTE format('SET LOCAL ROLE %I', who);
      PERFORM count(*) FROM auth.app_user;
      RESET ROLE;
      detail := detail || who || ' 讀得到；';
    EXCEPTION WHEN insufficient_privilege THEN
      RESET ROLE;
      denied := denied + 1;
      detail := detail || who || ' 被擋；';
    END;
  END LOOP;
  INSERT INTO t_result VALUES (81, '服務帳號（martin_ro、geoserver_rw）讀不到帳號資料', denied = 2, detail);
END $$;

-- 82. 後端角色 fgis_app：能建立與修改帳號、異動紀錄寫得進去（0021 起觸發器以擁有者身分寫入，fgis_app 本身沒有 INSERT）；不能刪除帳號（只能停用）
DO $$
DECLARE uid bigint; nlog bigint; del_blocked boolean; err text := '';
BEGIN
  SET LOCAL ROLE fgis_app;
  PERFORM set_config('fgis.user', 'smoke-admin', true);
  INSERT INTO auth.app_user (username, display_name) VALUES ('smoke.viewer', '冒煙測試') RETURNING id INTO uid;
  UPDATE auth.app_user SET status = 'disabled' WHERE id = uid;
  BEGIN
    DELETE FROM auth.app_user WHERE id = uid;
    del_blocked := false;
  EXCEPTION WHEN insufficient_privilege THEN
    del_blocked := true;
  END;
  RESET ROLE;
  PERFORM set_config('t.smoke_uid', uid::text, true);
  SELECT count(*) INTO nlog FROM core.change_log
  WHERE table_name = 'auth.app_user' AND row_key ->> 'id' = uid::text AND changed_by = 'smoke-admin';
  INSERT INTO t_result VALUES (82, 'fgis_app 能建立、停用帳號且寫入異動紀錄；不能刪除帳號',
    nlog = 2 AND del_blocked, format('異動紀錄 %s 筆（應為 2）；刪除被擋=%s', nlog, del_blocked));
EXCEPTION WHEN insufficient_privilege THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (82, 'fgis_app 能建立、停用帳號且寫入異動紀錄', false, SQLERRM);
END $$;

-- 83. 改密碼留下「誰、何時」，但異動紀錄裡沒有密碼雜湊
DO $$
DECLARE uid bigint := NULLIF(current_setting('t.smoke_uid', true), '')::bigint; rows jsonb; n bigint;
BEGIN
  IF uid IS NULL THEN
    INSERT INTO t_result VALUES (83, '改密碼的紀錄', NULL, '第 82 項沒有建立測試帳號');
    RETURN;
  END IF;
  SET LOCAL ROLE fgis_app;
  PERFORM set_config('fgis.user', 'smoke.viewer', true);
  INSERT INTO auth.password_credential (user_id, password_hash) VALUES (uid, '$argon2id$v=19$m=19456,t=2,p=1$smoke$hash');
  UPDATE auth.password_credential SET password_hash = '$argon2id$v=19$m=19456,t=2,p=1$smoke$hash2', changed_at = now() WHERE user_id = uid;
  RESET ROLE;
  SELECT count(*), jsonb_agg(jsonb_build_object('old', old_row, 'new', new_row)) INTO n, rows
  FROM core.change_log WHERE table_name = 'auth.password_credential' AND row_key ->> 'user_id' = uid::text AND changed_by = 'smoke.viewer';
  INSERT INTO t_result VALUES (83, '改密碼留下紀錄（誰、何時），紀錄裡沒有密碼雜湊',
    n = 2 AND position('argon2' IN COALESCE(rows::text, '')) = 0,
    format('紀錄 %s 筆（應為 2）；含雜湊=%s', n, position('argon2' IN COALESCE(rows::text, '')) > 0));
-- 任何錯誤都記成 FAIL（例如 auth_grant_delete 改壞時第 82 項真的刪掉了測試帳號，這裡會撞到外鍵），不中止整支測試
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (83, 'fgis_app 能寫入密碼', false, SQLERRM);
END $$;

-- 84～91. 地圖搜尋（0016，決策紀錄第 16 條）。測試圖徵在臺中車站附近，名稱都含「冒煙」（真實資料沒有）
SET LOCAL fgis.source = 'test:smoke';
DO $$
DECLARE
  g bigint; f bigint; ids bigint[] := '{}'; gids bigint[] := '{}';
  -- 名稱、主分類、狀態、x、y、幾何（P 點／F 建物面）
  spec text[][] := ARRAY[
    ['臺中冒煙搜尋測試門市', 'LMK.LIFE.CONV',  'active',   '217400', '2669600', 'P'],   -- 1 地標（另有英文名、歷史名稱、次要分類）
    ['冒煙搜尋測試大樓',     'STR.BLD',        'active',   '217450', '2669650', 'F'],   -- 2 有名稱的建物（另有地標類的次要分類：分類比對不可回傳，見第 87 項）
    ['冒煙搜尋測試歇業店',   'LMK.LIFE.CONV',  'inactive', '217420', '2669620', 'P'],   -- 3 已歇業：不可出現
    ['前冒煙排序',           'LMK.LIFE.CONV',  'active',   '217500', '2669700', 'P'],   -- 4 包含（第 5 級）——先建，id 最小；次要分類為下層分類
    ['冒煙排序測試',         'LMK.LIFE.CONV',  'active',   '217510', '2669710', 'P'],   -- 5 開頭相同（第 2 級）
    ['冒煙排序',             'LMK.LIFE.CONV',  'active',   '217520', '2669720', 'P'],   -- 6 完全相同（第 1 級）——最後建，id 最大
    ['甲冒煙距離',           'LMK.LIFE.CONV',  'active',   '210000', '2660000', 'P'],   -- 7 遠
    ['乙冒煙距離',           'LMK.LIFE.CONV',  'active',   '217600', '2669800', 'P'],   -- 8 近（id 較大：只靠距離才會排第一）
    ['冒煙範圍大樓',         'STR.BLD',        'active',   '217700', '2669900', 'F'],   -- 9 第 10 筆坐落於它（0055 起沒有範圍）：建物、地標都回傳
    ['冒煙範圍商場',         'LMK.LIFE.HYPER', 'active',   '217700', '2669900', 'P'],   -- 10 坐落於第 9 筆
    ['冒煙範圍棚架',         'STR.BLD.SHED',   'active',   '217750', '2669900', 'F']   -- 11 第 91 項暫時設成不在地圖上顯示：不在 pub.building，不可回傳
  ];
  i int;
BEGIN
  INSERT INTO core.feature_type (code, parent_code, name_zh, default_link, allowed_geom) VALUES
    ('LMK.LIFE.ZQSMOKE', 'LMK.LIFE', '冒煙分類測試', 'located_in', '{}'),
    ('LMK.LIFE.ZQSMOKE.SUB', 'LMK.LIFE.ZQSMOKE', '下層冒煙子類', 'located_in', '{}');
  FOR i IN 1 .. array_length(spec, 1) LOOP
    IF spec[i][6] = 'P' THEN
      INSERT INTO core.geom (geom, method_code)
      VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(spec[i][4]::float8, spec[i][5]::float8), 3826)), 'osm') RETURNING id INTO g;
    ELSE
      INSERT INTO core.geom (geom, method_code)
      VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(spec[i][4]::float8, spec[i][5]::float8), 3826), 10, 'quad_segs=1')), 'tc_bld')
      RETURNING id INTO g;
    END IF;
    INSERT INTO core.feature (name, status) VALUES (spec[i][1], spec[i][3]) RETURNING id INTO f;
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, spec[i][2], true);
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, CASE spec[i][6] WHEN 'P' THEN 'anchor' ELSE 'footprint' END);
    ids := ids || f;
    gids := gids || g;
  END LOOP;
  -- 英文名稱：0107 起在 core.feature.name_en（其他名稱不能再存 en）；之前在其他名稱
  IF EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = 'core.feature'::regclass AND attname = 'name_en' AND NOT attisdropped) THEN
    EXECUTE 'UPDATE core.feature SET name_en = $1 WHERE id = $2' USING 'Smoke Test Shop', ids[1];
  ELSE
    INSERT INTO core.feature_name (feature_id, name, name_type) VALUES (ids[1], 'Smoke Test Shop', 'en');
  END IF;
  INSERT INTO core.feature_name (feature_id, name, name_type) VALUES
    (ids[1], '舊冒煙搜尋名', 'historical');
  UPDATE core.feature_name SET valid_to = current_date WHERE feature_id = ids[1] AND name_type = 'historical';
  -- 建物帶地標類的分類要掛在它的面或點上（規則 A，0054；0033～0053 是 cross_main_rank）。掛在建物面上當次要分類：
  -- 建物沒有地標點，只在 pub.building，分類比對到它時才有「以建物身分被比對到」的情況（第 87 項）。
  -- 冒煙分類不在地圖上顯示（0033 起的寫法，沿用）；第 1、4 筆是地標（主分類是便利商店，看得到），不受影響
  UPDATE core.feature_type SET map_hidden = true WHERE code = 'LMK.LIFE.ZQSMOKE';
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES
    (ids[1], 'LMK.LIFE.ZQSMOKE', false),
    (ids[2], 'LMK.LIFE.ZQSMOKE', false),
    (ids[4], 'LMK.LIFE.ZQSMOKE.SUB', false);
  INSERT INTO core.feature_geom_class (feature_id, geom_id, type_code) VALUES (ids[2], gids[2], 'LMK.LIFE.ZQSMOKE');
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (ids[10], ids[9], 'located_in');   -- 0055 起不共用建物面
  PERFORM set_config('t.search_ids', array_to_string(ids, ','), true);
END $$;
SET CONSTRAINTS ALL IMMEDIATE;   -- 測試圖徵本身必須通過完整性檢查
SET CONSTRAINTS ALL DEFERRED;

CREATE FUNCTION pg_temp.sid(i int) RETURNS bigint LANGUAGE sql STABLE AS $f$
  SELECT (string_to_array(current_setting('t.search_ids'), ','))[i]::bigint
$f$;
-- 測試圖徵的經緯度（給 near 參數）
CREATE FUNCTION pg_temp.sll(i int) RETURNS float8[] LANGUAGE sql STABLE AS $f$
  SELECT ARRAY[ST_X(p), ST_Y(p)] FROM (SELECT ST_Transform(rep_point, 4326) AS p FROM core.feature WHERE id = pg_temp.sid(i)) x
$f$;

-- 84. 中段字找得到地標與有名稱的建物（種類正確）；已歇業的不出現
INSERT INTO t_result
SELECT 84, '搜尋：中段字找得到地標與建物，已歇業的不出現',
       count(*) FILTER (WHERE id = pg_temp.sid(1) AND kind = 'landmark') = 1
       AND count(*) FILTER (WHERE id = pg_temp.sid(2) AND kind = 'building') = 1
       AND count(*) FILTER (WHERE id = pg_temp.sid(3)) = 0,
       string_agg(format('%s(%s)', name, kind), '、')
FROM api.search_features('搜尋測試', NULL, NULL, 50);

-- 85. 正規化：「台」找得到「臺」；全形、大小寫、空白不同的英文名也找得到
INSERT INTO t_result
SELECT 85, '搜尋：台／臺、全形英文、大小寫與空白都視為相同',
       (SELECT count(*) FROM api.search_features('台中冒煙', NULL, NULL, 50) WHERE id = pg_temp.sid(1)) = 1
       AND (SELECT count(*) FROM api.search_features('ｓｍｏｋｅ　ｔｅｓｔ', NULL, NULL, 50)
            WHERE id = pg_temp.sid(1) AND match = 'en') = 1,
       (SELECT string_agg(format('%s/%s', name, match), '、') FROM api.search_features('ｓｍｏｋｅ　ｔｅｓｔ', NULL, NULL, 50));

-- 86. 歷史名稱（已失效）仍找得到，並標出比對到的是歷史名稱
INSERT INTO t_result
SELECT 86, '搜尋：搜舊名找得到改名後的地標（已失效的歷史名稱）',
       count(*) FILTER (WHERE id = pg_temp.sid(1) AND match = 'historical' AND matched_name = '舊冒煙搜尋名') = 1,
       string_agg(format('%s/%s/%s', name, match, matched_name), '、')
FROM api.search_features('冒煙搜尋名', NULL, NULL, 50);

-- 87. 分類：次要分類相符的地標列出、下層分類也算；建物即使有地標類的分類也不以分類回傳
--     （0033 起建物只能帶可跨主要分類的地標分類；冒煙分類設成可跨、不顯示，建物才不會另畫地標點，見準備步驟）
INSERT INTO t_result
SELECT 87, '搜尋：次要分類與下層分類相符的地標列出，建物不以分類回傳',
       count(*) FILTER (WHERE id = pg_temp.sid(1) AND match = 'class') = 1
       AND count(*) FILTER (WHERE id = pg_temp.sid(4) AND match = 'class') = 1
       AND count(*) FILTER (WHERE id = pg_temp.sid(2)) = 0,
       string_agg(format('%s/%s/%s', name, kind, match), '、')
FROM api.search_features('冒煙分類測試', NULL, NULL, 50);

-- 88. 排序：完全相同 > 開頭相同 > 包含（測試圖徵的 id 順序與答案相反）；同一級內離地圖中心近的優先（兩個方向都測）
DO $$
DECLARE r text; a float8[] := pg_temp.sll(7); b float8[] := pg_temp.sll(8); n1 bigint; n2 bigint;
BEGIN
  SELECT string_agg(s.id::text, ',' ORDER BY s.ord) INTO r
  FROM api.search_features('冒煙排序', NULL, NULL, 50) WITH ORDINALITY AS s(kind, id, name, mn, m, tc, tn, town, vil, lon, lat, z, lz, ord);
  SELECT s.id INTO n1 FROM api.search_features('冒煙距離', b[1], b[2], 1) s;
  SELECT s.id INTO n2 FROM api.search_features('冒煙距離', a[1], a[2], 1) s;
  INSERT INTO t_result VALUES (88, '搜尋：比對等級排序、同級依地圖中心距離',
    r = format('%s,%s,%s', pg_temp.sid(6), pg_temp.sid(5), pg_temp.sid(4)) AND n1 = pg_temp.sid(8) AND n2 = pg_temp.sid(7),
    format('排序 %s（應為 %s,%s,%s）；近乙得 %s、近甲得 %s', r, pg_temp.sid(6), pg_temp.sid(5), pg_temp.sid(4), n1, n2));
END $$;

-- 127. 後段併組依距離（0022）：給地圖中心時，旁邊「分類相符」的排在遠處「名稱包含」之前；開頭相同仍排最前面；
--      沒給地圖中心時次序與 0016 相同（包含 > 分類相符）。2026-10-12：審計新村（次要分類市場）搜「市場」排不進清單
DO $$
DECLARE
  sp text[][] := ARRAY[
    ['冒煙市集開頭',   '210100', '2660100'],   -- 1 開頭相同（第 2 級），遠
    ['遠處冒煙市集',   '210000', '2660000'],   -- 2 名稱包含（第 5 級），遠
    ['近處冒煙小店',   '217300', '2669500']    -- 3 只有次要分類「冒煙市集類」相符（第 7 級），在地圖中心
  ];
  ids bigint[] := '{}'; g bigint; f bigint; i int; nl float8[]; r1 text; r2 text; want1 text; want2 text;
BEGIN
  INSERT INTO core.feature_type (code, parent_code, name_zh, default_link, allowed_geom) VALUES
    ('LMK.LIFE.ZQMKT', 'LMK.LIFE', '冒煙市集類', 'located_in', '{}');
  FOR i IN 1 .. 3 LOOP
    INSERT INTO core.geom (geom, method_code)
    VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(sp[i][2]::float8, sp[i][3]::float8), 3826)), 'osm') RETURNING id INTO g;
    INSERT INTO core.feature (name, status) VALUES (sp[i][1], 'active') RETURNING id INTO f;
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'LMK.LIFE.CONV', true);
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'anchor');
    ids := ids || f;
  END LOOP;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (ids[3], 'LMK.LIFE.ZQMKT', false);
  SELECT ARRAY[ST_X(p), ST_Y(p)] INTO nl FROM (SELECT ST_Transform(rep_point, 4326) AS p FROM core.feature WHERE id = ids[3]) x;
  SELECT string_agg(s.id::text, ',' ORDER BY s.ord) INTO r1
  FROM api.search_features('冒煙市集', nl[1], nl[2], 20) WITH ORDINALITY AS s(kind, id, name, mn, m, tc, tn, town, vil, lon, lat, z, lz, ord);
  SELECT string_agg(s.id::text, ',' ORDER BY s.ord) INTO r2
  FROM api.search_features('冒煙市集', NULL, NULL, 20) WITH ORDINALITY AS s(kind, id, name, mn, m, tc, tn, town, vil, lon, lat, z, lz, ord);
  want1 := format('%s,%s,%s', ids[1], ids[3], ids[2]);
  want2 := format('%s,%s,%s', ids[1], ids[2], ids[3]);
  INSERT INTO t_result VALUES (127, '搜尋：給地圖中心時後段依距離（旁邊的分類相符 > 遠處的名稱包含），沒給時照舊',
    CASE WHEN nl IS NULL THEN NULL ELSE r1 = want1 AND r2 = want2 END,
    CASE WHEN nl IS NULL THEN '無法驗證：測試地標沒有代表點'
         ELSE format('有中心 %s（應為 %s）；沒中心 %s（應為 %s）', r1, want1, r2, want2) END);
END $$;

-- 89. 只有後端（fgis_app）能執行搜尋；服務帳號與其他角色不行
DO $$
DECLARE who text; denied int := 0; detail text := ''; n bigint;
BEGIN
  CREATE ROLE smoke_nobody NOLOGIN;
  FOREACH who IN ARRAY ARRAY['martin_ro', 'geoserver_rw', 'smoke_nobody'] LOOP
    BEGIN
      EXECUTE format('SET LOCAL ROLE %I', who);
      PERFORM count(*) FROM api.search_features('冒煙');
      RESET ROLE;
      detail := detail || who || ' 可執行；';
    EXCEPTION WHEN insufficient_privilege THEN
      RESET ROLE;
      denied := denied + 1;
    END;
  END LOOP;
  SET LOCAL ROLE fgis_app;
  SELECT count(*) INTO n FROM api.search_features('冒煙搜尋測試');
  RESET ROLE;
  INSERT INTO t_result VALUES (89, '搜尋：只有 fgis_app 能執行（martin_ro、geoserver_rw、其他角色被擋）',
    denied = 3 AND n >= 2, format('被擋 %s 個（應為 3）；%s fgis_app 查到 %s 筆', denied, detail, n));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (89, '搜尋：只有 fgis_app 能執行', false, SQLERRM);
END $$;

-- 90. 查詢字裡的 %、_ 當一般字元（不是萬用字元）
INSERT INTO t_result
SELECT 90, '搜尋：% 與 _ 照字面比對，不當萬用字元',
       NOT EXISTS (SELECT 1 FROM api.search_features('冒煙%測試', NULL, NULL, 50) WHERE id = pg_temp.sid(1))
       AND NOT EXISTS (SELECT 1 FROM api.search_features('冒煙__測試', NULL, NULL, 50) WHERE id = pg_temp.sid(1)),
       (SELECT string_agg(name, '、') FROM api.search_features('冒煙%測試', NULL, NULL, 50));

-- 91. 地標坐落於建物（0055 起沒有範圍，決策紀錄第 27 條）：搜尋時地標與建物都回傳；
--     分類不在地圖上顯示的建物不回傳（建物只經 pub.building 比對；已消失的在 v_visible_feature 就濾掉了，測不出繞過）
DO $$
DECLARE n10 int; n9 int; n11 int; n11_before int; detail text;
BEGIN
  SELECT count(*) INTO n11_before FROM api.search_features('冒煙範圍', NULL, NULL, 50) WHERE id = pg_temp.sid(11);
  UPDATE core.feature_type SET map_hidden = true WHERE code = 'STR.BLD.SHED';
  SELECT count(*) FILTER (WHERE id = pg_temp.sid(10) AND kind = 'landmark'),
         count(*) FILTER (WHERE id = pg_temp.sid(9) AND kind = 'building'),
         count(*) FILTER (WHERE id = pg_temp.sid(11)),
         string_agg(format('%s(%s)', name, kind), '、')
    INTO n10, n9, n11, detail
  FROM api.search_features('冒煙範圍', NULL, NULL, 50);
  UPDATE core.feature_type SET map_hidden = false WHERE code = 'STR.BLD.SHED';
  INSERT INTO t_result VALUES (91, '搜尋：坐落於建物的地標與建物都回傳、分類不在地圖上顯示的建物不回傳',
    n10 = 1 AND n9 = 1 AND n11 = 0 AND n11_before = 1,
    format('%s；棚架：顯示時 %s 筆（應為 1）、不顯示時 %s 筆（應為 0）', detail, n11_before, n11));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (91, '搜尋：坐落於建物', false, SQLERRM);
END $$;

-- 92～106. 可編輯 view（0017，決策紀錄第 9、17 條；編輯情境 1～5、7）。
-- 以後端的身分（fgis_app、帶 fgis.user）寫入 edit 的 view；每次寫入後立刻執行提交時才跑的完整性檢查（身分仍是 fgis_app）。
-- 測試建物在臺中車站附近，名稱含「冒煙編輯」。後面的項目用到前面建立的資料：前置沒成功時記為無法驗證。
SET LOCAL fgis.source = 'test:smoke';
DO $$
DECLARE g bigint; f bigint; ids bigint[] := '{}'; i int;
BEGIN
  FOR i IN 1 .. 3 LOOP
    INSERT INTO core.geom (geom, method_code)
    VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(218000 + i * 100, 2670000), 3826), 15, 'quad_segs=1')), 'tc_bld') RETURNING id INTO g;
    INSERT INTO core.feature (name) VALUES (format('冒煙編輯大樓%s', i)) RETURNING id INTO f;
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'STR.BLD', true);
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'footprint');
    ids := ids || f;
  END LOOP;
  PERFORM set_config('t.eb1', ids[1]::text, true);
  PERFORM set_config('t.eb2', ids[2]::text, true);
  PERFORM set_config('t.eb3', ids[3]::text, true);
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
-- 正式環境「至多一個主分類」是立即檢查，只有完整性檢查延後；這裡還原成同樣的狀態，對調主分類的順序問題才不會被遮住
SET CONSTRAINTS core.feature_class_one_primary IMMEDIATE;
SET LOCAL fgis.source = '';

-- 以後端的身分執行一段 SQL：成功回 NULL，失敗回錯誤訊息（整段在子交易內，失敗不留下任何東西）
CREATE FUNCTION pg_temp.app(q text, actor text DEFAULT 'smoke.editor') RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  SET LOCAL ROLE fgis_app;
  PERFORM set_config('fgis.user', COALESCE(actor, ''), true);
  EXECUTE q;
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;   -- 提交時的完整性檢查，身分仍是 fgis_app
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  RETURN SQLERRM;
END $f$;
-- 同上，新增並取回 id（失敗回 NULL，錯誤訊息放在 t.err）
CREATE FUNCTION pg_temp.app_ins(q text) RETURNS bigint LANGUAGE plpgsql AS $f$
DECLARE r bigint;
BEGIN
  PERFORM set_config('t.err', '', true);
  SET LOCAL ROLE fgis_app;
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  EXECUTE q || ' RETURNING id' INTO r;
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  RETURN r;
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  PERFORM set_config('t.err', SQLERRM, true);
  RETURN NULL;
END $f$;
CREATE FUNCTION pg_temp.ver(p bigint) RETURNS int LANGUAGE sql STABLE AS $f$ SELECT version FROM core.feature WHERE id = p $f$;
CREATE FUNCTION pg_temp.gver(g bigint) RETURNS int LANGUAGE sql STABLE AS $f$ SELECT version FROM core.geom WHERE id = g $f$;   -- 形狀的版本（0080 起建物也走 edit.shape）
CREATE FUNCTION pg_temp.pt(x float8, y float8) RETURNS text LANGUAGE sql IMMUTABLE AS $f$
  SELECT format('pg_temp.w(ST_SetSRID(ST_MakePoint(%s, %s), 3826))', x, y)
$f$;
CREATE FUNCTION pg_temp.tid(k text) RETURNS bigint LANGUAGE sql STABLE AS $f$
  SELECT NULLIF(current_setting('t.' || k, true), '')::bigint
$f$;
-- 前置資料沒建成時，依賴它的項目記為無法驗證
CREATE FUNCTION pg_temp.need(no int, item text, VARIADIC keys text[]) RETURNS boolean LANGUAGE plpgsql AS $f$
DECLARE k text;
BEGIN
  FOREACH k IN ARRAY keys LOOP
    IF pg_temp.tid(k) IS NULL THEN
      INSERT INTO t_result VALUES (no, item, NULL, format('前置資料 %s 沒有建立（看前面失敗的項目）', k));
      RETURN false;
    END IF;
  END LOOP;
  RETURN true;
END $f$;

-- 92. 新增地標並指定所在建物（情境 3）：一次寫入圖徵、分類、點位、主點連結、坐落於；記到編輯者；
--     呼叫端假冒匯入來源也記為人工（決策第 11 條）
DO $$
DECLARE x bigint; ok boolean; detail text;
BEGIN
  PERFORM set_config('fgis.source', 'osm:2099-01-01', true);   -- 假冒匯入來源
  x := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, extra_types, located_in, new_geom, new_role)
    VALUES ('冒煙編輯門市', 'LMK.LIFE.CONV', 'LMK.LIFE.FOOD', %s, %s, 'anchor')$q$,
    current_setting('t.eb1'), pg_temp.pt(218110, 2670005)));
  PERFORM set_config('fgis.source', '', true);
  IF x IS NULL THEN
    INSERT INTO t_result VALUES (92, '編輯：新增地標並指定所在建物', false, current_setting('t.err'));
    RETURN;
  END IF;
  SELECT EXISTS (SELECT 1 FROM core.feature WHERE feature.id = x AND created_by = 'smoke.editor')
     AND EXISTS (SELECT 1 FROM core.feature_class WHERE feature_id = x AND type_code = 'LMK.LIFE.CONV' AND is_primary)
     AND EXISTS (SELECT 1 FROM core.feature_class WHERE feature_id = x AND type_code = 'LMK.LIFE.FOOD' AND NOT is_primary)
     AND EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = x AND role = 'anchor')
     AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = x AND to_feature = current_setting('t.eb1')::bigint
                 AND rel_type = 'located_in' AND valid_to IS NULL AND review_status = 'confirmed')
     AND EXISTS (SELECT 1 FROM pub.landmark_point WHERE landmark_point.id = x)
     AND EXISTS (SELECT 1 FROM core.change_log WHERE table_name = 'core.feature' AND row_key ->> 'id' = x::text
                 AND op = 'I' AND changed_by = 'smoke.editor' AND source = 'manual')
     AND (SELECT provenance -> 'name' ->> 'src' FROM core.feature WHERE feature.id = x) = 'manual',
         format('坐落於=%s、異動紀錄者=%s、來源=%s',
           (SELECT count(*) FROM core.feature_relation WHERE from_feature = x AND rel_type = 'located_in'),
           (SELECT string_agg(DISTINCT changed_by || '/' || source, ',') FROM core.change_log WHERE row_key ->> 'id' = x::text),
           (SELECT provenance -> 'name' ->> 'src' FROM core.feature WHERE feature.id = x))
  INTO ok, detail;
  IF ok THEN PERFORM set_config('t.el1', x::text, true); END IF;
  INSERT INTO t_result VALUES (92, '編輯：新增地標並指定所在建物（一次寫入五個部分，記到編輯者，來源為人工）', ok, detail);
END $$;

-- 93. 改名（情境 1）：舊名存成歷史名稱，版本號 +1
DO $$
DECLARE x bigint := pg_temp.tid('el1'); err text;
BEGIN
  IF NOT pg_temp.need(93, '編輯：改名', 'el1') THEN RETURN; END IF;
  err := pg_temp.app(format($q$UPDATE edit.feature SET name = '冒煙編輯門市二', base_version = 1 WHERE id = %s$q$, x));
  INSERT INTO t_result SELECT 93, '編輯：改名時舊名存成歷史名稱、版本號 +1',
    err IS NULL AND pg_temp.ver(x) = 2
    AND EXISTS (SELECT 1 FROM core.feature_name WHERE feature_id = x AND name = '冒煙編輯門市'
                AND name_type = 'historical' AND valid_to = core.today_tw()),
    COALESCE(err, '') || format('版本=%s', pg_temp.ver(x));
END $$;

-- 94. 並發：版本號不符拒絕；沒填 base_version 也拒絕（view 讀出的 base_version 是 NULL，原樣送回不能等於通過）
DO $$
DECLARE x bigint := pg_temp.tid('el1'); e1 text; e2 text;
BEGIN
  IF NOT pg_temp.need(94, '編輯：版本號', 'el1') THEN RETURN; END IF;
  e1 := pg_temp.app(format($q$UPDATE edit.feature SET name = '過期的修改', base_version = 1 WHERE id = %s$q$, x));
  e2 := pg_temp.app(format($q$UPDATE edit.feature SET name = '沒帶版本號' WHERE id = %s$q$, x));
  INSERT INTO t_result VALUES (94, '編輯：版本號不符或沒填 base_version 都拒絕',
    COALESCE(e1, '') LIKE '%已被其他人修改%' AND COALESCE(e2, '') LIKE '%缺少 base_version%'
    AND (SELECT name FROM core.feature WHERE feature.id = x) = '冒煙編輯門市二',
    format('過期：%s／沒填：%s', COALESCE(e1, '（沒擋）'), COALESCE(e2, '（沒擋）')));
END $$;

-- 95. 一次儲存改名又改分類：版本號只 +1；次要分類只換順序不算修改
DO $$
DECLARE x bigint := pg_temp.tid('el1'); v int; v1 int; e1 text; e2 text;
BEGIN
  IF NOT pg_temp.need(95, '編輯：版本號一次 +1', 'el1') THEN RETURN; END IF;
  v := pg_temp.ver(x);
  e1 := pg_temp.app(format($q$UPDATE edit.feature SET name = '冒煙編輯門市三', extra_types = 'LMK.LIFE.FOOD,LMK.LIFE.SHOP', base_version = %s WHERE id = %s$q$, v, x));
  v1 := pg_temp.ver(x);
  e2 := pg_temp.app(format($q$UPDATE edit.feature SET extra_types = ' LMK.LIFE.SHOP , LMK.LIFE.FOOD', base_version = %s WHERE id = %s$q$, v1, x));
  INSERT INTO t_result VALUES (95, '編輯：一次儲存版本號只 +1；次要分類只換順序不算修改',
    e1 IS NULL AND e2 IS NULL AND v1 = v + 1 AND pg_temp.ver(x) = v1
    AND EXISTS (SELECT 1 FROM core.feature_class WHERE feature_id = x AND type_code = 'LMK.LIFE.SHOP'),
    format('%s／%s；版本 %s → %s → %s', COALESCE(e1, 'OK'), COALESCE(e2, 'OK'), v, v1, pg_temp.ver(x)));
END $$;

-- 96. 刪除（情境 4）：不刪資料，改歇業、填今天（臺灣時區）、結束坐落於；地圖上不再出現
DO $$
DECLARE x bigint := pg_temp.tid('el1'); err text; r record;
BEGIN
  IF NOT pg_temp.need(96, '編輯：刪除改為歇業', 'el1') THEN RETURN; END IF;
  err := pg_temp.app(format('DELETE FROM edit.feature WHERE id = %s', x));
  SELECT status, exist_to INTO r FROM core.feature WHERE feature.id = x;
  INSERT INTO t_result VALUES (96, '編輯：刪除改為歇業（資料保留、結束坐落於、地圖不顯示）',
    err IS NULL AND r.status = 'inactive' AND r.exist_to = core.today_tw()
    AND NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = x AND rel_type = 'located_in' AND valid_to IS NULL)
    AND NOT EXISTS (SELECT 1 FROM pub.landmark_point WHERE landmark_point.id = x),
    COALESCE(err, '') || COALESCE(format('狀態=%s 結束=%s', r.status, r.exist_to), '圖徵被真的刪掉了'));
END $$;

-- 97. 重新營業：清掉結束日期，回到地圖上
DO $$
DECLARE x bigint := pg_temp.tid('el1'); err text; r record;
BEGIN
  IF NOT pg_temp.need(97, '編輯：重新營業', 'el1') THEN RETURN; END IF;
  err := pg_temp.app(format($q$UPDATE edit.feature SET status = 'active', base_version = %s WHERE id = %s$q$, pg_temp.ver(x), x));
  SELECT status, exist_to INTO r FROM core.feature WHERE feature.id = x;
  INSERT INTO t_result VALUES (97, '編輯：重新營業清掉結束日期、回到地圖',
    err IS NULL AND r.status = 'active' AND r.exist_to IS NULL
    AND EXISTS (SELECT 1 FROM pub.landmark_point WHERE landmark_point.id = x),
    COALESCE(err, '') || format('狀態=%s 結束=%s', r.status, r.exist_to));
END $$;

-- 98. 地標不能以建物為範圍（0055，決策紀錄第 27 條）。0083 起編輯頁走通用編輯，沒有「範圍」這個選項：
--     給地標加建物面（新增時就帶、之後再加）都擋（分類不允許，看得懂的訊息）；坐落於照常（建物照常在 pub.building）
DO $$
DECLARE x bigint; b bigint := current_setting('t.eb2')::bigint; e1 text; e2 text;
        sq text := 'pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(218200, 2670000), 3826), 10, 1))';
BEGIN
  PERFORM pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role)
    VALUES ('冒煙編輯量販面', 'LMK.LIFE.HYPER', %s, 'footprint')$q$, sq));
  e1 := NULLIF(current_setting('t.err'), '');
  x := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, located_in, new_geom, new_role)
    VALUES ('冒煙編輯量販', 'LMK.LIFE.HYPER', %s, %s, 'anchor')$q$, b, pg_temp.pt(218200, 2670000)));
  IF x IS NULL THEN
    INSERT INTO t_result VALUES (98, '編輯：建物面擋下、坐落於可以', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  e2 := pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'footprint', %s)$q$,
    x, pg_temp.ver(x), sq));
  PERFORM set_config('t.el2', x::text, true);
  INSERT INTO t_result VALUES (98, '編輯：地標新增時帶建物面、之後加建物面都擋（分類不允許）；坐落於照常、建物照常顯示',
    COALESCE(e1, '') LIKE '%不能有%' AND COALESCE(e2, '') LIKE '%不能有%'
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = x AND role = 'footprint')
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = x AND to_feature = b AND rel_type = 'located_in' AND valid_to IS NULL)
    AND EXISTS (SELECT 1 FROM pub.building WHERE building.id = b),
    format('新增帶建物面：%s／之後加：%s', COALESCE(left(e1, 40), '（沒擋）'), COALESCE(left(e2, 40), '（沒擋）')));
END $$;

-- 99. 同一棟建物可以有好幾個地標坐落於（0055 起沒有「一個面只能當一個範圍」的限制）
DO $$
DECLARE a bigint; c bigint; b bigint := current_setting('t.eb1')::bigint;
BEGIN
  a := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, located_in, new_geom, new_role)
    VALUES ('冒煙編輯百貨', 'LMK.LIFE.DEPT', %s, %s, 'anchor')$q$, b, pg_temp.pt(218100, 2670000)));
  c := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, located_in, new_geom, new_role)
    VALUES ('冒煙編輯另一間', 'LMK.LIFE.DEPT', %s, %s, 'anchor')$q$, b, pg_temp.pt(218101, 2670001)));
  IF a IS NOT NULL THEN PERFORM set_config('t.el3', a::text, true); END IF;
  INSERT INTO t_result VALUES (99, '編輯：同一棟建物可以有兩個地標坐落於',
    a IS NOT NULL AND c IS NOT NULL
    AND (SELECT count(*) FROM core.feature_relation
         WHERE to_feature = b AND rel_type = 'located_in' AND valid_to IS NULL AND from_feature IN (a, c)) = 2,
    format('第一個：%s／第二個：%s', COALESCE(a::text, '失敗'), COALESCE(c::text, current_setting('t.err'))));
END $$;

-- 100. 設施分區停用（0058；Group 的選擇在 22-4）：地標的表單沒有所屬主體（edit.feature 沒有 part_of_id；0083 起地標走 edit.feature）、
--      設施分區已淘汰且不在選單；不能以建物為範圍（0055 起所有地標都不行；0083 起是加建物面擋下）。這裡建的 A 棟以 Group 歸到百貨，第 103 項用
DO $$
DECLARE a bigint; m bigint := pg_temp.tid('el3'); e2 text; o jsonb; has_col boolean; st text; in_menu boolean;
BEGIN
  IF NOT pg_temp.need(100, '編輯：設施分區停用', 'el3') THEN RETURN; END IF;
  a := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙編輯百貨A棟', 'LMK.LIFE.DEPT', %s, 'anchor')$q$,
    pg_temp.pt(218102, 2670002)));
  IF a IS NULL THEN
    INSERT INTO t_result VALUES (100, '編輯：設施分區停用', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (a, m, 'grouped_in');
  e2 := pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'footprint', %s)$q$,
    a, pg_temp.ver(a), 'pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(218102, 2670002), 3826), 5, 1))'));
  o := edit.options();
  has_col := EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'edit' AND table_name = 'feature' AND column_name = 'part_of_id');
  SELECT state INTO st FROM core.feature_type WHERE code = 'LMK.PART';
  in_menu := EXISTS (SELECT 1 FROM jsonb_array_elements(o -> 'types') t WHERE t ->> 'code' = 'LMK.PART');
  INSERT INTO t_result VALUES (100, '編輯：表單沒有所屬主體、設施分區已淘汰且不在選單；不能以建物為範圍',
    NOT has_col AND st = 'retired' AND NOT in_menu AND COALESCE(e2, '') LIKE '%不能有%',
    format('part_of_id 欄=%s／設施分區=%s、在選單=%s／連範圍：%s', has_col, st, in_menu, COALESCE(e2, '（沒擋）')));
END $$;

-- 101. 建物形狀（情境 2；0080 起經 edit.shape）：經緯度往返的微小誤差不算修改（形狀版本不變）；真的移動時建物面移動，
--      坐落於它的地標點不動（0055 起不共用形狀）
DO $$
DECLARE b bigint := current_setting('t.eb1')::bigint; m bigint := pg_temp.tid('el3'); g bigint;
        v int; v2 int; e1 text; e2 text; x0 float8; dx_b float8; p0 geometry; dl float8;
BEGIN
  IF NOT pg_temp.need(101, '編輯：建物形狀', 'el3') THEN RETURN; END IF;
  -- 判定用預設的 1 mm（NAS 上管理者可能改過；同一交易、最後回滾）
  UPDATE core.app_setting SET value = 0.001, min_value = LEAST(min_value, 0.001), max_value = GREATEST(max_value, 0.001)
  WHERE key = 'edit.geom_moved_m';
  SELECT geom_id INTO g FROM core.feature_geom WHERE feature_id = b AND role = 'footprint';
  v := pg_temp.gver(g);
  SELECT ST_XMin(pg_temp.m(geom)) INTO x0 FROM core.geom WHERE id = g;
  SELECT rep_point INTO p0 FROM core.feature WHERE id = m;
  e1 := pg_temp.app(format($q$UPDATE edit.shape SET geom = ST_SetSRID(ST_GeomFromGeoJSON(ST_AsGeoJSON(geom, 9)), 4326), base_version = %s WHERE id = %s AND feature_id = %s$q$, v, g, b));
  v2 := pg_temp.gver(g);
  e2 := pg_temp.app(format($q$UPDATE edit.shape SET geom = pg_temp.tr(geom, 0.5, 0), base_version = %s WHERE id = %s AND feature_id = %s$q$, v2, g, b));
  SELECT ST_XMin(pg_temp.m(geom)) - x0 INTO dx_b FROM core.geom WHERE id = g;
  SELECT ST_Distance(pg_temp.m(rep_point), pg_temp.m(p0)) INTO dl FROM core.feature WHERE id = m;
  INSERT INTO t_result VALUES (101, '編輯：形狀往返誤差不算修改；移動後建物移動、坐落於它的地標點不動',
    COALESCE(e1 IS NULL AND e2 IS NULL AND v2 = v AND pg_temp.gver(g) = v + 1
    AND abs(dx_b - 0.5) < 0.0001 AND dl < 0.0001, false),
    format('往返：%s 版本 %s→%s／移動：%s 版本→%s／建物移 %s m、地標點移 %s m',
           COALESCE(e1, 'OK'), v, v2, COALESCE(e2, 'OK'), pg_temp.gver(g), round(dx_b::numeric, 4), round(dl::numeric, 4)));
END $$;

-- 102. 建物：還有營業中的地標在裡面時不能標成已消失（列出地標）；處理掉之後才可以（0080 起經 edit.feature 的刪除＝改成結束時的狀態）
--      （0054 起沒有「地標性建物」勾選，決策紀錄第 22 條 2026-10-27 補充「取消『地標性建物』」）
DO $$
DECLARE b bigint := current_setting('t.eb2')::bigint; l bigint := pg_temp.tid('el2'); e2 text; e3 text; e4 text; st text;
BEGIN
  IF NOT pg_temp.need(102, '編輯：建物拆除', 'el2') THEN RETURN; END IF;
  e2 := pg_temp.app(format($q$UPDATE edit.feature SET status = 'demolished', base_version = %s WHERE id = %s$q$, pg_temp.ver(b), b));   -- 冒煙編輯量販還坐落於這棟
  e3 := pg_temp.app(format('DELETE FROM edit.feature WHERE id = %s', l));          -- 量販歇業
  e4 := pg_temp.app(format($q$UPDATE edit.feature SET status = 'demolished', base_version = %s WHERE id = %s$q$, pg_temp.ver(b), b));
  SELECT status INTO st FROM core.feature WHERE id = b;
  INSERT INTO t_result VALUES (102, '編輯：建物裡還有營業中地標時不能拆除',
    COALESCE(COALESCE(e2, '') LIKE '%冒煙編輯量販%' AND e3 IS NULL AND e4 IS NULL AND st = 'demolished', false),
    format('拆除（有地標）：%s／歇業：%s／拆除（處理後）：%s／狀態=%s', COALESCE(e2, '（沒擋）'), COALESCE(e3, 'OK'), COALESCE(e4, 'OK'), st));
END $$;

-- 103. 重新營業（0055 起沒有範圍，不檢查建物面）：歇業的百貨在同一棟有新地標坐落於之後，仍可直接重新營業
DO $$
DECLARE m bigint := pg_temp.tid('el3'); n bigint; b bigint := current_setting('t.eb1')::bigint; e0 text; e1 text; e3 text; x bigint;
BEGIN
  IF NOT pg_temp.need(103, '編輯：重新營業', 'el3') THEN RETURN; END IF;
  -- 百貨底下有第 100 項建的 Group 子圖徵：父圖徵不能單獨歇業（第 117 項的規則），先讓子圖徵歇業
  FOR x IN SELECT id FROM edit.active_parts_of(m) LOOP
    e0 := COALESCE(e0, pg_temp.app(format('DELETE FROM edit.feature WHERE id = %s', x)));
  END LOOP;
  e1 := pg_temp.app(format('DELETE FROM edit.feature WHERE id = %s', m));
  n := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, located_in, new_geom, new_role)
    VALUES ('冒煙編輯新百貨', 'LMK.LIFE.DEPT', %s, %s, 'anchor')$q$, b, pg_temp.pt(218103, 2670003)));
  e3 := pg_temp.app(format($q$UPDATE edit.feature SET status = 'active', base_version = %s WHERE id = %s$q$, pg_temp.ver(m), m));
  INSERT INTO t_result VALUES (103, '編輯：同一棟已有別的地標坐落於，歇業的地標照樣可以重新營業',
    e0 IS NULL AND e1 IS NULL AND n IS NOT NULL AND e3 IS NULL AND (SELECT status FROM core.feature WHERE id = m) = 'active',
    format('子圖徵歇業：%s／百貨歇業：%s／新地標：%s／舊百貨重新營業：%s', COALESCE(e0, 'OK'), COALESCE(e1, 'OK'),
           COALESCE(n::text, current_setting('t.err')), COALESCE(e3, 'OK')));
END $$;

-- 104. 匯入時自動配對、待確認的坐落於：view 標示待確認；編輯者儲存這一筆就視為確認
DO $$
DECLARE x bigint; b bigint := current_setting('t.eb3')::bigint; rv text; err text;
BEGIN
  x := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙編輯自動配對', 'LMK.LIFE.CONV', %s, 'anchor')$q$,
    pg_temp.pt(218300, 2670000)));
  IF x IS NULL THEN
    INSERT INTO t_result VALUES (104, '編輯：待確認的坐落於', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, review_status) VALUES (x, b, 'located_in', 'auto');
  SELECT located_review INTO rv FROM edit.feature WHERE id = x;
  err := pg_temp.app(format($q$UPDATE edit.feature SET short_name = '冒煙', base_version = %s WHERE id = %s$q$, pg_temp.ver(x), x));
  INSERT INTO t_result VALUES (104, '編輯：自動配對的坐落於標示待確認，儲存後視為確認',
    rv = 'auto' AND err IS NULL
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = x AND to_feature = b AND review_status = 'confirmed' AND valid_to IS NULL),
    format('儲存前=%s／儲存：%s／儲存後=%s', rv, COALESCE(err, 'OK'),
      (SELECT review_status FROM core.feature_relation WHERE from_feature = x AND rel_type = 'located_in' AND valid_to IS NULL)));
END $$;

-- 105. 權限與操作者：fgis_app 讀得到共用範圍面的資料列（view 不呼叫查詢者身分的函式）；不能直接寫 core；
--      沒有操作者（fgis.user）拒絕；martin_ro、geoserver_rw 讀不到 edit
DO $$
DECLARE e1 text; e2 text; e3 text; n int := 0; who text; denied int := 0;
BEGIN
  -- 共用範圍面的建物與地標（eb1 是冒煙編輯新百貨的範圍）：view 若呼叫查詢者身分的函式，這裡會 permission denied（0080 起建物讀 edit.shape）
  e1 := COALESCE(pg_temp.app(format('SELECT count(*) FROM edit.shape WHERE feature_id = %s', current_setting('t.eb1'))),
                 pg_temp.app($q$SELECT count(*) FROM edit.feature WHERE name LIKE '冒煙編輯%'$q$));
  e2 := pg_temp.app($q$INSERT INTO core.feature_name (feature_id, name, name_type) SELECT id, 'x', 'alias' FROM core.feature LIMIT 1$q$);
  e3 := pg_temp.app(format($q$UPDATE edit.feature SET name = '沒有操作者', base_version = 1 WHERE id = %s$q$,
    (SELECT min(id) FROM edit.feature WHERE main_code = 'LMK')), NULL);
  FOREACH who IN ARRAY ARRAY['martin_ro', 'geoserver_rw'] LOOP
    BEGIN
      EXECUTE format('SET LOCAL ROLE %I', who);
      PERFORM 1 FROM edit.feature LIMIT 1;
      RESET ROLE;
    EXCEPTION WHEN insufficient_privilege THEN
      RESET ROLE;
      denied := denied + 1;
    END;
  END LOOP;
  INSERT INTO t_result VALUES (105, '編輯：fgis_app 讀得到 edit、寫不到 core；沒有操作者拒絕；服務帳號讀不到 edit',
    e1 IS NULL AND COALESCE(e2, '') LIKE '%permission denied%' AND COALESCE(e3, '') LIKE '%缺少操作者%' AND denied = 2,
    format('讀 edit：%s／寫 core：%s／沒有操作者：%s／服務帳號被擋 %s 個', COALESCE(e1, 'OK'), COALESCE(e2, '（寫得進去）'),
           COALESCE(e3, '（沒擋）'), denied));
END $$;

-- 106. 「今天」以臺灣時區：UTC 10/9 17:00 是臺灣 10/10 01:00
INSERT INTO t_result
SELECT 106, '編輯：「今天」以臺灣時區取（UTC 晚上是臺灣隔天）',
       core.today_tw('2026-10-09 17:00:00+00') = DATE '2026-10-10' AND core.today_tw('2026-10-09 15:59:59+00') = DATE '2026-10-09',
       format('%s、%s', core.today_tw('2026-10-09 17:00:00+00'), core.today_tw('2026-10-09 15:59:59+00'));

-- 107、108.（0058 拿掉：舊的合併與防呆；處理重複改成「重複於」，第 209 項）

-- 109. 編輯頁的選單：fgis_app 拿得到；沒有分類能以建物為範圍（0055；改壞開關 options_footprint_all 讓每個分類都能）；沒有「已合併」、「重複」（0058）
DO $$
DECLARE o jsonb;
BEGIN
  SET LOCAL ROLE fgis_app;
  o := edit.options();
  RESET ROLE;
  INSERT INTO t_result VALUES (109, '編輯：選單（分類是否能以建物為範圍、狀態）',
    NOT EXISTS (SELECT 1 FROM jsonb_array_elements(o -> 'types') x WHERE (x ->> 'allowsFootprint')::boolean)
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(o -> 'statuses') x WHERE x ->> 'code' IN ('merged', 'duplicate')),
    format('分類 %s 個、狀態 %s 個', jsonb_array_length(o -> 'types'), jsonb_array_length(o -> 'statuses')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (109, '編輯：選單', false, SQLERRM);
END $$;

-- 111.（0055 拿掉：測的是建物被地標連為範圍時的版本號；地標不再連結建物面）

-- 112. 被否決的配對：畫面上是「無」；編輯者重新選了同一棟，就恢復為已確認的坐落於（審查 M-1）
DO $$
DECLARE x bigint; b bigint := current_setting('t.eb1')::bigint; mode text; err text;
BEGIN
  x := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙編輯被否決', 'LMK.LIFE.CONV', %s, 'anchor')$q$,
    pg_temp.pt(218111, 2670006)));
  IF x IS NULL THEN
    INSERT INTO t_result VALUES (112, '編輯：被否決的配對', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, review_status) VALUES (x, b, 'located_in', 'rejected');
  SELECT CASE WHEN located_in IS NULL THEN 'none' ELSE 'located_in' END INTO mode FROM edit.feature WHERE id = x;
  err := pg_temp.app(format($q$UPDATE edit.feature SET located_in = %s, base_version = %s WHERE id = %s$q$,
    b, pg_temp.ver(x), x));
  INSERT INTO t_result VALUES (112, '編輯：被否決的配對不算坐落於；重新選同一棟就恢復為已確認',
    COALESCE(mode = 'none' AND err IS NULL
      AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = x AND to_feature = b AND rel_type = 'located_in'
                  AND valid_to IS NULL AND review_status = 'confirmed'), false),
    format('否決時顯示=%s／重選：%s／之後=%s', mode, COALESCE(err, 'OK'),
      (SELECT string_agg(review_status, ',') FROM core.feature_relation WHERE from_feature = x AND valid_to IS NULL)));
END $$;

-- 113.（0055 拿掉：只有範圍面、沒有主點的地標，0055 起不存在）

-- 114. 刪除比對版本號（後端以狀態更新送出）；已不顯示的不能再「刪除」（審查 M-3）
DO $$
DECLARE x bigint; e1 text; e2 text; e3 text;
BEGIN
  x := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙編輯要歇業', 'LMK.LIFE.CONV', %s, 'anchor')$q$,
    pg_temp.pt(218700, 2670000)));
  IF x IS NULL THEN
    INSERT INTO t_result VALUES (114, '編輯：刪除的版本號', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  e1 := pg_temp.app(format($q$UPDATE edit.feature SET status = 'inactive', base_version = %s WHERE id = %s$q$, pg_temp.ver(x) + 1, x));
  e2 := pg_temp.app(format($q$UPDATE edit.feature SET status = 'inactive', base_version = %s WHERE id = %s$q$, pg_temp.ver(x), x));
  e3 := pg_temp.app(format('DELETE FROM edit.feature WHERE id = %s', x));
  INSERT INTO t_result SELECT 114, '編輯：以狀態更新歇業要比對版本號；已歇業的不能再刪除',
    COALESCE(e1 LIKE '%已被其他人修改%' AND e2 IS NULL AND f.status = 'inactive' AND f.exist_to = core.today_tw()
      AND e3 LIKE '%不能再刪除%', false),
    format('舊版本：%s／正確版本：%s／再刪除：%s', COALESCE(e1, '（沒擋）'), COALESCE(e2, 'OK'), COALESCE(e3, '（沒擋）'))
  FROM core.feature f WHERE f.id = x;
END $$;

-- 115. 不能坐落到已消失的建物（審查 M-4；0058 拿掉「不能以已合併的地標為主體」：沒有所屬主體了）
DO $$
DECLARE x bigint; e1 text; dead bigint := current_setting('t.eb2')::bigint;
BEGIN
  x := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙編輯找建物', 'LMK.LIFE.CONV', %s, 'anchor')$q$,
    pg_temp.pt(218201, 2670001)));
  IF x IS NULL THEN
    INSERT INTO t_result VALUES (115, '編輯：不能連到已消失的建物', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  e1 := pg_temp.app(format($q$UPDATE edit.feature SET located_in = %s, base_version = %s WHERE id = %s$q$,
    dead, pg_temp.ver(x), x));
  INSERT INTO t_result VALUES (115, '編輯：不能坐落到已消失的建物',
    COALESCE((SELECT status FROM core.feature WHERE id = dead) = 'demolished' AND e1 LIKE '%使用中的建物%', false),
    format('已消失的建物：%s', COALESCE(e1, '（沒擋）')));
END $$;

-- 116.（0058 拿掉：舊的解除合併）

-- 117. 父圖徵歇業時底下還有使用中的 Group 子圖徵：擋下並列出（刪除與改狀態都擋）；子圖徵先歇業後才可以（0058 起由設施分區改 Group）
DO $$
DECLARE pp bigint; q bigint; e1 text; e2 text; e3 text; e4 text;
BEGIN
  pp := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙編輯主體', 'LMK.LIFE.DEPT', %s, 'anchor')$q$, pg_temp.pt(218800, 2670000)));
  q := CASE WHEN pp IS NULL THEN NULL ELSE pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role)
    VALUES ('冒煙編輯主體B館', 'LMK.LIFE.DEPT', %s, 'anchor')$q$, pg_temp.pt(218801, 2670001))) END;
  IF q IS NULL THEN
    INSERT INTO t_result VALUES (117, '編輯：父圖徵歇業的檢查', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (q, pp, 'grouped_in');   -- 選 Group 的畫面在 22-4
  e1 := pg_temp.app(format('DELETE FROM edit.feature WHERE id = %s', pp));
  e2 := pg_temp.app(format($q$UPDATE edit.feature SET status = 'inactive', base_version = %s WHERE id = %s$q$, pg_temp.ver(pp), pp));
  e3 := pg_temp.app(format('DELETE FROM edit.feature WHERE id = %s', q));
  e4 := pg_temp.app(format('DELETE FROM edit.feature WHERE id = %s', pp));
  INSERT INTO t_result VALUES (117, '編輯：父圖徵底下還有使用中的子圖徵時不能歇業（列出子圖徵）',
    COALESCE(e1 LIKE '%冒煙編輯主體B館%' AND e2 LIKE '%冒煙編輯主體B館%' AND e3 IS NULL AND e4 IS NULL
      AND (SELECT status FROM core.feature WHERE id = pp) = 'inactive', false),
    format('刪除：%s／改狀態：%s／子圖徵先歇業後再刪：%s', COALESCE(e1, '（沒擋）'), COALESCE(e2, '（沒擋）'), COALESCE(e4, 'OK')));
END $$;

-- 118.（0058 拿掉：設施分區改回獨立地標；Group 不看分類）

-- 119. 父圖徵與 Group 子圖徵「全部一起歇業」：清單與目前不符時拒絕（不誤關別人剛加的子圖徵）；相符時一起歇業
DO $$
DECLARE pp bigint; q1 bigint; q2 bigint; e1 text; e2 text;
BEGIN
  pp := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙編輯主體三', 'LMK.LIFE.DEPT', %s, 'anchor')$q$, pg_temp.pt(219000, 2670000)));
  q1 := CASE WHEN pp IS NULL THEN NULL ELSE pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role)
    VALUES ('冒煙編輯三館甲', 'LMK.LIFE.DEPT', %s, 'anchor')$q$, pg_temp.pt(219001, 2670001))) END;
  q2 := CASE WHEN q1 IS NULL THEN NULL ELSE pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role)
    VALUES ('冒煙編輯三館乙', 'LMK.LIFE.DEPT', %s, 'anchor')$q$, pg_temp.pt(219002, 2670002))) END;
  IF q2 IS NULL THEN
    INSERT INTO t_result VALUES (119, '編輯：全部一起歇業', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (q1, pp, 'grouped_in'), (q2, pp, 'grouped_in');
  e1 := pg_temp.app(format('SELECT edit.close_with_parts(%s, %s, ARRAY[%s]::bigint[])', pp, pg_temp.ver(pp), q1));        -- 只確認了甲
  e2 := pg_temp.app(format('SELECT edit.close_with_parts(%s, %s, ARRAY[%s, %s]::bigint[])', pp, pg_temp.ver(pp), q2, q1)); -- 順序不同也算一致
  INSERT INTO t_result VALUES (119, '編輯：父圖徵與子圖徵全部一起歇業（清單不符時拒絕）',
    COALESCE(e1 LIKE '%剛有變動%' AND e2 IS NULL
      AND (SELECT bool_and(status = 'inactive' AND exist_to = core.today_tw()) FROM core.feature WHERE id IN (pp, q1, q2)), false),
    format('清單不符：%s／一起歇業：%s／狀態=%s', COALESCE(e1, '（沒擋）'), COALESCE(e2, 'OK'),
      (SELECT string_agg(status, ',' ORDER BY id) FROM core.feature WHERE id IN (pp, q1, q2))));
END $$;

-- 120. 編輯的系統參數（0019、0020、0097）：fgis_app 經 edit.options() 拿得到六個參數，值在上下限內；吸附距離標為編輯者可自己調
DO $$
DECLARE o jsonb; s jsonb;
BEGIN
  SET LOCAL ROLE fgis_app;
  o := edit.options();
  RESET ROLE;
  s := o -> 'settings';
  INSERT INTO t_result VALUES (120, '參數：編輯頁拿得到六個參數（值在上下限內；吸附距離可個人調）',
    COALESCE(s ?& ARRAY['edit.snap_px', 'edit.shared_vertex_m', 'edit.geom_moved_m', 'edit.suggest_building_m', 'edit.merge_vertex_m', 'edit.georef_outlier_m']
      AND (SELECT bool_and((v ->> 'value')::numeric BETWEEN (v ->> 'min')::numeric AND (v ->> 'max')::numeric) FROM jsonb_each(s) e(k, v))
      AND (s -> 'edit.snap_px' ->> 'personal')::boolean AND NOT (s -> 'edit.geom_moved_m' ->> 'personal')::boolean, false),
    COALESCE(s::text, '（沒有 settings）'));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (120, '參數：編輯頁拿得到容許誤差', false, SQLERRM);
END $$;

-- 121. 形狀變動判定讀參數：調成 1 cm 後移動 5 mm 不算修改（形狀版本不變），移動 2 cm 才算（0080 起建物經 edit.shape）
DO $$
DECLARE b bigint; g bigint; v int; v2 int; e1 text; e2 text;
BEGIN
  b := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙編輯參數大樓', 'STR.BLD', 'footprint', pg_temp.buf(%s, 10, 'quad_segs=1'))$q$,
    pg_temp.pt(218900, 2670300)));
  IF b IS NULL THEN
    INSERT INTO t_result VALUES (121, '參數：形狀變動判定', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  SELECT geom_id INTO g FROM core.feature_geom WHERE feature_id = b AND role = 'footprint';
  UPDATE core.app_setting SET value = 0.01, min_value = LEAST(min_value, 0.01), max_value = GREATEST(max_value, 0.01)
  WHERE key = 'edit.geom_moved_m';
  v := pg_temp.gver(g);
  e1 := pg_temp.app(format('UPDATE edit.shape SET geom = pg_temp.tr(geom, 0.005, 0), base_version = %s WHERE id = %s AND feature_id = %s', v, g, b));
  v2 := pg_temp.gver(g);
  e2 := pg_temp.app(format('UPDATE edit.shape SET geom = pg_temp.tr(geom, 0.02, 0), base_version = %s WHERE id = %s AND feature_id = %s', v2, g, b));
  INSERT INTO t_result VALUES (121, '參數：形狀變動判定讀 edit.geom_moved_m（1 cm：移 5 mm 不算、移 2 cm 算）',
    COALESCE(e1 IS NULL AND e2 IS NULL AND v2 = v AND pg_temp.gver(g) = v + 1, false),
    format('移 5 mm：%s 版本 %s→%s／移 2 cm：%s 版本→%s', COALESCE(e1, 'OK'), v, v2, COALESCE(e2, 'OK'), pg_temp.gver(g)));
END $$;

-- 122. 參數改出上下限會被擋；後端（fgis_app）不能直接改參數（只有擁有者，後台畫面做好前用 SQL）
DO $$
DECLARE e1 text; e2 text; s core.app_setting;
BEGIN
  SELECT * INTO s FROM core.app_setting WHERE key = 'edit.snap_px';
  BEGIN
    UPDATE core.app_setting SET value = max_value + 1 WHERE key = 'edit.geom_moved_m';
  EXCEPTION WHEN check_violation THEN
    e1 := SQLERRM;
  END;
  -- 範圍內、與現值不同的值：被擋只能是因為權限
  e2 := pg_temp.app(format('UPDATE core.app_setting SET value = %s WHERE key = %L',
    CASE WHEN s.value = s.min_value THEN s.max_value ELSE s.min_value END, 'edit.snap_px'));
  INSERT INTO t_result VALUES (122, '參數：超出上下限被擋；後端不能直接改參數',
    e1 IS NOT NULL AND COALESCE(e2 LIKE '%permission denied%', false)
      AND (SELECT value FROM core.app_setting WHERE key = 'edit.snap_px') = s.value,
    format('超出上限：%s／fgis_app 改吸附距離：%s', COALESCE(e1, '（沒擋）'), COALESCE(e2, '（沒擋）')));
END $$;

-- 123. 服務帳號只能讀（2026-10-12；決策紀錄第 17 條修訂後 GeoServer 維持唯讀）：geoserver_rw、martin_ro
-- 對任何表／view（含欄位層級的授權）、序號都沒有寫入權，也不能執行 edit、api 的函式（後端專用、會寫資料或繞過 view）。
-- 經 GeoServer 送 WFS-T 驗不出來：pub 的圖層多是 join 的 view，不管有沒有權限都寫不進去；所以直接查權限
INSERT INTO t_result
SELECT 123, '服務帳號（geoserver_rw、martin_ro）沒有任何寫入權（表、欄位、序號），不能執行 edit／api 的函式',
       count(*) = 0, COALESCE(string_agg(x, '、'), '沒有')
FROM (
  SELECT format('%s 可 %s %s.%s', r, pr, n.nspname, c.relname) AS x
  FROM unnest(ARRAY['geoserver_rw', 'martin_ro']) r
  CROSS JOIN pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  CROSS JOIN unnest(ARRAY['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) pr
  WHERE c.relkind IN ('r', 'v', 'm', 'p', 'f')
    AND n.nspname NOT IN ('pg_catalog', 'information_schema') AND n.nspname NOT LIKE 'pg_toast%'
    AND (CASE WHEN pr IN ('INSERT', 'UPDATE') THEN has_any_column_privilege(r, c.oid, pr) ELSE has_table_privilege(r, c.oid, pr) END)
  UNION ALL
  SELECT format('%s 可取號 %s.%s', r, n.nspname, c.relname)
  FROM unnest(ARRAY['geoserver_rw', 'martin_ro']) r
  CROSS JOIN pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE c.relkind = 'S' AND n.nspname NOT IN ('pg_catalog', 'information_schema')
    AND (has_sequence_privilege(r, c.oid, 'UPDATE') OR has_sequence_privilege(r, c.oid, 'USAGE'))
  UNION ALL
  SELECT format('%s 可執行 %s', r, p.oid::regprocedure)
  FROM unnest(ARRAY['geoserver_rw', 'martin_ro']) r
  CROSS JOIN pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname IN ('edit', 'api') AND has_function_privilege(r, p.oid, 'EXECUTE')
) t;

-- 124. 收緊 M4（0021）：後端（以 SET ROLE fgis_app 模擬）不能直接寫異動紀錄、不能用 keys 模式；
-- 沒有設 fgis.user 時記成呼叫者 fgis_app（觸發器改以擁有者身分執行後，不能記成擁有者）
DO $$
DECLARE uid bigint := NULLIF(current_setting('t.smoke_uid', true), '')::bigint;
        e_ins text; e_keys text; who text;
BEGIN
  IF uid IS NULL THEN
    INSERT INTO t_result VALUES (124, '收緊 M4', NULL, '前置資料：第 82 項沒有建立測試帳號');
    RETURN;
  END IF;
  SET LOCAL ROLE fgis_app;
  BEGIN
    INSERT INTO core.change_log (table_name, row_key, op, changed_by) VALUES ('core.feature', '{}', 'U', '偽造');
  EXCEPTION WHEN insufficient_privilege THEN e_ins := SQLERRM;
  END;
  PERFORM set_config('fgis.user', 'smoke-admin', true);
  PERFORM set_config('fgis.change_log', 'keys', true);
  BEGIN
    UPDATE auth.app_user SET display_name = '冒煙測試 keys' WHERE id = uid;
  EXCEPTION WHEN raise_exception THEN e_keys := SQLERRM;
  END;
  PERFORM set_config('fgis.change_log', '', true);
  PERFORM set_config('fgis.user', '', true);
  UPDATE auth.app_user SET display_name = '冒煙測試 M4' WHERE id = uid;
  RESET ROLE;
  SELECT changed_by INTO who FROM core.change_log
  WHERE table_name = 'auth.app_user' AND row_key ->> 'id' = uid::text ORDER BY id DESC LIMIT 1;
  INSERT INTO t_result VALUES (124, '收緊 M4：後端不能直接寫異動紀錄、不能用 keys；沒設操作者時記成 fgis_app',
    COALESCE(e_ins IS NOT NULL AND e_keys LIKE '%只限資料庫擁有者%' AND who = 'fgis_app', false),
    format('直接寫：%s／keys：%s／記成：%s', COALESCE(e_ins, '（沒擋）'), COALESCE(e_keys, '（沒擋）'), COALESCE(who, '（沒有紀錄）')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (124, '收緊 M4', false, SQLERRM);
END $$;

-- 125. 以擁有者身分執行的觸發器函式，PUBLIC 與服務帳號、後端都不能 EXECUTE（0021）：建立觸發器要 EXECUTE，
-- 收回後無法掛到自己的暫存表、用假資料觸發來偽造異動紀錄或越權寫入。直接查目錄，不靠「能不能建暫存表」判斷（審查 M1）
INSERT INTO t_result
SELECT 125, '以擁有者身分執行的觸發器函式，PUBLIC、fgis_app、服務帳號都不能執行',
       count(*) = 0 AND (SELECT count(*) FROM pg_proc WHERE prosecdef AND prorettype = 'trigger'::regtype) >= 2,
       COALESCE(string_agg(format('%s 可執行 %s', r, p.oid::regprocedure), '、'),
                format('沒有（共 %s 個）', (SELECT count(*) FROM pg_proc WHERE prosecdef AND prorettype = 'trigger'::regtype)))
FROM pg_proc p
CROSS JOIN unnest(ARRAY['public', 'fgis_app', 'geoserver_rw', 'martin_ro']) r
WHERE p.prosecdef AND p.prorettype = 'trigger'::regtype AND has_function_privilege(r, p.oid, 'EXECUTE');

-- 126. 正式環境的分支（審查 M2）：後端以 fgis_app 直接登入、沒有 SET ROLE 時，呼叫者取 session_user。
-- 這裡以擁有者登入、不 SET ROLE 模擬：沒設 fgis.user 時記成 session_user；擁有者可以用 keys（只記主鍵、不記內容）
DO $$
DECLARE uid bigint := NULLIF(current_setting('t.smoke_uid', true), '')::bigint; who text; o jsonb; n jsonb; e text;
BEGIN
  IF uid IS NULL THEN
    INSERT INTO t_result VALUES (126, '呼叫者取 session_user', NULL, '前置資料：第 82 項沒有建立測試帳號');
    RETURN;
  END IF;
  PERFORM set_config('fgis.user', '', true);
  UPDATE auth.app_user SET display_name = '冒煙測試 owner' WHERE id = uid;
  SELECT changed_by INTO who FROM core.change_log
  WHERE table_name = 'auth.app_user' AND row_key ->> 'id' = uid::text ORDER BY id DESC LIMIT 1;
  PERFORM set_config('fgis.change_log', 'keys', true);
  BEGIN
    UPDATE auth.app_user SET display_name = '冒煙測試 owner keys' WHERE id = uid;
  EXCEPTION WHEN OTHERS THEN e := SQLERRM;
  END;
  PERFORM set_config('fgis.change_log', '', true);
  SELECT old_row, new_row INTO o, n FROM core.change_log
  WHERE table_name = 'auth.app_user' AND row_key ->> 'id' = uid::text ORDER BY id DESC LIMIT 1;
  INSERT INTO t_result VALUES (126, '沒有 SET ROLE 時記成登入角色（session_user）；擁有者可用 keys（不記內容）',
    COALESCE(who = session_user AND e IS NULL AND o IS NULL AND n IS NULL, false),
    format('記成：%s（session_user=%s）／keys：%s，內容=%s', COALESCE(who, '（沒有紀錄）'), session_user,
           COALESCE(e, 'OK'), CASE WHEN o IS NULL AND n IS NULL THEN '不記' ELSE '有記' END));
END $$;

-- 上面各項的 ok 若算出 NULL（資料不如預期，例如測試圖徵被真的刪掉），一律算失敗；
-- 只有 pg_temp.need 記的「前置資料沒建成」才是無法驗證（審查 M-5）
UPDATE t_result SET ok = false, detail = '（結果為 NULL：資料不如預期）' || COALESCE(detail, '')
WHERE no BETWEEN 92 AND 126 AND ok IS NULL AND COALESCE(detail, '') NOT LIKE '前置資料%'
  AND COALESCE(detail, '') NOT LIKE '%無法%';

-- 128. 帳號保護（0023；0115 起權限看群組）：不能停用自己（以後端身分 fgis_app 操作）。
--      「至少要留一個使用中、有進階管理權限的帳號」改在第 298 項（0115）
DO $$
DECLARE a bigint; e_self text;
BEGIN
  INSERT INTO auth.app_user (username, display_name, must_change_password)
  VALUES ('smoke-adm-a', '冒煙管理者甲', false) RETURNING id INTO a;
  e_self := pg_temp.app(format($q$UPDATE auth.app_user SET status = 'disabled' WHERE id = %s$q$, a), 'smoke-adm-a');
  INSERT INTO t_result VALUES (128, '帳號保護：不能停用自己',
    COALESCE(e_self LIKE '%自己%', false) AND (SELECT status FROM auth.app_user WHERE id = a) = 'active',
    format('停用自己：%s', COALESCE(e_self, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (128, '帳號保護', false, SQLERRM);
END $$;

-- 129. 系統參數（0023）：後端經 admin.set_setting 可以改（範圍內，異動紀錄記下管理者）；
--      超出範圍、沒有的參數被擋並說明原因；直接改表仍不行（第 122 項）
DO $$
DECLARE s core.app_setting; v numeric; e_ok text; e_range text; e_key text; n int;
BEGIN
  SELECT * INTO s FROM core.app_setting WHERE key = 'edit.snap_px';
  v := CASE WHEN s.value = s.min_value THEN s.max_value ELSE s.min_value END;
  e_ok := pg_temp.app(format('SELECT admin.set_setting(%L, %s)', 'edit.snap_px', v), 'smoke.admin');
  e_range := pg_temp.app(format('SELECT admin.set_setting(%L, %s)', 'edit.snap_px', s.max_value + 1), 'smoke.admin');
  e_key := pg_temp.app($q$SELECT admin.set_setting('no.such.key', 1)$q$, 'smoke.admin');
  SELECT count(*) INTO n FROM core.change_log WHERE table_name = 'core.app_setting' AND changed_by = 'smoke.admin';
  INSERT INTO t_result VALUES (129, '後台：後端經函式改參數（記下管理者）；超出範圍、沒有的參數被擋並說明',
    e_ok IS NULL AND (SELECT value FROM core.app_setting WHERE key = 'edit.snap_px') = v AND n >= 1
      AND COALESCE(e_range LIKE '%超出範圍%', false) AND COALESCE(e_key LIKE '%沒有這個參數%', false),
    format('範圍內：%s（異動紀錄 %s 筆）；超出：%s；沒有的參數：%s',
      COALESCE(e_ok, '成功'), n, COALESCE(e_range, '（沒擋）'), COALESCE(e_key, '（沒擋）')));
END $$;

-- 130. 精選地標（0023）：地圖上的地標可以精選（出現級跟著提前）、可以移除（回到原本）；已歇業的、兩項都沒提前的被擋
--      （0056 起建物、道路、水系也可以，見第 208 項）
DO $$
DECLARE lm bigint := pg_temp.sid(1); bd bigint := pg_temp.sid(3); z0 smallint; z1 smallint; z2 smallint;
        e_ok text; e_bd text; e_none text; e_rm text; e_rm2 text;
BEGIN
  SELECT min_zoom INTO z0 FROM pub.landmark_point WHERE id = lm;
  e_ok := pg_temp.app(format('SELECT admin.set_featured(%s, 11::smallint, NULL, %L)', lm, '冒煙測試精選'), 'smoke.admin');
  SELECT min_zoom INTO z1 FROM pub.landmark_point WHERE id = lm;
  e_bd := pg_temp.app(format('SELECT admin.set_featured(%s, 11::smallint, NULL, %L)', bd, '冒煙'), 'smoke.admin');
  e_none := pg_temp.app(format('SELECT admin.set_featured(%s, NULL, NULL, %L)', lm, '冒煙'), 'smoke.admin');
  e_rm := pg_temp.app(format('SELECT admin.remove_featured(%s)', lm), 'smoke.admin');
  SELECT min_zoom INTO z2 FROM pub.landmark_point WHERE id = lm;
  e_rm2 := pg_temp.app(format('SELECT admin.remove_featured(%s)', lm), 'smoke.admin');
  INSERT INTO t_result VALUES (130, '後台精選：地標可以精選與移除（出現級跟著變）；已歇業的、沒有提前的被擋',
    CASE WHEN z0 IS NULL OR z0 <= 11 THEN NULL ELSE
      e_ok IS NULL AND z1 = 11 AND e_rm IS NULL AND z2 = z0
      AND COALESCE(e_bd LIKE '%只能把地圖上看得到的%', false) AND COALESCE(e_none LIKE '%至少%', false)
      AND COALESCE(e_rm2 LIKE '%不在精選%', false)
      AND NOT EXISTS (SELECT 1 FROM core.featured_landmark WHERE feature_id = bd) END,
    CASE WHEN z0 IS NULL OR z0 <= 11 THEN format('無法驗證：測試地標原本的出現級 %s（要大於 11）', z0) ELSE
    format('出現級 %s → %s → %s；精選：%s；已歇業：%s；沒提前：%s；移除：%s；再移除：%s', z0, z1, z2,
      COALESCE(e_ok, '成功'), COALESCE(e_bd, '（沒擋）'), COALESCE(e_none, '（沒擋）'),
      COALESCE(e_rm, '成功'), COALESCE(e_rm2, '（沒擋）')) END);
END $$;

-- 131. 後台函式（admin schema）只有後端能執行：PUBLIC、服務帳號都不行，fgis_app 每一個都可以；
--      底線開頭的是內部用（0027 的 _reclass 不做合併的檢查），後端也不行
INSERT INTO t_result
SELECT 131, '後台函式只有 fgis_app 能執行（PUBLIC、服務帳號不行；底線開頭的內部函式後端也不行）',
       count(DISTINCT p.oid) >= 5
       AND count(*) FILTER (WHERE r.name <> 'fgis_app' AND has_function_privilege(r.name, p.oid, 'EXECUTE')) = 0
       AND count(*) FILTER (WHERE r.name = 'fgis_app' AND (left(p.proname, 1) = '_') = has_function_privilege(r.name, p.oid, 'EXECUTE')) = 0,
       format('函式 %s 個；不符：%s', count(DISTINCT p.oid),
         COALESCE(string_agg(DISTINCT CASE WHEN (r.name <> 'fgis_app' AND has_function_privilege(r.name, p.oid, 'EXECUTE'))
                                             OR (r.name = 'fgis_app' AND (left(p.proname, 1) = '_') = has_function_privilege(r.name, p.oid, 'EXECUTE'))
                                           THEN r.name || ':' || p.proname END, '、'), '無'))
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace AND n.nspname = 'admin'
CROSS JOIN (VALUES ('public'), ('martin_ro'), ('geoserver_rw'), ('fgis_app')) r(name);

-- 132. 精選地標的管理（0024）：依鄉鎮市區與名稱篩選、分頁（總筆數）、問題種類（看不到、延後、沒有作用）、太擠的鄉鎮市區。
--      測試地標（第 84 項建立的，名稱都含「冒煙」）：1 提前到 11（正常）、3 已歇業（看不到）、4 與分類設定相同（沒有作用）、
--      5 比分類設定晚（延後）、6 只提前名稱級、主點覆寫出現級 15（正常；第 133 項用）
DO $$
DECLARE s1 bigint := pg_temp.sid(1); s3 bigint := pg_temp.sid(3); s4 bigint := pg_temp.sid(4);
        s5 bigint := pg_temp.sid(5); s6 bigint := pg_temp.sid(6);
        d4 smallint; d5 smallint; dl6 smallint; tw text; t_all bigint; n_page int; t_page bigint; issues text; n_any int; n_town int;
BEGIN
  DELETE FROM core.featured_landmark WHERE feature_id IN (s1, s3, s4, s5, s6);
  UPDATE core.feature_geom SET min_zoom = 15 WHERE feature_id = s6 AND role = 'anchor';
  INSERT INTO core.featured_landmark (feature_id, min_zoom, label_min_zoom, reason) VALUES
    (s1, 11, NULL, '冒煙'), (s3, 11, NULL, '冒煙'), (s4, 11, NULL, '冒煙'), (s5, 11, NULL, '冒煙'), (s6, NULL, 0, '冒煙');
  SELECT default_min_zoom INTO d4 FROM admin.v_featured WHERE feature_id = s4;
  SELECT default_min_zoom INTO d5 FROM admin.v_featured WHERE feature_id = s5;
  SELECT default_label_min_zoom INTO dl6 FROM admin.v_featured WHERE feature_id = s6;
  IF d4 IS NULL OR d5 IS NULL OR d5 >= 24 OR d4 <= 11 OR dl6 IS NULL OR dl6 <= 0 THEN
    INSERT INTO t_result VALUES (132, '精選管理：篩選、分頁、問題清單', NULL,
      format('無法驗證：測試地標的分類設定不合用（出現級 %s、%s，名稱級 %s）', d4, d5, dl6));
    RETURN;
  END IF;
  UPDATE core.featured_landmark SET min_zoom = d4 WHERE feature_id = s4;
  UPDATE core.featured_landmark SET min_zoom = d5 + 1 WHERE feature_id = s5;
  SELECT left(village_code, 8) INTO tw FROM core.feature WHERE id = s1;

  SELECT max(total), string_agg(format('%s=%s', feature_id, COALESCE(issue, '-')), ',' ORDER BY feature_id) INTO t_all, issues
  FROM admin.featured_page(p_q => '冒煙', p_limit => 200);
  SELECT count(*), max(total) INTO n_page, t_page FROM admin.featured_page(p_q => '冒煙', p_limit => 2);
  SELECT count(*) INTO n_any FROM admin.featured_page(p_q => '冒煙', p_issue => 'any', p_limit => 200);
  SELECT count(*) INTO n_town FROM admin.featured_page(p_town => '00000000', p_q => '冒煙', p_limit => 200);
  -- 太擠：0095 起改用密度判斷，在第 256 項
  INSERT INTO t_result VALUES (132, '精選管理：名稱與鄉鎮篩選、分頁與總筆數、問題種類（看不到／延後／沒有作用）',
    -- 每個比較都包 COALESCE：總筆數等回 NULL 時要算失敗，不是無法驗證（2026-10-13 改壞 featured_page_no_total 時第 132 項變成「無法驗證」）
    COALESCE(t_all = 5, false) AND COALESCE(n_page = 2, false) AND COALESCE(t_page = 5, false)
      AND COALESCE(n_any = 3, false) AND COALESCE(n_town = 0, false)
      AND COALESCE(issues = format('%s=-,%s=hidden,%s=no_effect,%s=later,%s=-', s1, s3, s4, s5, s6), false),
    format('全部 %s 筆；一頁 2 筆得 %s 筆、總數 %s；有問題 %s 筆；不存在的鄉鎮 %s 筆；問題 %s',
      t_all, n_page, t_page, n_any, n_town, issues));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (132, '精選管理', false, SQLERRM);
END $$;

-- 133. 問題清單用的「分類設定的級數」與地圖（pub.landmark_point）同一個算法：精選的級數蓋上去之後，
--      要等於 pub.landmark_point 的出現級、名稱級（真實的精選清單加上第 132 項的測試地標；規則寫了兩處，這項防兩邊走樣）
INSERT INTO t_result
SELECT 133, '精選：分類設定的級數與 pub.landmark_point 一致（含主點覆寫）',
       CASE WHEN count(*) = 0 THEN NULL ELSE
         count(*) FILTER (WHERE lp.min_zoom IS DISTINCT FROM COALESCE(x.min_zoom, x.default_min_zoom)
                             OR lp.label_min_zoom IS DISTINCT FROM COALESCE(x.label_min_zoom, x.default_label_min_zoom)) = 0
         AND bool_or(x.feature_id = pg_temp.sid(6)) END,
       format('比對 %s 筆，不一致 %s 筆%s', count(*),
         count(*) FILTER (WHERE lp.min_zoom IS DISTINCT FROM COALESCE(x.min_zoom, x.default_min_zoom)
                             OR lp.label_min_zoom IS DISTINCT FROM COALESCE(x.label_min_zoom, x.default_label_min_zoom)),
         COALESCE('：' || string_agg(CASE WHEN lp.min_zoom IS DISTINCT FROM COALESCE(x.min_zoom, x.default_min_zoom)
                                            OR lp.label_min_zoom IS DISTINCT FROM COALESCE(x.label_min_zoom, x.default_label_min_zoom)
                                          THEN format('%s(%s/%s vs %s/%s)', x.feature_id, lp.min_zoom, lp.label_min_zoom,
                                                      COALESCE(x.min_zoom, x.default_min_zoom), COALESCE(x.label_min_zoom, x.default_label_min_zoom)) END, '、'), ''))
FROM admin.v_featured x
JOIN pub.landmark_point lp ON lp.id = x.feature_id;

-- 134. 精選的地圖模式（0025）：畫面範圍內的精選（第 132 項的測試地標）查得到、遠處的範圍查不到；
--      限制筆數時總筆數仍是範圍內的全部；點到圖磚上的地標取得名稱與是否精選；建物也取得到（0056：建物可以是重要地標），
--      已歇業的取不到
DO $$
DECLARE ll float8[] := pg_temp.sll(1); n_near int; n_far int; n_lim int; t_lim bigint; b_name text; b_feat boolean; n_bd int;
        bd_name text; bd_feat boolean; n_gone int;
BEGIN
  SELECT count(*) FILTER (WHERE feature_id IN (pg_temp.sid(1), pg_temp.sid(4), pg_temp.sid(5), pg_temp.sid(6))) INTO n_near
  FROM admin.featured_in_view(ll[1] - 0.003, ll[2] - 0.003, ll[1] + 0.003, ll[2] + 0.003, 2000);
  SELECT count(*) FILTER (WHERE feature_id IN (pg_temp.sid(1), pg_temp.sid(4), pg_temp.sid(5), pg_temp.sid(6))) INTO n_far
  FROM admin.featured_in_view(121.50, 25.00, 121.51, 25.01, 2000);
  SELECT count(*), max(total) INTO n_lim, t_lim FROM admin.featured_in_view(ll[1] - 0.003, ll[2] - 0.003, ll[1] + 0.003, ll[2] + 0.003, 1);
  SELECT name, featured INTO b_name, b_feat FROM admin.landmark_brief(pg_temp.sid(1));
  SELECT count(*), max(name), bool_or(featured) INTO n_bd, bd_name, bd_feat FROM admin.landmark_brief(pg_temp.sid(2));
  SELECT count(*) INTO n_gone FROM admin.landmark_brief(pg_temp.sid(3));
  INSERT INTO t_result VALUES (134, '精選地圖模式：範圍內查得到、範圍外查不到、限制筆數仍回總數；點到的地標、建物取得名稱與是否精選，歇業的取不到',
    CASE WHEN ll IS NULL THEN NULL ELSE
      COALESCE(n_near = 4, false) AND COALESCE(n_far = 0, false) AND COALESCE(n_lim = 1, false) AND COALESCE(t_lim >= 4, false)
      AND COALESCE(b_name = '臺中冒煙搜尋測試門市', false) AND COALESCE(b_feat, false)
      AND COALESCE(n_bd = 1 AND bd_name = '冒煙搜尋測試大樓' AND NOT bd_feat, false) AND n_gone = 0 END,
    format('範圍內 %s 筆（應為 4）；遠處 %s 筆；限 1 筆得 %s 筆、總數 %s；地標：%s（精選 %s）；建物：%s 筆 %s（精選 %s）；歇業：%s 筆',
      n_near, n_far, n_lim, t_lim, b_name, b_feat, n_bd, bd_name, bd_feat, n_gone));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (134, '精選地圖模式', false, SQLERRM);
END $$;

-- 135～139. 後台第 2 階段：分類（0026、0027）。以後端身分（fgis_app）呼叫管理函式；測試分類代碼都含 ZQ，交易最後回滾。
-- 135. 合併：全部圖徵移到目的分類（主、次要都換）、舊分類淘汰、舊名稱變成目的分類的搜尋關鍵字；已淘汰的不能再合併
DO $$
DECLARE s7 bigint := pg_temp.sid(7); s8 bigint := pg_temp.sid(8); pv jsonb; e_add text; e_merge text; e_again text;
        p7 text; c8 text; st text; al text; hits text;
BEGIN
  e_add := COALESCE(pg_temp.app($q$SELECT admin.add_type('LMK.LIFE', 'ZQMERGEA', '冒煙合併來源', NULL)$q$, 'smoke.admin'), '')
        || COALESCE(pg_temp.app($q$SELECT admin.add_type('LMK.LIFE', 'ZQMERGEB', '冒煙合併目的', NULL)$q$, 'smoke.admin'), '');
  UPDATE core.feature_class SET type_code = 'LMK.LIFE.ZQMERGEA' WHERE feature_id = s7 AND is_primary;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (s8, 'LMK.LIFE.ZQMERGEA', false);
  pv := admin.merge_preview('LMK.LIFE.ZQMERGEA', 'LMK.LIFE.ZQMERGEB');
  e_merge := pg_temp.app($q$SELECT admin.merge_type('LMK.LIFE.ZQMERGEA', 'LMK.LIFE.ZQMERGEB')$q$, 'smoke.admin');
  e_again := pg_temp.app($q$SELECT admin.merge_type('LMK.LIFE.ZQMERGEA', 'LMK.LIFE.ZQMERGEB')$q$, 'smoke.admin');
  SELECT type_code INTO p7 FROM core.feature_class WHERE feature_id = s7 AND is_primary;
  SELECT string_agg(type_code || ':' || is_primary, ',' ORDER BY type_code) INTO c8 FROM core.feature_class WHERE feature_id = s8;
  SELECT state INTO st FROM core.feature_type WHERE code = 'LMK.LIFE.ZQMERGEA';
  SELECT string_agg(name, ',') INTO al FROM core.feature_type_alias WHERE type_code = 'LMK.LIFE.ZQMERGEB';
  SELECT string_agg(format('%s/%s/%s', id, match, matched_name), ',' ORDER BY id) INTO hits FROM api.search_features('冒煙合併來源', NULL, NULL, 50);
  INSERT INTO t_result VALUES (135, '分類合併：圖徵移到目的、舊分類淘汰、舊名稱搜得到；淘汰的不能再合併',
    e_add = '' AND COALESCE(pv ->> 'primary' = '1' AND pv ->> 'secondary' = '1' AND jsonb_array_length(pv -> 'problems') = 0, false)
      AND e_merge IS NULL AND COALESCE(e_again LIKE '%已淘汰%', false)
      AND COALESCE(p7 = 'LMK.LIFE.ZQMERGEB', false) AND COALESCE(c8 = 'LMK.LIFE.CONV:true,LMK.LIFE.ZQMERGEB:false', false)
      AND COALESCE(st = 'retired', false) AND COALESCE(al = '冒煙合併來源', false)
      AND COALESCE(hits = format('%s/class/冒煙合併來源,%s/class/冒煙合併來源', s7, s8), false),
    format('新增：%s；預覽 %s；合併：%s；再合併：%s；s7 主分類 %s；s8 %s；狀態 %s；舊名稱 %s；搜尋 %s',
      NULLIF(e_add, ''), pv, COALESCE(e_merge, '成功'), e_again, p7, c8, st, al, hits));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (135, '分類合併', false, SQLERRM);
END $$;

-- 第 136、172、175 項用的測試分類「不允許區塊」（0058 起設施分區停用，地標類的分類都允許區塊）
INSERT INTO core.feature_type (code, parent_code, name_zh, default_link, allowed_geom) VALUES
  ('LMK.ZQNOSITE', 'LMK', '冒煙不允許區塊', 'none', '{anchor,entrance}');

-- 136. 拆分：整理中的分類編輯頁不能選、不能新設給圖徵（原本就有的照常存檔）；分批移轉，移空後自動淘汰；
--      目的分類不允許圖徵現有的形狀時擋下（第 10 筆商場暫時加一個區塊面，測試分類「不允許區塊」只允許點與出入口（0058 起；原本是設施分區）；
--      0055 起第 10 筆只坐落於、沒有面，所以這裡自己加，測完用子交易退回，第 137 項才不受影響）
DO $$
DECLARE s7 bigint := pg_temp.sid(7); s8 bigint := pg_temp.sid(8); s1 bigint := pg_temp.sid(1); s10 bigint := pg_temp.sid(10);
        e_split text; sel text; e_new text; e_keep text; m1 record; m2 record; st text; e_geom text; cnt int; gs bigint;
BEGIN
  PERFORM pg_temp.app($q$SELECT admin.add_type('LMK.LIFE', 'ZQSPLITC', '冒煙拆分目的', NULL)$q$, 'smoke.admin');
  e_split := pg_temp.app($q$SELECT admin.start_split('LMK.LIFE.ZQMERGEB')$q$, 'smoke.admin');
  SELECT x ->> 'selectable' INTO sel FROM jsonb_array_elements(edit.options() -> 'types') x WHERE x ->> 'code' = 'LMK.LIFE.ZQMERGEB';
  -- 新設給別的圖徵：擋；s7 原本就是它：照常存
  BEGIN
    PERFORM edit.set_classes_main(s1, 'LMK', '地標', 'LMK.LIFE.ZQMERGEB', NULL);   -- 0083 起（edit.set_classes 拿掉）
  EXCEPTION WHEN OTHERS THEN e_new := SQLERRM;
  END;
  BEGIN
    PERFORM edit.set_classes_main(s7, 'LMK', '地標', 'LMK.LIFE.ZQMERGEB', NULL);
  EXCEPTION WHEN OTHERS THEN e_keep := SQLERRM;
  END;
  SELECT * INTO m1 FROM admin.move_features('LMK.LIFE.ZQMERGEB', 'LMK.LIFE.ZQSPLITC', ARRAY[s7]);
  SELECT * INTO m2 FROM admin.move_features('LMK.LIFE.ZQMERGEB', 'LMK.LIFE.ZQSPLITC', ARRAY[s8]);
  SELECT state INTO st FROM core.feature_type WHERE code = 'LMK.LIFE.ZQMERGEB';
  BEGIN
    INSERT INTO core.geom (geom, method_code)
    VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(217700, 2669900), 3826), 30, 'quad_segs=1')), 'osm') RETURNING id INTO gs;
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (s10, gs, 'site');
    e_geom := pg_temp.app(format($q$SELECT admin.move_features('LMK.LIFE.HYPER', 'LMK.ZQNOSITE', ARRAY[%s::bigint])$q$, s10), 'smoke.admin');
    SELECT count(*) INTO cnt FROM core.feature_class WHERE feature_id = s10 AND type_code = 'LMK.LIFE.HYPER' AND is_primary;
    RAISE EXCEPTION 'smoke_136_rollback';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'smoke_136_rollback' THEN RAISE; END IF;
  END;
  INSERT INTO t_result VALUES (136, '分類拆分：整理中不能選、不能新設；分批移轉、移空自動淘汰；目的不允許形狀時擋下',
    e_split IS NULL AND COALESCE(sel = 'false', false) AND COALESCE(e_new LIKE '%正在整理%', false) AND e_keep IS NULL
      AND COALESCE(m1.moved = 1 AND m1.remaining = 1 AND NOT m1.retired, false)
      AND COALESCE(m2.moved = 1 AND m2.remaining = 0 AND m2.retired, false) AND COALESCE(st = 'retired', false)
      -- 要是移轉前的檢查擋下的（列出是哪幾筆），不是提交時的完整性檢查（訊息也有「不允許」，2026-10-13 改壞 reclass_no_geom_check 時照樣 PASS）
      AND COALESCE(e_geom LIKE '%目的分類不允許這些圖徵現有的形狀%', false) AND cnt = 1,
    format('開始拆分：%s；可選 %s；新設：%s；原本就有：%s；第一批 %s；第二批 %s；狀態 %s；形狀不合：%s',
      COALESCE(e_split, '成功'), sel, COALESCE(e_new, '（沒擋）'), COALESCE(e_keep, '成功'), m1, m2, st, COALESCE(e_geom, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (136, '分類拆分', false, SQLERRM);
END $$;

-- 137. 不在地圖上顯示：地標點不畫；坐落於的建物照常在建物圖層（0055 起沒有範圍面）；下層一起不顯示；改回就回來
DO $$
DECLARE s7 bigint := pg_temp.sid(7); s9 bigint := pg_temp.sid(9); s10 bigint := pg_temp.sid(10);
        b0 boolean; a0 boolean; p0 boolean; p1 boolean; a1 boolean; b1 boolean; child boolean; p2 boolean; e text;
BEGIN
  -- 下層要是真的分類（不存在的代碼不算不顯示；0028 起）
  PERFORM pg_temp.app($q$SELECT admin.add_type('LMK.LIFE.ZQSPLITC', 'ZQKID', '冒煙子類', NULL)$q$, 'smoke.admin');
  b0 := EXISTS (SELECT 1 FROM pub.building WHERE id = s9);
  a0 := EXISTS (SELECT 1 FROM pub.landmark_area WHERE id = s10);
  p0 := EXISTS (SELECT 1 FROM pub.landmark_point WHERE id = s7);
  e := COALESCE(pg_temp.app($q$SELECT admin.set_type_hidden('LMK.LIFE.HYPER', true)$q$, 'smoke.admin'), '')
    || COALESCE(pg_temp.app($q$SELECT admin.set_type_hidden('LMK.LIFE.ZQSPLITC', true)$q$, 'smoke.admin'), '');
  p1 := EXISTS (SELECT 1 FROM pub.landmark_point WHERE id = s7);
  a1 := EXISTS (SELECT 1 FROM pub.landmark_area WHERE id = s10);
  b1 := EXISTS (SELECT 1 FROM pub.building WHERE id = s9);
  child := pub.type_hidden('LMK.LIFE.ZQSPLITC.ZQKID');
  e := e || COALESCE(pg_temp.app($q$SELECT admin.set_type_hidden('LMK.LIFE.ZQSPLITC', false)$q$, 'smoke.admin'), '');
  p2 := EXISTS (SELECT 1 FROM pub.landmark_point WHERE id = s7);
  -- 真實的分類改回來，後面的項目不受影響（整個交易最後也會回滾）
  UPDATE core.feature_type SET map_hidden = false WHERE code = 'LMK.LIFE.HYPER';
  INSERT INTO t_result VALUES (137, '不在地圖上顯示：點不畫、建物照常、沒有範圍面；下層一起；改回就回來',
    e = '' AND COALESCE(b0 AND NOT a0 AND p0, false) AND COALESCE(NOT p1 AND NOT a1 AND b1 AND child AND p2, false),
    format('之前：建物 %s、範圍 %s、點 %s；不顯示：點 %s、範圍 %s、建物 %s、下層 %s；改回：點 %s；錯誤：%s',
      b0, a0, p0, p1, a1, b1, child, p2, NULLIF(e, '')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (137, '不在地圖上顯示', false, SQLERRM);
END $$;

-- 138. 顯示設定：自己設定後地圖的出現級跟著變、影響筆數算得到；拿掉回到沿用上層；本來就沿用的、最上層的不能拿掉
DO $$
DECLARE s7 bigint := pg_temp.sid(7); z0 smallint; z1 smallint; z2 smallint; imp bigint; e_set text; e_reset text; e_again text; e_root text;
        top text;
BEGIN
  -- 最上面一層有自己點設定的分類（代碼最短的）：它沒有上層可以沿用
  SELECT type_code INTO top FROM core.feature_type_display
  WHERE role = 'anchor' AND (type_code = 'LMK' OR type_code LIKE 'LMK.%') ORDER BY length(type_code), type_code LIMIT 1;
  SELECT min_zoom INTO z0 FROM pub.landmark_point WHERE id = s7;
  e_set := pg_temp.app($q$SELECT admin.set_type_display('LMK.LIFE.ZQSPLITC', 'anchor', 12::smallint, 24::smallint, 13::smallint, 50::smallint)$q$, 'smoke.admin');
  SELECT min_zoom INTO z1 FROM pub.landmark_point WHERE id = s7;
  imp := admin.display_impact('LMK.LIFE.ZQSPLITC', 'anchor');
  e_reset := pg_temp.app($q$SELECT admin.reset_type_display('LMK.LIFE.ZQSPLITC', 'anchor')$q$, 'smoke.admin');
  SELECT min_zoom INTO z2 FROM pub.landmark_point WHERE id = s7;
  e_again := pg_temp.app($q$SELECT admin.reset_type_display('LMK.LIFE.ZQSPLITC', 'anchor')$q$, 'smoke.admin');
  e_root := pg_temp.app(format($q$SELECT admin.reset_type_display(%L, 'anchor')$q$, top), 'smoke.admin');
  INSERT INTO t_result VALUES (138, '分類顯示設定：自己設定生效、影響筆數；拿掉回到沿用；沿用中與最上層不能拿掉',
    CASE WHEN z0 IS NULL OR z0 = 12 THEN NULL ELSE
      e_set IS NULL AND z1 = 12 AND COALESCE(imp >= 1, false) AND e_reset IS NULL AND z2 = z0
      AND COALESCE(e_again LIKE '%本來就沿用%', false) AND COALESCE(e_root LIKE '%不能拿掉%', false) END,
    format('出現級 %s → %s → %s；影響 %s 筆；設定：%s；拿掉：%s；再拿掉：%s；最上層（%s）：%s',
      z0, z1, z2, imp, COALESCE(e_set, '成功'), COALESCE(e_reset, '成功'), COALESCE(e_again, '（沒擋）'), top, COALESCE(e_root, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (138, '分類顯示設定', false, SQLERRM);
END $$;

-- 139. 刪除建錯的分類：有圖徵在用的不能刪（說明原因）；沒有人用的可以刪
DO $$
DECLARE e_used text; e_ok text; gone boolean;
BEGIN
  e_used := pg_temp.app($q$SELECT admin.delete_type('LMK.LIFE.ZQSPLITC')$q$, 'smoke.admin');
  PERFORM pg_temp.app($q$SELECT admin.add_type('LMK.LIFE', 'ZQTYPO', '冒煙打錯的分類', NULL)$q$, 'smoke.admin');
  e_ok := pg_temp.app($q$SELECT admin.delete_type('LMK.LIFE.ZQTYPO')$q$, 'smoke.admin');
  gone := NOT EXISTS (SELECT 1 FROM core.feature_type WHERE code = 'LMK.LIFE.ZQTYPO');
  INSERT INTO t_result VALUES (139, '刪除分類：有圖徵在用的擋下並說明；沒人用的可以刪',
    COALESCE(e_used LIKE '%還有圖徵在用%', false) AND e_ok IS NULL AND gone,
    format('在用的：%s；沒人用的：%s（已刪 %s）', COALESCE(e_used, '（沒擋）'), COALESCE(e_ok, '成功'), gone));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (139, '刪除分類', false, SQLERRM);
END $$;

-- 140～142. 後台第 3 階段：樣式（0030）
-- 140. 樣式內容的檢查：既有的都通過；壞的（顏色格式、不認得的欄位、少了必要欄位、圖示、字級、空物件）直接寫入也被擋；
--      前端讀的樣式表含全部樣式，版本標記隨內容改變
DO $$
DECLARE n_bad_existing int; rejected int := 0; bad jsonb; samples jsonb[] := ARRAY[
    jsonb_build_object('k', 'fill', 's', '{"fill": "red"}'::jsonb),
    jsonb_build_object('k', 'fill', 's', '{"fill": "#aabbcc", "opacity": 0.5}'::jsonb),
    jsonb_build_object('k', 'fill', 's', '{"stroke": "#aabbcc"}'::jsonb),
    jsonb_build_object('k', 'fill', 's', '{}'::jsonb),
    jsonb_build_object('k', 'fill', 's', '{"fill": "#aabbcc", "strokeWidth": 11}'::jsonb),
    jsonb_build_object('k', 'symbol', 's', '{"icon": "cross", "color": "#aabbcc"}'::jsonb),
    jsonb_build_object('k', 'symbol', 's', '{"icon": "dot", "color": "#aabbcc", "text": {"color": "#000000", "size": 30}}'::jsonb),
    jsonb_build_object('k', 'symbol', 's', '{"icon": "dot", "color": "#aabbcc", "text": {"halo": "#ffffff"}}'::jsonb)
  ];
  x jsonb; i int := 0; n_styles int; e0 text; e1 text; e2 text;
BEGIN
  SELECT count(*) INTO n_bad_existing FROM core.map_style WHERE NOT core.map_style_valid(kind, style);
  FOREACH x IN ARRAY samples LOOP
    i := i + 1;
    BEGIN
      INSERT INTO core.map_style (style_key, kind, style) VALUES ('zq.smoke.bad' || i, x ->> 'k', x -> 's');
    EXCEPTION WHEN check_violation THEN rejected := rejected + 1;
    END;
  END LOOP;
  SELECT (SELECT count(*) FROM jsonb_object_keys(styles)), etag INTO n_styles, e0 FROM api.map_style();
  UPDATE core.map_style SET style = jsonb_set(style, '{fill}', '"#123456"') WHERE style_key = 'bld.default';
  SELECT etag INTO e1 FROM api.map_style();
  SELECT etag INTO e2 FROM api.map_style();
  INSERT INTO t_result VALUES (140, '樣式檢查：既有的通過、壞的直接寫入也被擋；樣式表含全部、版本標記隨內容變',
    n_bad_existing = 0 AND rejected = array_length(samples, 1) AND n_styles = (SELECT count(*) FROM core.map_style)
      AND COALESCE(e0 ~ '^[0-9a-f]{32}$', false) AND COALESCE(e0 <> e1, false) AND COALESCE(e1 = e2, false),
    format('既有不合格 %s 個；壞樣式擋下 %s／%s；樣式表 %s 個；版本標記 %s → %s（再讀 %s）',
      n_bad_existing, rejected, array_length(samples, 1), n_styles, left(e0, 8), left(e1, 8), left(e2, 8)));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (140, '樣式檢查', false, SQLERRM);
END $$;

-- 141. 後台改樣式（以後端身分）：改了版本加一、異動紀錄記下管理者；壞內容擋下並說明；新增、重複新增擋；
--      刪除沒人用的可以，有分類在用的擋下並說明
DO $$
DECLARE v0 int; v1 int; n_log int; e_ok text; e_bad text; e_add text; e_dup text; e_del text; e_used text;
BEGIN
  SELECT version INTO v0 FROM core.map_style WHERE style_key = 'lmk.point.default';
  e_ok := pg_temp.app($q$SELECT admin.set_style('lmk.point.default', '{"icon": "dot", "color": "#334455", "text": {"color": "#000000", "halo": "#ffffff", "size": 12}}'::jsonb)$q$, 'smoke.admin');
  SELECT version INTO v1 FROM core.map_style WHERE style_key = 'lmk.point.default';
  SELECT count(*) INTO n_log FROM core.change_log WHERE table_name = 'core.map_style' AND changed_by = 'smoke.admin';
  e_bad := pg_temp.app($q$SELECT admin.set_style('lmk.point.default', '{"icon": "dot", "color": "blue"}'::jsonb)$q$, 'smoke.admin');
  e_add := pg_temp.app($q$SELECT admin.add_style('zq.smoke.new', 'symbol', '{"icon": "star", "color": "#aa0000"}'::jsonb)$q$, 'smoke.admin');
  e_dup := pg_temp.app($q$SELECT admin.add_style('zq.smoke.new', 'symbol', '{"icon": "star", "color": "#aa0000"}'::jsonb)$q$, 'smoke.admin');
  e_del := pg_temp.app($q$SELECT admin.delete_style('zq.smoke.new')$q$, 'smoke.admin');
  e_used := pg_temp.app($q$SELECT admin.delete_style('lmk.point.default')$q$, 'smoke.admin');
  INSERT INTO t_result VALUES (141, '後台樣式：改了版本加一並記管理者；壞內容、重複、刪有人用的都擋下並說明',
    e_ok IS NULL AND v1 = v0 + 1 AND n_log >= 1 AND COALESCE(e_bad LIKE '%樣式內容不正確%', false)
      AND e_add IS NULL AND COALESCE(e_dup LIKE '%已經有了%', false) AND e_del IS NULL
      AND COALESCE(e_used LIKE '%還有分類在用%', false),
    format('改：%s（版本 %s → %s、紀錄 %s 筆）；壞：%s；新增：%s；重複：%s；刪沒人用的：%s；刪有人用的：%s',
      COALESCE(e_ok, '成功'), v0, v1, n_log, COALESCE(e_bad, '（沒擋）'), COALESCE(e_add, '成功'),
      COALESCE(e_dup, '（沒擋）'), COALESCE(e_del, '成功'), COALESCE(e_used, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (141, '後台樣式', false, SQLERRM);
END $$;

-- 142. 分類選樣式：選了地圖上的 style_key 跟著變；種類不合（點選了面的樣式）擋下
DO $$
DECLARE s7 bigint := pg_temp.sid(7); k0 text; k1 text; e_ok text; e_kind text;
BEGIN
  SELECT style_key INTO k0 FROM pub.landmark_point WHERE id = s7;
  e_ok := pg_temp.app($q$SELECT admin.set_type_style('LMK.LIFE.ZQSPLITC', 'anchor', 'lmk.point.major')$q$, 'smoke.admin');
  SELECT style_key INTO k1 FROM pub.landmark_point WHERE id = s7;
  e_kind := pg_temp.app($q$SELECT admin.set_type_style('LMK.LIFE.ZQSPLITC', 'anchor', 'bld.default')$q$, 'smoke.admin');
  INSERT INTO t_result VALUES (142, '分類選樣式：地圖的 style_key 跟著變；種類不合擋下',
    CASE WHEN k0 IS NULL OR k0 = 'lmk.point.major' THEN NULL ELSE
      e_ok IS NULL AND COALESCE(k1 = 'lmk.point.major', false) AND COALESCE(e_kind LIKE '%種類不合%', false) END,
    format('style_key %s → %s；選：%s；種類不合：%s', k0, k1, COALESCE(e_ok, '成功'), COALESCE(e_kind, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (142, '分類選樣式', false, SQLERRM);
END $$;

-- 143. 分類樹的規則（0031）：代碼第一段要是所屬主要分類、不能循環、代碼不可修改
DO $$
DECLARE e_main text; e_cycle text; e_code text;
BEGIN
  BEGIN
    INSERT INTO core.feature_type (code, parent_code, name_zh) VALUES ('LMK.ZQTREEX', 'STR.BLD', '測試-跨主要分類');
  EXCEPTION WHEN OTHERS THEN e_main := SQLERRM; END;
  BEGIN
    UPDATE core.feature_type SET parent_code = 'LMK.LIFE.CONV' WHERE code = 'LMK.LIFE';
  EXCEPTION WHEN OTHERS THEN e_cycle := SQLERRM; END;
  BEGIN
    UPDATE core.feature_type SET code = 'LMK.LIFE.ZQCONV' WHERE code = 'LMK.LIFE.CONV';
  EXCEPTION WHEN OTHERS THEN e_code := SQLERRM; END;
  INSERT INTO t_result VALUES (143, '分類樹：跨主要分類、循環、改代碼都擋下',
    COALESCE(e_main LIKE '%第一段%', false) AND COALESCE(e_cycle LIKE '%自己的下層%', false) AND COALESCE(e_code LIKE '%不可修改%', false),
    format('跨主要分類：%s；循環：%s；改代碼：%s', COALESCE(e_main, '（沒擋）'), COALESCE(e_cycle, '（沒擋）'), COALESCE(e_code, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (143, '分類樹的規則', false, SQLERRM);
END $$;

-- 144. 上下層依分類樹、不看代碼前綴（0031）：代碼在「生活機能」底下的細類掛到別的上層，
--      不顯示的繼承、顯示設定的沿用、祖先表都跟著它真正的上層；改上層後立刻更新
DO $$
DECLARE a1 boolean; h1 boolean; h2 boolean; d2 text; a2 boolean;
BEGIN
  INSERT INTO core.feature_type (code, parent_code, name_zh) VALUES ('LMK.ZQTREEP', 'LMK.LIFE', '測試-上層');
  INSERT INTO core.feature_type (code, parent_code, name_zh) VALUES ('LMK.LIFE.ZQTREEC', 'LMK.ZQTREEP', '測試-下層');
  a1 := EXISTS (SELECT 1 FROM core.type_ancestor WHERE type_code = 'LMK.LIFE.ZQTREEC' AND ancestor = 'LMK.ZQTREEP' AND depth = 1);
  UPDATE core.feature_type SET map_hidden = true WHERE code = 'LMK.ZQTREEP';
  SELECT hidden_eff INTO h1 FROM core.feature_type WHERE code = 'LMK.LIFE.ZQTREEC';
  UPDATE core.feature_type SET parent_code = 'LMK.GOV' WHERE code = 'LMK.LIFE.ZQTREEC';
  SELECT hidden_eff INTO h2 FROM core.feature_type WHERE code = 'LMK.LIFE.ZQTREEC';
  SELECT defined_at INTO d2 FROM core.v_type_display_resolved WHERE type_code = 'LMK.LIFE.ZQTREEC' AND role = 'anchor';
  a2 := NOT EXISTS (SELECT 1 FROM core.type_ancestor WHERE type_code = 'LMK.LIFE.ZQTREEC' AND ancestor IN ('LMK.ZQTREEP', 'LMK.LIFE'));
  INSERT INTO t_result VALUES (144, '上下層依分類樹：祖先表、不顯示的繼承、顯示設定的沿用跟著真正的上層',
    COALESCE(a1 AND h1 AND NOT h2 AND d2 = 'LMK.GOV' AND a2, false),
    format('祖先表 %s、上層不顯示時下層 %s、改掛政府機關後 %s、沿用 %s、舊上層已移除 %s', a1, h1, h2, d2, a2));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (144, '上下層依分類樹', false, SQLERRM);
END $$;

-- 145. 交通中心線（0032）：線幾何與中心線角色存得進去；pub.transport_line 有它、樣式與比例尺沿用「交通」；
--      圖磚在出現級以上有內容、以下回空；分類設為不在地圖上顯示時從 view 消失。
--      測試道路放在沒有資料的地方（TWD97 151000, 2450100；第 77 項同一處）：交通、水系匯入後（2026-10-17）
--      原本的位置（臺中車站一帶）z12 就有真實道路，「以下回空」不成立、z13 有內容也不是這條測試道路造成的
DO $$
DECLARE g bigint; f bigint; n1 int; n2 int; sk text; mz int; lz int; z13 int; z12 int; px float8; py float8;
BEGIN
  PERFORM set_config('fgis.source', 'test:smoke', true);
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('LINESTRING(151000 2450100,151250 2450100)', 3826)), 'osm') RETURNING id INTO g;
  INSERT INTO core.feature (name) VALUES ('測試-Claude-道路') RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'TRN.9420600', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'centerline');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT count(*), max(style_key), max(min_zoom), max(label_min_zoom) INTO n1, sk, mz, lz FROM pub.transport_line WHERE id = f;
  SELECT ST_X(p), ST_Y(p) INTO px, py FROM (SELECT ST_Transform(ST_GeomFromText('POINT(151125 2450100)', 3826), 3857) AS p) s;
  SET LOCAL ROLE martin_ro;
  z13 := COALESCE(length(pub.tile_transport_line(13, floor((px + 20037508.342789244) / (40075016.68557849 / 8192))::int,
                                                     floor((20037508.342789244 - py) / (40075016.68557849 / 8192))::int)), 0);
  z12 := COALESCE(length(pub.tile_transport_line(12, floor((px + 20037508.342789244) / (40075016.68557849 / 4096))::int,
                                                     floor((20037508.342789244 - py) / (40075016.68557849 / 4096))::int)), 0);
  RESET ROLE;
  UPDATE core.feature_type SET map_hidden = true WHERE code = 'TRN.9420600';
  SELECT count(*) INTO n2 FROM pub.transport_line WHERE id = f;
  UPDATE core.feature_type SET map_hidden = false WHERE code = 'TRN.9420600';
  INSERT INTO t_result VALUES (145, '交通中心線：存得進去、view 有它、圖磚依出現級、不顯示的分類排除',
    -- 0049 起中心線改用虛線樣式 trn.center（原本的實線 trn.road 給單線用）
    COALESCE(n1 = 1 AND sk = CASE WHEN to_regclass('pub.water_single') IS NULL THEN 'trn.road' ELSE 'trn.center' END
             AND mz = 13 AND lz = 15 AND z13 > 0 AND z12 = 0 AND n2 = 0, false),
    format('view %s 筆（樣式 %s、出現級 %s、名稱級 %s）；z13 %s bytes、z12 %s bytes；不顯示時 %s 筆', n1, sk, mz, lz, z13, z12, n2));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (145, '交通中心線', false, SQLERRM);
END $$;

-- 146. 路線（0032；0060 起停用；0085 起成員轉成 Group，決策紀錄第 36 條）：路線成員表、路線形狀的 view 都拿掉了；
--      實際資料的公路路線（國道1號、台74線）底下有 Group 的路段（0085 由路線成員轉來，src＝seed:0085），每條路線至少一段。
--      0085 之前驗的是「成員只能讀」（0060），那段觸發器跟著表拿掉；0085 還沒套用時記為無法驗證
DO $$
DECLARE n_route int; n_empty int; n_conv int; gone boolean;
BEGIN
  IF to_regclass('core.route_member') IS NOT NULL THEN
    INSERT INTO t_result VALUES (146, '公路路線轉成 Group', NULL, '0085 還沒套用');
    RETURN;
  END IF;
  gone := to_regclass('core.v_route_geom') IS NULL AND to_regprocedure('core.trg_route_member_frozen()') IS NULL
          AND to_regprocedure('core.trg_route_member_check()') IS NULL;
  SELECT count(*), count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM core.feature_relation r
                                                      WHERE r.to_feature = vf.id AND r.rel_type = 'grouped_in' AND r.valid_to IS NULL))
  INTO n_route, n_empty
  FROM core.v_visible_feature vf WHERE vf.primary_type = 'TRN.ROUTE.HIGHWAY';
  SELECT count(*) INTO n_conv FROM core.feature_relation WHERE rel_type = 'grouped_in' AND src = 'seed:0085' AND valid_to IS NULL;
  INSERT INTO t_result VALUES (146, '公路路線轉成 Group：路線成員表與路線形狀的 view 拿掉；每條公路路線底下都有 Group 的路段',
    COALESCE(gone AND n_route > 0 AND n_empty = 0 AND n_conv > 0, false),
    format('舊物件都拿掉 %s；公路路線 %s 條、沒有路段的 %s 條；0085 轉來的 Group %s 筆', gone, n_route, n_empty, n_conv));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (146, '公路路線轉成 Group', false, SQLERRM);
END $$;

-- 147. 房屋型態是分類（0033）：選型態＝主分類換成細類，對外的 house_type 由分類對照回代碼、屬性不存；
--      改回不明＝回到「建物」；建物以外的分類擋（0080 起房屋型態代碼拿掉、編輯只用分類樹，經 edit.feature）
DO $$
DECLARE b bigint; c1 text; h1 text; a1 boolean; c2 text; h2 text; e_bad text;
BEGIN
  b := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙房屋型態', 'STR.BLD.HIGHRISE', 'footprint', pg_temp.buf(%s, 8, 'quad_segs=1'))$q$,
    pg_temp.pt(218950, 2670350)));
  IF b IS NULL THEN
    INSERT INTO t_result VALUES (147, '房屋型態是分類', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  SELECT type_code INTO c1 FROM core.feature_class WHERE feature_id = b AND is_primary;
  SELECT house_type INTO h1 FROM pub.building WHERE id = b;
  SELECT attrs ? 'house_type' INTO a1 FROM core.feature WHERE id = b;
  PERFORM pg_temp.app(format($q$UPDATE edit.feature SET type_code = 'STR.BLD', base_version = %s WHERE id = %s$q$, pg_temp.ver(b), b));
  SELECT type_code INTO c2 FROM core.feature_class WHERE feature_id = b AND is_primary;
  SELECT house_type INTO h2 FROM pub.building WHERE id = b;
  e_bad := pg_temp.app(format($q$UPDATE edit.feature SET type_code = 'LMK.LIFE.CONV', base_version = %s WHERE id = %s$q$, pg_temp.ver(b), b));
  INSERT INTO t_result VALUES (147, '房屋型態是分類：細類是主分類、house_type 由分類對照、改回不明回到建物、建物以外的分類擋',
    COALESCE(c1 = 'STR.BLD.HIGHRISE' AND h1 = '6' AND NOT a1 AND c2 = 'STR.BLD' AND h2 IS NULL AND e_bad LIKE '%主分類只能在%', false),   -- 同第 203 項：只比「主分類」會被完整性檢查的訊息蒙對
    format('分類 %s、house_type %s、屬性有 house_type：%s；改回不明 %s（%s）；建物以外：%s', c1, h1, a1, c2, COALESCE(h2, '—'), COALESCE(left(e_bad, 40), '（沒擋）')));
END $$;

-- 148. 跨主要分類的分類要有幾何代表（規則 A，0054；決策紀錄第 22 條 2026-10-27 補充。0033～0053 是 cross_main_rank 的例外清單）：
--      建物加地標的機能分類（量販店）、沒有用在任何面或點上 → 擋；古蹟也一樣（0033～0053 可以、另畫一個點）；
--      古蹟設成建物面的次要分類 → 可以，地圖上不另畫點；設成主點的分類 → 可以，以古蹟出現在地標點
DO $$
DECLARE b bigint := current_setting('t.b')::bigint; gb bigint := current_setting('t.gb')::bigint;
  e_func text; e_her text; e_face text; e_anchor text; n_face int; tc text; ga bigint;
BEGIN
  BEGIN
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (b, 'LMK.LIFE.HYPER', false);
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
  EXCEPTION WHEN OTHERS THEN e_func := SQLERRM; END;
  BEGIN
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (b, 'LMK.PUB.HERITAGE', false);
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
  EXCEPTION WHEN OTHERS THEN e_her := SQLERRM; END;
  BEGIN
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (b, 'LMK.PUB.HERITAGE', false);
    INSERT INTO core.feature_geom_class (feature_id, geom_id, type_code) VALUES (b, gb, 'LMK.PUB.HERITAGE');
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
    SELECT count(*) INTO n_face FROM pub.landmark_point WHERE id = b;
  EXCEPTION WHEN OTHERS THEN e_face := SQLERRM; END;
  BEGIN
    DELETE FROM core.feature_geom_class WHERE feature_id = b AND type_code = 'LMK.PUB.HERITAGE';
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (b, 'LMK.PUB.HERITAGE', false)
    ON CONFLICT (feature_id, type_code) DO NOTHING;
    INSERT INTO core.geom (geom) SELECT rep_point FROM core.feature WHERE id = b RETURNING id INTO ga;
    INSERT INTO core.feature_geom (feature_id, geom_id, role, type_code) VALUES (b, ga, 'anchor', 'LMK.PUB.HERITAGE');
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
    SELECT type_code INTO tc FROM pub.landmark_point WHERE id = b;
  EXCEPTION WHEN OTHERS THEN e_anchor := SQLERRM; END;
  DELETE FROM core.feature_geom WHERE feature_id = b AND role = 'anchor';
  DELETE FROM core.feature_geom_class WHERE feature_id = b;
  DELETE FROM core.feature_class WHERE feature_id = b AND type_code IN ('LMK.PUB.HERITAGE', 'LMK.LIFE.HYPER') AND NOT is_primary;
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  INSERT INTO t_result VALUES (148, '規則 A：建物加量販店、古蹟沒有幾何代表都擋；古蹟掛在建物面上可以且不另畫點；掛在主點上以古蹟出現',
    COALESCE(e_func LIKE '%另建地標%' AND e_her LIKE '%另建地標%' AND e_face IS NULL AND n_face = 0
             AND e_anchor IS NULL AND tc = 'LMK.PUB.HERITAGE', false),
    format('加量販店：%s；加古蹟：%s；古蹟掛在面上：%s（地標點 %s 個）；古蹟掛在主點：%s（地標點分類 %s）',
           COALESCE(left(e_func, 30), '（沒擋）'), COALESCE(left(e_her, 30), '（沒擋）'), COALESCE(e_face, '可以'), n_face,
           COALESCE(e_anchor, '可以'), tc));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (148, '規則 A', false, SQLERRM);
END $$;

-- 149. 後台移轉的筆數上限（0033）：超過 admin.reclass_max 擋下並說明，不移動任何一筆
DO $$
DECLARE e text; n_after bigint;
BEGIN
  INSERT INTO core.feature_type (code, parent_code, name_zh) VALUES ('LMK.LIFE.ZQBIGA', 'LMK.LIFE', '測試-大量甲'), ('LMK.LIFE.ZQBIGB', 'LMK.LIFE', '測試-大量乙');
  WITH f AS (INSERT INTO core.feature (name) SELECT '測試-大量-' || g FROM generate_series(1, 101) g RETURNING id)
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) SELECT id, 'LMK.LIFE.ZQBIGA', true FROM f;
  UPDATE core.app_setting SET value = 100 WHERE key = 'admin.reclass_max';
  e := pg_temp.app($q$SELECT admin.merge_type('LMK.LIFE.ZQBIGA', 'LMK.LIFE.ZQBIGB')$q$, 'smoke.admin');
  SELECT count(*) INTO n_after FROM core.feature_class WHERE type_code = 'LMK.LIFE.ZQBIGA';
  INSERT INTO t_result VALUES (149, '後台移轉超過筆數上限擋下、一筆都沒動',
    COALESCE(e LIKE '%超過上限%' AND n_after = 101, false), format('合併 101 筆（上限 100）：%s；來源剩 %s 筆', COALESCE(e, '（沒擋）'), n_after));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (149, '後台移轉的筆數上限', false, SQLERRM);
END $$;

-- 150. 房屋細類的三個保護（0035，0033 的審查修正 2026-10-17）：
--      設「不在地圖上顯示」的房屋細類，建物不出現在 pub.building；房屋型態對照一對一（後台合併兩個細類會被擋，
--      否則 pub.building 同一個 id 出現兩列）；編輯頁不能選整理中的細類（0080 起經 edit.feature）
DO $$
DECLARE b bigint; in0 boolean; in1 boolean; e_map text; e_state text;
BEGIN
  b := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙房屋細類', 'STR.BLD.HIGHRISE', 'footprint', pg_temp.buf(%s, 8, 'quad_segs=1'))$q$,
    pg_temp.pt(218990, 2670390)));
  IF b IS NULL THEN
    INSERT INTO t_result VALUES (150, '房屋細類的保護', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  in0 := EXISTS (SELECT 1 FROM pub.building WHERE id = b);
  UPDATE core.feature_type SET map_hidden = true WHERE code = 'STR.BLD.HIGHRISE';
  in1 := EXISTS (SELECT 1 FROM pub.building WHERE id = b);
  UPDATE core.feature_type SET map_hidden = false WHERE code = 'STR.BLD.HIGHRISE';
  BEGIN
    UPDATE core.feature_type_mapping SET feature_type_code = 'STR.BLD.DUPLEX' WHERE scheme_code = 'TC_BLD_B1B' AND external_code = '1';
  EXCEPTION WHEN OTHERS THEN e_map := SQLERRM; END;
  UPDATE core.feature_type SET state = 'sorting' WHERE code = 'STR.BLD.APT';
  e_state := pg_temp.app(format($q$UPDATE edit.feature SET type_code = 'STR.BLD.APT', base_version = %s WHERE id = %s$q$, pg_temp.ver(b), b));
  UPDATE core.feature_type SET state = 'active' WHERE code = 'STR.BLD.APT';
  INSERT INTO t_result VALUES (150, '房屋細類：不顯示的不出現在建物圖層、型態對照一對一、整理中的不能選',
    COALESCE(in0 AND NOT in1 AND e_map LIKE '%feature_type_mapping_b1b_type_uq%' AND e_state LIKE '%正在整理%', false),
    format('不顯示前 %s、後 %s；對照改成二對一：%s；選整理中的細類：%s', in0, in1, COALESCE(e_map, '（沒擋）'), COALESCE(e_state, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (150, '房屋細類的保護', false, SQLERRM);
END $$;

-- 151. 搜尋函式的規劃設定（0036、0037）：jit = off（分類相符那一段的估計成本超過 jit_above_cost，每次先 JIT 編譯約 260 ms）、
--      random_page_cost = 1.1（搭配 0037 的顯示設定表改走主鍵查詢；地標 1.30 → 0.81 s）。
--      CREATE OR REPLACE FUNCTION 會整組取代 SET 子句，改寫搜尋函式時漏帶就會無聲變慢，所以查目錄
INSERT INTO t_result
SELECT 151, '搜尋函式 api.search_features 設了 jit = off、random_page_cost = 1.1',
       COALESCE('jit=off' = ANY (p.proconfig) AND 'random_page_cost=1.1' = ANY (p.proconfig), false),
       COALESCE(array_to_string(p.proconfig, '、'), '（沒有函式層級的設定）')
FROM pg_proc p WHERE p.oid = 'api.search_features(text, double precision, double precision, integer)'::regprocedure;

-- 152. 解析後的顯示設定（0037）：core.type_display_eff 與即時計算（0005 的遞迴定義）完全相同；
--      新增分類沿用上層、替它加自己的顯示設定後立刻改用自己的（同一交易內，不必等）
DO $$
DECLARE n_diff bigint; d1 text; d2 text; z2 smallint;
BEGIN
  INSERT INTO core.feature_type (code, parent_code, name_zh) VALUES ('LMK.ZQDISP', 'LMK', '測試-顯示設定');
  SELECT defined_at INTO d1 FROM core.v_type_display_resolved WHERE type_code = 'LMK.ZQDISP' AND role = 'anchor';
  INSERT INTO core.feature_type_display (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key, rules)
  SELECT 'LMK.ZQDISP', role, tile_layer, 18, max_zoom, sort_key, z_order, label_min_zoom, label_field, style_key, rules
  FROM core.feature_type_display WHERE type_code = 'LMK' AND role = 'anchor';
  SELECT defined_at, min_zoom INTO d2, z2 FROM core.v_type_display_resolved WHERE type_code = 'LMK.ZQDISP' AND role = 'anchor';
  WITH RECURSIVE anc AS (
    SELECT code AS type_code, code AS ancestor, 0 AS depth FROM core.feature_type
    UNION ALL
    SELECT anc.type_code, t.parent_code, anc.depth + 1
    FROM anc JOIN core.feature_type t ON t.code = anc.ancestor
    WHERE t.parent_code IS NOT NULL
  ), live AS (
    SELECT DISTINCT ON (anc.type_code, d.role)
      anc.type_code, d.role, d.tile_layer, d.min_zoom, d.max_zoom, d.sort_key, d.z_order,
      d.label_min_zoom, d.label_field, d.style_key, d.rules, anc.ancestor AS defined_at,
      -- 0093 的最早／最晚級：還沒套用時兩邊都是 NULL
      to_jsonb(d) -> 'auto_min_zoom' AS a1, to_jsonb(d) -> 'auto_max_zoom' AS a2, to_jsonb(d) -> 'auto_label_max_zoom' AS a3
    FROM anc JOIN core.feature_type_display d ON d.type_code = anc.ancestor
    ORDER BY anc.type_code, d.role, anc.depth
  ), eff AS (
    SELECT e.type_code, e.role, e.tile_layer, e.min_zoom, e.max_zoom, e.sort_key, e.z_order,
           e.label_min_zoom, e.label_field, e.style_key, e.rules, e.defined_at,
           to_jsonb(e) -> 'auto_min_zoom', to_jsonb(e) -> 'auto_max_zoom', to_jsonb(e) -> 'auto_label_max_zoom'
    FROM core.type_display_eff e
  )
  SELECT count(*) INTO n_diff FROM (
    (SELECT * FROM live EXCEPT SELECT * FROM eff)
    UNION ALL
    (SELECT * FROM eff EXCEPT SELECT * FROM live)) x;
  INSERT INTO t_result VALUES (152, '解析後的顯示設定與即時計算相同、新增分類與顯示設定立刻反映',
    COALESCE(n_diff = 0 AND d1 = 'LMK' AND d2 = 'LMK.ZQDISP' AND z2 = 18, false),
    format('與即時計算差 %s 列；新分類沿用 %s；加了自己的設定後 %s（min_zoom %s）', n_diff, COALESCE(d1, '（沒有）'), COALESCE(d2, '（沒有）'), z2));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (152, '解析後的顯示設定', false, SQLERRM);
END $$;

-- 153. 層級是屬性（0038）：同一個分類的道路，高架（attrs.level＝elevated）的繪製順序比平面的高 5，
--      圖磚依 z_order 排序輸出，後畫的在上面
DO $$
DECLARE g1 bigint; g2 bigint; f1 bigint; f2 bigint; z1 int; z2 int;
BEGIN
  PERFORM set_config('fgis.source', 'test:smoke', true);
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('LINESTRING(217200 2669480,217450 2669480)', 3826)), 'osm') RETURNING id INTO g1;
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('LINESTRING(217325 2669380,217325 2669580)', 3826)), 'osm') RETURNING id INTO g2;
  INSERT INTO core.feature (name) VALUES ('測試-Claude-平面道路') RETURNING id INTO f1;
  INSERT INTO core.feature (name, attrs) VALUES ('測試-Claude-高架道路', '{"level": "elevated"}') RETURNING id INTO f2;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f1, 'TRN.9420600', true), (f2, 'TRN.9420600', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f1, g1, 'centerline'), (f2, g2, 'centerline');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT z_order INTO z1 FROM pub.transport_line WHERE id = f1;
  SELECT z_order INTO z2 FROM pub.transport_line WHERE id = f2;
  INSERT INTO t_result VALUES (153, '層級：高架道路的繪製順序比同分類的平面道路高 5',
    COALESCE(z2 = z1 + 5, false), format('平面 %s、高架 %s', COALESCE(z1::text, '（沒有）'), COALESCE(z2::text, '（沒有）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (153, '層級是屬性', false, SQLERRM);
END $$;

-- 154. 交通、水系圖磚的兩條路徑（0039、0040）：z14 以下從圖層出發、z15 以上走空間索引，兩邊都要取得到同一條道路（以 martin_ro）。
--      放在沒有資料的地方（同第 145 項的理由），圖磚有內容才代表取到的是這條測試道路
DO $$
DECLARE g bigint; f bigint; px float8; py float8; z13 int; z16 int;
BEGIN
  PERFORM set_config('fgis.source', 'test:smoke', true);
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('LINESTRING(151000 2450400,151250 2450400)', 3826)), 'osm') RETURNING id INTO g;
  INSERT INTO core.feature (name) VALUES ('測試-Claude-圖磚路徑') RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'TRN.9420600', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'centerline');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT ST_X(p), ST_Y(p) INTO px, py FROM (SELECT ST_Transform(ST_GeomFromText('POINT(151125 2450400)', 3826), 3857) AS p) s;
  SET LOCAL ROLE martin_ro;
  z13 := COALESCE(length(pub.tile_transport_line(13, floor((px + 20037508.342789244) / (40075016.68557849 / 8192))::int,
                                                     floor((20037508.342789244 - py) / (40075016.68557849 / 8192))::int)), 0);
  z16 := COALESCE(length(pub.tile_transport_line(16, floor((px + 20037508.342789244) / (40075016.68557849 / 65536))::int,
                                                     floor((20037508.342789244 - py) / (40075016.68557849 / 65536))::int)), 0);
  RESET ROLE;
  INSERT INTO t_result VALUES (154, '交通線圖磚的兩條路徑：z13（從圖層出發）、z16（空間索引）都有內容',
    COALESCE(z13 > 0 AND z16 > 0, false), format('z13 %s bytes、z16 %s bytes', z13, z16));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (154, '交通線圖磚的兩條路徑', false, SQLERRM);
END $$;

-- 155. 搜尋交通、水系（0041）：道路、河川依名稱搜得到；種類、查詢用的圖層、feature 與 geom_id、外接範圍都對
--      （放在沒有資料的地方，同第 145 項的理由）
DO $$
DECLARE g1 bigint; g2 bigint; f1 bigint; f2 bigint; r1 record; r2 record;
BEGIN
  PERFORM set_config('fgis.source', 'test:smoke', true);
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('LINESTRING(151000 2450700,151400 2450700)', 3826)), 'osm') RETURNING id INTO g1;
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('LINESTRING(151000 2450800,151300 2451000)', 3826)), 'osm') RETURNING id INTO g2;
  INSERT INTO core.feature (name) VALUES ('冒煙搜尋測試路') RETURNING id INTO f1;
  INSERT INTO core.feature (name) VALUES ('冒煙搜尋測試溪') RETURNING id INTO f2;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f1, 'TRN.9420600', true), (f2, 'WTR.9510100', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f1, g1, 'centerline'), (f2, g2, 'centerline');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT * INTO r1 FROM api.search_features('冒煙搜尋測試路', NULL, NULL, 10) x WHERE x.id = f1;
  SELECT * INTO r2 FROM api.search_features('冒煙搜尋測試溪', NULL, NULL, 10) x WHERE x.id = f2;
  INSERT INTO t_result VALUES (155, '搜尋交通、水系：道路與河川搜得到，圖層、feature、geom_id、外接範圍正確',
    COALESCE(r1.kind = 'transport' AND r1.layer = 'transport_line' AND r1.query_id = f1 AND r1.geom_id = g1
             AND r1.min_lon < r1.max_lon AND r1.min_lat <= r1.max_lat
             AND r2.kind = 'water' AND r2.layer = 'water_line' AND r2.query_id = f2 AND r2.geom_id = g2, false),
    format('道路 %s/%s/%s/%s 範圍 %s～%s；河川 %s/%s/%s/%s', r1.kind, r1.layer, r1.query_id = f1, r1.geom_id = g1,
           round(r1.min_lon::numeric, 5), round(r1.max_lon::numeric, 5), r2.kind, r2.layer, r2.query_id = f2, r2.geom_id = g2));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (155, '搜尋交通、水系', false, SQLERRM);
END $$;

-- 156. 公路路線（0041；0060 起搜尋不回傳路線；0085 起路段以 Group 歸入路線）：搜路段的名稱回傳路段本身（歸入路線的也一樣）；
--      路線本身：0085 之前不回傳（kind 不會是 route）；0085 起它是有 Group 成員的「沒有幾何的圖徵」，照 0070 以 group 回傳（別名比對到）。
--      實際資料搜「國1」「台74」都沒有 kind＝route 的結果（0085 起搜「國1」也不會拋拓撲錯誤：經過的區逐塊判斷）
DO $$
DECLARE ga bigint; gb bigint; sa bigint; sb bigint; rt bigint; n_seg int; n_rt int; n_real int; kinds text;
BEGIN
  PERFORM set_config('fgis.source', 'test:smoke', true);
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('LINESTRING(151000 2451500,151500 2451500)', 3826)), 'osm') RETURNING id INTO ga;
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('LINESTRING(151500 2451500,154000 2451500)', 3826)), 'osm') RETURNING id INTO gb;
  INSERT INTO core.feature (name) VALUES ('冒煙高速公路(國99)') RETURNING id INTO sa;
  INSERT INTO core.feature (name) VALUES ('冒煙高速公路(國99)') RETURNING id INTO sb;
  INSERT INTO core.feature (name, no_geom) VALUES ('冒煙國道99號', true) RETURNING id INTO rt;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (sa, 'TRN.9420100', true), (sb, 'TRN.9420100', true),
    (rt, 'TRN.ROUTE.HIGHWAY', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (sa, ga, 'centerline'), (sb, gb, 'centerline');
  INSERT INTO core.feature_name (feature_id, name, name_type) VALUES (rt, '冒煙高速公路(國99)', 'alias');
  -- 路段以 Group 歸入路線（0085；0085 之前是路線成員，0060 起凍結）
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
  VALUES (sa, rt, 'grouped_in', core.today_tw(), 'confirmed'), (sb, rt, 'grouped_in', core.today_tw(), 'confirmed');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT count(*) FILTER (WHERE x.id IN (sa, sb) AND x.kind = 'transport'),
         count(*) FILTER (WHERE x.kind = 'route' OR (x.id = rt AND NOT (x.kind = 'group' AND to_regclass('core.route_member') IS NULL)))
  INTO n_seg, n_rt FROM api.search_features('冒煙高速公路', NULL, NULL, 20) x;
  SELECT count(*), string_agg(DISTINCT x.kind, '、') INTO n_real, kinds
  FROM (SELECT * FROM api.search_features('國1', 120.68, 24.14, 20) UNION ALL SELECT * FROM api.search_features('台74', 120.68, 24.14, 20)) x
  WHERE x.kind = 'route';
  INSERT INTO t_result VALUES (156, '公路路線：搜路段名稱回傳路段（歸入路線的也是）；路線 0085 起以 group 回傳；實際資料搜國1、台74 沒有 route',
    COALESCE(n_seg = 2 AND n_rt = 0 AND n_real = 0, false),
    format('路段 %s 筆、不該出現的路線 %s 筆；實際資料的 route 結果 %s 筆', n_seg, n_rt, n_real));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (156, '公路路線', false, SQLERRM);
END $$;

-- ---------------------------------------------------------------- 分類屬性欄位（0043；第 157～165 項）
-- 測試分類：冒煙屬性（LMK.ZQATTR）底下甲、乙兩個細類。欄位：上層「冒煙面積」（數字 0～1000 m²）、「冒煙構造」（代碼表）、
-- 「冒煙啟用日」（日期）、「冒煙備註」（文字 20 字），甲「冒煙座位」（整數）、乙「冒煙座位」（整數，同代碼不同分支）。
-- 測試圖徵 1：主分類甲（地圖上看得到）；測試圖徵 2：主分類甲、已歇業（看不到）。放在沒有資料的地方（同第 145 項）。
-- 這段建資料不包例外處理：建不起來就整個中止（不會變成後面每一項都 FAIL 而看不出原因）
DO $$
DECLARE g1 bigint; g2 bigint; f1 bigint; f2 bigint;
BEGIN
  PERFORM set_config('fgis.source', 'test:smoke', true);
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  INSERT INTO core.feature_type (code, parent_code, name_zh) VALUES
    ('LMK.ZQATTR', 'LMK', '冒煙屬性'), ('LMK.ZQATTR.A', 'LMK.ZQATTR', '冒煙屬性甲'), ('LMK.ZQATTR.B', 'LMK.ZQATTR', '冒煙屬性乙');
  PERFORM admin.add_code_list('zq_structure', '冒煙構造', NULL);
  PERFORM admin.set_code_item('zq_structure', 'RC', '冒煙鋼筋混凝土', 10, 'active');
  PERFORM admin.set_code_item('zq_structure', 'BR', '冒煙磚造', 20, 'active');
  PERFORM admin.set_code_item('zq_structure', 'OLD', '冒煙停用的構造', 30, 'retired');
  PERFORM admin.add_attr_def('LMK.ZQATTR', 'zq_area', '冒煙面積', 'number', NULL, true, 'm²', 0, 1000, NULL, NULL);
  PERFORM admin.add_attr_def('LMK.ZQATTR', 'zq_structure', '冒煙構造', 'code', 'zq_structure', false, NULL, NULL, NULL, NULL, NULL);
  PERFORM admin.add_attr_def('LMK.ZQATTR', 'zq_open', '冒煙啟用日', 'date', NULL, false, NULL, NULL, NULL, NULL, NULL);
  PERFORM admin.add_attr_def('LMK.ZQATTR', 'zq_note', '冒煙備註', 'text', NULL, false, NULL, NULL, NULL, 20, NULL);
  PERFORM admin.add_attr_def('LMK.ZQATTR.A', 'zq_seat', '冒煙座位', 'integer', NULL, false, NULL, 0, NULL, NULL, NULL);
  PERFORM admin.add_attr_def('LMK.ZQATTR.B', 'zq_seat', '冒煙座位', 'integer', NULL, false, NULL, 0, NULL, NULL, NULL);
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('POINT(151000 2452500)', 3826)), 'manual_digitize') RETURNING id INTO g1;
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('POINT(151100 2452500)', 3826)), 'manual_digitize') RETURNING id INTO g2;
  INSERT INTO core.feature (name) VALUES ('冒煙屬性測試一') RETURNING id INTO f1;
  INSERT INTO core.feature (name, status) VALUES ('冒煙屬性測試二', 'inactive') RETURNING id INTO f2;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f1, 'LMK.ZQATTR.A', true), (f2, 'LMK.ZQATTR.A', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f1, g1, 'anchor'), (f2, g2, 'anchor');
  PERFORM set_config('t.zq_f1', f1::text, true);
  PERFORM set_config('t.zq_f2', f2::text, true);
END $$;
-- 欄位編號：所屬分類的最後一段（ZQATTR、A、B）＋欄位代碼
CREATE FUNCTION pg_temp.zq(p_type text, p_code text) RETURNS text LANGUAGE sql STABLE AS $f$
  SELECT id::text FROM core.type_attr_def WHERE type_code = 'LMK.' || CASE p_type WHEN 'ZQATTR' THEN 'ZQATTR' ELSE 'ZQATTR.' || p_type END
    AND code = p_code
$f$;
CREATE FUNCTION pg_temp.zqf(n int) RETURNS bigint LANGUAGE sql STABLE AS $f$ SELECT current_setting('t.zq_f' || n)::bigint $f$;
-- 改一個欄位；擋下時回錯誤訊息，寫進去回 NULL
CREATE FUNCTION pg_temp.zq_try(p_id bigint, p_type text, p_patch jsonb) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE exp jsonb := '{}'; k text;
BEGIN
  FOR k IN SELECT jsonb_object_keys(p_patch) LOOP
    exp := exp || jsonb_build_object(k, (SELECT attrs -> k FROM core.feature_class WHERE feature_id = p_id AND type_code = p_type));
  END LOOP;
  PERFORM edit.patch_class_attrs(p_id, p_type, p_patch, exp);
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $f$;

-- 157. 欄位定義的規則（0043）：同一條路徑上不能同代碼、同名稱（下層不能覆寫上層）；不同分支可以同代碼；建立後不能改型別
DO $$
DECLARE e_code text; e_name text; e_type text; n_seat int;
BEGIN
  -- 每一個嘗試做完都退回（RAISE 'zq_undo'）：改壞時沒擋下的也不留下來，後面幾項不受影響
  BEGIN
    PERFORM admin.add_attr_def('LMK.ZQATTR.A', 'zq_area', '甲的面積', 'number', NULL, false, NULL, NULL, NULL, NULL, NULL);
    RAISE EXCEPTION 'zq_undo';
  EXCEPTION WHEN check_violation THEN e_code := SQLERRM; WHEN raise_exception THEN NULL; END;
  BEGIN
    PERFORM admin.add_attr_def('LMK.ZQATTR.B', 'zq_area2', '冒煙面積', 'number', NULL, false, NULL, NULL, NULL, NULL, NULL);
    RAISE EXCEPTION 'zq_undo';
  EXCEPTION WHEN check_violation THEN e_name := SQLERRM; WHEN raise_exception THEN NULL; END;
  BEGIN
    UPDATE core.type_attr_def SET data_type = 'text', unit = NULL, min_value = NULL, max_value = NULL WHERE id = pg_temp.zq('ZQATTR', 'zq_area')::int;
    RAISE EXCEPTION 'zq_undo';
  EXCEPTION WHEN check_violation THEN e_type := SQLERRM; WHEN raise_exception THEN NULL; END;
  SELECT count(*) INTO n_seat FROM core.type_attr_def WHERE code = 'zq_seat';
  INSERT INTO t_result VALUES (157, '屬性欄位：同路徑不能同代碼或同名稱、不同分支可同代碼、建立後不能改型別',
    e_code IS NOT NULL AND e_name IS NOT NULL AND e_type IS NOT NULL AND n_seat = 2,
    format('下層同代碼%s；下層同名稱%s；改型別%s；不同分支同代碼 %s 個', CASE WHEN e_code IS NULL THEN '沒擋' ELSE '擋下' END,
           CASE WHEN e_name IS NULL THEN '沒擋' ELSE '擋下' END, CASE WHEN e_type IS NULL THEN '沒擋' ELSE '擋下' END, n_seat));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (157, '屬性欄位的定義規則', false, SQLERRM);
END $$;

-- 158. 屬性值的檢查（0043）：超過上限、整數填小數、日期格式錯、代碼不在代碼表、停用的選項、文字太長都擋；
--      合法的寫得進去，文字去頭尾空白；空字串＝清除
DO $$
DECLARE f1 bigint := pg_temp.zqf(1); t text := 'LMK.ZQATTR.A'; bad text[] := '{}'; ok_write text; a jsonb; cleared boolean;
        area text := pg_temp.zq('ZQATTR', 'zq_area'); st text := pg_temp.zq('ZQATTR', 'zq_structure');
        op text := pg_temp.zq('ZQATTR', 'zq_open'); nt text := pg_temp.zq('ZQATTR', 'zq_note'); seat text := pg_temp.zq('A', 'zq_seat');
BEGIN
  IF pg_temp.zq_try(f1, t, jsonb_build_object(area, 1500)) IS NULL THEN bad := bad || '面積 1500 超過上限'::text; END IF;
  IF pg_temp.zq_try(f1, t, jsonb_build_object(seat, 3.5)) IS NULL THEN bad := bad || '座位 3.5'::text; END IF;
  IF pg_temp.zq_try(f1, t, jsonb_build_object(op, '2026-02-30')) IS NULL THEN bad := bad || '日期 2026-02-30'::text; END IF;
  IF pg_temp.zq_try(f1, t, jsonb_build_object(st, 'XX')) IS NULL THEN bad := bad || '代碼 XX'::text; END IF;
  IF pg_temp.zq_try(f1, t, jsonb_build_object(st, 'OLD')) IS NULL THEN bad := bad || '停用的選項 OLD'::text; END IF;
  IF pg_temp.zq_try(f1, t, jsonb_build_object(nt, repeat('字', 21))) IS NULL THEN bad := bad || '備註 21 字'::text; END IF;
  IF pg_temp.zq_try(f1, t, jsonb_build_object(area, '120')) IS NULL THEN bad := bad || '面積填文字'::text; END IF;
  ok_write := pg_temp.zq_try(f1, t, jsonb_build_object(area, 120.5, seat, 40, op, '2026-01-31', st, 'RC', nt, '  冒煙  '));
  SELECT attrs INTO a FROM core.feature_class WHERE feature_id = f1 AND type_code = t;
  PERFORM pg_temp.zq_try(f1, t, jsonb_build_object(nt, ''));
  SELECT NOT (attrs ? nt) INTO cleared FROM core.feature_class WHERE feature_id = f1 AND type_code = t;
  INSERT INTO t_result VALUES (158, '屬性值的檢查：型別、範圍、日期、代碼表、停用選項、字數；空字串清除',
    cardinality(bad) = 0 AND ok_write IS NULL AND a -> area = '120.5' AND a -> seat = '40' AND a ->> op = '2026-01-31'
      AND a ->> st = 'RC' AND a ->> nt = '冒煙' AND cleared,
    format('沒擋：%s；合法值%s；備註存成「%s」；空字串%s', COALESCE(NULLIF(array_to_string(bad, '、'), ''), '無'),
           COALESCE('寫不進去：' || ok_write, '寫得進去'), a ->> nt, CASE WHEN cleared THEN '清除' ELSE '沒清除' END));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (158, '屬性值的檢查', false, SQLERRM);
END $$;

-- 159. 不在路徑上的欄位不能填（0043）：乙的「冒煙座位」填到甲的分類列要擋（同代碼不同分支的欄位不能互填）
DO $$
DECLARE e text := pg_temp.zq_try(pg_temp.zqf(1), 'LMK.ZQATTR.A', jsonb_build_object(pg_temp.zq('B', 'zq_seat'), 5));
BEGIN
  INSERT INTO t_result VALUES (159, '屬性：不在這條分類路徑上的欄位不能填', e IS NOT NULL, COALESCE(left(e, 80), '沒擋'));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (159, '屬性：不在路徑上的欄位', false, SQLERRM);
END $$;

-- 160. 換分類保留但隱藏（0043；使用者 2026-10-16）：主分類甲 → 乙，共同上層的「冒煙面積」留在列上、甲的「冒煙座位」移去保留；
--      改回甲，座位回來。次要分類：刪掉時值移去保留，加回來時放回
DO $$
DECLARE f1 bigint := pg_temp.zqf(1); area text := pg_temp.zq('ZQATTR', 'zq_area'); seat_a text := pg_temp.zq('A', 'zq_seat');
        seat_b text := pg_temp.zq('B', 'zq_seat'); a_b jsonb; k_a jsonb; a_back jsonb; k_after jsonb; s_kept jsonb; s_back jsonb;
BEGIN
  UPDATE core.feature_class SET type_code = 'LMK.ZQATTR.B' WHERE feature_id = f1 AND type_code = 'LMK.ZQATTR.A';
  SELECT attrs INTO a_b FROM core.feature_class WHERE feature_id = f1 AND type_code = 'LMK.ZQATTR.B';
  SELECT attrs INTO k_a FROM core.feature_class_attr_kept WHERE feature_id = f1 AND type_code = 'LMK.ZQATTR.A';
  UPDATE core.feature_class SET type_code = 'LMK.ZQATTR.A' WHERE feature_id = f1 AND type_code = 'LMK.ZQATTR.B';
  SELECT attrs INTO a_back FROM core.feature_class WHERE feature_id = f1 AND type_code = 'LMK.ZQATTR.A';
  SELECT attrs INTO k_after FROM core.feature_class_attr_kept WHERE feature_id = f1 AND type_code = 'LMK.ZQATTR.A';
  -- 次要分類乙：填座位 7 → 刪掉 → 保留 → 加回 → 座位 7
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f1, 'LMK.ZQATTR.B', false);
  PERFORM pg_temp.zq_try(f1, 'LMK.ZQATTR.B', jsonb_build_object(seat_b, 7));
  DELETE FROM core.feature_class WHERE feature_id = f1 AND type_code = 'LMK.ZQATTR.B';
  SELECT attrs INTO s_kept FROM core.feature_class_attr_kept WHERE feature_id = f1 AND type_code = 'LMK.ZQATTR.B';
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f1, 'LMK.ZQATTR.B', false);
  SELECT attrs INTO s_back FROM core.feature_class WHERE feature_id = f1 AND type_code = 'LMK.ZQATTR.B';
  DELETE FROM core.feature_class WHERE feature_id = f1 AND type_code = 'LMK.ZQATTR.B';
  INSERT INTO t_result VALUES (160, '屬性：換分類時不在新路徑的值保留但隱藏，改回或加回時放回',
    COALESCE(a_b ? area AND NOT a_b ? seat_a AND k_a -> seat_a = '40' AND a_back -> seat_a = '40' AND a_back ? area
             AND k_after IS NULL AND s_kept -> seat_b = '7' AND s_back -> seat_b = '7', false),
    format('換到乙：面積%s、甲的座位%s，保留 %s；改回甲：座位 %s；次要分類刪掉後保留 %s、加回後 %s',
           CASE WHEN a_b ? area THEN '留著' ELSE '不見' END, CASE WHEN a_b ? seat_a THEN '還在列上' ELSE '不在列上' END,
           COALESCE(k_a::text, '（沒有）'), COALESCE(a_back ->> seat_a, '（沒有）'), COALESCE(s_kept::text, '（沒有）'),
           COALESCE(s_back ->> seat_b, '（沒有）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (160, '屬性：換分類保留但隱藏', false, SQLERRM);
END $$;

-- 161. 讀屬性（0043）：路徑由上而下、只列使用中的欄位、代碼附名稱；地圖上看不到的圖徵（已歇業）api 回 NULL、編輯用的照樣讀得到
DO $$
DECLARE f1 bigint := pg_temp.zqf(1); f2 bigint := pg_temp.zqf(2); j jsonb; path text; names text; st_label text; hidden jsonb; ed jsonb;
BEGIN
  j := api.feature_attrs(f1) -> 0;
  SELECT string_agg(x, '>') INTO path FROM jsonb_array_elements_text(j -> 'path') x;
  SELECT string_agg(e ->> 'name', '、' ORDER BY o), max(e ->> 'label') FILTER (WHERE e ->> 'code' = 'zq_structure')
    INTO names, st_label FROM jsonb_array_elements(j -> 'fields') WITH ORDINALITY x (e, o);
  hidden := api.feature_attrs(f2);
  ed := edit.feature_attrs(f2);
  INSERT INTO t_result VALUES (161, '讀屬性：路徑、使用中的欄位、代碼名稱；看不到的圖徵 api 不給、編輯讀得到',
    COALESCE(path LIKE '%>冒煙屬性>冒煙屬性甲' AND names = '冒煙面積、冒煙構造、冒煙啟用日、冒煙備註、冒煙座位'
             AND st_label = '冒煙鋼筋混凝土' AND hidden IS NULL AND jsonb_array_length(ed) = 1, false),
    format('路徑 %s；欄位 %s；構造 %s；歇業的 api %s、編輯 %s', path, names, st_label,
           CASE WHEN hidden IS NULL THEN '不給' ELSE '給了' END, CASE WHEN ed IS NULL THEN '讀不到' ELSE '讀得到' END));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (161, '讀屬性', false, SQLERRM);
END $$;

-- 162. 寫屬性的並發（0043）：編輯前看到的值與現值不同（別人改過）就整批不寫；兩個欄位一次改；null 清除
DO $$
DECLARE f1 bigint := pg_temp.zqf(1); t text := 'LMK.ZQATTR.A'; area text := pg_temp.zq('ZQATTR', 'zq_area');
        seat text := pg_temp.zq('A', 'zq_seat'); op text := pg_temp.zq('ZQATTR', 'zq_open');
        stale text; a1 jsonb; a2 jsonb;
BEGIN
  -- 甲看到面積 120.5、座位 40；乙先把面積改成 300；甲送出（面積→200、座位→41）要擋，座位也不能寫進去
  PERFORM edit.patch_class_attrs(f1, t, jsonb_build_object(area, 300), jsonb_build_object(area, 120.5));
  BEGIN
    PERFORM edit.patch_class_attrs(f1, t, jsonb_build_object(area, 200, seat, 41), jsonb_build_object(area, 120.5, seat, 40));
  EXCEPTION WHEN raise_exception THEN stale := SQLERRM; END;
  SELECT attrs INTO a1 FROM core.feature_class WHERE feature_id = f1 AND type_code = t;
  PERFORM edit.patch_class_attrs(f1, t, jsonb_build_object(seat, 42, op, NULL), jsonb_build_object(seat, 40, op, '2026-01-31'));
  SELECT attrs INTO a2 FROM core.feature_class WHERE feature_id = f1 AND type_code = t;
  INSERT INTO t_result VALUES (162, '寫屬性：別人改過的欄位整批不寫；兩個欄位一次改；null 清除',
    COALESCE(stale IS NOT NULL AND a1 -> area = '300' AND a1 -> seat = '40' AND a2 -> seat = '42' AND NOT a2 ? op AND a2 -> area = '300', false),
    format('過時的送出%s；之後面積 %s、座位 %s；再改座位 %s、啟用日%s', CASE WHEN stale IS NULL THEN '沒擋' ELSE '擋下' END,
           a1 ->> area, a1 ->> seat, a2 ->> seat, CASE WHEN a2 ? op THEN '還在' ELSE '已清除' END));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (162, '寫屬性的並發', false, SQLERRM);
END $$;

-- 163. 後台的保護（0043）：有值的欄位不能刪（要停用）；停用的欄位不能再填、值保留；有人用的選項不能刪；
--      有使用中欄位的代碼表不能停用
DO $$
DECLARE f1 bigint := pg_temp.zqf(1); seat text := pg_temp.zq('A', 'zq_seat'); e_del text; e_fill text; e_item text; e_list text; kept jsonb;
BEGIN
  BEGIN PERFORM admin.delete_attr_def(seat::int); EXCEPTION WHEN check_violation THEN e_del := SQLERRM; END;
  PERFORM admin.set_attr_def_state(seat::int, 'retired');
  e_fill := pg_temp.zq_try(f1, 'LMK.ZQATTR.A', jsonb_build_object(seat, 50));
  SELECT attrs -> seat INTO kept FROM core.feature_class WHERE feature_id = f1 AND type_code = 'LMK.ZQATTR.A';
  PERFORM admin.set_attr_def_state(seat::int, 'active');
  PERFORM pg_temp.zq_try(f1, 'LMK.ZQATTR.A', jsonb_build_object(pg_temp.zq('ZQATTR', 'zq_structure'), 'BR'));
  BEGIN PERFORM admin.delete_code_item('zq_structure', 'BR'); EXCEPTION WHEN check_violation THEN e_item := SQLERRM; END;
  BEGIN PERFORM admin.set_code_list('zq_structure', '冒煙構造', NULL, 'retired'); EXCEPTION WHEN check_violation THEN e_list := SQLERRM; END;
  INSERT INTO t_result VALUES (163, '後台：有值的欄位不能刪、停用後不能填但值保留、用中的選項不能刪、用中的代碼表不能停用',
    e_del IS NOT NULL AND e_fill IS NOT NULL AND kept = '42' AND e_item IS NOT NULL AND e_list IS NOT NULL,
    format('刪有值的欄位%s；停用後填%s、值 %s；刪用中的選項%s；停用用中的代碼表%s',
           CASE WHEN e_del IS NULL THEN '沒擋' ELSE '擋下' END, CASE WHEN e_fill IS NULL THEN '沒擋' ELSE '擋下' END, COALESCE(kept::text, '（沒有）'),
           CASE WHEN e_item IS NULL THEN '沒擋' ELSE '擋下' END, CASE WHEN e_list IS NULL THEN '沒擋' ELSE '擋下' END));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (163, '後台的保護', false, SQLERRM);
END $$;

-- 168. 改屬性時更新最後修改者（0045；使用者 2026-10-18）：換一個操作者改屬性，圖徵的 updated_by 跟著換、版本號不變
--      （同一次存檔接著以編輯前的版本號存基本資料，版本號不能被屬性改掉）；值沒變的寫入不算修改。
--      同一交易內 now() 不變，只能看 updated_by。0045 還沒套用時記為無法驗證
DO $$
DECLARE f1 bigint := pg_temp.zqf(1); area text := pg_temp.zq('ZQATTR', 'zq_area'); v0 int; v1 int; by1 text; by2 text; e text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_proc WHERE proname = 'patch_class_attrs' AND prosrc LIKE '%fgis.touch_feature%') THEN
    INSERT INTO t_result VALUES (168, '改屬性時更新最後修改者', NULL, '0045 還沒套用');
    RETURN;
  END IF;
  v0 := pg_temp.ver(f1);
  PERFORM set_config('fgis.user', 'smoke.other', true);
  e := pg_temp.zq_try(f1, 'LMK.ZQATTR.A', jsonb_build_object(area, 301));
  SELECT version, updated_by INTO v1, by1 FROM core.feature WHERE id = f1;
  -- 值沒變（301 → 301）：不算修改，最後修改者不換
  PERFORM set_config('fgis.user', 'smoke.third', true);
  PERFORM pg_temp.zq_try(f1, 'LMK.ZQATTR.A', jsonb_build_object(area, 301));
  SELECT updated_by INTO by2 FROM core.feature WHERE id = f1;
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  INSERT INTO t_result VALUES (168, '改屬性時更新最後修改者、版本號不變；值沒變的寫入不算修改',
    COALESCE(e IS NULL AND by1 = 'smoke.other' AND v1 = v0 AND by2 = 'smoke.other', false),
    format('改屬性%s；最後修改者 %s（版本 %s→%s）；值沒變的寫入後 %s', COALESCE('失敗：' || e, '成功'), by1, v0, v1, by2));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (168, '改屬性時更新最後修改者', false, SQLERRM);
END $$;

-- 164. 屬性的權限（0043）：新表任何服務帳號都不能直接讀寫；函式不給 PUBLIC；後端只拿得到對外的函式
INSERT INTO t_result
SELECT 164, '屬性：新表服務帳號讀不到；函式不給 PUBLIC；後端只有對外的函式',
       count(*) FILTER (WHERE bad) = 0,
       COALESCE('不符：' || string_agg(what, '、') FILTER (WHERE bad), '全部符合')
FROM (
  SELECT r || ' 讀 ' || t AS what, has_table_privilege(r, t, 'SELECT') OR has_table_privilege(r, t, 'INSERT') AS bad
  FROM unnest(ARRAY['core.code_list', 'core.code_list_item', 'core.type_attr_def', 'core.feature_class_attr_kept']) t
  CROSS JOIN unnest(ARRAY['fgis_app', 'martin_ro', 'geoserver_rw']) r
  UNION ALL
  SELECT r || ' 執行 ' || f, has_function_privilege(r, f, 'EXECUTE') <> (r = 'fgis_app' AND f NOT LIKE 'core.%')
  FROM unnest(ARRAY['core.trg_class_attrs()', 'core.attr_value_error(core.type_attr_def,jsonb)', 'core.feature_attrs(bigint)',
                    'api.feature_attrs(bigint)', 'api.type_attr_defs(text)', 'edit.feature_attrs(bigint)',
                    'edit.patch_class_attrs(bigint,text,jsonb,jsonb)']) f
  CROSS JOIN unnest(ARRAY['public', 'fgis_app', 'martin_ro', 'geoserver_rw']) r
) x;

-- 166. 建物的結構、地上樓層是「建物」的屬性欄位（0044）：寫在主分類那一列（0080 起只經分類屬性 edit.patch_class_attrs，
--      edit.building 拿掉），pub.building 照舊有這兩欄；feature.attrs 不再有這兩個鍵；結構不在代碼表就擋；清除拿掉鍵。0044 還沒套用時記為無法驗證
DO $$
DECLARE b bigint; e_bad text; e_set text; e_upd text; e_clr text; pa jsonb; fa jsonb; pb record; a2 jsonb; a3 jsonb;
        ks text := (SELECT id::text FROM core.type_attr_def WHERE type_code = 'STR.BLD' AND code = 'structure');
        kf text := (SELECT id::text FROM core.type_attr_def WHERE type_code = 'STR.BLD' AND code = 'floors_above');
BEGIN
  IF ks IS NULL OR kf IS NULL THEN
    INSERT INTO t_result VALUES (166, '建物的結構、地上樓層是分類屬性', NULL, '0044 還沒套用');
    RETURN;
  END IF;
  b := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙屬性大樓', 'STR.BLD', 'footprint', pg_temp.buf(%s, 8, 'quad_segs=1'))$q$,
         pg_temp.pt(151300, 2452500)));
  IF b IS NULL THEN RAISE EXCEPTION '新增失敗：%', current_setting('t.err'); END IF;
  PERFORM set_config('fgis.user', 'smoke.editor', true);   -- 0080 起只經後端的屬性 API 寫（一定帶操作者）
  e_set := pg_temp.zq_try(b, 'STR.BLD', jsonb_build_object(ks, '4', kf, 5));
  SELECT attrs INTO pa FROM core.feature_class WHERE feature_id = b AND is_primary;
  SELECT attrs INTO fa FROM core.feature WHERE id = b;
  SELECT structure, floors_above INTO pb FROM pub.building WHERE id = b;
  e_upd := pg_temp.zq_try(b, 'STR.BLD', jsonb_build_object(kf, 6));
  SELECT attrs INTO a2 FROM core.feature_class WHERE feature_id = b AND is_primary;
  e_bad := pg_temp.zq_try(b, 'STR.BLD', jsonb_build_object(ks, '9'));
  e_clr := pg_temp.zq_try(b, 'STR.BLD', jsonb_build_object(ks, NULL));
  PERFORM set_config('fgis.user', '', true);
  SELECT attrs INTO a3 FROM core.feature_class WHERE feature_id = b AND is_primary;
  INSERT INTO t_result VALUES (166, '建物的結構、地上樓層：寫在主分類那一列、pub.building 照舊、不在代碼表的擋、清除拿掉鍵',
    COALESCE(e_set IS NULL AND pa ->> ks = '4' AND pa -> kf = '5' AND NOT (fa ?| ARRAY['structure', 'floors_above']) AND pb.structure = '4' AND pb.floors_above = 5
             AND e_upd IS NULL AND a2 -> kf = '6' AND e_bad IS NOT NULL AND e_clr IS NULL AND NOT (a3 ? ks) AND a3 -> kf = '6', false),
    format('寫入%s：分類列 %s、feature.attrs %s、pub.building %s/%s；改樓層%s（值 %s）；結構 9 %s；清除結構%s，之後 %s',
           COALESCE('失敗：' || e_set, '成功'), pa, fa, pb.structure, pb.floors_above, COALESCE('失敗：' || e_upd, '成功'), a2 -> kf,
           CASE WHEN e_bad IS NULL THEN '沒擋' ELSE '擋下' END, COALESCE('失敗：' || e_clr, '成功'), a3));
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('fgis.user', '', true);
  INSERT INTO t_result VALUES (166, '建物的結構、地上樓層是分類屬性', false, SQLERRM);
END $$;

-- 167. 建物屬性搬完（0044）：主分類是房屋的圖徵，feature.attrs 都沒有舊鍵；有建物資料時，pub.building 有結構、樓層值的筆數大於 0
--      （搬到別處卻沒人讀得到時，第一個條件照樣成立：要兩個一起看）。0044 還沒套用、沒有建物資料時記為無法驗證
INSERT INTO t_result
SELECT 167, '建物屬性搬完：feature.attrs 沒有舊鍵，pub.building 讀得到搬過去的值',
       CASE WHEN NOT EXISTS (SELECT 1 FROM core.type_attr_def WHERE type_code = 'STR.BLD' AND code = 'structure') THEN NULL
            WHEN (SELECT count(*) FROM pub.building) < 100 THEN NULL
            ELSE left_old = 0 AND n_struct > 0 AND n_floor > 0 END,
       format('舊鍵還在 %s 筆；pub.building 有結構 %s 筆、有樓層 %s 筆', left_old, n_struct, n_floor)
FROM (SELECT
  (SELECT count(*) FROM core.feature f JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary
     AND (fc.type_code = 'STR.BLD' OR fc.type_code LIKE 'STR.BLD.%') WHERE f.attrs ?| ARRAY['structure', 'floors_above']) AS left_old,
  (SELECT count(*) FROM pub.building WHERE structure IS NOT NULL) AS n_struct,
  (SELECT count(*) FROM pub.building WHERE floors_above IS NOT NULL) AS n_floor) x;

-- 169～175. 地標區塊的編輯（0046；使用者 2026-10-18，決策紀錄第 17 條補充「開放地標區塊的編輯」）。
--           0083 起區塊走通用編輯（edit.shape；全面整合 U6b，舊的 edit.site 拿掉）：這幾項改寫成通用的寫法，0082 還沒套用時記為無法驗證
CREATE FUNCTION pg_temp.has_0046(no int, item text) RETURNS boolean LANGUAGE plpgsql AS $f$
BEGIN
  IF to_regprocedure('edit.set_located_in(bigint,bigint)') IS NULL THEN
    INSERT INTO t_result VALUES (no, item, NULL, '0082 還沒套用');
    RETURN false;
  END IF;
  RETURN true;
END $f$;
CREATE FUNCTION pg_temp.box(x float8, y float8, r float8) RETURNS text LANGUAGE sql IMMUTABLE AS $f$
  SELECT format('pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(%s, %s), 3826), %s, 1))', x, y, r)
$f$;
CREATE FUNCTION pg_temp.site_of(p bigint) RETURNS bigint LANGUAGE sql STABLE AS $f$
  SELECT geom_id FROM core.feature_geom WHERE feature_id = p AND role = 'site'
$f$;

-- 169. 地標的區塊（0046；0083 起經 edit.shape）：新增地標後加區塊 → 區塊面記為人工數化、出現在 landmark_area；
--      坐落於中的地標先解除坐落於、再加區塊（編輯頁一次存檔的順序）→ 坐落於結束、有區塊；加區塊沒畫形狀要擋（看得懂的訊息）
DO $$
DECLARE s1 bigint; s2 bigint; e_add text; e_none text; e_unl text; e_conv text; ok1 boolean; ok2 boolean;
BEGIN
  IF NOT pg_temp.has_0046(169, '編輯：地標加區塊') THEN RETURN; END IF;
  s1 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙區塊學校', 'LMK.EDU.SCHOOL', %s, 'anchor')$q$,
    pg_temp.pt(218500, 2670500)));
  IF s1 IS NOT NULL THEN
    e_add := pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'site', %s)$q$,
      s1, pg_temp.ver(s1), pg_temp.box(218500, 2670500, 60)));
  END IF;
  ok1 := s1 IS NOT NULL AND e_add IS NULL
     AND EXISTS (SELECT 1 FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
                 WHERE fg.feature_id = s1 AND fg.role = 'site' AND g.method_code = 'manual_digitize')
     AND EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = s1 AND role = 'anchor')
     AND EXISTS (SELECT 1 FROM pub.landmark_area WHERE id = s1 AND role = 'site');
  IF ok1 THEN PERFORM set_config('t.es1', s1::text, true); END IF;
  -- 沒畫形狀
  e_none := CASE WHEN s1 IS NULL THEN '（沒有 s1）'
                 ELSE pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role) VALUES (%s, %s, 'site')$q$, s1, pg_temp.ver(s1))) END;
  -- 坐落於 → 區塊
  s2 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, located_in, new_geom, new_role)
    VALUES ('冒煙改成區塊', 'LMK.PUB.PARK', %s, %s, 'anchor')$q$, current_setting('t.eb1'), pg_temp.pt(218110, 2670005)));
  IF s2 IS NOT NULL THEN
    e_unl := pg_temp.app(format($q$UPDATE edit.feature SET located_in = NULL, base_version = %s WHERE id = %s$q$, pg_temp.ver(s2), s2));
    e_conv := pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'site', %s)$q$,
      s2, pg_temp.ver(s2), pg_temp.box(218110, 2670005, 30)));
  END IF;
  ok2 := s2 IS NOT NULL AND e_unl IS NULL AND e_conv IS NULL AND pg_temp.site_of(s2) IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = s2 AND rel_type = 'located_in' AND valid_to IS NULL);
  INSERT INTO t_result VALUES (169, '編輯：地標加區塊、坐落於的先解除再加區塊（坐落於結束）；加區塊沒畫形狀要擋',
    COALESCE(ok1 AND ok2 AND e_none LIKE '%區塊範圍的形狀必須是面%', false),   -- edit.shape 沒帶形狀時由形狀檢查擋（edit.feature 才是「請在地圖上畫出形狀」）
    format('加區塊%s；坐落於→區塊%s；沒畫形狀：%s', CASE WHEN ok1 THEN '成功' ELSE '不符：' || COALESCE(e_add, current_setting('t.err')) END,
           CASE WHEN ok2 THEN '成功' ELSE '不符：' || COALESCE(e_unl, e_conv, '（區塊或坐落於不對）') END, COALESCE(NULLIF(e_none, ''), '沒擋')));
END $$;

-- 170. 改區塊形狀（0046；0083 起經 edit.shape）：共用的區塊面只存一份——改形狀，共用的地標看到同一個新形狀、形狀的版本號 +1、
--      兩筆地標的版本號不動（形狀與屬性各自比對版本號，0074）；拿舊的形狀版本號再改要擋（已被其他人修改）
DO $$
DECLARE s1 bigint := pg_temp.tid('es1'); s3 bigint; ga bigint; gs bigint; v1 int; v3 int; gv int; e1 text; e2 text; moved boolean;
BEGIN
  IF NOT pg_temp.has_0046(170, '編輯：改區塊形狀') OR NOT pg_temp.need(170, '編輯：改區塊形狀', 'es1') THEN RETURN; END IF;
  -- 另一個地標共用 s1 的區塊面（匯入資料有 5 個這樣的面）
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(218520, 2670520), 3826)), 'osm') RETURNING id INTO ga;
  INSERT INTO core.feature (name) VALUES ('冒煙共用區塊') RETURNING id INTO s3;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (s3, 'LMK.EDU.SCHOOL', true);
  gs := pg_temp.site_of(s1);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (s3, ga, 'anchor'), (s3, gs, 'site');
  v1 := pg_temp.ver(s1);
  v3 := pg_temp.ver(s3);
  gv := pg_temp.gver(gs);
  e1 := pg_temp.app(format($q$UPDATE edit.shape SET geom = pg_temp.tr(geom, 5, 0), base_version = %s WHERE id = %s AND feature_id = %s$q$, gv, gs, s1));
  moved := abs(ST_XMin(pg_temp.m((SELECT geom FROM core.geom WHERE id = pg_temp.site_of(s3)))) - (218500 - 60 + 5)) < 0.01;
  -- 舊的形狀版本號
  e2 := pg_temp.app(format($q$UPDATE edit.shape SET geom = pg_temp.tr(geom, 5, 0), base_version = %s WHERE id = %s AND feature_id = %s$q$, gv, gs, s1));
  INSERT INTO t_result VALUES (170, '編輯：改區塊形狀，共用的地標看到同一個形狀、形狀版本 +1（地標版本不動）；舊的形狀版本號要擋',
    COALESCE(e1 IS NULL AND moved AND pg_temp.gver(gs) = gv + 1 AND pg_temp.ver(s1) = v1 AND pg_temp.ver(s3) = v3
             AND e2 LIKE '%已被其他人修改%', false),
    format('改形狀%s；共用的形狀%s；形狀版本 %s→%s、地標版本 %s→%s、共用的 %s→%s；舊版本號：%s', COALESCE('失敗：' || e1, '成功'),
           CASE WHEN moved THEN '跟著動' ELSE '沒動' END, gv, pg_temp.gver(gs), v1, pg_temp.ver(s1), v3, pg_temp.ver(s3), COALESCE(e2, '沒擋')));
END $$;

-- 171. 區塊形狀的檢查（0046；0083 起經 edit.shape）：自我交叉（8 字形）、不是面都擋，訊息看得懂
DO $$
DECLARE s1 bigint := pg_temp.tid('es1'); gs bigint; e_bad text; e_pt text;
BEGIN
  IF NOT pg_temp.has_0046(171, '編輯：區塊形狀的檢查') OR NOT pg_temp.need(171, '編輯：區塊形狀的檢查', 'es1') THEN RETURN; END IF;
  gs := pg_temp.site_of(s1);
  e_bad := pg_temp.app(format($q$UPDATE edit.shape SET base_version = %s,
    geom = pg_temp.w(ST_SetSRID('POLYGON((218400 2670400, 218600 2670600, 218600 2670400, 218400 2670600, 218400 2670400))'::geometry, 3826))
    WHERE id = %s AND feature_id = %s$q$, pg_temp.gver(gs), gs, s1));
  e_pt := pg_temp.app(format($q$UPDATE edit.shape SET base_version = %s, geom = %s WHERE id = %s AND feature_id = %s$q$,
    pg_temp.gver(gs), pg_temp.pt(218500, 2670500), gs, s1));
  INSERT INTO t_result VALUES (171, '編輯：區塊形狀自我交叉、不是面都擋（看得懂的訊息）',
    COALESCE(e_bad LIKE '形狀無效%' AND e_pt LIKE '%必須是面%', false),
    format('8 字形：%s；點：%s', COALESCE(e_bad, '沒擋'), COALESCE(e_pt, '沒擋')));
END $$;

-- 172. 分類不允許區塊（0046；0083 起經 edit.feature、edit.shape）：不允許區塊的分類（0058 起用測試分類，原本是設施分區）
--      加區塊當下就擋（加形狀時檢查分類允許的角色）；有區塊的地標改成這個分類，提交時的完整性檢查擋
DO $$
DECLARE s1 bigint := pg_temp.tid('es1'); x bigint; e_new text; e_chg text;
BEGIN
  IF NOT pg_temp.has_0046(172, '編輯：分類不允許區塊') OR NOT pg_temp.need(172, '編輯：分類不允許區塊', 'es1') THEN RETURN; END IF;
  x := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙分區區塊', 'LMK.ZQNOSITE', %s, 'anchor')$q$,
    pg_temp.pt(218700, 2670500)));
  e_new := CASE WHEN x IS NULL THEN '新增失敗：' || current_setting('t.err')
                ELSE pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'site', %s)$q$,
                       x, pg_temp.ver(x), pg_temp.box(218700, 2670500, 20))) END;
  e_chg := pg_temp.app(format($q$UPDATE edit.feature SET type_code = 'LMK.ZQNOSITE', base_version = %s WHERE id = %s$q$, pg_temp.ver(s1), s1));
  INSERT INTO t_result VALUES (172, '編輯：不允許區塊的分類不能有區塊（加區塊當下擋、有區塊的改分類提交時擋）',
    COALESCE(e_new LIKE '%不能有%' AND e_chg LIKE '%不允許%', false),
    format('加區塊：%s；改分類：%s', COALESCE(NULLIF(e_new, ''), '沒擋'), COALESCE(e_chg, '沒擋')));
END $$;

-- 173. 拿掉區塊（0046；0083 起經 edit.remove_shape）：只有區塊、沒有主點的地標（匯入的那批）——區塊是最後一個形狀，不能直接拿掉；
--      先加主點（編輯頁樹上的「＋ 增加點」）再拿掉區塊 → 區塊連結拿掉、區塊面留在 core.geom；舊的 edit.site 不在了
DO $$
DECLARE u bigint; gs bigint; e_last text; e_pt text; e_rm text; ok boolean;
BEGIN
  IF NOT pg_temp.has_0046(173, '編輯：拿掉區塊') THEN RETURN; END IF;
  EXECUTE format('INSERT INTO core.geom (geom, method_code) VALUES (%s, ''osm'') RETURNING id', pg_temp.box(218800, 2670500, 40)) INTO gs;
  INSERT INTO core.feature (name) VALUES ('冒煙只有區塊') RETURNING id INTO u;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (u, 'LMK.PUB.PARK', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (u, gs, 'site');
  e_last := pg_temp.app(format('SELECT edit.remove_shape(%s, %s, %s, %s)', u, pg_temp.ver(u), gs, pg_temp.gver(gs)));
  e_pt := pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'anchor', %s)$q$,
    u, pg_temp.ver(u), pg_temp.pt(218800, 2670500)));
  e_rm := pg_temp.app(format('SELECT edit.remove_shape(%s, %s, %s, %s)', u, pg_temp.ver(u), gs, pg_temp.gver(gs)));
  ok := e_pt IS NULL AND e_rm IS NULL AND pg_temp.site_of(u) IS NULL AND EXISTS (SELECT 1 FROM core.geom WHERE id = gs)
    AND EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = u AND role = 'anchor');
  INSERT INTO t_result VALUES (173, '編輯：只有區塊的地標不能直接拿掉區塊；先加主點再拿掉（區塊面保留）；舊的 edit.site 不在了',
    COALESCE(ok AND e_last LIKE '%最後一個形狀%' AND to_regclass('edit.site') IS NULL, false),
    format('直接拿掉：%s；加主點：%s；再拿掉：%s；edit.site %s', COALESCE(e_last, '沒擋'), COALESCE(e_pt, 'OK'), COALESCE(e_rm, 'OK'),
           CASE WHEN to_regclass('edit.site') IS NULL THEN '已拿掉' ELSE '還在' END));
END $$;

-- 174. 一個地標只有一個區塊面（0046 的唯一索引；多塊用 MultiPolygon）。
--      0082 起地標的區塊不限個數（使用者決定第 2 點，全面整合 U6a）：第二個區塊可以
DO $$
DECLARE s1 bigint := pg_temp.tid('es1'); g2 bigint; e text; u6 boolean;
BEGIN
  IF NOT pg_temp.has_0046(174, '一個地標只有一個區塊面') OR NOT pg_temp.need(174, '一個地標只有一個區塊面', 'es1') THEN RETURN; END IF;
  u6 := to_regprocedure('edit.set_located_in(bigint,bigint)') IS NOT NULL;
  IF u6 THEN
    EXECUTE format('INSERT INTO core.geom (geom, method_code) VALUES (%s, ''osm'') RETURNING id', pg_temp.box(218500, 2670700, 30)) INTO g2;
    BEGIN
      INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (s1, g2, 'site');
      SET CONSTRAINTS core.t95_integrity IMMEDIATE;
      SET CONSTRAINTS core.t95_integrity DEFERRED;
      e := NULL;
    EXCEPTION WHEN OTHERS THEN
      e := SQLERRM;
    END;
    INSERT INTO t_result VALUES (174, '地標的區塊不限個數（0082；第二個區塊可以）', e IS NULL, COALESCE(e, '第二個區塊可以'));
    RETURN;
  END IF;
  EXECUTE format('INSERT INTO core.geom (geom, method_code) VALUES (%s, ''osm'') RETURNING id', pg_temp.box(218500, 2670700, 30)) INTO g2;
  BEGIN
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (s1, g2, 'site');
    -- 0074 起由提交時的角色數量規則擋（原本是唯一索引立即擋）
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
    e := NULL;
  EXCEPTION WHEN OTHERS THEN
    e := SQLERRM;
  END;
  INSERT INTO t_result VALUES (174, '一個地標只有一個區塊面（第二個連結要擋）', e IS NOT NULL, COALESCE(e, '沒擋'));
END $$;

-- 175. 區塊、地標的舊路徑拿掉（0083）與選單（0046）：edit.landmark、edit.site 與它們的函式都不在了；
--      面的形狀檢查不給 PUBLIC、服務帳號；選單說不允許區塊的測試分類不能以區塊為範圍、中小學可以
INSERT INTO t_result
SELECT 175, '區塊：舊路徑都拿掉；面的形狀檢查不給 PUBLIC；選單的 allowsSite',
       CASE WHEN to_regprocedure('edit.set_located_in(bigint,bigint)') IS NULL THEN NULL ELSE count(*) FILTER (WHERE bad) = 0 END,
       CASE WHEN to_regprocedure('edit.set_located_in(bigint,bigint)') IS NULL THEN '0082 還沒套用'
            ELSE COALESCE('不符：' || string_agg(what, '、') FILTER (WHERE bad), '全部符合') END
FROM (
  SELECT o || ' 還在' AS what, to_regclass(o) IS NOT NULL AS bad
  FROM unnest(ARRAY['edit.landmark', 'edit.site']) o
  WHERE to_regprocedure('edit.set_located_in(bigint,bigint)') IS NOT NULL
  UNION ALL
  SELECT f || ' 還在', to_regprocedure(f) IS NOT NULL
  FROM unnest(ARRAY['edit.trg_landmark()', 'edit.trg_site()', 'edit.set_link(bigint,text,text,bigint,bigint)', 'edit.set_site(bigint,text,text,geometry)',
                    'edit.set_site_shape(bigint,geometry)', 'edit.link_footprint(bigint,bigint)', 'edit.check_has_geom(bigint)',
                    'edit.set_anchor(bigint,geometry)', 'edit.set_classes(bigint,text,text)', 'edit.check_face_free(bigint,bigint)',
                    'edit.bump_face_sharers(bigint)', 'edit.check_building_free(bigint)']) f
  WHERE to_regclass('edit.landmark') IS NULL   -- 0083 套用後才驗（0082 時舊路徑還在）
  UNION ALL
  SELECT r || ' 執行 edit.check_area', has_function_privilege(r, 'edit.check_area(geometry,text)', 'EXECUTE')
  FROM unnest(ARRAY['public', 'fgis_app', 'martin_ro', 'geoserver_rw']) r
  WHERE to_regprocedure('edit.set_located_in(bigint,bigint)') IS NOT NULL
  UNION ALL
  SELECT '選單 ' || (t ->> 'code') || ' allowsSite=' || COALESCE(t ->> 'allowsSite', '（沒有）'),
         (t ->> 'allowsSite') IS DISTINCT FROM CASE WHEN t ->> 'code' = 'LMK.ZQNOSITE' THEN 'false' ELSE 'true' END
  FROM jsonb_array_elements(edit.options() -> 'types') t
  WHERE to_regprocedure('edit.set_located_in(bigint,bigint)') IS NOT NULL AND t ->> 'code' IN ('LMK.ZQNOSITE', 'LMK.EDU.SCHOOL')
) x;

-- 176～183. 水系的編輯（0047；使用者 2026-10-19，決策紀錄第 17 條補充「開放水系的編輯」）。
--          0077 起走通用編輯（edit.feature、edit.shape、0076 的形狀操作；全面整合 U4a）；0077 還沒套用時記為無法驗證
CREATE FUNCTION pg_temp.has_0047(no int, item text) RETURNS boolean LANGUAGE plpgsql AS $f$
BEGIN
  IF to_regprocedure('edit.default_single(bigint,text,text)') IS NULL THEN
    INSERT INTO t_result VALUES (no, item, NULL, '0077 還沒套用');
    RETURN false;
  END IF;
  RETURN true;
END $f$;
-- 用通用編輯新增一筆水系（帶第一個形狀；extra 是多帶的欄位與值）
CREATE FUNCTION pg_temp.wnew(nm text, tc text, r text, g text, cols text DEFAULT '', vals text DEFAULT '') RETURNS bigint LANGUAGE sql AS $f$
  SELECT pg_temp.app_ins(format('INSERT INTO edit.feature (name, type_code, new_role, new_geom%s) VALUES (%L, %L, %L, %s%s)', cols, nm, tc, r, g, vals))
$f$;
CREATE FUNCTION pg_temp.mls(x float8, y float8) RETURNS text LANGUAGE sql IMMUTABLE AS $f$
  SELECT format('pg_temp.w(ST_GeomFromText(''MULTILINESTRING((%s %s, %s %s), (%s %s, %s %s))'', 3826))', x, y, x + 100, y, x + 100, y, x + 200, y + 50)
$f$;
CREATE FUNCTION pg_temp.wgeom(p bigint, r text) RETURNS bigint LANGUAGE sql STABLE AS $f$
  SELECT geom_id FROM core.feature_geom WHERE feature_id = p AND role = r ORDER BY geom_id LIMIT 1
$f$;

-- 176. 新增水系（0047；0077 起是 edit.feature）：畫線建立河川（2 段的 MultiLineString、人工數化、出現在 pub.water_line）；畫面建立池塘；
--      水系標成可以用通用編輯寫入；沒畫形狀擋；還沒改走通用編輯的（地標；0082 起地標也搬過來，改用交通）擋（看得懂的訊息）；
--      0085 起交通也打開，內建圖層沒有還不能寫的：交通的那一筆照樣建得起來
DO $$
DECLARE w1 bigint; w2 bigint; e_none text; e_cls text; ok1 boolean; ok2 boolean;
BEGIN
  IF NOT pg_temp.has_0047(176, '編輯：新增水系') THEN RETURN; END IF;
  w1 := pg_temp.wnew('冒煙溪', 'WTR.9510100', 'centerline', pg_temp.mls(219000, 2671000));
  ok1 := w1 IS NOT NULL AND core.is_water(w1) AND (SELECT generic FROM edit.feature WHERE id = w1)
     AND EXISTS (SELECT 1 FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
                 WHERE fg.feature_id = w1 AND fg.role = 'centerline' AND g.method_code = 'manual_digitize'
                   AND ST_GeometryType(g.geom) = 'ST_MultiLineString' AND ST_NumGeometries(g.geom) = 2)
     AND EXISTS (SELECT 1 FROM pub.water_line WHERE id = w1);
  w2 := pg_temp.wnew('冒煙池', 'WTR.9520200', 'surface', pg_temp.box(219000, 2671300, 30));
  ok2 := w2 IS NOT NULL AND EXISTS (SELECT 1 FROM pub.water_area WHERE id = w2);
  IF ok1 THEN PERFORM set_config('t.ew1', w1::text, true); END IF;
  IF ok2 THEN PERFORM set_config('t.ew2', w2::text, true); END IF;
  PERFORM pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code) VALUES ('冒煙沒有形狀', 'WTR.9510100')$q$);
  e_none := current_setting('t.err');
  PERFORM pg_temp.wnew('冒煙交通當水系', 'TRN.9420600', 'centerline', pg_temp.mls(219000, 2671500));   -- 0082 起地標也走通用編輯
  e_cls := current_setting('t.err');
  INSERT INTO t_result VALUES (176, '編輯：新增水系（畫線、畫面；通用編輯）；沒有形狀、還沒改走通用編輯的都擋',
    COALESCE(ok1 AND ok2 AND e_none LIKE '%請在地圖上畫出形狀%'
             AND CASE WHEN to_regclass('core.route_member') IS NULL THEN COALESCE(e_cls, '') = '' ELSE e_cls LIKE '%還沒改走通用編輯%' END, false),
    format('河川%s；池塘%s；沒有形狀：%s；主分類：%s', CASE WHEN ok1 THEN '成功' ELSE '不符' END, CASE WHEN ok2 THEN '成功' ELSE '不符' END,
           COALESCE(NULLIF(e_none, ''), '沒擋'), COALESCE(NULLIF(e_cls, ''), '沒擋')));
END $$;

-- 177. 改水系線的形狀（0047；0077 起是 edit.shape）：比對形狀自己的版本號、形狀版本 +1；圖徵的版本號不變、最後修改者換成改的人；舊版本號要擋
DO $$
DECLARE w1 bigint := pg_temp.tid('ew1'); g bigint; v int; fv int; e1 text; e2 text; moved boolean;
BEGIN
  IF NOT pg_temp.has_0047(177, '編輯：改水系線') OR NOT pg_temp.need(177, '編輯：改水系線', 'ew1') THEN RETURN; END IF;
  g := pg_temp.wgeom(w1, 'centerline');
  v := pg_temp.gver(g);
  fv := pg_temp.ver(w1);
  e1 := pg_temp.app(format($q$UPDATE edit.shape SET geom = pg_temp.tr(geom, 3, 0), base_version = %s WHERE id = %s AND feature_id = %s$q$, v, g, w1), 'smoke.other');
  moved := abs(ST_XMin(pg_temp.m((SELECT geom FROM core.geom WHERE id = g))) - 219003) < 0.001;
  e2 := pg_temp.app(format($q$UPDATE edit.shape SET geom = pg_temp.tr(geom, 3, 0), base_version = %s WHERE id = %s AND feature_id = %s$q$, v, g, w1));
  INSERT INTO t_result VALUES (177, '編輯：改水系線（形狀版本 +1、圖徵版本不變、最後修改者換人；舊版本號擋下）',
    e1 IS NULL AND moved AND pg_temp.gver(g) = v + 1 AND pg_temp.ver(w1) = fv
    AND (SELECT updated_by FROM core.feature WHERE id = w1) = 'smoke.other' AND COALESCE(e2, '') LIKE '%已被其他人修改%',
    format('改形狀%s；%s；形狀版本 %s→%s；圖徵版本 %s→%s、最後修改者 %s；舊版本號：%s', COALESCE('失敗：' || e1, '成功'),
           CASE WHEN moved THEN '動了' ELSE '沒動' END, v, pg_temp.gver(g), fv, pg_temp.ver(w1),
           (SELECT updated_by FROM core.feature WHERE id = w1), COALESCE(e2, '沒擋')));
END $$;

-- 178. 水系形狀的檢查與限制（0047；0077 起是 edit.shape）：面自我交叉擋（形狀無效）、線送點擋；後端不能直接刪（沒有 DELETE 權限，要用 edit.remove_shape）；
--      同一角色可以有多個形狀（0077，使用者決定第 2 點）：再加一條中心線可以，拿掉它（edit.remove_shape）也可以
DO $$
DECLARE w1 bigint := pg_temp.tid('ew1'); w2 bigint := pg_temp.tid('ew2'); ga bigint; gl bigint; g2 bigint; n2 int; e_bad text; e_pt text; e_del text; e_ins text; e_rm text;
BEGIN
  IF NOT pg_temp.has_0047(178, '編輯：水系形狀的檢查') OR NOT pg_temp.need(178, '編輯：水系形狀的檢查', 'ew1', 'ew2') THEN RETURN; END IF;
  ga := pg_temp.wgeom(w2, 'surface');
  gl := pg_temp.wgeom(w1, 'centerline');
  e_bad := pg_temp.app(format($q$UPDATE edit.shape SET base_version = %s,
    geom = pg_temp.w(ST_SetSRID('POLYGON((218900 2671200, 219100 2671400, 219100 2671200, 218900 2671400, 218900 2671200))'::geometry, 3826))
    WHERE id = %s AND feature_id = %s$q$, pg_temp.gver(ga), ga, w2));
  e_pt := pg_temp.app(format($q$UPDATE edit.shape SET base_version = %s, geom = %s WHERE id = %s AND feature_id = %s$q$, pg_temp.gver(gl), pg_temp.pt(219000, 2671000), gl, w1));
  e_del := pg_temp.app(format('DELETE FROM edit.shape WHERE id = %s AND feature_id = %s', gl, w1));
  e_ins := pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'centerline', %s)$q$,
                              w1, pg_temp.ver(w1), pg_temp.mls(219000, 2671700)));
  SELECT count(*), max(geom_id) INTO n2, g2 FROM core.feature_geom WHERE feature_id = w1 AND role = 'centerline';
  e_rm := pg_temp.app(format('SELECT edit.remove_shape(%s, %s, %s, %s)', w1, pg_temp.ver(w1), g2, pg_temp.gver(g2)));
  INSERT INTO t_result VALUES (178, '編輯：水系面自我交叉、線送點、直接刪除都擋；同一角色可以再加一條線、也能拿掉',
    COALESCE(e_bad LIKE '形狀無效%' AND e_pt LIKE '%的形狀必須是線%' AND e_del LIKE '%permission denied%' AND e_ins IS NULL AND n2 = 2 AND e_rm IS NULL, false)
    AND (SELECT count(*) FROM core.feature_geom WHERE feature_id = w1 AND role = 'centerline') = 1 AND pg_temp.wgeom(w1, 'centerline') = gl,
    format('8 字形：%s；點：%s；刪除：%s；再加一條：%s（%s 條）；拿掉：%s', COALESCE(e_bad, '沒擋'), COALESCE(e_pt, '沒擋'), COALESCE(e_del, '沒擋'),
           COALESCE(e_ins, '成功'), n2, COALESCE(e_rm, '成功')));
END $$;

-- 179. 水系的屬性（0047；0077 起是 edit.feature）：改名舊名存成歷史名稱、版本號 +1；刪除＝改為已消失（資料保留）
DO $$
DECLARE w1 bigint := pg_temp.tid('ew1'); w2 bigint := pg_temp.tid('ew2'); v int; e1 text; e2 text;
BEGIN
  IF NOT pg_temp.has_0047(179, '編輯：水系的屬性') OR NOT pg_temp.need(179, '編輯：水系的屬性', 'ew1', 'ew2') THEN RETURN; END IF;
  v := pg_temp.ver(w1);
  e1 := pg_temp.app(format($q$UPDATE edit.feature SET name = '冒煙溪二', base_version = %s WHERE id = %s$q$, v, w1));
  e2 := pg_temp.app(format('DELETE FROM edit.feature WHERE id = %s', w2));
  INSERT INTO t_result VALUES (179, '編輯：水系改名留舊名、版本號 +1；刪除改為已消失',
    e1 IS NULL AND e2 IS NULL AND pg_temp.ver(w1) = v + 1
    AND EXISTS (SELECT 1 FROM core.feature_name WHERE feature_id = w1 AND name = '冒煙溪' AND name_type = 'historical')
    AND (SELECT status FROM core.feature WHERE id = w2) = 'demolished' AND EXISTS (SELECT 1 FROM core.feature WHERE id = w2),
    format('改名%s（版本 %s→%s）；刪除%s（狀態 %s）', COALESCE('失敗：' || e1, '成功'), v, pg_temp.ver(w1),
           COALESCE('失敗：' || e2, '成功'), (SELECT status FROM core.feature WHERE id = w2)));
END $$;

-- 180. 拆開水系（0047；0077 起是 edit.shape_split；使用者選「選要拆出去的段或塊，其餘不動」）：拿走 2 段裡的第 2 段 → 新的一筆有 1 段、原本的剩 1 段；
--      新的一筆複製名稱、分類，以「拆自」連回原本的；原本的版本號 +1。全部拿走、舊版本號都擋
DO $$
DECLARE w1 bigint := pg_temp.tid('ew1'); g bigint; nw bigint; e_all text; e_ok text; e_old text; fv int;
BEGIN
  IF NOT pg_temp.has_0047(180, '編輯：拆開水系') OR NOT pg_temp.need(180, '編輯：拆開水系', 'ew1') THEN RETURN; END IF;
  g := pg_temp.wgeom(w1, 'centerline');
  e_all := pg_temp.app(format($q$SELECT edit.shape_split(%s, %s, '[{"geomId": %s, "version": %s, "parts": [1, 2]}]')$q$, w1, pg_temp.ver(w1), g, pg_temp.gver(g)));
  e_old := pg_temp.app(format($q$SELECT edit.shape_split(%s, %s, '[{"geomId": %s, "version": %s, "parts": [2]}]')$q$, w1, pg_temp.ver(w1), g, pg_temp.gver(g) - 1));
  fv := pg_temp.ver(w1);
  e_ok := pg_temp.app(format($q$SELECT edit.shape_split(%s, %s, '[{"geomId": %s, "version": %s, "parts": [2]}]')$q$, w1, fv, g, pg_temp.gver(g)));
  SELECT from_feature INTO nw FROM core.feature_relation WHERE to_feature = w1 AND rel_type = 'split_from' AND valid_to IS NULL;
  INSERT INTO t_result VALUES (180, '編輯：拆開水系（拿走 1 段成新的一筆、拆自關係、複製名稱分類）；全部拿走、舊版本號都擋',
    e_ok IS NULL AND nw IS NOT NULL
    AND ST_NumGeometries((SELECT geom FROM core.geom WHERE id = g)) = 1
    AND ST_NumGeometries((SELECT geom FROM core.geom WHERE id = pg_temp.wgeom(nw, 'centerline'))) = 1
    AND (SELECT name FROM core.feature WHERE id = nw) = (SELECT name FROM core.feature WHERE id = w1)
    AND EXISTS (SELECT 1 FROM core.feature_class WHERE feature_id = nw AND is_primary AND type_code = 'WTR.9510100')
    AND pg_temp.ver(w1) = fv + 1
    AND COALESCE(e_all, '') LIKE '%全部都拆出去了%' AND COALESCE(e_old, '') LIKE '%已被其他人修改%',
    format('拆開%s（新的一筆 %s）；全部拿走：%s；舊版本號：%s', COALESCE('失敗：' || e_ok, '成功'), COALESCE(nw::text, '沒有'),
           COALESCE(e_all, '沒擋'), COALESCE(e_old, '沒擋')));
END $$;

-- 181、197～199、211、212 用：0059 套用了沒有；建一筆有中心線與河道面的水系（192 起也用）
CREATE FUNCTION pg_temp.has_0059(no int, item text) RETURNS boolean LANGUAGE plpgsql AS $f$
BEGIN
  IF to_regprocedure('edit.clone_feature(bigint)') IS NULL THEN
    INSERT INTO t_result VALUES (no, item, NULL, '0059 還沒套用');
    RETURN false;
  END IF;
  RETURN true;
END $f$;
CREATE FUNCTION pg_temp.mkwater(line text, area text) RETURNS bigint LANGUAGE plpgsql AS $f$
DECLARE f bigint; g bigint;
BEGIN
  PERFORM set_config('fgis.source', 'test:smoke', true);
  INSERT INTO core.feature (name) VALUES ('測試-Claude-切中心線') RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'WTR.9510100', true);
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_Multi(ST_GeomFromText(line, 3826))), 'osm') RETURNING id INTO g;
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'centerline');
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_Multi(ST_GeomFromText(area, 3826))), 'osm') RETURNING id INTO g;
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'surface');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  RETURN f;
END $f$;

-- 181. 接合不同筆的線＝Merge（0059；0077 起是 edit.shape_join；決策紀錄第 26 條 2026-10-29 補充）：
--      水系同一角色不限個數（0077）時後選那筆的面搬成另一個形狀；這裡暫時設河川的面最多 1 個，驗沒有空位時的聯集：
--      後選那筆的面併進保留那筆（兩塊相接 → 聯集成一塊）、
--      合成紀錄記在 core.geom_dissolved；保留那筆沒有主點，後選那筆的主點搬過去；後選那筆已合併、記「合併至」、名稱與外部識別碼不帶過來、不寫合併紀錄；底下還有 Group 子圖徵的擋下
DO $$
DECLARE wa bigint; wb bigint; wc bigint; ga bigint; gb bigint; sa bigint; sb bigint; pb bigint; n_rec int; e_grp text; e_m text; ok boolean;
BEGIN
  IF NOT pg_temp.has_0059(181, '接合不同筆＝Merge') THEN RETURN; END IF;
  wa := pg_temp.mkwater('LINESTRING(159000 2455000, 159100 2455000)',
                        'POLYGON((159000 2455100, 159100 2455100, 159100 2455120, 159000 2455120, 159000 2455100))');
  wb := pg_temp.mkwater('LINESTRING(159100 2455000, 159200 2455000)',
                        'POLYGON((159100 2455100, 159200 2455100, 159200 2455120, 159100 2455120, 159100 2455100))');
  wc := pg_temp.mkwater('LINESTRING(159300 2455000, 159400 2455000)',
                        'POLYGON((159300 2455100, 159310 2455100, 159310 2455110, 159300 2455110, 159300 2455100))');
  UPDATE core.feature SET name = '冒煙Merge乙' WHERE id = wb;
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('POINT(159150 2455110)', 3826)), 'osm') RETURNING id INTO pb;
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (wb, pb, 'anchor');
  INSERT INTO core.external_id (scheme, external_id, source_code, feature_id) VALUES ('FGIS_TRNWTR', 'smoke|merge-b', 'H03', wb);
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (wc, wb, 'grouped_in');
  ga := pg_temp.wgeom(wa, 'centerline'); gb := pg_temp.wgeom(wb, 'centerline');
  sa := pg_temp.wgeom(wa, 'surface');    sb := pg_temp.wgeom(wb, 'surface');
  SELECT count(*) INTO n_rec FROM core.merge_record;
  INSERT INTO core.type_role_rule (type_code, role, max_n, note) VALUES ('WTR.9510100', 'surface', 1, '冒煙測試第 181 項：沒有空位時聯集');
  -- 乙底下還有 Group 子圖徵（丙）：擋下
  e_grp := pg_temp.app(format($q$SELECT edit.shape_join(%s, %s, %s, %s, %s, %s, pg_temp.w(ST_GeomFromText(%L, 3826)), %s, %s)$q$,
           wa, ga, pg_temp.gver(ga), wb, gb, pg_temp.gver(gb), 'MULTILINESTRING((159000 2455000, 159100 2455000, 159200 2455000))', pg_temp.ver(wa), pg_temp.ver(wb)));
  UPDATE core.feature_relation SET valid_to = core.today_tw() WHERE from_feature = wc AND to_feature = wb AND rel_type = 'grouped_in';
  e_m := pg_temp.app(format($q$SELECT edit.shape_join(%s, %s, %s, %s, %s, %s, pg_temp.w(ST_GeomFromText(%L, 3826)), %s, %s)$q$,
         wa, ga, pg_temp.gver(ga), wb, gb, pg_temp.gver(gb), 'MULTILINESTRING((159000 2455000, 159100 2455000, 159200 2455000))', pg_temp.ver(wa), pg_temp.ver(wb)));
  DELETE FROM core.type_role_rule WHERE type_code = 'WTR.9510100' AND role = 'surface';
  ok := e_m IS NULL
    AND (SELECT status FROM core.feature WHERE id = wb) = 'merged'
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = wb)
    AND (SELECT count(*) FROM core.feature_geom WHERE feature_id = wa AND role = 'surface') = 1
    AND (SELECT ST_NumGeometries(geom) = 1 AND abs(ST_Area(pg_temp.m(geom)) - 4000) < 0.01 FROM core.geom WHERE id = sa)
    AND EXISTS (SELECT 1 FROM core.geom_dissolved WHERE geom_id = sa AND from_geom_id = sb AND from_feature_id = wb AND abs(area_m2 - 2000) < 0.01)
    AND EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = wa AND geom_id = pb AND role = 'anchor')   -- 保留那筆沒有主點：搬過去
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = wb AND to_feature = wa AND rel_type = 'merged_into' AND valid_to IS NULL)
    AND NOT EXISTS (SELECT 1 FROM core.feature_name WHERE feature_id = wa AND name = '冒煙Merge乙')
    AND EXISTS (SELECT 1 FROM core.external_id WHERE external_id = 'smoke|merge-b' AND feature_id = wb)
    AND (SELECT count(*) FROM core.merge_record) = n_rec;
  INSERT INTO t_result VALUES (181, '接合不同筆＝Merge：面聯集進保留那筆、後選那筆已合併並記合併至、名稱與識別碼不帶過來、不寫合併紀錄；有 Group 子圖徵擋',
    COALESCE(ok AND e_grp LIKE '%Group 的子圖徵%', false),
    format('Merge：%s；面 %s 塊、%s m²；有子圖徵：%s', COALESCE('失敗：' || e_m, CASE WHEN ok THEN '成功' ELSE '結果不符' END),
           (SELECT ST_NumGeometries(geom) FROM core.geom WHERE id = sa), (SELECT round(ST_Area(pg_temp.m(geom))::numeric, 1) FROM core.geom WHERE id = sa),
           COALESCE(NULLIF(e_grp, ''), '沒擋')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (181, '接合不同筆＝Merge', false, SQLERRM);
END $$;

-- 182. 水系的舊路徑已拿掉（0077，全面整合 U4a）：edit.water 三個 view 與專用函式都不在；
--      單線預設的函式（edit.default_single）不給任何角色（在以擁有者身分執行的觸發器裡呼叫）
INSERT INTO t_result
SELECT 182, '水系：舊的 edit view 與專用函式已拿掉；單線預設的函式不給任何角色',
       CASE WHEN to_regprocedure('edit.default_single(bigint,text,text)') IS NULL THEN NULL ELSE count(*) FILTER (WHERE bad) = 0 END,
       CASE WHEN to_regprocedure('edit.default_single(bigint,text,text)') IS NULL THEN '0077 還沒套用'
            ELSE COALESCE('不符：' || string_agg(what, '、') FILTER (WHERE bad), '全部符合') END
FROM (
  SELECT v || ' 還在' AS what, to_regclass(v) IS NOT NULL AS bad
  FROM unnest(ARRAY['edit.water', 'edit.water_line', 'edit.water_area']) v
  UNION ALL
  SELECT f || ' 還在', to_regprocedure(f) IS NOT NULL
  FROM unnest(ARRAY['edit.split_water(bigint,integer,jsonb)', 'edit.cut_water_line(bigint,integer,geometry,geometry)',
                    'edit.join_water_lines(bigint,integer,bigint,integer,geometry,integer,integer)',
                    'edit.collect_water_lines(bigint,integer,bigint,integer,integer,integer)', 'edit.add_water_geom(bigint,text,geometry)',
                    'edit.water_line_link(bigint,text)', 'edit.trg_water()', 'edit.trg_water_geom()']) f
  UNION ALL
  SELECT r || ' 執行 edit.default_single', has_function_privilege(r, 'edit.default_single(bigint,text,text)', 'EXECUTE')
  FROM unnest(ARRAY['public', 'fgis_app', 'martin_ro', 'geoserver_rw']) r
  WHERE to_regprocedure('edit.default_single(bigint,text,text)') IS NOT NULL
) x;

-- 183. 選單（0077）：layerTypes 有水系的分類（編輯圖層都是 water、河川有中心線與面）；還沒改走通用編輯的地標、交通不在；waterTypes 拿掉
--      0079 起建物改走通用編輯：建物的分類要在，圖層都是 building；0082 起地標也在（主點 landmark_point、區塊 landmark_area），只剩交通不在；
--      0085 起交通也在（第 242 項驗）
INSERT INTO t_result
SELECT 183, '選單：layerTypes 有水系的分類（圖層 water）、建物的分類（圖層 building，0079）；交通不在（地標 0082 起在）；沒有 waterTypes',
       CASE WHEN to_regprocedure('edit.default_single(bigint,text,text)') IS NULL THEN NULL
            ELSE n_wtr > 0 AND n_layer = 0 AND has_river AND n_builtin = 0 AND NOT has_old
                 AND (to_regclass('pub.building_part') IS NULL OR (n_str > 0 AND n_str_layer = 0)) END,
       CASE WHEN to_regprocedure('edit.default_single(bigint,text,text)') IS NULL THEN '0077 還沒套用'
            ELSE format('水系 %s 個（圖層不是 water 的 %s 個）、河川%s；建物 %s 個（圖層不是 building 的 %s 個）；還沒搬過來的 %s 個；waterTypes %s',
                        n_wtr, n_layer, CASE WHEN has_river THEN '有' ELSE '沒有' END, n_str, n_str_layer, n_builtin,
                        CASE WHEN has_old THEN '還在' ELSE '拿掉了' END) END
FROM (SELECT
  (SELECT count(*) FROM jsonb_array_elements(lt) t WHERE t ->> 'code' LIKE 'WTR%') AS n_wtr,
  (SELECT count(*) FROM jsonb_array_elements(lt) t WHERE t ->> 'code' LIKE 'WTR%' AND t ->> 'layer' IS DISTINCT FROM 'water') AS n_layer,
  EXISTS (SELECT 1 FROM jsonb_array_elements(lt) t
          WHERE t ->> 'code' = 'WTR.9510100' AND t -> 'roles' ? 'centerline' AND t -> 'roles' ? 'surface') AS has_river,
  (SELECT count(*) FROM jsonb_array_elements(lt) t WHERE (split_part(t ->> 'code', '.', 1) = 'TRN' AND NOT to_regclass('core.route_member') IS NULL)   -- 0085 起交通在
      OR (split_part(t ->> 'code', '.', 1) = 'LMK' AND to_regprocedure('edit.set_located_in(bigint,bigint)') IS NULL)) AS n_builtin,   -- 0082 起地標在
  (SELECT count(*) FROM jsonb_array_elements(lt) t WHERE t ->> 'code' LIKE 'STR%') AS n_str,
  (SELECT count(*) FROM jsonb_array_elements(lt) t WHERE t ->> 'code' LIKE 'STR%' AND t ->> 'layer' IS DISTINCT FROM 'building') AS n_str_layer,
  has_wt AS has_old
  -- 改壞 options_no_layer_types 時 layerTypes 是 null：當成空的（不讓整支測試報錯）
  FROM (SELECT CASE jsonb_typeof(o -> 'layerTypes') WHEN 'array' THEN o -> 'layerTypes' ELSE '[]'::jsonb END AS lt, o ? 'waterTypes' AS has_wt
        FROM (SELECT edit.options() AS o) o0) oo
) x;

-- 184. 樣式擴充的欄位（0048）：線型、填充透明度、雙線、流向箭頭（只有線樣式）、SVG 圖示＋外框色＋大小；
--      合法的通過、不合法的擋下；既有樣式全部通過
DO $$
DECLARE good jsonb[] := ARRAY[
    jsonb_build_object('k', 'line', 's', '{"stroke": "#2266aa", "strokeWidth": 1, "dash": "dash", "casing": {"color": "#ffffff", "width": 3},
                                          "arrow": {"color": "#2266aa", "halo": "#ffffff", "size": 14, "spacing": 120, "offset": 6}}'::jsonb),
    jsonb_build_object('k', 'fill', 's', '{"fill": "#aabbcc", "fillOpacity": 0.4, "stroke": "#334455", "dash": "dashdot"}'::jsonb),
    jsonb_build_object('k', 'fill', 's', '{"fill": "#aabbcc", "dash": "dot", "casing": {"color": "#000000"}}'::jsonb),
    jsonb_build_object('k', 'symbol', 's', '{"icon": "svg:zq.smoke.icon", "color": "#ffffff", "outline": "#cc0000", "size": 20}'::jsonb)
  ];
  bad jsonb[] := ARRAY[
    jsonb_build_object('k', 'line', 's', '{"stroke": "#2266aa", "dash": "wavy"}'::jsonb),
    jsonb_build_object('k', 'fill', 's', '{"fill": "#aabbcc", "fillOpacity": 1.5}'::jsonb),
    jsonb_build_object('k', 'fill', 's', '{"fill": "#aabbcc", "arrow": {"color": "#000000"}}'::jsonb),
    jsonb_build_object('k', 'line', 's', '{"stroke": "#2266aa", "arrow": {"color": "#000000", "spacing": 5}}'::jsonb),
    jsonb_build_object('k', 'line', 's', '{"stroke": "#2266aa", "arrow": {"size": 12}}'::jsonb),
    jsonb_build_object('k', 'line', 's', '{"stroke": "#2266aa", "casing": {"color": "white"}}'::jsonb),
    jsonb_build_object('k', 'line', 's', '{"stroke": "#2266aa", "casing": {"color": "#ffffff", "blur": 2}}'::jsonb),
    jsonb_build_object('k', 'symbol', 's', '{"icon": "dot", "color": "#aabbcc", "outline": "white"}'::jsonb),
    jsonb_build_object('k', 'symbol', 's', '{"icon": "svg:Bad Key", "color": "#aabbcc"}'::jsonb),
    jsonb_build_object('k', 'symbol', 's', '{"icon": "dot", "color": "#aabbcc", "size": 100}'::jsonb)
  ];
  x jsonb; n_good int := 0; n_bad int := 0; n_existing int;
BEGIN
  IF to_regclass('core.map_icon') IS NULL THEN
    INSERT INTO t_result VALUES (184, '樣式擴充的欄位', NULL, '0048 還沒套用');
    RETURN;
  END IF;
  FOREACH x IN ARRAY good LOOP IF core.map_style_valid(x ->> 'k', x -> 's') THEN n_good := n_good + 1; END IF; END LOOP;
  FOREACH x IN ARRAY bad LOOP IF NOT COALESCE(core.map_style_valid(x ->> 'k', x -> 's'), false) THEN n_bad := n_bad + 1; END IF; END LOOP;
  SELECT count(*) INTO n_existing FROM core.map_style WHERE NOT COALESCE(core.map_style_valid(kind, style), false);
  INSERT INTO t_result VALUES (184, '樣式擴充：線型、透明度、雙線、箭頭（只有線）、SVG 圖示的合法值通過、不合法的擋下；既有樣式都通過',
    n_good = array_length(good, 1) AND n_bad = array_length(bad, 1) AND n_existing = 0,
    format('合法通過 %s／%s；不合法擋下 %s／%s；既有不合格 %s 個', n_good, array_length(good, 1), n_bad, array_length(bad, 1), n_existing));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (184, '樣式擴充的欄位', false, SQLERRM);
END $$;

-- 185. 圖示（0048）：帶程式、連結、內嵌文件、太大的 SVG 直接寫入也擋；後台存圖示記版本與管理者；
--      樣式指到不存在的圖示擋；還有樣式在用的圖示不能刪（直接 DELETE 也擋）；沒人用的可以刪；樣式表帶圖示、改圖示版本標記會變
DO $$
DECLARE ok_svg text := '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="M4 4h16v16H4z"/></svg>';
  bad_svgs text[] := ARRAY[
    '<svg viewBox="0 0 24 24"><script>alert(1)</script></svg>',
    '<svg viewBox="0 0 24 24" onload="alert(1)"><path d="M0 0h1"/></svg>',
    '<svg viewBox="0 0 24 24"><use xlink:href="#a"/></svg>',
    '<svg viewBox="0 0 24 24"><foreignObject><p>x</p></foreignObject></svg>',
    '<svg viewBox="0 0 24 24"><style>path{fill:red}</style></svg>',
    '<svg viewBox="0 0 24 24"><path style="fill:url(https://x.example/a)" d="M0 0"/></svg>',
    '<div><svg viewBox="0 0 24 24"></svg></div>',
    '<svg viewBox="0 0 24 24"><path d="' || repeat('M0 0h1', 4000) || '"/></svg>'
  ];
  x text; i int := 0; n_rej int := 0; e_save text; e_upd text; v1 int; v2 int; n_log int;
  e_missing text; e_use text; e_del_used text; e_sql_del text; e_del_free text; has_icon boolean; t0 text; t1 text;
BEGIN
  IF to_regclass('core.map_icon') IS NULL THEN
    INSERT INTO t_result VALUES (185, '圖示', NULL, '0048 還沒套用');
    RETURN;
  END IF;
  FOREACH x IN ARRAY bad_svgs LOOP
    i := i + 1;
    BEGIN
      INSERT INTO core.map_icon (icon_key, name_zh, svg) VALUES ('zq.smoke.bad' || i, '壞', x);
    EXCEPTION WHEN check_violation THEN n_rej := n_rej + 1;
    END;
  END LOOP;
  SELECT etag INTO t0 FROM api.map_style();
  e_save := pg_temp.app(format('SELECT admin.save_icon(%L, %L, %L)', 'zq.smoke.icon', '測試圖示', ok_svg), 'smoke.admin');
  SELECT version INTO v1 FROM core.map_icon WHERE icon_key = 'zq.smoke.icon';
  e_upd := pg_temp.app(format('SELECT admin.save_icon(%L, %L, %L)', 'zq.smoke.icon', '測試圖示二',
                              replace(ok_svg, 'M4 4h16v16H4z', 'M2 2h20v20H2z')), 'smoke.admin');
  SELECT version INTO v2 FROM core.map_icon WHERE icon_key = 'zq.smoke.icon';
  SELECT count(*) INTO n_log FROM core.change_log WHERE table_name = 'core.map_icon' AND changed_by = 'smoke.admin';
  SELECT (icons ? 'zq.smoke.icon'), etag INTO has_icon, t1 FROM api.map_style();
  e_missing := pg_temp.app($q$SELECT admin.add_style('zq.smoke.sym0', 'symbol', '{"icon": "svg:zq.smoke.nope", "color": "#aa0000"}'::jsonb)$q$, 'smoke.admin');
  e_use := pg_temp.app($q$SELECT admin.add_style('zq.smoke.sym1', 'symbol', '{"icon": "svg:zq.smoke.icon", "color": "#ffffff", "outline": "#aa0000", "size": 18}'::jsonb)$q$, 'smoke.admin');
  e_del_used := pg_temp.app($q$SELECT admin.delete_icon('zq.smoke.icon')$q$, 'smoke.admin');
  BEGIN
    DELETE FROM core.map_icon WHERE icon_key = 'zq.smoke.icon';
  EXCEPTION WHEN check_violation THEN e_sql_del := SQLERRM;
  END;
  PERFORM pg_temp.app(format('SELECT admin.save_icon(%L, %L, %L)', 'zq.smoke.free', '沒人用', ok_svg), 'smoke.admin');
  e_del_free := pg_temp.app($q$SELECT admin.delete_icon('zq.smoke.free')$q$, 'smoke.admin');
  INSERT INTO t_result VALUES (185, '圖示：壞 SVG 擋下；存圖示記版本與管理者；指到不存在的圖示、刪有人用的圖示都擋；樣式表帶圖示、版本標記會變',
    n_rej = array_length(bad_svgs, 1) AND e_save IS NULL AND e_upd IS NULL AND v1 = 1 AND v2 = 2 AND n_log >= 2
      AND COALESCE(has_icon, false) AND COALESCE(t0 <> t1, false)
      AND COALESCE(e_missing LIKE '%不存在的圖示%', false) AND e_use IS NULL
      AND COALESCE(e_del_used LIKE '%還有樣式在用%', false) AND COALESCE(e_sql_del LIKE '%還有樣式在用%', false)
      AND e_del_free IS NULL AND NOT EXISTS (SELECT 1 FROM core.map_icon WHERE icon_key = 'zq.smoke.free'),
    format('壞 SVG 擋下 %s／%s；存：%s（版本 %s → %s、紀錄 %s 筆）；樣式表%s帶圖示、版本標記%s；不存在的圖示：%s；用圖示：%s；刪有人用的：%s／直接刪：%s；刪沒人用的：%s',
      n_rej, array_length(bad_svgs, 1), COALESCE(e_save || e_upd, '成功'), v1, v2, n_log, CASE WHEN has_icon THEN '' ELSE '沒' END,
      CASE WHEN t0 <> t1 THEN '變了' ELSE '沒變' END, COALESCE(e_missing, '（沒擋）'), COALESCE(e_use, '成功'),
      COALESCE(e_del_used, '（沒擋）'), COALESCE(e_sql_del, '（沒擋）'), COALESCE(e_del_free, '成功')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (185, '圖示', false, SQLERRM);
END $$;

-- 186. 圖示的權限（0048）：只有後端能執行後台的圖示函式；圖示表誰都不能直接讀寫；新的檢查函式不開放給 PUBLIC
INSERT INTO t_result
SELECT 186, '權限：圖示函式只給後端；圖示表不給服務帳號；新函式收回 PUBLIC',
       CASE WHEN to_regclass('core.map_icon') IS NULL THEN NULL ELSE count(*) FILTER (WHERE bad) = 0 END,
       CASE WHEN to_regclass('core.map_icon') IS NULL THEN '0048 還沒套用'
            ELSE COALESCE('不符：' || string_agg(what, '、') FILTER (WHERE bad), '全部符合') END
FROM (
  SELECT r || ' 執行 ' || f AS what, has_function_privilege(r, f, 'EXECUTE') <> (r = 'fgis_app' AND f LIKE 'admin.%') AS bad
  FROM unnest(ARRAY['admin.icons()', 'admin.save_icon(text,text,text)', 'admin.delete_icon(text)',
                    'core.style_hex_ok(jsonb)', 'core.style_num_ok(jsonb,numeric,numeric)', 'core.map_icon_svg_ok(text)',
                    'core.trg_map_style_icon()']) f
  CROSS JOIN unnest(ARRAY['public', 'fgis_app', 'martin_ro', 'geoserver_rw']) r
  WHERE to_regclass('core.map_icon') IS NOT NULL
  UNION ALL
  SELECT r || ' ' || p || ' core.map_icon', has_table_privilege(r, 'core.map_icon', p)
  FROM unnest(ARRAY['fgis_app', 'martin_ro', 'geoserver_rw']) r CROSS JOIN unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE']) p
  WHERE to_regclass('core.map_icon') IS NOT NULL
) x;

CREATE FUNCTION pg_temp.has_0049(no int, item text) RETURNS boolean LANGUAGE plpgsql AS $f$
BEGIN
  IF to_regclass('pub.water_single') IS NULL THEN
    INSERT INTO t_result VALUES (no, item, NULL, '0049 還沒套用');
    RETURN false;
  END IF;
  RETURN true;
END $f$;

-- 187. 單線的結構（0049；決策紀錄第 23 條）：只有中心線能標成單線；single 只用於顯示、不能存連結；
--      交通、水系每個中心線的顯示設定都有對應的單線設定；中心線改用虛線樣式、水系的中心線有流向箭頭；路寬門檻參數在
DO $$
DECLARE e_surf text; e_single text; n_missing int; n_center_bad int; has_arrow boolean; st numeric[];
BEGIN
  IF NOT pg_temp.has_0049(187, '單線的結構') THEN RETURN; END IF;
  BEGIN
    UPDATE core.feature_geom SET as_shape = true
    WHERE (feature_id, geom_id, role) = (SELECT feature_id, geom_id, role FROM core.feature_geom WHERE role = 'surface' ORDER BY geom_id LIMIT 1);
    e_surf := CASE WHEN FOUND THEN '（沒擋）' ELSE '（沒有面可以試）' END;
  EXCEPTION WHEN check_violation THEN e_surf := NULL;
  END;
  BEGIN
    UPDATE core.feature_geom SET role = 'single'
    WHERE (feature_id, geom_id, role) = (SELECT feature_id, geom_id, role FROM core.feature_geom WHERE role = 'centerline' ORDER BY geom_id LIMIT 1);
    e_single := CASE WHEN FOUND THEN '（沒擋）' ELSE '（沒有中心線可以試）' END;
  EXCEPTION WHEN OTHERS THEN e_single := NULL;
  END;
  SELECT count(*) INTO n_missing FROM core.feature_type_display c
  WHERE c.role = 'centerline' AND split_part(c.type_code, '.', 1) IN ('TRN', 'WTR')
    AND NOT EXISTS (SELECT 1 FROM core.feature_type_display s WHERE s.type_code = c.type_code AND s.role = 'single');
  SELECT count(*) INTO n_center_bad FROM core.feature_type_display c
  WHERE c.role = 'centerline' AND split_part(c.type_code, '.', 1) IN ('TRN', 'WTR') AND c.style_key NOT IN ('trn.center', 'wtr.center');
  SELECT style ? 'arrow' INTO has_arrow FROM core.map_style WHERE style_key = 'wtr.center';
  SELECT ARRAY[value, min_value, max_value] INTO st FROM core.app_setting WHERE key = 'import.single_road_width_m';
  INSERT INTO t_result VALUES (187, '單線的結構：只有中心線能標單線、single 不能存連結、每個中心線設定都有單線設定、中心線虛線樣式、門檻參數',
    e_surf IS NULL AND e_single IS NULL AND n_missing = 0 AND n_center_bad = 0 AND COALESCE(has_arrow, false)
      AND COALESCE(st = ARRAY[0, 0, 30]::numeric[], false)
      AND EXISTS (SELECT 1 FROM ref.geom_role WHERE code = 'single'),
    format('面標單線：%s；存 single：%s；缺單線設定 %s 個；中心線不是虛線樣式 %s 個；水系中心線%s箭頭；門檻參數 %s',
      COALESCE(e_surf, '擋下'), COALESCE(e_single, '擋下'), n_missing, n_center_bad,
      CASE WHEN has_arrow THEN '有' ELSE '沒有' END, COALESCE(st::text, '沒有')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (187, '單線的結構', false, SQLERRM);
END $$;

-- 188. 單線的 view 與圖磚（0049）：只有標為單線的中心線、樣式是分類的單線設定；標上去就出現、圖磚有內容（martin_ro）；
--      GeoServer 的主鍵登記了
DO $$
DECLARE n_bad int; c_id bigint; c_g bigint; s_style text; want text; was boolean; now_in boolean; z int; tx int; ty int;
  lon float8; lat float8; tile int; n_pk int; n_trn int; n_wtr int;
BEGIN
  IF NOT pg_temp.has_0049(188, '單線的 view 與圖磚') THEN RETURN; END IF;
  -- 0051 起單線的 view 也有縮小時的中心線（overview＝true），不算混進來（欄位在 0051 才有，用動態 SQL）
  EXECUTE format($q$SELECT count(*) FROM (
    SELECT s.id, s.geom_id, %1$s AS ov FROM pub.water_single s UNION ALL SELECT s.id, s.geom_id, %1$s FROM pub.transport_single s) s
  JOIN core.feature_geom fg ON fg.feature_id = s.id AND fg.geom_id = s.geom_id AND fg.role = 'centerline'
  WHERE NOT fg.as_shape AND NOT s.ov$q$,
    CASE WHEN to_regclass('core.v_shape_zoom') IS NULL THEN 'false' ELSE 's.overview' END) INTO n_bad;
  SELECT count(*) INTO n_trn FROM pub.transport_single;
  SELECT count(*) INTO n_wtr FROM pub.water_single;
  -- 一條還沒標的水系中心線：標上去前不在、標上去後出現，樣式是它分類的單線樣式
  SELECT l.id, l.geom_id INTO c_id, c_g FROM pub.water_line l
  JOIN core.feature_geom fg ON fg.feature_id = l.id AND fg.geom_id = l.geom_id AND fg.role = 'centerline'
  WHERE NOT fg.as_shape
    -- 0059：同一筆已經有標單線的中心線時不能再標一條（唯一索引）
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom s2 WHERE s2.feature_id = l.id AND s2.role = 'centerline' AND s2.as_shape)
  ORDER BY l.geom_id LIMIT 1;
  IF c_id IS NULL THEN
    INSERT INTO t_result VALUES (188, '單線的 view 與圖磚', NULL, '沒有還沒標單線的水系中心線可以試');
    RETURN;
  END IF;
  was := EXISTS (SELECT 1 FROM pub.water_single s WHERE s.id = c_id AND s.geom_id = c_g
                 AND NOT COALESCE((to_jsonb(s) ->> 'overview')::boolean, false));
  UPDATE core.feature_geom SET as_shape = true WHERE feature_id = c_id AND geom_id = c_g AND role = 'centerline';
  SELECT s.style_key INTO s_style FROM pub.water_single s WHERE s.id = c_id AND s.geom_id = c_g
    AND NOT COALESCE((to_jsonb(s) ->> 'overview')::boolean, false);
  now_in := FOUND;
  SELECT d.style_key INTO want FROM core.type_display_eff d
  WHERE d.type_code = (SELECT type_code FROM core.feature_class WHERE feature_id = c_id AND is_primary) AND d.role = 'single';
  SELECT GREATEST(15, s.min_zoom) INTO z FROM pub.water_single s WHERE s.id = c_id AND s.geom_id = c_g
    AND NOT COALESCE((to_jsonb(s) ->> 'overview')::boolean, false);
  SELECT ST_X(p), ST_Y(p) INTO lon, lat
  FROM (SELECT ST_Transform(ST_LineInterpolatePoint(ST_GeometryN(ST_Multi(geom), 1), 0.5), 4326) AS p FROM core.geom WHERE id = c_g) q;
  tx := floor((lon + 180) / 360 * 2 ^ z);
  ty := floor((1 - ln(tan(radians(lat)) + 1 / cos(radians(lat))) / pi()) / 2 * 2 ^ z);
  SET LOCAL ROLE martin_ro;
  tile := COALESCE(length(pub.tile_water_single(z, tx, ty)), 0);
  RESET ROLE;
  SELECT count(*) INTO n_pk FROM pub.gt_pk_metadata WHERE table_schema = 'pub' AND table_name IN ('transport_single', 'water_single');
  INSERT INTO t_result VALUES (188, '單線的 view 與圖磚：只有標為單線的、樣式是單線設定、標上去就出現、圖磚有內容、主鍵登記',
    n_bad = 0 AND NOT was AND now_in AND s_style IS NOT DISTINCT FROM want AND want IS NOT NULL AND tile > 0 AND n_pk = 4,
    format('沒標的混進來 %s 條；單線 交通 %s、水系 %s 條；試的中心線 %s：標之前%s、之後%s，樣式 %s（要 %s）；z%s 圖磚 %s bytes；主鍵 %s 列',
      n_bad, n_trn, n_wtr, c_g, CASE WHEN was THEN '就在' ELSE '不在' END, CASE WHEN now_in THEN '出現' ELSE '沒出現' END,
      s_style, want, z, tile, n_pk));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (188, '單線的 view 與圖磚', false, SQLERRM);
END $$;

-- 189. 線的形狀變動判定加上方向（0049；第 23 條）：反轉、在頂點切成兩段算變動；同一條、移動在容許誤差內不算；
--      面換起點不算（不受影響）。實際把一條水系線反轉存檔：形狀版本 +1、起點換成原本的終點
DO $$
DECLARE l geometry := ST_GeomFromText('LINESTRING(219000 2671000, 219100 2671000, 219200 2671050)', 3826);
  m2 geometry := ST_GeomFromText('MULTILINESTRING((219000 2671000, 219100 2671000), (219100 2671000, 219200 2671050))', 3826);
  p1 geometry := ST_GeomFromText('POLYGON((0 0, 10 0, 10 10, 0 10, 0 0))', 3826);
  p2 geometry := ST_GeomFromText('POLYGON((10 0, 10 10, 0 10, 0 0, 10 0))', 3826);
  rev boolean; same boolean; tiny boolean; poly boolean; cut boolean; w bigint; g bigint; v0 int; v1 int; e text; s0 geometry; s1 geometry;
BEGIN
  IF NOT pg_temp.has_0049(189, '線的形狀變動判定加上方向') THEN RETURN; END IF;
  rev := edit.geom_moved(l, ST_Reverse(l));
  same := edit.geom_moved(l, l);
  tiny := edit.geom_moved(l, ST_Translate(l, 0.0002, 0));
  poly := edit.geom_moved(p1, p2);
  cut := edit.geom_moved(ST_Multi(l), m2);
  w := pg_temp.wnew('冒煙反轉溪', 'WTR.9510100', 'centerline', pg_temp.mls(219000, 2673000));
  g := pg_temp.wgeom(w, 'centerline');
  v0 := pg_temp.gver(g);
  SELECT ST_StartPoint(ST_GeometryN(geom, 1)) INTO s0 FROM core.geom WHERE id = g;
  e := pg_temp.app(format($q$UPDATE edit.shape SET geom = ST_Reverse(geom), base_version = %s WHERE id = %s AND feature_id = %s$q$, v0, g, w));
  v1 := pg_temp.gver(g);
  SELECT ST_EndPoint(ST_GeometryN(geom, 1)) INTO s1 FROM core.geom WHERE id = g;
  INSERT INTO t_result VALUES (189, '線的方向：反轉、切成兩段算變動；同一條、誤差內、面換起點不算；反轉存檔形狀版本 +1',
    rev AND NOT same AND NOT tiny AND NOT poly AND cut AND e IS NULL AND v1 = v0 + 1 AND COALESCE(ST_Equals(s0, s1), false),
    format('反轉 %s、同一條 %s、誤差內 %s、面換起點 %s、切成兩段 %s；反轉存檔：%s（形狀版本 %s → %s）',
      rev, same, tiny, poly, cut, COALESCE(e, '成功'), v0, v1));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (189, '線的形狀變動判定加上方向', false, SQLERRM);
END $$;

-- 190. 單線的權限（0049）：圖磚函式只給 martin_ro；單線的 pub view 給 martin_ro、geoserver_rw 讀，基底 view 不給；
--      新函式收回 PUBLIC；路寬門檻不在編輯頁的參數裡（只給後台）
INSERT INTO t_result
SELECT 190, '權限：單線圖磚只給 martin_ro、pub view 給兩個服務帳號、基底不給；新函式收回 PUBLIC；門檻不進編輯頁',
       CASE WHEN to_regclass('pub.water_single') IS NULL THEN NULL ELSE count(*) FILTER (WHERE bad) = 0 END,
       CASE WHEN to_regclass('pub.water_single') IS NULL THEN '0049 還沒套用'
            ELSE COALESCE('不符：' || string_agg(what, '、') FILTER (WHERE bad), '全部符合') END
FROM (
  SELECT r || ' 執行 ' || f AS what, has_function_privilege(r, f, 'EXECUTE') <> (r = 'martin_ro' AND f LIKE 'pub.tile_%') AS bad
  FROM unnest(ARRAY['pub.tile_transport_single(integer,integer,integer)', 'pub.tile_water_single(integer,integer,integer)',
                    'edit.line_ends_changed(geometry,geometry,numeric)']) f
  CROSS JOIN unnest(ARRAY['public', 'fgis_app', 'martin_ro', 'geoserver_rw']) r
  WHERE to_regclass('pub.water_single') IS NOT NULL
  UNION ALL
  SELECT r || ' 讀 ' || v, has_table_privilege(r, v, 'SELECT') <> (v LIKE 'pub.%')
  FROM unnest(ARRAY['pub.transport_single', 'pub.water_single', 'core.v_line_single']) v
  CROSS JOIN unnest(ARRAY['martin_ro', 'geoserver_rw']) r
  WHERE to_regclass('pub.water_single') IS NOT NULL
  UNION ALL
  SELECT '編輯頁的參數有 import.single_road_width_m', COALESCE(edit.options() -> 'settings' ? 'import.single_road_width_m', false)
  WHERE to_regclass('pub.water_single') IS NOT NULL
) x;

-- 191. 編輯時的單線（0049；第 23 條第 5 點；0077 起是通用規則 edit.default_single）：只畫一條線的新水系預設是單線；已經有面的水系再畫線不是；
--      拆開時拆出去的段沿用單線標記
DO $$
DECLARE wl bigint; wa bigint; g bigint; nw bigint; e text; s_new boolean; s_add boolean; s_split boolean;
BEGIN
  IF NOT pg_temp.has_0049(191, '編輯時的單線') THEN RETURN; END IF;
  wl := pg_temp.wnew('冒煙單線溪', 'WTR.9510100', 'centerline', pg_temp.mls(219000, 2674000));
  SELECT as_shape INTO s_new FROM core.feature_geom WHERE feature_id = wl AND role = 'centerline';
  wa := pg_temp.wnew('冒煙有面溪', 'WTR.9510100', 'surface', pg_temp.box(219000, 2674300, 30));
  PERFORM pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'centerline', %s)$q$,
                             wa, pg_temp.ver(wa), pg_temp.mls(219000, 2674300)));
  SELECT as_shape INTO s_add FROM core.feature_geom WHERE feature_id = wa AND role = 'centerline';
  g := pg_temp.wgeom(wl, 'centerline');
  e := pg_temp.app(format($q$SELECT edit.shape_split(%s, %s, '[{"geomId": %s, "version": %s, "parts": [2]}]')$q$, wl, pg_temp.ver(wl), g, pg_temp.gver(g)));
  SELECT from_feature INTO nw FROM core.feature_relation WHERE to_feature = wl AND rel_type = 'split_from' AND valid_to IS NULL;
  SELECT as_shape INTO s_split FROM core.feature_geom WHERE feature_id = nw AND role = 'centerline';
  INSERT INTO t_result VALUES (191, '編輯時的單線：只畫線的新水系是單線、已有面再畫線不是、拆出去的段沿用標記',
    COALESCE(s_new, false) AND NOT COALESCE(s_add, true) AND e IS NULL AND COALESCE(s_split, false),
    format('只畫線：%s；有面再畫線：%s；拆開：%s，拆出去的：%s', s_new, s_add, COALESCE(e, '成功'), s_split));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (191, '編輯時的單線', false, SQLERRM);
END $$;

-- 192. 中心線在自己的面的邊界切開（0050；決策紀錄第 23 條 2026-10-24 補充）：中間 100 m 有面、兩頭共 200 m 沒有面 →
--      原本的形狀留下面裡那段（不是單線）、面外那段另存一個形狀並標單線；切開後方向照原本的（西→東、東→西各試一條）；
--      再跑一次不再切；全部在面裡、面外只有毛邊的都不動
DO $$
DECLARE box text := 'POLYGON((219100 2675990, 219200 2675990, 219200 2676010, 219100 2676010, 219100 2675990))';
  fe bigint; fw bigint; fi bigint; fs bigint; n1 int; n2 int; ni int; ns int; ok_e boolean; ok_w boolean; d text; d2 text; ok_o boolean;
BEGIN
  IF to_regprocedure('core.split_centerline_by_surface(bigint, numeric)') IS NULL THEN
    INSERT INTO t_result VALUES (192, '中心線在面的邊界切開', NULL, '0050 還沒套用');
    RETURN;
  END IF;
  fe := pg_temp.mkwater('LINESTRING(219000 2676000, 219300 2676000)', box);
  fw := pg_temp.mkwater('LINESTRING(219300 2676000, 219000 2676000)', box);
  fi := pg_temp.mkwater('LINESTRING(219120 2676000, 219180 2676000)', box);   -- 全部在面裡
  fs := pg_temp.mkwater('LINESTRING(219098 2676000, 219200 2676000)', box);   -- 面外只有 2 m
  n1 := core.split_centerline_by_surface(fe);
  PERFORM core.split_centerline_by_surface(fw);
  n2 := core.split_centerline_by_surface(fe);
  ni := core.split_centerline_by_surface(fi);
  ns := core.split_centerline_by_surface(fs);
  -- 方向轉回原本的（core.orient_like）：切開的段本來就保留方向，上面的情境用不到這一步，直接給它一條反過來的線
  ok_o := ST_Equals(ST_StartPoint(ST_GeometryN(core.orient_like(
            ST_GeomFromText('MULTILINESTRING((219300 2676000, 219250 2676000), (219100 2676000, 219000 2676000))', 3826),
            ST_GeomFromText('LINESTRING(219000 2676000, 219300 2676000)', 3826)), 1)), ST_GeomFromText('POINT(219250 2676000)', 3826));
  -- 每個圖徵：面裡那條（不是單線，約 100 m）＋面外那條（單線，約 200 m、兩段）；每一段的方向與原本相同
  SELECT bool_and(ok), string_agg(t, '；') INTO ok_e, d FROM (
    SELECT (count(*) = 2
            AND count(*) FILTER (WHERE NOT fg.as_shape AND abs(ST_Length(pg_temp.m(g.geom)) - 100) < 0.01) = 1
            AND count(*) FILTER (WHERE fg.as_shape AND abs(ST_Length(pg_temp.m(g.geom)) - 200) < 0.01 AND ST_NumGeometries(g.geom) = 2) = 1
            AND bool_and(NOT EXISTS (SELECT 1 FROM ST_Dump(g.geom) p
                                     WHERE ST_X(ST_StartPoint(p.geom)) >= ST_X(ST_EndPoint(p.geom))))) AS ok,
           format('西→東：%s 條（%s）', count(*), string_agg(round(ST_Length(pg_temp.m(g.geom))::numeric, 1) || CASE WHEN fg.as_shape THEN ' 單線' ELSE '' END, '、')) AS t
    FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id WHERE fg.feature_id = fe AND fg.role = 'centerline'
  ) x;
  SELECT bool_and(ok), string_agg(t, '；') INTO ok_w, d2 FROM (
    SELECT (count(*) = 2 AND count(*) FILTER (WHERE fg.as_shape) = 1
            AND bool_and(NOT EXISTS (SELECT 1 FROM ST_Dump(g.geom) p
                                     WHERE ST_X(ST_StartPoint(p.geom)) <= ST_X(ST_EndPoint(p.geom))))) AS ok,
           format('東→西：%s 條', count(*)) AS t
    FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id WHERE fg.feature_id = fw AND fg.role = 'centerline'
  ) x;
  INSERT INTO t_result VALUES (192, '中心線在面的邊界切開：面外那段另存並標單線、方向照原本的（兩個方向）；再跑不切；全在面裡、只有毛邊不動',
    n1 = 1 AND n2 = 0 AND ni = 0 AND ns = 0 AND COALESCE(ok_e, false) AND COALESCE(ok_w, false) AND COALESCE(ok_o, false)
      AND (SELECT count(*) FROM core.feature_geom WHERE feature_id IN (fi, fs) AND role = 'centerline' AND NOT as_shape) = 2,
    format('第一次 %s、再跑 %s、全在面裡 %s、毛邊 %s；%s；%s；反向的線轉回 %s', n1, n2, ni, ns, d, d2, ok_o));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (192, '中心線在面的邊界切開', false, SQLERRM);
END $$;

-- 193～195 用：0051 套用了沒有
CREATE FUNCTION pg_temp.has_0051(no int, item text) RETURNS boolean LANGUAGE plpgsql AS $f$
BEGIN
  IF to_regclass('core.v_shape_zoom') IS NULL THEN
    INSERT INTO t_result VALUES (no, item, NULL, '0051 還沒套用');
    RETURN false;
  END IF;
  RETURN true;
END $f$;

-- 193. 面要夠寬才換成面（0051；決策紀錄第 24 條）：寬度＝2 × 面積 ÷ 周長；換成面的級別依系統參數 map.surface_min_px 算、
--      分類的面出現級是下限；改參數、改面的形狀都跟著變；只有面、沒有中心線的（池塘）照分類的出現級
--      300 × 20 m 的河道面：寬 18.75 m → 4 px 時 z15、2 px 時 z14；改成 300 × 60 m：寬 50 m → 4 px 時 z14。20 × 20 m 的池塘（寬 10 m）不受影響
DO $$
DECLARE f bigint; fp bigint; gs bigint; gp bigint; w1 float8; w3 float8; z4 int; z2 int; z3 int; zp int; floor_w int; floor_p int;
  want4 int; want2 int; want3 int;
BEGIN
  IF NOT pg_temp.has_0051(193, '面要夠寬才換成面') THEN RETURN; END IF;
  UPDATE core.app_setting SET value = 4 WHERE key = 'map.surface_min_px';
  f := pg_temp.mkwater('LINESTRING(153000 2451000, 153300 2451000)',
                       'POLYGON((153000 2450990, 153300 2450990, 153300 2451010, 153000 2451010, 153000 2450990))');
  SELECT fg.geom_id INTO gs FROM core.feature_geom fg WHERE fg.feature_id = f AND fg.role = 'surface';
  -- 池塘：只有面
  INSERT INTO core.feature (name) VALUES ('測試-Claude-池塘') RETURNING id INTO fp;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (fp, 'WTR.9520200', true);
  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_Multi(ST_GeomFromText('POLYGON((153500 2451000, 153520 2451000, 153520 2451020, 153500 2451020, 153500 2451000))', 3826))), 'osm')
  RETURNING id INTO gp;
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (fp, gp, 'surface');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT min_zoom INTO floor_w FROM core.type_display_eff WHERE type_code = 'WTR.9510100' AND role = 'surface';
  SELECT min_zoom INTO floor_p FROM core.type_display_eff WHERE type_code = 'WTR.9520200' AND role = 'surface';
  want4 := GREATEST(floor_w, 15); want2 := GREATEST(floor_w, 14); want3 := GREATEST(floor_w, 14);
  SELECT width_m INTO w1 FROM core.feature_shape_width WHERE feature_id = f;
  SELECT min_zoom INTO z4 FROM pub.water_area WHERE id = f AND geom_id = gs;
  SELECT min_zoom INTO zp FROM pub.water_area WHERE id = fp AND geom_id = gp;
  UPDATE core.app_setting SET value = 2 WHERE key = 'map.surface_min_px';
  SELECT min_zoom INTO z2 FROM pub.water_area WHERE id = f AND geom_id = gs;
  UPDATE core.app_setting SET value = 4 WHERE key = 'map.surface_min_px';
  UPDATE core.geom SET geom = pg_temp.w(ST_Multi(ST_GeomFromText(
    'POLYGON((153000 2450970, 153300 2450970, 153300 2451030, 153000 2451030, 153000 2450970))', 3826))) WHERE id = gs;
  SELECT width_m INTO w3 FROM core.feature_shape_width WHERE feature_id = f;
  SELECT min_zoom INTO z3 FROM pub.water_area WHERE id = f AND geom_id = gs;
  INSERT INTO t_result VALUES (193, '面要夠寬才換成面：依寬度與系統參數算、分類的出現級是下限、改參數與形狀跟著變、只有面的不受影響',
    abs(w1 - 18.75) < 0.01 AND abs(w3 - 50) < 0.01 AND z4 = want4 AND z2 = want2 AND z3 = want3 AND zp = floor_p,
    format('寬 %s m：4 px z%s（要 %s）、2 px z%s（要 %s）；改形狀後寬 %s m：z%s（要 %s）；池塘 z%s（要 %s）',
      round(w1::numeric, 2), z4, want4, z2, want2, round(w3::numeric, 2), z3, want3, zp, floor_p));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (193, '面要夠寬才換成面', false, SQLERRM);
END $$;

-- 194. 縮小時以中心線呈現（0051；第 24 條）：有面的圖徵，中心線在單線的 view 與圖磚裡畫到換成面的前一級（overview）、
--      樣式是單線的；換成面的那一級起圖磚裡沒有它；標成單線後就不是縮小時的線；實際資料裡縮小時的線都畫到換成面之前
--      測試的河放在沒有資料的地方（TWD97 154000, 2451000）
DO $$
DECLARE f bigint; gc bigint; ov boolean; mx int; mn int; st text; want_st text; want_mn int; sw int; t_low int; t_at int;
  lon float8; lat float8; ov_after boolean; n_ov_trn int; n_ov_wtr int; n_bad int;
BEGIN
  IF NOT pg_temp.has_0051(194, '縮小時以中心線呈現') THEN RETURN; END IF;
  UPDATE core.app_setting SET value = 4 WHERE key = 'map.surface_min_px';
  f := pg_temp.mkwater('LINESTRING(154000 2451000, 154300 2451000)',
                       'POLYGON((154000 2450990, 154300 2450990, 154300 2451010, 154000 2451010, 154000 2450990))');
  SELECT fg.geom_id INTO gc FROM core.feature_geom fg WHERE fg.feature_id = f AND fg.role = 'centerline';
  SELECT zoom INTO sw FROM core.v_shape_zoom WHERE feature_id = f;
  SELECT s.overview, s.max_zoom, s.min_zoom, s.style_key INTO ov, mx, mn, st FROM pub.water_single s WHERE s.id = f AND s.geom_id = gc;
  SELECT min_zoom, style_key INTO want_mn, want_st FROM core.type_display_eff WHERE type_code = 'WTR.9510100' AND role = 'single';
  SELECT ST_X(p), ST_Y(p) INTO lon, lat FROM (SELECT ST_Transform(ST_GeomFromText('POINT(154150 2451000)', 3826), 4326) AS p) q;
  SET LOCAL ROLE martin_ro;
  t_low := COALESCE(length(pub.tile_water_single(sw - 1, floor((lon + 180) / 360 * 2 ^ (sw - 1))::int,
             floor((1 - ln(tan(radians(lat)) + 1 / cos(radians(lat))) / pi()) / 2 * 2 ^ (sw - 1))::int)), 0);
  t_at := COALESCE(length(pub.tile_water_single(sw, floor((lon + 180) / 360 * 2 ^ sw)::int,
            floor((1 - ln(tan(radians(lat)) + 1 / cos(radians(lat))) / pi()) / 2 * 2 ^ sw)::int)), 0);
  RESET ROLE;
  UPDATE core.feature_geom SET as_shape = true WHERE feature_id = f AND geom_id = gc AND role = 'centerline';
  SELECT bool_or(s.overview) INTO ov_after FROM pub.water_single s WHERE s.id = f AND s.geom_id = gc;
  SELECT count(*) FILTER (WHERE overview) INTO n_ov_trn FROM pub.transport_single;
  SELECT count(*) FILTER (WHERE overview) INTO n_ov_wtr FROM pub.water_single;
  -- 實際資料：縮小時的線不能畫到換成面的那一級
  SELECT count(*) INTO n_bad FROM (
    SELECT id, max_zoom FROM pub.transport_single WHERE overview UNION ALL SELECT id, max_zoom FROM pub.water_single WHERE overview) s
  JOIN core.v_shape_zoom sz ON sz.feature_id = s.id
  WHERE s.max_zoom >= sz.zoom;
  INSERT INTO t_result VALUES (194, '縮小時以中心線呈現：畫到換成面的前一級、單線的樣式、換成面起圖磚沒有它、標單線後不是縮小時的線',
    COALESCE(ov AND mx = sw - 1 AND mn = want_mn AND st = want_st AND t_low > 0 AND t_at = 0 AND ov_after = false AND n_bad = 0, false),
    format('換成面 z%s；縮小時的線 %s、z%s～%s、樣式 %s（要 z%s 起、%s）；圖磚 z%s %s bytes、z%s %s bytes；標單線後 overview＝%s；'
           '實際資料縮小時的線 交通 %s、水系 %s 條，畫過頭 %s 條',
      sw, COALESCE(ov::text, '沒有'), mn, mx, st, want_mn, want_st, sw - 1, t_low, sw, t_at, ov_after, n_ov_trn, n_ov_wtr, n_bad));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (194, '縮小時以中心線呈現', false, SQLERRM);
END $$;

-- 195. 市區道路分四級（0051；第 24 條）：四個細類與 TC_ROAD_CLASS 的對照在；有 road_level 的市區道路都歸到細類；
--      道路中心線不再各自存出現級（後台的顯示設定才有作用）；每個細類有自己的中心線與單線設定
DO $$
DECLARE n_type int; n_map int; n_left int; n_zoom int; n_disp int; cnt text; n_road int;
BEGIN
  IF NOT pg_temp.has_0051(195, '市區道路分四級') THEN RETURN; END IF;
  SELECT count(*) INTO n_type FROM core.feature_type WHERE parent_code = 'TRN.9420600' AND code ~ '\.LV[1-4]$';
  SELECT count(*) INTO n_map FROM core.feature_type_mapping
  WHERE scheme_code = 'TC_ROAD_CLASS' AND external_code IN ('urban1', 'urban2', 'urban3', 'urban4')
    AND feature_type_code = 'TRN.9420600.LV' || right(external_code, 1);
  SELECT count(*) INTO n_left FROM core.feature_class c JOIN core.feature f ON f.id = c.feature_id
  WHERE c.is_primary AND c.type_code = 'TRN.9420600' AND f.attrs ->> 'road_level' IN ('1', '2', '3', '4');
  SELECT count(*) INTO n_zoom FROM core.feature_geom fg JOIN core.feature_class c ON c.feature_id = fg.feature_id AND c.is_primary
  WHERE c.type_code LIKE 'TRN.942%' AND fg.role = 'centerline' AND fg.min_zoom IS NOT NULL;
  SELECT count(*) INTO n_disp FROM core.type_display_eff
  WHERE type_code ~ '^TRN\.9420600\.LV[1-4]$' AND role IN ('centerline', 'single') AND defined_at = type_code;
  SELECT string_agg(format('%s %s', t.name_zh, n), '、' ORDER BY t.code), sum(n) INTO cnt, n_road
  FROM (SELECT c.type_code, count(*) AS n FROM core.feature_class c WHERE c.is_primary AND c.type_code LIKE 'TRN.9420600%' GROUP BY 1) x
  JOIN core.feature_type t ON t.code = x.type_code;
  INSERT INTO t_result VALUES (195, '市區道路分四級：細類與對照在、有級別的都歸類、中心線不存出現級、各級有自己的顯示設定',
    n_type = 4 AND n_map = 4 AND n_left = 0 AND n_zoom = 0 AND n_disp = 8,
    format('細類 %s、對照 %s、還在市區道路的有級別道路 %s、存了出現級的中心線 %s、各級自己的顯示設定 %s 列（要 8）；%s',
      n_type, n_map, n_left, n_zoom, n_disp, COALESCE(cnt, '沒有道路資料')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (195, '市區道路分四級', false, SQLERRM);
END $$;

-- 196. 換成面的級別手動指定（0052；決策紀錄第 24 條 2026-10-24 補充）：編輯者在 edit.feature（0077 之前 edit.water）指定 z12 → 面從 z12 畫、
--      縮小時的線畫到 z11（手動值不受分類的出現級下限限制）；z10～z22 以外擋；改了面的形狀手動值保留（自動值跟著變）；
--      改回空白就回到自動；異動有紀錄。300 × 20 m 的河道面（寬 18.75 m，4 px 時自動 z15），改形狀成 300 × 60 m（自動 z14）
DO $$
DECLARE f bigint; gs bigint; gc bigint; floor_w int; a0 int; w0 float8; s0 int; e_ok text; e_bad text; e_null text;
  z_man int; ov_man int; a1 int; z_kept int; z_back int; logged boolean;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = 'core' AND table_name = 'feature' AND column_name = 'shape_zoom') THEN
    INSERT INTO t_result VALUES (196, '換成面的級別手動指定', NULL, '0052 還沒套用');
    RETURN;
  END IF;
  UPDATE core.app_setting SET value = 4 WHERE key = 'map.surface_min_px';
  f := pg_temp.mkwater('LINESTRING(155000 2451000, 155300 2451000)',
                       'POLYGON((155000 2450990, 155300 2450990, 155300 2451010, 155000 2451010, 155000 2450990))');
  SELECT fg.geom_id INTO gs FROM core.feature_geom fg WHERE fg.feature_id = f AND fg.role = 'surface';
  SELECT fg.geom_id INTO gc FROM core.feature_geom fg WHERE fg.feature_id = f AND fg.role = 'centerline';
  SELECT min_zoom INTO floor_w FROM core.type_display_eff WHERE type_code = 'WTR.9510100' AND role = 'surface';
  SELECT shape_zoom_auto, shape_width_m, shape_zoom INTO a0, w0, s0 FROM edit.feature WHERE id = f;
  e_ok := pg_temp.app(format('UPDATE edit.feature SET shape_zoom = 12, base_version = %s WHERE id = %s', pg_temp.ver(f), f));
  SELECT min_zoom INTO z_man FROM pub.water_area WHERE id = f AND geom_id = gs;
  SELECT max_zoom INTO ov_man FROM pub.water_single WHERE id = f AND geom_id = gc AND overview;
  logged := EXISTS (SELECT 1 FROM core.change_log c
                    WHERE c.table_name = 'core.feature' AND c.row_key = jsonb_build_object('id', f) AND c.source = 'manual');
  e_bad := pg_temp.app(format('UPDATE edit.feature SET shape_zoom = 9, base_version = %s WHERE id = %s', pg_temp.ver(f), f));
  UPDATE core.geom SET geom = pg_temp.w(ST_Multi(ST_GeomFromText(
    'POLYGON((155000 2450970, 155300 2450970, 155300 2451030, 155000 2451030, 155000 2450970))', 3826))) WHERE id = gs;
  SELECT shape_zoom_auto INTO a1 FROM edit.feature WHERE id = f;
  SELECT min_zoom INTO z_kept FROM pub.water_area WHERE id = f AND geom_id = gs;
  e_null := pg_temp.app(format('UPDATE edit.feature SET shape_zoom = NULL, base_version = %s WHERE id = %s', pg_temp.ver(f), f));
  SELECT min_zoom INTO z_back FROM pub.water_area WHERE id = f AND geom_id = gs;
  INSERT INTO t_result VALUES (196, '換成面的級別手動指定：面與縮小時的線跟著手動值、範圍外擋、改形狀保留手動值、改回空白回到自動、有異動紀錄',
    COALESCE(a0 = GREATEST(floor_w, 15) AND abs(w0 - 18.8) < 0.01 AND s0 IS NULL AND e_ok IS NULL AND z_man = 12 AND ov_man = 11 AND logged
             AND e_bad LIKE '%z10～z22%' AND a1 = GREATEST(floor_w, 14) AND z_kept = 12 AND e_null IS NULL AND z_back = GREATEST(floor_w, 14), false),
    format('自動 z%s（寬 %s m）；指定 z12：%s，面 z%s、縮小時的線到 z%s、異動紀錄%s；z9：%s；改形狀後自動 z%s、面仍 z%s；改回空白：%s，面 z%s',
      a0, w0, COALESCE('失敗：' || e_ok, '成功'), z_man, ov_man, CASE WHEN logged THEN '有' ELSE '沒有' END,
      COALESCE(NULLIF(e_bad, ''), '沒擋'), a1, z_kept, COALESCE('失敗：' || e_null, '成功'), z_back));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (196, '換成面的級別手動指定', false, SQLERRM);
END $$;

-- 197～199 用：替一筆水系加一條線（形狀），回傳形狀 id
CREATE FUNCTION pg_temp.addline(f bigint, wkt text, single boolean DEFAULT false) RETURNS bigint LANGUAGE plpgsql AS $f$
DECLARE g bigint;
BEGIN
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_Multi(ST_GeomFromText(wkt, 3826))), 'osm') RETURNING id INTO g;
  INSERT INTO core.feature_geom (feature_id, geom_id, role, as_shape) VALUES (f, g, 'centerline', single);
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  RETURN g;
END $f$;

-- 197. 截斷水系線（0053；0059 起一筆變兩筆，決策紀錄第 26 條 2026-10-29 補充；0077 起是 edit.shape_cut）：一條 3 段的線（第 1、2 段相接、第 3 段另一處），
--      在第 1 段中間截斷 → 原本那筆留下斷點前＋第 3 段與河道面；新的一筆是斷點後＋接下去的第 2 段（單線標記沿用），
--      複製名稱、別名、分類、所屬的 Group，以「拆自」連回原本那筆，外部識別碼不複製；多拿一段（形狀被改）、版本號舊的都擋
DO $$
DECLARE f bigint; p bigint; g bigint; nf bigint; ng bigint; v int; fv int; e_ok text; e_dup text; e_old text; keep text; take text; ok boolean; d text;
BEGIN
  IF NOT pg_temp.has_0059(197, '截斷水系線') THEN RETURN; END IF;
  f := pg_temp.mkwater('LINESTRING(156000 2452000, 156100 2452000)',
                       'POLYGON((156300 2452300, 156310 2452300, 156310 2452310, 156300 2452310, 156300 2452300))');
  p := pg_temp.mkwater('LINESTRING(156000 2452500, 156100 2452500)',
                       'POLYGON((156300 2452600, 156310 2452600, 156310 2452610, 156300 2452610, 156300 2452600))');
  UPDATE core.feature SET name = '冒煙截斷溪' WHERE id = f;
  INSERT INTO core.feature_name (feature_id, name, name_type) VALUES (f, '冒煙截斷溪別名', 'alias');
  INSERT INTO core.external_id (scheme, external_id, source_code, feature_id) VALUES ('FGIS_TRNWTR', 'smoke|cut', 'H03', f);
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (f, p, 'grouped_in');
  -- 換成 3 段的線、標單線
  SELECT fg.geom_id INTO g FROM core.feature_geom fg WHERE fg.feature_id = f AND fg.role = 'centerline';
  UPDATE core.geom SET geom = pg_temp.w(ST_GeomFromText('MULTILINESTRING((156000 2452000, 156100 2452000), (156100 2452000, 156200 2452000), (156000 2452100, 156050 2452100))', 3826))
  WHERE id = g;
  UPDATE core.feature_geom SET as_shape = true WHERE feature_id = f AND geom_id = g;
  v := pg_temp.gver(g);
  fv := pg_temp.ver(f);
  keep := 'MULTILINESTRING((156000 2452000, 156050 2452000), (156000 2452100, 156050 2452100))';
  take := 'MULTILINESTRING((156050 2452000, 156100 2452000), (156100 2452000, 156200 2452000))';
  -- 多拿一段：拿的與留的重複了第 3 段 → 長度對不上
  e_dup := pg_temp.app(format($q$SELECT edit.shape_cut(%s, %s, %s, pg_temp.w(ST_GeomFromText(%L, 3826)), pg_temp.w(ST_GeomFromText(%L, 3826)))$q$,
           f, g, v, keep, 'MULTILINESTRING((156050 2452000, 156100 2452000), (156100 2452000, 156200 2452000), (156000 2452100, 156050 2452100))'));
  e_ok := pg_temp.app(format($q$SELECT edit.shape_cut(%s, %s, %s, pg_temp.w(ST_GeomFromText(%L, 3826)), pg_temp.w(ST_GeomFromText(%L, 3826)))$q$, f, g, v, keep, take));
  SELECT from_feature INTO nf FROM core.feature_relation WHERE to_feature = f AND rel_type = 'split_from' AND valid_to IS NULL;
  ng := pg_temp.wgeom(nf, 'centerline');
  e_old := pg_temp.app(format($q$SELECT edit.shape_cut(%s, %s, %s, pg_temp.w(ST_GeomFromText(%L, 3826)), pg_temp.w(ST_GeomFromText(%L, 3826)))$q$, f, g, v, keep, take));
  ok := e_ok IS NULL AND nf IS NOT NULL AND ng IS NOT NULL
    AND ST_Equals((SELECT geom FROM core.geom WHERE id = g), pg_temp.w(ST_GeomFromText(keep, 3826)))
    AND ST_Equals((SELECT geom FROM core.geom WHERE id = ng), pg_temp.w(ST_GeomFromText(take, 3826)))
    AND (SELECT as_shape FROM core.feature_geom WHERE feature_id = nf AND geom_id = ng)
    AND (SELECT count(*) FROM core.feature_geom WHERE feature_id = f AND role = 'centerline') = 1
    AND (SELECT count(*) FROM core.feature_geom WHERE feature_id = f AND role = 'surface') = 1
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = nf AND role = 'surface')
    AND (SELECT name FROM core.feature WHERE id = nf) = '冒煙截斷溪'
    AND EXISTS (SELECT 1 FROM core.feature_name WHERE feature_id = nf AND name = '冒煙截斷溪別名' AND name_type = 'alias')
    AND EXISTS (SELECT 1 FROM core.feature_class WHERE feature_id = nf AND is_primary AND type_code = 'WTR.9510100')
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = nf AND to_feature = p AND rel_type = 'grouped_in' AND valid_to IS NULL)
    AND NOT EXISTS (SELECT 1 FROM core.external_id WHERE feature_id = nf)
    AND pg_temp.gver(g) = v + 1 AND pg_temp.ver(f) = fv + 1;
  d := format('截斷：%s；新的一筆 %s；多拿一段：%s；舊版本號：%s', COALESCE('失敗：' || e_ok, CASE WHEN ok THEN '成功' ELSE '結果不符' END),
              COALESCE(nf::text, '沒有'), COALESCE(NULLIF(e_dup, ''), '沒擋'), COALESCE(NULLIF(e_old, ''), '沒擋'));
  INSERT INTO t_result VALUES (197, '截斷水系線：斷點後與接下去的段變成新的一筆（複製屬性、Group、拆自、單線標記；識別碼不複製）；形狀被改、舊版本號擋',
    COALESCE(ok AND e_dup LIKE '%對不起來%' AND e_old LIKE '%已被其他人修改%', false), d);
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (197, '截斷水系線', false, SQLERRM);
END $$;

-- 198. 接合同一筆的兩條線（0053；0059 起同一筆只會有單線標記不同的兩條；0077 起是 edit.shape_join，同一角色可以多條）：A（西→東、不是單線）與 B（東→西、單線，
--      終點離 A 的終點 5 mm）→ 編輯頁把 B 反轉接在 A 後面送來：A 變成一條 1 段的線、B 的連結拿掉（形狀還在）；
--      端點沒接上（別筆的線，相距 50 m）、段數不對都擋
DO $$
DECLARE f bigint; f2 bigint; ga bigint; gb bigint; gc bigint; e_ok text; e_far text; e_parts text; ok boolean; joined text;
BEGIN
  IF NOT pg_temp.has_0059(198, '接合水系線') THEN RETURN; END IF;
  f := pg_temp.mkwater('LINESTRING(157000 2453000, 157100 2453000)',
                       'POLYGON((157300 2453300, 157310 2453300, 157310 2453310, 157300 2453310, 157300 2453300))');
  f2 := pg_temp.mkwater('LINESTRING(157150 2453050, 157250 2453050)',
                        'POLYGON((157400 2453300, 157410 2453300, 157410 2453310, 157400 2453310, 157400 2453300))');
  SELECT fg.geom_id INTO ga FROM core.feature_geom fg WHERE fg.feature_id = f AND fg.role = 'centerline';
  gb := pg_temp.addline(f, 'LINESTRING(157200 2453000, 157100 2453000.005)', true);
  gc := pg_temp.wgeom(f2, 'centerline');
  joined := 'MULTILINESTRING((157000 2453000, 157100 2453000, 157200 2453000))';
  e_far := pg_temp.app(format($q$SELECT edit.shape_join(%s, %s, %s, %s, %s, %s, pg_temp.w(ST_GeomFromText(%L, 3826)), %s, %s)$q$,
           f, ga, pg_temp.gver(ga), f2, gc, pg_temp.gver(gc), 'MULTILINESTRING((157000 2453000, 157100 2453000), (157150 2453050, 157250 2453050))',
           pg_temp.ver(f), pg_temp.ver(f2)));
  e_parts := pg_temp.app(format($q$SELECT edit.shape_join(%s, %s, %s, %s, %s, %s, pg_temp.w(ST_GeomFromText(%L, 3826)), %s, %s)$q$,
             f, ga, pg_temp.gver(ga), f, gb, pg_temp.gver(gb), 'MULTILINESTRING((157000 2453000, 157100 2453000), (157100 2453000, 157200 2453000))',
             pg_temp.ver(f), pg_temp.ver(f)));
  e_ok := pg_temp.app(format($q$SELECT edit.shape_join(%s, %s, %s, %s, %s, %s, pg_temp.w(ST_GeomFromText(%L, 3826)), %s, %s)$q$,
          f, ga, pg_temp.gver(ga), f, gb, pg_temp.gver(gb), joined, pg_temp.ver(f), pg_temp.ver(f)));
  ok := e_ok IS NULL
    AND ST_Equals((SELECT geom FROM core.geom WHERE id = ga), pg_temp.w(ST_GeomFromText(joined, 3826)))
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE geom_id = gb)
    AND EXISTS (SELECT 1 FROM core.geom WHERE id = gb)
    AND (SELECT count(*) FROM core.feature_geom WHERE feature_id = f AND role = 'centerline') = 1;
  INSERT INTO t_result VALUES (198, '接合水系線：後選的反轉接在先選的後面、後選的連結拿掉；端點沒接上、段數不對擋',
    COALESCE(ok AND e_far LIKE '%沒有接在一起%' AND e_parts LIKE '%應該是 1 段%', false),
    format('接合：%s；端點沒接上：%s；段數不對：%s', COALESCE('失敗：' || e_ok, '成功'),
           COALESCE(NULLIF(e_far, ''), '沒擋'), COALESCE(NULLIF(e_parts, ''), '沒擋')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (198, '接合水系線', false, SQLERRM);
END $$;

-- 199. 接合不同筆的線（0059＝Merge；0077 起是 edit.shape_join）：後選那筆的版本號舊的擋；接合成功後後選那筆已合併、它的線連結拿掉、保留那筆的版本號 +1
DO $$
DECLARE wa bigint; wb bigint; ga bigint; gb bigint; vb int; va int; e_old text; e_j text;
BEGIN
  IF NOT pg_temp.has_0059(199, '接合不同筆的線') THEN RETURN; END IF;
  wa := pg_temp.mkwater('LINESTRING(158000 2454000, 158100 2454000)',
                        'POLYGON((158300 2454300, 158310 2454300, 158310 2454310, 158300 2454310, 158300 2454300))');
  wb := pg_temp.mkwater('LINESTRING(158100 2454000, 158200 2454000)',
                        'POLYGON((158400 2454300, 158410 2454300, 158410 2454310, 158400 2454310, 158400 2454300))');
  SELECT fg.geom_id INTO ga FROM core.feature_geom fg WHERE fg.feature_id = wa AND fg.role = 'centerline';
  SELECT fg.geom_id INTO gb FROM core.feature_geom fg WHERE fg.feature_id = wb AND fg.role = 'centerline';
  va := pg_temp.ver(wa);
  vb := pg_temp.ver(wb);
  UPDATE core.feature SET name = '冒煙Merge改過', version = version + 1 WHERE id = wb;   -- 有人在編輯頁讀到之後改過乙
  e_old := pg_temp.app(format($q$SELECT edit.shape_join(%s, %s, %s, %s, %s, %s, pg_temp.w(ST_GeomFromText(%L, 3826)), %s, %s)$q$,
           wa, ga, pg_temp.gver(ga), wb, gb, pg_temp.gver(gb), 'MULTILINESTRING((158000 2454000, 158100 2454000, 158200 2454000))', va, vb));
  e_j := pg_temp.app(format($q$SELECT edit.shape_join(%s, %s, %s, %s, %s, %s, pg_temp.w(ST_GeomFromText(%L, 3826)), %s, %s)$q$,
         wa, ga, pg_temp.gver(ga), wb, gb, pg_temp.gver(gb), 'MULTILINESTRING((158000 2454000, 158100 2454000, 158200 2454000))', va, pg_temp.ver(wb)));
  INSERT INTO t_result VALUES (199, '接合不同筆的線：後選那筆的版本號舊的擋；成功後後選那筆已合併、線連結拿掉、保留那筆版本號 +1',
    COALESCE(e_old LIKE '%已被其他人修改%' AND e_j IS NULL AND (SELECT status FROM core.feature WHERE id = wb) = 'merged'
             AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE geom_id = gb) AND pg_temp.ver(wa) = va + 1, false),
    format('舊版本號：%s；接合：%s；後選那筆的狀態 %s', COALESCE(NULLIF(e_old, ''), '沒擋'), COALESCE('失敗：' || e_j, '成功'),
           (SELECT status FROM core.feature WHERE id = wb)));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (199, '接合不同筆的線', false, SQLERRM);
END $$;

-- 200. 取消地標性建物（0054；決策紀錄第 22 條 2026-10-27 補充「取消『地標性建物』」）：分類已淘汰、沒有圖徵在用、
--      編輯頁的建物沒有勾選欄、地標的分類選單沒有它（「重要」改由精選地標的標記表達）
INSERT INTO t_result
SELECT 200, '取消地標性建物：已淘汰、沒有圖徵在用、編輯頁沒有勾選與選項',
       COALESCE(t.state = 'retired', false) AND n_use = 0 AND NOT has_col AND NOT in_opt,
       format('狀態 %s；在用 %s 筆；edit.building 有勾選欄=%s；地標選單有它=%s', COALESCE(t.state, '（沒有這個分類）'), n_use, has_col, in_opt)
FROM (SELECT (SELECT count(*) FROM core.feature_class WHERE type_code = 'LMK.BLDG') AS n_use,
             EXISTS (SELECT 1 FROM information_schema.columns
                     WHERE table_schema = 'edit' AND table_name = 'building' AND column_name = 'is_landmark_building') AS has_col,
             EXISTS (SELECT 1 FROM jsonb_array_elements(edit.options() -> 'types') x WHERE x ->> 'code' = 'LMK.BLDG') AS in_opt) c
LEFT JOIN core.feature_type t ON t.code = 'LMK.BLDG';

-- 201. 幾何的分類與角色（0054）：幾何的分類必須是圖徵的分類（外鍵）；角色依幾何的有效分類——建物的主點沒指定分類
--      （沿用建物，不允許主點）→ 擋，圖徵有古蹟這個次要分類也一樣（不是任何一個分類允許就放行；0058 起由這項驗 roles_any_class）；
--      指定古蹟 → 可以；拿掉那個主點、分類還在 → 擋（規則 A；幾何連結的刪除也檢查）
DO $$
DECLARE gf bigint; ga bigint; f bigint; e_fk text; e_role text; e_ok text; e_del text;
BEGIN
  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(161300, 2455000), 3826), 15, 1)), 'tc_bld') RETURNING id INTO gf;
  INSERT INTO core.feature (name) VALUES ('冒煙幾何分類建物') RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'STR.BLD', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, gf, 'footprint');
  INSERT INTO core.geom (geom) VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(161300, 2455000), 3826))) RETURNING id INTO ga;
  BEGIN
    INSERT INTO core.feature_geom (feature_id, geom_id, role, type_code) VALUES (f, ga, 'anchor', 'LMK.PUB.HERITAGE');
  EXCEPTION WHEN foreign_key_violation THEN e_fk := SQLERRM; END;
  BEGIN
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'LMK.PUB.HERITAGE', false);
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, ga, 'anchor');
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
  EXCEPTION WHEN OTHERS THEN e_role := SQLERRM; END;
  BEGIN
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'LMK.PUB.HERITAGE', false);
    INSERT INTO core.feature_geom (feature_id, geom_id, role, type_code) VALUES (f, ga, 'anchor', 'LMK.PUB.HERITAGE');
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
  EXCEPTION WHEN OTHERS THEN e_ok := SQLERRM; END;
  BEGIN
    DELETE FROM core.feature_geom WHERE feature_id = f AND geom_id = ga;
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
  EXCEPTION WHEN OTHERS THEN e_del := SQLERRM; END;
  -- 收尾：主點與古蹟一起拿掉（只拿分類，外鍵會把主點的分類清成沿用建物、角色不允許）
  DELETE FROM core.feature_geom WHERE feature_id = f AND geom_id = ga;
  DELETE FROM core.feature_class WHERE feature_id = f AND type_code = 'LMK.PUB.HERITAGE';
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  INSERT INTO t_result VALUES (201, '幾何的分類：不是圖徵的分類擋（外鍵）、建物的主點沒指定分類擋、指定古蹟可以、拿掉主點留分類擋',
    COALESCE(e_fk IS NOT NULL AND e_role LIKE '%不允許幾何角色%' AND e_ok IS NULL AND e_del LIKE '%另建地標%', false),
    format('分類不是圖徵的：%s；主點沒指定：%s；指定古蹟：%s；拿掉主點：%s',
           COALESCE(left(e_fk, 40), '（沒擋）'), COALESCE(left(e_role, 40), '（沒擋）'), COALESCE(e_ok, '可以'), COALESCE(left(e_del, 40), '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (201, '幾何的分類與角色', false, SQLERRM);
END $$;

-- 202. 依幾何的分類畫（0054；決策紀錄第 22 條起因 2：湖心亭是一個圖徵，面是「建物 › 棚架」、點是「亭」）：
--      面在 pub.building（分類棚架、棚架的樣式、沒有房屋型態碼、結構讀棚架那一列的屬性、名稱由點標），不在 pub.landmark_area；
--      點在 pub.landmark_point（分類亭）；同一筆再加第二個棚架面 → 擋（建物面最多一個）。
--      0082 起地標的建物面不限個數（使用者決定第 2 點「其他角色不限」，全面整合 U6a）：第二個棚架面可以，pub.building 仍是一列（兩塊的 Multi）
DO $$
DECLARE gf bigint; gp bigint; gf2 bigint; f bigint; b record; n_area int; tc text; e2 text; u6 boolean; n_b int; n_parts int;
BEGIN
  u6 := to_regprocedure('edit.set_located_in(bigint,bigint)') IS NOT NULL;
  INSERT INTO core.feature_type (code, parent_code, name_zh) VALUES ('LMK.OTH.ZQPAV', 'LMK.OTH', '測試-亭');
  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(161500, 2455000), 3826), 6, 1)), 'manual_digitize') RETURNING id INTO gf;
  INSERT INTO core.geom (geom) VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(161500, 2455000), 3826))) RETURNING id INTO gp;
  INSERT INTO core.feature (name) VALUES ('冒煙湖心亭') RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary, attrs) VALUES
    (f, 'LMK.OTH.ZQPAV', true, '{}'),
    (f, 'STR.BLD.SHED', false,
     jsonb_build_object((SELECT d.id::text FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure'), '3'));
  INSERT INTO core.feature_geom (feature_id, geom_id, role, type_code) VALUES (f, gp, 'anchor', NULL), (f, gf, 'footprint', 'STR.BLD.SHED');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT * INTO b FROM pub.building WHERE id = f;
  SELECT count(*) INTO n_area FROM pub.landmark_area WHERE id = f;
  SELECT type_code INTO tc FROM pub.landmark_point WHERE id = f;
  BEGIN
    INSERT INTO core.geom (geom, method_code)
    VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(161520, 2455000), 3826), 6, 1)), 'manual_digitize') RETURNING id INTO gf2;
    INSERT INTO core.feature_geom (feature_id, geom_id, role, type_code) VALUES (f, gf2, 'footprint', 'STR.BLD.SHED');
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
  EXCEPTION WHEN OTHERS THEN e2 := SQLERRM; END;
  SELECT count(*), max(ST_NumGeometries(geom)) INTO n_b, n_parts FROM pub.building WHERE id = f;
  INSERT INTO t_result VALUES (202, '依幾何的分類畫：湖心亭的棚架面在建物圖層（棚架樣式、棚架的屬性、名稱由點標）、不在地標面；點是亭；第二個建物面'
                                   || CASE WHEN u6 THEN '可以（0082）' ELSE '擋' END,
    COALESCE(b.type_code = 'STR.BLD.SHED' AND b.style_key = 'bld.shed' AND b.house_type IS NULL AND b.structure = '3'
             AND b.has_landmark_point AND n_area = 0 AND tc = 'LMK.OTH.ZQPAV'
             AND CASE WHEN u6 THEN e2 IS NULL AND n_b = 1 AND n_parts = 2 ELSE (e2 LIKE '%最多只能有一個建物面%' OR e2 LIKE '%feature_geom_one_shape_uq%' OR e2 LIKE '%最多只能有 1 個%') END, false),   -- 0059 起唯一索引先擋；0079 起是地標的角色數量規則
    format('建物圖層：分類 %s、樣式 %s、型態碼 %s、結構 %s、名稱由點標=%s；地標面 %s 筆；地標點分類 %s；第二個棚架面：%s',
           b.type_code, b.style_key, b.house_type, b.structure, b.has_landmark_point, n_area, tc,
           COALESCE(left(e2, 40), format('（沒擋；建物圖層 %s 列、%s 塊）', n_b, n_parts))));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (202, '依幾何的分類畫', false, SQLERRM);
END $$;

-- 203. 棚架與建物的分類（0054；決策紀錄第 22 條 2026-10-26 棚架的位置）：STR.BLD 叫「建物」；選單有棚架（0080 起在 layerTypes，圖層 building；
--      房屋型態的選單 houseTypes 拿掉）；以棚架新增 → 主分類是棚架、pub.building 沒有型態碼、用棚架的樣式；改成「建物」→ 回到建物；建物以外的分類擋
DO $$
DECLARE o jsonb := edit.options(); n_bt int; shed jsonb; bname text; b bigint; c1 text; h1 text; s1 text; c2 text; e_bad text;
BEGIN
  SELECT count(*) INTO n_bt FROM jsonb_array_elements(o -> 'layerTypes') x WHERE x ->> 'code' LIKE 'STR.BLD.%' AND x ->> 'layer' = 'building';
  SELECT x INTO shed FROM jsonb_array_elements(o -> 'layerTypes') x WHERE x ->> 'code' = 'STR.BLD.SHED';
  SELECT name_zh INTO bname FROM core.feature_type WHERE code = 'STR.BLD';
  b := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙棚架', 'STR.BLD.SHED', 'footprint', pg_temp.buf(%s, 6, 'quad_segs=1'))$q$,
    pg_temp.pt(161700, 2455000)));
  IF b IS NULL THEN
    INSERT INTO t_result VALUES (203, '棚架與建物的分類', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  SELECT type_code INTO c1 FROM core.feature_class WHERE feature_id = b AND is_primary;
  SELECT house_type, style_key INTO h1, s1 FROM pub.building WHERE id = b;
  PERFORM pg_temp.app(format($q$UPDATE edit.feature SET type_code = 'STR.BLD', base_version = %s WHERE id = %s$q$, pg_temp.ver(b), b));
  SELECT type_code INTO c2 FROM core.feature_class WHERE feature_id = b AND is_primary;
  e_bad := pg_temp.app(format($q$UPDATE edit.feature SET type_code = 'LMK.LIFE.CONV', base_version = %s WHERE id = %s$q$, pg_temp.ver(b), b));
  INSERT INTO t_result VALUES (203, '棚架：選單有棚架（圖層 building）、以分類代碼新增、沒有型態碼、棚架樣式、改回建物；建物以外的分類擋；沒有 houseTypes',
    COALESCE(bname = '建物' AND n_bt >= 7 AND shed IS NOT NULL AND shed -> 'roles' ? 'footprint' AND NOT o ? 'houseTypes'
             AND c1 = 'STR.BLD.SHED' AND h1 IS NULL AND s1 = 'bld.shed' AND c2 = 'STR.BLD' AND e_bad LIKE '%主分類只能在%', false),   -- 比對檢查本身的訊息：完整性檢查的「…和主分類不屬於同一個主要分類」也含「主分類」
    format('STR.BLD＝%s；選單 %s 項、棚架 %s、houseTypes %s；新增後 %s、型態碼 %s、樣式 %s；改建物 %s；改地標分類：%s',
           bname, n_bt, COALESCE(shed::text, '（沒有）'), CASE WHEN o ? 'houseTypes' THEN '還在' ELSE '拿掉了' END, c1, h1, s1, c2, COALESCE(left(e_bad, 30), '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (203, '棚架與建物的分類', false, SQLERRM);
END $$;

-- 204. 後台合併分類時幾何的分類跟著換（0054，admin._reclass）：甲同時有來源（次要、是主點的分類）與目的（主分類）→ 主點的分類改成目的；
--      乙只有來源（是主點的次要分類）→ 由外鍵跟著換成目的。沒處理時甲的主點會被外鍵清成沿用（不報錯，地圖改用主分類畫）
DO $$
DECLARE x bigint; y bigint; gx bigint; gy bigint; e text; tx text; ty text;
BEGIN
  INSERT INTO core.feature_type (code, parent_code, name_zh) VALUES
    ('LMK.LIFE.ZQGA', 'LMK.LIFE', '測試-幾何分類甲'), ('LMK.LIFE.ZQGB', 'LMK.LIFE', '測試-幾何分類乙');
  INSERT INTO core.geom (geom) VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(161900, 2455000), 3826))) RETURNING id INTO gx;
  INSERT INTO core.geom (geom) VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(161920, 2455000), 3826))) RETURNING id INTO gy;
  INSERT INTO core.feature (name) VALUES ('冒煙幾何分類甲') RETURNING id INTO x;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (x, 'LMK.LIFE.ZQGB', true), (x, 'LMK.LIFE.ZQGA', false);
  INSERT INTO core.feature_geom (feature_id, geom_id, role, type_code) VALUES (x, gx, 'anchor', 'LMK.LIFE.ZQGA');
  INSERT INTO core.feature (name) VALUES ('冒煙幾何分類乙') RETURNING id INTO y;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (y, 'LMK.LIFE.CONV', true), (y, 'LMK.LIFE.ZQGA', false);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (y, gy, 'anchor');
  INSERT INTO core.feature_geom_class (feature_id, geom_id, type_code) VALUES (y, gy, 'LMK.LIFE.ZQGA');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  e := pg_temp.app($q$SELECT admin.merge_type('LMK.LIFE.ZQGA', 'LMK.LIFE.ZQGB')$q$, 'smoke.admin');
  SELECT type_code INTO tx FROM core.feature_geom WHERE feature_id = x AND geom_id = gx;
  SELECT type_code INTO ty FROM core.feature_geom_class WHERE feature_id = y AND geom_id = gy;
  INSERT INTO t_result VALUES (204, '後台合併分類：幾何的主分類、次要分類跟著改成目的分類',
    COALESCE(e IS NULL AND tx = 'LMK.LIFE.ZQGB' AND ty = 'LMK.LIFE.ZQGB', false),
    format('合併：%s；甲的主點分類 %s；乙的主點次要分類 %s', COALESCE(e, '成功'), COALESCE(tx, '（清成沿用）'), COALESCE(ty, '（被刪）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (204, '後台合併分類時幾何的分類', false, SQLERRM);
END $$;

-- 205. 拿掉範圍（0055，決策紀錄第 27 條）：地標連上建物面 → 擋；沒有地標分類允許 footprint 或預設是範圍；
--      真實資料沒有地標的範圍連結、地標面圖層只剩區塊（地標本身是一個構造時，例如湖心亭的棚架面，見第 202 項）
DO $$
DECLARE gb bigint; ga bigint; b bigint; l bigint; e1 text; n_fp int; n_type int; n_def int; n_area int;
BEGIN
  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(162100, 2455000), 3826), 15, 1)), 'tc_bld') RETURNING id INTO gb;
  INSERT INTO core.feature (name) VALUES ('冒煙拿掉範圍大樓') RETURNING id INTO b;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (b, 'STR.BLD', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (b, gb, 'footprint');
  INSERT INTO core.geom (geom) VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(162100, 2455000), 3826))) RETURNING id INTO ga;
  INSERT INTO core.feature (name) VALUES ('冒煙拿掉範圍量販') RETURNING id INTO l;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (l, 'LMK.LIFE.HYPER', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (l, ga, 'anchor');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  BEGIN
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (l, gb, 'footprint');
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    e1 := '（沒擋）';
  EXCEPTION WHEN raise_exception THEN e1 := SQLERRM; END;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT count(*) INTO n_fp FROM core.feature_geom fg JOIN core.feature_class lp ON lp.feature_id = fg.feature_id AND lp.is_primary
  WHERE fg.role = 'footprint' AND split_part(COALESCE(fg.type_code, lp.type_code), '.', 1) = 'LMK';
  SELECT count(*) INTO n_type FROM core.feature_type t
  WHERE (t.code = 'LMK' OR t.code LIKE 'LMK.%') AND 'footprint' = ANY (COALESCE(core.type_allowed_roles(t.code), '{}'));
  SELECT count(*) INTO n_def FROM core.feature_type WHERE (code = 'LMK' OR code LIKE 'LMK.%') AND default_link = 'footprint';
  SELECT count(*) INTO n_area FROM pub.landmark_area WHERE role <> 'site';
  INSERT INTO t_result VALUES (205, '拿掉範圍：地標連建物面擋；沒有地標分類允許或預設範圍；資料裡沒有地標的範圍連結、地標面只剩區塊',
    COALESCE(e1 LIKE '%不允許幾何角色 footprint%' AND n_fp = 0 AND n_type = 0 AND n_def = 0 AND n_area = 0, false),
    format('連建物面：%s；範圍連結 %s、允許的分類 %s、預設範圍 %s、地標面不是區塊的 %s', left(e1, 40), n_fp, n_type, n_def, n_area));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (205, '拿掉範圍', false, SQLERRM);
END $$;

-- 206. 重要建物（0056，決策紀錄第 12 條 2026-10-28 補充）：海面上的測試建物設成重要地標（z12 出現、z13 標名稱）。
--      小比例尺在地標點圖層畫代表點（建物的點樣式），畫到 z16（建物面 z17 起標名稱的前一級）；z17 起換回建物面標名稱。
--      點的顯示設定最大級預設就是 16，暫時調到 20，驗「建物面標名稱的前一級」這條規則本身（改壞 bld_point_past_face）
DO $$
DECLARE g bigint; b bigint; nm bytea := convert_to('冒煙重要建物', 'UTF8'); v record; in0 boolean;
        t12 record; t13 record; t16 record; t17 record; l12 bytea; l13 bytea; l16 bytea; l17 bytea; b17 bytea;
BEGIN
  SELECT * INTO t12 FROM pg_temp.tile_of(140000, 2380000, 12);
  SELECT * INTO t13 FROM pg_temp.tile_of(140000, 2380000, 13);
  SELECT * INTO t16 FROM pg_temp.tile_of(140000, 2380000, 16);
  SELECT * INTO t17 FROM pg_temp.tile_of(140000, 2380000, 17);
  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(140000, 2380000), 3826), 20, 'quad_segs=1')), 'tc_bld') RETURNING id INTO g;
  INSERT INTO core.feature (name) VALUES ('冒煙重要建物') RETURNING id INTO b;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (b, 'STR.BLD', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (b, g, 'footprint');
  in0 := EXISTS (SELECT 1 FROM pub.landmark_point WHERE id = b);
  INSERT INTO core.featured_landmark (feature_id, min_zoom, label_min_zoom, reason) VALUES (b, 12, 13, '冒煙測試：重要建物');
  UPDATE core.feature_type_display SET max_zoom = 20 WHERE type_code = 'STR.BLD' AND role = 'anchor';
  SELECT min_zoom, max_zoom, label_min_zoom, style_key, is_featured, is_derived INTO v FROM pub.landmark_point WHERE id = b;
  SET LOCAL ROLE martin_ro;
  l12 := COALESCE(pub.tile_landmark_point(12, t12.tx, t12.ty), '');
  l13 := COALESCE(pub.tile_landmark_point(13, t13.tx, t13.ty), '');
  l16 := COALESCE(pub.tile_landmark_point(16, t16.tx, t16.ty), '');
  l17 := COALESCE(pub.tile_landmark_point(17, t17.tx, t17.ty), '');
  b17 := COALESCE(pub.tile_building(17, t17.tx, t17.ty), '');
  RESET ROLE;
  UPDATE core.feature_type_display SET max_zoom = 16 WHERE type_code = 'STR.BLD' AND role = 'anchor';
  INSERT INTO t_result VALUES (206, '重要建物：z12～16 畫代表點（建物的點樣式、z13 起標名稱），z17 起換回建物面標名稱',
    COALESCE(NOT in0 AND v.min_zoom = 12 AND v.max_zoom = 16 AND v.label_min_zoom = 13 AND v.style_key = 'lmk.point.bldg'
             AND v.is_featured AND v.is_derived, false)
      AND length(l12) > 0 AND position(nm IN l12) = 0 AND position(nm IN l13) > 0 AND position(nm IN l16) > 0
      AND position(nm IN l17) = 0 AND position(nm IN b17) > 0,
    format('設之前在地標點 %s；點 z%s～%s、名稱 z%s、樣式 %s、重要 %s；地標點圖磚 z12 %s B 含名=%s、z13 含名=%s、z16 含名=%s、z17 含名=%s；建物圖磚 z17 含名=%s',
      in0, v.min_zoom, v.max_zoom, v.label_min_zoom, v.style_key, v.is_featured, length(l12), position(nm IN l12) > 0,
      position(nm IN l13) > 0, position(nm IN l16) > 0, position(nm IN l17) > 0, position(nm IN b17) > 0));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (206, '重要建物', false, SQLERRM);
END $$;

-- 207. 重要道路（0056）：海面上的四級道路（z15 出現、z16 標名稱）設成重要地標（z10 出現、z12 標名稱）：線和名稱都提前。
--      中心線（標名稱）與單線的出現級、中心線的名稱級都跟著；z10 低於交通圖層原本的最小出現級，要靠 pub.tile_layer_zoom 計入
DO $$
DECLARE g bigint; r bigint; nm bytea := convert_to('冒煙重要道路', 'UTF8'); z0 smallint; tl record; ts smallint; lz smallint;
        t10 record; t12 record; l10 bytea; l12 bytea; s10 bytea;
BEGIN
  SELECT * INTO t10 FROM pg_temp.tile_of(125300, 2380000, 10);
  SELECT * INTO t12 FROM pg_temp.tile_of(125300, 2380000, 12);
  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_SetSRID(ST_MakeLine(ST_MakePoint(125000, 2380000), ST_MakePoint(125600, 2380000)), 3826)), 'osm') RETURNING id INTO g;
  INSERT INTO core.feature (name) VALUES ('冒煙重要道路') RETURNING id INTO r;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (r, 'TRN.9420600.LV4', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role, as_shape) VALUES (r, g, 'centerline', true);
  SELECT min(min_zoom) INTO z0 FROM pub.transport_line WHERE id = r;
  INSERT INTO core.featured_landmark (feature_id, min_zoom, label_min_zoom, reason) VALUES (r, 10, 12, '冒煙測試：重要道路');
  PERFORM set_config('t.road', r::text, true);
  SELECT min(min_zoom) AS mz, min(label_min_zoom) AS lz INTO tl FROM pub.transport_line WHERE id = r;
  SELECT min(min_zoom) INTO ts FROM pub.transport_single WHERE id = r;
  SELECT min_zoom INTO lz FROM pub.tile_layer_zoom WHERE tile_layer = 'transport_line';
  SET LOCAL ROLE martin_ro;
  l10 := COALESCE(pub.tile_transport_line(10, t10.tx, t10.ty), '');
  l12 := COALESCE(pub.tile_transport_line(12, t12.tx, t12.ty), '');
  s10 := COALESCE(pub.tile_transport_single(10, t10.tx, t10.ty), '');
  RESET ROLE;
  INSERT INTO t_result VALUES (207, '重要道路：中心線與單線 z10 出現、中心線 z12 標名稱（圖層最小出現級跟著提前）',
    COALESCE(z0 = 15 AND tl.mz = 10 AND tl.lz = 12 AND ts = 10 AND lz <= 10, false)
      AND length(l10) > 0 AND position(nm IN l10) = 0 AND position(nm IN l12) > 0 AND length(s10) > 0,
    format('設之前出現 z%s；中心線 z%s、名稱 z%s；單線 z%s；交通圖層最小出現級 z%s；中心線圖磚 z10 %s B 含名=%s、z12 含名=%s；單線圖磚 z10 %s B',
      z0, tl.mz, tl.lz, ts, lz, length(l10), position(nm IN l10) > 0, position(nm IN l12) > 0, length(s10)));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (207, '重要道路', false, SQLERRM);
END $$;

-- 208. 後台的重要地標（0056）：建物可以設（地圖上立刻有代表點）；點到建物、道路查得到；道路的分類設定級數依中心線算；
--      建物的出現級晚於建物面標名稱時列為「延後」，也列在 v_featured_landmark_invalid（點一級都畫不出來）
DO $$
DECLARE bd bigint := pg_temp.sid(2); r bigint := NULLIF(current_setting('t.road', true), '')::bigint;
        e_b text; e_late text; bb record; br record; vr record; issue_bd text; inv_bd text;
BEGIN
  e_b := pg_temp.app(format('SELECT admin.set_featured(%s, 12::smallint, 13::smallint, %L)', bd, '冒煙測試：重要建物'), 'smoke.admin');
  SELECT * INTO bb FROM admin.landmark_brief(bd);
  SELECT * INTO br FROM admin.landmark_brief(r);
  SELECT default_min_zoom, default_label_min_zoom, issue INTO vr FROM admin.v_featured WHERE feature_id = r;
  e_late := pg_temp.app(format('SELECT admin.set_featured(%s, 17::smallint, NULL, %L)', bd, '冒煙測試：太晚'), 'smoke.admin');
  SELECT issue INTO issue_bd FROM admin.v_featured WHERE feature_id = bd;
  SELECT problem INTO inv_bd FROM core.v_featured_landmark_invalid WHERE feature_id = bd;
  PERFORM pg_temp.app(format('SELECT admin.remove_featured(%s)', bd), 'smoke.admin');
  INSERT INTO t_result VALUES (208, '後台重要地標：建物可以設、點到建物與道路查得到；道路的分類級數依中心線；太晚的列為延後與無效',
    CASE WHEN r IS NULL THEN NULL ELSE
      e_b IS NULL AND COALESCE(bb.featured AND bb.min_zoom = 12 AND bb.label_min_zoom = 13, false)
      AND COALESCE(br.name = '冒煙重要道路' AND br.featured AND br.min_zoom = 10, false)
      AND COALESCE(vr.default_min_zoom = 15 AND vr.default_label_min_zoom = 16 AND vr.issue IS NULL, false)
      AND e_late IS NULL AND COALESCE(issue_bd = 'later', false) AND COALESCE(inv_bd LIKE '%最大級%', false) END,
    CASE WHEN r IS NULL THEN '無法驗證：第 207 項沒有建出測試道路' ELSE
    format('設建物：%s；建物 %s（重要 %s、z%s、名稱 z%s）；道路 %s（重要 %s、z%s）；道路的分類設定 z%s、名稱 z%s、問題 %s；太晚：%s、問題 %s、無效 %s',
      COALESCE(e_b, '成功'), bb.name, bb.featured, bb.min_zoom, bb.label_min_zoom, br.name, br.featured, br.min_zoom,
      vr.default_min_zoom, vr.default_label_min_zoom, COALESCE(vr.issue, '無'), COALESCE(e_late, '成功'), issue_bd, inv_bd) END);
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (208, '後台重要地標', false, SQLERRM);
END $$;

-- 165. 只改屬性不清圖磚快取（0043）：feature_class 的 t99_tiles_notify 只在分類本身變動時通知
INSERT INTO t_result
SELECT 165, '只改屬性不清圖磚快取（t99_tiles_notify 只看 feature_id、type_code、is_primary）',
       COALESCE(pg_get_triggerdef(tg.oid) LIKE '%UPDATE OF feature_id, type_code, is_primary%', false),
       COALESCE(pg_get_triggerdef(tg.oid), '（沒有這個觸發器）')
FROM (SELECT 1) one
LEFT JOIN pg_trigger tg ON tg.tgrelid = 'core.feature_class'::regclass AND tg.tgname = 't99_tiles_notify';

-- 110. 編輯後清除圖磚快取（0018）：影響圖磚的表都有發通知的觸發器（通知在提交後才送，回滾的冒煙測試觀察不到，改查目錄）
INSERT INTO t_result
SELECT 110, '清快取：影響圖磚的表都有 t99_tiles_notify（每個指令一次）',
       count(*) FILTER (WHERE tg.oid IS NULL) = 0,
       COALESCE('缺：' || string_agg(t, '、') FILTER (WHERE tg.oid IS NULL), '全部都有')
FROM unnest(ARRAY['core.feature', 'core.geom', 'core.feature_geom', 'core.feature_class', 'core.feature_name',
                  'core.featured_landmark', 'core.feature_type', 'core.feature_type_display', 'ref.feature_status',
                  'core.feature_type_mapping', 'ref.feature_level', 'core.app_setting', 'core.feature_geom_class',
                  'core.feature_relation']
            -- 0072：圖層登記與主要分類的指定（還沒套用時不列）
            || CASE WHEN to_regclass('core.map_layer') IS NULL THEN '{}'::text[] ELSE ARRAY['core.map_layer', 'core.map_layer_main'] END
            -- 0093：依密度算出的出現級
            || CASE WHEN to_regclass('core.feature_zoom_auto') IS NULL THEN '{}'::text[] ELSE ARRAY['core.feature_zoom_auto'] END
            -- 0117：有效機敏的圖徵
            || CASE WHEN to_regclass('core.feature_sensitive') IS NULL THEN '{}'::text[] ELSE ARRAY['core.feature_sensitive'] END) t
LEFT JOIN pg_trigger tg ON tg.tgrelid = t::regclass AND tg.tgname = 't99_tiles_notify' AND NOT tg.tgisinternal;

-- 75. 全部圖徵的代表點與即時計算一致（defer_village 匯入後忘了重算 → 圖徵在地圖上消失且不報錯）
-- 掃全部圖徵（一次數十秒）：逐一改壞時（deploy/scripts/smoke-breaks.sh）以 -v skip_slow=1 略過，記為無法驗證
\if :{?skip_slow}
INSERT INTO t_result VALUES (75, '全部圖徵代表點一致', NULL, '略過（-v skip_slow=1）');
\else
INSERT INTO t_result
SELECT 75, '全部圖徵代表點一致（core.v_rep_point_mismatch 為 0 筆）', count(*) = 0, count(*)::text || ' 筆不一致'
FROM core.v_rep_point_mismatch;
\endif

-- 76. 服務範圍外與 z0 的圖磚不報錯（範圍外不做坐標轉換）
DO $$
DECLARE l0 int; lf int;
BEGIN
  SET LOCAL ROLE martin_ro;
  l0 := COALESCE(length(pub.tile_landmark_point(0, 0, 0)), 0) + COALESCE(length(pub.tile_building(0, 0, 0)), 0)
      + COALESCE(length(pub.tile_landmark_area(0, 0, 0)), 0);
  lf := COALESCE(length(pub.tile_landmark_point(14, 5000, 6000)), 0) + COALESCE(length(pub.tile_building(14, 5000, 6000)), 0)
      + COALESCE(length(pub.tile_landmark_area(14, 5000, 6000)), 0);
  RESET ROLE;
  INSERT INTO t_result VALUES (76, '範圍外圖磚回空、z0 不報錯', lf = 0, format('z0=%s bytes、範圍外=%s bytes', l0, lf));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (76, '範圍外圖磚回空、z0 不報錯', false, SQLERRM);
END $$;

-- 209. 重複（0058，決策紀錄第 26 條）：一般的修改不能設成「重複」、也不能從「重複」改回（要經由「標為重複」「取消重複」，22-4）；
--      重複的不畫在地圖上；0058 把地標的合併至轉成重複於之後，地標沒有 0058 之前留下的已合併
--      （0059 起面可以 Merge：地標範圍合併後被併掉的那筆是已合併，屬正常，不算；2026-11-28 測試站的草悟道 3 筆）
DO $$
DECLARE a bigint; d bigint; e1 text; e2 text; n_merged int;
BEGIN
  a := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙重複保留', 'LMK.LIFE.FOOD', %s, 'anchor')$q$, pg_temp.pt(219100, 2670000)));
  d := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙重複多的', 'LMK.LIFE.FOOD', %s, 'anchor')$q$, pg_temp.pt(219101, 2670001)));
  IF a IS NULL OR d IS NULL THEN
    INSERT INTO t_result VALUES (209, '重複', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  e1 := pg_temp.app(format($q$UPDATE edit.feature SET status = 'duplicate', base_version = %s WHERE id = %s$q$, pg_temp.ver(d), d));
  -- 「標為重複」22-4 才有：這裡直接寫
  UPDATE core.feature SET status = 'duplicate', exist_to = core.today_tw(), exist_to_prec = 'D' WHERE id = d;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from) VALUES (d, a, 'duplicate_of', core.today_tw());
  e2 := pg_temp.app(format($q$UPDATE edit.feature SET status = 'active', base_version = %s WHERE id = %s$q$, pg_temp.ver(d), d));
  SELECT count(*) INTO n_merged FROM core.feature f
  WHERE f.status = 'merged' AND core.is_landmark(f.id)
    AND NOT EXISTS (SELECT 1 FROM core.feature_relation r
                    WHERE r.from_feature = f.id AND r.rel_type = 'merged_into'
                      AND r.valid_from >= (SELECT (m.applied_at AT TIME ZONE 'Asia/Taipei')::date
                                           FROM public.schema_migrations m WHERE m.version LIKE '0058%'));
  INSERT INTO t_result VALUES (209, '重複：一般的修改不能設成重複、不能從重複改回；重複的不畫；地標沒有 0058 之前留下的已合併',
    COALESCE(e1 LIKE '%標為重複%' AND e2 LIKE '%取消重複%' AND n_merged = 0
      AND (SELECT status FROM core.feature WHERE id = d) = 'duplicate'
      AND NOT EXISTS (SELECT 1 FROM pub.landmark_point WHERE id = d), false),
    format('設成重複：%s／從重複改回：%s／0058 之前留下的已合併地標 %s 筆', COALESCE(e1, '（沒擋）'), COALESCE(e2, '（沒擋）'), n_merged));
END $$;

-- 210. Group（0058，決策紀錄第 26 條）：可多層、可以有多個父圖徵；不能繞圈（間接也擋）、已結束的不算；
--      觸發器函式不給 PUBLIC；轉換後沒有設施分區、屬於
DO $$
DECLARE a bigint; b bigint; c bigint; x bigint; e_multi text; e_cyc text; e_ended text; n_part int; n_old int; pub_exec boolean;
BEGIN
  a := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙Group甲', 'LMK.LIFE.DEPT', %s, 'anchor')$q$, pg_temp.pt(219200, 2670000)));
  b := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙Group乙', 'LMK.LIFE.DEPT', %s, 'anchor')$q$, pg_temp.pt(219201, 2670001)));
  c := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙Group丙', 'LMK.LIFE.DEPT', %s, 'anchor')$q$, pg_temp.pt(219202, 2670002)));
  x := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙Group路口', 'LMK.LIFE.DEPT', %s, 'anchor')$q$, pg_temp.pt(219203, 2670003)));
  IF a IS NULL OR b IS NULL OR c IS NULL OR x IS NULL THEN
    INSERT INTO t_result VALUES (210, 'Group', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  -- 丙 → 乙 → 甲（多層）；路口同時屬於甲、乙（多個父圖徵）
  BEGIN
    INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (b, a, 'grouped_in'), (c, b, 'grouped_in'),
      (x, a, 'grouped_in'), (x, b, 'grouped_in');
  EXCEPTION WHEN OTHERS THEN e_multi := SQLERRM; END;
  -- 甲 → 丙：甲已經是丙的上層（間接）
  BEGIN
    INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (a, c, 'grouped_in');
  EXCEPTION WHEN OTHERS THEN e_cyc := SQLERRM; END;
  -- 丙 → 乙結束之後，甲 → 丙就沒有繞圈
  UPDATE core.feature_relation SET valid_to = core.today_tw() WHERE from_feature = c AND to_feature = b AND rel_type = 'grouped_in';
  BEGIN
    INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (a, c, 'grouped_in');
  EXCEPTION WHEN OTHERS THEN e_ended := SQLERRM; END;
  pub_exec := has_function_privilege('public', 'core.trg_group_no_cycle()', 'EXECUTE');
  SELECT count(*) INTO n_part FROM core.feature_class WHERE type_code = 'LMK.PART';
  SELECT count(*) INTO n_old FROM core.feature_relation WHERE rel_type = 'part_of' AND valid_to IS NULL;
  INSERT INTO t_result VALUES (210, 'Group：多層、多個父圖徵可以；繞圈（間接）擋、已結束的不算；觸發器不給 PUBLIC；沒有設施分區、屬於',
    COALESCE(e_multi IS NULL AND e_cyc LIKE '%不能繞圈%' AND e_ended IS NULL AND NOT pub_exec AND n_part = 0 AND n_old = 0, false),
    format('多層與多個父圖徵：%s／繞圈：%s／結束後：%s／PUBLIC 可執行=%s／設施分區 %s 筆、屬於 %s 筆',
           COALESCE(e_multi, 'OK'), COALESCE(e_cyc, '（沒擋）'), COALESCE(e_ended, 'OK'), pub_exec, n_part, n_old));
END $$;

-- 211. 同一種角色只有一個形狀（0059，決策紀錄第 26 條；0074 起是角色數量規則）：有規則的（0085 起是地標的主點最多 1 個；
--      之前是交通的中心線）再連一個 → 擋；只差在單線標記的可以（0085 起沒有限中心線的規則，不再驗）；出入口可以好幾個；水系 0077 起不限（再加一個河道面可以，使用者決定第 2 點）；
--      拆開時同一個形狀列兩次擋；實際資料沒有違反的（0082 起地標只算主點，第 174、202 項建的兩個區塊、兩個棚架面不算）；合成紀錄表（core.geom_dissolved）後端不能直接寫
DO $$
DECLARE f bigint; t bigint; g bigint; lm bigint; e_dup text; e_single text; e_ent text; e_add text; e_split text; n_bad int; n_sf int;
BEGIN
  IF NOT pg_temp.has_0059(211, '同一種角色只有一個形狀') THEN RETURN; END IF;
  f := pg_temp.mkwater('LINESTRING(160000 2456000, 160100 2456000)',
                       'POLYGON((160000 2456100, 160010 2456100, 160010 2456110, 160000 2456110, 160000 2456100))');
  IF to_regclass('core.route_member') IS NULL THEN
    -- 地標的第二個主點（0085 起交通不限，改用地標）
    INSERT INTO core.feature (name) VALUES ('測試-Claude-兩個主點') RETURNING id INTO t;
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (t, 'LMK.LIFE.CONV', true);
    INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('POINT(160000 2456500)', 3826)), 'osm') RETURNING id INTO g;
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (t, g, 'anchor');
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
    BEGIN
      INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('POINT(160010 2456500)', 3826)), 'osm') RETURNING id INTO g;
      INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (t, g, 'anchor');
      SET CONSTRAINTS core.t95_integrity IMMEDIATE;
      SET CONSTRAINTS core.t95_integrity DEFERRED;
    EXCEPTION WHEN OTHERS THEN e_dup := SQLERRM; END;
  ELSE
    -- 交通的第二條中心線（同角色、同標記；0085 之前）
    INSERT INTO core.feature (name) VALUES ('測試-Claude-兩條中心線') RETURNING id INTO t;
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (t, 'TRN.9420600', true);
    PERFORM pg_temp.addline(t, 'LINESTRING(160000 2456500, 160100 2456500)');
    BEGIN
      PERFORM pg_temp.addline(t, 'LINESTRING(160200 2456500, 160300 2456500)');
    EXCEPTION WHEN OTHERS THEN e_dup := SQLERRM; END;
    -- 標單線的中心線（只差在單線標記）：可以
    BEGIN
      PERFORM pg_temp.addline(t, 'LINESTRING(160400 2456500, 160500 2456500)', true);
    EXCEPTION WHEN OTHERS THEN e_single := SQLERRM; END;
  END IF;
  -- 出入口兩個（地標）
  BEGIN
    INSERT INTO core.feature (name) VALUES ('測試-Claude-兩個出入口') RETURNING id INTO lm;
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (lm, 'LMK.LIFE.CONV', true);
    INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('POINT(160500 2456000)', 3826)), 'osm') RETURNING id INTO g;
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (lm, g, 'anchor');
    INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('POINT(160505 2456000)', 3826)), 'osm') RETURNING id INTO g;
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (lm, g, 'entrance');
    INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText('POINT(160495 2456000)', 3826)), 'osm') RETURNING id INTO g;
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (lm, g, 'entrance');
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
  EXCEPTION WHEN OTHERS THEN e_ent := SQLERRM; END;
  -- 編輯頁替已有河道面的水系再加一個面（0077 起可以）
  e_add := pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'surface', %s)$q$,
           f, pg_temp.ver(f), pg_temp.box(160080, 2456200, 5)));
  SELECT count(*) INTO n_sf FROM core.feature_geom WHERE feature_id = f AND role = 'surface';
  -- 拆開時同一個形狀列兩次
  g := pg_temp.wgeom(f, 'surface');
  e_split := pg_temp.app(format($q$SELECT edit.shape_split(%s, %s, '[{"geomId": %s, "version": %s, "parts": [1]}, {"geomId": %s, "version": %s, "parts": [1]}]')$q$,
             f, pg_temp.ver(f), g, pg_temp.gver(g), g, pg_temp.gver(g)));
  SELECT count(*) INTO n_bad FROM (SELECT 1 FROM core.feature_geom fg JOIN core.feature_class c ON c.feature_id = fg.feature_id AND c.is_primary
                                  WHERE fg.role <> 'entrance' AND split_part(c.type_code, '.', 1) IN ('LMK', 'STR', 'TRN')   -- 0074：新增圖層不限；0077：水系不限
                                    AND NOT (split_part(c.type_code, '.', 1) = 'TRN' AND to_regclass('core.route_member') IS NULL)   -- 0085：交通不限
                                    AND NOT (split_part(c.type_code, '.', 1) = 'LMK' AND fg.role <> 'anchor'                 -- 0082：地標只有主點限 1 個
                                             AND to_regprocedure('edit.set_located_in(bigint,bigint)') IS NOT NULL)
                                  GROUP BY fg.feature_id, fg.role, fg.as_shape HAVING count(*) > 1) x;
  -- 合成紀錄只有資料庫函式能寫
  IF has_table_privilege('fgis_app', 'core.geom_dissolved', 'INSERT') OR has_table_privilege('public', 'core.geom_dissolved', 'SELECT') THEN
    n_bad := n_bad + 1000;
  END IF;
  INSERT INTO t_result VALUES (211, '同一種角色只有一個形狀：有規則的第二個擋（0085 起地標主點）、出入口可以；水系再加一個面可以、拆開列兩次擋；實際資料沒有違反',
    COALESCE((e_dup LIKE '%feature_geom_one_shape_uq%' OR e_dup LIKE '%最多只能有 1 個%') AND e_single IS NULL AND e_ent IS NULL AND e_add IS NULL AND n_sf = 2
             AND e_split LIKE '%只能列一次%' AND n_bad = 0, false),
    format('第二個（主點或中心線）：%s／單線：%s／出入口：%s／水系再加面：%s（%s 個）／拆開列兩次：%s／違反 %s 組（1000 以上＝合成紀錄表的權限不對）；0059 轉換的合成紀錄 %s 筆',
           COALESCE(e_dup, '（沒擋）'), COALESCE(e_single, 'OK'), COALESCE(e_ent, 'OK'), COALESCE(e_add, 'OK'), n_sf, COALESCE(e_split, '（沒擋）'), n_bad,
           (SELECT count(*) FROM core.geom_dissolved WHERE why LIKE '0059%')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (211, '同一種角色只有一個形狀', false, SQLERRM);
END $$;

-- 212. 合成一個形狀（0059，core.dissolve_shapes）：兩個相接的面 → 一塊、面積相加；三段線（前兩段頭尾相接、第三段另一處）
--      → 前兩段接成一段、方向照原本（西→東）、共 2 段；中心線在面的邊界切開時，已經有單線的形狀 → 面外那段併進它（不另存）
DO $$
DECLARE surf geometry; lines geometry; f bigint; n_c int; single_len float8; ok_s boolean; ok_l boolean; ok_c boolean;
BEGIN
  IF NOT pg_temp.has_0059(212, '合成一個形狀') THEN RETURN; END IF;
  surf := core.dissolve_shapes('surface', ARRAY[
    ST_GeomFromText('MULTIPOLYGON(((0 0, 10 0, 10 10, 0 10, 0 0)))', 3826), ST_GeomFromText('MULTIPOLYGON(((10 0, 20 0, 20 10, 10 10, 10 0)))', 3826)]);
  ok_s := ST_NumGeometries(surf) = 1 AND abs(ST_Area(surf) - 200) < 1e-6 AND ST_IsValid(surf);
  lines := core.dissolve_shapes('centerline', ARRAY[
    ST_GeomFromText('MULTILINESTRING((0 0, 100 0))', 3826), ST_GeomFromText('MULTILINESTRING((100 0, 250 0), (0 50, 30 50))', 3826)]);
  ok_l := ST_NumGeometries(lines) = 2
    AND EXISTS (SELECT 1 FROM ST_Dump(lines) p WHERE abs(ST_Length(p.geom) - 250) < 1e-6
                AND ST_X(ST_StartPoint(p.geom)) = 0 AND ST_X(ST_EndPoint(p.geom)) = 250);
  -- 面在 x 219100～219200；中心線 219000～219300（兩頭在面外）；另有一條已標單線的 219500～219600
  f := pg_temp.mkwater('LINESTRING(219000 2677000, 219300 2677000)',
                       'POLYGON((219100 2676990, 219200 2676990, 219200 2677010, 219100 2677010, 219100 2676990))');
  PERFORM pg_temp.addline(f, 'LINESTRING(219500 2677000, 219600 2677000)', true);
  PERFORM core.split_centerline_by_surface(f);
  SELECT count(*) INTO n_c FROM core.feature_geom WHERE feature_id = f AND role = 'centerline';
  SELECT ST_Length(pg_temp.m(g.geom)) INTO single_len FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
  WHERE fg.feature_id = f AND fg.role = 'centerline' AND fg.as_shape;
  ok_c := n_c = 2 AND abs(single_len - 300) < 0.01;
  INSERT INTO t_result VALUES (212, '合成一個形狀：相接的面成一塊、相接的線接成一段且方向不變；切開中心線時面外那段併進已有的單線形狀',
    COALESCE(ok_s AND ok_l AND ok_c, false),
    format('面：%s 塊 %s m²／線：%s 段／中心線 %s 條、單線長 %s m', ST_NumGeometries(surf), round(ST_Area(surf)::numeric, 1),
           ST_NumGeometries(lines), n_c, round(single_len::numeric, 2)));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (212, '合成一個形狀', false, SQLERRM);
END $$;

-- 213～217 用：0061 套用了沒有；新增一筆測試地標、測試建物（回傳 id）
CREATE FUNCTION pg_temp.has_0061(no int, item text) RETURNS boolean LANGUAGE plpgsql AS $f$
BEGIN
  IF to_regprocedure('edit.feature_relations(bigint)') IS NULL THEN
    INSERT INTO t_result VALUES (no, item, NULL, '0061 還沒套用');
    RETURN false;
  END IF;
  RETURN true;
END $f$;
CREATE FUNCTION pg_temp.lm(name text, x float8, y float8) RETURNS bigint LANGUAGE plpgsql AS $f$
BEGIN
  RETURN pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES (%L, 'LMK.LIFE.DEPT', %s, 'anchor')$q$, name, pg_temp.pt(x, y)));
END $f$;
CREATE FUNCTION pg_temp.bld(name text, x float8, y float8) RETURNS bigint LANGUAGE plpgsql AS $f$
BEGIN
  -- 0080 起建物走通用編輯（edit.feature 帶第一個建物面）
  RETURN pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES (%L, 'STR.BLD.HIGHRISE', 'footprint', pg_temp.buf(%s, 8, 'quad_segs=1'))$q$, name, pg_temp.pt(x, y)));
END $f$;
-- 0080：一筆建物的建物面 id（形狀操作要帶；有好幾個時取最小的）
CREATE FUNCTION pg_temp.bg(f bigint) RETURNS bigint LANGUAGE sql STABLE AS $f$
  SELECT min(geom_id) FROM core.feature_geom WHERE feature_id = f AND role = 'footprint'
$f$;
CREATE FUNCTION pg_temp.rel(j jsonb, k text, id bigint) RETURNS boolean LANGUAGE sql IMMUTABLE AS $f$
  SELECT EXISTS (SELECT 1 FROM jsonb_array_elements(j -> k) e WHERE (e ->> 'id')::bigint = id)
$f$;

-- 213. 關係樹（0061，決策紀錄第 26 條 2026-10-29）：歸屬於、底下的、坐落於、坐落在這棟的、歷史（兩個方向）都列得出來；
--      被否決的坐落於不列；後端（fgis_app）讀得到
DO $$
DECLARE a bigint; b bigint; c bigint; e bigint; bd bigint; ja jsonb; jb jsonb; jc jsonb; je jsonb; jbd jsonb; e_app text; ok boolean;
BEGIN
  IF NOT pg_temp.has_0061(213, '關係樹') THEN RETURN; END IF;
  a := pg_temp.lm('冒煙關係甲', 150300, 2610000);
  b := pg_temp.lm('冒煙關係乙', 150301, 2610001);
  c := pg_temp.lm('冒煙關係丙', 150302, 2610002);
  e := pg_temp.lm('冒煙關係丁', 150303, 2610003);
  bd := pg_temp.bld('冒煙關係大樓', 150320, 2610020);
  IF a IS NULL OR b IS NULL OR c IS NULL OR e IS NULL OR bd IS NULL THEN
    INSERT INTO t_result VALUES (213, '關係樹', false, '新增失敗：' || current_setting('t.err'));
    RETURN;
  END IF;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status) VALUES
    (b, a, 'grouped_in', core.today_tw(), 'confirmed'),
    (c, bd, 'located_in', core.today_tw(), 'confirmed'),
    (e, bd, 'located_in', core.today_tw(), 'rejected'),
    (e, c, 'split_from', core.today_tw(), 'confirmed');
  ja := edit.feature_relations(a); jb := edit.feature_relations(b); jc := edit.feature_relations(c);
  je := edit.feature_relations(e); jbd := edit.feature_relations(bd);
  e_app := pg_temp.app(format('SELECT edit.feature_relations(%s)', a));
  ok := pg_temp.rel(ja, 'children', b) AND pg_temp.rel(jb, 'parents', a)
    AND pg_temp.rel(jc, 'locatedIn', bd) AND pg_temp.rel(jbd, 'occupants', c) AND NOT pg_temp.rel(jbd, 'occupants', e)
    AND (SELECT bool_or((x ->> 'id')::bigint = e AND x ->> 'dir' = 'in' AND x ->> 'relType' = 'split_from') FROM jsonb_array_elements(jc -> 'history') x)
    AND (SELECT bool_or((x ->> 'id')::bigint = c AND x ->> 'dir' = 'out') FROM jsonb_array_elements(je -> 'history') x)
    AND jbd -> 'self' ->> 'kind' = 'building' AND ja -> 'self' ->> 'kind' = 'landmark'
    AND (jb -> 'parents' -> 0 ->> 'version') IS NOT NULL;
  INSERT INTO t_result VALUES (213, '關係樹：歸屬於、底下的、坐落於、坐落在這棟的、歷史（兩個方向）；否決的坐落於不列；後端讀得到',
    COALESCE(ok AND e_app IS NULL, false),
    format('甲的底下 %s 筆、乙的歸屬於 %s 筆、大樓的住戶 %s 筆、丙的歷史 %s 筆；後端讀：%s',
           jsonb_array_length(ja -> 'children'), jsonb_array_length(jb -> 'parents'), jsonb_array_length(jbd -> 'occupants'),
           jsonb_array_length(jc -> 'history'), COALESCE(e_app, 'OK')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (213, '關係樹', false, SQLERRM);
END $$;

-- 214. Group 的加入與解除（0061）：從子圖徵加父圖徵 → 關係建立、子圖徵版本號 +1、父圖徵不變；舊版本號擋；
--      從父圖徵解除 → 父圖徵版本號 +1；再解除一次擋（說明已被解除）；不是這兩筆的面板上改擋
DO $$
DECLARE a bigint; b bigint; c bigint; va int; vb int; e_add text; e_old text; e_off text; e_off2 text; e_self text; ok boolean;
BEGIN
  IF NOT pg_temp.has_0061(214, 'Group 的加入與解除') THEN RETURN; END IF;
  a := pg_temp.lm('冒煙Group父', 150340, 2610040);
  b := pg_temp.lm('冒煙Group子', 150341, 2610041);
  c := pg_temp.lm('冒煙Group旁人', 150342, 2610042);
  va := pg_temp.ver(a); vb := pg_temp.ver(b);
  e_self := pg_temp.app(format('SELECT edit.set_group(%s, %s, true, %s, %s)', b, a, c, pg_temp.ver(c)));
  e_add := pg_temp.app(format('SELECT edit.set_group(%s, %s, true, %s, %s)', b, a, b, vb));
  ok := e_add IS NULL AND pg_temp.ver(b) = vb + 1 AND pg_temp.ver(a) = va
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = b AND to_feature = a AND rel_type = 'grouped_in' AND valid_to IS NULL);
  e_old := pg_temp.app(format('SELECT edit.set_group(%s, %s, false, %s, %s)', b, a, b, vb));
  e_off := pg_temp.app(format('SELECT edit.set_group(%s, %s, false, %s, %s)', b, a, a, va));
  ok := ok AND e_off IS NULL AND pg_temp.ver(a) = va + 1
    AND NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = b AND to_feature = a AND rel_type = 'grouped_in' AND valid_to IS NULL);
  e_off2 := pg_temp.app(format('SELECT edit.set_group(%s, %s, false, %s, %s)', b, a, a, pg_temp.ver(a)));
  INSERT INTO t_result VALUES (214, 'Group 的加入與解除：只比對、增加面板上那一筆的版本號；舊版本號、重複解除、不相干的面板都擋',
    COALESCE(ok AND e_old LIKE '%已被其他人修改%' AND e_off2 LIKE '%沒有 Group 關係%' AND e_self LIKE '%其中一筆%', false),
    format('加入：%s；舊版本號：%s；解除：%s；再解除：%s；旁人：%s', COALESCE(e_add, 'OK'), COALESCE(e_old, '（沒擋）'),
           COALESCE(e_off, 'OK'), COALESCE(e_off2, '（沒擋）'), COALESCE(e_self, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (214, 'Group 的加入與解除', false, SQLERRM);
END $$;

-- 215. 標為重複、取消重複（0061，使用者選）：底下有子圖徵擋；標了 → 重複、結束日期、重複於、自己的歸屬於與坐落於結束、保留的那筆不動；
--      建物還有地標坐落於它時擋；取消 → 使用中、結束日期清掉、重複於結束、結束的關係不還原
DO $$
DECLARE k bigint; d bigint; p bigint; x bigint; o bigint; bd bigint; vk int; e_kid text; e_mark text; e_occ text; e_un text; ok1 boolean; ok2 boolean;
BEGIN
  IF NOT pg_temp.has_0061(215, '標為重複、取消重複') THEN RETURN; END IF;
  k := pg_temp.lm('冒煙重複保留', 150360, 2610060);
  d := pg_temp.lm('冒煙重複多的', 150361, 2610061);
  p := pg_temp.lm('冒煙重複父', 150362, 2610062);
  x := pg_temp.lm('冒煙重複子', 150363, 2610063);
  o := pg_temp.lm('冒煙重複住戶', 150364, 2610064);
  bd := pg_temp.bld('冒煙重複大樓', 150380, 2610080);
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status) VALUES
    (d, p, 'grouped_in', core.today_tw(), 'confirmed'), (x, d, 'grouped_in', core.today_tw(), 'confirmed'),
    (d, bd, 'located_in', core.today_tw(), 'confirmed'), (o, bd, 'located_in', core.today_tw(), 'confirmed');
  vk := pg_temp.ver(k);
  e_kid := pg_temp.app(format('SELECT edit.mark_duplicate(%s, %s, %s)', d, pg_temp.ver(d), k));
  UPDATE core.feature_relation SET valid_to = core.today_tw() WHERE from_feature = x AND to_feature = d;
  e_mark := pg_temp.app(format('SELECT edit.mark_duplicate(%s, %s, %s)', d, pg_temp.ver(d), k));
  ok1 := e_mark IS NULL AND (SELECT status = 'duplicate' AND exist_to IS NOT NULL FROM core.feature WHERE id = d)
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = d AND to_feature = k AND rel_type = 'duplicate_of' AND valid_to IS NULL)
    AND NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = d AND rel_type IN ('grouped_in', 'located_in') AND valid_to IS NULL)
    AND pg_temp.ver(k) = vk;
  e_occ := pg_temp.app(format('SELECT edit.mark_duplicate(%s, %s, %s)', bd, pg_temp.ver(bd), k));
  e_un := pg_temp.app(format('SELECT edit.unmark_duplicate(%s, %s)', d, pg_temp.ver(d)));
  ok2 := e_un IS NULL AND (SELECT status = 'active' AND exist_to IS NULL FROM core.feature WHERE id = d)
    AND NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = d AND rel_type = 'duplicate_of' AND valid_to IS NULL)
    AND NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = d AND rel_type = 'grouped_in' AND valid_to IS NULL);
  INSERT INTO t_result VALUES (215, '標為重複、取消重複：有子圖徵、建物有住戶擋；標了結束自己的關係、保留的不動；取消改回使用中、關係不還原',
    COALESCE(ok1 AND ok2 AND e_kid LIKE '%子圖徵%' AND e_occ LIKE '%坐落於這棟%', false),
    format('有子圖徵：%s；標為重複：%s（%s）；建物有住戶：%s；取消：%s（%s）', COALESCE(e_kid, '（沒擋）'), COALESCE(e_mark, 'OK'), ok1,
           COALESCE(e_occ, '（沒擋）'), COALESCE(e_un, 'OK'), ok2));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (215, '標為重複、取消重複', false, SQLERRM);
END $$;

-- 216. 從建物這邊解除坐落於（0061，使用者選）：記成否決（列還在、編輯頁不當成坐落於）、地標版本號 +1、關係樹不再列；
--      舊版本號、已經解除的擋
DO $$
DECLARE o bigint; bd bigint; vo int; e_old text; e_ok text; e_again text; lmode text; ok boolean;
BEGIN
  IF NOT pg_temp.has_0061(216, '從建物解除坐落於') THEN RETURN; END IF;
  o := pg_temp.lm('冒煙解除住戶', 150400, 2610100);
  bd := pg_temp.bld('冒煙解除大樓', 150420, 2610120);
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status) VALUES (o, bd, 'located_in', core.today_tw(), 'confirmed');
  vo := pg_temp.ver(o);
  e_old := pg_temp.app(format('SELECT edit.reject_occupant(%s, %s, %s)', bd, o, vo - 1));
  e_ok := pg_temp.app(format('SELECT edit.reject_occupant(%s, %s, %s)', bd, o, vo));
  SELECT CASE WHEN located_in IS NULL THEN 'none' ELSE 'located_in' END INTO lmode FROM edit.feature WHERE id = o;
  ok := e_ok IS NULL AND pg_temp.ver(o) = vo + 1 AND lmode = 'none'
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = o AND to_feature = bd AND rel_type = 'located_in'
                AND valid_to IS NULL AND review_status = 'rejected')
    AND NOT pg_temp.rel(edit.feature_relations(bd), 'occupants', o);
  e_again := pg_temp.app(format('SELECT edit.reject_occupant(%s, %s, %s)', bd, o, pg_temp.ver(o)));
  INSERT INTO t_result VALUES (216, '從建物解除坐落於：記成否決（列還在）、地標版本號 +1、編輯頁與關係樹不再列；舊版本號、已解除的擋',
    COALESCE(ok AND e_old LIKE '%已被其他人修改%' AND e_again LIKE '%已經不坐落於%', false),
    format('解除：%s；地標的關係：%s；舊版本號：%s；再解除：%s', COALESCE(e_ok, 'OK'), COALESCE(lmode, '（讀不到）'),
           COALESCE(e_old, '（沒擋）'), COALESCE(e_again, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (216, '從建物解除坐落於', false, SQLERRM);
END $$;

-- 217. 關係樹的權限（0061）：五支函式只給後端；內部用的 relation_item 不給任何角色；服務帳號都不能執行
INSERT INTO t_result
SELECT 217, '關係樹的權限：讀、Group、重複、解除坐落於只給後端；relation_item 不給任何角色',
       CASE WHEN to_regprocedure('edit.feature_relations(bigint)') IS NULL THEN NULL ELSE count(*) FILTER (WHERE bad) = 0 END,
       CASE WHEN to_regprocedure('edit.feature_relations(bigint)') IS NULL THEN '0061 還沒套用'
            ELSE COALESCE('不符：' || string_agg(r || ' 執行 ' || f, '、') FILTER (WHERE bad), '全部符合') END
FROM (
  SELECT r, f, has_function_privilege(r, f, 'EXECUTE') <> (r = 'fgis_app' AND f <> 'edit.relation_item(bigint)') AS bad
  FROM unnest(ARRAY['edit.relation_item(bigint)', 'edit.feature_relations(bigint)', 'edit.set_group(bigint,bigint,boolean,bigint,integer)',
                    'edit.mark_duplicate(bigint,integer,bigint)', 'edit.unmark_duplicate(bigint,integer)',
                    'edit.reject_occupant(bigint,bigint,integer)']) f
  CROSS JOIN unnest(ARRAY['public', 'fgis_app', 'martin_ro', 'geoserver_rw']) r
  WHERE to_regprocedure(f) IS NOT NULL
) x;

-- 218. 單位歇業（0062，決策紀錄第 26 條 2026-10-29「多棟的單位」補充，使用者決定）：
--      底下的建物不擋、不列進「全部一起歇業」的清單，Group 一起結束（建物照舊使用中、版本號不變）；地標子圖徵照舊擋；
--      關係樹的歷史兩個方向都列出結束的 Group；重新營業不恢復。兩條路都驗：表單改歇業、全部一起歇業
DO $$
DECLARE p bigint; b bigint; l bigint; p2 bigint; b2 bigint; l2 bigint; vb int; e_blk text; e_close text; e_cwp text; e_re text;
        parts text; jb jsonb; jp jsonb; ok1 boolean; ok2 boolean; ok3 boolean;
BEGIN
  IF to_regprocedure('edit.trg_end_building_groups()') IS NULL THEN
    INSERT INTO t_result VALUES (218, '單位歇業', NULL, '0062 還沒套用');
    RETURN;
  END IF;
  p := pg_temp.lm('冒煙單位', 150440, 2610140);
  b := pg_temp.bld('冒煙單位A棟', 150460, 2610160);
  l := pg_temp.lm('冒煙單位分館', 150441, 2610141);
  p2 := pg_temp.lm('冒煙單位二', 150480, 2610180);
  b2 := pg_temp.bld('冒煙單位二A棟', 150500, 2610200);
  l2 := pg_temp.lm('冒煙單位二分館', 150481, 2610181);
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status) VALUES
    (b, p, 'grouped_in', core.today_tw() - 1, 'confirmed'), (l, p, 'grouped_in', core.today_tw() - 1, 'confirmed'),
    (b2, p2, 'grouped_in', core.today_tw() - 1, 'confirmed'), (l2, p2, 'grouped_in', core.today_tw() - 1, 'confirmed');
  vb := pg_temp.ver(b);
  -- 表單改歇業：地標子圖徵擋（訊息只列地標，不列建物）；地標子圖徵解除後就能歇業
  e_blk := pg_temp.app(format($q$UPDATE edit.feature SET status = 'inactive', base_version = %s WHERE id = %s$q$, pg_temp.ver(p), p));
  UPDATE core.feature_relation SET valid_to = core.today_tw() WHERE from_feature = l AND to_feature = p;
  e_close := pg_temp.app(format($q$UPDATE edit.feature SET status = 'inactive', base_version = %s WHERE id = %s$q$, pg_temp.ver(p), p));
  jb := edit.feature_relations(b); jp := edit.feature_relations(p);
  ok1 := e_blk LIKE '%冒煙單位分館%' AND e_blk NOT LIKE '%A棟%' AND e_close IS NULL
    AND NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = b AND to_feature = p AND rel_type = 'grouped_in' AND valid_to IS NULL)
    AND (SELECT status FROM core.feature WHERE id = b) = 'active' AND pg_temp.ver(b) = vb
    AND jsonb_array_length(jb -> 'parents') = 0
    AND (SELECT bool_or((x ->> 'id')::bigint = p AND x ->> 'relType' = 'grouped_in' AND x ->> 'dir' = 'out' AND x ->> 'validTo' IS NOT NULL)
         FROM jsonb_array_elements(jb -> 'history') x)
    AND (SELECT bool_or((x ->> 'id')::bigint = b AND x ->> 'relType' = 'grouped_in' AND x ->> 'dir' = 'in') FROM jsonb_array_elements(jp -> 'history') x);
  -- 重新營業：Group 不恢復
  e_re := pg_temp.app(format($q$UPDATE edit.feature SET status = 'active', base_version = %s WHERE id = %s$q$, pg_temp.ver(p), p));
  ok2 := e_re IS NULL AND NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = b AND to_feature = p AND rel_type = 'grouped_in' AND valid_to IS NULL);
  -- 全部一起歇業：清單只有地標分館；送出後分館與主體歇業、建物照舊使用中、建物的 Group 結束
  SELECT string_agg(a.id::text, ',') INTO parts FROM edit.active_parts_of(p2) a;
  e_cwp := pg_temp.app(format('SELECT edit.close_with_parts(%s, %s, ARRAY[%s]::bigint[])', p2, pg_temp.ver(p2), l2));
  ok3 := parts = l2::text AND e_cwp IS NULL
    AND (SELECT status FROM core.feature WHERE id = l2) = 'inactive' AND (SELECT status FROM core.feature WHERE id = p2) = 'inactive'
    AND (SELECT status FROM core.feature WHERE id = b2) = 'active'
    AND NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = b2 AND to_feature = p2 AND rel_type = 'grouped_in' AND valid_to IS NULL);
  INSERT INTO t_result VALUES (218, '單位歇業：建物子圖徵不擋、不列進清單、Group 結束（建物照舊）；地標子圖徵照舊擋；歷史列出結束的 Group；重新營業不恢復',
    COALESCE(ok1 AND ok2 AND ok3, false),
    format('擋：%s；歇業：%s（%s）；重新營業：%s（%s）；清單：%s，全部一起歇業：%s（%s）', COALESCE(e_blk, '（沒擋）'), COALESCE(e_close, 'OK'), ok1,
           COALESCE(e_re, 'OK'), ok2, COALESCE(parts, '（空）'), COALESCE(e_cwp, 'OK'), ok3));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (218, '單位歇業', false, SQLERRM);
END $$;

-- 219. 一筆圖徵的形狀（0063，第 2 區的樹）：建物面（面、1 塊、面積在 3826 上量＝128 m²、分類沿用建物的主分類）、地標主點（點、沒有大小）；
--      外接範圍是經緯度；只給後端
DO $$
DECLARE bd bigint; lm bigint; jb jsonb; jl jsonb; ptype text; e_app text; ok boolean;
BEGIN
  IF to_regprocedure('edit.feature_shapes(bigint)') IS NULL THEN
    INSERT INTO t_result VALUES (219, '一筆圖徵的形狀', NULL, '0063 還沒套用');
    RETURN;
  END IF;
  bd := pg_temp.bld('冒煙形狀大樓', 150520, 2610220);
  lm := pg_temp.lm('冒煙形狀地標', 150540, 2610240);
  jb := edit.feature_shapes(bd); jl := edit.feature_shapes(lm);
  SELECT type_code INTO ptype FROM core.feature_class WHERE feature_id = bd AND is_primary;
  e_app := pg_temp.app(format('SELECT edit.feature_shapes(%s)', bd));
  ok := jsonb_array_length(jb) = 1 AND jb -> 0 ->> 'role' = 'footprint' AND jb -> 0 ->> 'kind' = 'ar'
    AND (jb -> 0 ->> 'parts')::int = 1 AND (jb -> 0 ->> 'size')::numeric = 128
    AND jb -> 0 ->> 'typeCode' = ptype AND NOT (jb -> 0 ->> 'ownType')::boolean
    AND (jb -> 0 -> 'bbox' ->> 0)::numeric BETWEEN 119 AND 123 AND (jb -> 0 -> 'bbox' ->> 1)::numeric BETWEEN 21 AND 26
    AND jsonb_array_length(jl) = 1 AND jl -> 0 ->> 'role' = 'anchor' AND jl -> 0 ->> 'kind' = 'pt' AND jl -> 0 -> 'size' = 'null'::jsonb
    AND jl -> 0 ->> 'typeCode' = 'LMK.LIFE.DEPT' AND edit.feature_shapes(-1) IS NULL
    AND NOT has_function_privilege('martin_ro', 'edit.feature_shapes(bigint)', 'EXECUTE')
    AND NOT has_function_privilege('geoserver_rw', 'edit.feature_shapes(bigint)', 'EXECUTE');
  INSERT INTO t_result VALUES (219, '一筆圖徵的形狀：角色、點線面、塊數、面積在 3826 上量、分類沿用主分類、經緯度外接範圍；只給後端',
    COALESCE(ok AND e_app IS NULL, false),
    format('建物：%s；地標：%s；後端讀：%s', left(jb::text, 160), left(jl::text, 80), COALESCE(e_app, 'OK')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (219, '一筆圖徵的形狀', false, SQLERRM);
END $$;

-- 220. 選項帶分類允許的形狀角色（0063）：地標有主點、區塊；建物的分類有建物面；水系有中心線、面
DO $$
DECLARE o jsonb; ok boolean;
BEGIN
  IF to_regprocedure('edit.feature_shapes(bigint)') IS NULL THEN
    INSERT INTO t_result VALUES (220, '選項帶允許的形狀角色', NULL, '0063 還沒套用');
    RETURN;
  END IF;
  o := edit.options();
  ok := EXISTS (SELECT 1 FROM jsonb_array_elements(o -> 'types') t WHERE t ->> 'code' = 'LMK' AND t -> 'roles' ? 'anchor' AND t -> 'roles' ? 'site')
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(o -> 'types') t WHERE NOT (t ? 'roles'))
    AND EXISTS (SELECT 1 FROM jsonb_array_elements(o -> 'layerTypes') t   -- 0080 起建物在 layerTypes（houseTypes 拿掉）
                WHERE t ->> 'code' LIKE 'STR.BLD%' AND t ->> 'layer' = 'building' AND t -> 'roles' ? 'footprint')
    AND EXISTS (SELECT 1 FROM jsonb_array_elements(o -> 'layerTypes') t   -- 0077 起水系在 layerTypes
                WHERE t ->> 'code' LIKE 'WTR%' AND t -> 'roles' ? 'centerline' AND t -> 'roles' ? 'surface');
  INSERT INTO t_result VALUES (220, '選項帶分類允許的形狀角色：地標（主點、區塊）、建物（建物面）、水系（中心線、面）', COALESCE(ok, false),
    format('地標 LMK：%s', (SELECT t -> 'roles' FROM jsonb_array_elements(o -> 'types') t WHERE t ->> 'code' = 'LMK')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (220, '選項帶允許的形狀角色', false, SQLERRM);
END $$;

-- 221. 基本資料所有種類都一樣（0064，決策紀錄第 26 條「a3 的做法」）：建物新增、修改時寫簡稱與存在時間（含精確度）；
--      改為已消失時沒填結束日期就補今天；水系新增、修改時寫存在時間；沒送的欄位不動（0080 起建物也經 edit.feature）
DO $$
DECLARE b bigint; w bigint; e1 text; e2 text; e3 text; rb edit.feature; rw edit.feature; ok1 boolean; ok2 boolean; ok3 boolean; ok4 boolean;
BEGIN
  b := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, short_name, type_code, exist_from, exist_from_prec, new_role, new_geom)
                                 VALUES ('冒煙基本大樓', '基本', 'STR.BLD.HIGHRISE', '2020-05-01', 'M', 'footprint', pg_temp.buf(%s, 8, 'quad_segs=1'))$q$, pg_temp.pt(150560, 2610260)));
  SELECT * INTO rb FROM edit.feature WHERE id = b;
  ok1 := rb.short_name = '基本' AND rb.exist_from = '2020-05-01' AND rb.exist_from_prec = 'M' AND rb.exist_to IS NULL;
  e1 := pg_temp.app(format($q$UPDATE edit.feature SET short_name = '基本二', exist_from = '2019-01-01', exist_from_prec = 'Y', base_version = %s WHERE id = %s$q$, pg_temp.ver(b), b));
  SELECT * INTO rb FROM edit.feature WHERE id = b;
  -- 透過 view 更新時沒寫的欄位帶原值（編輯頁一定會送精確度），這裡明確給「年」
  ok2 := e1 IS NULL AND rb.short_name = '基本二' AND rb.exist_from = '2019-01-01' AND rb.exist_from_prec = 'Y';
  e2 := pg_temp.app(format($q$UPDATE edit.feature SET status = 'demolished', base_version = %s WHERE id = %s$q$, pg_temp.ver(b), b));
  SELECT * INTO rb FROM edit.feature WHERE id = b;
  ok3 := e2 IS NULL AND rb.status = 'demolished' AND rb.exist_to = core.today_tw() AND rb.exist_to_prec = 'D' AND rb.exist_from = '2019-01-01' AND rb.short_name = '基本二';
  w := pg_temp.wnew('冒煙基本溪', 'WTR.9510100', 'centerline', pg_temp.mls(150580, 2610280), ', exist_from, exist_from_prec', $v$, '2001-01-01', 'Y'$v$);
  e3 := pg_temp.app(format($q$UPDATE edit.feature SET exist_from = '2002-01-01', exist_from_prec = 'Y', exist_to = '2024-06-01', exist_to_prec = 'M', base_version = %s WHERE id = %s$q$,
                           pg_temp.ver(w), w));
  SELECT * INTO rw FROM edit.feature WHERE id = w;
  ok4 := e3 IS NULL AND rw.exist_from = '2002-01-01' AND rw.exist_from_prec = 'Y' AND rw.exist_to = '2024-06-01' AND rw.exist_to_prec = 'M' AND rw.status = 'active';
  INSERT INTO t_result VALUES (221, '基本資料所有種類都一樣：建物的簡稱、存在時間（新增、修改、已消失補結束日期）；水系的存在時間',
    COALESCE(ok1 AND ok2 AND ok3 AND ok4, false),
    format('建物新增 %s、修改 %s（%s）、已消失 %s（%s）；水系 %s（%s）', ok1, COALESCE(e1, 'OK'), ok2, COALESCE(e2, 'OK'), ok3, COALESCE(e3, 'OK'), ok4));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (221, '基本資料所有種類都一樣', false, SQLERRM);
END $$;

-- 222. 用「#編號」搜尋（0065，開發期程第 13 項）：「#編號」與全形「＃ 編號」找到那一筆、排第一（match＝id）；
--      名稱裡含同一串「#數字」的另一筆排在後面；已歇業的找不到（瀏覽頁只找地圖上看得到的）；沒有 # 的純數字不當編號
DO $$
DECLARE n7 text; r1 text; r2 text; r3 int; r4 int; r5 text; ok boolean;
BEGIN
  IF to_regprocedure('edit.locate_feature(bigint)') IS NULL THEN
    INSERT INTO t_result VALUES (222, '用「#編號」搜尋', NULL, '0065 還沒套用');
    RETURN;
  END IF;
  SELECT format('%s/%s/%s', s.id, s.kind, s.match) INTO r1 FROM api.search_features('#' || pg_temp.sid(1), NULL, NULL, 10) s LIMIT 1;
  SELECT format('%s/%s/%s', s.id, s.kind, s.match) INTO r2 FROM api.search_features(' ＃ ' || pg_temp.sid(2) || ' ', NULL, NULL, 10) s LIMIT 1;
  SELECT count(*) INTO r3 FROM api.search_features('#' || pg_temp.sid(3), NULL, NULL, 10) s WHERE s.id = pg_temp.sid(3);
  SELECT count(*) INTO r4 FROM api.search_features(pg_temp.sid(1)::text, NULL, NULL, 10) s WHERE s.match = 'id';
  -- 第 7 筆的名稱暫時含「#第 8 筆的編號」（第 7 筆 id 較小）：編號那一筆要排在名稱比對到的前面
  SELECT name INTO n7 FROM core.feature WHERE id = pg_temp.sid(7);
  UPDATE core.feature SET name = '冒煙#' || pg_temp.sid(8) WHERE id = pg_temp.sid(7);
  SELECT string_agg(format('%s/%s', s.id, s.match), ',' ORDER BY s.o) INTO r5
  FROM api.search_features('#' || pg_temp.sid(8), NULL, NULL, 10)
       WITH ORDINALITY AS s(kind, id, name, mn, match, tc, tn, town, vil, lon, lat, z, lz, layer, qid, gid, a, b, c, d, o);
  UPDATE core.feature SET name = n7 WHERE id = pg_temp.sid(7);
  ok := r1 = format('%s/landmark/id', pg_temp.sid(1)) AND r2 = format('%s/building/id', pg_temp.sid(2)) AND r3 = 0 AND r4 = 0
    AND split_part(r5, ',', 1) = format('%s/id', pg_temp.sid(8));
  INSERT INTO t_result VALUES (222, '用「#編號」搜尋：找到那一筆並排第一、全形＃也算；已歇業的找不到；純數字不當編號',
    COALESCE(ok, false), format('#地標 %s；＃建物 %s；#歇業 %s 筆；純數字當編號 %s 筆；排序 %s', r1, r2, r3, r4, r5));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (222, '用「#編號」搜尋', false, SQLERRM);
END $$;

-- 223. 編輯頁用編號找一筆（0065，edit.locate_feature；使用者選：任何狀態都找得到、重複的選它本身並說明重複於誰）：
--      標為重複的回傳狀態與重複於誰、位置在它的點上；已歇業的找得到；只有線的也有位置（代表點由觸發器取線上的一點）；
--      不存在回 NULL；只給後端
DO $$
DECLARE k bigint; d bigint; w bigint; e_mark text; jd jsonb; jc jsonb; jw jsonb; ok1 boolean; ok2 boolean; ok3 boolean; ok4 boolean;
BEGIN
  IF to_regprocedure('edit.locate_feature(bigint)') IS NULL THEN
    INSERT INTO t_result VALUES (223, '編輯頁用編號找一筆', NULL, '0065 還沒套用');
    RETURN;
  END IF;
  k := pg_temp.lm('冒煙編號保留', 150400, 2610100);
  d := pg_temp.lm('冒煙編號重複', 150401, 2610101);
  e_mark := pg_temp.app(format('SELECT edit.mark_duplicate(%s, %s, %s)', d, pg_temp.ver(d), k));
  SET LOCAL ROLE fgis_app;
  jd := edit.locate_feature(d);
  jc := edit.locate_feature(pg_temp.sid(3));
  RESET ROLE;
  ok1 := e_mark IS NULL AND jd ->> 'status' = 'duplicate' AND jd ->> 'kind' = 'landmark' AND (jd -> 'duplicateOf' ->> 'id')::bigint = k
    AND jd -> 'duplicateOf' ->> 'name' = '冒煙編號保留' AND jd -> 'mergedInto' = 'null'::jsonb
    AND ST_DWithin(ST_Transform(ST_SetSRID(ST_MakePoint((jd ->> 'lon')::float8, (jd ->> 'lat')::float8), 4326), 3826),
                   ST_SetSRID(ST_MakePoint(150401, 2610101), 3826), 0.5)
    AND jsonb_array_length(jd -> 'bbox') = 4;
  ok2 := jc ->> 'status' = 'inactive' AND (jc ->> 'id')::bigint = pg_temp.sid(3) AND jc -> 'duplicateOf' = 'null'::jsonb;
  w := pg_temp.wnew('冒煙編號溪', 'WTR.9510100', 'centerline', pg_temp.mls(150420, 2610120));
  jw := edit.locate_feature(w);
  ok3 := jw ->> 'kind' = 'water' AND jw ->> 'lon' IS NOT NULL AND jw ->> 'lat' IS NOT NULL AND jsonb_array_length(jw -> 'bbox') = 4;
  ok4 := edit.locate_feature(-1) IS NULL
    AND has_function_privilege('fgis_app', 'edit.locate_feature(bigint)', 'EXECUTE')
    AND NOT has_function_privilege('martin_ro', 'edit.locate_feature(bigint)', 'EXECUTE')
    AND NOT has_function_privilege('geoserver_rw', 'edit.locate_feature(bigint)', 'EXECUTE');
  INSERT INTO t_result VALUES (223, '編輯頁用編號找一筆：重複的說明重複於誰、歇業的找得到、只有線的有位置、不存在回 NULL、只給後端',
    COALESCE(ok1 AND ok2 AND ok3 AND ok4, false),
    format('重複 %s（%s）；歇業 %s；只有線 %s（%s,%s）；不存在與權限 %s', ok1, COALESCE(e_mark, 'OK'), ok2, ok3, jw ->> 'lon', jw ->> 'lat', ok4));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (223, '編輯頁用編號找一筆', false, SQLERRM);
END $$;

-- 224. 選到的圖徵的形狀外框（0066，api.feature_outline；使用者 2026-11-01 決定）：地標（第 10 筆商場）回自己的主點（經緯度）；
--      Group 子圖徵（第 9 筆大樓）的建物面標 child；已歇業的子圖徵（第 3 筆）不回；已歇業的圖徵本身回 NULL；不存在回 NULL
DO $$
DECLARE j jsonb; jc jsonb; ok boolean; d text;
BEGIN
  IF to_regprocedure('api.feature_outline(bigint)') IS NULL THEN
    INSERT INTO t_result VALUES (224, '選到的圖徵的形狀外框', NULL, '0066 還沒套用');
    RETURN;
  END IF;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status) VALUES
    (pg_temp.sid(9), pg_temp.sid(10), 'grouped_in', core.today_tw(), 'confirmed'),
    (pg_temp.sid(3), pg_temp.sid(10), 'grouped_in', core.today_tw(), 'confirmed');
  SET LOCAL ROLE fgis_app;
  j := api.feature_outline(pg_temp.sid(10));
  jc := api.feature_outline(pg_temp.sid(3));
  RESET ROLE;
  SELECT string_agg(format('%s/%s/%s/%s', e ->> 'part', e ->> 'id', e ->> 'role', e #>> '{geom,type}'), '、') INTO d FROM jsonb_array_elements(j -> 'shapes') e;
  ok := (j ->> 'id')::bigint = pg_temp.sid(10)
    AND EXISTS (SELECT 1 FROM jsonb_array_elements(j -> 'shapes') e WHERE e ->> 'part' = 'self' AND (e ->> 'id')::bigint = pg_temp.sid(10)
                AND e ->> 'role' = 'anchor' AND e #>> '{geom,type}' = 'Point' AND (e #>> '{geom,coordinates,0}')::float8 BETWEEN 119 AND 123)
    AND EXISTS (SELECT 1 FROM jsonb_array_elements(j -> 'shapes') e WHERE e ->> 'part' = 'child' AND (e ->> 'id')::bigint = pg_temp.sid(9)
                AND e ->> 'role' = 'footprint' AND e #>> '{geom,type}' IN ('Polygon', 'MultiPolygon'))
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(j -> 'shapes') e WHERE (e ->> 'id')::bigint = pg_temp.sid(3))
    AND jc IS NULL AND api.feature_outline(-1) IS NULL;
  DELETE FROM core.feature_relation WHERE to_feature = pg_temp.sid(10) AND rel_type = 'grouped_in';
  INSERT INTO t_result VALUES (224, '選到的圖徵的形狀外框：自己的形狀、Group 子圖徵標 child、地圖上看不到的不回',
    COALESCE(ok, false), format('%s；歇業的本身 %s', COALESCE(d, '（沒有形狀）'), COALESCE(jc::text, 'NULL')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (224, '選到的圖徵的形狀外框', false, SQLERRM);
END $$;

-- 225. 選取外框的系統樣式（0066）：sys.select、sys.select_group 存在、是線樣式；後台不能刪（能改）；外框函式只給後端
DO $$
DECLARE e_del text; ok boolean;
BEGIN
  IF to_regprocedure('api.feature_outline(bigint)') IS NULL THEN
    INSERT INTO t_result VALUES (225, '選取外框的系統樣式', NULL, '0066 還沒套用');
    RETURN;
  END IF;
  e_del := pg_temp.app('SELECT admin.delete_style(''sys.select'')', 'smoke.admin');
  ok := (SELECT count(*) FROM core.map_style WHERE style_key IN ('sys.select', 'sys.select_group') AND kind = 'line') = 2
    AND e_del LIKE '%系統用的%'
    AND has_function_privilege('fgis_app', 'api.feature_outline(bigint)', 'EXECUTE')
    AND NOT has_function_privilege('martin_ro', 'api.feature_outline(bigint)', 'EXECUTE')
    AND NOT has_function_privilege('geoserver_rw', 'api.feature_outline(bigint)', 'EXECUTE');
  INSERT INTO t_result VALUES (225, '選取外框的系統樣式：兩個線樣式都在、不能刪；外框函式只給後端',
    COALESCE(ok, false), format('刪除：%s', COALESCE(e_del, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (225, '選取外框的系統樣式', false, SQLERRM);
END $$;

-- 226. 選到的地標點畫放大的圖示（0067，使用者 2026-11-01 決定）：外框的點取自 pub.landmark_point，帶樣式代碼與是不是重要地標
--      （前端照那個圖示放大畫）；地圖上有點的，主點不再另外回（同一位置只有一個點）；點的凸顯色系統樣式 sys.select_point 存在
DO $$
DECLARE j jsonb; lp record; n int; d text; ok boolean;
BEGIN
  IF to_regprocedure('api.feature_outline(bigint)') IS NULL
     OR pg_get_functiondef('api.feature_outline(bigint)'::regprocedure) NOT LIKE '%pub.landmark_point%' THEN
    INSERT INTO t_result VALUES (226, '選到的地標點畫放大的圖示', NULL, '0067 還沒套用');
    RETURN;
  END IF;
  SELECT style_key, is_featured INTO lp FROM pub.landmark_point WHERE id = pg_temp.sid(10) LIMIT 1;
  IF lp.style_key IS NULL THEN
    INSERT INTO t_result VALUES (226, '選到的地標點畫放大的圖示', NULL, '無法驗證：測試地標（第 10 筆）不在 pub.landmark_point 或沒有樣式');
    RETURN;
  END IF;
  SET LOCAL ROLE fgis_app;
  j := api.feature_outline(pg_temp.sid(10));
  RESET ROLE;
  SELECT count(*), string_agg(e::text, '、') INTO n, d FROM jsonb_array_elements(j -> 'shapes') e
  WHERE e ->> 'part' = 'self' AND e #>> '{geom,type}' = 'Point';
  ok := n = 1
    AND EXISTS (SELECT 1 FROM core.map_style WHERE style_key = 'sys.select_point' AND kind = 'line')
    AND EXISTS (SELECT 1 FROM jsonb_array_elements(j -> 'shapes') e
                WHERE e ->> 'part' = 'self' AND e #>> '{geom,type}' = 'Point' AND e ->> 'role' = 'anchor'
                  AND e ->> 'styleKey' = lp.style_key AND (e ->> 'featured')::boolean = lp.is_featured);
  INSERT INTO t_result VALUES (226, '選到的地標點：帶樣式代碼與重要地標、同一位置只回一個點',
    COALESCE(ok, false), format('點 %s 個（應 1）；預期樣式 %s、重要 %s；%s', n, lp.style_key, lp.is_featured, COALESCE(d, '（沒有點）')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (226, '選到的地標點畫放大的圖示', false, SQLERRM);
END $$;

-- 227. 合併面（0068，22-4b 第一步；使用者 2026-11-01 決定；0080 起建物也是 edit.shape_merge_area）：
--      建物：相差 0.005 m 的兩棟（共端點容許距離內）吸附後合成一塊、面積是兩棟加起來；被合併那棟已合併、記「合併至」；
--      坐落於它的地標改坐落於保留那棟（舊的結束）；保留那棟版本 +1。只碰到一角、相距 1 m、建物和水系混合、被合併那筆版本不對都擋。
--      水系面：兩筆共邊的河道面合成一塊。只給後端
DO $$
DECLARE a bigint; b bigint; c bigint; d bigint; f bigint; l bigint; w1 bigint; w2 bigint; va int;
        e1 text; e_pt text; e_far text; e_mix text; e_ver text; e_w text;
        n_parts int; area float8; w_parts int; ok1 boolean; ok2 boolean; ok3 boolean; ok4 boolean;
BEGIN
  a := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙合併甲', 'STR.BLD.HIGHRISE', 'footprint', pg_temp.w(ST_MakeEnvelope(152000, 2612000, 152020, 2612020, 3826)))$q$);
  b := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙合併乙', 'STR.BLD.HIGHRISE', 'footprint', pg_temp.w(ST_MakeEnvelope(152020.005, 2612000, 152040, 2612020, 3826)))$q$);
  l := pg_temp.lm('冒煙合併店', 152030, 2612050);
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status) VALUES (l, b, 'located_in', core.today_tw(), 'confirmed');
  -- 被合併那筆的版本號不對：擋
  e_ver := pg_temp.app(format('SELECT edit.shape_merge_area(%s, %s, %s, %s, %s, %s)', a, pg_temp.bg(a), pg_temp.ver(a), b, pg_temp.bg(b), pg_temp.ver(b) - 1));
  va := pg_temp.ver(a);
  e1 := pg_temp.app(format('SELECT edit.shape_merge_area(%s, %s, %s, %s, %s, %s)', a, pg_temp.bg(a), va, b, pg_temp.bg(b), pg_temp.ver(b)));
  SELECT ST_NumGeometries(g.geom), ST_Area(pg_temp.m(g.geom)) INTO n_parts, area
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id WHERE fg.feature_id = a AND fg.role = 'footprint';
  ok1 := e_ver LIKE '%已被其他人修改%' AND e1 IS NULL AND n_parts = 1 AND abs(area - 800) < 0.5
    AND (SELECT status FROM core.feature WHERE id = b) = 'merged'
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = b)
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = b AND to_feature = a AND rel_type = 'merged_into' AND valid_to IS NULL)
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = l AND to_feature = a AND rel_type = 'located_in' AND valid_to IS NULL)
    AND NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = l AND to_feature = b AND rel_type = 'located_in' AND valid_to IS NULL)
    AND pg_temp.ver(a) > va;
  -- 只碰到一角、相距 1 m、建物和水系混合：擋
  c := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙合併丙', 'STR.BLD.HIGHRISE', 'footprint', pg_temp.w(ST_MakeEnvelope(152000, 2612100, 152020, 2612120, 3826)))$q$);
  d := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙合併丁', 'STR.BLD.HIGHRISE', 'footprint', pg_temp.w(ST_MakeEnvelope(152020, 2612120, 152040, 2612140, 3826)))$q$);
  f := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙合併戊', 'STR.BLD.HIGHRISE', 'footprint', pg_temp.w(ST_MakeEnvelope(152021, 2612100, 152040, 2612120, 3826)))$q$);
  e_pt := pg_temp.app(format('SELECT edit.shape_merge_area(%s, %s, %s, %s, %s, %s)', c, pg_temp.bg(c), pg_temp.ver(c), d, pg_temp.bg(d), pg_temp.ver(d)));
  e_far := pg_temp.app(format('SELECT edit.shape_merge_area(%s, %s, %s, %s, %s, %s)', c, pg_temp.bg(c), pg_temp.ver(c), f, pg_temp.bg(f), pg_temp.ver(f)));
  w1 := pg_temp.wnew('冒煙合併池甲', 'WTR.9520200', 'surface', 'pg_temp.w(ST_MakeEnvelope(152000, 2612200, 152020, 2612220, 3826))');
  w2 := pg_temp.wnew('冒煙合併池乙', 'WTR.9520200', 'surface', 'pg_temp.w(ST_MakeEnvelope(152020, 2612200, 152040, 2612220, 3826))');
  e_mix := pg_temp.app(format('SELECT edit.shape_merge_area(%s, %s, %s, %s, %s, %s)', c, pg_temp.bg(c), pg_temp.ver(c), w1, pg_temp.wgeom(w1, 'surface'), pg_temp.ver(w1)));
  ok2 := e_pt LIKE '%只碰到一點%' AND e_far LIKE '%沒有相接%' AND (e_mix LIKE '%同一種%' OR e_mix LIKE '%同一個主要分類%')
    AND (SELECT count(*) FROM core.feature WHERE id IN (c, d, f) AND status = 'active') = 3;
  -- 水系面：共邊的兩筆合成一塊
  e_w := pg_temp.app(format('SELECT edit.shape_merge_area(%s, %s, %s, %s, %s, %s)',
                           w1, pg_temp.wgeom(w1, 'surface'), pg_temp.ver(w1), w2, pg_temp.wgeom(w2, 'surface'), pg_temp.ver(w2)));
  SELECT ST_NumGeometries(g.geom) INTO w_parts
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id WHERE fg.feature_id = w1 AND fg.role = 'surface';
  ok3 := e_w IS NULL AND w_parts = 1 AND (SELECT status FROM core.feature WHERE id = w2) = 'merged';
  ok4 := has_function_privilege('fgis_app', 'edit.shape_merge_area(bigint,bigint,integer,bigint,bigint,integer)', 'EXECUTE')
    AND NOT has_function_privilege('martin_ro', 'edit.shape_merge_area(bigint,bigint,integer,bigint,bigint,integer)', 'EXECUTE')
    AND NOT has_function_privilege('geoserver_rw', 'edit.shape_merge_area(bigint,bigint,integer,bigint,bigint,integer)', 'EXECUTE')
    AND to_regprocedure('edit.merge_areas(bigint,integer,bigint,integer)') IS NULL;   -- 0080：舊的拿掉
  INSERT INTO t_result VALUES (227, '合併面：建物吸附後合成一塊、搬坐落於；碰一角、太遠、混合、版本不對都擋；水系面也能合；只給後端；舊的 merge_areas 拿掉',
    COALESCE(ok1 AND ok2 AND ok3 AND ok4, false),
    format('建物 %s（%s；%s 塊 %s m²）；擋 %s（%s／%s／%s）；水系 %s（%s；%s 塊）；權限 %s',
           ok1, COALESCE(e1, 'OK'), n_parts, round(area::numeric, 1), ok2, left(COALESCE(e_pt, '沒擋'), 30), left(COALESCE(e_far, '沒擋'), 30),
           left(COALESCE(e_mix, '沒擋'), 30), ok3, COALESCE(e_w, 'OK'), w_parts, ok4));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (227, '合併面', false, SQLERRM);
END $$;

-- 228. 併成多塊（0069，22-4b 第二步；0080 起建物也是 edit.shape_collect）：建物相距 30 m 的兩棟收成一筆的兩個建物面
--      （建物面 0079 起不限個數，搬成另一個面；面積相加），被合併那棟已合併、坐落於搬過來；
--      共邊的兩棟、只差 0.005 m 的兩棟擋下（提示用合併面）；水系不同筆、端點沒接上的兩條線收成一筆的 2 條線，端點相接的擋下（提示用接合）
DO $$
DECLARE a bigint; b bigint; c bigint; d bigint; e bigint; l bigint; w1 bigint; w2 bigint; w3 bigint; g1 bigint; g2 bigint; g3 bigint;
        e1 text; e_edge text; e_gap text; e_w text; e_wt text;
        n_parts int; area float8; l_parts int; ok1 boolean; ok2 boolean; ok3 boolean; ok4 boolean;
BEGIN
  a := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙多塊甲', 'STR.BLD.HIGHRISE', 'footprint', pg_temp.w(ST_MakeEnvelope(152100, 2612000, 152120, 2612020, 3826)))$q$);
  b := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙多塊乙', 'STR.BLD.HIGHRISE', 'footprint', pg_temp.w(ST_MakeEnvelope(152150, 2612000, 152170, 2612020, 3826)))$q$);
  l := pg_temp.lm('冒煙多塊店', 152160, 2612050);
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status) VALUES (l, b, 'located_in', core.today_tw(), 'confirmed');
  e1 := pg_temp.app(format('SELECT edit.shape_collect(%s, %s, %s, %s, %s, %s)', a, pg_temp.bg(a), pg_temp.ver(a), b, pg_temp.bg(b), pg_temp.ver(b)));
  SELECT count(*), sum(ST_Area(pg_temp.m(g.geom))) INTO n_parts, area
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id WHERE fg.feature_id = a AND fg.role = 'footprint';
  ok1 := e1 IS NULL AND n_parts = 2 AND abs(area - 800) < 0.5
    AND (SELECT status FROM core.feature WHERE id = b) = 'merged'
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = b AND to_feature = a AND rel_type = 'merged_into' AND valid_to IS NULL)
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = l AND to_feature = a AND rel_type = 'located_in' AND valid_to IS NULL);
  -- 共邊、只差 0.005 m：擋（要用合併面）
  c := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙多塊丙', 'STR.BLD.HIGHRISE', 'footprint', pg_temp.w(ST_MakeEnvelope(152100, 2612100, 152120, 2612120, 3826)))$q$);
  d := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙多塊丁', 'STR.BLD.HIGHRISE', 'footprint', pg_temp.w(ST_MakeEnvelope(152120, 2612100, 152140, 2612120, 3826)))$q$);
  e := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙多塊戊', 'STR.BLD.HIGHRISE', 'footprint', pg_temp.w(ST_MakeEnvelope(152100, 2612120.005, 152120, 2612140, 3826)))$q$);
  e_edge := pg_temp.app(format('SELECT edit.shape_collect(%s, %s, %s, %s, %s, %s)', c, pg_temp.bg(c), pg_temp.ver(c), d, pg_temp.bg(d), pg_temp.ver(d)));
  e_gap := pg_temp.app(format('SELECT edit.shape_collect(%s, %s, %s, %s, %s, %s)', c, pg_temp.bg(c), pg_temp.ver(c), e, pg_temp.bg(e), pg_temp.ver(e)));
  ok2 := e_edge LIKE '%相接%合併面%' AND e_gap LIKE '%相接%合併面%'
    AND (SELECT count(*) FROM core.feature WHERE id IN (c, d, e) AND status = 'active') = 3;
  -- 水系線：不同筆、端點沒接上 → 收成 2 段；端點相接 → 擋（要用接合）
  w1 := pg_temp.wnew('冒煙多塊溪甲', 'WTR.9510100', 'centerline', $g$pg_temp.w(ST_GeomFromText('MULTILINESTRING((152100 2612200, 152150 2612200))', 3826))$g$);
  w2 := pg_temp.wnew('冒煙多塊溪乙', 'WTR.9510100', 'centerline', $g$pg_temp.w(ST_GeomFromText('MULTILINESTRING((152200 2612200, 152250 2612200))', 3826))$g$);
  w3 := pg_temp.wnew('冒煙多塊溪丙', 'WTR.9510100', 'centerline', $g$pg_temp.w(ST_GeomFromText('MULTILINESTRING((152150 2612200, 152150 2612250))', 3826))$g$);
  g1 := pg_temp.wgeom(w1, 'centerline');
  g2 := pg_temp.wgeom(w2, 'centerline');
  g3 := pg_temp.wgeom(w3, 'centerline');
  e_wt := pg_temp.app(format('SELECT edit.shape_collect(%s, %s, %s, %s, %s, %s)', w1, g1, pg_temp.ver(w1), w3, g3, pg_temp.ver(w3)));
  e_w := pg_temp.app(format('SELECT edit.shape_collect(%s, %s, %s, %s, %s, %s)', w1, g1, pg_temp.ver(w1), w2, g2, pg_temp.ver(w2)));
  SELECT count(*) INTO l_parts FROM core.feature_geom WHERE feature_id = w1 AND role = 'centerline';
  ok3 := e_wt LIKE '%接合%' AND e_w IS NULL AND l_parts = 2 AND (SELECT status FROM core.feature WHERE id = w2) = 'merged'
    AND (SELECT status FROM core.feature WHERE id = w3) = 'active';
  ok4 := has_function_privilege('fgis_app', 'edit.shape_collect(bigint,bigint,integer,bigint,bigint,integer)', 'EXECUTE')
    AND NOT has_function_privilege('martin_ro', 'edit.shape_collect(bigint,bigint,integer,bigint,bigint,integer)', 'EXECUTE')
    AND NOT has_function_privilege('fgis_app', 'edit.redirect_incoming(bigint,bigint)', 'EXECUTE')
    AND to_regprocedure('edit.collect_areas(bigint,integer,bigint,integer)') IS NULL;   -- 0080：舊的拿掉
  INSERT INTO t_result VALUES (228, '併成多塊：建物收成兩個建物面、搬坐落於；相接的面擋；水系線收成一筆 2 條、端點相接的擋；權限；舊的 collect_areas 拿掉',
    COALESCE(ok1 AND ok2 AND ok3 AND ok4, false),
    format('建物 %s（%s；%s 個面 %s m²）；擋面 %s（%s／%s）；線 %s（%s；%s 條；%s）；權限 %s',
           ok1, COALESCE(e1, 'OK'), n_parts, round(area::numeric, 1), ok2, left(COALESCE(e_edge, '沒擋'), 30), left(COALESCE(e_gap, '沒擋'), 30),
           ok3, COALESCE(e_w, 'OK'), l_parts, left(COALESCE(e_wt, '沒擋'), 30), ok4));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (228, '併成多塊', false, SQLERRM);
END $$;

-- 229. 建物的拆開（0069；0080 起是通用的 edit.shape_split）：3 塊的建物面拆出第 2 塊 → 新的一筆 1 塊（名稱、分類照抄、「拆自」連回）、
--      原本 2 塊；坐落於留在原本那筆；全部拿走、只有 1 塊的都擋
DO $$
DECLARE b bigint; s bigint; nb bigint; l bigint; vb int; gb bigint; gv int; e_all text; e_one text; ok1 boolean; ok2 boolean; ok3 boolean; d text;
BEGIN
  b := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙拆棟', 'STR.BLD.HIGHRISE', 'footprint',
         pg_temp.w(ST_Multi(ST_Collect(ARRAY[ST_MakeEnvelope(152300, 2612000, 152310, 2612010, 3826), ST_MakeEnvelope(152320, 2612000, 152330, 2612010, 3826),
                                   ST_MakeEnvelope(152340, 2612000, 152350, 2612010, 3826)]))))$q$);
  s := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙單塊', 'STR.BLD.HIGHRISE', 'footprint', pg_temp.w(ST_MakeEnvelope(152300, 2612100, 152310, 2612110, 3826)))$q$);
  l := pg_temp.lm('冒煙拆棟店', 152305, 2612050);
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status) VALUES (l, b, 'located_in', core.today_tw(), 'confirmed');
  gb := pg_temp.bg(b);
  e_all := pg_temp.app(format($q$SELECT edit.shape_split(%s, %s, '[{"geomId": %s, "version": %s, "parts": [1, 2, 3]}]'::jsonb)$q$, b, pg_temp.ver(b), gb, pg_temp.gver(gb)));
  e_one := pg_temp.app(format($q$SELECT edit.shape_split(%s, %s, '[{"geomId": %s, "version": %s, "parts": [1]}]'::jsonb)$q$, s, pg_temp.ver(s), pg_temp.bg(s), pg_temp.gver(pg_temp.bg(s))));
  vb := pg_temp.ver(b);   -- 切換成後端角色之前讀（fgis_app 不能直接讀 core.feature、core.geom）
  gv := pg_temp.gver(gb);
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  EXECUTE format('SET LOCAL ROLE fgis_app');
  nb := edit.shape_split(b, vb, jsonb_build_array(jsonb_build_object('geomId', gb, 'version', gv, 'parts', jsonb_build_array(2))));
  RESET ROLE;
  SELECT format('原本 %s 塊、新的 %s 塊', (SELECT ST_NumGeometries(g.geom) FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id WHERE fg.feature_id = b AND fg.role = 'footprint'),
                (SELECT ST_NumGeometries(g.geom) FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id WHERE fg.feature_id = nb AND fg.role = 'footprint')) INTO d;
  ok1 := d = '原本 2 塊、新的 1 塊'
    AND abs((SELECT ST_XMin(pg_temp.m(g.geom)) FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id WHERE fg.feature_id = nb AND fg.role = 'footprint') - 152320) < 0.001;
  ok2 := (SELECT name FROM core.feature WHERE id = nb) = '冒煙拆棟'
    AND (SELECT type_code FROM core.feature_class WHERE feature_id = nb AND is_primary) = (SELECT type_code FROM core.feature_class WHERE feature_id = b AND is_primary)
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = nb AND to_feature = b AND rel_type = 'split_from')
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = l AND to_feature = b AND rel_type = 'located_in' AND valid_to IS NULL);
  ok3 := e_all LIKE '%全部都拆出去%' AND e_one LIKE '%全部都拆出去%'
    AND has_function_privilege('fgis_app', 'edit.shape_split(bigint,integer,jsonb)', 'EXECUTE')
    AND NOT has_function_privilege('martin_ro', 'edit.shape_split(bigint,integer,jsonb)', 'EXECUTE')
    AND to_regprocedure('edit.split_building(bigint,integer,integer[])') IS NULL;   -- 0080：舊的拿掉
  INSERT INTO t_result VALUES (229, '建物的拆開：拆出的塊變新的一筆（屬性照抄、拆自）、坐落於留著；全部拿走擋；舊的 split_building 拿掉',
    COALESCE(ok1 AND ok2 AND ok3, false), format('%s；照抄 %s；擋 %s（%s／%s）', COALESCE(d, '—'), ok2, ok3, left(COALESCE(e_all, '沒擋'), 30), left(COALESCE(e_one, '沒擋'), 30)));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (229, '建物的拆開', false, SQLERRM);
END $$;

-- 230. 沒有幾何的圖徵（0070，22-4c c1；決策紀錄第 32 條；0078 起由 edit.feature 新增＋edit.set_group 收成員）：新增（同時以 Group 收一段）；搜尋找得到（kind＝group、外接範圍涵蓋成員）；
--      編號定位有位置與外接範圍、noGeom；成員只列地圖上看得到的（歇業的不列）；外框畫成員；沒有成員的找不到；
--      沒有名稱、建物分類擋；設成沒有幾何卻有形狀、沒有幾何的建物由完整性檢查擋；只給後端
DO $$
DECLARE m1 bigint; m2 bigint; m3 bigint; p bigint; q bigint; vm int; sr record; jl jsonb; jm jsonb; jq jsonb; jo jsonb;
        e_name text; e_bld text; e_shape text; e_ibld text; ok1 boolean; ok2 boolean; ok3 boolean; ok4 boolean; ok5 boolean; ok6 boolean;
BEGIN
  IF to_regclass('edit.bare') IS NOT NULL THEN
    INSERT INTO t_result VALUES (230, '沒有幾何的圖徵', NULL, '0078 還沒套用');
    RETURN;
  END IF;
  m1 := pg_temp.lm('冒煙無幾何一段', 152500, 2612000);
  m2 := pg_temp.lm('冒煙無幾何二段', 152600, 2612000);
  m3 := pg_temp.lm('冒煙無幾何三段', 152700, 2612000);
  UPDATE core.feature SET status = 'inactive' WHERE id = m3;
  vm := pg_temp.ver(m1);   -- 切換成後端角色之前讀（踩過的坑第八節）
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  SET LOCAL ROLE fgis_app;
  INSERT INTO edit.feature (name, type_code, no_geom) VALUES ('冒煙無幾何大道', 'LMK.LIFE.DEPT', true) RETURNING id INTO p;
  PERFORM edit.set_group(m1, p, true, m1, vm);   -- 後端在同一個交易收成員（原 edit.create_bare 的 p_child）
  INSERT INTO edit.feature (name, type_code, no_geom) VALUES ('冒煙無幾何空殼', 'LMK.LIFE.DEPT', true) RETURNING id INTO q;
  RESET ROLE;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status) VALUES
    (m2, p, 'grouped_in', core.today_tw(), 'confirmed'), (m3, p, 'grouped_in', core.today_tw(), 'confirmed');
  ok1 := (SELECT no_geom FROM core.feature WHERE id = p) AND (SELECT no_geom FROM core.feature WHERE id = q)
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id IN (p, q))
    AND (SELECT type_code FROM core.feature_class WHERE feature_id = p AND is_primary) = 'LMK.LIFE.DEPT'
    AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = m1 AND to_feature = p AND rel_type = 'grouped_in' AND valid_to IS NULL)
    AND pg_temp.ver(m1) > vm;
  SET LOCAL ROLE fgis_app;
  SELECT * INTO sr FROM api.search_features('冒煙無幾何大道') WHERE id = p;
  ok2 := sr.kind = 'group' AND sr.layer IS NULL AND sr.min_lon < sr.max_lon
    AND NOT EXISTS (SELECT 1 FROM api.search_features('冒煙無幾何空殼') x WHERE x.id = q);
  jl := edit.locate_feature(p);
  jm := api.feature_members(p);
  jq := api.feature_members(q);
  jo := api.feature_outline(p);
  RESET ROLE;
  ok3 := (jl ->> 'noGeom')::boolean AND jl ->> 'lon' IS NOT NULL AND jl ->> 'lat' IS NOT NULL AND jsonb_array_length(jl -> 'bbox') = 4;
  ok4 := (jm ->> 'noGeom')::boolean
    AND (SELECT array_agg((e ->> 'id')::bigint ORDER BY (e ->> 'id')::bigint) FROM jsonb_array_elements(jm -> 'members') e) = ARRAY[LEAST(m1, m2), GREATEST(m1, m2)]
    AND jsonb_typeof(jm -> 'towns') = 'array' AND jsonb_array_length(jq -> 'members') = 0 AND api.feature_members(-1) IS NULL
    AND (SELECT count(*) FROM jsonb_array_elements(jo -> 'shapes') e WHERE e ->> 'part' = 'child') = 2
    AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(jo -> 'shapes') e WHERE e ->> 'part' = 'self' OR (e ->> 'id')::bigint = m3);
  -- 擋：沒有名稱、建物分類（新增時）；有形狀的設成沒有幾何、沒有幾何的建物（完整性檢查）
  e_name := pg_temp.app($q$INSERT INTO edit.feature (name, type_code, no_geom) VALUES ('  ', 'LMK.LIFE.DEPT', true)$q$);
  e_bld := pg_temp.app($q$INSERT INTO edit.feature (name, type_code, no_geom) VALUES ('冒煙無幾何建物', 'STR.BLD', true)$q$);
  BEGIN
    UPDATE core.feature SET no_geom = true WHERE id = m2;
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  EXCEPTION WHEN OTHERS THEN e_shape := SQLERRM;
  END;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  BEGIN
    WITH nf AS (INSERT INTO core.feature (name, status, no_geom) VALUES ('冒煙無幾何建物乙', 'active', true) RETURNING id)
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) SELECT id, 'STR.BLD', true FROM nf;
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  EXCEPTION WHEN OTHERS THEN e_ibld := SQLERRM;
  END;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  ok5 := e_name LIKE '%請填名稱%' AND e_bld LIKE '%建物一定要有建物面%' AND e_shape LIKE '%設定成沒有幾何，不能有形狀%'
    AND e_ibld LIKE '%建物一定要有建物面%' AND NOT (SELECT no_geom FROM core.feature WHERE id = m2);
  ok6 := has_table_privilege('fgis_app', 'edit.feature', 'INSERT') AND to_regprocedure('edit.create_bare(text,text,bigint,integer)') IS NULL
    AND has_function_privilege('fgis_app', 'api.feature_members(bigint)', 'EXECUTE')
    AND NOT has_table_privilege('martin_ro', 'edit.feature', 'INSERT')
    AND NOT has_function_privilege('geoserver_rw', 'api.feature_members(bigint)', 'EXECUTE');
  INSERT INTO t_result VALUES (230, '沒有幾何的圖徵：新增（收成員）、搜尋、編號定位、成員與外框；沒有名稱、建物、有形狀都擋；只給後端',
    COALESCE(ok1 AND ok2 AND ok3 AND ok4 AND ok5 AND ok6, false),
    format('新增 %s；搜尋 %s（%s）；定位 %s；成員 %s（%s）；擋 %s（%s／%s／%s／%s）；權限 %s',
           ok1, ok2, COALESCE(sr.kind, '找不到'), ok3, ok4, jm -> 'members', ok5,
           left(COALESCE(e_name, '沒擋'), 20), left(COALESCE(e_bld, '沒擋'), 20), left(COALESCE(e_shape, '沒擋'), 30), left(COALESCE(e_ibld, '沒擋'), 30), ok6));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (230, '沒有幾何的圖徵', false, SQLERRM);
END $$;

-- 231. 沒有幾何的圖徵的編輯（0071，22-4c c2；決策紀錄第 32 條；0078 起是 edit.feature）：沒有幾何的標成 no_geom、成員數只算使用中的；
--      改名（留舊名）、簡稱、主分類換到別的大類（水系，使用者 2026-11-04 照 0071）、次要分類、存在時間、版本號；舊版本號擋；
--      新增時帶形狀、清空名稱、改成建物擋；有使用中的成員時改成歇業、刪除都擋；沒有成員的刪除依主要分類改成歇業（地標；使用者 2026-11-04）；
--      edit.bare 拿掉了；只給後端
DO $$
DECLARE m1 bigint; m2 bigint; p bigint; q bigint; vm int; v int; wt text; r record;
        e_ins text; e_up text; e_old text; e_name text; e_bld text; e_end text; e_del text; e_del2 text;
        ok1 boolean; ok2 boolean; ok3 boolean; ok4 boolean; ok5 boolean; ok6 boolean;
BEGIN
  IF to_regclass('edit.bare') IS NOT NULL THEN
    INSERT INTO t_result VALUES (231, '沒有幾何的圖徵的編輯', NULL, '0078 還沒套用');
    RETURN;
  END IF;
  wt := (SELECT code FROM core.feature_type WHERE code LIKE 'WTR.%' AND state = 'active' ORDER BY code LIMIT 1);
  m1 := pg_temp.lm('冒煙編無幾何一段', 152800, 2612000);
  m2 := pg_temp.lm('冒煙編無幾何二段', 152900, 2612000);
  vm := pg_temp.ver(m1);   -- 切換成後端角色之前讀（踩過的坑第八節）
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  SET LOCAL ROLE fgis_app;
  INSERT INTO edit.feature (name, type_code, no_geom) VALUES ('冒煙編無幾何大道', 'LMK.LIFE.DEPT', true) RETURNING id INTO p;
  PERFORM edit.set_group(m1, p, true, m1, vm);
  INSERT INTO edit.feature (name, type_code, no_geom) VALUES ('冒煙編無幾何空殼', 'LMK.LIFE.DEPT', true) RETURNING id INTO q;
  RESET ROLE;
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status) VALUES
    (m2, p, 'grouped_in', core.today_tw(), 'confirmed');
  UPDATE core.feature SET status = 'inactive' WHERE id = m2;
  -- view：沒有幾何的標成 no_geom、可以用通用編輯寫入；成員數只算使用中的（m2 歇業）；沒有形狀
  SELECT * INTO r FROM edit.feature WHERE id = p;
  ok1 := r.n_members = 1 AND r.no_geom AND r.generic AND r.n_shapes = 0 AND r.type_code = 'LMK.LIFE.DEPT'
    AND NOT (SELECT no_geom FROM edit.feature WHERE id = m1)
    AND (SELECT n_members FROM edit.feature WHERE id = q) = 0;
  -- 改基本資料、主分類換到水系、加次要分類、存在時間
  v := pg_temp.ver(p);
  e_up := pg_temp.app(format($q$UPDATE edit.feature SET name = '冒煙編無幾何新大道', short_name = '冒煙簡', type_code = %L,
           extra_types = 'LMK.LIFE.CONV', exist_from = '2001-02-03', exist_from_prec = 'M', base_version = %s WHERE id = %s$q$, wt, v, p));
  SELECT * INTO r FROM edit.feature WHERE id = p;
  ok2 := e_up IS NULL AND r.name = '冒煙編無幾何新大道' AND r.short_name = '冒煙簡' AND r.type_code = wt AND r.extra_types = 'LMK.LIFE.CONV'
    AND r.exist_from = '2001-02-03' AND r.exist_from_prec = 'M' AND r.version > v AND r.updated_by = 'smoke.editor'
    AND EXISTS (SELECT 1 FROM core.feature_name n WHERE n.feature_id = p AND n.name = '冒煙編無幾何大道' AND n.valid_to IS NOT NULL);
  -- 擋：舊版本號、新增時帶形狀、清空名稱、改成建物
  e_old := pg_temp.app(format($q$UPDATE edit.feature SET name = '冒煙舊版' , base_version = %s WHERE id = %s$q$, v, p));
  e_ins := pg_temp.app(format($q$INSERT INTO edit.feature (name, type_code, no_geom, new_role, new_geom) VALUES ('冒煙編無幾何新增', 'LMK.LIFE.DEPT', true, 'anchor', %s)$q$,
                              pg_temp.pt(152850, 2612050)));
  v := pg_temp.ver(p);
  e_name := pg_temp.app(format($q$UPDATE edit.feature SET name = '  ', base_version = %s WHERE id = %s$q$, v, p));
  e_bld := pg_temp.app(format($q$UPDATE edit.feature SET type_code = 'STR.BLD', extra_types = NULL, base_version = %s WHERE id = %s$q$, v, p));
  ok3 := e_old LIKE '%已被其他人修改%' AND e_ins LIKE '%不能帶形狀%' AND e_name LIKE '%請填名稱%'
    AND e_bld LIKE '%不能把主分類改成建物%'
    AND NOT EXISTS (SELECT 1 FROM core.feature WHERE name = '冒煙編無幾何新增')
    AND (SELECT name FROM core.feature WHERE id = p) = '冒煙編無幾何新大道';
  -- 有使用中的成員：改成歇業、刪除都擋
  e_end := pg_temp.app(format($q$UPDATE edit.feature SET status = 'inactive', base_version = %s WHERE id = %s$q$, v, p));
  e_del := pg_temp.app(format($q$DELETE FROM edit.feature WHERE id = %s$q$, p));
  ok4 := e_end LIKE '%底下還有使用中的子圖徵%' AND e_del LIKE '%底下還有使用中的子圖徵%'
    AND (SELECT status FROM core.feature WHERE id = p) = 'active';
  -- 沒有成員的刪除：依主要分類（地標 → 歇業，使用者 2026-11-04）、補結束日期；之後就不能再刪
  e_del2 := pg_temp.app(format($q$DELETE FROM edit.feature WHERE id = %s$q$, q));
  ok5 := e_del2 IS NULL AND (SELECT status = 'inactive' AND exist_to IS NOT NULL FROM core.feature WHERE id = q)
    AND pg_temp.app(format($q$DELETE FROM edit.feature WHERE id = %s$q$, q)) LIKE '%不能再刪除%';
  ok6 := has_table_privilege('fgis_app', 'edit.feature', 'UPDATE') AND has_table_privilege('fgis_app', 'edit.feature', 'SELECT')
    AND NOT has_table_privilege('martin_ro', 'edit.feature', 'SELECT') AND NOT has_table_privilege('geoserver_rw', 'edit.feature', 'SELECT')
    AND NOT has_function_privilege('fgis_app', 'edit.trg_feature()', 'EXECUTE')
    AND to_regclass('edit.bare') IS NULL AND to_regprocedure('edit.trg_bare()') IS NULL;
  INSERT INTO t_result VALUES (231, '沒有幾何的圖徵的編輯：view、改基本資料與分類（跨大類）、舊版本號、帶形狀、名稱、建物、有成員時結束都擋、刪除依主要分類；只給後端',
    COALESCE(ok1 AND ok2 AND ok3 AND ok4 AND ok5 AND ok6, false),
    format('[%s%s%s%s%s%s] view %s；改 %s（%s）；擋 %s（%s／%s／%s／%s）；成員 %s（%s／%s）；刪除 %s（%s）；權限 %s',
           left(COALESCE(ok1::text, 'n'), 1), left(COALESCE(ok2::text, 'n'), 1), left(COALESCE(ok3::text, 'n'), 1), left(COALESCE(ok4::text, 'n'), 1), left(COALESCE(ok5::text, 'n'), 1),
           left(COALESCE(ok6::text, 'n'), 1), ok1, ok2, left(COALESCE(e_up, '成功'), 30), ok3, left(COALESCE(e_old, '沒擋'), 15), left(COALESCE(e_ins, '沒擋'), 15),
           left(COALESCE(e_name, '沒擋'), 15), left(COALESCE(e_bld, '沒擋'), 20), ok4, left(COALESCE(e_end, '沒擋'), 15),
           left(COALESCE(e_del, '沒擋'), 15), ok5, left(COALESCE(e_del2, '成功'), 20), ok6));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (231, '沒有幾何的圖徵的編輯', false, SQLERRM);
END $$;

-- 232. 後台新增圖層（0072，決策紀錄第 33 條 e1）：新增圖層、把界線指給它；新圖層的 view 與圖磚（面的名稱 z13 先出現、形狀 z15 才出現）；
--      分類不顯示時排除；搜尋找得到；只有最上層、非內建的主要分類能指定，也只能指給新增的圖層；還收著主要分類的圖層不能停用；
--      套疊順序要列全部、可以整個反過來；權限。測試的面放在海上（TWD97 151600～151800, 2450600～2450800；第 145 項同一帶）
DO $$
DECLARE f bigint; g bigint; r record; s record; j jsonb; n_hidden int;
        e_new text; e_main text; e_lmk text; e_sub text; e_bi text; e_off text; e_ord text; e_ord2 text; e_off2 text;
        nm bytea := convert_to('冒煙村界甲', 'UTF8'); ly bytea := convert_to('smoke_bnd', 'UTF8');
        t12 record; t13 record; t15 record; b12 bytea; b13 bytea; b15 bytea; b15h bytea;
        ok1 boolean; ok2 boolean; ok3 boolean; ok4 boolean; ok5 boolean; ok6 boolean; ok7 boolean; ok8 boolean;
BEGIN
  IF to_regclass('core.map_layer') IS NULL THEN
    INSERT INTO t_result VALUES (232, '後台新增圖層', NULL, '0072 還沒套用');
    RETURN;
  END IF;
  -- 新增圖層、指定界線（以後端身分呼叫後台函式；界線原本若已指給別的圖層，這裡改過來，最後 ROLLBACK）
  e_new := pg_temp.app($q$SELECT admin.save_map_layer('smoke_bnd', '冒煙界線', true)$q$);
  e_main := pg_temp.app($q$SELECT admin.set_main_layer('BND', 'smoke_bnd')$q$);
  j := (SELECT x FROM jsonb_array_elements(api.map_layers()) x WHERE x ->> 'code' = 'smoke_bnd');
  ok1 := COALESCE(e_new IS NULL AND e_main IS NULL AND j -> 'mains' = '["BND"]'::jsonb AND NOT (j ->> 'builtin')::boolean
     AND (j ->> 'order')::int = (SELECT max(stack_order) FROM core.map_layer), false);
  -- 村里界的面
  PERFORM set_config('fgis.source', 'test:smoke', true);
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_MakeEnvelope(151600, 2450600, 151800, 2450800, 3826)), '6') RETURNING id INTO g;
  INSERT INTO core.feature (name) VALUES ('冒煙村界甲') RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'BND.9250000', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'surface');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT * INTO r FROM pub.extra_feature WHERE id = f;
  ok2 := COALESCE(r.layer = 'smoke_bnd' AND r.role = 'surface' AND r.type_code = 'BND.9250000' AND r.geom_id = g
     AND r.min_zoom = 15 AND r.label_min_zoom = 13 AND r.style_key = 'bnd.area', false);
  -- 圖磚（Martin 的身分）：z12 沒有名稱、z13 有名稱（只有標名稱的點）、z15 有名稱也有形狀（比 z13 大）
  SELECT * INTO t12 FROM pg_temp.tile_of(151700, 2450700, 12);
  SELECT * INTO t13 FROM pg_temp.tile_of(151700, 2450700, 13);
  SELECT * INTO t15 FROM pg_temp.tile_of(151700, 2450700, 15);
  SET LOCAL ROLE martin_ro;
  b12 := pub.tile_extra(12, t12.tx, t12.ty);
  b13 := pub.tile_extra(13, t13.tx, t13.ty);
  b15 := pub.tile_extra(15, t15.tx, t15.ty);
  RESET ROLE;
  ok3 := COALESCE(position(nm IN COALESCE(b12, ''::bytea)) = 0 AND position(nm IN b13) > 0 AND position(ly IN b13) > 0
     AND position(nm IN b15) > 0 AND length(b15) > length(b13), false);
  -- 分類設成不在地圖上顯示：view 與圖磚都沒有
  UPDATE core.feature_type SET map_hidden = true WHERE code = 'BND.9250000';
  SELECT count(*) INTO n_hidden FROM pub.extra_feature WHERE id = f;
  SET LOCAL ROLE martin_ro;
  b15h := pub.tile_extra(15, t15.tx, t15.ty);
  RESET ROLE;
  UPDATE core.feature_type SET map_hidden = false WHERE code = 'BND.9250000';
  ok4 := n_hidden = 0 AND position(nm IN COALESCE(b15h, ''::bytea)) = 0;
  -- 搜尋：kind＝extra、GeoServer 圖層 extra_feature、出現級取名稱的 13
  SELECT * INTO s FROM api.search_features('冒煙村界甲') LIMIT 1;
  ok5 := COALESCE(s.kind = 'extra' AND s.layer = 'extra_feature' AND s.query_id = f AND s.geom_id = g AND s.min_zoom = 13, false);
  -- 擋：內建的主要分類、不是最上層、指給內建圖層、還收著主要分類就停用、順序沒列全部
  e_lmk := pg_temp.app($q$SELECT admin.set_main_layer('LMK', 'smoke_bnd')$q$);
  e_sub := pg_temp.app($q$SELECT admin.set_main_layer('BND.9250000', 'smoke_bnd')$q$);
  e_bi := pg_temp.app($q$SELECT admin.set_main_layer('CTL', 'landmark_point')$q$);
  e_off := pg_temp.app($q$SELECT admin.set_map_layer_active('smoke_bnd', false)$q$);
  e_ord := pg_temp.app($q$SELECT admin.set_map_layer_order(ARRAY['building', 'water_area'])$q$);
  ok6 := COALESCE(e_lmk LIKE '%由內建的圖層畫%' AND e_sub LIKE '%只有主要分類%' AND e_bi LIKE '%只能指給新增的圖層%'
     AND e_off LIKE '%還收著主要分類%' AND e_ord LIKE '%要列出全部圖層%'
     AND (SELECT active FROM core.map_layer WHERE code = 'smoke_bnd')
     AND NOT EXISTS (SELECT 1 FROM core.map_layer_main WHERE main_code IN ('LMK', 'CTL', 'BND.9250000')), false);
  -- 順序整個反過來；取消指定後可以停用，停用後 view 與圖層清單都沒有它
  e_ord2 := pg_temp.app(format('SELECT admin.set_map_layer_order(%L::text[])', (SELECT array_agg(code ORDER BY stack_order DESC) FROM core.map_layer)));
  e_off2 := COALESCE(pg_temp.app($q$SELECT admin.set_main_layer('BND', NULL)$q$), pg_temp.app($q$SELECT admin.set_map_layer_active('smoke_bnd', false)$q$));
  ok7 := COALESCE(e_ord2 IS NULL AND e_off2 IS NULL
     AND (SELECT stack_order FROM core.map_layer WHERE code = 'landmark_point') < (SELECT stack_order FROM core.map_layer WHERE code = 'water_area')
     AND NOT EXISTS (SELECT 1 FROM pub.extra_feature WHERE id = f)
     AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(api.map_layers()) x WHERE x ->> 'code' = 'smoke_bnd'), false);
  ok8 := has_function_privilege('fgis_app', 'admin.set_main_layer(text,text)', 'EXECUTE')
     AND has_function_privilege('fgis_app', 'api.map_layers()', 'EXECUTE')
     AND has_function_privilege('martin_ro', 'pub.tile_extra(integer,integer,integer)', 'EXECUTE')
     AND has_table_privilege('geoserver_rw', 'pub.extra_feature', 'SELECT')
     AND has_table_privilege('martin_ro', 'pub.extra_layer', 'SELECT')
     AND NOT has_function_privilege('martin_ro', 'admin.set_main_layer(text,text)', 'EXECUTE')
     AND NOT has_table_privilege('fgis_app', 'core.map_layer', 'UPDATE')
     AND NOT has_table_privilege('martin_ro', 'core.v_extra', 'SELECT')
     AND NOT has_function_privilege('fgis_app', 'core.trg_map_layer_check()', 'EXECUTE');
  INSERT INTO t_result VALUES (232, '後台新增圖層：登記、view、圖磚（名稱先、形狀後）、不顯示的排除、搜尋、指定與停用的規則、套疊順序、權限',
    COALESCE(ok1 AND ok2 AND ok3 AND ok4 AND ok5 AND ok6 AND ok7 AND ok8, false),
    format('[%s%s%s%s%s%s%s%s] 圖層 %s；view %s；圖磚 z12 %s／z13 %s／z15 %s bytes；不顯示 %s 筆；搜尋 %s／%s；擋（%s／%s／%s／%s／%s）；順序與停用 %s（%s）',
           left(COALESCE(ok1::text, 'n'), 1), left(COALESCE(ok2::text, 'n'), 1), left(COALESCE(ok3::text, 'n'), 1), left(COALESCE(ok4::text, 'n'), 1),
           left(COALESCE(ok5::text, 'n'), 1), left(COALESCE(ok6::text, 'n'), 1), left(COALESCE(ok7::text, 'n'), 1), left(COALESCE(ok8::text, 'n'), 1),
           COALESCE(e_new, e_main, '成功'), COALESCE(r.min_zoom::text || '/' || r.label_min_zoom::text, '沒有'),
           COALESCE(length(b12), 0), COALESCE(length(b13), 0), COALESCE(length(b15), 0), n_hidden, s.kind, s.min_zoom,
           left(COALESCE(e_lmk, '沒擋'), 12), left(COALESCE(e_sub, '沒擋'), 12), left(COALESCE(e_bi, '沒擋'), 12),
           left(COALESCE(e_off, '沒擋'), 12), left(COALESCE(e_ord, '沒擋'), 12), ok7, COALESCE(e_ord2, e_off2, '成功')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (232, '後台新增圖層', false, SQLERRM);
END $$;

-- 233. e1 部署後實測的兩個修正（0073，決策紀錄第 33 條「e1 部署後實測」）：
--      (1) 新圖層的形狀帶 name（點選清單用），標名稱的點不帶：名稱改標簡稱後，完整名稱只會從形狀的 name 進圖磚——
--          z13 只有名稱點 → 圖磚裡沒有完整名稱；z15 有面 → 有。（不能用「有沒有 name 這個鍵」判斷：ST_AsMVT 值是 NULL 也會把欄位名放進鍵表）
--      (2) 經過的區只算內部相交：拿一個和別區村里相接的村里面建成界線圖徵，搜尋與成員查詢都只列它自己的區（之前會連隔壁區一起列）。
--      (1) 用第 232 項留下的海上測試面（同一個交易）；(2) 用真資料 ref.village 的村里面，沒有相接的跨區村里時無法驗證
DO $$
DECLARE v record; f bigint; g bigint; p bigint; s_kind text; s_id bigint; s_town text; s_village text; jm jsonb; n_other int;
        e_new text; e_main text;
        full_nm bytea := convert_to('冒煙村界甲', 'UTF8'); short_nm bytea := convert_to('冒煙甲', 'UTF8');
        t13 record; t15 record; b13 bytea; b15 bytea;
        ok1 boolean; ok2 boolean; ok3 boolean;
BEGIN
  IF position('0073' IN COALESCE((SELECT prosrc FROM pg_proc WHERE oid = to_regprocedure(pg_temp.tile_fn('tile_extra(integer,integer,integer)'))), '')) = 0 THEN
    INSERT INTO t_result VALUES (233, '新圖層的名稱、經過的區', NULL, '0073 還沒套用');
    RETURN;
  END IF;
  e_new := pg_temp.app($q$SELECT admin.save_map_layer('smoke_nm', '冒煙界線二', true)$q$);
  e_main := pg_temp.app($q$SELECT admin.set_main_layer('BND', 'smoke_nm')$q$);
  -- (1) 第 232 項的「冒煙村界甲」（海上，名稱 z13、形狀 z15）；名稱改標簡稱「冒煙甲」
  INSERT INTO core.feature_name (feature_id, name, name_type) SELECT id, '冒煙甲', 'short' FROM core.feature WHERE name = '冒煙村界甲';
  INSERT INTO core.feature_type_display (type_code, role, tile_layer, min_zoom, max_zoom, label_min_zoom, label_field, style_key)
  SELECT 'BND.9250000', 'surface', 'extra', d.min_zoom, d.max_zoom, d.label_min_zoom, 'short', d.style_key
  FROM core.v_type_display_resolved d WHERE d.type_code = 'BND.9250000' AND d.role = 'surface'
  ON CONFLICT (type_code, role) DO UPDATE SET label_field = 'short';
  SELECT * INTO t13 FROM pg_temp.tile_of(151700, 2450700, 13);
  SELECT * INTO t15 FROM pg_temp.tile_of(151700, 2450700, 15);
  SET LOCAL ROLE martin_ro;
  b13 := pub.tile_extra(13, t13.tx, t13.ty);
  b15 := pub.tile_extra(15, t15.tx, t15.ty);
  RESET ROLE;
  ok1 := COALESCE(position(short_nm IN b13) > 0 AND position(full_nm IN b13) = 0 AND position(full_nm IN b15) > 0, false);
  -- (2) 和別區的村里相接的村里（取代碼最小的，結果可重現）
  SELECT a.village_code, a.town_name, a.geom INTO v
  FROM ref.village a
  WHERE EXISTS (SELECT 1 FROM ref.village b WHERE b.town_name <> a.town_name AND b.geom && a.geom AND ST_Touches(a.geom, b.geom))
  ORDER BY a.village_code LIMIT 1;
  IF v.village_code IS NOT NULL THEN
    SELECT count(DISTINCT b.town_name) INTO n_other FROM ref.village b
    WHERE b.town_name <> v.town_name AND b.geom && v.geom AND ST_Intersects(b.geom, v.geom);
    PERFORM set_config('fgis.source', 'test:smoke', true);
    INSERT INTO core.geom (geom, method_code) VALUES (v.geom, '6') RETURNING id INTO g;
    INSERT INTO core.feature (name) VALUES ('冒煙村界乙') RETURNING id INTO f;
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'BND.9250000', true);
    INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'surface');
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
    SELECT x.kind, x.id, x.town_name, x.village_name INTO s_kind, s_id, s_town, s_village FROM api.search_features('冒煙村界乙') x LIMIT 1;
    ok2 := COALESCE(s_kind = 'extra' AND s_id = f AND s_town = v.town_name AND s_village IS NOT NULL, false);
    -- 成員查詢：沒有幾何的圖徵收這個村里
    PERFORM set_config('fgis.user', 'smoke.editor', true);
    SET LOCAL ROLE fgis_app;
    INSERT INTO edit.feature (name, type_code, no_geom) VALUES ('冒煙村里的上級', 'LMK.LIFE.DEPT', true) RETURNING id INTO p;
    RESET ROLE;
    INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
    VALUES (f, p, 'grouped_in', core.today_tw(), 'confirmed');
    jm := api.feature_members(p);
    ok3 := COALESCE(jm -> 'towns' = jsonb_build_array(v.town_name), false);
  END IF;
  INSERT INTO t_result VALUES (233, '新圖層的形狀帶名稱（點選清單用）；經過的區相接不算（搜尋、成員查詢）',
    CASE WHEN v.village_code IS NULL THEN NULL ELSE COALESCE(ok1 AND ok2 AND ok3, false) END,
    format('[%s%s%s] 圖層 %s；圖磚 z13 %s／z15 %s bytes，簡稱 z13 %s、完整名稱 z13 %s／z15 %s；村里 %s（%s，相接的別區 %s 個）：搜尋列 %s／%s；成員查詢列 %s',
           left(COALESCE(ok1::text, 'n'), 1), left(COALESCE(ok2::text, 'n'), 1), left(COALESCE(ok3::text, 'n'), 1),
           COALESCE(e_new, e_main, '成功'), COALESCE(length(b13), 0), COALESCE(length(b15), 0),
           position(short_nm IN COALESCE(b13, ''::bytea)) > 0, position(full_nm IN COALESCE(b13, ''::bytea)) > 0, position(full_nm IN COALESCE(b15, ''::bytea)) > 0,
           COALESCE(v.village_code, '沒有相接的跨區村里'), v.town_name, n_other, s_town, s_village, jm -> 'towns'));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (233, '新圖層的名稱、經過的區', false, SQLERRM);
END $$;

-- 234. 編輯的通用層（0074，全面整合 U1；決策紀錄第 34 條）：
--      (1) 新圖層（界線）用 edit.feature 新增（帶第一個面）、用 edit.shape 再加一個面與一條線——同一角色可以好幾個；layer 是圖層代碼
--      (2) 還沒改走通用編輯的不能寫：新增地標（0082 起地標可以，改成新增交通）、給交通加形狀都擋（水系 0077、建物 0079 起可以）；generic 欄位標出來。
--          0085 起交通也打開：同樣兩件都可以寫（第二條中心線也可以，交通不限個數），generic 是 true
--      (3) 改形狀比對形狀的版本號（舊版本擋；改了之後圖徵的版本號不動）
--      (4) 拿掉一個形狀（圖徵版本號 +1）；最後一個形狀不能拿掉
--      (5) 角色數量規則的最少（暫時設界線面至少 2 個，拿掉一個面要擋）
--      (6) 分類不允許的角色先擋（看得懂的訊息）；(7) 主分類不能改到別的主要分類
--      (8) 結束：有使用中的圖徵坐落在它要擋；結束後是已消失、補結束日期；地標結束時是歇業（依主要分類）
--      (9) 權限：兩個 view 與 edit.remove_shape 只給後端，規則表後端不能改
DO $$
DECLARE f bigint; f2 bigint; w bigint; g1 bigint; g2 bigint; ln bigint; lyr text; v0 int; gv int;
        e_lmk text; e_wtr text; e_old text; e_ok text; e_rm text; e_last text; e_min text; e_role text; e_main text; e_occ text; e_del text;
        n_sf int; n_ln int; st text; ex date; perm text;
        o1 boolean; o2 boolean; o3 boolean; o4 boolean; o5 boolean; o6 boolean; o7 boolean; o8 boolean; o9 boolean; o10 boolean;
BEGIN
  IF to_regclass('edit.shape') IS NULL THEN
    INSERT INTO t_result VALUES (234, '編輯的通用層', NULL, '0074 還沒套用');
    RETURN;
  END IF;
  PERFORM pg_temp.app($q$SELECT admin.save_map_layer('smoke_nm', '冒煙界線二', true)$q$);
  PERFORM pg_temp.app($q$SELECT admin.set_main_layer('BND', 'smoke_nm')$q$);
  SELECT layer_code INTO lyr FROM core.map_layer_main WHERE main_code = 'BND';
  -- (1)
  f := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙通用界線', 'BND.9250000', 'surface', %s)$q$,
                              pg_temp.box(152000, 2451000, 20)));
  IF f IS NULL THEN
    INSERT INTO t_result VALUES (234, '編輯的通用層', false, '新增界線失敗：' || current_setting('t.err', true));
    RETURN;
  END IF;
  o1 := COALESCE((SELECT count(*) = 1 AND bool_and(s.layer IS NOT DISTINCT FROM lyr AND s.dim = 'area' AND s.status = 'active')
                  FROM edit.shape s WHERE s.feature_id = f), false);
  g2 := pg_temp.app_ins(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'surface', %s)$q$,
                               f, pg_temp.ver(f), pg_temp.box(152100, 2451000, 20)));
  ln := pg_temp.app_ins(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'centerline', pg_temp.w(ST_GeomFromText('LINESTRING(152000 2451100, 152100 2451100)', 3826)))$q$,
                               f, pg_temp.ver(f)));
  SELECT count(*) FILTER (WHERE role = 'surface'), count(*) FILTER (WHERE role = 'centerline') INTO n_sf, n_ln FROM core.feature_geom WHERE feature_id = f;
  o2 := COALESCE(g2 IS NOT NULL AND ln IS NOT NULL AND n_sf = 2 AND n_ln = 1, false);
  -- (2)
  e_lmk := pg_temp.app(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙通用交通新增', 'TRN.9420600', 'centerline', %s)$q$,
                              $g$pg_temp.w(ST_GeomFromText('LINESTRING(152000 2451200, 152100 2451200)', 3826))$g$));   -- 0082 起地標也走通用編輯：改用交通
  -- 0079 起建物也改走通用編輯：改用交通（U7 才改）
  INSERT INTO core.feature (name) VALUES ('冒煙通用交通') RETURNING id INTO w;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (w, 'TRN.9420600', true);
  PERFORM pg_temp.addline(w, 'LINESTRING(152300 2451000, 152400 2451000)');
  e_wtr := pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'centerline', pg_temp.w(ST_GeomFromText('LINESTRING(152300 2451050, 152400 2451050)', 3826)))$q$,
                              w, pg_temp.ver(w)));
  o3 := COALESCE(CASE WHEN to_regclass('core.route_member') IS NULL
                      THEN e_lmk IS NULL AND e_wtr IS NULL AND (SELECT generic FROM edit.feature WHERE id = w)
                      ELSE e_lmk LIKE '%還沒改走通用編輯%' AND e_wtr LIKE '%還沒改走通用編輯%' AND (SELECT generic FROM edit.feature WHERE id = w) = false END
                 AND (SELECT generic FROM edit.feature WHERE id = f), false);
  -- (3)
  SELECT geom_id INTO g1 FROM core.feature_geom WHERE feature_id = f AND role = 'surface' AND geom_id <> g2;
  v0 := pg_temp.ver(f);
  gv := pg_temp.gver(g1);
  e_old := pg_temp.app(format($q$UPDATE edit.shape SET geom = %s, base_version = %s WHERE id = %s AND feature_id = %s$q$,
                              pg_temp.box(152000, 2451000, 25), gv - 1, g1, f));
  e_ok := pg_temp.app(format($q$UPDATE edit.shape SET geom = %s, base_version = %s WHERE id = %s AND feature_id = %s$q$,
                             pg_temp.box(152000, 2451000, 25), gv, g1, f));
  o4 := COALESCE(e_old LIKE '%已被其他人修改%' AND e_ok IS NULL AND pg_temp.gver(g1) = gv + 1 AND pg_temp.ver(f) = v0, false);
  -- (4)
  v0 := pg_temp.ver(f);
  e_rm := pg_temp.app(format($q$SELECT edit.remove_shape(%s, %s, %s, %s)$q$, f, v0, ln, pg_temp.gver(ln)));
  f2 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙通用界線乙', 'BND.9250000', 'anchor', %s)$q$,
                               pg_temp.pt(152200, 2451200)));
  e_last := pg_temp.app(format($q$SELECT edit.remove_shape(%s, %s, %s, %s)$q$, f2, pg_temp.ver(f2),
                               (SELECT geom_id FROM core.feature_geom WHERE feature_id = f2),
                               (SELECT g.version FROM core.geom g JOIN core.feature_geom fg ON fg.geom_id = g.id WHERE fg.feature_id = f2)));
  o5 := COALESCE(e_rm IS NULL AND pg_temp.ver(f) = v0 + 1 AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = f AND geom_id = ln)
                 AND e_last LIKE '%最後一個形狀%' AND EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = f2), false);
  -- (5)
  INSERT INTO core.type_role_rule (type_code, role, min_n) VALUES ('BND.9250000', 'surface', 2)
  ON CONFLICT (type_code, role) DO UPDATE SET min_n = 2, max_n = NULL;
  e_min := pg_temp.app(format($q$SELECT edit.remove_shape(%s, %s, %s, %s)$q$, f, pg_temp.ver(f), g2, pg_temp.gver(g2)));
  DELETE FROM core.type_role_rule WHERE type_code = 'BND.9250000' AND role = 'surface';
  o6 := COALESCE(e_min LIKE '%至少要有 2 個%' AND EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = f AND geom_id = g2), false);
  -- (6)(7)
  e_role := pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'site', %s)$q$,
                               f, pg_temp.ver(f), pg_temp.box(152000, 2451300, 10)));
  o7 := COALESCE(e_role LIKE '%不能有%', false);
  e_main := pg_temp.app(format($q$UPDATE edit.feature SET type_code = 'CTL', base_version = %s WHERE id = %s$q$, pg_temp.ver(f), f));
  o8 := COALESCE(e_main LIKE '%另建一筆%', false);
  -- (8)
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status)
  VALUES (f2, f, 'located_in', core.today_tw(), 'confirmed');
  e_occ := pg_temp.app(format($q$DELETE FROM edit.feature WHERE id = %s$q$, f));
  UPDATE core.feature_relation SET valid_to = core.today_tw() WHERE from_feature = f2 AND to_feature = f AND rel_type = 'located_in' AND valid_to IS NULL;
  e_del := pg_temp.app(format($q$DELETE FROM edit.feature WHERE id = %s$q$, f));
  SELECT status, exist_to INTO st, ex FROM core.feature WHERE id = f;
  o9 := COALESCE(e_occ LIKE '%坐落在這一筆%' AND e_del IS NULL AND st = 'demolished' AND ex = core.today_tw() AND edit.end_status('LMK') = 'inactive', false);
  -- (9)
  SELECT string_agg(what, '、') INTO perm FROM (
    SELECT r || ' ' || p || ' ' || v AS what,
           has_table_privilege(r, v, p) <> (r = 'fgis_app' AND NOT (v = 'edit.shape' AND p = 'DELETE')) AS bad
    FROM unnest(ARRAY['fgis_app', 'martin_ro', 'geoserver_rw']) r
    CROSS JOIN unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE']) p
    CROSS JOIN unnest(ARRAY['edit.feature', 'edit.shape']) v
    UNION ALL
    -- edit.generic_ready、core.shape_layer 在 view 裡呼叫，後端要有執行權（從 view 改、刪時會讀 view）
    SELECT r || ' 執行 ' || fn, has_function_privilege(r, fn, 'EXECUTE')
             <> (r = 'fgis_app' AND (fn LIKE 'edit.remove_shape%' OR fn LIKE 'edit.generic_ready%' OR fn LIKE 'core.shape_layer%'))
    FROM unnest(ARRAY['edit.remove_shape(bigint,integer,bigint,integer)', 'edit.generic_ready(text,boolean)', 'core.shape_layer(text,text)',
                      'edit.add_shape(bigint,text,geometry,text,boolean)', 'edit.trg_feature()',
                      'edit.trg_shape()', 'edit.check_no_occupants(bigint)', 'edit.require_generic(bigint)', 'core.type_role_rules(text)']) fn
    CROSS JOIN unnest(ARRAY['public', 'fgis_app', 'martin_ro', 'geoserver_rw']) r
    UNION ALL
    SELECT 'fgis_app 改 ' || t, has_table_privilege('fgis_app', t, 'INSERT') OR has_table_privilege('fgis_app', t, 'UPDATE')
    FROM unnest(ARRAY['core.type_role_rule', 'core.main_end_status']) t
  ) x WHERE bad;
  o10 := perm IS NULL;
  INSERT INTO t_result VALUES (234, '編輯的通用層：新圖層多個形狀、交通（0085 之前還不能寫）、版本號、拿掉形狀、最少、角色、主分類、結束、權限',
    COALESCE(o1 AND o2 AND o3 AND o4 AND o5 AND o6 AND o7 AND o8 AND o9 AND o10, false),
    format('[%s%s%s%s%s%s%s%s%s%s] 圖層 %s；面 %s、線 %s；新增交通：%s／交通加線：%s；舊版本：%s；拿掉線：%s／最後一個：%s；最少：%s；區塊：%s；換主要分類：%s；坐落：%s／結束：%s（%s %s）；權限：%s',
           left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1), left(COALESCE(o4::text, 'n'), 1),
           left(COALESCE(o5::text, 'n'), 1), left(COALESCE(o6::text, 'n'), 1), left(COALESCE(o7::text, 'n'), 1), left(COALESCE(o8::text, 'n'), 1),
           left(COALESCE(o9::text, 'n'), 1), left(COALESCE(o10::text, 'n'), 1),
           lyr, n_sf, n_ln, left(COALESCE(e_lmk, 'OK'), 30), left(COALESCE(e_wtr, 'OK'), 30), left(COALESCE(e_old, '（沒擋）'), 30),
           COALESCE(e_rm, 'OK'), left(COALESCE(e_last, '（沒擋）'), 30), left(COALESCE(e_min, '（沒擋）'), 40), left(COALESCE(e_role, '（沒擋）'), 30),
           left(COALESCE(e_main, '（沒擋）'), 30), left(COALESCE(e_occ, '（沒擋）'), 30), COALESCE(e_del, 'OK'), st, ex, COALESCE(perm, '全部符合')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (234, '編輯的通用層', false, SQLERRM);
END $$;

-- 235. 通用編輯的選單與刪除（0075，全面整合 U2）：
--      (1) edit.options 的 layerTypes 列出指到新圖層的主要分類底下的分類（界線 BND.9250000，帶圖層代碼與允許的形狀），不列交通（0082 之前是地標）；
--          0085 起交通也列出來（圖層 transport）
--      (2) edit.feature 的 end_status：界線是已消失、地標是歇業；後端角色讀得到（view 裡呼叫的函式要有執行權）
DO $$
DECLARE o jsonb; lyr text; t jsonb; n_lmk int; es_bnd text; es_lmk text; e_app text; ok1 boolean; ok2 boolean;
BEGIN
  IF position('layerTypes' IN COALESCE((SELECT prosrc FROM pg_proc WHERE oid = to_regprocedure('edit.options()')), '')) = 0 THEN
    INSERT INTO t_result VALUES (235, '通用編輯的選單與刪除', NULL, '0075 還沒套用');
    RETURN;
  END IF;
  PERFORM pg_temp.app($q$SELECT admin.save_map_layer('smoke_nm', '冒煙界線二', true)$q$);
  PERFORM pg_temp.app($q$SELECT admin.set_main_layer('BND', 'smoke_nm')$q$);
  SELECT layer_code INTO lyr FROM core.map_layer_main WHERE main_code = 'BND';
  o := edit.options();
  SELECT x INTO t FROM jsonb_array_elements(COALESCE(o -> 'layerTypes', '[]')) x WHERE x ->> 'code' = 'BND.9250000';
  SELECT count(*) INTO n_lmk FROM jsonb_array_elements(COALESCE(o -> 'layerTypes', '[]')) x
  WHERE x ->> 'code' LIKE CASE WHEN to_regprocedure('edit.set_located_in(bigint,bigint)') IS NULL THEN 'LMK%' ELSE 'TRN%' END;   -- 0082 起地標在
  ok1 := COALESCE(t ->> 'layer' = lyr AND (t -> 'roles') ? 'surface'
                  AND CASE WHEN to_regclass('core.route_member') IS NULL
                           THEN n_lmk > 0 AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(o -> 'layerTypes') x
                                                          WHERE x ->> 'code' LIKE 'TRN%' AND x ->> 'layer' IS DISTINCT FROM 'transport')
                           ELSE n_lmk = 0 END, false);
  SELECT end_status INTO es_bnd FROM edit.feature WHERE main_code = 'BND' LIMIT 1;
  SELECT end_status INTO es_lmk FROM edit.feature WHERE main_code = 'LMK' LIMIT 1;
  e_app := pg_temp.app($q$SELECT end_status FROM edit.feature WHERE main_code = 'BND' LIMIT 1$q$);
  ok2 := COALESCE(es_bnd = 'demolished' AND es_lmk = 'inactive' AND e_app IS NULL, false);
  INSERT INTO t_result VALUES (235, '通用編輯的選單（新圖層的分類）與刪除時的狀態（依主要分類）',
    COALESCE(ok1 AND ok2, false),
    format('[%s%s] 圖層 %s；界線分類：%s；交通的分類 %s 筆（0085 之前要 0）；結束狀態 界線 %s／地標 %s；後端讀：%s',
           left(COALESCE(ok1::text, 'n'), 1), left(COALESCE(ok2::text, 'n'), 1), lyr, COALESCE(t::text, '（沒有）'), n_lmk,
           es_bnd, es_lmk, COALESCE(e_app, 'OK')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (235, '通用編輯的選單與刪除', false, SQLERRM);
END $$;

-- 236. 通用的形狀操作（0076，全面整合 U3）：海上的測試界線（BND.9250000，新圖層同一角色不限個數）
--      (1) 合併面（不同筆、相接）：甲的面與乙的面 dissolve 成一個（800 m²）、乙改為已合併；乙的線有空位，搬過來成為甲的另一條線
--      (2) 接合同一筆的兩條線（端點接在一起）→ 一條 40 m
--      (3) 併成多塊（不同筆、不相接）：丙的面有空位，搬過來成為甲的另一個面（不收進 Multi）；丙改為已合併
--      (4) 截斷甲的線：斷點之後那段變成新的一筆（複製分類、「拆自」連回）
--      (5) 拆開：甲的第二個面（丙搬來的）整個拆成新的一筆
--      (6) 還沒改走通用編輯的（交通：接合兩條中心線；水系 0077、建物 0079 起可以）擋；0085 起交通也可以接合（乙改為已合併）；(7) 不同主要分類（界線與管線）擋；(8) 相接的不能併成多塊；(9) 端點沒接上不能接合
DO $$
DECLARE f1 bigint; f2 bigint; f3 bigint; f6 bigint; f7 bigint; uf bigint; w1 bigint; w2 bigint;
        ga bigint; gb bigint; gc bigint; gl1 bigint; gl2 bigint; gu bigint; gd bigint; g7 bigint; gw1 bigint; gw2 bigint; nid4 bigint; nid5 bigint;
        v1 int; v2 int; e1 text; e2 text; e3 text; e4 text; e5 text; e6 text; e7 text; e8 text; e9 text; r text;
        o1 boolean; o2 boolean; o3 boolean; o4 boolean; o5 boolean; o6 boolean; o7 boolean; o8 boolean; o9 boolean;
        P constant text := $p$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES (%L, %L, %L, pg_temp.w(ST_GeomFromText(%L, 3826)))$p$;
BEGIN
  IF to_regprocedure('edit.shape_merge_area(bigint,bigint,integer,bigint,bigint,integer)') IS NULL THEN
    INSERT INTO t_result VALUES (236, '通用的形狀操作', NULL, '0076 還沒套用');
    RETURN;
  END IF;
  PERFORM pg_temp.app($q$SELECT admin.save_map_layer('smoke_nm', '冒煙界線二', true)$q$);
  PERFORM pg_temp.app($q$SELECT admin.set_main_layer('BND', 'smoke_nm')$q$);
  f1 := pg_temp.app_ins(format(P, '冒煙操作甲', 'BND.9250000', 'surface', 'POLYGON((152500 2452000,152520 2452000,152520 2452020,152500 2452020,152500 2452000))'));
  f2 := pg_temp.app_ins(format(P, '冒煙操作乙', 'BND.9250000', 'surface', 'POLYGON((152520 2452000,152540 2452000,152540 2452020,152520 2452020,152520 2452000))'));
  f3 := pg_temp.app_ins(format(P, '冒煙操作丙', 'BND.9250000', 'surface', 'POLYGON((152600 2452000,152620 2452000,152620 2452020,152600 2452020,152600 2452000))'));
  f6 := pg_temp.app_ins(format(P, '冒煙操作丁', 'BND.9250000', 'surface', 'POLYGON((152500 2452020,152520 2452020,152520 2452040,152500 2452040,152500 2452020))'));
  f7 := pg_temp.app_ins(format(P, '冒煙操作戊', 'BND.9250000', 'centerline', 'LINESTRING(152700 2452050,152720 2452050)'));
  IF f1 IS NULL OR f2 IS NULL OR f3 IS NULL OR f6 IS NULL OR f7 IS NULL THEN
    INSERT INTO t_result VALUES (236, '通用的形狀操作', false, '建測試界線失敗：' || current_setting('t.err', true));
    RETURN;
  END IF;
  gl1 := pg_temp.app_ins(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'centerline', pg_temp.w(ST_GeomFromText('LINESTRING(152500 2452050,152520 2452050)', 3826)))$q$, f1, pg_temp.ver(f1)));
  gl2 := pg_temp.app_ins(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'centerline', pg_temp.w(ST_GeomFromText('LINESTRING(152520 2452050,152540 2452050)', 3826)))$q$, f2, pg_temp.ver(f2)));
  SELECT geom_id INTO ga FROM core.feature_geom WHERE feature_id = f1 AND role = 'surface';
  SELECT geom_id INTO gb FROM core.feature_geom WHERE feature_id = f2 AND role = 'surface';
  SELECT geom_id INTO gc FROM core.feature_geom WHERE feature_id = f3 AND role = 'surface';
  SELECT geom_id INTO gd FROM core.feature_geom WHERE feature_id = f6 AND role = 'surface';
  SELECT geom_id INTO g7 FROM core.feature_geom WHERE feature_id = f7;
  -- (1)
  e1 := pg_temp.app(format('SELECT edit.shape_merge_area(%s, %s, %s, %s, %s, %s)', f1, ga, pg_temp.ver(f1), f2, gb, pg_temp.ver(f2)));
  o1 := COALESCE(e1 IS NULL AND (SELECT round(ST_Area(pg_temp.m(geom))) FROM core.geom WHERE id = ga) = 800
                 AND (SELECT status FROM core.feature WHERE id = f2) = 'merged'
                 AND (SELECT count(*) FROM core.feature_geom WHERE feature_id = f1 AND role = 'centerline') = 2, false);
  -- (2)
  e2 := pg_temp.app(format($q$SELECT edit.shape_join(%s, %s, %s, %s, %s, %s, pg_temp.w(ST_GeomFromText('LINESTRING(152500 2452050,152520 2452050,152540 2452050)', 3826)), %s, %s)$q$,
                           f1, gl1, pg_temp.gver(gl1), f1, gl2, pg_temp.gver(gl2), pg_temp.ver(f1), pg_temp.ver(f1)));
  o2 := COALESCE(e2 IS NULL AND (SELECT count(*) FROM core.feature_geom WHERE feature_id = f1 AND role = 'centerline') = 1
                 AND (SELECT round(ST_Length(pg_temp.m(geom))) FROM core.geom WHERE id = gl1) = 40, false);
  -- (3)
  e3 := pg_temp.app(format('SELECT edit.shape_collect(%s, %s, %s, %s, %s, %s)', f1, ga, pg_temp.ver(f1), f3, gc, pg_temp.ver(f3)));
  o3 := COALESCE(e3 IS NULL AND (SELECT count(*) FROM core.feature_geom WHERE feature_id = f1 AND role = 'surface') = 2
                 AND EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = f1 AND geom_id = gc)
                 AND (SELECT ST_NumGeometries(geom) FROM core.geom WHERE id = ga) = 1
                 AND (SELECT status FROM core.feature WHERE id = f3) = 'merged', false);
  -- (4) 版本號在切換角色之前讀（後端角色讀不到核心表，踩過的坑第八節）
  v1 := pg_temp.gver(gl1);
  BEGIN
    PERFORM set_config('fgis.user', 'smoke.editor', true);
    SET LOCAL ROLE fgis_app;
    nid4 := edit.shape_cut(f1, gl1, v1,
                           pg_temp.w(ST_GeomFromText('LINESTRING(152500 2452050,152520 2452050)', 3826)), pg_temp.w(ST_GeomFromText('LINESTRING(152520 2452050,152540 2452050)', 3826)));
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
    RESET ROLE;
  EXCEPTION WHEN OTHERS THEN
    RESET ROLE;
    e4 := SQLERRM;
  END;
  o4 := COALESCE(e4 IS NULL AND nid4 IS NOT NULL
                 AND (SELECT type_code FROM core.feature_class WHERE feature_id = nid4 AND is_primary) = 'BND.9250000'
                 AND (SELECT round(ST_Length(pg_temp.m(g.geom))) FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id WHERE fg.feature_id = nid4) = 20
                 AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = nid4 AND to_feature = f1 AND rel_type = 'split_from'), false);
  -- (5)
  v1 := pg_temp.ver(f1);
  v2 := pg_temp.gver(gc);
  BEGIN
    PERFORM set_config('fgis.user', 'smoke.editor', true);
    SET LOCAL ROLE fgis_app;
    nid5 := edit.shape_split(f1, v1, jsonb_build_array(jsonb_build_object('geomId', gc, 'version', v2, 'parts', jsonb_build_array(1))));
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
    RESET ROLE;
  EXCEPTION WHEN OTHERS THEN
    RESET ROLE;
    e5 := SQLERRM;
  END;
  o5 := COALESCE(e5 IS NULL AND EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = nid5 AND geom_id = gc)
                 AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = f1 AND geom_id = gc)
                 AND EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = f1 AND geom_id = ga), false);
  -- (6)
  INSERT INTO core.feature (name) VALUES ('冒煙操作交通甲') RETURNING id INTO w1;
  INSERT INTO core.feature (name) VALUES ('冒煙操作交通乙') RETURNING id INTO w2;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (w1, 'TRN.9420600', true), (w2, 'TRN.9420600', true);
  gw1 := pg_temp.addline(w1, 'LINESTRING(152800 2452010, 152820 2452010)');
  gw2 := pg_temp.addline(w2, 'LINESTRING(152820 2452010, 152840 2452010)');
  e6 := pg_temp.app(format($q$SELECT edit.shape_join(%s, %s, %s, %s, %s, %s, pg_temp.w(ST_GeomFromText('LINESTRING(152800 2452010,152820 2452010,152840 2452010)', 3826)), %s, %s)$q$,
                           w1, gw1, pg_temp.gver(gw1), w2, gw2, pg_temp.gver(gw2), pg_temp.ver(w1), pg_temp.ver(w2)));
  o6 := COALESCE(CASE WHEN to_regclass('core.route_member') IS NULL THEN e6 IS NULL AND (SELECT status FROM core.feature WHERE id = w2) = 'merged'
                      ELSE e6 LIKE '%還沒改走通用編輯%' END, false);
  -- (7)
  uf := pg_temp.app_ins(format(P, '冒煙操作管線', 'UTL', 'surface', 'POLYGON((152480 2452000,152500 2452000,152500 2452020,152480 2452020,152480 2452000))'));
  SELECT geom_id INTO gu FROM core.feature_geom WHERE feature_id = uf;
  e7 := CASE WHEN uf IS NULL THEN '（建管線失敗：' || current_setting('t.err', true) || '）'
             ELSE pg_temp.app(format('SELECT edit.shape_merge_area(%s, %s, %s, %s, %s, %s)', f1, ga, pg_temp.ver(f1), uf, gu, pg_temp.ver(uf))) END;
  o7 := COALESCE(e7 LIKE '%同一個主要分類%', false);
  -- (8)
  e8 := pg_temp.app(format('SELECT edit.shape_collect(%s, %s, %s, %s, %s, %s)', f1, ga, pg_temp.ver(f1), f6, gd, pg_temp.ver(f6)));
  o8 := COALESCE(e8 LIKE '%相接的要用「合併面」%', false);
  -- (9)
  e9 := pg_temp.app(format($q$SELECT edit.shape_join(%s, %s, %s, %s, %s, %s, pg_temp.w(ST_GeomFromText('LINESTRING(152500 2452050,152520 2452050)', 3826)), %s, %s)$q$,
                           f1, gl1, pg_temp.gver(gl1), f7, g7, pg_temp.gver(g7), pg_temp.ver(f1), pg_temp.ver(f7)));
  o9 := COALESCE(e9 LIKE '%沒有接在一起%', false);
  r := concat_ws('', left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1),
                 left(COALESCE(o4::text, 'n'), 1), left(COALESCE(o5::text, 'n'), 1), left(COALESCE(o6::text, 'n'), 1),
                 left(COALESCE(o7::text, 'n'), 1), left(COALESCE(o8::text, 'n'), 1), left(COALESCE(o9::text, 'n'), 1));
  INSERT INTO t_result VALUES (236, '通用的形狀操作：合併面、接合、併成多塊（搬成另一個形狀）、截斷、拆開；擋沒搬過來的、不同主要分類、相接的、沒接上的',
    COALESCE(o1 AND o2 AND o3 AND o4 AND o5 AND o6 AND o7 AND o8 AND o9, false),
    format('[%s] 合併面：%s／接合：%s／併成多塊：%s／截斷：%s／拆開：%s／交通：%s／管線：%s／相接：%s／沒接上：%s',
           r, COALESCE(e1, 'OK'), COALESCE(e2, 'OK'), COALESCE(e3, 'OK'), COALESCE(e4, 'OK'), COALESCE(e5, 'OK'),
           left(COALESCE(e6, 'OK'), 30), left(COALESCE(e7, '（沒擋）'), 40), left(COALESCE(e8, '（沒擋）'), 30), left(COALESCE(e9, '（沒擋）'), 30)));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (236, '通用的形狀操作', false, SQLERRM);
END $$;

-- 237. 建物改走通用編輯（0079，全面整合 U5a；決策紀錄第 34 條）：海上的測試建物
--      (1) generic_ready 打開建物；用 edit.feature 新增建物（帶第一個建物面），形狀的圖層是 building
--      (2) 同一棟再加一個建物面（不相接）可以：pub.building_part 兩列、pub.building 一列（MultiPolygon、兩塊）；圖磚有內容
--      (3) 合併面（相接的另一棟）：dissolve 進第一個面、另一棟改為已合併；併成多塊（不相接的另一棟）：搬成第三個建物面
--      (4) 主分類是建物、沒有建物面 → 擋（至少一個）
--      (5) 圖層連動：預設建物↔水系；後台可以關掉、打開（記下是誰）；同一個圖層、不能設定的圖層擋；後台列出可以設定的圖層；
--          編輯頁的選單帶 layerLinks
--      (6) 權限：後端不能直接改連動表；Martin、GeoServer 不能執行設定；Martin、GeoServer 讀得到 pub.building_part
--      (7) 實際資料：以 id 查 pub.building 與一張 z16 圖磚的時間（只列出，不判定）
DO $$
DECLARE a bigint; b bigint; c bigint; x bigint; ga bigint; gb bigint; gc bigint; g2 bigint; rid bigint; bt text; rb record; n_part int; tl bytea; tl2 bytea;
        tx int; ty int; p4 geometry; t0 timestamptz; ms_id numeric; ms_tile numeric;
        e2 text; e3 text; e4 text; e5 text; e_same text; e_bad text; e_off text; e_on text; links jsonb; adm jsonb;
        o1 boolean; o2 boolean; o3 boolean; o4 boolean; o5 boolean; o6 boolean; r text;
        P constant text := $p$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES (%L, %L, 'footprint', pg_temp.w(ST_GeomFromText(%L, 3826)))$p$;
BEGIN
  IF to_regclass('pub.building_part') IS NULL THEN
    INSERT INTO t_result VALUES (237, '建物改走通用編輯', NULL, '0079 還沒套用');
    RETURN;
  END IF;
  SELECT code INTO bt FROM core.feature_type
  WHERE code LIKE 'STR.BLD.%' AND code <> 'STR.BLD.SHED' AND state = 'active' ORDER BY sort_order, code LIMIT 1;
  -- (1)
  a := pg_temp.app_ins(format(P, '冒煙通用建物甲', bt, 'POLYGON((153000 2453000,153020 2453000,153020 2453020,153000 2453020,153000 2453000))'));
  IF a IS NULL THEN
    INSERT INTO t_result VALUES (237, '建物改走通用編輯', false, format('新增建物（%s）失敗：%s', bt, current_setting('t.err', true)));
    RETURN;
  END IF;
  SELECT geom_id INTO ga FROM core.feature_geom WHERE feature_id = a AND role = 'footprint';
  o1 := COALESCE(edit.generic_ready('STR', false) AND (SELECT generic FROM edit.feature WHERE id = a)
                 AND (SELECT bool_and(s.layer = 'building' AND s.dim = 'area') FROM edit.shape s WHERE s.feature_id = a), false);
  -- (2)
  g2 := pg_temp.app_ins(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'footprint', pg_temp.w(ST_GeomFromText('POLYGON((153100 2453000,153120 2453000,153120 2453020,153100 2453020,153100 2453000))', 3826)))$q$,
                               a, pg_temp.ver(a)));
  e2 := NULLIF(current_setting('t.err', true), '');
  SELECT count(*) INTO n_part FROM pub.building_part WHERE id = a;
  SELECT count(*) AS n, min(GeometryType(geom)) AS gt, min(ST_NumGeometries(geom)) AS ng, round(min(ST_Area(pg_temp.m(geom)))) AS ar
  INTO rb FROM pub.building WHERE id = a;
  p4 := ST_Transform(ST_SetSRID(ST_MakePoint(153010, 2453010), 3826), 4326);
  tx := floor((ST_X(p4) + 180) / 360 * 2 ^ 17);
  ty := floor((1 - ln(tan(radians(ST_Y(p4))) + 1 / cos(radians(ST_Y(p4)))) / pi()) / 2 * 2 ^ 17);
  tl := pub.tile_building(17, tx, ty);
  o2 := COALESCE(g2 IS NOT NULL AND n_part = 2 AND rb.n = 1 AND rb.gt = 'MULTIPOLYGON' AND rb.ng = 2 AND rb.ar = 800 AND length(tl) > 0, false);
  -- (3)
  b := pg_temp.app_ins(format(P, '冒煙通用建物乙', bt, 'POLYGON((153020 2453000,153040 2453000,153040 2453020,153020 2453020,153020 2453000))'));
  c := pg_temp.app_ins(format(P, '冒煙通用建物丙', bt, 'POLYGON((153200 2453000,153220 2453000,153220 2453020,153200 2453020,153200 2453000))'));
  SELECT geom_id INTO gb FROM core.feature_geom WHERE feature_id = b AND role = 'footprint';
  SELECT geom_id INTO gc FROM core.feature_geom WHERE feature_id = c AND role = 'footprint';
  e3 := pg_temp.app(format('SELECT edit.shape_merge_area(%s, %s, %s, %s, %s, %s)', a, ga, pg_temp.ver(a), b, gb, pg_temp.ver(b)));
  e4 := pg_temp.app(format('SELECT edit.shape_collect(%s, %s, %s, %s, %s, %s)', a, ga, pg_temp.ver(a), c, gc, pg_temp.ver(c)));
  o3 := COALESCE(e3 IS NULL AND e4 IS NULL AND (SELECT round(ST_Area(pg_temp.m(geom))) FROM core.geom WHERE id = ga) = 800
                 AND (SELECT count(*) FROM core.feature_geom WHERE feature_id = a AND role = 'footprint') = 3
                 AND (SELECT status FROM core.feature WHERE id = b) = 'merged' AND (SELECT status FROM core.feature WHERE id = c) = 'merged'
                 AND (SELECT ST_NumGeometries(geom) FROM pub.building WHERE id = a) = 3, false);
  -- (4)
  BEGIN
    INSERT INTO core.feature (name) VALUES ('冒煙沒有建物面') RETURNING id INTO x;
    INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (x, bt, true);
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
  EXCEPTION WHEN OTHERS THEN e5 := SQLERRM; END;
  o4 := COALESCE(e5 LIKE '%至少要有一個建物面%', false);
  -- (5)
  PERFORM pg_temp.app($q$SELECT admin.save_map_layer('smoke_nm', '冒煙界線二', true)$q$);
  links := edit.layer_links();
  adm := admin.layer_links();
  e_same := pg_temp.app($q$SELECT admin.set_layer_link('building', 'building', true)$q$);
  e_bad := pg_temp.app($q$SELECT admin.set_layer_link('smoke_none', 'building', true)$q$);
  e_off := pg_temp.app($q$SELECT admin.set_layer_link('water', 'building', false)$q$);
  o5 := links @> '[["building", "water"]]' AND NOT edit.layer_links() @> '[["building", "water"]]';
  e_on := pg_temp.app($q$SELECT admin.set_layer_link('smoke_nm', 'building', true)$q$);
  o5 := COALESCE(o5 AND e_same LIKE '%兩個不同的圖層%' AND e_bad LIKE '%可以設定連動%' AND e_off IS NULL AND e_on IS NULL
                 AND edit.layer_links() @> '[["building", "smoke_nm"]]'
                 AND (SELECT updated_by FROM core.layer_link WHERE layer_a = 'building' AND layer_b = 'smoke_nm') = 'smoke.editor'
                 AND (adm -> 'layers') @> '[{"code": "building"}, {"code": "water"}, {"code": "landmark_area"}, {"code": "smoke_nm"}]'
                 AND NOT (adm -> 'layers') @> '[{"code": "landmark_point"}]'
                 AND edit.options() -> 'layerLinks' = edit.layer_links(), false);
  -- (6)
  o6 := COALESCE(NOT has_table_privilege('fgis_app', 'core.layer_link', 'SELECT,INSERT,UPDATE,DELETE')
                 AND NOT has_function_privilege('martin_ro', 'admin.set_layer_link(text,text,boolean)', 'EXECUTE')
                 AND NOT has_function_privilege('geoserver_rw', 'admin.set_layer_link(text,text,boolean)', 'EXECUTE')
                 AND NOT has_function_privilege('martin_ro', 'admin.layer_links()', 'EXECUTE')
                 AND has_function_privilege('fgis_app', 'edit.layer_links()', 'EXECUTE')
                 AND has_function_privilege('fgis_app', 'admin.set_layer_link(text,text,boolean)', 'EXECUTE')
                 AND has_table_privilege('martin_ro', 'pub.building_part', 'SELECT')
                 AND has_table_privilege('geoserver_rw', 'pub.building_part', 'SELECT'), false);
  -- (7)
  SELECT fg.feature_id INTO rid FROM core.feature_geom fg
  JOIN core.feature_class pc ON pc.feature_id = fg.feature_id AND pc.is_primary AND pc.type_code LIKE 'STR.BLD.%'
  WHERE fg.role = 'footprint' AND fg.feature_id < a ORDER BY fg.feature_id LIMIT 1;
  IF rid IS NOT NULL THEN
    t0 := clock_timestamp();
    PERFORM * FROM pub.building WHERE id = rid;
    ms_id := round((extract(epoch FROM clock_timestamp() - t0) * 1000)::numeric, 1);
    p4 := ST_Transform(ST_PointOnSurface((SELECT g.geom FROM core.geom g WHERE g.id = core.building_footprint(rid))), 4326);
    tx := floor((ST_X(p4) + 180) / 360 * 2 ^ 16);
    ty := floor((1 - ln(tan(radians(ST_Y(p4))) + 1 / cos(radians(ST_Y(p4)))) / pi()) / 2 * 2 ^ 16);
    t0 := clock_timestamp();
    tl2 := pub.tile_building(16, tx, ty);
    ms_tile := round((extract(epoch FROM clock_timestamp() - t0) * 1000)::numeric, 1);
  END IF;
  r := concat_ws('', left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1),
                 left(COALESCE(o4::text, 'n'), 1), left(COALESCE(o5::text, 'n'), 1), left(COALESCE(o6::text, 'n'), 1));
  INSERT INTO t_result VALUES (237, '建物改走通用編輯：新增、一棟好幾個建物面（地圖上一列 Multi）、合併面與併成多塊、至少一個建物面；圖層連動的設定與權限',
    COALESCE(o1 AND o2 AND o3 AND o4 AND o5 AND o6, false),
    -- 結果只印說明的前 90 個字：實際資料的時間放前面
    format('[%s] 實際資料 #%s：id 查 %s ms、z16 圖磚 %s ms（%s bytes）；分類 %s；第二個面：%s；建物面 %s 列→建物 %s 列（%s、%s 塊、%s m²）、圖磚 %s bytes；'
           '合併面：%s／併成多塊：%s；沒有建物面：%s；連動 %s → %s；同圖層：%s／不能設定：%s／關掉：%s／打開：%s',
           r, rid, ms_id, ms_tile, length(tl2), bt, COALESCE(e2, 'OK'), n_part, rb.n, rb.gt, rb.ng, rb.ar, length(tl), COALESCE(e3, 'OK'), COALESCE(e4, 'OK'),
           left(COALESCE(e5, '（沒擋）'), 30), links, edit.layer_links(), left(COALESCE(e_same, '（沒擋）'), 20), left(COALESCE(e_bad, '（沒擋）'), 20),
           COALESCE(e_off, 'OK'), COALESCE(e_on, 'OK')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (237, '建物改走通用編輯', false, SQLERRM);
END $$;

-- 238. 形狀變動判定加上頂點數（0081；決策紀錄第 34 條 U5b 部署的實測發現）：
--      (1) 函式：直邊上加一個頂點、刪掉它都算變動（面、線）；同一個、經緯度往返、面換起點不算
--      (2) 實際存檔：海上的測試建物，在直邊上加頂點 → 形狀版本 +1、頂點數 +1；再刪掉 → 版本 +1、頂點數回原本；
--          原封不動經 GeoJSON（經緯度、小數 9 位）送回 → 版本不變
DO $$
DECLARE p0 geometry := ST_GeomFromText('POLYGON((0 0, 10 0, 10 10, 0 10, 0 0))', 3826);
  p_add geometry := ST_GeomFromText('POLYGON((0 0, 5 0, 10 0, 10 10, 0 10, 0 0))', 3826);
  p_rot geometry := ST_GeomFromText('POLYGON((10 0, 10 10, 0 10, 0 0, 10 0))', 3826);
  l0 geometry := ST_GeomFromText('LINESTRING(0 0, 10 0, 20 5)', 3826);
  l_add geometry := ST_GeomFromText('LINESTRING(0 0, 5 0, 10 0, 20 5)', 3826);
  f_add boolean; f_del boolean; f_line boolean; f_same boolean; f_trip boolean; f_rot boolean; o1 boolean; o2 boolean;
  bt text; a bigint; g bigint; v0 int; v1 int; v2 int; v3 int; n0 int; n1 int; n2 int; e1 text; e2 text; e3 text;
BEGIN
  IF pg_get_functiondef('edit.geom_moved(geometry, geometry)'::regprocedure) NOT LIKE '%ST_NPoints%' THEN
    INSERT INTO t_result VALUES (238, '形狀變動判定加上頂點數', NULL, '0081 還沒套用');
    RETURN;
  END IF;
  -- (1)
  f_add := edit.geom_moved(p0, p_add);
  f_del := edit.geom_moved(p_add, p0);
  f_line := edit.geom_moved(l0, l_add);
  f_same := edit.geom_moved(p0, p0);
  -- 經緯度往返要在臺灣的坐標上（平移到海上），原點附近轉 4326 會超出 TM2 的範圍
  f_trip := edit.geom_moved(ST_Translate(p0, 153000, 2453000),
                            ST_SetSRID(ST_GeomFromGeoJSON(ST_AsGeoJSON(ST_Transform(ST_Translate(p0, 153000, 2453000), 4326), 9)), 4326));
  f_rot := edit.geom_moved(p0, p_rot);
  o1 := COALESCE(f_add AND f_del AND f_line AND NOT f_same AND NOT f_trip AND NOT f_rot, false);
  -- (2)
  SELECT code INTO bt FROM core.feature_type
  WHERE code LIKE 'STR.BLD.%' AND code <> 'STR.BLD.SHED' AND state = 'active' ORDER BY sort_order, code LIMIT 1;
  a := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙加點建物', %L, 'footprint',
         pg_temp.w(ST_GeomFromText('POLYGON((153300 2453000,153320 2453000,153320 2453020,153300 2453020,153300 2453000))', 3826)))$q$, bt));
  IF a IS NULL THEN
    INSERT INTO t_result VALUES (238, '形狀變動判定加上頂點數', false, format('新增測試建物（%s）失敗：%s', bt, current_setting('t.err', true)));
    RETURN;
  END IF;
  SELECT geom_id INTO g FROM core.feature_geom WHERE feature_id = a AND role = 'footprint';
  v0 := pg_temp.gver(g);
  SELECT ST_NPoints(geom) INTO n0 FROM core.geom WHERE id = g;
  e1 := pg_temp.app(format($q$UPDATE edit.shape SET base_version = %s,
          geom = pg_temp.w(ST_GeomFromText('MULTIPOLYGON(((153300 2453000,153310 2453000,153320 2453000,153320 2453020,153300 2453020,153300 2453000)))', 3826))
          WHERE id = %s AND feature_id = %s$q$, v0, g, a));
  v1 := pg_temp.gver(g);
  SELECT ST_NPoints(geom) INTO n1 FROM core.geom WHERE id = g;
  e2 := pg_temp.app(format($q$UPDATE edit.shape SET base_version = %s,
          geom = pg_temp.w(ST_GeomFromText('MULTIPOLYGON(((153300 2453000,153320 2453000,153320 2453020,153300 2453020,153300 2453000)))', 3826))
          WHERE id = %s AND feature_id = %s$q$, v1, g, a));
  v2 := pg_temp.gver(g);
  SELECT ST_NPoints(geom) INTO n2 FROM core.geom WHERE id = g;
  e3 := pg_temp.app(format($q$UPDATE edit.shape SET base_version = %s,
          geom = ST_SetSRID(ST_Force2D(ST_GeomFromGeoJSON(ST_AsGeoJSON(geom, 9))), 4326)   -- 同後端 GEOM_IN
          WHERE id = %s AND feature_id = %s$q$, v2, g, a));
  v3 := pg_temp.gver(g);
  o2 := COALESCE(e1 IS NULL AND e2 IS NULL AND e3 IS NULL AND v1 = v0 + 1 AND n1 = n0 + 1 AND v2 = v1 + 1 AND n2 = n0 AND v3 = v2, false);
  INSERT INTO t_result VALUES (238, '形狀變動判定加上頂點數：直邊上加點、刪點算修改並存檔；原封不動經緯度往返、面換起點不算',
    o1 AND o2,
    format('函式：加點 %s、刪點 %s、線加點 %s、同一個 %s、往返 %s、換起點 %s；存檔：加點 %s（版本 %s→%s、頂點 %s→%s）、刪點 %s（版本 →%s、頂點 →%s）、往返 %s（版本 →%s）',
      f_add, f_del, f_line, f_same, f_trip, f_rot, COALESCE(e1, 'OK'), v0, v1, n0, n1, COALESCE(e2, 'OK'), v2, n2, COALESCE(e3, 'OK'), v3));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (238, '形狀變動判定加上頂點數', false, SQLERRM);
END $$;

-- 239. 地標改走通用編輯（0082，全面整合 U6a；決策紀錄第 34 條「U6 開工前的決定」）：海上的測試地標與建物
--      (1) generic_ready 打開地標；選單的 layerTypes 有地標的分類（圖層 landmark_point）
--      (2) 用 edit.feature 新增地標（主點）同時坐落於甲棟：關係已確認、edit.feature 與舊的 edit.landmark 都看得到、地圖上有
--      (3) 改成坐落於乙棟（甲棟那筆結束）、再解除（沒有有效的坐落於）；每次版本號 +1
--      (4) 坐落於與區塊只能擇一：坐落於中的加區塊擋；有區塊的設坐落於擋；新增時同時帶區塊與坐落於擋
--      (5) 坐落於的對象要是使用中的建物（地標擋）；建物不能坐落於建物
--      (6) 存檔即確認自動配對的坐落於（auto → confirmed、版本號 +1）
--      (7) 角色數量：主點最多 1（第二個擋）；區塊不限（第二個可以）
--      (8) 全部一起歇業經由 edit.feature：父、子都歇業、補結束日期、父的坐落於結束
--      (9) 刪除（改成結束的狀態）：歇業、坐落於結束
DO $$
DECLARE bt text; b1 bigint; b2 bigint; l bigint; l2 bigint; l3 bigint; l4 bigint; v0 int; v1 int; v2 int; r text;
        e3a text; e3b text; e4a text; e4b text; e4c text; e5a text; e5b text; e6 text; e7a text; e7b text; e8 text; e9 text;
        rv0 text; rv1 text; old_mode text; old_bid bigint;
        o1 boolean; o2 boolean; o3 boolean; o4 boolean; o5 boolean; o6 boolean; o7 boolean; o8 boolean; o9 boolean;
        B constant text := $p$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES (%L, %L, 'footprint', %s)$p$;
        T constant text := 'LMK.EDU.SCHOOL';   -- 主點、區塊都允許的分類（第 175 項）
BEGIN
  IF to_regprocedure('edit.set_located_in(bigint,bigint)') IS NULL THEN
    INSERT INTO t_result VALUES (239, '地標改走通用編輯', NULL, '0082 還沒套用');
    RETURN;
  END IF;
  SELECT code INTO bt FROM core.feature_type
  WHERE code LIKE 'STR.BLD.%' AND code <> 'STR.BLD.SHED' AND state = 'active' ORDER BY sort_order, code LIMIT 1;
  b1 := pg_temp.app_ins(format(B, '冒煙坐落甲棟', bt, pg_temp.box(153610, 2453010, 10)));
  b2 := pg_temp.app_ins(format(B, '冒煙坐落乙棟', bt, pg_temp.box(153710, 2453010, 10)));
  IF b1 IS NULL OR b2 IS NULL THEN
    INSERT INTO t_result VALUES (239, '地標改走通用編輯', false, '新增測試建物失敗：' || current_setting('t.err', true));
    RETURN;
  END IF;
  -- (1)
  o1 := COALESCE(edit.generic_ready('LMK', false)
                 AND EXISTS (SELECT 1 FROM jsonb_array_elements(edit.options() -> 'layerTypes') x
                             WHERE x ->> 'code' = T AND x ->> 'layer' = 'landmark_point' AND (x -> 'roles') ? 'site'), false);
  -- (2)
  l := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom, located_in) VALUES ('冒煙通用地標', %L, 'anchor', %s, %s)$q$,
                              T, pg_temp.pt(153610, 2453010), b1));
  IF l IS NULL THEN
    INSERT INTO t_result VALUES (239, '地標改走通用編輯', false, '新增地標失敗：' || current_setting('t.err', true));
    RETURN;
  END IF;
  -- 舊的 edit.landmark（編輯頁 U6b 以前用的）也看得到；0083 拿掉之後不驗這一點
  IF to_regclass('edit.landmark') IS NOT NULL THEN
    EXECUTE format('SELECT link_mode, building_id FROM edit.landmark WHERE id = %s', l) INTO old_mode, old_bid;
  ELSE
    old_mode := 'located_in';
    old_bid := b1;
  END IF;
  o2 := COALESCE((SELECT generic AND located_in = b1 AND located_review = 'confirmed' FROM edit.feature WHERE id = l)
                 AND old_mode = 'located_in' AND old_bid = b1
                 AND EXISTS (SELECT 1 FROM pub.landmark_point WHERE id = l), false);
  -- (3)
  v0 := pg_temp.ver(l);
  e3a := pg_temp.app(format('UPDATE edit.feature SET located_in = %s, base_version = %s WHERE id = %s', b2, v0, l));
  v1 := pg_temp.ver(l);
  o3 := COALESCE(e3a IS NULL AND v1 = v0 + 1 AND (SELECT located_in FROM edit.feature WHERE id = l) = b2
                 AND EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = l AND to_feature = b1 AND rel_type = 'located_in' AND valid_to IS NOT NULL),
                 false);
  e3b := pg_temp.app(format('UPDATE edit.feature SET located_in = NULL, base_version = %s WHERE id = %s', v1, l));
  v2 := pg_temp.ver(l);
  o3 := COALESCE(o3 AND e3b IS NULL AND v2 = v1 + 1 AND (SELECT located_in FROM edit.feature WHERE id = l) IS NULL
                 AND NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = l AND rel_type = 'located_in' AND valid_to IS NULL), false);
  -- (4) 先坐落於甲棟，再加區塊
  PERFORM pg_temp.app(format('UPDATE edit.feature SET located_in = %s, base_version = %s WHERE id = %s', b1, pg_temp.ver(l), l));
  e4a := pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'site', %s)$q$,
                            l, pg_temp.ver(l), pg_temp.box(153610, 2453060, 15)));
  l2 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙通用區塊地標', %L, 'site', %s)$q$,
                               T, pg_temp.box(153610, 2453120, 15)));
  e4b := pg_temp.app(format('UPDATE edit.feature SET located_in = %s, base_version = %s WHERE id = %s', b1, pg_temp.ver(l2), l2));
  e4c := pg_temp.app(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom, located_in) VALUES ('冒煙兩者都要', %L, 'site', %s, %s)$q$,
                            T, pg_temp.box(153610, 2453180, 15), b1));
  o4 := COALESCE(e4a LIKE '%只能擇一%' AND e4b LIKE '%只能擇一%' AND e4c LIKE '%只能擇一%' AND l2 IS NOT NULL
                 AND NOT EXISTS (SELECT 1 FROM core.feature_geom WHERE feature_id = l AND role = 'site'), false);
  -- (5)
  e5a := pg_temp.app(format('UPDATE edit.feature SET located_in = %s, base_version = %s WHERE id = %s', l2, pg_temp.ver(l), l));
  e5b := pg_temp.app(format('UPDATE edit.feature SET located_in = %s, base_version = %s WHERE id = %s', b2, pg_temp.ver(b1), b1));
  o5 := COALESCE(e5a LIKE '%請指定使用中的建物%' AND e5b LIKE '%建物不能坐落於建物%', false);
  -- (6) 自動配對（匯入時建的，待確認）→ 存檔即確認
  l3 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙自動配對地標', %L, 'anchor', %s)$q$,
                               T, pg_temp.pt(153710, 2453010)));
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type, valid_from, review_status) VALUES (l3, b2, 'located_in', core.today_tw(), 'auto');
  rv0 := (SELECT located_review FROM edit.feature WHERE id = l3);
  v0 := pg_temp.ver(l3);
  e6 := pg_temp.app(format('UPDATE edit.feature SET base_version = %s WHERE id = %s', v0, l3));
  rv1 := (SELECT located_review FROM edit.feature WHERE id = l3);
  o6 := COALESCE(e6 IS NULL AND rv0 = 'auto' AND rv1 = 'confirmed' AND pg_temp.ver(l3) = v0 + 1, false);
  -- (7)
  e7a := pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'anchor', %s)$q$,
                            l, pg_temp.ver(l), pg_temp.pt(153612, 2453012)));
  e7b := pg_temp.app(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'site', %s)$q$,
                            l2, pg_temp.ver(l2), pg_temp.box(153660, 2453120, 10)));
  o7 := COALESCE(e7a LIKE '%最多只能有 1 個%' AND e7b IS NULL
                 AND (SELECT count(*) FROM core.feature_geom WHERE feature_id = l2 AND role = 'site') = 2, false);
  -- (8) 甲棟的地標 l3（坐落於乙棟）底下收一個子地標 l4，全部一起歇業
  l4 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙一起歇業的子地標', %L, 'anchor', %s)$q$,
                               T, pg_temp.pt(153715, 2453015)));
  PERFORM pg_temp.app(format('SELECT edit.set_group(%s, %s, true, %s, %s)', l4, l3, l4, pg_temp.ver(l4)));
  e8 := pg_temp.app(format('SELECT edit.close_with_parts(%s, %s, ARRAY[%s]::bigint[])', l3, pg_temp.ver(l3), l4));
  o8 := COALESCE(e8 IS NULL
                 AND (SELECT status FROM core.feature WHERE id = l3) = 'inactive' AND (SELECT status FROM core.feature WHERE id = l4) = 'inactive'
                 AND (SELECT exist_to FROM core.feature WHERE id = l4) = core.today_tw()
                 AND NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = l3 AND rel_type = 'located_in' AND valid_to IS NULL), false);
  -- (9) l 坐落於甲棟
  e9 := pg_temp.app(format('UPDATE edit.feature SET status = end_status, base_version = %s WHERE id = %s', pg_temp.ver(l), l));
  o9 := COALESCE(e9 IS NULL AND (SELECT status FROM core.feature WHERE id = l) = 'inactive'
                 AND NOT EXISTS (SELECT 1 FROM core.feature_relation WHERE from_feature = l AND rel_type = 'located_in' AND valid_to IS NULL), false);
  r := concat_ws('', left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1),
                 left(COALESCE(o4::text, 'n'), 1), left(COALESCE(o5::text, 'n'), 1), left(COALESCE(o6::text, 'n'), 1),
                 left(COALESCE(o7::text, 'n'), 1), left(COALESCE(o8::text, 'n'), 1), left(COALESCE(o9::text, 'n'), 1));
  INSERT INTO t_result VALUES (239, '地標改走通用編輯：新增時坐落於、換一棟與解除、坐落於與區塊擇一、對象要是建物、存檔確認、主點最多 1、全部一起歇業、刪除',
    COALESCE(o1 AND o2 AND o3 AND o4 AND o5 AND o6 AND o7 AND o8 AND o9, false),
    format('[%s] 換一棟：%s／解除：%s；擇一 坐落後加區塊：%s／區塊後坐落：%s／新增兩者：%s；對象 地標：%s／建物：%s；確認 %s → %s（%s）；'
           '第二個主點：%s／第二個區塊：%s；一起歇業：%s；刪除：%s',
           r, COALESCE(e3a, 'OK'), COALESCE(e3b, 'OK'), left(COALESCE(e4a, '（沒擋）'), 20), left(COALESCE(e4b, '（沒擋）'), 20), left(COALESCE(e4c, '（沒擋）'), 20),
           left(COALESCE(e5a, '（沒擋）'), 20), left(COALESCE(e5b, '（沒擋）'), 20), rv0, rv1, COALESCE(e6, 'OK'),
           left(COALESCE(e7a, '（沒擋）'), 20), COALESCE(e7b, 'OK'), COALESCE(e8, 'OK'), COALESCE(e9, 'OK')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (239, '地標改走通用編輯', false, SQLERRM);
END $$;

-- 240. 地標、區塊的舊路徑拿掉（0083，全面整合 U6b；決策紀錄第 34 條）：海上的測試地標
--      (1) 選單的 layerTypes 帶 roleLayers：地標的主點畫在 landmark_point、區塊在 landmark_area；建物的建物面在 building
--      (2) 建物↔地標範圍預設連動（edit.layer_links；後台可以關掉）
--      (3) 坐落於指到不是建物的圖徵（地標）：訊息不把它叫做建物（U6a 部署實測「建物 724635 不存在」）
--      舊路徑都不在了由第 175 項驗
DO $$
DECLARE o jsonb; rl jsonb; rb jsonb; l1 bigint; l2 bigint; e text; o1 boolean; o2 boolean; o3 boolean;
BEGIN
  IF to_regclass('edit.landmark') IS NOT NULL THEN
    INSERT INTO t_result VALUES (240, '地標、區塊的舊路徑拿掉', NULL, '0083 還沒套用');
    RETURN;
  END IF;
  SET LOCAL ROLE fgis_app;
  o := edit.options();
  RESET ROLE;
  SELECT x -> 'roleLayers' INTO rl FROM jsonb_array_elements(o -> 'layerTypes') x WHERE x ->> 'code' = 'LMK.EDU.SCHOOL';
  SELECT x -> 'roleLayers' INTO rb FROM jsonb_array_elements(o -> 'layerTypes') x WHERE x ->> 'code' = 'STR.BLD';
  o1 := COALESCE(rl ->> 'anchor' = 'landmark_point' AND rl ->> 'site' = 'landmark_area' AND rb ->> 'footprint' = 'building', false);
  o2 := COALESCE((o -> 'layerLinks') @> '[["building", "landmark_area"]]'::jsonb, false);
  l1 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙舊路徑甲', 'LMK.EDU.SCHOOL', 'anchor', %s)$q$,
                               pg_temp.pt(153900, 2453010)));
  l2 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙舊路徑乙', 'LMK.EDU.SCHOOL', 'anchor', %s)$q$,
                               pg_temp.pt(153910, 2453010)));
  e := CASE WHEN l1 IS NULL OR l2 IS NULL THEN '新增失敗：' || current_setting('t.err', true)
            ELSE pg_temp.app(format($q$UPDATE edit.feature SET located_in = %s, base_version = %s WHERE id = %s$q$, l2, pg_temp.ver(l1), l1)) END;
  o3 := COALESCE(e LIKE '%#' || l2 || ' 不是建物%' AND e NOT LIKE '%建物 ' || l2 || '%', false);
  INSERT INTO t_result VALUES (240, '地標、區塊的舊路徑拿掉：選單帶各角色的編輯圖層、建物↔地標範圍預設連動、坐落於訊息不把地標叫建物',
    o1 AND o2 AND o3,
    format('[%s%s%s] 地標 %s、建物 %s／連動 %s／坐落於地標：%s', left(o1::text, 1), left(o2::text, 1), left(o3::text, 1),
           COALESCE(rl::text, '（沒有）'), COALESCE(rb ->> 'footprint', '（沒有）'), o -> 'layerLinks', COALESCE(e, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (240, '地標、區塊的舊路徑拿掉', false, SQLERRM);
END $$;

-- 241. 房屋型態留下的函式拿掉（0084，全面整合 U7；決策紀錄第 34 條）：core.house_type_class、core.building_type_class 都不在了
--      （0080 拿掉 edit.building 後沒人呼叫；建物只能選建物底下的分類改由第 203 項的 main_change_ok 驗）。
--      還在而且 0084 沒登記＝還沒套用（無法驗證）；試跑（--pre）時 0084 不會登記，但函式已經拿掉，照樣驗得到
INSERT INTO t_result
SELECT 241, '房屋型態留下的函式拿掉',
       CASE WHEN count(*) FILTER (WHERE bad) = 0 THEN true
            WHEN NOT EXISTS (SELECT 1 FROM public.schema_migrations WHERE version LIKE '0084%') THEN NULL
            ELSE false END,
       CASE WHEN count(*) FILTER (WHERE bad) = 0 THEN '全部拿掉了'
            WHEN NOT EXISTS (SELECT 1 FROM public.schema_migrations WHERE version LIKE '0084%') THEN '0084 還沒套用'
            ELSE '還在：' || string_agg(f, '、') FILTER (WHERE bad) END
FROM (SELECT f, to_regprocedure(f) IS NOT NULL AS bad FROM unnest(ARRAY['core.house_type_class(text)', 'core.building_type_class(text)']) f) x;

-- 242. 交通的編輯 T1（0085，開發期程第 9 項；決策紀錄第 36 條）：海上的測試道路
--      (1) 交通打開通用編輯：generic_ready、選單的 layerTypes 有交通的分類（圖層 transport、中心線畫在 transport）
--      (2) 用 edit.feature 新增道路（帶第一條中心線），用 edit.shape 再加一條中心線、一塊道路面——同一角色可以好幾個（照水系）
--      (3) 單線勾選（23-3）：把第二條中心線標成單線（只改標記、形狀不動）→ 單線的 view 有它（不是縮小時的線）；面不能標單線
--      (4) 結束：道路是已消失、補結束日期
DO $$
DECLARE o jsonb; t jsonb; f bigint; g2 bigint; gs bigint; n_cl int; n_sf int; e_single text; e_sf text; e_del text; st text; ex date;
        in_single boolean; o1 boolean; o2 boolean; o3 boolean; o4 boolean;
BEGIN
  IF to_regclass('core.route_member') IS NOT NULL THEN
    INSERT INTO t_result VALUES (242, '交通的編輯', NULL, '0085 還沒套用');
    RETURN;
  END IF;
  -- (1)
  o := edit.options();
  SELECT x INTO t FROM jsonb_array_elements(COALESCE(o -> 'layerTypes', '[]')) x WHERE x ->> 'code' = 'TRN.9420600.LV4';
  o1 := COALESCE(edit.generic_ready('TRN', false) AND t ->> 'layer' = 'transport' AND t -> 'roleLayers' ->> 'centerline' = 'transport', false);
  -- (2)
  f := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom)
                          VALUES ('冒煙交通甲路', 'TRN.9420600.LV4', 'centerline', pg_temp.w(ST_GeomFromText('LINESTRING(154200 2453200, 154300 2453200)', 3826)))$q$);
  IF f IS NULL THEN
    INSERT INTO t_result VALUES (242, '交通的編輯', false, format('[%s] 新增道路失敗：%s', left(COALESCE(o1::text, 'n'), 1), current_setting('t.err', true)));
    RETURN;
  END IF;
  g2 := pg_temp.app_ins(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom)
                                  VALUES (%s, %s, 'centerline', pg_temp.w(ST_GeomFromText('LINESTRING(154300 2453200, 154400 2453250)', 3826)))$q$, f, pg_temp.ver(f)));
  gs := pg_temp.app_ins(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) VALUES (%s, %s, 'surface', %s)$q$,
                               f, pg_temp.ver(f), pg_temp.box(154200, 2453190, 20)));
  SELECT count(*) FILTER (WHERE role = 'centerline'), count(*) FILTER (WHERE role = 'surface') INTO n_cl, n_sf FROM core.feature_geom WHERE feature_id = f;
  o2 := COALESCE(g2 IS NOT NULL AND gs IS NOT NULL AND n_cl = 2 AND n_sf = 1
                 AND (SELECT bool_and(s.layer = 'transport') FROM edit.shape s WHERE s.feature_id = f), false);
  -- (3)
  IF g2 IS NOT NULL THEN
    e_single := pg_temp.app(format($q$UPDATE edit.shape SET as_shape = true, base_version = %s WHERE id = %s AND feature_id = %s$q$, pg_temp.gver(g2), g2, f));
  END IF;
  IF gs IS NOT NULL THEN
    e_sf := pg_temp.app(format($q$UPDATE edit.shape SET as_shape = true, base_version = %s WHERE id = %s AND feature_id = %s$q$, pg_temp.gver(gs), gs, f));
  END IF;
  in_single := EXISTS (SELECT 1 FROM pub.transport_single x WHERE x.geom_id = g2 AND NOT x.overview);
  o3 := COALESCE(e_single IS NULL AND (SELECT as_shape FROM core.feature_geom WHERE feature_id = f AND geom_id = g2) AND in_single
                 AND e_sf IS NOT NULL AND NOT (SELECT as_shape FROM core.feature_geom WHERE feature_id = f AND geom_id = gs), false);
  -- (4)
  e_del := pg_temp.app(format('DELETE FROM edit.feature WHERE id = %s', f));
  SELECT status, exist_to INTO st, ex FROM core.feature WHERE id = f;
  o4 := COALESCE(e_del IS NULL AND st = 'demolished' AND ex = core.today_tw(), false);
  INSERT INTO t_result VALUES (242, '交通的編輯：打開通用編輯與選單、同一角色多個形狀、單線勾選、結束是已消失',
    COALESCE(o1 AND o2 AND o3 AND o4, false),
    format('[%s%s%s%s] 選單 %s；中心線 %s、面 %s；標單線：%s（單線 view %s）／面標單線：%s；結束：%s（%s %s）',
           left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1), left(COALESCE(o4::text, 'n'), 1),
           COALESCE(t::text, '（沒有）'), n_cl, n_sf, COALESCE(e_single, 'OK'), in_single, left(COALESCE(e_sf, '（沒擋）'), 30),
           COALESCE(e_del, 'OK'), st, ex));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (242, '交通的編輯', false, SQLERRM);
END $$;

-- 243. 形狀的「顯示對象」移到形狀上（0086，使用者 2026-11-10）：海上的測試道路
--      C 形的中心線（外接範圍中心離線 50 m）→ at 在線上、是沿線長度的中點；U 形的道路面（外接範圍中心在缺口裡）→ at 在面裡
--      只有兩個頂點的直線 → at 是中點（ST_PointOnSurface 會取到端點）
DO $$
DECLARE f bigint; gc bigint; gu bigint; gs bigint; sh jsonb; a jsonb; p geometry; g geometry; c geometry; o1 boolean; o2 boolean; o3 boolean;
        d1 float8; d2 float8; d3 float8; n1 float8; n2 float8;
BEGIN
  f := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom)
                          VALUES ('冒煙交通彎路', 'TRN.9420600.LV4', 'centerline',
                                  pg_temp.w(ST_GeomFromText('LINESTRING(154600 2453600, 154700 2453600, 154700 2453700, 154600 2453700)', 3826)))$q$);
  IF f IS NULL THEN
    INSERT INTO t_result VALUES (243, '形狀的顯示點', false, '新增道路失敗：' || COALESCE(current_setting('t.err', true), ''));
    RETURN;
  END IF;
  gu := pg_temp.app_ins(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom)
          VALUES (%s, %s, 'surface', pg_temp.w(ST_GeomFromText('POLYGON((154600 2453800, 154700 2453800, 154700 2453900, 154680 2453900, 154680 2453820,
                                                         154620 2453820, 154620 2453900, 154600 2453900, 154600 2453800))', 3826)))$q$, f, pg_temp.ver(f)));
  gs := pg_temp.app_ins(format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom)
          VALUES (%s, %s, 'centerline', pg_temp.w(ST_GeomFromText('LINESTRING(154800 2453600, 154900 2453600)', 3826)))$q$, f, pg_temp.ver(f)));
  SELECT geom_id INTO gc FROM core.feature_geom WHERE feature_id = f AND role = 'centerline' AND geom_id IS DISTINCT FROM gs;
  sh := edit.feature_shapes(f);
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(sh) x WHERE x ? 'at') THEN
    INSERT INTO t_result VALUES (243, '形狀的顯示點', NULL, '0086 還沒套用（形狀沒有 at）');
    RETURN;
  END IF;
  -- (1) C 形的線：at 在線上（經緯度 7 位小數約 1 cm，容許 0.1 m），是沿線長度的中點 (154700, 2453650)；外接範圍中心離線 50 m
  SELECT x -> 'at' INTO a FROM jsonb_array_elements(sh) x WHERE (x ->> 'geomId')::bigint = gc;
  p := ST_Transform(ST_SetSRID(ST_MakePoint((a ->> 0)::float8, (a ->> 1)::float8), 4326), 3826);
  SELECT pg_temp.m(gg.geom) INTO g FROM core.geom gg WHERE gg.id = gc;
  d1 := ST_Distance(p, g); n1 := ST_Distance(p, ST_SetSRID(ST_MakePoint(154700, 2453650), 3826));
  o1 := COALESCE(d1 < 0.1 AND n1 < 0.1 AND ST_Distance(ST_Centroid(ST_Envelope(g)), g) > 40, false);
  -- (2) U 形的面：at 在面裡；外接範圍中心 (154650, 2453850) 在缺口裡
  SELECT x -> 'at' INTO a FROM jsonb_array_elements(sh) x WHERE (x ->> 'geomId')::bigint = gu;
  p := ST_Transform(ST_SetSRID(ST_MakePoint((a ->> 0)::float8, (a ->> 1)::float8), 4326), 3826);
  SELECT pg_temp.m(gg.geom) INTO g FROM core.geom gg WHERE gg.id = gu;
  d2 := ST_Distance(p, g);
  o2 := COALESCE(d2 < 0.1 AND NOT ST_Intersects(ST_Centroid(ST_Envelope(g)), g), false);
  -- (3) 兩個頂點的直線：at 是中點 (154850, 2453600)
  SELECT x -> 'at' INTO a FROM jsonb_array_elements(sh) x WHERE (x ->> 'geomId')::bigint = gs;
  p := ST_Transform(ST_SetSRID(ST_MakePoint((a ->> 0)::float8, (a ->> 1)::float8), 4326), 3826);
  n2 := ST_Distance(p, ST_SetSRID(ST_MakePoint(154850, 2453600), 3826));
  o3 := COALESCE(n2 < 0.1, false);
  INSERT INTO t_result VALUES (243, '形狀的顯示點：線取沿線中點、面取面上的點（不是外接範圍中心）',
    COALESCE(o1 AND o2 AND o3, false),
    format('[%s%s%s] C 形線：離線 %s m、離中點 %s m；U 形面：離面 %s m；直線離中點 %s m',
           left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1),
           round(d1::numeric, 3), round(n1::numeric, 3), round(d2::numeric, 3), round(n2::numeric, 3)));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (243, '形狀的顯示點', false, SQLERRM);
END $$;

-- 244. 路口（0087，決策紀錄第 36 條 T2a）：海上的測試道路，以擁有者直接建（不經編輯頁，免得只有線時自動標單線）
--      P1 (158500, 2458500) 一般十字路口：甲路（二級，東西向，20 m 寬）穿過；乙路（三級，南北向，16 m 寬）在 P1 分成兩段，
--      南段名稱寫「台」、北段寫「臺」。戊巷（四級）中心線離 P1 25 m、道路面蓋到路口面 60 m²（不算交會、但要扣掉連結）。
--      高架路（二級、level＝elevated）斜穿 P1（不參加）。甲路的換成面級別手動 z12。
--      預期路口面＝甲路與乙路兩段兩兩重疊＝16 × 20 m＝320 m²；名稱「冒煙甲路／冒煙臺乙路口」。
--      P2 (158800, 2458800) 丁路兩段頭尾相接（只有 2 個方向）：不是路口。
--      P3 (158100, 2458200) 庚路從己路中間斜斜併入、沿著己路 350 m：路口面只取圓內（半徑＝兩條路的面寬相加 ≈ 34 m）。
--      之後結束 P1 的路口（面併回各條道路、Group 結束）、結束己路（不擋、P3 路口的 Group 結束、路口留著）。
CREATE FUNCTION pg_temp.jx_road(nm text, tc text, cl text, sf geometry) RETURNS bigint LANGUAGE plpgsql AS $f$
DECLARE f bigint; g bigint;
BEGIN
  INSERT INTO core.feature (name, status) VALUES (nm, 'active') RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, tc, true);
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_GeomFromText(cl, 3826)), 'osm') RETURNING id INTO g;
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'centerline');
  INSERT INTO core.geom (geom, method_code) VALUES (ST_Multi(sf), 'osm') RETURNING id INTO g;
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'surface');
  RETURN f;
END $f$;
CREATE FUNCTION pg_temp.box(x1 float8, y1 float8, x2 float8, y2 float8) RETURNS geometry LANGUAGE sql IMMUTABLE AS $f$
  SELECT pg_temp.w(ST_MakeEnvelope(x1, y1, x2, y2, 3826))
$f$;
-- 一筆道路自己的道路面（不含共用的面）融合後的形狀
CREATE FUNCTION pg_temp.own_surface(f bigint) RETURNS geometry LANGUAGE sql STABLE AS $f$
  SELECT core.union_safe(ST_Collect(g.geom)) FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id
  WHERE fg.feature_id = f AND fg.role = 'surface' AND fg.drawn
    AND NOT EXISTS (SELECT 1 FROM core.feature_geom o WHERE o.geom_id = fg.geom_id AND o.feature_id <> fg.feature_id)
$f$;
DO $$
DECLARE a bigint; bs bigint; bn bigint; e bigint; h bigint; d1 bigint; d2 bigint; ff bigint; gg bigint;
        j1 bigint; j3 bigint; jg bigint; jg3 bigint; jgeom geometry; h_before geometry; wa0 float8; wb0 float8; wa1 float8; wb1 float8;
        e_joint text; e_blk text; nm text; linked bigint[]; grp bigint[]; n_draw int; draw_by_j boolean; z_face int; z_roads int;
        own_left int; area1 float8; maxd3 float8; n_link_end int; n_grp_end int; a_area_end float8; bs_area_end float8;
        j3_grp_f int; j3_grp_g int; j3_status text; es_drawn boolean; ck bigint; wc float8;
        o1 boolean; o2 boolean; o3 boolean; o4 boolean; o5 boolean; o6 boolean; o7 boolean; o8 boolean; o9 boolean; o10 boolean;
BEGIN
  IF to_regprocedure('core.cut_junction(geometry, double precision)') IS NULL THEN
    INSERT INTO t_result VALUES (244, '路口', NULL, '0087 還沒套用（沒有 core.cut_junction）');
    RETURN;
  END IF;
  PERFORM set_config('fgis.source', 'test:smoke', true);
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  a  := pg_temp.jx_road('冒煙甲路', 'TRN.9420600.LV2', 'LINESTRING(158000 2458500, 159000 2458500)', pg_temp.box(158000, 2458490, 159000, 2458510));
  bs := pg_temp.jx_road('冒煙台乙路', 'TRN.9420600.LV3', 'LINESTRING(158500 2458000, 158500 2458500)', pg_temp.box(158492, 2458000, 158508, 2458510));
  bn := pg_temp.jx_road('冒煙臺乙路', 'TRN.9420600.LV3', 'LINESTRING(158500 2458500, 158500 2459000)', pg_temp.box(158492, 2458490, 158508, 2459000));
  e  := pg_temp.jx_road('冒煙戊巷', 'TRN.9420600.LV4', 'LINESTRING(158525 2458400, 158525 2458600)', pg_temp.box(158505, 2458400, 158545, 2458600));
  h  := pg_temp.jx_road('冒煙高架路', 'TRN.9420600.LV2', 'LINESTRING(158450 2458450, 158550 2458550)',
          pg_temp.w(ST_Buffer(ST_GeomFromText('LINESTRING(158450 2458450, 158550 2458550)', 3826), 6, 'endcap=flat')));
  UPDATE core.feature SET attrs = attrs || '{"level": "elevated"}' WHERE id = h;
  UPDATE core.feature SET shape_zoom = 12 WHERE id = a;
  d1 := pg_temp.jx_road('冒煙丁路', 'TRN.9420600.LV3', 'LINESTRING(158600 2458800, 158800 2458800)', pg_temp.box(158600, 2458790, 158810, 2458810));
  d2 := pg_temp.jx_road('冒煙丁路', 'TRN.9420600.LV3', 'LINESTRING(158800 2458800, 159000 2458800)', pg_temp.box(158790, 2458790, 159000, 2458810));
  ff := pg_temp.jx_road('冒煙己路', 'TRN.9420600.LV2', 'LINESTRING(158000 2458200, 158450 2458200)', pg_temp.box(158000, 2458190, 158450, 2458210));
  gg := pg_temp.jx_road('冒煙庚路', 'TRN.9420600.LV3', 'LINESTRING(158100 2458200, 158450 2458205)',
          pg_temp.w(ST_Buffer(ST_GeomFromText('LINESTRING(158100 2458200, 158450 2458205)', 3826), 8, 'endcap=flat')));
  -- 縫路：道路面兩塊之間只差 0.000001 m（切開的面和路口面融合後留下的裂縫就是這樣）：
  -- 閉合後是一塊 200 × 20 m，面寬 2 × 4000 ÷ 440 ≈ 18.18 m；沒閉合是兩塊各算周長 ≈ 16.67 m
  ck := pg_temp.jx_road('冒煙縫路', 'TRN.9420600.LV3', 'LINESTRING(158000 2457810, 158200 2457810)',
          ST_Collect(pg_temp.box(158000, 2457800, 158100, 2457820), pg_temp.box(158100.000001, 2457800, 158200, 2457820)));
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  h_before := pg_temp.own_surface(h);
  SELECT width_m INTO wa0 FROM core.feature_shape_width WHERE feature_id = a;
  SELECT width_m INTO wb0 FROM core.feature_shape_width WHERE feature_id = bs;

  -- P1
  j1 := core.cut_junction(pg_temp.w(ST_SetSRID(ST_MakePoint(158500, 2458500), 3826)));
  SELECT fg.geom_id, g.geom INTO jg, jgeom FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id WHERE fg.feature_id = j1 AND fg.role = 'surface';
  SELECT name INTO nm FROM core.feature WHERE id = j1;
  SELECT array_agg(feature_id ORDER BY feature_id) INTO linked FROM core.feature_geom WHERE geom_id = jg AND NOT drawn;
  SELECT array_agg(to_feature ORDER BY to_feature) INTO grp FROM core.feature_relation
  WHERE from_feature = j1 AND rel_type = 'grouped_in' AND valid_to IS NULL;
  area1 := ST_Area(pg_temp.m(jgeom));
  -- (1) 路口面＝320 m²（別條路、高架的重疊沒接進來）
  o1 := COALESCE(abs(area1 - 320) < 1, false);
  -- (2) 名稱：台／臺算同一條
  o2 := COALESCE(nm = '冒煙甲路／冒煙臺乙路口', false);
  -- (3) 連結與 Group：甲、乙兩段、戊巷（四級、蓋到就扣）；高架路沒有被切、沒有連結
  o3 := COALESCE(linked = ARRAY(SELECT x FROM unnest(ARRAY[a, bs, bn, e]) x ORDER BY 1) AND grp = linked
                 AND ST_Equals(pg_temp.own_surface(h), h_before), false);
  -- (4) 道路自己的面不再蓋到路口面
  SELECT count(*) INTO own_left FROM unnest(linked) x WHERE ST_Area(pg_temp.m(ST_Intersection(pg_temp.own_surface(x), jgeom))) > 0.5;
  o4 := COALESCE(own_left = 0, false);
  -- (5) 地圖上只畫一次、由路口畫；編輯頁的形狀路口那筆 drawn
  SELECT count(*), bool_and(v.id = j1) INTO n_draw, draw_by_j FROM core.v_line_area v WHERE v.geom_id = jg;
  SELECT drawn INTO es_drawn FROM edit.shape WHERE id = jg AND feature_id = j1;
  o5 := COALESCE(n_draw = 1 AND draw_by_j AND es_drawn, false);
  -- (6) 路口面的出現級＝連結道路裡最早換成面的（甲路手動 z12）
  SELECT min_zoom INTO z_face FROM core.v_line_area WHERE geom_id = jg AND id = j1;
  SELECT min(zoom) INTO z_roads FROM core.v_shape_zoom WHERE feature_id = ANY (linked);
  o6 := COALESCE(z_face = 12 AND z_roads = 12, false);
  -- (7) 面寬：甲路、乙路南段切之前與之後一樣（自己的面＋路口面先融合再量）
  SELECT width_m INTO wa1 FROM core.feature_shape_width WHERE feature_id = a;
  SELECT width_m INTO wb1 FROM core.feature_shape_width WHERE feature_id = bs;
  --     縫路的面寬是閉合後的 18.18 m（融合留下的裂縫不算進周長）
  SELECT width_m INTO wc FROM core.feature_shape_width WHERE feature_id = ck;
  o7 := COALESCE(abs(wa1 - wa0) < 0.01 AND abs(wb1 - wb0) < 0.01 AND abs(wc - 8000.0 / 440) < 0.01, false);

  -- (8) P2 頭尾相接不是路口；P3 路口面只取圓內
  BEGIN
    PERFORM core.cut_junction(pg_temp.w(ST_SetSRID(ST_MakePoint(158800, 2458800), 3826)));
    e_joint := '切出來了';
  EXCEPTION WHEN OTHERS THEN
    e_joint := SQLERRM;
  END;
  j3 := core.cut_junction(pg_temp.w(ST_SetSRID(ST_MakePoint(158100, 2458200), 3826)));
  SELECT fg.geom_id, ST_MaxDistance(pg_temp.m(g.geom), ST_SetSRID(ST_MakePoint(158100, 2458200), 3826)) INTO jg3, maxd3
  FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id WHERE fg.feature_id = j3 AND fg.role = 'surface';
  o8 := COALESCE(e_joint LIKE '這裡不是路口%' AND maxd3 < 36, false);

  -- (9) 結束 P1 的路口：道路的連結拿掉、Group 結束、甲路與乙路南段的面併回原本的大小
  UPDATE core.feature SET status = 'demolished', exist_to = core.today_tw(), exist_to_prec = 'D' WHERE id = j1;
  SELECT count(*) INTO n_link_end FROM core.feature_geom WHERE geom_id = jg AND NOT drawn;
  SELECT count(*) INTO n_grp_end FROM core.feature_relation WHERE from_feature = j1 AND rel_type = 'grouped_in' AND valid_to IS NULL;
  a_area_end := ST_Area(pg_temp.m(pg_temp.own_surface(a)));
  bs_area_end := ST_Area(pg_temp.m(pg_temp.own_surface(bs)));
  o9 := COALESCE(n_link_end = 0 AND n_grp_end = 0 AND abs(a_area_end - 20000) < 1 AND abs(bs_area_end - 8160) < 1, false);

  -- (10) 結束己路：路口不擋；P3 路口歸入己路的 Group 結束、歸入庚路的留著，路口還在
  BEGIN
    PERFORM edit.check_no_active_parts(ff);
    e_blk := 'OK';
  EXCEPTION WHEN OTHERS THEN
    e_blk := SQLERRM;
  END;
  UPDATE core.feature SET status = 'demolished', exist_to = core.today_tw(), exist_to_prec = 'D' WHERE id = ff;
  SELECT count(*) FILTER (WHERE to_feature = ff AND valid_to IS NULL), count(*) FILTER (WHERE to_feature = gg AND valid_to IS NULL)
  INTO j3_grp_f, j3_grp_g FROM core.feature_relation WHERE from_feature = j3 AND rel_type = 'grouped_in';
  SELECT status INTO j3_status FROM core.feature WHERE id = j3;
  o10 := COALESCE(e_blk = 'OK' AND j3_grp_f = 0 AND j3_grp_g = 1 AND j3_status = 'active', false);
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;

  INSERT INTO t_result VALUES (244, '路口：切出路口面、名稱、只畫一次、出現級、面寬不變、不是路口的擋、圓內、結束時併回、結束道路不擋',
    COALESCE(o1 AND o2 AND o3 AND o4 AND o5 AND o6 AND o7 AND o8 AND o9 AND o10, false),
    format('[%s] 面 %s m²；名稱 %s；連結 %s；自己的面還蓋到 %s 條；畫 %s 次；出現級 z%s（道路 z%s）；面寬 %s→%s、%s→%s、縫路 %s；'
           'P2「%s」；P3 最遠 %s m；結束後連結 %s、Group %s、甲路 %s m²、乙路南段 %s m²；結束己路「%s」、Group 己 %s 庚 %s、路口 %s',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1), left(COALESCE(o4::text, 'n'), 1),
                  left(COALESCE(o5::text, 'n'), 1), left(COALESCE(o6::text, 'n'), 1), left(COALESCE(o7::text, 'n'), 1), left(COALESCE(o8::text, 'n'), 1),
                  left(COALESCE(o9::text, 'n'), 1), left(COALESCE(o10::text, 'n'), 1)),
           round(area1::numeric, 1), nm, cardinality(linked), own_left, n_draw, z_face, z_roads,
           round(wa0::numeric, 2), round(wa1::numeric, 2), round(wb0::numeric, 2), round(wb1::numeric, 2), round(wc::numeric, 2),
           left(e_joint, 20), round(maxd3::numeric, 1), n_link_end, n_grp_end, round(a_area_end::numeric), round(bs_area_end::numeric),
           left(e_blk, 20), j3_grp_f, j3_grp_g, j3_status));
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS e_blk = PG_EXCEPTION_CONTEXT;
  RAISE WARNING '第 244 項出錯的位置：%', e_blk;
  RESET ROLE;
  INSERT INTO t_result VALUES (244, '路口', false, SQLERRM);
END $$;

-- 245. 路口 T2b（0088，決策紀錄第 36 條）：編輯頁的切路口（先預覽再確認）、共用的路口面不能做形狀操作、道路那一邊只能看、共用給誰
--      海上的測試道路：甲路（東西向、20 m 寬）、乙路（南北向、16 m 寬）在 P (161000, 2459500) 十字交會，以擁有者直接建（同第 244 項）。
--      (1) 預覽：以後端身分 edit.cut_junction(經緯度) 切、edit.junction_info 讀、子交易退回 → 路口面 320 m²、兩條路；退回後沒有留下路口
--      (2) 確認：送回的道路不對 → 擋（請重新預覽）；照預覽送回 → 切出路口
--      (3) 共用的面：合併面（甲路自己的面＋路口面）、拆開、道路拿掉、路口拿掉都擋；道路底下改形狀擋、路口改形狀可以
--      (4) 共用給誰：edit.shape 路口那一列的 shared_with 是兩條路；甲路的形狀樹（edit.feature_shapes）路口面 drawn＝false、sharedWith 第一筆是路口
--      (5) 瀏覽頁：api.feature_sharers(路口)＝兩條路（不含路口自己），查詢圖層是中心線
DO $$
DECLARE a bigint; b bigint; ga bigint; j bigint; jp bigint; jg bigint; lon float8; lat float8; info jsonb; e_prev text; n_left int;
        e_bad text; e_ok text; e_merge text; e_split text; e_rm_road text; e_rm_j text; e_upd_road text; e_upd_j text;
        sw jsonb; fs jsonb; sh jsonb; roads bigint[];
        o1 boolean; o2 boolean; o3 boolean; o4 boolean; o5 boolean;
BEGIN
  IF to_regprocedure('edit.cut_junction(double precision, double precision, jsonb)') IS NULL THEN
    INSERT INTO t_result VALUES (245, '路口 T2b', NULL, '0088 還沒套用（沒有 edit.cut_junction）');
    RETURN;
  END IF;
  PERFORM set_config('fgis.source', 'test:smoke', true);
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  a := pg_temp.jx_road('冒煙切口甲路', 'TRN.9420600.LV2', 'LINESTRING(160500 2459500, 161500 2459500)', pg_temp.box(160500, 2459490, 161500, 2459510));
  b := pg_temp.jx_road('冒煙切口乙路', 'TRN.9420600.LV3', 'LINESTRING(161000 2459000, 161000 2460000)', pg_temp.box(160992, 2459000, 161008, 2460000));
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT ST_X(p), ST_Y(p) INTO lon, lat FROM ST_Transform(ST_SetSRID(ST_MakePoint(161000, 2459500), 3826), 4326) p;

  -- (1) 預覽：子交易裡切、讀、退回
  BEGIN
    SET LOCAL ROLE fgis_app;
    PERFORM set_config('fgis.user', 'smoke.editor', true);
    jp := edit.cut_junction(lon, lat);
    info := edit.junction_info(jp);
    RAISE EXCEPTION 'smoke:preview_rollback';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'smoke:preview_rollback' THEN e_prev := SQLERRM; END IF;
  END;
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  SELECT count(*) INTO n_left FROM core.feature_geom WHERE feature_id IN (a, b) AND NOT drawn;
  SELECT array_agg((x ->> 'id')::bigint ORDER BY (x ->> 'id')::bigint) INTO roads FROM jsonb_array_elements(info -> 'roads') x;
  o1 := COALESCE(e_prev IS NULL AND abs((info ->> 'area')::float8 - 320) < 1 AND roads = ARRAY[a, b] AND n_left = 0
                 AND NOT EXISTS (SELECT 1 FROM core.feature WHERE id = jp), false);

  -- (2) 確認：道路不對擋；照預覽送回切出來
  e_bad := pg_temp.app(format('SELECT edit.cut_junction(%s, %s, %L::jsonb)', lon, lat,
                              jsonb_build_object('roads', jsonb_build_array(a), 'face', info -> 'face')));
  e_ok := pg_temp.app(format('SELECT edit.cut_junction(%s, %s, %L::jsonb)', lon, lat,
                             jsonb_build_object('roads', (SELECT jsonb_agg(x -> 'id') FROM jsonb_array_elements(info -> 'roads') x),
                                                'face', info -> 'face')));
  SELECT fg.feature_id, fg.geom_id INTO j, jg FROM core.feature_geom fg JOIN core.feature_geom r ON r.geom_id = fg.geom_id AND r.feature_id = a AND NOT r.drawn
  WHERE fg.drawn AND fg.role = 'surface';
  o2 := COALESCE(e_bad LIKE '%請重新預覽%' AND e_ok IS NULL AND j IS NOT NULL, false);
  IF j IS NULL THEN
    INSERT INTO t_result VALUES (245, '路口 T2b', false, format('[%s%s] 沒有切出路口：預覽「%s」、確認「%s」', left(COALESCE(o1::text, 'n'), 1),
                                 left(COALESCE(o2::text, 'n'), 1), COALESCE(e_prev, 'OK'), COALESCE(e_ok, 'OK')));
    RETURN;
  END IF;

  -- (3) 共用的面不能做形狀操作；道路底下只能看
  SELECT fg.geom_id INTO ga FROM core.feature_geom fg WHERE fg.feature_id = a AND fg.role = 'surface' AND fg.drawn ORDER BY fg.geom_id LIMIT 1;
  e_merge := pg_temp.app(format('SELECT edit.shape_merge_area(%s, %s, %s, %s, %s, %s)', a, ga, pg_temp.ver(a), a, jg, pg_temp.ver(a)));
  e_split := pg_temp.app(format('SELECT edit.shape_split(%s, %s, %L::jsonb)', a, pg_temp.ver(a),
                                jsonb_build_array(jsonb_build_object('geomId', jg, 'version', pg_temp.gver(jg), 'parts', jsonb_build_array(1)))));
  e_rm_road := pg_temp.app(format('SELECT edit.remove_shape(%s, %s, %s, %s)', a, pg_temp.ver(a), jg, pg_temp.gver(jg)));
  e_rm_j := pg_temp.app(format('SELECT edit.remove_shape(%s, %s, %s, %s)', j, pg_temp.ver(j), jg, pg_temp.gver(jg)));
  e_upd_road := pg_temp.app(format('UPDATE edit.shape SET geom = geom, base_version = %s WHERE id = %s AND feature_id = %s', pg_temp.gver(jg), jg, a));
  e_upd_j := pg_temp.app(format('UPDATE edit.shape SET geom = pg_temp.tr(geom, 0.5, 0), base_version = %s WHERE id = %s AND feature_id = %s',
                                pg_temp.gver(jg), jg, j));
  o3 := COALESCE(e_merge LIKE '這是共用的面%' AND e_split LIKE '這是共用的面%' AND e_rm_road LIKE '這是共用的面%' AND e_rm_j LIKE '這是共用的面%'
                 AND e_upd_road LIKE '%只能看%' AND e_upd_j IS NULL, false);

  -- (4) 共用給誰
  SELECT s.shared_with INTO sw FROM edit.shape s WHERE s.id = jg AND s.feature_id = j;
  SELECT x INTO fs FROM jsonb_array_elements(edit.feature_shapes(a)) x WHERE (x ->> 'geomId')::bigint = jg;
  o4 := COALESCE((SELECT array_agg((x ->> 'id')::bigint ORDER BY (x ->> 'id')::bigint) FROM jsonb_array_elements(sw) x) = ARRAY[a, b]
                 AND NOT (fs ->> 'drawn')::boolean AND (fs -> 'sharedWith' -> 0 ->> 'id')::bigint = j, false);

  -- (5) 瀏覽頁的共用者
  sh := api.feature_sharers(j);
  o5 := COALESCE((SELECT array_agg((x ->> 'id')::bigint ORDER BY (x ->> 'id')::bigint) FROM jsonb_array_elements(sh) x) = ARRAY[a, b]
                 AND (SELECT bool_and(x ->> 'layer' = 'transport_line' AND x ->> 'geomId' IS NOT NULL) FROM jsonb_array_elements(sh) x), false);

  INSERT INTO t_result VALUES (245, '路口 T2b：預覽不留資料、確認比對預覽、共用的面不能做形狀操作、道路底下只能看、共用給誰',
    COALESCE(o1 AND o2 AND o3 AND o4 AND o5, false),
    format('[%s] 預覽「%s」%s m²、道路 %s、留下 %s；確認：不對「%s」、照預覽「%s」；合併面「%s」拆開「%s」道路拿掉「%s」路口拿掉「%s」'
           '道路底下改「%s」路口改「%s」；shared_with %s；樹 %s；共用者 %s',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1),
                  left(COALESCE(o4::text, 'n'), 1), left(COALESCE(o5::text, 'n'), 1)),
           COALESCE(e_prev, 'OK'), info ->> 'area', cardinality(roads), n_left, left(COALESCE(e_bad, '（沒擋）'), 20), COALESCE(e_ok, 'OK'),
           left(COALESCE(e_merge, '（沒擋）'), 12), left(COALESCE(e_split, '（沒擋）'), 12), left(COALESCE(e_rm_road, '（沒擋）'), 12),
           left(COALESCE(e_rm_j, '（沒擋）'), 12), left(COALESCE(e_upd_road, '（沒擋）'), 20), COALESCE(e_upd_j, 'OK'),
           sw, fs -> 'sharedWith', sh));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (245, '路口 T2b', false, SQLERRM);
END $$;

-- 246. 路口的兩個後續（0089，決策紀錄第 36 條）：海上的測試道路，以擁有者直接建（同第 244 項）
--      甲路 (163000→163500, 2460500) 與乙路 (163500→164000) 東西向頭尾相接；丙路南北向 (163600, 2460300→2461300) 穿過乙路，
--      在 P (163600, 2460500) 切路口（乙、丙）。三條路的代表點都離 P 100 m 以上。
--      (1) 搜「冒煙接合」（near＝P）：找得到路口（kind transport、layer transport_area），而且排在三條路之後（同一級；路口離 P 最近）
--      (2) 接合甲、乙（乙被合併）：擋下，訊息說要先刪除路口
DO $$
DECLARE a bigint; b bigint; c bigint; j bigint; ga bigint; gb bigint; plon float8; plat float8; pos_j bigint; pos_r bigint; lyr text; knd text; e_join text;
        o1 boolean; o2 boolean;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_proc WHERE oid = 'api.search_features(text, double precision, double precision, integer)'::regprocedure
                 AND prosrc LIKE '%transport_area%') THEN
    INSERT INTO t_result VALUES (246, '路口的兩個後續', NULL, '0089 還沒套用（搜尋沒有只有面的交通）');
    RETURN;
  END IF;
  PERFORM set_config('fgis.source', 'test:smoke', true);
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  a := pg_temp.jx_road('冒煙接合甲路', 'TRN.9420600.LV3', 'LINESTRING(163000 2460500, 163500 2460500)', pg_temp.box(163000, 2460490, 163500, 2460510));
  b := pg_temp.jx_road('冒煙接合乙路', 'TRN.9420600.LV3', 'LINESTRING(163500 2460500, 164000 2460500)', pg_temp.box(163500, 2460490, 164000, 2460510));
  c := pg_temp.jx_road('冒煙接合丙路', 'TRN.9420600.LV3', 'LINESTRING(163600 2460300, 163600 2461300)', pg_temp.box(163592, 2460300, 163608, 2461300));
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  j := core.cut_junction(pg_temp.w(ST_SetSRID(ST_MakePoint(163600, 2460500), 3826)));
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT ST_X(p), ST_Y(p) INTO plon, plat FROM ST_Transform(ST_SetSRID(ST_MakePoint(163600, 2460500), 3826), 4326) p;

  -- (1)
  SELECT max(s.n) FILTER (WHERE s.id = j), max(s.n) FILTER (WHERE s.id IN (a, b, c)),
         max(s.layer) FILTER (WHERE s.id = j), max(s.kind) FILTER (WHERE s.id = j)
  INTO pos_j, pos_r, lyr, knd
  FROM api.search_features('冒煙接合', plon, plat, 20) WITH ORDINALITY s(kind, id, name, matched_name, match, type_code, type_name, town_name, village_name,
       lon, lat, min_zoom, label_min_zoom, layer, query_id, geom_id, min_lon, min_lat, max_lon, max_lat, n);
  o1 := COALESCE(pos_j IS NOT NULL AND lyr = 'transport_area' AND knd = 'transport' AND pos_r < pos_j, false);

  -- (2)
  SELECT geom_id INTO ga FROM core.feature_geom WHERE feature_id = a AND role = 'centerline';
  SELECT geom_id INTO gb FROM core.feature_geom WHERE feature_id = b AND role = 'centerline';
  e_join := pg_temp.app(format($q$SELECT edit.shape_join(%s, %s, %s, %s, %s, %s, pg_temp.w(ST_GeomFromText(%L, 3826)), %s, %s)$q$,
            a, ga, pg_temp.gver(ga), b, gb, pg_temp.gver(gb), 'MULTILINESTRING((163000 2460500, 163500 2460500, 164000 2460500))', pg_temp.ver(a), pg_temp.ver(b)));
  o2 := COALESCE(e_join LIKE '%連結著路口%先刪除這些路口%', false);

  INSERT INTO t_result VALUES (246, '路口的兩個後續：搜尋找得到路口、排在同一級的道路之後；接合被合併那筆有路口時說要先刪除路口',
    COALESCE(o1 AND o2, false),
    format('[%s%s] 路口第 %s 筆（道路最後在第 %s 筆）、圖層 %s；接合「%s」',
           left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), COALESCE(pos_j::text, '沒找到'), pos_r, lyr, left(COALESCE(e_join, '（沒擋）'), 50)));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (246, '路口的兩個後續', false, SQLERRM);
END $$;

-- 247. 交通面、水系面的圖磚帶名稱（0090）：海上的測試道路與水系，以擁有者直接建（同第 244 項）。
--      z18 那一張圖磚（z15 起那一支）裡有它們的名稱（MVT 的字串值是 UTF-8 原文）；面照舊不帶 label
DO $$
DECLARE r bigint; w bigint; tr bytea; tw bytea; px float8; py float8; tx int; ty int; wx int; wy int; o1 boolean; o2 boolean;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_proc WHERE oid = pg_temp.tile_fn('tile_transport_area(integer, integer, integer)')::regprocedure AND prosrc LIKE '%c.name%') THEN
    INSERT INTO t_result VALUES (247, '面的圖磚帶名稱', NULL, '0090 還沒套用（交通面的圖磚沒有 name）');
    RETURN;
  END IF;
  PERFORM set_config('fgis.source', 'test:smoke', true);
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  r := pg_temp.jx_road('冒煙面名路', 'TRN.9420600.LV3', 'LINESTRING(164400 2461500, 164600 2461500)', pg_temp.box(164400, 2461490, 164600, 2461510));
  w := pg_temp.jx_road('冒煙面名溪', 'WTR.9510100', 'LINESTRING(164400 2461700, 164600 2461700)', pg_temp.box(164400, 2461680, 164600, 2461720));
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT ST_X(p), ST_Y(p) INTO px, py FROM ST_Transform(ST_SetSRID(ST_MakePoint(164500, 2461500), 3826), 3857) p;
  tx := floor((px + 20037508.342789244) / (40075016.68557849 / 262144)); ty := floor((20037508.342789244 - py) / (40075016.68557849 / 262144));
  SELECT ST_X(p), ST_Y(p) INTO px, py FROM ST_Transform(ST_SetSRID(ST_MakePoint(164500, 2461700), 3826), 3857) p;
  wx := floor((px + 20037508.342789244) / (40075016.68557849 / 262144)); wy := floor((20037508.342789244 - py) / (40075016.68557849 / 262144));
  tr := pub.tile_transport_area(18, tx, ty);
  tw := pub.tile_water_area(18, wx, wy);
  o1 := COALESCE(position(convert_to('冒煙面名路', 'UTF8') IN tr) > 0 AND position(convert_to('label', 'UTF8') IN tr) = 0, false);
  o2 := COALESCE(position(convert_to('冒煙面名溪', 'UTF8') IN tw) > 0 AND position(convert_to('label', 'UTF8') IN tw) = 0, false);
  INSERT INTO t_result VALUES (247, '交通面、水系面的圖磚帶名稱（name，不是 label）',
    COALESCE(o1 AND o2, false),
    format('[%s%s] 交通面圖磚 %s B、水系面圖磚 %s B', left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1),
           COALESCE(length(tr), 0), COALESCE(length(tw), 0)));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (247, '面的圖磚帶名稱', false, SQLERRM);
END $$;

-- 248. 篩選工具第一期（0091，決策紀錄第 37 條）：測試分類 LMK.LIFE.ZFSMOKE（底下 SUB、HID；HID 設成不在地圖上顯示），屬性欄位「冒煙篩選數」（整數）
--      甲 SUB (165000, 2462000) 數 5；乙 (165000, 2462300)；丙 (165900, 2462000) 數 12；丁 HID (165100, 2462000)；
--      戊 中區的村里裡（ST_PointOnSurface）；己 (165200, 2462000) 停用／歇業。
--      地圖範圍＝x 164950～165950、y 2461950～2462050（甲、丙、丁、己在內），中心＝甲。
--      (1) 檢視者、分類 ZFSMOKE：甲乙丙戊 4 筆（含子類、不含不在地圖上顯示與歇業），依序甲、丙（範圍內 900 m）、乙（範圍外 300 m）
--      (2) 編輯者、狀態使用中＋停用：6 筆（不在地圖上顯示的也列）
--      (3) 行政區中區：戊 1 筆；(4) 屬性 ≥ 10：丙 1 筆
--      (5) 訪客送屬性條件、檢視者送狀態：擋；(6) 選項：訪客的分類沒有 HID、編輯者有；鄉鎮市區有中區
--      (7) 庚 (165000, 2462600) 主要分類便利商店、次要分類 SUB：篩 SUB 找到甲、庚 2 筆（(1) 因此 5 筆、(2) 7 筆）
CREATE FUNCTION pg_temp.zf_lmk(nm text, tc text, pt geometry, st text) RETURNS bigint LANGUAGE plpgsql AS $f$
DECLARE f bigint; g bigint;
BEGIN
  INSERT INTO core.feature (name, status) VALUES (nm, st) RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, tc, true);
  INSERT INTO core.geom (geom, method_code) VALUES (pt, 'osm') RETURNING id INTO g;
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'anchor');
  RETURN f;
END $f$;
DO $$
DECLARE aid int; pa bigint; pb bigint; pc bigint; pd bigint; pe bigint; pf bigint; vc text; pt geometry; vw jsonb; r jsonb;
        t1 bigint; ord1 bigint[]; t2 bigint; t3 bigint; t4 bigint; e_guest text; e_status text; opt_g jsonb; opt_e jsonb;
        o1 boolean; o2 boolean; o3 boolean; o4 boolean; o5 boolean; o6 boolean; o7 boolean; pgg bigint; t7 bigint; ids7 bigint[];
BEGIN
  IF to_regprocedure('api.filter_features(jsonb, text)') IS NULL THEN
    INSERT INTO t_result VALUES (248, '篩選工具', NULL, '0091 還沒套用（沒有 api.filter_features）');
    RETURN;
  END IF;
  PERFORM set_config('fgis.source', 'test:smoke', true);
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  INSERT INTO core.feature_type (code, parent_code, name_zh, default_link, allowed_geom) VALUES
    ('LMK.LIFE.ZFSMOKE', 'LMK.LIFE', '冒煙篩選測試', 'located_in', '{}'),
    ('LMK.LIFE.ZFSMOKE.SUB', 'LMK.LIFE.ZFSMOKE', '冒煙篩選子類', 'located_in', '{}'),
    ('LMK.LIFE.ZFSMOKE.HID', 'LMK.LIFE.ZFSMOKE', '冒煙篩選隱藏', 'located_in', '{}');
  UPDATE core.feature_type SET map_hidden = true WHERE code = 'LMK.LIFE.ZFSMOKE.HID';
  INSERT INTO core.type_attr_def (type_code, code, name_zh, data_type) VALUES ('LMK.LIFE.ZFSMOKE', 'zf_n', '冒煙篩選數', 'integer') RETURNING id INTO aid;
  SELECT v.village_code, ST_PointOnSurface(v.geom) INTO vc, pt FROM ref.village v WHERE v.village_code LIKE '66000010%' ORDER BY v.village_code LIMIT 1;
  pa := pg_temp.zf_lmk('冒煙篩選甲', 'LMK.LIFE.ZFSMOKE.SUB', pg_temp.w(ST_SetSRID(ST_MakePoint(165000, 2462000), 3826)), 'active');
  pb := pg_temp.zf_lmk('冒煙篩選乙', 'LMK.LIFE.ZFSMOKE', pg_temp.w(ST_SetSRID(ST_MakePoint(165000, 2462300), 3826)), 'active');
  pc := pg_temp.zf_lmk('冒煙篩選丙', 'LMK.LIFE.ZFSMOKE', pg_temp.w(ST_SetSRID(ST_MakePoint(165900, 2462000), 3826)), 'active');
  pd := pg_temp.zf_lmk('冒煙篩選丁', 'LMK.LIFE.ZFSMOKE.HID', pg_temp.w(ST_SetSRID(ST_MakePoint(165100, 2462000), 3826)), 'active');
  pe := pg_temp.zf_lmk('冒煙篩選戊', 'LMK.LIFE.ZFSMOKE', pt, 'active');
  pf := pg_temp.zf_lmk('冒煙篩選己', 'LMK.LIFE.ZFSMOKE', pg_temp.w(ST_SetSRID(ST_MakePoint(165200, 2462000), 3826)), 'inactive');
  pgg := pg_temp.zf_lmk('冒煙篩選庚', 'LMK.LIFE.CONV', pg_temp.w(ST_SetSRID(ST_MakePoint(165000, 2462600), 3826)), 'active');
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (pgg, 'LMK.LIFE.ZFSMOKE.SUB', false);
  UPDATE core.feature_class SET attrs = jsonb_build_object(aid::text, 5) WHERE feature_id = pa AND is_primary;
  UPDATE core.feature_class SET attrs = jsonb_build_object(aid::text, 12) WHERE feature_id = pc AND is_primary;
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT jsonb_build_object('bbox', jsonb_build_array(ST_XMin(e), ST_YMin(e), ST_XMax(e), ST_YMax(e)), 'center', jsonb_build_array(ST_X(c), ST_Y(c)))
  INTO vw
  FROM ST_Transform(ST_MakeEnvelope(164950, 2461950, 165950, 2462050, 3826), 4326) e, ST_Transform(ST_SetSRID(ST_MakePoint(165000, 2462000), 3826), 4326) c;

  -- (1)
  r := api.filter_features(jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE'), 'view', vw), 'viewer');
  t1 := (r ->> 'total')::bigint;
  SELECT array_agg((x ->> 'id')::bigint ORDER BY n) INTO ord1 FROM jsonb_array_elements(r -> 'items') WITH ORDINALITY y(x, n);
  o1 := COALESCE(t1 = 5 AND ord1[1:3] = ARRAY[pa, pc, pb] AND pe = ANY (ord1) AND pgg = ANY (ord1), false);
  -- (2)
  t2 := (api.filter_features(jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE'), 'statuses', jsonb_build_array('active', 'inactive'), 'view', vw),
                             'editor') ->> 'total')::bigint;
  o2 := COALESCE(t2 = 7, false);
  -- (7)
  r := api.filter_features(jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE.SUB'), 'view', vw), 'viewer');
  t7 := (r ->> 'total')::bigint;
  SELECT array_agg((x ->> 'id')::bigint ORDER BY (x ->> 'id')::bigint) INTO ids7 FROM jsonb_array_elements(r -> 'items') x;
  o7 := COALESCE(t7 = 2 AND ids7 = (SELECT array_agg(v ORDER BY v) FROM unnest(ARRAY[pa, pgg]) v), false);
  -- (3)、(4)
  t3 := (api.filter_features(jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE'), 'towns', jsonb_build_array('66000010')), 'viewer') ->> 'total')::bigint;
  r := api.filter_features(jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE'), 'attrType', 'LMK.LIFE.ZFSMOKE',
                                              'attrs', jsonb_build_array(jsonb_build_object('id', aid, 'min', 10))), 'viewer');
  t4 := (r ->> 'total')::bigint;
  o3 := COALESCE(t3 = 1 AND (SELECT bool_and((x ->> 'id')::bigint = pe) FROM jsonb_array_elements(api.filter_features(
          jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE'), 'towns', jsonb_build_array('66000010')), 'viewer') -> 'items') x), false);
  o4 := COALESCE(t4 = 1 AND (r -> 'items' -> 0 ->> 'id')::bigint = pc, false);
  -- (5)
  BEGIN
    PERFORM api.filter_features(jsonb_build_object('attrType', 'LMK.LIFE.ZFSMOKE', 'attrs', jsonb_build_array(jsonb_build_object('id', aid, 'min', 10))), 'guest');
    e_guest := '（沒擋）';
  EXCEPTION WHEN OTHERS THEN e_guest := SQLERRM;
  END;
  BEGIN
    PERFORM api.filter_features(jsonb_build_object('statuses', jsonb_build_array('inactive')), 'viewer');
    e_status := '（沒擋）';
  EXCEPTION WHEN OTHERS THEN e_status := SQLERRM;
  END;
  o5 := COALESCE(e_guest LIKE '%要登入%' AND e_status LIKE '%只能在編輯頁%', false);
  -- (6)
  opt_g := api.filter_options('guest');
  opt_e := api.filter_options('editor');
  o6 := COALESCE(NOT EXISTS (SELECT 1 FROM jsonb_array_elements(opt_g -> 'types') x WHERE x ->> 'code' = 'LMK.LIFE.ZFSMOKE.HID')
                 AND EXISTS (SELECT 1 FROM jsonb_array_elements(opt_e -> 'types') x WHERE x ->> 'code' = 'LMK.LIFE.ZFSMOKE.HID')
                 AND EXISTS (SELECT 1 FROM jsonb_array_elements(opt_g -> 'towns') x WHERE x ->> 'code' = '66000010')
                 AND opt_g -> 'statuses' = 'null'::jsonb AND jsonb_array_length(opt_e -> 'statuses') > 0, false);

  INSERT INTO t_result VALUES (248, '篩選工具：分類含細類與次要分類、不在地圖上顯示與歇業不列、範圍內排前面、行政區、屬性、狀態、權限、選項',
    COALESCE(o1 AND o2 AND o3 AND o4 AND o5 AND o6 AND o7, false),
    format('[%s] 檢視者 %s 筆、順序 %s（甲 %s 丙 %s 乙 %s）；編輯者 %s 筆；中區 %s 筆；屬性 %s 筆；次要分類 %s 筆 %s（庚 %s）；訪客屬性「%s」、檢視者狀態「%s」',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1),
                  left(COALESCE(o4::text, 'n'), 1), left(COALESCE(o5::text, 'n'), 1), left(COALESCE(o6::text, 'n'), 1),
                  left(COALESCE(o7::text, 'n'), 1)),
           t1, ord1, pa, pc, pb, t2, t3, t4, t7, ids7, pgg, left(e_guest, 20), left(e_status, 20)));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (248, '篩選工具', false, SQLERRM);
END $$;

-- 249. 篩選工具第二期（0092，決策紀錄第 37 條「第二期」）：畫面內符合的。沿用第 248 項的測試圖徵（依名稱找），範圍同第 248 項
--      （甲、丙、丁、己在內；乙、庚、戊在外）
--      (1) 檢視者、分類 ZFSMOKE：甲、丙 2 筆（丁不在地圖上顯示、己歇業、乙在外），小圓點 2 個、第一個是甲的座標；
--          「在畫面內」的兩種寫法（plan＝in、exists，0092 依情況選）都是這 2 筆
--      (2) 編輯者、狀態使用中＋停用：甲、丙、丁、己 4 筆
--      (3) maxIds＝1：超過上限（truncated、不給編號）；maxPoints＝1：編號照給、小圓點不給（pointsTruncated）
--      (4) 訪客送屬性條件、沒給範圍：擋
--      (5) 和清單一樣（條件共用 api.filter_where）：同條件的清單裡「範圍內」的就是這 2 筆
DO $$
DECLARE pa bigint; pc bigint; pd bigint; pf bigint; bb jsonb; r jsonb; ids1 bigint[]; ids1in bigint[]; ids1ex bigint[]; ids2 bigint[]; ids5 bigint[]; pts jsonb; r3a jsonb; r3b jsonb;
        e_guest text; e_bbox text; o1 boolean; o2 boolean; o3 boolean; o4 boolean; o5 boolean; lon0 float8; lat0 float8;
BEGIN
  IF to_regprocedure('api.filter_in_view(jsonb, text)') IS NULL THEN
    INSERT INTO t_result VALUES (249, '篩選：畫面內符合的', NULL, '0092 還沒套用（沒有 api.filter_in_view）');
    RETURN;
  END IF;
  SELECT id INTO pa FROM core.feature WHERE name = '冒煙篩選甲';
  SELECT id INTO pc FROM core.feature WHERE name = '冒煙篩選丙';
  SELECT id INTO pd FROM core.feature WHERE name = '冒煙篩選丁';
  SELECT id INTO pf FROM core.feature WHERE name = '冒煙篩選己';
  IF pa IS NULL THEN
    INSERT INTO t_result VALUES (249, '篩選：畫面內符合的', NULL, '第 248 項的測試圖徵沒有建立');
    RETURN;
  END IF;
  SELECT jsonb_build_array(ST_XMin(e), ST_YMin(e), ST_XMax(e), ST_YMax(e)), ST_X(c), ST_Y(c) INTO bb, lon0, lat0
  FROM ST_Transform(ST_MakeEnvelope(164950, 2461950, 165950, 2462050, 3826), 4326) e, ST_Transform(ST_SetSRID(ST_MakePoint(165000, 2462000), 3826), 4326) c;

  -- (1)
  r := api.filter_in_view(jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE'), 'bbox', bb), 'viewer');
  SELECT array_agg(x::bigint ORDER BY x::bigint) INTO ids1 FROM jsonb_array_elements_text(r -> 'ids') x;
  pts := r -> 'points';
  SELECT array_agg(x::bigint ORDER BY x::bigint) INTO ids1in
  FROM jsonb_array_elements_text(api.filter_in_view(jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE'), 'bbox', bb, 'plan', 'in'), 'viewer') -> 'ids') x;
  SELECT array_agg(x::bigint ORDER BY x::bigint) INTO ids1ex
  FROM jsonb_array_elements_text(api.filter_in_view(jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE'), 'bbox', bb, 'plan', 'exists'), 'viewer') -> 'ids') x;
  o1 := COALESCE(ids1 = (SELECT array_agg(v ORDER BY v) FROM unnest(ARRAY[pa, pc]) v) AND ids1in = ids1 AND ids1ex = ids1 AND NOT (r ->> 'truncated')::boolean
                 AND jsonb_array_length(pts) = 6
                 AND (pts ->> 0)::bigint = LEAST(pa, pc)
                 AND (LEAST(pa, pc) <> pa OR (abs((pts ->> 1)::float8 - lon0) < 1e-5 AND abs((pts ->> 2)::float8 - lat0) < 1e-5)), false);
  -- (2)
  r := api.filter_in_view(jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE'), 'statuses', jsonb_build_array('active', 'inactive'), 'bbox', bb), 'editor');
  SELECT array_agg(x::bigint ORDER BY x::bigint) INTO ids2 FROM jsonb_array_elements_text(r -> 'ids') x;
  o2 := COALESCE(ids2 = (SELECT array_agg(v ORDER BY v) FROM unnest(ARRAY[pa, pc, pd, pf]) v), false);
  -- (3)
  r3a := api.filter_in_view(jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE'), 'bbox', bb, 'maxIds', 1), 'viewer');
  r3b := api.filter_in_view(jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE'), 'bbox', bb, 'maxPoints', 1), 'viewer');
  o3 := COALESCE((r3a ->> 'truncated')::boolean AND r3a -> 'ids' = 'null'::jsonb
                 AND NOT (r3b ->> 'truncated')::boolean AND jsonb_array_length(r3b -> 'ids') = 2
                 AND r3b -> 'points' = 'null'::jsonb AND (r3b ->> 'pointsTruncated')::boolean, false);
  -- (4)
  BEGIN
    PERFORM api.filter_in_view(jsonb_build_object('attrType', 'LMK.LIFE.ZFSMOKE', 'levels', jsonb_build_array('elevated'), 'bbox', bb), 'guest');
    e_guest := '（沒擋）';
  EXCEPTION WHEN OTHERS THEN e_guest := SQLERRM;
  END;
  BEGIN
    PERFORM api.filter_in_view(jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE')), 'viewer');
    e_bbox := '（沒擋）';
  EXCEPTION WHEN OTHERS THEN e_bbox := SQLERRM;
  END;
  o4 := COALESCE(e_guest LIKE '%要登入%' AND e_bbox LIKE '%地圖範圍%', false);
  -- (5)
  SELECT array_agg((x ->> 'id')::bigint ORDER BY (x ->> 'id')::bigint) INTO ids5
  FROM jsonb_array_elements(api.filter_features(jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZFSMOKE'),
         'view', jsonb_build_object('bbox', bb, 'center', jsonb_build_array(lon0, lat0))), 'viewer') -> 'items') x
  WHERE (x ->> 'inView')::boolean;
  o5 := COALESCE(ids5 = ids1, false);

  INSERT INTO t_result VALUES (249, '篩選：畫面內符合的（範圍、不在地圖上顯示與歇業、編輯者的狀態、上限、權限、和清單一致）',
    COALESCE(o1 AND o2 AND o3 AND o4 AND o5, false),
    format('[%s] 檢視者 %s（in %s、exists %s；甲 %s 丙 %s）、小圓點 %s；編輯者 %s；上限 %s／%s；訪客「%s」、沒範圍「%s」；清單的範圍內 %s',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1),
                  left(COALESCE(o4::text, 'n'), 1), left(COALESCE(o5::text, 'n'), 1)),
           ids1, ids1in, ids1ex, pa, pc, left(pts::text, 60), ids2, r3a ->> 'truncated', r3b ->> 'pointsTruncated', left(e_guest, 20), left(e_bbox, 20), ids5));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (249, '篩選：畫面內符合的', false, SQLERRM);
END $$;

-- 250～253. 依密度決定出現級（0093，決策紀錄第 38 條）。測試分類 LMK.LIFE.ZDSMOKE：出現級 15、名稱級 16，最早 12、最晚 16、名稱最晚 17。
--   海上 P0＝(170000, 2470000)（TWD97）：
--   甲 P0 「冒煙密甲」(4 字) 排序 1、乙 P0+(1,0)「冒煙密乙」(4) 排序 2、丙 P0+(2,0)「密丙」(2) 排序 3、丁 P0+(0,1)「密丁」(2) 排序 4、
--   己 P0+(1,1)「密己」(2) 重要地標 z11／名稱 z11；庚 P0+(0,−20000)「密庚」排序 1、辛 P0+(3,−20000)「密辛」排序 2；戊 P0+(−40000,0)「密戊」排序 5。
--   參數（本項起整個交易都用）：格子 256 px、圖示 2、字數 6、名稱字級 12、排擠距離 56 px。
--   預期（tools/analysis/density_sim.py 的 grid()、dist() 同一組輸入的結果，圖示級／名稱級）：
--             甲     乙     丙     丁     庚     辛     戊
--   格子＊   12/12  16/17  16/17  16/17  12/12  12/12  12/12   ＊名稱只算字數（字級 0）
--   格子     12/17  16/17  16/17  16/17  12/12  12/17  12/12
--   距離     16/17  16/17  16/17  16/17  12/12  16/17  12/12
--   甲乙丙丁己、庚辛各在 z12～z16 的同一格（不在同一格時記無法驗證：要換測試的位置）。
CREATE FUNCTION pg_temp.zd_lmk(nm text, dx double precision, dy double precision, rk smallint) RETURNS bigint LANGUAGE plpgsql AS $f$
DECLARE f bigint; g bigint;
BEGIN
  INSERT INTO core.feature (name, status, display_rank) VALUES (nm, 'active', rk) RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'LMK.LIFE.ZDSMOKE', true);
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(170000 + dx, 2470000 + dy), 3826)), 'osm') RETURNING id INTO g;
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'anchor');
  RETURN f;
END $f$;
-- 依名稱找測試圖徵
CREATE FUNCTION pg_temp.zd(nm text) RETURNS bigint LANGUAGE sql AS $f$
  SELECT f.id FROM core.feature f JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary AND fc.type_code = 'LMK.LIFE.ZDSMOKE'
  WHERE f.name = nm
$f$;
CREATE FUNCTION pg_temp.zd_ids() RETURNS bigint[] LANGUAGE sql AS $f$
  SELECT array_agg(f.id ORDER BY f.id) FROM core.feature f
  JOIN core.feature_class fc ON fc.feature_id = f.id AND fc.is_primary AND fc.type_code = 'LMK.LIFE.ZDSMOKE'
$f$;
-- 各筆的「圖示級/名稱級」，依甲乙丙丁庚辛戊排
CREATE FUNCTION pg_temp.zd_fmt(r jsonb) RETURNS text LANGUAGE sql AS $f$
  SELECT string_agg(COALESCE(r ->> pg_temp.zd(n)::text, '-'), ' ' ORDER BY o)
  FROM unnest(ARRAY['冒煙密甲', '冒煙密乙', '密丙', '密丁', '密庚', '密辛', '密戊']) WITH ORDINALITY u(n, o)
$f$;
CREATE FUNCTION pg_temp.zd_run(p_algo int, p_params jsonb) RETURNS jsonb LANGUAGE sql AS $f$
  SELECT jsonb_object_agg(c.feature_id::text, c.min_zoom || '/' || c.label_min_zoom)
  FROM core.density_compute(p_algo, p_params, pg_temp.zd_ids()) c
$f$;

-- 250. 關閉時照分類規則；新欄位；字數、字寬
DO $$
DECLARE a bigint; e bigint; lp record; le record; bad text; o1 boolean; o2 boolean; o3 boolean; o4 boolean;
        k1 text; k2 text; err text;
BEGIN
  IF to_regclass('core.feature_zoom_auto') IS NULL THEN
    INSERT INTO t_result VALUES (250, '依密度決定出現級', NULL, '0093 還沒套用');
    RETURN;
  END IF;
  PERFORM set_config('fgis.source', 'test:smoke', true);
  PERFORM set_config('fgis.user', 'smoke.admin', true);
  INSERT INTO core.feature_type (code, parent_code, name_zh, default_link, allowed_geom) VALUES
    ('LMK.LIFE.ZDSMOKE', 'LMK.LIFE', '冒煙密度測試', 'located_in', '{}');
  INSERT INTO core.feature_type_display (type_code, role, tile_layer, min_zoom, max_zoom, sort_key, label_min_zoom,
                                         auto_min_zoom, auto_max_zoom, auto_label_max_zoom)
  VALUES ('LMK.LIFE.ZDSMOKE', 'anchor', 'landmark_point', 15, 24, 100, 16, 12, 16, 17);
  UPDATE core.app_setting SET value = CASE key WHEN 'map.density_grid_px' THEN 256 WHEN 'map.density_grid_icons' THEN 2
    WHEN 'map.density_grid_chars' THEN 6 WHEN 'map.density_label_px' THEN 12 WHEN 'map.density_dist_px' THEN 56 WHEN 'map.density_algo' THEN 0 END
  WHERE key IN ('map.density_grid_px', 'map.density_grid_icons', 'map.density_grid_chars', 'map.density_label_px', 'map.density_dist_px', 'map.density_algo');
  a := pg_temp.zd_lmk('冒煙密甲', 0, 0, 1::smallint);
  PERFORM pg_temp.zd_lmk('冒煙密乙', 1, 0, 2::smallint);
  PERFORM pg_temp.zd_lmk('密丙', 2, 0, 3::smallint);
  PERFORM pg_temp.zd_lmk('密丁', 0, 1, 4::smallint);
  e := pg_temp.zd_lmk('密己', 1, 1, 9::smallint);
  PERFORM pg_temp.zd_lmk('密庚', 0, -20000, 1::smallint);
  PERFORM pg_temp.zd_lmk('密辛', 3, -20000, 2::smallint);
  PERFORM pg_temp.zd_lmk('密戊', -40000, 0, 5::smallint);
  INSERT INTO core.featured_landmark (feature_id, min_zoom, label_min_zoom, reason) VALUES (e, 11, 11, '冒煙測試：密度');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;

  -- (1) 關閉：照分類的出現級、名稱級；依密度的範圍照樣給（重要地標沒有）
  SELECT * INTO lp FROM pub.landmark_point WHERE id = a;
  SELECT * INTO le FROM pub.landmark_point WHERE id = e;
  o1 := COALESCE(lp.min_zoom = 15 AND lp.label_min_zoom = 16 AND lp.density_min_zoom = 12 AND lp.density_max_zoom = 16
                 AND lp.density_label_max_zoom = 17 AND le.min_zoom = 11 AND le.label_min_zoom = 11 AND le.density_max_zoom IS NULL, false);
  -- (2) 地標主點的顯示設定都有範圍，而且最早 ≤ 最晚 ≤ 名稱最晚
  SELECT string_agg(type_code, '、') INTO bad FROM core.feature_type_display
  WHERE role = 'anchor' AND tile_layer = 'landmark_point' AND (type_code = 'LMK' OR type_code LIKE 'LMK.%') AND min_zoom <= 17
    AND NOT COALESCE(auto_min_zoom <= auto_max_zoom AND auto_max_zoom <= auto_label_max_zoom AND auto_min_zoom >= 11, false);
  o2 := bad IS NULL;
  -- (3) 字數、字寬：空白不算、半形 0.5、全形 1
  o3 := core.label_chars('7-ELEVEN 統一') = 10 AND core.label_width('7-ELEVEN 統一') = 6.0
        AND core.label_chars(' 臺中　車站 ') = 4 AND core.label_width('ＡＢ c') = 2.5 AND core.label_chars(NULL) = 0;
  -- (4) 後台替細類另設顯示設定（admin.set_type_display 新增一列）：照公式補範圍（出現 15、名稱 16 → 13～16、名稱 17）；
  --     再改出現級（更新那一列；改晚不改早，免得圖層門檻變低影響第 251 項）：已有的範圍不動
  INSERT INTO core.feature_type (code, parent_code, name_zh, default_link, allowed_geom) VALUES
    ('LMK.LIFE.ZDSMOKE.ZDKID', 'LMK.LIFE.ZDSMOKE', '冒煙密度細類', 'located_in', '{}');
  err := pg_temp.app($q$SELECT admin.set_type_display('LMK.LIFE.ZDSMOKE.ZDKID', 'anchor', 15::smallint, 24::smallint, 16::smallint, 100::smallint)$q$, 'smoke.admin');
  SELECT concat_ws('/', auto_min_zoom, auto_max_zoom, auto_label_max_zoom) INTO k1
  FROM core.feature_type_display WHERE type_code = 'LMK.LIFE.ZDSMOKE.ZDKID' AND role = 'anchor';
  err := concat_ws('；', err, pg_temp.app($q$SELECT admin.set_type_display('LMK.LIFE.ZDSMOKE.ZDKID', 'anchor', 16::smallint, 24::smallint, 17::smallint, 100::smallint)$q$, 'smoke.admin'));
  SELECT concat_ws('/', auto_min_zoom, auto_max_zoom, auto_label_max_zoom) INTO k2
  FROM core.feature_type_display WHERE type_code = 'LMK.LIFE.ZDSMOKE.ZDKID' AND role = 'anchor';
  o4 := COALESCE(NULLIF(err, '') IS NULL AND k1 = '13/16/17' AND k2 = '13/16/17', false);

  INSERT INTO t_result VALUES (250, '依密度：關閉時照分類規則、依密度的範圍、地標分類都有範圍（後台另設的細類補上）、字數與字寬',
    COALESCE(o1 AND o2 AND o3 AND o4, false),
    format('[%s] 甲 %s/%s 範圍 %s～%s 名稱 %s；己 %s/%s；沒有範圍的分類 %s；字寬 %s、%s；另設細類 %s → 改出現級後 %s%s',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1), left(COALESCE(o4::text, 'n'), 1)),
           lp.min_zoom, lp.label_min_zoom, lp.density_min_zoom, lp.density_max_zoom, lp.density_label_max_zoom,
           le.min_zoom, le.label_min_zoom, COALESCE(bad, '無'), core.label_width('7-ELEVEN 統一'), core.label_width('ＡＢ c'),
           COALESCE(NULLIF(k1, ''), '（空白）'), COALESCE(NULLIF(k2, ''), '（空白）'), COALESCE('；錯誤 ' || NULLIF(err, ''), '')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (250, '依密度：關閉時照分類規則', false, SQLERRM);
END $$;

-- 252. 兩種算法（先跑：251 要用它的結果）
DO $$
DECLARE same boolean; z int; cells int; g0 text; g1 text; d1 text; o1 boolean; o2 boolean; o3 boolean;
BEGIN
  IF pg_temp.zd('冒煙密甲') IS NULL THEN
    INSERT INTO t_result VALUES (252, '依密度：兩種算法', NULL, '第 250 項沒有建好測試資料');
    RETURN;
  END IF;
  -- 前提：甲乙丙丁己、庚辛在 z12～z16 各在同一個 256 px 的格子
  same := true;
  FOR z IN 12..16 LOOP
    SELECT count(DISTINCT (floor((i.x + 20037508.342789244) / (256 * (2 * 20037508.342789244) / (256 * power(2, z)))),
                           floor((20037508.342789244 - i.y) / (256 * (2 * 20037508.342789244) / (256 * power(2, z))))))
    INTO cells FROM core.density_inputs(pg_temp.zd_ids()) i
    WHERE i.label IN ('冒煙密甲', '冒煙密乙', '密丙', '密丁', '密己');
    same := same AND cells = 1;
    SELECT count(DISTINCT (floor((i.x + 20037508.342789244) / (256 * (2 * 20037508.342789244) / (256 * power(2, z)))),
                           floor((20037508.342789244 - i.y) / (256 * (2 * 20037508.342789244) / (256 * power(2, z))))))
    INTO cells FROM core.density_inputs(pg_temp.zd_ids()) i WHERE i.label IN ('密庚', '密辛');
    same := same AND cells = 1;
  END LOOP;
  IF NOT same THEN
    INSERT INTO t_result VALUES (252, '依密度：兩種算法', NULL, '測試點跨了格子邊界（要換 P0）');
    RETURN;
  END IF;
  g0 := pg_temp.zd_fmt(pg_temp.zd_run(1, jsonb_build_object('grid_px', 256, 'grid_icons', 2, 'grid_chars', 6, 'label_px', 0)));
  g1 := pg_temp.zd_fmt(pg_temp.zd_run(1, jsonb_build_object('grid_px', 256, 'grid_icons', 2, 'grid_chars', 6, 'label_px', 12)));
  d1 := pg_temp.zd_fmt(pg_temp.zd_run(2, jsonb_build_object('dist_px', 56, 'label_px', 12)));
  o1 := g0 = '12/12 16/17 16/17 16/17 12/12 12/12 12/12';
  o2 := g1 = '12/17 16/17 16/17 16/17 12/12 12/17 12/12';
  o3 := d1 = '16/17 16/17 16/17 16/17 12/12 16/17 12/12';
  INSERT INTO t_result VALUES (252, '依密度：格子配額（只算字數、名稱不重疊）與排擠距離的結果（甲乙丙丁庚辛戊）',
    COALESCE(o1 AND o2 AND o3, false),
    format('[%s] 格子＊ %s；格子 %s；距離 %s',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1)), g0, g1, d1));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (252, '依密度：兩種算法', false, SQLERRM);
END $$;

-- 251. 地圖讀密度結果：打開（格子配額）時讀結果、己（重要地標）照設定；關閉時照分類；換成排擠距離（結果是格子的）時用最晚級；
--      z12 的圖磚有戊（依密度提前到 z12，走低比例尺路徑或一般路徑）
DO $$
DECLARE r jsonb; a bigint; b bigint; e bigint; f bigint; on1 text; off0 text; alg2 text; base int; n int; fx double precision; fy double precision;
        tile bytea; has_f boolean; o1 boolean; o2 boolean; o3 boolean; o4 boolean;
BEGIN
  a := pg_temp.zd('冒煙密甲'); b := pg_temp.zd('冒煙密乙'); e := pg_temp.zd('密己'); f := pg_temp.zd('密戊');
  IF a IS NULL THEN
    INSERT INTO t_result VALUES (251, '依密度：地圖讀結果', NULL, '第 250 項沒有建好測試資料');
    RETURN;
  END IF;
  r := core.density_recompute('test', pg_temp.zd_ids(), 1);
  UPDATE core.app_setting SET value = 1 WHERE key = 'map.density_algo';
  SELECT string_agg(lp.min_zoom || '/' || lp.label_min_zoom, ' ' ORDER BY array_position(ARRAY[a, b, e, f], lp.id)) INTO on1
  FROM pub.landmark_point lp WHERE lp.id IN (a, b, e, f);
  SELECT base_min_zoom INTO base FROM pub.tile_layer_zoom WHERE tile_layer = 'landmark_point';
  SELECT i.x, i.y INTO fx, fy FROM core.density_inputs(ARRAY[f]) i;
  tile := pub.tile_landmark_point(12, floor((fx + 20037508.342789244) / (2 * 20037508.342789244 / 4096))::int,
                                      floor((20037508.342789244 - fy) / (2 * 20037508.342789244 / 4096))::int);
  has_f := position(convert_to('密戊', 'UTF8') IN COALESCE(tile, ''::bytea)) > 0;
  UPDATE core.app_setting SET value = 0 WHERE key = 'map.density_algo';
  SELECT string_agg(lp.min_zoom || '/' || lp.label_min_zoom, ' ' ORDER BY array_position(ARRAY[a, b, e, f], lp.id)) INTO off0
  FROM pub.landmark_point lp WHERE lp.id IN (a, b, e, f);
  UPDATE core.app_setting SET value = 2 WHERE key = 'map.density_algo';
  SELECT string_agg(lp.min_zoom || '/' || lp.label_min_zoom, ' ' ORDER BY array_position(ARRAY[a, b, e, f], lp.id)) INTO alg2
  FROM pub.landmark_point lp WHERE lp.id IN (a, b, e, f);
  UPDATE core.app_setting SET value = 0 WHERE key = 'map.density_algo';
  -- 甲乙己戊
  o1 := on1 = '12/17 16/17 11/11 12/12';
  o2 := off0 = '15/16 15/16 11/11 15/16';
  o3 := alg2 = '16/17 16/17 11/11 16/17';
  o4 := has_f;
  INSERT INTO t_result VALUES (251, '依密度：地圖讀目前算法的結果（甲乙己戊）、關閉照分類、別的算法的結果不用、z12 圖磚有提前的',
    COALESCE(o1 AND o2 AND o3 AND o4, false),
    format('[%s] 格子 %s；關閉 %s；距離 %s；z12 圖磚有戊 %s（一般路徑門檻 z%s）；重算 %s',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1),
                  left(COALESCE(o4::text, 'n'), 1)), on1, off0, alg2, has_f, base, r));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (251, '依密度：地圖讀結果', false, SQLERRM);
END $$;

-- 253. 重算只寫有變的、刪掉已不在地圖上的、記一筆；關閉時不指定算法要擋
DO $$
DECLARE r1 jsonb; r2 jsonb; f bigint; n_runs int; has_f boolean; e_off text; o1 boolean; o2 boolean; o3 boolean;
BEGIN
  f := pg_temp.zd('密戊');
  IF f IS NULL THEN
    INSERT INTO t_result VALUES (253, '依密度：重算', NULL, '第 250 項沒有建好測試資料');
    RETURN;
  END IF;
  -- 第 251 項已用同樣的參數算過一次
  r1 := core.density_recompute('test', pg_temp.zd_ids(), 1);
  UPDATE core.feature SET status = 'inactive' WHERE id = f;
  r2 := core.density_recompute('test', pg_temp.zd_ids(), 1);
  has_f := EXISTS (SELECT 1 FROM core.feature_zoom_auto WHERE feature_id = f);
  SELECT count(*) INTO n_runs FROM core.density_run WHERE source = 'test' AND finished_at IS NOT NULL;
  BEGIN
    PERFORM core.density_recompute('test', pg_temp.zd_ids());
    e_off := '（沒擋）';
  EXCEPTION WHEN OTHERS THEN e_off := SQLERRM;
  END;
  o1 := (r1 ->> 'changed')::int = 0 AND (r1 ->> 'computed')::int = 7;
  o2 := (r2 ->> 'changed')::int = 1 AND (r2 ->> 'deleted')::int = 1 AND NOT has_f;
  o3 := n_runs >= 3 AND e_off LIKE '%關閉%';
  INSERT INTO t_result VALUES (253, '依密度：重算只寫有變的、刪掉已歇業的、記紀錄、關閉時要指定算法',
    COALESCE(o1 AND o2 AND o3, false),
    format('[%s] 第二次 %s；戊歇業後 %s（還有結果 %s）；紀錄 %s 筆；關閉「%s」',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1)),
           r1 - 'icon_zoom' - 'seconds', r2 - 'icon_zoom' - 'seconds', has_f, n_runs, left(e_off, 30)));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (253, '依密度：重算', false, SQLERRM);
END $$;

-- 254. 圖磚函式的規劃設定（0094）：回傳 bytea 的 pub.tile_* 全部 jit = off。
--      估計成本過了 jit_above_cost 就每張先 JIT 編譯（0093 部署後地標點 z16 0.02 → 0.8 s，其中 0.7 s 是編譯），不報錯；
--      CREATE OR REPLACE FUNCTION 會整組取代 SET 子句，改寫圖磚函式時漏帶就會無聲變慢，所以查目錄（同第 151 項）。
--      pub.tile_query_box 不在內（回傳幾何，要內嵌進圖磚的查詢，不能有 SET）
INSERT INTO t_result
SELECT 254, '圖磚函式 pub.tile_* 全部設了 jit = off',
       count(*) > 0 AND bool_and(COALESCE('jit=off' = ANY (p.proconfig), false))
         AND NOT EXISTS (SELECT 1 FROM pg_proc q WHERE q.oid = 'pub.tile_query_box(integer, integer, integer)'::regprocedure
                         AND q.proconfig IS NOT NULL),
       format('%s 支；沒關的：%s', count(*),
              COALESCE(string_agg(p.proname, '、') FILTER (WHERE NOT COALESCE('jit=off' = ANY (p.proconfig), false)), '（無）'))
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname IN ('pub', 'tile') AND p.proname LIKE 'tile\_%' AND p.prorettype = 'bytea'::regtype;  -- 0100：計算用的在 tile

-- 255. 依密度的後台（0095）：套用＝存參數並整批重算、記一筆（有分類範圍的指紋）；參數或分類範圍改過才提示要整批重算
--      （改回原值就不提示）；改分類範圍、三個空白回到預設公式、不合規則的擋下；預覽不寫入（結果表、重算紀錄、參數都不變）、
--      變了幾筆與另外算的相同；超出上下限的參數擋下；重算紀錄最新的在前。
--      參數用第 250 項設的（格子 256、圖示 2、字數 6、字級 12、距離 56）；套用會整批重算全市（約 3 秒）
DO $$
DECLARE r jsonb; st0 jsonb; st1 jsonb; st2 jsonb; st3 jsonb; pv jsonb; run0 bigint; run1 bigint; nrun_pv int; md_pv text; md_pv2 text;
        icons0 numeric; d record; d2 record; e_bad text; e_type text; e_param text; n_chg bigint; top_run bigint;
        o1 boolean; o2 boolean; o3 boolean; o4 boolean; o5 boolean; o6 boolean; o7 boolean; o8 boolean;
BEGIN
  IF to_regprocedure('admin.density_apply(integer, jsonb)') IS NULL THEN
    INSERT INTO t_result VALUES (255, '依密度的後台', NULL, '0095 還沒套用');
    RETURN;
  END IF;
  IF pg_temp.zd('冒煙密甲') IS NULL THEN
    INSERT INTO t_result VALUES (255, '依密度的後台', NULL, '第 250 項沒有建好測試資料');
    RETURN;
  END IF;
  PERFORM set_config('fgis.user', 'smoke.admin', true);
  SELECT COALESCE(max(id), 0) INTO run0 FROM core.density_run;
  -- 1. 套用（算法、參數照現在的）→ 整批重算、記一筆、不需要再重算
  r := admin.density_apply(1, '{}');
  SELECT max(id) INTO run1 FROM core.density_run;
  st0 := admin.density_status();
  o1 := (r ->> 'run')::bigint = run1 AND run1 > run0 AND (st0 ->> 'algo')::int = 1 AND NOT (st0 ->> 'needsRecompute')::boolean
        AND (SELECT ranges_md5 = core.density_ranges_md5() AND scope_ids IS NULL AND source = 'manual' FROM core.density_run WHERE id = run1);
  -- 2. 改參數 → 要重算（參數改過）；改回原值 → 不用
  SELECT value INTO icons0 FROM core.app_setting WHERE key = 'map.density_grid_icons';
  PERFORM admin.set_setting('map.density_grid_icons', icons0 + 1);
  st1 := admin.density_status();
  PERFORM admin.set_setting('map.density_grid_icons', icons0);
  st2 := admin.density_status();
  o2 := (st1 ->> 'needsRecompute')::boolean AND st1 -> 'reasons' ? '參數改過' AND NOT (st2 ->> 'needsRecompute')::boolean;
  -- 3. 改分類範圍 → 寫進去、要重算（分類的範圍改過）；三個空白 → 回到預設公式（出現級 15、名稱級 16 → 13／16／17）
  PERFORM admin.set_type_density('LMK.LIFE.ZDSMOKE', 'anchor', 14::smallint, 15::smallint, 16::smallint);
  SELECT auto_min_zoom, auto_max_zoom, auto_label_max_zoom INTO d FROM core.feature_type_display
  WHERE type_code = 'LMK.LIFE.ZDSMOKE' AND role = 'anchor';
  st3 := admin.density_status();
  o3 := (st3 ->> 'needsRecompute')::boolean AND st3 -> 'reasons' ? '分類的範圍改過';
  o4 := (d.auto_min_zoom, d.auto_max_zoom, d.auto_label_max_zoom) = (14, 15, 16)
        AND EXISTS (SELECT 1 FROM core.v_type_display_resolved WHERE type_code = 'LMK.LIFE.ZDSMOKE' AND role = 'anchor' AND auto_max_zoom = 15);
  PERFORM admin.set_type_density('LMK.LIFE.ZDSMOKE', 'anchor', NULL, NULL, NULL);
  SELECT auto_min_zoom, auto_max_zoom, auto_label_max_zoom INTO d2 FROM core.feature_type_display
  WHERE type_code = 'LMK.LIFE.ZDSMOKE' AND role = 'anchor';
  BEGIN
    PERFORM admin.set_type_density('LMK.LIFE.ZDSMOKE', 'anchor', 16::smallint, 15::smallint, 17::smallint);
    e_bad := '（沒擋）';
  EXCEPTION WHEN OTHERS THEN e_bad := SQLERRM;
  END;
  BEGIN
    PERFORM admin.set_type_density('TRN', 'centerline', 12::smallint, 14::smallint, 15::smallint);
    e_type := '（沒擋）';
  EXCEPTION WHEN OTHERS THEN e_type := SQLERRM;
  END;
  o5 := (d2.auto_min_zoom, d2.auto_max_zoom, d2.auto_label_max_zoom) = (13, 16, 17)
        AND e_bad LIKE '%最早 ≤ 最晚%' AND e_type LIKE '%不依密度%';
  -- 4. 預覽（只算測試點，每格圖示 1）：不寫入；變了幾筆與另外算的相同
  SELECT md5(string_agg(format('%s/%s/%s/%s', feature_id, min_zoom, label_min_zoom, algo), ',' ORDER BY feature_id)) INTO md_pv
  FROM core.feature_zoom_auto;
  SELECT count(*) INTO nrun_pv FROM core.density_run;
  pv := admin.density_preview(1, '{"grid_icons": 1}', pg_temp.zd_ids());
  SELECT md5(string_agg(format('%s/%s/%s/%s', feature_id, min_zoom, label_min_zoom, algo), ',' ORDER BY feature_id)) INTO md_pv2
  FROM core.feature_zoom_auto;
  SELECT count(*) INTO n_chg
  FROM core.density_compute(1, admin._density_params('{"grid_icons": 1}'), pg_temp.zd_ids()) c
  JOIN pub.landmark_point lp ON lp.id = c.feature_id
  WHERE (lp.min_zoom, COALESCE(lp.label_min_zoom, lp.min_zoom)) IS DISTINCT FROM (c.min_zoom, c.label_min_zoom);
  o6 := md_pv = md_pv2 AND nrun_pv = (SELECT count(*) FROM core.density_run)
        AND (SELECT value FROM core.app_setting WHERE key = 'map.density_grid_icons') = icons0;
  o7 := (pv ->> 'changed')::bigint = n_chg AND n_chg > 0 AND jsonb_array_length(pv -> 'changes') = n_chg
        AND (SELECT sum((z ->> 'iconsNow')::int) = sum((z ->> 'iconsNew')::int) FROM jsonb_array_elements(pv -> 'zoom') z);
  -- 5. 超出上下限的參數擋下；重算紀錄最新的在前
  BEGIN
    PERFORM admin.density_preview(1, '{"grid_icons": 0}', pg_temp.zd_ids());
    e_param := '（沒擋）';
  EXCEPTION WHEN OTHERS THEN e_param := SQLERRM;
  END;
  SELECT id INTO top_run FROM admin.density_runs(5) LIMIT 1;
  o8 := e_param LIKE '%超出範圍%' AND top_run = run1;
  INSERT INTO t_result VALUES (255, '依密度的後台：套用重算、需不需要整批重算、改分類範圍、預覽不寫入、參數範圍、重算紀錄',
    COALESCE(o1 AND o2 AND o3 AND o4 AND o5 AND o6 AND o7 AND o8, false),
    format('[%s] 套用 %s；改參數 %s→%s；改範圍 %s %s／回預設 %s；擋 %s｜%s；預覽變 %s（另算 %s）、寫入 %s；參數 %s；最新紀錄 %s',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1),
                  left(COALESCE(o4::text, 'n'), 1), left(COALESCE(o5::text, 'n'), 1), left(COALESCE(o6::text, 'n'), 1),
                  left(COALESCE(o7::text, 'n'), 1), left(COALESCE(o8::text, 'n'), 1)),
           r - 'icon_zoom' - 'seconds', st1 -> 'reasons', st2 ->> 'needsRecompute', st3 -> 'reasons', concat_ws('/', d.auto_min_zoom, d.auto_max_zoom, d.auto_label_max_zoom), concat_ws('/', d2.auto_min_zoom, d2.auto_max_zoom, d2.auto_label_max_zoom),
           left(e_bad, 20), left(e_type, 20), pv ->> 'changed', n_chg, md_pv IS DISTINCT FROM md_pv2, left(e_param, 20), top_run));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (255, '依密度的後台', false, SQLERRM);
END $$;

-- 256. 重要地標的問題（0095）：
--      打開依密度時和分類的範圍比（測試分類 13／16／17、出現級 15、名稱級 16）：
--        甲 z16＝最晚級 → 沒有作用（關閉時 16 > 15 → 延後）；乙 z14 落在範圍裡 → 不判斷；丙 z17 > 最晚級 → 延後；
--        丁只提前名稱到 16 → 不判斷（關閉時 16 ≥ 名稱級 16 → 沒有作用）
--      太擠（P0+(0,−80000) 相距 2 公尺的兩個重要地標，z13 出現；每格圖示 2）：一格被占滿只列 z16 那一群、貼太近列 z13 那一對；
--      遠處的 P0+(0,−100000) 不在任何一群
DO $$
DECLARE y1 bigint; y2 bigint; y3 bigint; y4 bigint; x1 bigint; x2 bigint; x3 bigint; on1 text; off0 text;
        c_cell text; c_close text; c_x3 int; n_kinds int; o1 boolean; o2 boolean; o3 boolean; o4 boolean;
BEGIN
  IF to_regprocedure('admin.featured_crowded()') IS NULL THEN
    INSERT INTO t_result VALUES (256, '重要地標的問題（依密度）', NULL, '0095 還沒套用');
    RETURN;
  END IF;
  IF pg_temp.zd('冒煙密甲') IS NULL THEN
    INSERT INTO t_result VALUES (256, '重要地標的問題（依密度）', NULL, '第 250 項沒有建好測試資料');
    RETURN;
  END IF;
  PERFORM set_config('fgis.user', 'smoke.admin', true);
  -- 範圍回到預設公式（第 255 項做過，這裡再設一次，單獨跑也成立）
  PERFORM admin.set_type_density('LMK.LIFE.ZDSMOKE', 'anchor', NULL, NULL, NULL);
  y1 := pg_temp.zd_lmk('冒煙重甲', 0, -120000, 1::smallint);
  y2 := pg_temp.zd_lmk('冒煙重乙', 30000, -120000, 1::smallint);
  y3 := pg_temp.zd_lmk('冒煙重丙', 60000, -120000, 1::smallint);
  y4 := pg_temp.zd_lmk('冒煙重丁', 90000, -120000, 1::smallint);
  x1 := pg_temp.zd_lmk('冒煙擠一', 0, -80000, 1::smallint);
  x2 := pg_temp.zd_lmk('冒煙擠二', 2, -80000, 1::smallint);
  x3 := pg_temp.zd_lmk('冒煙擠三', 0, -100000, 1::smallint);
  INSERT INTO core.featured_landmark (feature_id, min_zoom, label_min_zoom, reason) VALUES
    (y1, 16, NULL, '冒煙'), (y2, 14, NULL, '冒煙'), (y3, 17, NULL, '冒煙'), (y4, NULL, 16, '冒煙'),
    (x1, 13, NULL, '冒煙'), (x2, 13, NULL, '冒煙'), (x3, 13, NULL, '冒煙');
  UPDATE core.app_setting SET value = 1 WHERE key = 'map.density_algo';
  SELECT string_agg(COALESCE(x.issue, '-'), ' ' ORDER BY array_position(ARRAY[y1, y2, y3, y4], x.feature_id)) INTO on1
  FROM admin.v_featured x WHERE x.feature_id IN (y1, y2, y3, y4);
  UPDATE core.app_setting SET value = 0 WHERE key = 'map.density_algo';
  SELECT string_agg(COALESCE(x.issue, '-'), ' ' ORDER BY array_position(ARRAY[y1, y2, y3, y4], x.feature_id)) INTO off0
  FROM admin.v_featured x WHERE x.feature_id IN (y1, y2, y3, y4);
  o1 := on1 = 'no_effect - later -';
  o2 := off0 = 'later - later no_effect';
  -- 太擠（每格圖示 2、距離 56 px：第 250 項設的）
  SELECT string_agg(c.zoom::text, ',' ORDER BY c.zoom) INTO c_cell FROM admin.featured_crowded() c
  WHERE c.kind = 'crowded_cell' AND c.feature_ids = ARRAY[x1, x2];
  SELECT string_agg(c.zoom::text, ',' ORDER BY c.zoom) INTO c_close FROM admin.featured_crowded() c
  WHERE c.kind = 'crowded_close' AND c.feature_ids = ARRAY[x1, x2];
  SELECT count(*) INTO c_x3 FROM admin.featured_crowded() c WHERE x3 = ANY (c.feature_ids);
  SELECT count(DISTINCT kind) INTO n_kinds FROM admin.featured_issues() WHERE kind IN ('crowded_cell', 'crowded_close') AND n > 0;
  o3 := c_cell = '16' AND c_close = '13' AND c_x3 = 0;
  o4 := n_kinds = 2;
  INSERT INTO t_result VALUES (256, '重要地標：打開依密度時和分類範圍比；太擠（一格被占滿、貼太近）',
    COALESCE(o1 AND o2 AND o3 AND o4, false),
    format('[%s] 打開（甲乙丙丁）%s；關閉 %s；占滿 z%s、貼太近 z%s、遠處的在 %s 群；問題清單的太擠 %s 種',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1),
                  left(COALESCE(o4::text, 'n'), 1)), on1, off0, c_cell, c_close, c_x3, n_kinds));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (256, '重要地標的問題（依密度）', false, SQLERRM);
END $$;

-- 257. 局部重算（0096）：只算變了的地標所在的 z11 格子（連同周邊一圈一起算），只寫範圍內的結果；範圍內的結果與整批相同；
--      快照跟著更新（再算一次沒有變動）；歇業的刪掉結果。測試點：庚、辛同一格（第 252 項）；「密鄰」放在庚右邊那一格的正中央（周邊，
--      會一起算但不寫：先把它的結果改成假的 17／17，局部重算後要還在——結果相同時資料庫本來就不改寫，不這樣抓不到「周邊也寫」）
DO $$
DECLARE a bigint; g bigint; s bigint; nb bigint; r0 jsonb; r1 jsonb; r2 jsonb; r3 jsonb; nb_z text; bad int; has_s boolean; snap_s boolean;
        w constant double precision := 20037508.342789244; cs double precision; gx double precision; gy double precision; tx double precision; ty double precision;
        o1 boolean; o2 boolean; o3 boolean; o4 boolean; o5 boolean;
BEGIN
  IF to_regprocedure('core.density_recompute_near(text, integer)') IS NULL THEN
    INSERT INTO t_result VALUES (257, '依密度：局部重算', NULL, '0096 還沒套用');
    RETURN;
  END IF;
  a := pg_temp.zd('冒煙密甲'); g := pg_temp.zd('密庚'); s := pg_temp.zd('密辛');
  IF a IS NULL OR g IS NULL OR s IS NULL THEN
    INSERT INTO t_result VALUES (257, '依密度：局部重算', NULL, '第 250 項沒有建好測試資料');
    RETURN;
  END IF;
  PERFORM set_config('fgis.user', 'smoke.admin', true);
  UPDATE core.app_setting SET value = 1 WHERE key = 'map.density_algo';
  -- 密鄰：庚所在 z11 格子（格子配額的格子）右邊那一格的正中央
  cs := (core.density_params() ->> 'grid_px')::double precision * (2 * w) / (256 * power(2, 11));
  SELECT i.x, i.y INTO gx, gy FROM core.density_inputs(ARRAY[g]) i;
  SELECT ST_X(p3), ST_Y(p3) INTO tx, ty
  FROM ST_Transform(ST_SetSRID(ST_MakePoint((floor((gx + w) / cs) + 1.5) * cs - w, w - (floor((w - gy) / cs) + 0.5) * cs), 3857), 3826) p3;
  nb := pg_temp.zd_lmk('密鄰', tx - 170000, ty - 2470000, 1::smallint);
  -- 先把前面幾項留下的變動算掉，之後只有這一項改的
  r0 := core.density_recompute_near('test', 1);
  UPDATE core.feature_zoom_auto SET min_zoom = 17, label_min_zoom = 17 WHERE feature_id = nb;
  UPDATE core.feature SET display_rank = 3 WHERE id = g;
  r1 := core.density_recompute_near('test', 1);
  SELECT min_zoom || '/' || label_min_zoom INTO nb_z FROM core.feature_zoom_auto WHERE feature_id = nb;
  -- 範圍內（庚、辛）與只算測試點的整批結果相同（測試點在海上，附近沒有其他地標）
  SELECT count(*) INTO bad
  FROM core.density_compute(1, core.density_params(), pg_temp.zd_ids()) c
  LEFT JOIN core.feature_zoom_auto za ON za.feature_id = c.feature_id
  WHERE c.feature_id IN (g, s) AND (za.min_zoom, za.label_min_zoom) IS DISTINCT FROM (c.min_zoom, c.label_min_zoom);
  r2 := core.density_recompute_near('test', 1);
  UPDATE core.feature SET status = 'inactive' WHERE id = s;
  r3 := core.density_recompute_near('test', 1);
  has_s := EXISTS (SELECT 1 FROM core.feature_zoom_auto WHERE feature_id = s);
  snap_s := EXISTS (SELECT 1 FROM core.density_input_snap WHERE id = s);
  UPDATE core.app_setting SET value = 0 WHERE key = 'map.density_algo';
  o1 := (r1 ->> 'changedInputs')::int = 1 AND (r1 ->> 'cells')::int = 1 AND (r1 ->> 'region')::int >= 2;
  o2 := bad = 0;
  o3 := nb_z = '17/17' AND (r1 ->> 'computed')::int > (r1 ->> 'region')::int;
  o4 := (r2 ->> 'changedInputs')::int = 0;
  o5 := (r3 ->> 'changedInputs')::int = 1 AND NOT has_s AND NOT snap_s;
  INSERT INTO t_result VALUES (257, '依密度：局部重算只寫範圍內、與整批相同、快照跟著更新、歇業的刪掉',
    COALESCE(o1 AND o2 AND o3 AND o4 AND o5, false),
    format('[%s] 改庚 %s；與整批不同 %s 筆；周邊的密鄰（假值 17/17）%s；再算 %s；辛歇業 %s（結果 %s、快照 %s）',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1),
                  left(COALESCE(o4::text, 'n'), 1), left(COALESCE(o5::text, 'n'), 1)),
           r1 - 'seconds', bad, nb_z, r2 ->> 'changedInputs', r3 ->> 'changedInputs', has_s, snap_s));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (257, '依密度：局部重算', false, SQLERRM);
END $$;

-- 258. 自動重算（0096）：存檔後安靜 5 分鐘才重算附近；之後沒有新的異動就不做；參數改過還沒套用時先不做（等管理者），
--      改回後照常；每週排程：有存檔後的局部重算就整批重算，再下一次沒有異動就跳過、記一筆。時間用 p_now 模擬
DO $$
DECLARE a bigint; icons0 numeric; t1 jsonb; t2 jsonb; t3 jsonb; t4 jsonb; t5 jsonb; t6 jsonb; t7 jsonb; n_skip int; st jsonb;
        o1 boolean; o2 boolean; o3 boolean; o4 boolean; o5 boolean;
BEGIN
  IF to_regprocedure('core.density_tick(timestamptz)') IS NULL THEN
    INSERT INTO t_result VALUES (258, '依密度：自動重算', NULL, '0096 還沒套用');
    RETURN;
  END IF;
  a := pg_temp.zd('冒煙密甲');
  IF a IS NULL THEN
    INSERT INTO t_result VALUES (258, '依密度：自動重算', NULL, '第 250 項沒有建好測試資料');
    RETURN;
  END IF;
  PERFORM set_config('fgis.user', 'smoke.admin', true);
  UPDATE core.app_setting SET value = CASE key WHEN 'map.density_algo' THEN 1 WHEN 'map.density_quiet_min' THEN 5 WHEN 'map.density_period_days' THEN 7 END
  WHERE key IN ('map.density_algo', 'map.density_quiet_min', 'map.density_period_days');
  -- 整批算一次（前面幾項改過分類範圍：先讓「需要整批重算」清掉）；快照重建、異動紀錄算處理完
  PERFORM core.density_recompute('manual', NULL, 1);
  UPDATE core.density_state SET last_schedule_at = NULL;
  UPDATE core.feature SET display_rank = 7 WHERE id = a;
  t1 := core.density_tick(now());
  t2 := core.density_tick(now() + interval '6 minutes');
  t3 := core.density_tick(now() + interval '7 minutes');
  SELECT value INTO icons0 FROM core.app_setting WHERE key = 'map.density_grid_icons';
  PERFORM admin.set_setting('map.density_grid_icons', icons0 + 1);
  UPDATE core.feature SET display_rank = 8 WHERE id = a;
  t4 := core.density_tick(now() + interval '20 minutes');
  st := admin.density_status() -> 'auto';
  PERFORM admin.set_setting('map.density_grid_icons', icons0);
  t5 := core.density_tick(now() + interval '30 minutes');
  t6 := core.density_tick(now() + interval '8 days');
  t7 := core.density_tick(now() + interval '16 days');
  SELECT count(*) INTO n_skip FROM core.density_run WHERE source = 'schedule' AND note = '沒有異動，跳過' AND scope_ids = 0;
  UPDATE core.app_setting SET value = 0 WHERE key = 'map.density_algo';
  o1 := t1 ->> 'action' = 'waiting' AND t2 ->> 'action' = 'save' AND (t2 ->> 'changedInputs')::int >= 1 AND t3 ->> 'action' = 'idle';
  o2 := t4 ->> 'action' = 'pending' AND (st ->> 'waitingForApply')::boolean;
  o3 := t5 ->> 'action' = 'save';
  o4 := t6 ->> 'action' = 'schedule';
  o5 := t7 ->> 'action' = 'skipped' AND n_skip >= 1;
  INSERT INTO t_result VALUES (258, '依密度：自動重算（安靜時間、還沒套用先不做、排程有異動才重算否則跳過）',
    COALESCE(o1 AND o2 AND o3 AND o4 AND o5, false),
    format('[%s] 存檔後 %s→%s→%s；參數改過 %s（等套用 %s）；改回 %s；排程 %s→%s（跳過紀錄 %s）',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1),
                  left(COALESCE(o4::text, 'n'), 1), left(COALESCE(o5::text, 'n'), 1)),
           t1 ->> 'action', t2 ->> 'action', t3 ->> 'action', t4 ->> 'action', st ->> 'waitingForApply', t5 ->> 'action',
           t6 ->> 'action', t7 ->> 'action', n_skip));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (258, '依密度：自動重算', false, SQLERRM);
END $$;

-- 定位檔的測試帳號加入編輯者群組（0123 起存、刪定位檔要 temp_edit；0115 之前沒有群組，不做）
CREATE FUNCTION pg_temp.as_editor(names text[]) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF to_regclass('auth.user_group_member') IS NULL THEN RETURN; END IF;
  INSERT INTO auth.user_group_member (user_id, group_id)
  SELECT u.id, g.id FROM auth.app_user u CROSS JOIN auth.user_group g WHERE u.username = ANY (names) AND g.code = 'editor'
  ON CONFLICT (user_id, group_id) DO NOTHING;
END $f$;

-- 259. 定位檔存進系統（0098；決策紀錄第 35 條 3b2）：一人一檔一份，再存一次是更新；讀只讀得到自己的；
--      一般的儲存（沒帶 origin）保留匯入時記的出處，帶 null 才清掉；寫進異動紀錄；後端（fgis_app）經函式存得進去、讀得回來
DO $$
DECLARE sha text := repeat('ab', 32); pts jsonb; r1 jsonb; r3 jsonb; r4 jsonb; g1 jsonb; g2 jsonb; g3 jsonb;
        n_rows int; n_log int; app_err text; app_get jsonb;
        o1 boolean; o2 boolean; o3 boolean; o4 boolean; o5 boolean;
BEGIN
  IF to_regprocedure('edit.georef_put(text, jsonb)') IS NULL THEN
    INSERT INTO t_result VALUES (259, '定位檔：存、讀、一人一份', NULL, '0098 還沒套用');
    RETURN;
  END IF;
  PERFORM set_config('fgis.user', 'smoke-admin', true);
  INSERT INTO auth.app_user (username, display_name) VALUES ('smoke.geo1', '冒煙定位甲'), ('smoke.geo2', '冒煙定位乙');
  PERFORM pg_temp.as_editor(ARRAY['smoke.geo1', 'smoke.geo2']);
  pts := '[{"no":1,"col":10.5,"row":20,"x":217000.123,"y":2672000.5,"enabled":true,"srcFrom":"image","dstFrom":"map"},
           {"no":3,"col":800,"row":600,"x":null,"y":null,"enabled":false,"srcFrom":"input","dstFrom":"input","note":"角落"}]';
  PERFORM set_config('fgis.user', 'smoke.geo1', true);
  r1 := edit.georef_put('smoke.geo1', jsonb_build_object('kind', 'image', 'sha256', upper(sha), 'fileName', 'a.jpg', 'fileSize', 1234,
          'width', 800, 'height', 600, 'method', 'tps', 'points', pts, 'origin', jsonb_build_object('createdBy', 'someone', 'fileName', 'a.georef.json')));
  PERFORM edit.georef_put('smoke.geo1', jsonb_build_object('kind', 'image', 'sha256', sha, 'fileName', 'a2.jpg', 'fileSize', 1234,
          'width', 800, 'height', 600, 'method', 'affine', 'points', pts - 1));
  g1 := edit.georef_get('smoke.geo1', 'image', sha);
  g2 := edit.georef_get('smoke.geo2', 'image', sha);
  r3 := edit.georef_put('smoke.geo2', jsonb_build_object('sha256', sha, 'fileName', 'b.jpg', 'fileSize', 1234, 'width', 800, 'height', 600,
          'method', 'helmert', 'points', '[]'::jsonb));
  g3 := edit.georef_get('smoke.geo1', 'image', sha);
  r4 := edit.georef_put('smoke.geo1', (g3 - 'owner' - 'createdAt' - 'updatedAt') || jsonb_build_object('origin', NULL));
  SELECT count(*) INTO n_rows FROM core.georef_record WHERE sha256 = sha;
  SELECT count(*) INTO n_log FROM core.change_log WHERE table_name = 'core.georef_record' AND changed_by = 'smoke.geo1';
  -- 後端的身分：經函式存得進去、讀得回來
  app_err := pg_temp.app(format($q$SELECT edit.georef_put('smoke.geo2', %L::jsonb)$q$,
               jsonb_build_object('sha256', repeat('cd', 32), 'fileName', 'c.png', 'fileSize', 1, 'width', 10, 'height', 10, 'method', 'tps', 'points', '[]'::jsonb)), 'smoke.geo2');
  SET LOCAL ROLE fgis_app;
  app_get := edit.georef_get('smoke.geo2', 'image', repeat('cd', 32));
  RESET ROLE;
  o1 := r1 ->> 'sha256' = sha AND (r1 -> 'points') = pts AND r1 ->> 'updatedAt' ~ '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\+08:00$';
  o2 := g1 ->> 'method' = 'affine' AND g1 ->> 'fileName' = 'a2.jpg' AND jsonb_array_length(g1 -> 'points') = 1 AND g1 -> 'origin' ->> 'createdBy' = 'someone';
  o3 := g2 IS NULL AND r3 ->> 'owner' = 'smoke.geo2' AND g3 ->> 'method' = 'affine' AND n_rows = 2;
  o4 := r4 -> 'origin' = 'null'::jsonb AND n_log >= 3;
  o5 := app_err IS NULL AND app_get ->> 'fileName' = 'c.png';
  INSERT INTO t_result VALUES (259, '定位檔：存、讀、一人一份（再存是更新、讀不到別人的、出處保留、異動紀錄、後端經函式存取）',
    COALESCE(o1 AND o2 AND o3 AND o4 AND o5, false),
    format('[%s] 第二次存 %s／%s；乙讀甲的 %s；同檔 %s 份；清出處 %s；異動 %s 筆；後端 %s／%s',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1),
                  left(COALESCE(o4::text, 'n'), 1), left(COALESCE(o5::text, 'n'), 1)),
           g1 ->> 'method', g1 -> 'origin', COALESCE(g2::text, 'NULL'), n_rows, r4 -> 'origin', n_log, COALESCE(app_err, 'ok'), app_get ->> 'fileName'));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (259, '定位檔：存、讀、一人一份', false, SQLERRM);
END $$;

-- 260. 定位檔的格式檢查（0098）：存檔函式擋下格式不對的 10 種；直接寫表也被 CHECK 擋（不是只靠函式）
DO $$
DECLARE base jsonb; good jsonb := '{"no":1,"col":1,"row":1,"x":217000,"y":2672000,"enabled":true,"srcFrom":"image","dstFrom":"map"}';
        bad jsonb; k text; msgs text[] := '{}'; passed text[] := '{}'; direct_blocked boolean; ok_good boolean;
BEGIN
  IF to_regprocedure('edit.georef_put(text, jsonb)') IS NULL THEN
    INSERT INTO t_result VALUES (260, '定位檔：格式檢查', NULL, '0098 還沒套用');
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.app_user WHERE username = 'smoke.geo1') THEN
    INSERT INTO t_result VALUES (260, '定位檔：格式檢查', NULL, '第 259 項沒有建好測試帳號');
    RETURN;
  END IF;
  base := jsonb_build_object('sha256', repeat('ef', 32), 'fileName', 'x.tif', 'fileSize', 10, 'width', 100, 'height', 50, 'method', 'tps');
  ok_good := edit.georef_put('smoke.geo1', base || jsonb_build_object('points', jsonb_build_array(good))) IS NOT NULL;
  FOR k, bad IN SELECT * FROM (VALUES
      ('SHA 太短', base || '{"sha256":"abc","points":[]}'::jsonb),
      ('方法不認得', base || '{"method":"poly3","points":[]}'::jsonb),
      ('影像沒寬高', (base - 'width') || '{"points":[]}'::jsonb),
      ('沒有點號', base || jsonb_build_object('points', jsonb_build_array(good - 'no'))),
      ('點號重複', base || jsonb_build_object('points', jsonb_build_array(good, good))),
      ('來源點在影像外', base || jsonb_build_object('points', jsonb_build_array(good || '{"col":100.5}'::jsonb))),
      ('只有 X', base || jsonb_build_object('points', jsonb_build_array(good || '{"y":null}'::jsonb))),
      ('enabled 不是布林', base || jsonb_build_object('points', jsonb_build_array(good || '{"enabled":"yes"}'::jsonb))),
      ('不認得的欄位', base || jsonb_build_object('points', jsonb_build_array(good || '{"residual":0.1}'::jsonb))),
      ('點不是陣列', base || '{"points":{}}'::jsonb)) v(k, bad)
  LOOP
    BEGIN
      PERFORM edit.georef_put('smoke.geo1', bad);
      passed := passed || k;
    EXCEPTION WHEN invalid_parameter_value THEN
      msgs := msgs || k;
    END;
  END LOOP;
  BEGIN
    INSERT INTO core.georef_record (owner, sha256, file_name, file_size, width, height, method, points)
    VALUES ('smoke.geo1', repeat('12', 32), 'y.tif', 1, 10, 10, 'tps', jsonb_build_array(good - 'no'));
    direct_blocked := false;
  EXCEPTION WHEN check_violation THEN
    direct_blocked := true;
  END;
  INSERT INTO t_result VALUES (260, '定位檔：格式檢查（存檔函式擋 10 種錯、直接寫表也被 CHECK 擋）',
    ok_good AND cardinality(passed) = 0 AND cardinality(msgs) = 10 AND direct_blocked,
    format('正確的存得進去 %s；沒擋到：%s；直接寫表被擋 %s', ok_good, COALESCE(NULLIF(array_to_string(passed, '、'), ''), '無'), direct_blocked));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (260, '定位檔：格式檢查', false, SQLERRM);
END $$;

-- 261. 定位檔的權限（0098）：fgis_app 只能呼叫兩支函式、不能直接讀寫表；服務帳號（martin_ro、geoserver_rw）呼叫不了；PUBLIC 沒有執行權
DO $$
DECLARE app_read boolean; app_write boolean; svc text := ''; pub text; fn text; rl text;
BEGIN
  IF to_regclass('core.georef_record') IS NULL THEN
    INSERT INTO t_result VALUES (261, '定位檔：權限', NULL, '0098 還沒套用');
    RETURN;
  END IF;
  app_read := has_table_privilege('fgis_app', 'core.georef_record', 'SELECT');
  app_write := has_table_privilege('fgis_app', 'core.georef_record', 'INSERT') OR has_table_privilege('fgis_app', 'core.georef_record', 'UPDATE');
  FOREACH fn IN ARRAY ARRAY['edit.georef_get(text, text, text)', 'edit.georef_put(text, jsonb)'] LOOP
    FOREACH rl IN ARRAY ARRAY['martin_ro', 'geoserver_rw'] LOOP
      IF has_function_privilege(rl, fn, 'EXECUTE') THEN svc := svc || format('%s→%s ', rl, fn); END IF;
    END LOOP;
    IF NOT has_function_privilege('fgis_app', fn, 'EXECUTE') THEN svc := svc || format('fgis_app 不能執行 %s ', fn); END IF;
  END LOOP;
  SELECT string_agg(p.oid::regprocedure::text, '、') INTO pub
  FROM pg_proc p
  WHERE p.oid IN ('edit.georef_get(text, text, text)'::regprocedure, 'edit.georef_put(text, jsonb)'::regprocedure,
                  'core.georef_points_problem(jsonb, integer, integer)'::regprocedure, 'core.georef_json(core.georef_record)'::regprocedure)
    AND EXISTS (SELECT 1 FROM aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) a WHERE a.grantee = 0 AND a.privilege_type = 'EXECUTE');
  INSERT INTO t_result VALUES (261, '定位檔：權限（fgis_app 只經函式、服務帳號與 PUBLIC 都不行）',
    NOT app_read AND NOT app_write AND svc = '' AND pub IS NULL,
    format('fgis_app 讀表 %s、寫表 %s；%s；PUBLIC 可執行：%s', app_read, app_write, COALESCE(NULLIF(svc, ''), '函式權限正確'), COALESCE(pub, '無')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (261, '定位檔：權限', false, SQLERRM);
END $$;

-- 262. 圖磚函式外層的「geom IS NOT NULL」都有 OFFSET 0 擋著（0099）：
--      沒擋時規劃器把它推進最裡面的空間索引查詢，範圍內每個幾何（建物、地標、道路全部）都先 ST_Transform＋ST_AsMVTGeom
--      才挑這一層的，z15 每張多約 0.1 s、不報錯（2026-11-19 主地圖一格一格出現）。查目錄（同第 254 項）：
--      每個「) t WHERE t.geom IS NOT NULL」（新增圖層是 c）前面緊接著 OFFSET 0
INSERT INTO t_result
SELECT 262, '圖磚函式的外層條件都有 OFFSET 0（不推進空間索引查詢）',
       count(*) > 0 AND bool_and(x.n_outer > 0 AND x.n_outer = x.n_guarded),
       format('%s 支；沒擋的：%s', count(*),
              COALESCE(string_agg(format('%s（%s／%s）', x.proname, x.n_guarded, x.n_outer), '、')
                         FILTER (WHERE NOT (x.n_outer > 0 AND x.n_outer = x.n_guarded)), '（無）'))
FROM (
  SELECT p.proname,
         (SELECT count(*) FROM regexp_matches(p.prosrc, '\)\s*[tc]\s+WHERE\s+[tc]\.geom IS NOT NULL', 'g')) AS n_outer,
         (SELECT count(*) FROM regexp_matches(p.prosrc, 'OFFSET 0[^)]*\)\s*[tc]\s+WHERE\s+[tc]\.geom IS NOT NULL', 'g')) AS n_guarded
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = CASE WHEN to_regnamespace('tile') IS NULL THEN 'pub' ELSE 'tile' END  -- 0100：計算用的在 tile
    AND p.proname LIKE 'tile\_%' AND p.prorettype = 'bytea'::regtype
) x;

-- 263. 單線的 view 由圖磚範圍出發（0099）：圖磚函式裡範圍是參數（通用計畫），估計失準時規劃器曾從 feature_shape_width 出發，
--      把全部中心線的換面級算完才比範圍（每張固定多 0.3 s）。以通用計畫 EXPLAIN，大表（geom、feature_geom、feature、
--      feature_shape_width）都不可以整表掃描
DO $$
DECLARE plan jsonb; seq text;
BEGIN
  SET LOCAL plan_cache_mode = force_generic_plan;
  EXECUTE 'PREPARE p_smoke263(geometry, integer) AS SELECT count(*) FROM pub.transport_single c '
          'WHERE c.geom && $1 AND $2 BETWEEN c.min_zoom AND c.max_zoom';
  EXECUTE 'EXPLAIN (FORMAT JSON) EXECUTE p_smoke263(ST_Transform(ST_TileEnvelope(15, 27370, 14114), 4326), 15)' INTO plan;
  DEALLOCATE p_smoke263;
  SELECT string_agg(DISTINCT r #>> '{}', '、') INTO seq
  FROM jsonb_path_query(plan, 'strict $.**? (@."Node Type" == "Seq Scan")."Relation Name"') r
  WHERE r #>> '{}' IN ('geom', 'feature_geom', 'feature', 'feature_shape_width');
  INSERT INTO t_result VALUES (263, '單線 view 由範圍出發（通用計畫不整表掃描大表）', seq IS NULL,
    COALESCE('整表掃描：' || seq, '大表都走索引'));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (263, '單線 view 由範圍出發', false, SQLERRM);
END $$;

-- 264. 預先做好的圖磚（0100）：pub.tile_* 在 z11～z17 先回快取（NULL 也算命中＝空的），沒有才即時算；z18 以上一律即時算
DO $$
DECLARE live15 bytea; live18 bytea; miss bytea; hit bytea; hit_null bytea; z18 bytea; empty_live bytea;
BEGIN
  IF to_regclass('tile.cache') IS NULL THEN
    INSERT INTO t_result VALUES (264, '預先做好的圖磚：先回快取', NULL, '0100 還沒套用');
    RETURN;
  END IF;
  DELETE FROM tile.cache WHERE (z, x, y) IN ((15, 27369, 14118), (18, 218952, 112951));
  live15 := tile.tile_transport_line(15, 27369, 14118);
  live18 := tile.tile_transport_line(18, 218952, 112951);
  miss := pub.tile_transport_line(15, 27369, 14118);                          -- 沒有快取：即時算
  INSERT INTO tile.cache (source, z, x, y, mvt) VALUES ('transport_line', 15, 27369, 14118, '\x0a0b0c'::bytea),
                                                       ('water_line', 15, 27369, 14118, NULL),
                                                       ('transport_line', 18, 218952, 112951, '\x0a0b0c'::bytea);
  hit := pub.tile_transport_line(15, 27369, 14118);                           -- 有快取：回快取
  hit_null := pub.tile_water_line(15, 27369, 14118);                          -- 快取是 NULL：回 NULL（不再算）
  empty_live := tile.tile_water_line(15, 27369, 14118);
  z18 := pub.tile_transport_line(18, 218952, 112951);                         -- z18 不預先做：不看快取
  INSERT INTO t_result VALUES (264, '預先做好的圖磚：z11～z17 先回快取（NULL＝空也算命中），沒有才即時算；z18 不看快取',
    live15 IS NOT NULL AND miss IS NOT DISTINCT FROM live15 AND hit = '\x0a0b0c'::bytea AND hit_null IS NULL AND empty_live IS NOT NULL
      AND z18 IS NOT DISTINCT FROM live18 AND z18 IS DISTINCT FROM '\x0a0b0c'::bytea,
    format('即時 %s bytes；沒快取時相同 %s；命中 %s；NULL 命中 %s（即時 %s bytes）；z18 即時 %s',
           length(live15), miss IS NOT DISTINCT FROM live15, hit = '\x0a0b0c'::bytea, hit_null IS NULL, length(empty_live),
           z18 IS NOT DISTINCT FROM live18));
  DELETE FROM tile.cache WHERE (z, x, y) IN ((15, 27369, 14118), (18, 218952, 112951));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (264, '預先做好的圖磚：先回快取', false, SQLERRM);
END $$;

-- 265. 改一筆圖徵只重做它（與有關係的圖徵）蓋到的格（0100）：那幾格的 10 層都刪掉、排進佇列；別處的不動
DO $$
DECLARE a bigint; b bigint; ca tile.cell[]; cb tile.cell[]; far tile.cell := ROW(15, 27369, 14118)::tile.cell;
        a_gone boolean; a_queued boolean; b_gone boolean; far_kept boolean; far_unqueued boolean; other_layers boolean;
BEGIN
  IF to_regclass('tile.cache') IS NULL THEN
    INSERT INTO t_result VALUES (265, '改圖徵只重做相關的格', NULL, '0100 還沒套用');
    RETURN;
  END IF;
  a := pg_temp.lm('冒煙快取甲', 152000, 2612000);
  b := pg_temp.lm('冒煙快取乙', 154000, 2614000);   -- 離甲 2.8 km：z15 不在同一格
  INSERT INTO core.feature_relation (from_feature, to_feature, rel_type) VALUES (a, b, 'located_in');
  SELECT array_agg(DISTINCT c) INTO ca FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id, tile.cells_for(g.geom) c
  WHERE fg.feature_id = a AND c.z = 15;
  SELECT array_agg(DISTINCT c) INTO cb FROM core.feature_geom fg JOIN core.geom g ON g.id = fg.geom_id, tile.cells_for(g.geom) c
  WHERE fg.feature_id = b AND c.z = 15;
  -- 假的快取（甲、乙、遠處的格各 2 層），佇列清空
  DELETE FROM tile.queue;
  INSERT INTO tile.cache (source, z, x, y, mvt)
  SELECT s, c.z, c.x, c.y, '\x01'::bytea FROM unnest(ca || cb || far) c, unnest(ARRAY['landmark_point', 'building']) s
  ON CONFLICT DO NOTHING;
  -- 改甲（狀態不變的更新也算變動）
  UPDATE core.feature SET status = status WHERE id = a;
  a_gone := NOT EXISTS (SELECT 1 FROM tile.cache t, unnest(ca) c WHERE (t.z, t.x, t.y) = (c.z, c.x, c.y));
  a_queued := (SELECT count(*) FROM tile.queue t, unnest(ca) c WHERE (t.z, t.x, t.y) = (c.z, c.x, c.y)) = cardinality(ca);
  b_gone := NOT EXISTS (SELECT 1 FROM tile.cache t, unnest(cb) c WHERE (t.z, t.x, t.y) = (c.z, c.x, c.y));
  far_kept := (SELECT count(*) FROM tile.cache t WHERE (t.z, t.x, t.y) = (far.z, far.x, far.y)) = 2;
  far_unqueued := NOT EXISTS (SELECT 1 FROM tile.queue t WHERE (t.z, t.x, t.y) = (far.z, far.x, far.y));
  -- 佇列裡有 z11～z17 各級（不是只有 z15）
  other_layers := (SELECT count(DISTINCT t.z) FROM tile.queue t) = 7;
  INSERT INTO t_result VALUES (265, '改一筆圖徵：它與有關係的圖徵（坐落於）蓋到的格刪掉並排進佇列，別處不動',
    cardinality(ca) >= 1 AND cardinality(cb) >= 1 AND NOT (ca && cb) AND a_gone AND a_queued AND b_gone AND far_kept AND far_unqueued AND other_layers,
    format('甲 %s 格、乙 %s 格；甲刪掉 %s、排進佇列 %s；乙（有關係）刪掉 %s；遠處保留 %s、沒排 %s；佇列有 7 級 %s',
           cardinality(ca), cardinality(cb), a_gone, a_queued, b_gone, far_kept, far_unqueued, other_layers));
  DELETE FROM tile.cache WHERE (z, x, y) = (far.z, far.x, far.y);
  DELETE FROM tile.queue;
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (265, '改圖徵只重做相關的格', false, SQLERRM);
END $$;

-- 266. 全面性的設定改了全部重做（0100）：快取清空、記下全部重做的要求（0 筆的更新也算）；
--      補做的第一次呼叫把有資料的 z11～z17 的格全部排進佇列（0133：只排有資料的格，不是整個外框）
DO $$
DECLARE missed integer; empty_ integer; levels integer; queued integer; cached integer; req timestamptz; r text;
BEGIN
  IF to_regclass('tile.cache') IS NULL THEN
    INSERT INTO t_result VALUES (266, '全面設定改了全部重做', NULL, '0100 還沒套用');
    RETURN;
  END IF;
  DELETE FROM tile.queue;
  UPDATE tile.state SET all_requested_at = NULL;
  INSERT INTO tile.cache (source, z, x, y, mvt) VALUES ('building', 15, 27369, 14118, '\x01'::bytea) ON CONFLICT DO NOTHING;
  UPDATE ref.feature_level SET code = code WHERE false;
  SELECT count(*) INTO cached FROM tile.cache;
  SELECT all_requested_at INTO req FROM tile.state;
  r := tile.build_next();
  SELECT count(*), count(DISTINCT z) INTO queued, levels FROM tile.queue;
  -- 抽 2,000 筆幾何：它們蓋到的格都要排到（和存檔時標記用的 tile.cells_for 同一套）
  SELECT count(*) INTO missed FROM (SELECT geom FROM core.geom WHERE NOT tile.huge(geom) ORDER BY md5(id::text) LIMIT 2000) g, tile.cells_for(g.geom) c
  WHERE NOT EXISTS (SELECT 1 FROM tile.queue q WHERE (q.z, q.x, q.y) = (c.z, c.x, c.y));
  -- 排到的格都要有資料
  SELECT count(*) INTO empty_ FROM tile.queue q WHERE NOT EXISTS (SELECT 1 FROM core.geom g WHERE g.geom && pub.tile_query_box(q.z, q.x, q.y));
  INSERT INTO t_result VALUES (266, '全面性的設定（ref.feature_level）改了：快取清空、補做時全部排進佇列',
    cached = 0 AND req IS NOT NULL AND queued > 1000 AND levels = 7 AND missed = 0 AND empty_ = 0 AND r = format('全部排進佇列 %s 格', queued)
      AND (SELECT all_requested_at FROM tile.state) IS NULL,
    format('快取剩 %s 列；要求 %s；補做回「%s」，排了 %s 格、%s 級；有資料沒排到 %s 格；排到但沒有資料 %s 格', cached, req IS NOT NULL, r, queued, levels, missed, empty_));
  DELETE FROM tile.queue;
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (266, '全面設定改了全部重做', false, SQLERRM);
END $$;

-- 267. 補做（0100）：一格做 10 層、和即時算的一樣；沒有資料的格 10 層都存 NULL（不算）；做完從佇列拿掉，沒有要做的回 NULL
DO $$
DECLARE r1 text; r2 text; r3 text; same integer; nulls integer; s text; ok_all boolean := true;
BEGIN
  IF to_regclass('tile.cache') IS NULL THEN
    INSERT INTO t_result VALUES (267, '補做', NULL, '0100 還沒套用');
    RETURN;
  END IF;
  DELETE FROM tile.queue;
  UPDATE tile.state SET all_requested_at = NULL;
  DELETE FROM tile.cache WHERE (z, x, y) IN ((15, 27369, 14118), (15, 27100, 14000));
  INSERT INTO tile.queue (z, x, y) VALUES (15, 27369, 14118), (15, 27100, 14000);   -- 臺中車站一帶、臺灣海峽（沒有資料）
  r1 := tile.build_next();
  r2 := tile.build_next();
  r3 := tile.build_next();
  SELECT count(*) INTO same FROM tile.cache c
  WHERE (c.z, c.x, c.y) = (15, 27369, 14118)
    AND c.mvt IS NOT DISTINCT FROM (SELECT m FROM (SELECT tile.tile_building(15, 27369, 14118) m WHERE c.source = 'building'
                                                   UNION ALL SELECT tile.tile_landmark_point(15, 27369, 14118) WHERE c.source = 'landmark_point'
                                                   UNION ALL SELECT tile.tile_landmark_area(15, 27369, 14118) WHERE c.source = 'landmark_area'
                                                   UNION ALL SELECT tile.tile_transport_line(15, 27369, 14118) WHERE c.source = 'transport_line'
                                                   UNION ALL SELECT tile.tile_transport_area(15, 27369, 14118) WHERE c.source = 'transport_area'
                                                   UNION ALL SELECT tile.tile_transport_single(15, 27369, 14118) WHERE c.source = 'transport_single'
                                                   UNION ALL SELECT tile.tile_water_line(15, 27369, 14118) WHERE c.source = 'water_line'
                                                   UNION ALL SELECT tile.tile_water_area(15, 27369, 14118) WHERE c.source = 'water_area'
                                                   UNION ALL SELECT tile.tile_water_single(15, 27369, 14118) WHERE c.source = 'water_single'
                                                   UNION ALL SELECT tile.tile_extra(15, 27369, 14118) WHERE c.source = 'extra') u);
  SELECT count(*) INTO nulls FROM tile.cache c WHERE (c.z, c.x, c.y) = (15, 27100, 14000) AND c.mvt IS NULL;
  INSERT INTO t_result VALUES (267, '補做：一格 10 層和即時算的相同；沒有資料的格存 NULL；做完拿掉、沒有要做的回 NULL',
    same = 10 AND nulls = 10 AND r2 LIKE '% 空' AND r1 NOT LIKE '% 空' AND r3 IS NULL AND NOT EXISTS (SELECT 1 FROM tile.queue)
      AND EXISTS (SELECT 1 FROM tile.cache c WHERE (c.z, c.x, c.y) = (15, 27369, 14118) AND c.mvt IS NOT NULL),
    format('%s／%s／%s；相同 %s 層；空的格 NULL %s 層', r1, r2, COALESCE(r3, 'NULL'), same, nulls));
  DELETE FROM tile.cache WHERE (z, x, y) IN ((15, 27369, 14118), (15, 27100, 14000));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (267, '補做', false, SQLERRM);
END $$;

-- 268. 預先做圖磚的權限（0100）：martin_ro 只能讀快取、不能寫、不能補做；後端只能補做與看進度；PUBLIC、geoserver_rw 都沒有；
--      pub.tile_* 只給 martin_ro；標記與全部重做誰都不能直接呼叫（只由觸發器、部署的擁有者）
DO $$
DECLARE bad text := '';
BEGIN
  IF to_regclass('tile.cache') IS NULL THEN
    INSERT INTO t_result VALUES (268, '預先做圖磚的權限', NULL, '0100 還沒套用');
    RETURN;
  END IF;
  IF NOT has_table_privilege('martin_ro', 'tile.cache', 'SELECT') THEN bad := bad || 'martin_ro 讀不到快取；'; END IF;
  IF has_table_privilege('martin_ro', 'tile.cache', 'INSERT') OR has_table_privilege('martin_ro', 'tile.cache', 'DELETE') THEN bad := bad || 'martin_ro 能寫快取；'; END IF;
  IF has_table_privilege('geoserver_rw', 'tile.cache', 'SELECT') THEN bad := bad || 'geoserver_rw 讀得到快取；'; END IF;
  IF has_table_privilege('fgis_app', 'tile.cache', 'SELECT') OR has_table_privilege('fgis_app', 'tile.queue', 'INSERT') THEN bad := bad || 'fgis_app 直接碰得到表；'; END IF;
  IF EXISTS (SELECT 1 FROM aclexplode((SELECT relacl FROM pg_class WHERE oid = 'tile.cache'::regclass)) a WHERE a.grantee = 0) THEN bad := bad || 'PUBLIC 讀得到快取；'; END IF;
  IF has_function_privilege('martin_ro', 'tile.build_next()', 'EXECUTE') THEN bad := bad || 'martin_ro 能補做；'; END IF;
  IF NOT has_function_privilege('fgis_app', 'tile.build_next()', 'EXECUTE') OR NOT has_function_privilege('fgis_app', 'tile.status()', 'EXECUTE') THEN bad := bad || 'fgis_app 不能補做或看進度；'; END IF;
  IF has_function_privilege('fgis_app', 'tile.mark(bigint[], geometry[])', 'EXECUTE') OR has_function_privilege('fgis_app', 'tile.invalidate_all()', 'EXECUTE') OR has_function_privilege('fgis_app', 'tile.enqueue_all()', 'EXECUTE') THEN bad := bad || 'fgis_app 能直接標記或全部重做；'; END IF;
  IF has_function_privilege('geoserver_rw', 'pub.tile_building(integer, integer, integer)', 'EXECUTE') OR has_function_privilege('fgis_app', 'pub.tile_building(integer, integer, integer)', 'EXECUTE') THEN bad := bad || 'pub.tile_* 不只給 martin_ro；'; END IF;
  -- 實際以各角色呼叫（0102：has_function_privilege 不看 schema 的 USAGE，0100 部署後後端進不了 tile、背景補做全部失敗，這一項沒抓到）
  BEGIN
    SET LOCAL ROLE fgis_app;
    PERFORM tile.status();
    RESET ROLE;
  EXCEPTION WHEN OTHERS THEN
    RESET ROLE;
    bad := bad || 'fgis_app 實際呼叫 tile.status() 失敗：' || SQLERRM || '；';
  END;
  BEGIN
    SET LOCAL ROLE martin_ro;
    PERFORM pub.tile_transport_line(15, 27369, 14118), pub.tile_landmark_point(15, 27369, 14118);
    RESET ROLE;
  EXCEPTION WHEN OTHERS THEN
    RESET ROLE;
    bad := bad || 'martin_ro 實際呼叫 pub.tile_* 失敗：' || SQLERRM || '；';
  END;
  BEGIN
    SET LOCAL ROLE fgis_app;
    PERFORM tile.mark(ARRAY[1::bigint], '{}');
    RESET ROLE;
    bad := bad || 'fgis_app 實際呼叫得了 tile.mark；';
  EXCEPTION WHEN insufficient_privilege THEN
    RESET ROLE;
  END;
  INSERT INTO t_result VALUES (268, '預先做圖磚的權限（martin_ro 只讀快取、後端只補做、其他都不行；實際以角色呼叫）', bad = '', COALESCE(NULLIF(bad, ''), '全部符合'));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (268, '預先做圖磚的權限', false, SQLERRM);
END $$;

-- 269. 圖磚的計算函式都是 PL/pgSQL（0101）：LANGUAGE sql 的不會被內嵌時，每次呼叫都重新規劃本文
--      （2026-11-20：地標面 z17 空的格查詢 0.4 ms、整個呼叫 76 ms；地標點 1.2／60 ms），不報錯、只是慢。查目錄
INSERT INTO t_result
SELECT 269, '圖磚的計算函式都是 PL/pgSQL（計畫在連線裡快取）',
       count(*) >= 10 AND count(*) FILTER (WHERE l.lanname <> 'plpgsql') = 0,
       format('%s 支；不是 PL/pgSQL 的：%s', count(*),
              COALESCE(string_agg(p.proname, '、') FILTER (WHERE l.lanname <> 'plpgsql'), '（無）'))
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace JOIN pg_language l ON l.oid = p.prolang
WHERE n.nspname = CASE WHEN to_regnamespace('tile') IS NULL THEN 'pub' ELSE 'tile' END
  AND p.proname LIKE 'tile\_%' AND p.prorettype = 'bytea'::regtype;

-- 270. 預先做圖磚的函式都關 JIT（0100）：tile.cells_for 的三個 generate_series 各估 1,000 列，估計成本 7 億，
--      沒關時每次編輯的觸發器先 JIT 編譯約 0.5 s（2026-11-20 試跑：小編輯 490～690 ms、實際 2 ms；冒煙測試 3 → 21 分）。查目錄（同第 254 項）；
--      常數函式 prebuilt_zooms、sources 要被內嵌，不在內
INSERT INTO t_result
SELECT 270, '預先做圖磚的函式（tile.*）都設了 jit = off',
       CASE WHEN to_regnamespace('tile') IS NULL THEN NULL
            ELSE count(*) > 0 AND bool_and(COALESCE('jit=off' = ANY (p.proconfig), false)) END,
       CASE WHEN to_regnamespace('tile') IS NULL THEN '0100 還沒套用'
            ELSE format('%s 支；沒關的：%s', count(*),
                        COALESCE(string_agg(p.proname, '、') FILTER (WHERE NOT COALESCE('jit=off' = ANY (p.proconfig), false)), '（無）')) END
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'tile' AND p.proname NOT IN ('prebuilt_zooms', 'sources');

-- 271. 搜尋：分類比對到很多筆（超過 3,000）時查一次算好的對照表（0103），結果與逐筆查的相同。
--      「地標」比對到最上層分類＝全部地標；同一交易內把門檻改成很大（逼成逐筆查）再搜一次比對，最後還原。
--      有、沒有地圖中心各一次，取前 50 筆（種類、編號、比對方式、分類、出現級、名稱級、圖層、順序都要相同）
DO $$
DECLARE def text; n integer; r1 text; r2 text; r1n text; r2n text;
  fn constant text := 'api.search_features(text, double precision, double precision, integer)';
BEGIN
  def := pg_get_functiondef(fn::regprocedure);
  IF position('0103' IN def) = 0 THEN
    INSERT INTO t_result VALUES (271, '搜尋：很多筆分類比對的查表', NULL, '0103 還沒套用');
    RETURN;
  END IF;
  SELECT count(DISTINCT fc.feature_id) INTO n
  FROM core.feature_class fc JOIN core.type_ancestor a ON a.type_code = fc.type_code WHERE a.ancestor = 'LMK';
  IF n <= 3000 THEN
    INSERT INTO t_result VALUES (271, '搜尋：很多筆分類比對的查表', NULL, format('地標只有 %s 筆，走不到查表的路', n));
    RETURN;
  END IF;
  SELECT string_agg(concat_ws('|', kind, id, match, type_code, min_zoom, label_min_zoom, layer), ';' ORDER BY ord) INTO r1
  FROM (SELECT s.*, row_number() OVER () AS ord FROM api.search_features('地標', NULL, NULL, 50) s) x;
  SELECT string_agg(concat_ws('|', kind, id, match, type_code, min_zoom, label_min_zoom, layer), ';' ORDER BY ord) INTO r1n
  FROM (SELECT s.*, row_number() OVER () AS ord FROM api.search_features('地標', 120.6869, 24.1373, 50) s) x;
  EXECUTE replace(def, 'count(*) > 3000 AS is_big', 'count(*) > 2000000000 AS is_big');   -- 逼成逐筆查
  SELECT string_agg(concat_ws('|', kind, id, match, type_code, min_zoom, label_min_zoom, layer), ';' ORDER BY ord) INTO r2
  FROM (SELECT s.*, row_number() OVER () AS ord FROM api.search_features('地標', NULL, NULL, 50) s) x;
  SELECT string_agg(concat_ws('|', kind, id, match, type_code, min_zoom, label_min_zoom, layer), ';' ORDER BY ord) INTO r2n
  FROM (SELECT s.*, row_number() OVER () AS ord FROM api.search_features('地標', 120.6869, 24.1373, 50) s) x;
  EXECUTE def;   -- 還原
  INSERT INTO t_result VALUES (271, '搜尋：分類比對很多筆時查表，結果與逐筆查的相同（地標，有／沒有地圖中心，前 50 筆）',
    r1 IS NOT NULL AND r1 = r2 AND r1n = r2n,
    format('地標 %s 筆；沒有中心 %s、有中心 %s（%s 筆）', n, CASE WHEN r1 = r2 THEN '相同' ELSE '不同' END,
           CASE WHEN r1n = r2n THEN '相同' ELSE '不同' END, COALESCE(array_length(string_to_array(r1, ';'), 1), 0)));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (271, '搜尋：很多筆分類比對的查表', false, SQLERRM);
END $$;

-- 272. 搜尋函式是 PL/pgSQL（0104）：LANGUAGE sql 的搜尋每次呼叫重新規劃（0103 之後其他搜尋每次多 15～20 ms、「#1」83 ms 幾乎都是規劃）。查目錄
INSERT INTO t_result
SELECT 272, '搜尋函式 api.search_features 是 PL/pgSQL（計畫在連線裡快取）',
       l.lanname = 'plpgsql' AND COALESCE('jit=off' = ANY (p.proconfig), false),
       format('%s；%s', l.lanname, COALESCE(array_to_string(p.proconfig, '、'), '沒有設定'))
FROM pg_proc p JOIN pg_language l ON l.oid = p.prolang
WHERE p.oid = 'api.search_features(text, double precision, double precision, integer)'::regprocedure;

-- 273. 定位檔：列出、刪除自己的（0105）。列出只有自己的、依更新時間新的在前（故意讓 id 小的那份比較新）、不帶控制點只帶點數；
--      刪別人的刪不到（回 false、對方的還在）；刪自己的回 true、再刪一次 false；刪除寫進異動紀錄（op D）；
--      後端（fgis_app）實際呼叫得了，服務帳號、PUBLIC 不行
DO $$
DECLARE sa text := repeat('a1', 32); sb text := repeat('b2', 32); pts jsonb; l3 jsonb; l4 jsonb;
        d_other boolean; d_own boolean; d_again boolean; d_a3 boolean; still4 boolean; n_log int; app_list jsonb; app_del boolean; svc text := '';
        o1 boolean; o2 boolean; o3 boolean; o4 boolean;
BEGIN
  IF to_regprocedure('edit.georef_list(text, text)') IS NULL THEN
    INSERT INTO t_result VALUES (273, '定位檔：列出、刪除', NULL, '0105 還沒套用');
    RETURN;
  END IF;
  PERFORM set_config('fgis.user', 'smoke-admin', true);
  INSERT INTO auth.app_user (username, display_name) VALUES ('smoke.geo3', '冒煙定位丙'), ('smoke.geo4', '冒煙定位丁');
  PERFORM pg_temp.as_editor(ARRAY['smoke.geo3', 'smoke.geo4']);
  pts := '[{"no":1,"col":1,"row":1,"x":217000,"y":2672000,"enabled":true,"srcFrom":"image","dstFrom":"map"},
           {"no":2,"col":5,"row":5,"x":217010,"y":2672010,"enabled":false,"srcFrom":"image","dstFrom":"map"},
           {"no":3,"col":9,"row":9,"x":217020,"y":2672020,"enabled":true,"srcFrom":"image","dstFrom":"map"}]';
  PERFORM set_config('fgis.user', 'smoke.geo3', true);
  PERFORM edit.georef_put('smoke.geo3', jsonb_build_object('sha256', sa, 'fileName', 'a.jpg', 'fileSize', 10, 'width', 100, 'height', 100, 'method', 'tps', 'points', pts));
  PERFORM edit.georef_put('smoke.geo3', jsonb_build_object('sha256', sb, 'fileName', 'b.jpg', 'fileSize', 20, 'width', 100, 'height', 100, 'method', 'affine', 'points', '[]'::jsonb));
  PERFORM edit.georef_put('smoke.geo4', jsonb_build_object('sha256', sa, 'fileName', 'd.jpg', 'fileSize', 30, 'width', 100, 'height', 100, 'method', 'helmert', 'points', '[]'::jsonb));
  -- id 小的 a 比較新：清單要依更新時間、不是依 id
  UPDATE core.georef_record SET updated_at = now() + interval '1 minute' WHERE owner = 'smoke.geo3' AND sha256 = sa;
  l3 := edit.georef_list('smoke.geo3', 'image');
  l4 := edit.georef_list('smoke.geo4', 'image');
  o1 := jsonb_array_length(l3) = 2 AND l3 -> 0 ->> 'sha256' = sa AND l3 -> 1 ->> 'sha256' = sb AND NOT (l3 -> 0 ? 'points')
        AND (l3 -> 0 ->> 'pointCount')::int = 3 AND (l3 -> 0 ->> 'enabledCount')::int = 2 AND (l3 -> 1 ->> 'pointCount')::int = 0
        AND l3 -> 0 ->> 'updatedAt' ~ '\+08:00$' AND jsonb_array_length(l4) = 1 AND l4 -> 0 ->> 'fileName' = 'd.jpg';
  -- 刪除
  d_other := edit.georef_delete('smoke.geo4', 'image', sb);              -- 丁刪丙的：刪不到
  d_own := edit.georef_delete('smoke.geo3', 'image', upper(sb));         -- 大寫也認得
  d_again := edit.georef_delete('smoke.geo3', 'image', sb);
  d_a3 := edit.georef_delete('smoke.geo3', 'image', sa);
  still4 := EXISTS (SELECT 1 FROM core.georef_record WHERE owner = 'smoke.geo4' AND sha256 = sa);
  SELECT count(*) INTO n_log FROM core.change_log WHERE table_name = 'core.georef_record' AND op = 'D' AND old_row ->> 'owner' = 'smoke.geo3';
  o2 := d_other = false AND d_own = true AND d_again = false AND d_a3 = true AND still4 AND n_log = 2
        AND jsonb_array_length(edit.georef_list('smoke.geo3', 'image')) = 0;
  -- 後端實際呼叫
  BEGIN
    SET LOCAL ROLE fgis_app;
    app_list := edit.georef_list('smoke.geo4', 'image');
    app_del := edit.georef_delete('smoke.geo4', 'image', sa);
    RESET ROLE;
  EXCEPTION WHEN OTHERS THEN
    RESET ROLE;
    svc := svc || 'fgis_app 呼叫失敗：' || SQLERRM || '；';
  END;
  o3 := jsonb_array_length(app_list) = 1 AND app_del = true;
  -- 服務帳號、PUBLIC
  IF has_function_privilege('martin_ro', 'edit.georef_list(text, text)', 'EXECUTE') OR has_function_privilege('geoserver_rw', 'edit.georef_delete(text, text, text)', 'EXECUTE') THEN
    svc := svc || '服務帳號可以執行；';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_proc p, aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) a
             WHERE p.oid IN ('edit.georef_list(text, text)'::regprocedure, 'edit.georef_delete(text, text, text)'::regprocedure) AND a.grantee = 0) THEN
    svc := svc || 'PUBLIC 可以執行；';
  END IF;
  o4 := svc = '';
  INSERT INTO t_result VALUES (273, '定位檔：列出、刪除自己的（新的在前、不帶控制點、刪不到別人的、異動紀錄、後端可呼叫）',
    COALESCE(o1 AND o2 AND o3 AND o4, false),
    format('[%s] 丙 %s 份、丁 %s 份；刪丁→丙 %s、丙自己 %s／再一次 %s；丁的還在 %s；異動 %s 筆；後端 %s／%s；%s',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1), left(COALESCE(o4::text, 'n'), 1)),
           jsonb_array_length(l3), jsonb_array_length(l4), d_other, d_own, d_again, still4, n_log,
           COALESCE(jsonb_array_length(app_list)::text, 'NULL'), COALESCE(app_del::text, 'NULL'), COALESCE(NULLIF(svc, ''), '權限正確')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (273, '定位檔：列出、刪除', false, SQLERRM);
END $$;

-- 274. 向量檔的定位檔（0106；決策紀錄第 35 條 3c3）：存得進去（分段仿射、來源點是平面坐標可以是負的、讀入選項與圖層）、讀得回來、清單帶檔案資訊；
--      影像不能用分段仿射、向量檔不能用影像的方法；向量檔一定要有檔案資訊（格式不對擋下，直接寫表也被 CHECK 擋）；
--      影像的來源點照舊不能是負的；同一個 SHA-256 的影像與向量檔各自一份
DO $$
DECLARE sv text := repeat('e5', 32); pts jsonb; info jsonb; r1 jsonb; g1 jsonb; l1 jsonb; errs text := ''; n_bad int := 0; n_rows int;
        o1 boolean; o2 boolean; o3 boolean; o4 boolean;
BEGIN
  IF to_regprocedure('core.georef_vector_problem(jsonb)') IS NULL THEN
    INSERT INTO t_result VALUES (274, '向量檔的定位檔', NULL, '0106 還沒套用');
    RETURN;
  END IF;
  PERFORM set_config('fgis.user', 'smoke-admin', true);
  INSERT INTO auth.app_user (username, display_name) VALUES ('smoke.geo5', '冒煙定位戊');
  PERFORM pg_temp.as_editor(ARRAY['smoke.geo5']);
  pts := '[{"no":1,"col":-40.5,"row":55,"x":217000,"y":2672000,"enabled":true,"srcFrom":"image","dstFrom":"map"},
           {"no":2,"col":215000.123,"row":2670000.456,"x":217010,"y":2672010,"enabled":true,"srcFrom":"input","dstFrom":"map"},
           {"no":3,"col":0,"row":-3,"x":217020,"y":2672020,"enabled":false,"srcFrom":"image","dstFrom":"input"}]';
  info := '{"srs":"local","encoding":"big5","layers":[{"name":"BLD","count":12},{"name":"RD","count":3}]}';
  PERFORM set_config('fgis.user', 'smoke.geo5', true);
  -- 帶了寬高也不存（向量檔沒有像素）
  r1 := edit.georef_put('smoke.geo5', jsonb_build_object('kind', 'vector', 'sha256', sv, 'fileName', 'plan.dxf', 'fileSize', 99, 'width', 10, 'height', 10,
          'method', 'pwaffine', 'points', pts, 'vector', info));
  g1 := edit.georef_get('smoke.geo5', 'vector', sv);
  o1 := r1 ->> 'kind' = 'vector' AND g1 -> 'vector' = info AND g1 -> 'points' = pts AND g1 ->> 'width' IS NULL AND g1 ->> 'method' = 'pwaffine';
  -- 同一個 SHA-256 的影像另一份；清單各自分開、向量檔的清單帶檔案資訊
  PERFORM edit.georef_put('smoke.geo5', jsonb_build_object('kind', 'image', 'sha256', sv, 'fileName', 'plan.png', 'fileSize', 5, 'width', 100, 'height', 100,
          'method', 'tps', 'points', '[]'::jsonb));
  l1 := edit.georef_list('smoke.geo5', 'vector');
  SELECT count(*) INTO n_rows FROM core.georef_record WHERE owner = 'smoke.geo5' AND sha256 = sv;
  o2 := jsonb_array_length(l1) = 1 AND l1 -> 0 -> 'vector' = info AND (l1 -> 0 ->> 'pointCount')::int = 3 AND (l1 -> 0 ->> 'enabledCount')::int = 2 AND n_rows = 2
        AND jsonb_array_length(edit.georef_list('smoke.geo5', 'image')) = 1;
  -- 擋下：每一種都要被擋
  DECLARE bad jsonb; base jsonb := jsonb_build_object('kind', 'vector', 'sha256', repeat('f6', 32), 'fileName', 'x.dxf', 'fileSize', 1, 'method', 'pwaffine',
                                                      'points', '[]'::jsonb, 'vector', info);
  BEGIN
    FOREACH bad IN ARRAY ARRAY[
      base || '{"method":"tps"}',                                                  -- 向量檔用影像的方法
      base - 'vector',                                                             -- 沒有檔案資訊
      base || '{"vector":{"srs":3826,"encoding":"auto","layers":[{"name":"a","count":1}]}}',   -- 坐標系統是數字不是文字
      base || '{"vector":{"srs":"3857","encoding":"auto","layers":[{"name":"a","count":1}]}}', -- 不認得的坐標系統
      base || '{"vector":{"srs":"32661","encoding":"auto","layers":[{"name":"a","count":1}]}}', -- UTM 沒有第 61 帶（0132）
      base || '{"vector":{"srs":"local","encoding":"auto","layers":[]}}',          -- 沒有圖層
      base || '{"vector":{"srs":"local","encoding":"auto","layers":[{"name":"a","count":-1}]}}', -- 筆數是負的
      base || '{"vector":{"srs":"local","encoding":"auto","layers":[{"name":"a","count":1}],"x":1}}', -- 不認得的欄位
      jsonb_build_object('kind', 'image', 'sha256', repeat('f6', 32), 'fileName', 'x.png', 'fileSize', 1, 'width', 10, 'height', 10,
                         'method', 'pwaffine', 'points', '[]'::jsonb),             -- 影像用分段仿射
      jsonb_build_object('kind', 'image', 'sha256', repeat('f6', 32), 'fileName', 'x.png', 'fileSize', 1, 'width', 10, 'height', 10,
                         'method', 'tps', 'points', pts)                           -- 影像的來源點是負的
    ] LOOP
      BEGIN
        PERFORM edit.georef_put('smoke.geo5', bad);
        errs := errs || '沒擋：' || left(bad::text, 60) || '；';
      EXCEPTION WHEN OTHERS THEN
        n_bad := n_bad + 1;
      END;
    END LOOP;
  END;
  -- UTM 的讀入坐標系統存得進去（0132）
  PERFORM edit.georef_put('smoke.geo5', jsonb_build_object('kind', 'vector', 'sha256', repeat('b8', 32), 'fileName', 'utm.dxf', 'fileSize', 1,
          'method', 'pwaffine', 'points', '[]'::jsonb, 'vector', jsonb_set(info, '{srs}', '"32651"')));
  o3 := n_bad = 10 AND errs = '' AND edit.georef_get('smoke.geo5', 'vector', repeat('b8', 32)) -> 'vector' ->> 'srs' = '32651';
  -- 直接寫表：向量檔沒有檔案資訊、影像帶檔案資訊都被 CHECK 擋
  o4 := true;
  BEGIN
    INSERT INTO core.georef_record (owner, kind, sha256, file_name, file_size, method, points) VALUES ('smoke.geo5', 'vector', repeat('a7', 32), 'y.dxf', 1, 'pwaffine', '[]');
    o4 := false;
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO core.georef_record (owner, kind, sha256, file_name, file_size, width, height, vector, method, points)
    VALUES ('smoke.geo5', 'image', repeat('a7', 32), 'y.png', 1, 10, 10, info, 'tps', '[]');
    o4 := false;
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  INSERT INTO t_result VALUES (274, '向量檔的定位檔（存得進去、負的來源點、檔案資訊、方法分種類、清單、CHECK）',
    COALESCE(o1 AND o2 AND o3 AND o4, false),
    format('[%s] 存讀 %s；清單 %s 份、同 SHA 共 %s 份；擋下 %s／10 %s；直接寫表 %s',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1), left(COALESCE(o4::text, 'n'), 1)),
           COALESCE(o1::text, 'NULL'), jsonb_array_length(l1), n_rows, n_bad, errs, o4));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (274, '向量檔的定位檔', false, SQLERRM);
END $$;

-- 275. 每人保留的定位檔份數（0106；使用者 2026-11-22「每人只保留最新的 20 份，新的會自動擠掉最舊的」）：
--      系統參數 edit.georef_keep 預設 20（1～200）；影像與向量檔合計；存新的一份後最久沒儲存的被刪、回應的 evicted 寫出被刪的；
--      再存一次舊的那份會變成最新的（依儲存時間，不是建立時間）；別人的不受影響；被刪的有異動紀錄
DO $$
DECLARE pts jsonb := '[]'; i int; r21 jsonb; r22 jsonb; n_a int; n_b int; n_log int; has1 boolean; has2 boolean; has3 boolean; has21 boolean; setting record;
        o1 boolean; o2 boolean; o3 boolean; o4 boolean;
        sha_of text[] := ARRAY[]::text[];
BEGIN
  IF to_regprocedure('core.georef_trim(text)') IS NULL THEN
    INSERT INTO t_result VALUES (275, '每人保留的定位檔份數', NULL, '0106 還沒套用');
    RETURN;
  END IF;
  SELECT value, min_value, max_value INTO setting FROM core.app_setting WHERE key = 'edit.georef_keep';
  PERFORM set_config('fgis.user', 'smoke-admin', true);
  INSERT INTO auth.app_user (username, display_name) VALUES ('smoke.geo6', '冒煙定位己'), ('smoke.geo7', '冒煙定位庚');
  PERFORM pg_temp.as_editor(ARRAY['smoke.geo6', 'smoke.geo7']);
  FOR i IN 1..22 LOOP sha_of := sha_of || lpad(to_hex(i), 64, '0'); END LOOP;
  PERFORM set_config('fgis.user', 'smoke.geo6', true);
  -- 別人的一份（存在最前面，最舊）
  PERFORM edit.georef_put('smoke.geo7', jsonb_build_object('sha256', sha_of[1], 'fileName', 'other.jpg', 'fileSize', 1, 'width', 10, 'height', 10, 'method', 'tps', 'points', pts));
  -- 別人的那份是全部裡面最舊的：刪的時候不看擁有者就會先刪到它
  UPDATE core.georef_record SET updated_at = now() - interval '1 day', created_at = now() - interval '1 day' WHERE owner = 'smoke.geo7';
  -- 己存 20 份：前 10 份影像、後 10 份向量檔（合計）；儲存時間照順序往前推（第 1 份最舊）
  FOR i IN 1..20 LOOP
    IF i <= 10 THEN
      PERFORM edit.georef_put('smoke.geo6', jsonb_build_object('sha256', sha_of[i], 'fileName', format('f%s.jpg', i), 'fileSize', 1, 'width', 10, 'height', 10, 'method', 'tps', 'points', pts));
    ELSE
      PERFORM edit.georef_put('smoke.geo6', jsonb_build_object('kind', 'vector', 'sha256', sha_of[i], 'fileName', format('f%s.dxf', i), 'fileSize', 1, 'method', 'pwaffine', 'points', pts,
              'vector', '{"srs":"local","encoding":"auto","layers":[{"name":"a","count":1}]}'::jsonb));
    END IF;
    -- 建立時間反過來（第 1 份最新建立）：依建立時間刪的話會刪錯
    UPDATE core.georef_record SET updated_at = now() - make_interval(mins => 30 - i), created_at = now() - make_interval(mins => i)
    WHERE owner = 'smoke.geo6' AND sha256 = sha_of[i];
  END LOOP;
  -- 第 21 份：擠掉最舊的第 1 份
  r21 := edit.georef_put('smoke.geo6', jsonb_build_object('sha256', sha_of[21], 'fileName', 'f21.jpg', 'fileSize', 1, 'width', 10, 'height', 10, 'method', 'tps', 'points', pts));
  -- 再存一次第 2 份（變成最新的），再存第 22 份：擠掉的是第 3 份、不是第 2 份
  PERFORM edit.georef_put('smoke.geo6', jsonb_build_object('sha256', sha_of[2], 'fileName', 'f2.jpg', 'fileSize', 1, 'width', 10, 'height', 10, 'method', 'tps', 'points', pts));
  r22 := edit.georef_put('smoke.geo6', jsonb_build_object('sha256', sha_of[22], 'fileName', 'f22.jpg', 'fileSize', 1, 'width', 10, 'height', 10, 'method', 'tps', 'points', pts));
  SELECT count(*) INTO n_a FROM core.georef_record WHERE owner = 'smoke.geo6';
  SELECT count(*) INTO n_b FROM core.georef_record WHERE owner = 'smoke.geo7';
  has1 := EXISTS (SELECT 1 FROM core.georef_record WHERE owner = 'smoke.geo6' AND sha256 = sha_of[1]);
  has2 := EXISTS (SELECT 1 FROM core.georef_record WHERE owner = 'smoke.geo6' AND sha256 = sha_of[2]);
  has3 := EXISTS (SELECT 1 FROM core.georef_record WHERE owner = 'smoke.geo6' AND sha256 = sha_of[3]);
  has21 := EXISTS (SELECT 1 FROM core.georef_record WHERE owner = 'smoke.geo6' AND sha256 = sha_of[21]);
  SELECT count(*) INTO n_log FROM core.change_log WHERE table_name = 'core.georef_record' AND op = 'D' AND old_row ->> 'owner' = 'smoke.geo6';
  o1 := setting.value = 20 AND setting.min_value = 1 AND setting.max_value = 200;
  o2 := n_a = 20 AND NOT has1 AND has2 AND NOT has3 AND has21;
  o3 := r21 -> 'evicted' = jsonb_build_array(jsonb_build_object('kind', 'image', 'fileName', 'f1.jpg', 'sha256', sha_of[1]))
        AND r22 -> 'evicted' -> 0 ->> 'fileName' = 'f3.jpg' AND jsonb_array_length(r22 -> 'evicted') = 1 AND n_log = 2;
  o4 := n_b = 1;
  INSERT INTO t_result VALUES (275, '每人保留的定位檔份數（預設 20、合計、最舊的先刪、再存一次算最新、別人的不動、異動紀錄）',
    COALESCE(o1 AND o2 AND o3 AND o4, false),
    format('[%s] 參數 %s（%s～%s）；己 %s 份（第 1 份 %s、第 2 份 %s、第 3 份 %s、第 21 份 %s）；刪 %s／%s；異動 %s 筆；庚 %s 份',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1), left(COALESCE(o4::text, 'n'), 1)),
           setting.value, setting.min_value, setting.max_value, n_a, has1, has2, has3, has21,
           COALESCE(r21 ->> 'evicted', 'NULL'), COALESCE(r22 -> 'evicted' -> 0 ->> 'fileName', 'NULL'), n_log, n_b));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (275, '每人保留的定位檔份數', false, SQLERRM);
END $$;

-- 276. 英文名稱欄位（0107；決策紀錄第 40 條）：core.feature.name_en 有 CHECK（前後空白、空字串擋）；其他名稱不能再存 en；
--      圖磚函式讀英文名稱的 pub.feature_name_en 是 martin_ro 讀得到的
DO $$
DECLARE f bigint; e1 text; e2 text; e3 text; n int;
BEGIN
  IF to_regclass('pub.feature_name_en') IS NULL THEN
    INSERT INTO t_result VALUES (276, '英文名稱欄位', NULL, '0107 還沒套用');
    RETURN;
  END IF;
  INSERT INTO core.feature (name, no_geom) VALUES ('冒煙英文名稱欄位', true) RETURNING id INTO f;   -- 沒有幾何：後面的完整性檢查不擋
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'LMK.LIFE.CONV', true);
  BEGIN
    INSERT INTO core.feature_name (feature_id, name, name_type) VALUES (f, 'Smoke EN', 'en');
  EXCEPTION WHEN check_violation THEN e1 := 'check';
  END;
  BEGIN
    UPDATE core.feature SET name_en = ' Smoke EN' WHERE id = f;
  EXCEPTION WHEN check_violation THEN e2 := 'check';
  END;
  BEGIN
    UPDATE core.feature SET name_en = '' WHERE id = f;
  EXCEPTION WHEN check_violation THEN e3 := 'check';
  END;
  UPDATE core.feature SET name_en = 'Smoke EN Field' WHERE id = f;
  SET LOCAL ROLE martin_ro;
  SELECT count(*) INTO n FROM pub.feature_name_en WHERE id = f AND name_en = 'Smoke EN Field';
  RESET ROLE;
  INSERT INTO t_result VALUES (276, '英文名稱欄位（CHECK 擋前後空白與空字串、其他名稱不能存 en、martin_ro 讀得到）',
    COALESCE(e1 = 'check' AND e2 = 'check' AND e3 = 'check' AND n = 1, false),
    format('其他名稱 en %s；前後空白 %s；空字串 %s；martin_ro 讀到 %s 筆', COALESCE(e1, '沒擋'), COALESCE(e2, '沒擋'), COALESCE(e3, '沒擋'), n));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (276, '英文名稱欄位', false, SQLERRM);
END $$;

-- 277. 圖磚帶英文名稱（0107）：海上的測試便利商店（有主要名稱與英文名稱）、只有英文名稱的測試建物。
--      地標點 z17 的圖磚兩種名稱都有；建物 z17 有英文名稱、z16 沒有（出現條件同 label）。以 martin_ro 呼叫
DO $$
DECLARE g bigint; f bigint; gb bigint; fb bigint; t17 record; tb17 record; tb16 record;
        lp bytea; b17 bytea; b16 bytea; base int;
        zh bytea := convert_to('冒煙英文名地標', 'UTF8'); en bytea := convert_to('Smoke English Landmark', 'UTF8');
        ben bytea := convert_to('Smoke English Building', 'UTF8');
BEGIN
  IF to_regclass('pub.feature_name_en') IS NULL THEN
    INSERT INTO t_result VALUES (277, '圖磚帶英文名稱', NULL, '0107 還沒套用');
    RETURN;
  END IF;
  SELECT * INTO t17 FROM pg_temp.tile_of(154800, 2454800, 17);
  SELECT * INTO tb17 FROM pg_temp.tile_of(155200, 2454800, 17);
  SELECT * INTO tb16 FROM pg_temp.tile_of(155200, 2454800, 16);
  -- 基準：放資料前這兩格已有東西（真實資料或別的測試）→ 無法驗證
  base := COALESCE(length(pub.tile_landmark_point(17, t17.tx, t17.ty)), 0) + COALESCE(length(pub.tile_building(17, tb17.tx, tb17.ty)), 0);
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_SetSRID(ST_MakePoint(154800, 2454800), 3826)), 'osm') RETURNING id INTO g;
  INSERT INTO core.feature (name, name_en) VALUES ('冒煙英文名地標', 'Smoke English Landmark') RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'LMK.LIFE.CONV', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (f, g, 'anchor');
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_Buffer(ST_SetSRID(ST_MakePoint(155200, 2454800), 3826), 20, 1)), 'tc_bld') RETURNING id INTO gb;
  INSERT INTO core.feature (name_en) VALUES ('Smoke English Building') RETURNING id INTO fb;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (fb, 'STR.BLD', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (fb, gb, 'footprint');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SET LOCAL ROLE martin_ro;
  lp := COALESCE(pub.tile_landmark_point(17, t17.tx, t17.ty), '');
  b17 := COALESCE(pub.tile_building(17, tb17.tx, tb17.ty), '');
  b16 := COALESCE(pub.tile_building(16, tb16.tx, tb16.ty), '');
  RESET ROLE;
  INSERT INTO t_result VALUES (277, '圖磚帶英文名稱（地標點兩種名稱都有；建物 z17 有、z16 沒有；martin_ro）',
    CASE WHEN base > 0 THEN NULL ELSE
      position(zh IN lp) > 0 AND position(en IN lp) > 0 AND position(convert_to('label_en', 'UTF8') IN lp) > 0
      AND position(ben IN b17) > 0 AND length(b16) > 0 AND position(ben IN b16) = 0 END,
    CASE WHEN base > 0 THEN format('測試位置已有資料（基準 %s bytes）', base) ELSE
      format('地標點 %s B 主要名稱=%s 英文=%s；建物 z17 英文=%s、z16 %s B 英文=%s',
             length(lp), position(zh IN lp) > 0, position(en IN lp) > 0, position(ben IN b17) > 0, length(b16), position(ben IN b16) > 0) END);
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (277, '圖磚帶英文名稱', false, SQLERRM);
END $$;

-- 278. 通用編輯的英文名稱（0107）：新增時帶（前後空白去掉）、修改別的欄位時不動、改成別的、清掉（空白＝沒有）；每次有改版本號 +1
DO $$
DECLARE l bigint; v0 int; v1 int; v2 int; v3 int; e1 text; e2 text; e3 text; n0 text; n1 text; n2 text; n3 text;
        o1 boolean; o2 boolean; o3 boolean;
BEGIN
  IF to_regclass('pub.feature_name_en') IS NULL THEN
    INSERT INTO t_result VALUES (278, '通用編輯的英文名稱', NULL, '0107 還沒套用');
    RETURN;
  END IF;
  l := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, name_en, type_code, new_role, new_geom) VALUES ('冒煙英文名編輯', '  Smoke Edit EN  ', 'LMK.LIFE.CONV', 'anchor', %s)$q$,
                              pg_temp.pt(154800, 2455400)));
  IF l IS NULL THEN
    INSERT INTO t_result VALUES (278, '通用編輯的英文名稱', false, '新增失敗：' || current_setting('t.err', true));
    RETURN;
  END IF;
  SELECT name_en INTO n0 FROM edit.feature WHERE id = l;
  v0 := pg_temp.ver(l);
  -- 只改名稱（UPDATE 沒寫到 name_en＝照舊）
  e1 := pg_temp.app(format($q$UPDATE edit.feature SET name = '冒煙英文名編輯乙', base_version = %s WHERE id = %s$q$, v0, l));
  v1 := pg_temp.ver(l);
  SELECT name_en INTO n1 FROM core.feature WHERE id = l;
  e2 := pg_temp.app(format($q$UPDATE edit.feature SET name_en = 'Smoke Edit EN 2', base_version = %s WHERE id = %s$q$, v1, l));
  v2 := pg_temp.ver(l);
  SELECT name_en INTO n2 FROM core.feature WHERE id = l;
  e3 := pg_temp.app(format($q$UPDATE edit.feature SET name_en = '   ', base_version = %s WHERE id = %s$q$, v2, l));
  v3 := pg_temp.ver(l);
  SELECT name_en INTO n3 FROM core.feature WHERE id = l;
  o1 := n0 IS NOT DISTINCT FROM 'Smoke Edit EN';
  o2 := e1 IS NULL AND n1 IS NOT DISTINCT FROM 'Smoke Edit EN' AND v1 = v0 + 1;
  o3 := e2 IS NULL AND e3 IS NULL AND n2 IS NOT DISTINCT FROM 'Smoke Edit EN 2' AND v2 = v1 + 1 AND n3 IS NULL AND v3 = v2 + 1;
  INSERT INTO t_result VALUES (278, '通用編輯的英文名稱（新增去空白、改別的欄位不動、改、清掉；版本號）',
    COALESCE(o1 AND o2 AND o3, false),
    format('[%s] 新增 %s；只改名稱 %s（v%s→%s）%s；改 %s（v%s）%s；清掉 %s（v%s）%s',
           concat(left(COALESCE(o1::text, 'n'), 1), left(COALESCE(o2::text, 'n'), 1), left(COALESCE(o3::text, 'n'), 1)),
           COALESCE(n0, 'NULL'), COALESCE(n1, 'NULL'), v0, v1, COALESCE(e1, ''), COALESCE(n2, 'NULL'), v2, COALESCE(e2, ''),
           COALESCE(n3, 'NULL'), v3, COALESCE(e3, '')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (278, '通用編輯的英文名稱', false, SQLERRM);
END $$;

-- 279. 截斷、拆開時新的一筆複製英文名稱（0107；edit.clone_feature，同名稱）
DO $$
DECLARE f bigint; nf bigint; ne text;
BEGIN
  IF to_regclass('pub.feature_name_en') IS NULL THEN
    INSERT INTO t_result VALUES (279, '截斷、拆開時複製英文名稱', NULL, '0107 還沒套用');
    RETURN;
  END IF;
  INSERT INTO core.feature (name, name_en, no_geom) VALUES ('冒煙複製英文名', 'Smoke Clone EN', true) RETURNING id INTO f;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (f, 'LMK.LIFE.CONV', true);
  nf := edit.clone_feature(f);
  UPDATE core.feature SET no_geom = true WHERE id = nf;   -- 新的一筆沒有形狀（實際使用時接著搬形狀過去）
  SELECT name_en INTO ne FROM core.feature WHERE id = nf;
  INSERT INTO t_result VALUES (279, '截斷、拆開時新的一筆複製英文名稱（edit.clone_feature）',
    ne IS NOT DISTINCT FROM 'Smoke Clone EN', format('新的一筆 #%s 英文名稱 %s', nf, COALESCE(ne, 'NULL')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (279, '截斷、拆開時複製英文名稱', false, SQLERRM);
END $$;

-- 280. 語言檔的格式（0108；決策紀錄第 40 條「修改」）：內容要是 {索引: {text, en}}；索引以點分段；多的欄位、不是字串、太長擋；語言代碼的寫法擋
DO $$
DECLARE e1 text; e2 text; e3 text; e4 text; e5 text; ok_good boolean;
BEGIN
  IF to_regclass('core.ui_language') IS NULL THEN
    INSERT INTO t_result VALUES (280, '語言檔的格式', NULL, '0108 還沒套用');
    RETURN;
  END IF;
  PERFORM set_config('fgis.user', 'smoke-admin', true);
  PERFORM admin.ui_language_add('zz', 'Smoke', '冒煙語');
  ok_good := admin.ui_language_upload('zz', 'zz.yaml', '{"browse.title": {"text": "Smoke map", "en": "Map"}, "common.ok": {"text": ""}}', 1) = 2;
  BEGIN PERFORM admin.ui_language_upload('zz', 'zz.yaml', '{"title": {"text": "x"}}', 2); EXCEPTION WHEN check_violation THEN e1 := 'check'; END;
  BEGIN PERFORM admin.ui_language_upload('zz', 'zz.yaml', '{"a.b": {"text": 3}}', 2); EXCEPTION WHEN check_violation THEN e2 := 'check'; END;
  BEGIN PERFORM admin.ui_language_upload('zz', 'zz.yaml', '{"a.b": {"text": "x", "note": "y"}}', 2); EXCEPTION WHEN check_violation THEN e3 := 'check'; END;
  BEGIN PERFORM admin.ui_language_upload('zz', 'zz.yaml', jsonb_build_object('a.b', jsonb_build_object('text', repeat('x', 2001))), 2); EXCEPTION WHEN check_violation THEN e4 := 'check'; END;
  BEGIN PERFORM admin.ui_language_add('ZH_tw', 'Bad', '壞'); EXCEPTION WHEN check_violation THEN e5 := 'check'; END;
  INSERT INTO t_result VALUES (280, '語言檔的格式（正確的存得進去；索引不分段、不是字串、多的欄位、太長、代碼寫法錯都擋）',
    COALESCE(ok_good AND e1 = 'check' AND e2 = 'check' AND e3 = 'check' AND e4 = 'check' AND e5 = 'check', false),
    format('正確 %s；不分段 %s；不是字串 %s；多欄位 %s；太長 %s；代碼 %s', ok_good,
           COALESCE(e1, '沒擋'), COALESCE(e2, '沒擋'), COALESCE(e3, '沒擋'), COALESCE(e4, '沒擋'), COALESCE(e5, '沒擋')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (280, '語言檔的格式', false, SQLERRM);
END $$;

-- 281. 語言的新增、上傳、刪除（0108）：上傳比對版本號（舊的擋）；前端讀的只有譯文、沒有空的；異動紀錄；繁中、英文不能刪；其他可以刪；
--      初始內容（seed）已經有就不動
DO $$
DECLARE m jsonb; et text; e_ver text; e_del_zh text; e_del_en text; seeded boolean; seeded2 boolean; n_log int; gone boolean; zh_before jsonb; zh_after jsonb;
BEGIN
  IF to_regclass('core.ui_language') IS NULL THEN
    INSERT INTO t_result VALUES (281, '語言的新增、上傳、刪除', NULL, '0108 還沒套用');
    RETURN;
  END IF;
  PERFORM set_config('fgis.user', 'smoke-admin', true);
  PERFORM admin.ui_language_add('zy', 'Smoke Two', '冒煙二');
  PERFORM admin.ui_language_upload('zy', 'zy.yaml', '{"browse.title": {"text": "Smoke two", "en": "Map"}, "common.ok": {"text": ""}}', 1);
  BEGIN PERFORM admin.ui_language_upload('zy', 'zy.yaml', '{"browse.title": {"text": "old"}}', 1); EXCEPTION WHEN serialization_failure THEN e_ver := 'ver'; END;
  SELECT u.messages, u.etag INTO m, et FROM api.ui_messages('zy') u;
  -- 繁中、英文：還沒有就先建（第一次部署前跑冒煙測試的情況），再試刪
  PERFORM admin.ui_language_seed('zh-TW', 'Chinese (Traditional)', '繁體中文', '{}');
  PERFORM admin.ui_language_seed('en', 'English', 'English', '{}');
  SELECT messages INTO zh_before FROM core.ui_language WHERE code = 'zh-TW';
  seeded := admin.ui_language_seed('zh-TW', 'Chinese (Traditional)', '繁體中文', '{"smoke.seed": {"text": "冒煙"}}');
  SELECT messages INTO zh_after FROM core.ui_language WHERE code = 'zh-TW';
  seeded2 := admin.ui_language_seed('zx', 'Smoke Seed', '冒煙種', '{}');
  BEGIN PERFORM admin.ui_language_delete('zh-TW'); EXCEPTION WHEN check_violation THEN e_del_zh := 'check'; END;
  BEGIN DELETE FROM core.ui_language WHERE code = 'en'; EXCEPTION WHEN check_violation THEN e_del_en := 'check'; END;
  PERFORM admin.ui_language_delete('zy');
  gone := NOT EXISTS (SELECT 1 FROM core.ui_language WHERE code = 'zy');
  SELECT count(*) INTO n_log FROM core.change_log WHERE table_name = 'core.ui_language' AND row_key ->> 'code' = 'zy';
  INSERT INTO t_result VALUES (281, '語言的新增、上傳、刪除（版本號、前端只拿到譯文、繁中英文不能刪、seed 不覆蓋、異動紀錄）',
    COALESCE(e_ver = 'ver' AND m = '{"browse.title": "Smoke two"}'::jsonb AND et IS NOT NULL
             AND NOT seeded AND zh_after = zh_before AND seeded2
             AND e_del_zh = 'check' AND e_del_en = 'check' AND gone AND n_log = 3, false),
    format('舊版本 %s；前端讀到 %s；seed 已有 %s（內容不變 %s）、新的 %s；刪繁中 %s、英文 %s；刪冒煙 %s；異動 %s 筆',
           COALESCE(e_ver, '沒擋'), m, seeded, zh_after = zh_before, seeded2, COALESCE(e_del_zh, '沒擋'), COALESCE(e_del_en, '沒擋'), gone, n_log));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (281, '語言的新增、上傳、刪除', false, SQLERRM);
END $$;

-- 282. 帳號記住語言（0108）：後端（fgis_app）改得了自己的 locale；寫法錯擋；語言不存在也存得進去（前端退回瀏覽器語言）
DO $$
DECLARE uid bigint; e_bad text; e_app text; loc text; loc2 text;
BEGIN
  IF to_regclass('core.ui_language') IS NULL THEN
    INSERT INTO t_result VALUES (282, '帳號記住語言', NULL, '0108 還沒套用');
    RETURN;
  END IF;
  INSERT INTO auth.app_user (username, display_name) VALUES ('smoke.locale', '冒煙語言') RETURNING id INTO uid;
  e_app := pg_temp.app(format($q$UPDATE auth.app_user SET locale = 'en' WHERE id = %s$q$, uid));
  SELECT locale INTO loc FROM auth.app_user WHERE id = uid;
  BEGIN UPDATE auth.app_user SET locale = 'english' WHERE id = uid; EXCEPTION WHEN check_violation THEN e_bad := 'check'; END;
  UPDATE auth.app_user SET locale = 'tlh' WHERE id = uid;   -- 沒有這個語言檔也照存
  SELECT locale INTO loc2 FROM auth.app_user WHERE id = uid;
  INSERT INTO t_result VALUES (282, '帳號記住語言（fgis_app 改得了、寫法錯擋、沒有的語言也照存）',
    COALESCE(e_app IS NULL AND loc = 'en' AND e_bad = 'check' AND loc2 = 'tlh', false),
    format('fgis_app %s → %s；寫法錯 %s；沒有的語言 %s', COALESCE(e_app, '可以'), COALESCE(loc, 'NULL'), COALESCE(e_bad, '沒擋'), COALESCE(loc2, 'NULL')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (282, '帳號記住語言', false, SQLERRM);
END $$;

-- 283. 狀態與內建圖層都有英文名稱（0109）
DO $$
DECLARE st text; ly text;
BEGIN
  IF to_regclass('ref.district_name_en') IS NULL THEN
    INSERT INTO t_result VALUES (283, '狀態與內建圖層的英文名稱', NULL, '0109 還沒套用');
    RETURN;
  END IF;
  SELECT string_agg(code, '、' ORDER BY code) INTO st FROM ref.feature_status WHERE name_en IS NULL;
  SELECT string_agg(code, '、' ORDER BY code) INTO ly FROM core.map_layer WHERE builtin AND name_en IS NULL;
  INSERT INTO t_result VALUES (283, '狀態與內建圖層都有英文名稱（停用／歇業＝Closed）',
    st IS NULL AND ly IS NULL AND (SELECT name_en FROM ref.feature_status WHERE code = 'inactive') = 'Closed',
    format('沒有英文的狀態：%s；內建圖層：%s；inactive＝%s', COALESCE(st, '無'), COALESCE(ly, '無'),
           COALESCE((SELECT name_en FROM ref.feature_status WHERE code = 'inactive'), 'NULL')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (283, '狀態與內建圖層的英文名稱', false, SQLERRM);
END $$;

-- 284. 英文名稱的對照 api.i18n_names（0109）：後端呼叫得了、服務帳號與 PUBLIC 不行；鄉鎮市區與村里只回有圖徵的鄉鎮市區
--      （中區 66000010＝Central District、它的村里 66000010001＝Jiguang Vil.；連江縣南竿鄉 09007010 不在）；
--      狀態、圖層、分類（同一交易內給 LMK 填英文）都在；中文名稱查代碼（中區、中區|光復里 66000010005）
DO $$
DECLARE j jsonb; e_app text; pub boolean; mro boolean;
BEGIN
  IF to_regprocedure('api.i18n_names()') IS NULL THEN
    INSERT INTO t_result VALUES (284, '英文名稱的對照', NULL, '0109 還沒套用');
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.feature WHERE left(village_code, 8) = '66000010') THEN
    INSERT INTO t_result VALUES (284, '英文名稱的對照', NULL, '中區沒有圖徵（資料是空的）');
    RETURN;
  END IF;
  UPDATE core.feature_type SET name_en = 'Smoke landmarks' WHERE code = 'LMK';
  e_app := pg_temp.app('SELECT api.i18n_names()');
  pub := has_function_privilege('public', 'api.i18n_names()', 'EXECUTE');
  mro := has_function_privilege('martin_ro', 'api.i18n_names()', 'EXECUTE');
  j := api.i18n_names();
  INSERT INTO t_result VALUES (284, '英文名稱的對照（後端可讀、只回有圖徵的鄉鎮市區、狀態圖層分類都在）',
    COALESCE(e_app IS NULL AND NOT pub AND NOT mro
      AND j -> 'towns' ->> '66000010' = 'Central District' AND j -> 'villages' ->> '66000010001' = 'Jiguang Vil.'
      AND NOT (j -> 'towns' ? '09007010') AND NOT (j -> 'villages' ? '09007010001')
      AND j -> 'statuses' ->> 'active' = 'In use' AND j -> 'layers' ->> 'building' = 'Buildings'
      AND j -> 'types' ->> 'LMK' = 'Smoke landmarks'
      AND j -> 'typeParents' ->> 'STR.BLD' = 'STR' AND NOT (j -> 'typeParents' ? 'LMK')
      AND j -> 'placeCodes' ->> '中區' = '66000010' AND j -> 'placeCodes' ->> '中區|光復里' = '66000010005', false),
    format('fgis_app %s；PUBLIC %s、martin_ro %s；鄉鎮市區 %s 個（中區 %s、南竿 %s）；村里 %s 個；狀態 %s；圖層 %s；分類 LMK %s；中文查代碼 中區 %s、光復里 %s',
           COALESCE(e_app, '可以'), pub, mro, (SELECT count(*) FROM jsonb_object_keys(j -> 'towns')),
           COALESCE(j -> 'towns' ->> '66000010', 'NULL'), COALESCE(j -> 'towns' ->> '09007010', '不在'),
           (SELECT count(*) FROM jsonb_object_keys(j -> 'villages')), COALESCE(j -> 'statuses' ->> 'active', 'NULL'),
           COALESCE(j -> 'layers' ->> 'building', 'NULL'), COALESCE(j -> 'types' ->> 'LMK', 'NULL'),
           COALESCE(j -> 'placeCodes' ->> '中區', 'NULL'), COALESCE(j -> 'placeCodes' ->> '中區|光復里', 'NULL')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (284, '英文名稱的對照', false, SQLERRM);
END $$;

-- 285. 後台寫英文名稱（0109）：新增時帶（前後空白去掉）；修改時 NULL＝不動（停用選項、只改排序不會清掉）、空字串＝清掉、給新的就換；
--      代碼表、選項、屬性欄位、圖層都一樣；後台讀出來有 nameEn；對照 api.i18n_names 跟著變
DO $$
DECLARE aid integer; l1 text; l2 text; i1 text; a1 text; a2 text; a3 text; m1 text; m2 text; m0 text; j jsonb;
  rd_layer text; rd_list text; rd_item text; rd_attr text;
BEGIN
  IF to_regprocedure('api.i18n_names()') IS NULL THEN
    INSERT INTO t_result VALUES (285, '後台寫英文名稱', NULL, '0109 還沒套用');
    RETURN;
  END IF;
  -- 代碼表與選項
  PERFORM admin.add_code_list('smoke_en', '冒煙英文代碼表', NULL, ' Smoke list ');
  PERFORM admin.set_code_item('smoke_en', 'a', '甲', NULL, NULL, 'Alpha');
  PERFORM admin.set_code_item('smoke_en', 'a', '甲', 5, 'retired', NULL);   -- 只改排序、停用
  SELECT name_en INTO i1 FROM core.code_list_item WHERE list_code = 'smoke_en' AND code = 'a';
  PERFORM admin.set_code_list('smoke_en', '冒煙英文代碼表', NULL, NULL, NULL);
  SELECT name_en INTO l1 FROM core.code_list WHERE code = 'smoke_en';
  j := api.i18n_names();
  rd_list := (SELECT x ->> 'nameEn' FROM jsonb_array_elements(admin.code_lists()) x WHERE x ->> 'code' = 'smoke_en');
  rd_item := (SELECT i ->> 'nameEn' FROM jsonb_array_elements(admin.code_lists()) x, jsonb_array_elements(x -> 'items') i
              WHERE x ->> 'code' = 'smoke_en' AND i ->> 'code' = 'a');
  PERFORM admin.set_code_list('smoke_en', '冒煙英文代碼表', NULL, NULL, '');
  SELECT name_en INTO l2 FROM core.code_list WHERE code = 'smoke_en';
  -- 屬性欄位
  aid := admin.add_attr_def('LMK', 'smoke_en', '冒煙英文欄位', 'text', NULL, false, NULL, NULL, NULL, NULL, NULL, 'Smoke field');
  PERFORM admin.set_attr_def(aid, '冒煙英文欄位二', false, NULL, NULL, NULL, NULL, NULL, NULL);
  SELECT name_en INTO a1 FROM core.type_attr_def WHERE id = aid;
  rd_attr := (SELECT x ->> 'nameEn' FROM jsonb_array_elements(admin.attr_defs('LMK')) x WHERE (x ->> 'id')::integer = aid);
  PERFORM admin.set_attr_def(aid, '冒煙英文欄位二', false, NULL, NULL, NULL, NULL, NULL, 'Smoke field 2');
  SELECT name_en INTO a2 FROM core.type_attr_def WHERE id = aid;
  PERFORM admin.set_attr_def(aid, '冒煙英文欄位二', false, NULL, NULL, NULL, NULL, NULL, '  ');
  SELECT name_en INTO a3 FROM core.type_attr_def WHERE id = aid;
  -- 圖層
  PERFORM admin.save_map_layer('smoke_en', '冒煙英文圖層', true, 'Smoke layer');
  SELECT name_en INTO m0 FROM core.map_layer WHERE code = 'smoke_en';
  PERFORM admin.save_map_layer('smoke_en', '冒煙英文圖層二', false, NULL);
  SELECT name_en INTO m1 FROM core.map_layer WHERE code = 'smoke_en';
  rd_layer := (SELECT x ->> 'nameEn' FROM jsonb_array_elements(admin.map_layers() -> 'layers') x WHERE x ->> 'code' = 'smoke_en');
  PERFORM admin.save_map_layer('smoke_en', '冒煙英文圖層二', false, '');
  SELECT name_en INTO m2 FROM core.map_layer WHERE code = 'smoke_en';
  INSERT INTO t_result VALUES (285, '後台寫英文名稱（新增帶、NULL 不動、空白清掉；代碼表、選項、欄位、圖層；讀出與對照跟著變）',
    COALESCE(i1 = 'Alpha' AND l1 = 'Smoke list' AND l2 IS NULL AND rd_list = 'Smoke list' AND rd_item = 'Alpha'
      AND j -> 'codeLists' ->> 'smoke_en' = 'Smoke list' AND j -> 'codeItems' -> 'smoke_en' ->> 'a' = 'Alpha'
      AND a1 = 'Smoke field' AND rd_attr = 'Smoke field' AND a2 = 'Smoke field 2' AND a3 IS NULL
      AND m0 = 'Smoke layer' AND m1 = 'Smoke layer' AND rd_layer = 'Smoke layer' AND m2 IS NULL, false),
    format('選項停用後 %s；代碼表 不動 %s、讀出 %s、清掉 %s；欄位 不動 %s、讀出 %s、換 %s、清掉 %s；圖層 新增 %s、不動 %s、讀出 %s、清掉 %s',
           COALESCE(i1, 'NULL'), COALESCE(l1, 'NULL'), COALESCE(rd_list, 'NULL'), COALESCE(l2, 'NULL'),
           COALESCE(a1, 'NULL'), COALESCE(rd_attr, 'NULL'), COALESCE(a2, 'NULL'), COALESCE(a3, 'NULL'),
           COALESCE(m0, 'NULL'), COALESCE(m1, 'NULL'), COALESCE(rd_layer, 'NULL'), COALESCE(m2, 'NULL')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (285, '後台寫英文名稱', false, SQLERRM);
END $$;

-- 286. 只改英文名稱不重做預先做好的圖磚（0109）：分類、狀態、圖層的英文名稱改了，快取還在、沒有全部重做的要求；
--      改了別的欄位（圖層的預設開關）、新增一個狀態照舊全部重做
DO $$
DECLARE c1 integer; r1 timestamptz; c2 integer; r2 timestamptz; c3 integer; r3 timestamptz;
BEGIN
  IF to_regprocedure('tile.trg_dirty_unless_names()') IS NULL THEN
    INSERT INTO t_result VALUES (286, '只改英文名稱不重做圖磚', NULL, '0109 還沒套用');
    RETURN;
  END IF;
  DELETE FROM tile.queue;
  UPDATE tile.state SET all_requested_at = NULL;
  INSERT INTO tile.cache (source, z, x, y, mvt) VALUES ('building', 15, 27369, 14118, '\x01'::bytea) ON CONFLICT DO NOTHING;
  UPDATE core.feature_type SET name_en = 'Smoke tiles' WHERE code = 'LMK';
  UPDATE ref.feature_status SET name_en = 'Smoke in use' WHERE code = 'active';
  UPDATE core.map_layer SET name_en = 'Smoke buildings' WHERE code = 'building';
  SELECT count(*) INTO c1 FROM tile.cache;
  SELECT all_requested_at INTO r1 FROM tile.state;
  UPDATE core.map_layer SET default_on = NOT default_on WHERE code = 'building';
  SELECT count(*) INTO c2 FROM tile.cache;
  SELECT all_requested_at INTO r2 FROM tile.state;
  UPDATE tile.state SET all_requested_at = NULL;
  INSERT INTO tile.cache (source, z, x, y, mvt) VALUES ('building', 15, 27369, 14118, '\x01'::bytea) ON CONFLICT DO NOTHING;
  INSERT INTO ref.feature_status (code, name_zh, name_en, is_visible, sort_order) VALUES ('smoke_st', '冒煙狀態', 'Smoke', false, 99);
  SELECT count(*) INTO c3 FROM tile.cache;
  SELECT all_requested_at INTO r3 FROM tile.state;
  INSERT INTO t_result VALUES (286, '只改英文名稱不重做圖磚（改別的欄位、新增照舊全部重做）',
    c1 >= 1 AND r1 IS NULL AND c2 = 0 AND r2 IS NOT NULL AND c3 = 0 AND r3 IS NOT NULL,
    format('只改英文：快取 %s 列、要求 %s；改預設開關：快取 %s 列、要求 %s；新增狀態：快取 %s 列、要求 %s',
           c1, r1 IS NOT NULL, c2, r2 IS NOT NULL, c3, r3 IS NOT NULL));
  DELETE FROM tile.queue;
  UPDATE tile.state SET all_requested_at = NULL;
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (286, '只改英文名稱不重做圖磚', false, SQLERRM);
END $$;

-- 287. 鄉鎮市區、村里的英文名稱（0109；資料來源紀錄 D02、D05）：368 個鄉鎮市區、7,627 個村里；
--      ref.village 有名稱的村里、它們的鄉鎮市區都有英文（未編定村里沒有名稱也沒有英文）
DO $$
DECLARE nt integer; nv integer; miss_v integer; miss_t integer;
BEGIN
  IF to_regclass('ref.district_name_en') IS NULL THEN
    INSERT INTO t_result VALUES (287, '鄉鎮市區、村里的英文名稱', NULL, '0109 還沒套用');
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM ref.village) THEN
    INSERT INTO t_result VALUES (287, '鄉鎮市區、村里的英文名稱', NULL, 'ref.village 是空的');
    RETURN;
  END IF;
  SELECT count(*) FILTER (WHERE length(code) = 8), count(*) FILTER (WHERE length(code) = 11) INTO nt, nv FROM ref.district_name_en;
  SELECT count(*) INTO miss_v FROM ref.village v
  WHERE v.village_name IS NOT NULL AND NOT EXISTS (SELECT 1 FROM ref.district_name_en d WHERE d.code = v.village_code);
  SELECT count(DISTINCT left(v.village_code, 8)) INTO miss_t FROM ref.village v
  WHERE NOT EXISTS (SELECT 1 FROM ref.district_name_en d WHERE d.code = left(v.village_code, 8));
  INSERT INTO t_result VALUES (287, '鄉鎮市區、村里的英文名稱（368＋7,627；ref.village 有名稱的都有英文）',
    nt = 368 AND nv = 7627 AND miss_v = 0 AND miss_t = 0,
    format('鄉鎮市區 %s 個、村里 %s 個；沒有英文的村里 %s 個、鄉鎮市區 %s 個', nt, nv, miss_v, miss_t));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (287, '鄉鎮市區、村里的英文名稱', false, SQLERRM);
END $$;

-- 288. 語言檔的名詞變更紀錄（0110）：上傳時逐一比對譯文，新增、修改、刪除的各記一列（修改者、檔名、版本）；
--      只改英文對照（en）不記；查詢依文字、修改者篩選，新的在前；某一版的新增、修改、刪除筆數
DO $$
DECLARE v1 integer; v2 integer; rows2 text; n_q integer; first_q text; n_by integer; cnt record; actors text;
BEGIN
  IF to_regclass('core.ui_message_change') IS NULL THEN
    INSERT INTO t_result VALUES (288, '語言檔的名詞變更紀錄', NULL, '0110 還沒套用');
    RETURN;
  END IF;
  PERFORM admin.ui_language_add('zq', 'Smoke', '冒煙語');
  PERFORM set_config('fgis.user', 'smoke.a', true);
  v1 := admin.ui_language_upload('zq', 'zq-1.yaml',
    '{"zq.keep": {"text": "甲"}, "zq.en": {"text": "乙", "en": "B"}, "zq.gone": {"text": "丙"}}'::jsonb, 1);
  PERFORM set_config('fgis.user', 'smoke.b', true);
  v2 := admin.ui_language_upload('zq', 'zq-2.yaml',
    '{"zq.keep": {"text": "甲二"}, "zq.en": {"text": "乙", "en": "B2"}, "zq.new": {"text": "丁"}}'::jsonb, v1);
  PERFORM set_config('fgis.user', '', true);
  SELECT string_agg(format('%s %s %s→%s %s %s', c.op, c.key, COALESCE(c.old_text, '∅'), COALESCE(c.new_text, '∅'), c.changed_by, c.file_name), '；' ORDER BY c.key)
    INTO rows2 FROM core.ui_message_change c WHERE c.code = 'zq' AND c.version = v2;
  SELECT count(*), min(x.key) INTO n_q, first_q FROM admin.ui_message_changes('zq', '甲', NULL) x;   -- v1 新增甲、v2 甲→甲二
  SELECT count(*) INTO n_by FROM admin.ui_message_changes('zq', NULL, 'smoke.b') x;
  SELECT * INTO cnt FROM admin.ui_message_change_counts('zq', v2);
  SELECT string_agg(a.changed_by, ',' ORDER BY a.changed_by) INTO actors FROM admin.ui_message_change_actors('zq') a;
  INSERT INTO t_result VALUES (288, '語言檔的名詞變更紀錄（新增、修改、刪除各一列；只改英文對照不記；篩選；筆數）',
    COALESCE(rows2 = 'D zq.gone 丙→∅ smoke.b zq-2.yaml；U zq.keep 甲→甲二 smoke.b zq-2.yaml；I zq.new ∅→丁 smoke.b zq-2.yaml'
      AND n_q = 2 AND first_q = 'zq.keep' AND n_by = 3 AND (cnt.added, cnt.changed, cnt.removed) = (1, 1, 1)
      AND actors = 'smoke.a,smoke.b'
      AND (SELECT count(*) FROM core.ui_message_change WHERE code = 'zq' AND version = v1) = 3, false),
    format('第二版：%s；找「甲」%s 筆；smoke.b %s 筆；筆數 %s／%s／%s；修改者 %s', COALESCE(rows2, '沒有'), n_q, n_by,
           cnt.added, cnt.changed, cnt.removed, COALESCE(actors, '沒有')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (288, '語言檔的名詞變更紀錄', false, SQLERRM);
END $$;

-- 289. 名詞變更紀錄不能竄改（0110）：後端（fgis_app）讀寫不了這張表、只能經由後台函式讀；刪掉語言後紀錄照留
DO $$
DECLARE e_upd text; e_del text; e_read text; n_after integer;
BEGIN
  IF to_regclass('core.ui_message_change') IS NULL THEN
    INSERT INTO t_result VALUES (289, '名詞變更紀錄不能竄改', NULL, '0110 還沒套用');
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM core.ui_message_change WHERE code = 'zq') THEN
    INSERT INTO t_result VALUES (289, '名詞變更紀錄不能竄改', NULL, '第 288 項沒有建出紀錄');
    RETURN;
  END IF;
  e_upd := pg_temp.app($q$UPDATE core.ui_message_change SET changed_by = 'someone' WHERE code = 'zq'$q$);
  e_del := pg_temp.app($q$DELETE FROM core.ui_message_change WHERE code = 'zq'$q$);
  e_read := pg_temp.app($q$SELECT * FROM admin.ui_message_changes('zq', NULL, NULL)$q$);
  PERFORM admin.ui_language_delete('zq');
  SELECT count(*) INTO n_after FROM core.ui_message_change WHERE code = 'zq';
  INSERT INTO t_result VALUES (289, '名詞變更紀錄不能竄改（後端改不了、刪不了，只能經由後台函式讀；刪掉語言紀錄照留）',
    COALESCE(e_upd IS NOT NULL AND e_del IS NOT NULL AND e_read IS NULL AND n_after = 6
      AND NOT EXISTS (SELECT 1 FROM core.ui_message_change WHERE changed_by = 'someone'), false),
    format('改：%s；刪：%s；讀：%s；刪掉語言後 %s 列', COALESCE(e_upd, '可以'), COALESCE(e_del, '可以'), COALESCE(e_read, '可以'), n_after));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (289, '名詞變更紀錄不能竄改', false, SQLERRM);
END $$;

-- 290. 地標範圍與區塊的圖磚帶名稱（0111）：重疊清單讀圖磚的 name；拿一個地圖上看得到、有名稱、z17 會出現的範圍（真資料），
--      它所在的 z17 圖磚（計算用的 tile.tile_landmark_area）裡有它的名稱；面照舊不帶 label（地圖上不多標字）
DO $$
DECLARE a record; px float8; py float8; tx int; ty int; m bytea;
BEGIN
  -- 用註解判斷 0111 套用了沒（不能用 a.name AS name：改壞開關正是拿掉它，會變成「無法驗證」而不是失敗）
  IF NOT EXISTS (SELECT 1 FROM pg_proc WHERE oid = 'tile.tile_landmark_area(integer, integer, integer)'::regprocedure AND prosrc LIKE '%-- 0111：%') THEN
    INSERT INTO t_result VALUES (290, '範圍區塊的圖磚帶名稱', NULL, '0111 還沒套用');
    RETURN;
  END IF;
  SELECT l.id, l.name, ST_PointOnSurface(l.geom) AS p INTO a FROM pub.landmark_area l
  WHERE l.name IS NOT NULL AND length(l.name) >= 2 AND 17 BETWEEN l.min_zoom AND l.max_zoom
  ORDER BY ST_Area(l.geom) DESC, l.id LIMIT 1;
  IF a.id IS NULL THEN
    INSERT INTO t_result VALUES (290, '範圍區塊的圖磚帶名稱', NULL, '沒有 z17 看得到、有名稱的範圍（資料是空的）');
    RETURN;
  END IF;
  SELECT ST_X(p), ST_Y(p) INTO px, py FROM ST_Transform(a.p, 3857) p;
  tx := floor((px + 20037508.342789244) / (40075016.68557849 / 131072)); ty := floor((20037508.342789244 - py) / (40075016.68557849 / 131072));
  m := tile.tile_landmark_area(17, tx, ty);
  INSERT INTO t_result VALUES (290, '地標範圍與區塊的圖磚帶名稱（name，不是 label）',
    COALESCE(position(convert_to(a.name, 'UTF8') IN m) > 0 AND position(convert_to('label', 'UTF8') IN m) = 0, false),
    format('#%s「%s」：z17/%s/%s 圖磚 %s B，有名稱 %s、有 label %s', a.id, a.name, tx, ty, COALESCE(length(m), 0),
           COALESCE(position(convert_to(a.name, 'UTF8') IN m) > 0, false), COALESCE(position(convert_to('label', 'UTF8') IN m) > 0, false)));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (290, '範圍區塊的圖磚帶名稱', false, SQLERRM);
END $$;

-- 291～294. 系統圖徵匯出（0112，開發期程第 12 項）：測試分類 LMK.LIFE.ZXSMOKE（屬性：冒煙匯出數（整數）、冒煙匯出型（代碼，選項 A＝甲型））、
--      建物分類 STR.BLD.ZXSMOKE。甲 (165000, 2462000) 使用中、存在開始 2020-05（精確到月）、數 7、型 A、簡稱「冒甲」；
--      乙 (165000, 2462300) 使用中；丙 (165020, 2462000) 停用／歇業；丁 建物面，中心 (165010, 2462000)、邊長 16 m。
--      291 篩選結果的筆數：地標點 2、建物 1、圖徵 3、欄位有那兩個；加狀態停用 → 地標點 3；只要建物 → 1
--      292 每一列的內容：甲的名稱、簡稱、分類路徑、狀態、存在開始、屬性（代碼換成選項名稱）、幾何是經緯度（0131）；limit 1 只回 1 列
--      293 目前畫面（x 164950～165050、y 2461950～2462050）：甲、丁 2 列（乙在外、丙歇業）；畫面範圍不正確擋
--      294 權限：檢視者擋；fgis_app 能執行 export_count、export_features，不能執行組查詢的 export_geoms_sql
DO $$
DECLARE ai int; ac int; pa bigint; pb bigint; pc bigint; pd bigint; g bigint; r jsonb; r2 jsonb; r3 jsonb; row1 record; n1 int;
        o1 boolean; o2 boolean; o3 boolean; ls jsonb;
BEGIN
  IF to_regprocedure('api.export_count(jsonb, text)') IS NULL THEN
    INSERT INTO t_result VALUES (291, '系統圖徵匯出', NULL, '0112 還沒套用（沒有 api.export_count）');
    RETURN;
  END IF;
  PERFORM set_config('fgis.source', 'test:smoke', true);
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  INSERT INTO core.feature_type (code, parent_code, name_zh, default_link, allowed_geom) VALUES
    ('LMK.LIFE.ZXSMOKE', 'LMK.LIFE', '冒煙匯出測試', 'located_in', '{}'),
    ('STR.BLD.ZXSMOKE', 'STR.BLD', '冒煙匯出建物', 'none', '{}');
  INSERT INTO core.code_list (code, name_zh) VALUES ('zx_smoke', '冒煙匯出代碼');
  INSERT INTO core.code_list_item (list_code, code, name_zh) VALUES ('zx_smoke', 'A', '甲型');
  INSERT INTO core.type_attr_def (type_code, code, name_zh, data_type) VALUES ('LMK.LIFE.ZXSMOKE', 'zx_n', '冒煙匯出數', 'integer') RETURNING id INTO ai;
  INSERT INTO core.type_attr_def (type_code, code, name_zh, data_type, code_list) VALUES ('LMK.LIFE.ZXSMOKE', 'zx_c', '冒煙匯出型', 'code', 'zx_smoke') RETURNING id INTO ac;
  pa := pg_temp.zf_lmk('冒煙匯出甲', 'LMK.LIFE.ZXSMOKE', pg_temp.w(ST_SetSRID(ST_MakePoint(165000, 2462000), 3826)), 'active');
  pb := pg_temp.zf_lmk('冒煙匯出乙', 'LMK.LIFE.ZXSMOKE', pg_temp.w(ST_SetSRID(ST_MakePoint(165000, 2462300), 3826)), 'active');
  pc := pg_temp.zf_lmk('冒煙匯出丙', 'LMK.LIFE.ZXSMOKE', pg_temp.w(ST_SetSRID(ST_MakePoint(165020, 2462000), 3826)), 'inactive');
  INSERT INTO core.feature (name, status) VALUES ('冒煙匯出丁', 'active') RETURNING id INTO pd;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (pd, 'STR.BLD.ZXSMOKE', true);
  INSERT INTO core.geom (geom, method_code) VALUES (pg_temp.w(ST_SetSRID(ST_MakeEnvelope(165002, 2461992, 165018, 2462008), 3826)), 'osm') RETURNING id INTO g;
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (pd, g, 'footprint');
  UPDATE core.feature SET exist_from = '2020-05-01', exist_from_prec = 'M' WHERE id = pa;
  INSERT INTO core.feature_name (feature_id, name, name_type) VALUES (pa, '冒甲', 'short');
  UPDATE core.feature_class SET attrs = jsonb_build_object(ai::text, 7, ac::text, 'A') WHERE feature_id = pa AND is_primary;
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;

  -- 291
  r := api.export_count(jsonb_build_object('scope', 'filter', 'cond', jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZXSMOKE', 'STR.BLD.ZXSMOKE'))), 'editor');
  r2 := api.export_count(jsonb_build_object('scope', 'filter', 'cond', jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZXSMOKE', 'STR.BLD.ZXSMOKE'),
                                                                                          'statuses', jsonb_build_array('active', 'inactive'))), 'editor');
  r3 := api.export_count(jsonb_build_object('scope', 'filter', 'cond', jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZXSMOKE', 'STR.BLD.ZXSMOKE')),
                                            'layers', jsonb_build_array('building:area')), 'editor');
  SELECT jsonb_object_agg(x ->> 'key', (x ->> 'count')::int) INTO ls FROM jsonb_array_elements(r -> 'layers') x;
  o1 := COALESCE(ls = '{"landmark_point:point": 2, "building:area": 1}'::jsonb AND (r ->> 'total')::int = 3 AND (r ->> 'features')::int = 3
                 AND (SELECT count(*) FROM jsonb_array_elements(r -> 'fields') x WHERE (x ->> 'id')::int IN (ai, ac)) = 2
                 AND (SELECT (x ->> 'count')::int FROM jsonb_array_elements(r2 -> 'layers') x WHERE x ->> 'key' = 'landmark_point:point') = 3
                 AND (r3 ->> 'total')::int = 1, false);
  INSERT INTO t_result VALUES (291, '匯出：篩選結果各圖層的筆數、用到的屬性欄位、狀態、只要某些圖層', o1,
    format('各圖層 %s、圖徵 %s、欄位 %s；含停用 %s；只要建物 %s', ls, r ->> 'features', r -> 'fields', r2 -> 'layers', r3 ->> 'total'));

  -- 292
  SELECT * INTO row1 FROM api.export_features(jsonb_build_object('scope', 'filter',
    'cond', jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZXSMOKE'))), 'editor') e WHERE e.feature_id = pa;
  SELECT count(*) INTO n1 FROM api.export_features(jsonb_build_object('scope', 'filter', 'limit', 1,
    'cond', jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZXSMOKE', 'STR.BLD.ZXSMOKE'))), 'editor');
  o2 := COALESCE(row1.name = '冒煙匯出甲' AND row1.short_name = '冒甲' AND row1.layer = 'landmark_point' AND row1.dim = 'point' AND row1.role = 'anchor'
                 AND row1.type_path LIKE '% › % › 冒煙匯出測試' AND row1.type_code = 'LMK.LIFE.ZXSMOKE' AND row1.status = '使用中'
                 AND row1.exist_from = '2020-05' AND row1.exist_to IS NULL
                 AND row1.attrs = jsonb_build_object(ai::text, 7, ac::text, '甲型')
                 AND ST_Distance(pg_temp.m(ST_SetSRID(ST_GeomFromGeoJSON(row1.geojson), 4326)), ST_SetSRID(ST_MakePoint(165000, 2462000), 3826)) < 0.001 AND NOT (row1.geojson::jsonb ? 'crs') AND n1 = 1, false);
  INSERT INTO t_result VALUES (292, '匯出：每一列的基本資料、分類路徑、存在時間、屬性（代碼換名稱）、經緯度幾何（誤差小於 1 mm、不帶 crs，0113、0131）、上限', o2,
    format('%s／%s／%s／%s／%s／%s／%s／%s；limit 1 → %s 列', row1.name, row1.short_name, row1.type_path, row1.status, row1.exist_from,
           row1.attrs, row1.geojson, row1.layer || ':' || row1.dim, n1));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (291, '系統圖徵匯出', false, SQLERRM);
END $$;

-- 293. 目前畫面：沿用第 291 項的測試圖徵（依名稱找）
DO $$
DECLARE bb jsonb; ids text[]; e_bad text; pa bigint; pd bigint;
BEGIN
  PERFORM set_config('fgis.user', 'smoke.editor', true);   -- 0123 起匯出的查詢要有操作者（同第 291 項）
  IF to_regprocedure('api.export_features(jsonb, text)') IS NULL THEN
    INSERT INTO t_result VALUES (293, '匯出：目前畫面', NULL, '0112 還沒套用');
    RETURN;
  END IF;
  SELECT id INTO pa FROM core.feature WHERE name = '冒煙匯出甲';
  SELECT id INTO pd FROM core.feature WHERE name = '冒煙匯出丁';
  IF pa IS NULL OR pd IS NULL THEN
    INSERT INTO t_result VALUES (293, '匯出：目前畫面', NULL, '第 291 項的測試圖徵沒建起來');
    RETURN;
  END IF;
  SELECT jsonb_build_array(ST_XMin(e), ST_YMin(e), ST_XMax(e), ST_YMax(e)) INTO bb
  FROM ST_Transform(ST_MakeEnvelope(164950, 2461950, 165050, 2462050, 3826), 4326) e;
  SELECT array_agg(e.name || ':' || e.layer ORDER BY e.name) INTO ids FROM api.export_features(jsonb_build_object('scope', 'view', 'bbox', bb,
    'cond', jsonb_build_object('types', jsonb_build_array('LMK.LIFE.ZXSMOKE', 'STR.BLD.ZXSMOKE'))), 'editor') e;
  BEGIN
    PERFORM api.export_count(jsonb_build_object('scope', 'view', 'bbox', '[1, 2, 3]'::jsonb), 'editor');
    e_bad := '（沒擋）';
  EXCEPTION WHEN OTHERS THEN e_bad := SQLERRM;
  END;
  INSERT INTO t_result VALUES (293, '匯出：目前畫面只要碰到範圍的形狀（甲、丁；乙在外、丙歇業）；範圍不正確擋',
    COALESCE(ids = ARRAY['冒煙匯出丁:building', '冒煙匯出甲:landmark_point'] AND e_bad LIKE '%範圍不正確%', false),
    format('%s；範圍三個數字「%s」', ids, left(e_bad, 30)));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (293, '匯出：目前畫面', false, SQLERRM);
END $$;

-- 294. 權限：檢視者擋；fgis_app 能執行的只有 export_count、export_features
DO $$
DECLARE e_view text;
BEGIN
  IF to_regprocedure('api.export_count(jsonb, text)') IS NULL THEN
    INSERT INTO t_result VALUES (294, '匯出：權限', NULL, '0112 還沒套用');
    RETURN;
  END IF;
  BEGIN
    PERFORM api.export_count(jsonb_build_object('scope', 'filter'), 'viewer');
    e_view := '（沒擋）';
  EXCEPTION WHEN OTHERS THEN e_view := SQLERRM;
  END;
  INSERT INTO t_result VALUES (294, '匯出：檢視者擋；fgis_app 只能執行 export_count、export_features（組查詢的不行）',
    COALESCE(e_view LIKE '%編輯者以上%'
             AND has_function_privilege('fgis_app', 'api.export_count(jsonb, text)', 'EXECUTE')
             AND has_function_privilege('fgis_app', 'api.export_features(jsonb, text)', 'EXECUTE')
             AND NOT has_function_privilege('fgis_app', 'api.export_geoms_sql(jsonb, text)', 'EXECUTE'), false),
    format('檢視者「%s」', left(e_view, 30)));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (294, '匯出：權限', false, SQLERRM);
END $$;

-- 295. 行政區名稱（0114）：中區的一個村里（真資料）——縣市 66000＝臺中市、鄉鎮市區與村里的名稱與 ref.village 相同；後端能讀
DO $$
DECLARE r jsonb; v record;
BEGIN
  IF to_regprocedure('api.place_names()') IS NULL THEN
    INSERT INTO t_result VALUES (295, '行政區名稱', NULL, '0114 還沒套用');
    RETURN;
  END IF;
  SELECT x.village_code, x.county_name, x.town_name, x.village_name INTO v FROM ref.village x
  WHERE x.village_code LIKE '66000010%' AND x.village_name IS NOT NULL
    AND EXISTS (SELECT 1 FROM core.feature f WHERE left(f.village_code, 8) = '66000010')
  ORDER BY x.village_code LIMIT 1;
  IF v.village_code IS NULL THEN
    INSERT INTO t_result VALUES (295, '行政區名稱', NULL, '中區沒有村里或圖徵（資料是空的）');
    RETURN;
  END IF;
  r := api.place_names();
  INSERT INTO t_result VALUES (295, '行政區名稱：縣市、鄉鎮市區、村里的代碼對到中文名稱；fgis_app 能執行',
    COALESCE(r -> 'counties' ->> '66000' = v.county_name AND r -> 'towns' ->> '66000010' = v.town_name
             AND r -> 'villages' ->> v.village_code = v.village_name
             AND has_function_privilege('fgis_app', 'api.place_names()', 'EXECUTE'), false),
    format('%s／%s／%s（%s）；縣市 %s 個、鄉鎮市區 %s 個、村里 %s 個', r -> 'counties' ->> '66000', r -> 'towns' ->> '66000010',
           r -> 'villages' ->> v.village_code, v.village_code,
           (SELECT count(*) FROM jsonb_object_keys(r -> 'counties')), (SELECT count(*) FROM jsonb_object_keys(r -> 'towns')),
           (SELECT count(*) FROM jsonb_object_keys(r -> 'villages'))));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (295, '行政區名稱', false, SQLERRM);
END $$;

-- 296～299. 權限與群組（0115，決策紀錄第 44 條 P1）
-- 以後端身分（fgis_app）執行，執行完立刻檢查交易結束時才檢查的「至少留一個進階管理者」（auth.t95_keep_admin）
CREATE FUNCTION pg_temp.app_k(q text, actor text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  SET LOCAL ROLE fgis_app;
  PERFORM set_config('fgis.user', COALESCE(actor, ''), true);
  EXECUTE q;
  SET CONSTRAINTS auth.t95_keep_admin IMMEDIATE;
  SET CONSTRAINTS auth.t95_keep_admin DEFERRED;
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  RETURN SQLERRM;
END $f$;

-- 296. 搬移與隱含關係：每個帳號都在某個群組；有使用中的進階管理者；隱含只有兩條
DO $$
DECLARE n_none int; n_admin int;
BEGIN
  IF to_regprocedure('auth.expand_permissions(text[])') IS NULL THEN
    INSERT INTO t_result VALUES (296, '權限與群組', NULL, '0115 還沒套用');
    RETURN;
  END IF;
  -- 前面的測試在同一個交易裡建的帳號（smoke 開頭）沒有群組，不算（只看搬移過來的真實帳號）
  SELECT count(*) INTO n_none FROM auth.app_user u
  WHERE u.username NOT LIKE 'smoke%' AND NOT EXISTS (SELECT 1 FROM auth.user_group_member m WHERE m.user_id = u.id);
  SELECT count(*) INTO n_admin FROM auth.app_user u WHERE u.status = 'active' AND 'admin_r' = ANY (auth.user_permissions(u.id));
  INSERT INTO t_result VALUES (296, '權限：現有帳號都搬進群組、有進階管理者；進階含一般、編輯／審查／管理含同級檢視，管理不含編輯',
    COALESCE(n_none = 0 AND n_admin > 0
      AND auth.expand_permissions(ARRAY['edit_r']) = CASE WHEN EXISTS (SELECT 1 FROM auth.permission WHERE code = 'feat_edit')
            THEN ARRAY['edit', 'edit_r', 'feat_edit', 'view', 'view_r'] ELSE ARRAY['edit', 'edit_r', 'view', 'view_r'] END   -- 0122 起含 feat_edit
      AND auth.expand_permissions(ARRAY['admin']) = ARRAY['admin', 'view']
      AND array_remove(auth.expand_permissions(ARRAY['review_r']), 'edit') = ARRAY['review', 'review_r', 'view', 'view_r']   -- 0138 起另含 edit（第 358 項）
      AND auth.expand_permissions(ARRAY['view_r']) = ARRAY['view', 'view_r']
      AND auth.expand_permissions('{}') = '{}'
      AND NOT 'edit' = ANY (auth.expand_permissions(ARRAY['admin_r'])), false),
    format('沒有群組的帳號 %s、使用中的進階管理者 %s；edit_r → %s、admin → %s、admin_r → %s', n_none, n_admin,
           auth.expand_permissions(ARRAY['edit_r']), auth.expand_permissions(ARRAY['admin']), auth.expand_permissions(ARRAY['admin_r'])));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (296, '權限與群組', false, SQLERRM);
END $$;

-- 297. 群組的管理：進階管理者可以建群組、把人放進去；一般管理者不行；不能給出比自己多的權限
--      甲＝系統管理者（全部）；乙＝自訂群組「冒煙進階管理」只有 admin_r（展開後 admin、view、view_r，沒有編輯）；丙＝管理者（一般）
DO $$
DECLARE a bigint; b bigint; c bigint; d bigint; g_sys bigint; g_adm bigint; g_x bigint; g_edit bigint;
        e_make text; e_c text; e_b_edit text; e_b_view text; e_set text;
BEGIN
  IF to_regprocedure('admin.save_group(text, bigint, text, text, text, text, text[])') IS NULL THEN
    INSERT INTO t_result VALUES (297, '群組的管理', NULL, '0115 還沒套用');
    RETURN;
  END IF;
  SELECT id INTO g_sys FROM auth.user_group WHERE code = 'sysadmin';
  SELECT id INTO g_adm FROM auth.user_group WHERE code = 'admin';
  SELECT id INTO g_edit FROM auth.user_group WHERE code = 'editor';
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-perm-a', '冒煙權限甲', false) RETURNING id INTO a;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-perm-b', '冒煙權限乙', false) RETURNING id INTO b;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-perm-c', '冒煙權限丙', false) RETURNING id INTO c;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-perm-d', '冒煙權限丁', false) RETURNING id INTO d;
  INSERT INTO auth.user_group_member (user_id, group_id) VALUES (a, g_sys), (c, g_adm);
  -- 甲建「冒煙進階管理」（只有 admin_r），把乙放進去
  e_make := pg_temp.app_k(format($q$SELECT admin.set_user_groups('smoke-perm-a', %s, ARRAY[admin.save_group('smoke-perm-a', NULL, 'smoke_adm_r', '冒煙進階管理', NULL, NULL, ARRAY['admin_r'])])$q$, b), 'smoke-perm-a');
  SELECT id INTO g_x FROM auth.user_group WHERE code = 'smoke_adm_r';
  -- 丙（一般管理者）不能把丁放進編輯者
  e_c := pg_temp.app_k(format($q$SELECT admin.set_user_groups('smoke-perm-c', %s, ARRAY[%s::bigint])$q$, d, g_edit), 'smoke-perm-c');
  -- 乙（有 admin_r、沒有編輯）不能把丁放進編輯者（越權），可以放進檢視者
  e_b_edit := pg_temp.app_k(format($q$SELECT admin.set_user_groups('smoke-perm-b', %s, ARRAY[%s::bigint])$q$, d, g_edit), 'smoke-perm-b');
  e_b_view := pg_temp.app_k(format($q$SELECT admin.set_user_groups('smoke-perm-b', %s, ARRAY(SELECT id FROM auth.user_group WHERE code = 'viewer'))$q$, d), 'smoke-perm-b');
  -- 乙也不能建一個有 edit 的群組
  e_set := pg_temp.app_k(format($q$SELECT admin.save_group('smoke-perm-b', NULL, 'smoke_edit', '冒煙編輯', NULL, NULL, ARRAY[%L])$q$,
                                CASE WHEN EXISTS (SELECT 1 FROM auth.permission WHERE code = 'feat_edit') THEN 'feat_edit' ELSE 'edit' END), 'smoke-perm-b');
  INSERT INTO t_result VALUES (297, '群組的管理：進階管理者建群組、放人；一般管理者不行；不能給出比自己多的權限',
    COALESCE(e_make IS NULL AND g_x IS NOT NULL AND 'admin_r' = ANY (auth.user_permissions(b))
      AND e_c LIKE '%只有進階管理者%' AND e_b_edit LIKE '%比自己多%' AND e_b_view IS NULL AND e_set LIKE '%比自己多%'
      AND auth.user_permissions(d) = ARRAY['view'], false),
    format('甲建群組「%s」；丙「%s」；乙放編輯者「%s」、放檢視者「%s」、建編輯群組「%s」；丁 %s', COALESCE(e_make, '成功'),
           COALESCE(e_c, '（沒擋）'), COALESCE(e_b_edit, '（沒擋）'), COALESCE(e_b_view, '成功'), COALESCE(e_set, '（沒擋）'), auth.user_permissions(d)));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (297, '群組的管理', false, SQLERRM);
END $$;

-- 298. 保護：不能拿掉自己的進階管理權限；至少留一個使用中的進階管理者（停用帳號、移出群組都擋）；內建群組不能改、不能刪
DO $$
DECLARE a bigint; b bigint; g_sys bigint; e_self text; e_last text; e_demote text; e_builtin text; e_del text;
BEGIN
  IF to_regprocedure('admin.set_user_groups(text, bigint, bigint[])') IS NULL THEN
    INSERT INTO t_result VALUES (298, '權限的保護', NULL, '0115 還沒套用');
    RETURN;
  END IF;
  SELECT id INTO g_sys FROM auth.user_group WHERE code = 'sysadmin';
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-keep-a', '冒煙保護甲', false) RETURNING id INTO a;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-keep-b', '冒煙保護乙', false) RETURNING id INTO b;
  INSERT INTO auth.user_group_member (user_id, group_id) VALUES (a, g_sys), (b, g_sys);
  -- 真實的進階管理者先全部停用（交易最後回滾），只剩甲、乙
  UPDATE auth.app_user SET status = 'disabled' WHERE status = 'active' AND id NOT IN (a, b) AND 'admin_r' = ANY (auth.user_permissions(id));
  e_self := pg_temp.app_k(format($q$SELECT admin.set_user_groups('smoke-keep-a', %s, ARRAY(SELECT id FROM auth.user_group WHERE code = 'viewer'))$q$, a), 'smoke-keep-a');
  e_demote := pg_temp.app_k(format($q$SELECT admin.set_user_groups('smoke-keep-a', %s, ARRAY(SELECT id FROM auth.user_group WHERE code = 'viewer'))$q$, b), 'smoke-keep-a');
  -- 乙降成檢視者之後，甲是最後一個：停用甲（由別人操作，不是停用自己）要擋
  e_last := pg_temp.app_k(format($q$UPDATE auth.app_user SET status = 'disabled' WHERE id = %s$q$, a), 'smoke-keep-b');
  e_builtin := pg_temp.app_k(format($q$SELECT admin.save_group('smoke-keep-a', %s, 'sysadmin', '改名', NULL, NULL, ARRAY['view'])$q$, g_sys), 'smoke-keep-a');
  e_del := pg_temp.app_k(format($q$SELECT admin.delete_group('smoke-keep-a', %s)$q$, g_sys), 'smoke-keep-a');
  INSERT INTO t_result VALUES (298, '權限的保護：不能拿掉自己的進階管理；最後一個進階管理者不能停用；內建群組不能改、刪',
    COALESCE(e_self LIKE '%自己%' AND e_demote IS NULL AND e_last LIKE '%至少%' AND e_builtin LIKE '%內建%' AND e_del LIKE '%內建%'
      AND (SELECT status FROM auth.app_user WHERE id = a) = 'active', false),
    format('拿掉自己「%s」；降級乙「%s」；停用最後一位「%s」；改內建「%s」；刪內建「%s」', COALESCE(e_self, '（沒擋）'), COALESCE(e_demote, '成功'),
           COALESCE(e_last, '（沒擋）'), COALESCE(e_builtin, '（沒擋）'), COALESCE(e_del, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (298, '權限的保護', false, SQLERRM);
END $$;

-- 299. 後端（fgis_app）對群組的表只能讀：直接寫入被擋；函式可以執行；帳號表沒有 role 欄位了
DO $$
DECLARE e_ins text; uid bigint;
BEGIN
  IF to_regclass('auth.user_group_member') IS NULL THEN
    INSERT INTO t_result VALUES (299, '群組的表只能讀', NULL, '0115 還沒套用');
    RETURN;
  END IF;
  SELECT id INTO uid FROM auth.app_user ORDER BY id LIMIT 1;
  e_ins := pg_temp.app(format($q$INSERT INTO auth.user_group_member (user_id, group_id) SELECT %s, id FROM auth.user_group WHERE code = 'sysadmin' ON CONFLICT DO NOTHING$q$, uid), 'smoke.admin');
  INSERT INTO t_result VALUES (299, '群組的表只能讀：fgis_app 直接寫入被擋、函式可以執行；帳號表沒有 role',
    COALESCE(e_ins LIKE '%permission denied%'
      AND has_function_privilege('fgis_app', 'admin.set_user_groups(text, bigint, bigint[])', 'EXECUTE')
      AND has_function_privilege('fgis_app', 'auth.user_permissions(bigint)', 'EXECUTE')
      AND NOT has_function_privilege('fgis_app', 'auth.require_grantable(text, text[])', 'EXECUTE')
      AND NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'auth' AND table_name = 'app_user' AND column_name = 'role'), false),
    format('直接寫入「%s」', COALESCE(e_ins, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (299, '群組的表只能讀', false, SQLERRM);
END $$;

-- 300. 改別人的帳號：對方的權限都要是自己有的（admin.check_manage_user；重設密碼的臨時密碼會給操作的人看，替權限比自己多的人重設等於拿到那些權限）
--      乙＝只有 admin_r 的自訂群組（沒有編輯）；甲＝系統管理者；丁＝編輯者
DO $$
DECLARE a bigint; b bigint; d bigint; g_x bigint; e_b_a text; e_b_d text; e_b_v text; e_a_d text; v bigint;
BEGIN
  IF to_regprocedure('admin.check_manage_user(text, bigint)') IS NULL THEN
    INSERT INTO t_result VALUES (300, '改別人的帳號', NULL, '0115 還沒套用');
    RETURN;
  END IF;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-mng-a', '冒煙管理甲', false) RETURNING id INTO a;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-mng-b', '冒煙管理乙', false) RETURNING id INTO b;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-mng-d', '冒煙管理丁', false) RETURNING id INTO d;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-mng-v', '冒煙管理戊', false) RETURNING id INTO v;
  INSERT INTO auth.user_group (code, name_zh) VALUES ('smoke_mng_r', '冒煙只管帳號') RETURNING id INTO g_x;
  INSERT INTO auth.group_permission (group_id, permission) VALUES (g_x, 'admin_r');
  INSERT INTO auth.user_group_member (user_id, group_id)
    SELECT a, id FROM auth.user_group WHERE code = 'sysadmin'
    UNION ALL SELECT b, g_x
    UNION ALL SELECT d, id FROM auth.user_group WHERE code = 'editor'
    UNION ALL SELECT v, id FROM auth.user_group WHERE code = 'viewer';
  e_b_a := pg_temp.app_k(format('SELECT admin.check_manage_user(%L, %s)', 'smoke-mng-b', a), 'smoke-mng-b');
  e_b_d := pg_temp.app_k(format('SELECT admin.check_manage_user(%L, %s)', 'smoke-mng-b', d), 'smoke-mng-b');
  e_b_v := pg_temp.app_k(format('SELECT admin.check_manage_user(%L, %s)', 'smoke-mng-b', v), 'smoke-mng-b');
  e_a_d := pg_temp.app_k(format('SELECT admin.check_manage_user(%L, %s)', 'smoke-mng-a', d), 'smoke-mng-a');
  INSERT INTO t_result VALUES (300, '改別人的帳號：對方的權限要是自己都有的（乙不能改系統管理者、編輯者，可以改檢視者；甲都可以）',
    COALESCE(e_b_a LIKE '%比自己多%' AND e_b_d LIKE '%比自己多%' AND e_b_v IS NULL AND e_a_d IS NULL, false),
    format('乙改甲「%s」；乙改丁「%s」；乙改戊「%s」；甲改丁「%s」', COALESCE(e_b_a, '（沒擋）'), COALESCE(e_b_d, '（沒擋）'),
           COALESCE(e_b_v, '成功'), COALESCE(e_a_d, '成功')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (300, '改別人的帳號', false, SQLERRM);
END $$;

-- 301. GIS 運算權限（0116）：gis 含一般檢視、gis_r 含 gis 與進階檢視；內建群組只有系統管理者有，檢視者、編輯者、管理者都沒有
DO $$
DECLARE in_builtin text;
BEGIN
  IF to_regclass('auth.permission') IS NULL THEN
    INSERT INTO t_result VALUES (301, 'GIS 運算權限', NULL, '0115 還沒套用');
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.permission WHERE code = 'gis') THEN
    INSERT INTO t_result VALUES (301, 'GIS 運算權限', NULL, '0116 還沒套用');
    RETURN;
  END IF;
  SELECT string_agg(g.code || ':' || gp.permission, ',' ORDER BY g.code, gp.permission) INTO in_builtin
  FROM auth.group_permission gp JOIN auth.user_group g ON g.id = gp.group_id
  WHERE g.builtin AND gp.permission IN ('gis', 'gis_r');
  INSERT INTO t_result VALUES (301, 'GIS 運算權限：gis 含檢視、gis_r 含 gis 與進階檢視；內建群組只有系統管理者有',
    COALESCE(auth.expand_permissions(ARRAY['gis']) = ARRAY['gis', 'view']
      AND auth.expand_permissions(ARRAY['gis_r']) = ARRAY['gis', 'gis_r', 'view', 'view_r']
      AND NOT 'gis' = ANY (auth.expand_permissions(ARRAY['edit_r', 'admin_r', 'review_r']))
      AND in_builtin = 'sysadmin:gis,sysadmin:gis_r', false),
    format('gis → %s、gis_r → %s；內建群組 %s', auth.expand_permissions(ARRAY['gis']), auth.expand_permissions(ARRAY['gis_r']), COALESCE(in_builtin, '（沒有）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (301, 'GIS 運算權限', false, SQLERRM);
END $$;

-- 302～305. 機敏標記（0117，決策紀錄第 44 條 P2）
-- 302. 分類：上層設了機敏，細類的圖徵跟著變成機敏（有效值在 core.feature_sensitive），取消就回來；圖徵的版本號不變
DO $$
DECLARE fid bigint; tc text; parent text; v0 integer; on1 boolean; off1 boolean; v1 integer;
BEGIN
  IF to_regclass('core.feature_sensitive') IS NULL THEN
    INSERT INTO t_result VALUES (302, '機敏：分類', NULL, '0117 還沒套用');
    RETURN;
  END IF;
  SELECT c.feature_id, c.type_code INTO fid, tc FROM core.feature_class c
  WHERE c.is_primary AND c.type_code ~ '^[A-Z0-9_]+\.[A-Z0-9_]+\.' AND NOT EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = c.feature_id)
  ORDER BY c.feature_id LIMIT 1;
  parent := regexp_replace(tc, '\.[^.]+$', '');
  SELECT version INTO v0 FROM core.feature WHERE id = fid;
  UPDATE core.feature_type SET sensitive = true WHERE code = parent;
  on1 := EXISTS (SELECT 1 FROM core.feature_sensitive WHERE feature_id = fid);
  UPDATE core.feature_type SET sensitive = false WHERE code = parent;
  off1 := NOT EXISTS (SELECT 1 FROM core.feature_sensitive WHERE feature_id = fid);
  SELECT version INTO v1 FROM core.feature WHERE id = fid;
  INSERT INTO t_result VALUES (302, '機敏：上層分類設了，細類的圖徵跟著是機敏；取消就回來；圖徵版本號不變',
    COALESCE(fid IS NOT NULL AND on1 AND off1 AND v0 = v1, false),
    format('圖徵 #%s（%s，上層 %s）：設了 %s、取消 %s；版本 %s → %s', fid, tc, parent, on1, off1, v0, v1));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (302, '機敏：分類', false, SQLERRM);
END $$;

-- 303. 圖層：依主要分類算。水系（線）設了，整個水系都是機敏；影響筆數列出另一層（水系面）
DO $$
DECLARE fid bigint; on1 boolean; off1 boolean; imp jsonb;
BEGIN
  IF to_regclass('core.feature_sensitive') IS NULL THEN
    INSERT INTO t_result VALUES (303, '機敏：圖層', NULL, '0117 還沒套用');
    RETURN;
  END IF;
  SELECT c.feature_id INTO fid FROM core.feature_class c
  WHERE c.is_primary AND split_part(c.type_code, '.', 1) = 'WTR'
    AND NOT EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = c.feature_id)
  ORDER BY c.feature_id LIMIT 1;
  imp := admin.sensitive_impact('layer', 'water_line');
  UPDATE core.map_layer SET sensitive = true WHERE code = 'water_line';
  on1 := EXISTS (SELECT 1 FROM core.feature_sensitive WHERE feature_id = fid);
  UPDATE core.map_layer SET sensitive = false WHERE code = 'water_line';
  off1 := NOT EXISTS (SELECT 1 FROM core.feature_sensitive WHERE feature_id = fid);
  INSERT INTO t_result VALUES (303, '機敏：圖層依主要分類算（水系線設了，整個水系都是）；影響筆數列出另一層',
    COALESCE(fid IS NOT NULL AND on1 AND off1 AND (imp -> 'otherLayers') ? 'water_area' AND (imp ->> 'features')::bigint > 0, false),
    format('水系圖徵 #%s：設了 %s、取消 %s；影響 %s', fid, on1, off1, imp));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (303, '機敏：圖層', false, SQLERRM);
END $$;

-- 304. 逐筆：標了就是機敏、取消就不是；分類是機敏的，取消逐筆標記仍是機敏；編輯頁的原因列出分類
DO $$
DECLARE fid bigint; tc text; on1 boolean; off1 boolean; still boolean; why jsonb;
BEGIN
  IF to_regclass('core.feature_sensitive') IS NULL THEN
    INSERT INTO t_result VALUES (304, '機敏：逐筆', NULL, '0117 還沒套用');
    RETURN;
  END IF;
  SELECT c.feature_id, c.type_code INTO fid, tc FROM core.feature_class c
  WHERE c.is_primary AND NOT EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = c.feature_id)
  ORDER BY c.feature_id DESC LIMIT 1;
  UPDATE core.feature SET sensitive_mark = true WHERE id = fid;
  on1 := EXISTS (SELECT 1 FROM core.feature_sensitive WHERE feature_id = fid);
  UPDATE core.feature SET sensitive_mark = false WHERE id = fid;
  off1 := NOT EXISTS (SELECT 1 FROM core.feature_sensitive WHERE feature_id = fid);
  UPDATE core.feature SET sensitive_mark = true WHERE id = fid;
  UPDATE core.feature_type SET sensitive = true WHERE code = tc;
  UPDATE core.feature SET sensitive_mark = false WHERE id = fid;
  still := EXISTS (SELECT 1 FROM core.feature_sensitive WHERE feature_id = fid);
  -- 0120 起看不到的人查回 NULL：以看得到的範圍查
  PERFORM set_config('fgis.sens_scope', 'all', true);
  why := edit.feature_sensitive(fid);
  PERFORM set_config('fgis.sens_scope', '', true);
  UPDATE core.feature_type SET sensitive = false WHERE code = tc;
  INSERT INTO t_result VALUES (304, '機敏：逐筆標了就是、取消就不是；分類是機敏時取消逐筆仍是機敏，原因列出分類',
    COALESCE(fid IS NOT NULL AND on1 AND off1 AND still AND (why ->> 'effective')::boolean AND NOT (why ->> 'mark')::boolean
             AND (why -> 'types') @> jsonb_build_array(jsonb_build_object('code', tc)), false),
    format('圖徵 #%s：標 %s、取消 %s；分類機敏時取消逐筆 %s；原因 %s', fid, on1, off1, still, why));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (304, '機敏：逐筆', false, SQLERRM);
END $$;

-- 305. 誰能設：分類、圖層、受限欄位要進階管理者；逐筆要進階編輯者（以後端身分呼叫）
DO $$
DECLARE ar bigint; ad bigint; ed bigint; er bigint; g_er bigint; tc text; fid bigint; aid integer;
        e_ar text; e_ad text; e_ed_f text; e_er_f text; e_er_t text; e_ad_l text; e_ad_a text;
BEGIN
  IF to_regprocedure('admin.set_type_sensitive(text, text, boolean)') IS NULL THEN
    INSERT INTO t_result VALUES (305, '機敏：誰能設', NULL, '0117 還沒套用');
    RETURN;
  END IF;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-sens-ar', '冒煙機敏甲', false) RETURNING id INTO ar;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-sens-ad', '冒煙機敏乙', false) RETURNING id INTO ad;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-sens-ed', '冒煙機敏丙', false) RETURNING id INTO ed;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-sens-er', '冒煙機敏丁', false) RETURNING id INTO er;
  INSERT INTO auth.user_group (code, name_zh) VALUES ('smoke_sens_er', '冒煙進階編輯') RETURNING id INTO g_er;
  INSERT INTO auth.group_permission (group_id, permission) VALUES (g_er, 'edit_r');
  INSERT INTO auth.user_group_member (user_id, group_id)
    SELECT ar, id FROM auth.user_group WHERE code = 'sysadmin'
    UNION ALL SELECT ad, id FROM auth.user_group WHERE code = 'admin'
    UNION ALL SELECT ed, id FROM auth.user_group WHERE code = 'editor'
    UNION ALL SELECT er, g_er;
  SELECT code INTO tc FROM core.feature_type WHERE NOT sensitive ORDER BY code LIMIT 1;
  SELECT id INTO fid FROM core.feature ORDER BY id LIMIT 1;
  SELECT id INTO aid FROM core.type_attr_def ORDER BY id LIMIT 1;
  e_ar := pg_temp.app_k(format('SELECT admin.set_type_sensitive(%L, %L, true)', 'smoke-sens-ar', tc), 'smoke-sens-ar');
  e_ad := pg_temp.app_k(format('SELECT admin.set_type_sensitive(%L, %L, true)', 'smoke-sens-ad', tc), 'smoke-sens-ad');
  e_ad_l := pg_temp.app_k(format('SELECT admin.set_layer_sensitive(%L, %L, true)', 'smoke-sens-ad', 'building'), 'smoke-sens-ad');
  e_ad_a := CASE WHEN aid IS NULL THEN '（沒有屬性欄位）'
                 ELSE pg_temp.app_k(format('SELECT admin.set_attr_restricted(%L, %s, true)', 'smoke-sens-ad', aid), 'smoke-sens-ad') END;
  e_ed_f := pg_temp.app_k(format('SELECT edit.set_feature_sensitive(%L, %s, true)', 'smoke-sens-ed', fid), 'smoke-sens-ed');
  e_er_f := pg_temp.app_k(format('SELECT edit.set_feature_sensitive(%L, %s, true)', 'smoke-sens-er', fid), 'smoke-sens-er');
  e_er_t := pg_temp.app_k(format('SELECT admin.set_type_sensitive(%L, %L, false)', 'smoke-sens-er', tc), 'smoke-sens-er');
  INSERT INTO t_result VALUES (305, '機敏：分類／圖層／欄位要進階管理者，逐筆要進階編輯者；一般管理者、一般編輯者都不行',
    COALESCE(e_ar IS NULL AND e_ad LIKE '%進階管理者%' AND e_ad_l LIKE '%進階管理者%' AND (aid IS NULL OR e_ad_a LIKE '%進階管理者%')
             AND e_ed_f LIKE '%進階編輯者%' AND e_er_f IS NULL AND e_er_t LIKE '%進階管理者%'
             AND (SELECT sensitive FROM core.feature_type WHERE code = tc)
             AND EXISTS (SELECT 1 FROM core.feature_sensitive WHERE feature_id = fid), false),
    -- 說明只顯示前 90 字：容易出錯的放前面
    format('進階編輯逐筆「%s」→ 有效機敏 %s；進階管理設分類「%s」→ %s；進階編輯改分類「%s」；一般編輯逐筆「%s」；一般管理設分類「%s」、圖層「%s」、欄位「%s」',
           COALESCE(e_er_f, '成功'), EXISTS (SELECT 1 FROM core.feature_sensitive WHERE feature_id = fid),
           COALESCE(e_ar, '成功'), (SELECT sensitive FROM core.feature_type WHERE code = tc), COALESCE(e_er_t, '（沒擋）'),
           COALESCE(e_ed_f, '（沒擋）'), COALESCE(e_ad, '（沒擋）'), COALESCE(e_ad_l, '（沒擋）'), COALESCE(e_ad_a, '（沒擋）')));
  -- 還原，不留給後面的測試（0120 起機敏的會被寫入防線擋）
  UPDATE core.feature_type SET sensitive = false WHERE code = tc;
  UPDATE core.feature SET sensitive_mark = false WHERE id = fid;
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (305, '機敏：誰能設', false, SQLERRM);
END $$;

-- 306～309. 機敏的讀取隔離（0118，決策紀錄第 44 條 P3）
-- 306. pub view：機敏的地標預設看不到（地標點、英文名稱），sensitive 只看得到機敏的，all 都看得到；設定在交易結束就失效
DO $$
DECLARE fid bigint; n_def int; n_en int; n_sens int; n_sens_other int; n_all int;
BEGIN
  IF to_regclass('core.pubsrc_landmark_point') IS NULL THEN
    INSERT INTO t_result VALUES (306, '機敏：pub view', NULL, '0118 還沒套用');
    RETURN;
  END IF;
  PERFORM set_config('fgis.sens_scope', '', true);
  SELECT p.id INTO fid FROM pub.landmark_point p ORDER BY p.id LIMIT 1;
  UPDATE core.feature SET sensitive_mark = true WHERE id = fid;
  SELECT count(*) INTO n_def FROM pub.landmark_point WHERE id = fid;
  SELECT count(*) INTO n_en FROM pub.feature_name_en WHERE id = fid;
  PERFORM set_config('fgis.sens_scope', 'sensitive', true);
  SELECT count(*) INTO n_sens FROM pub.landmark_point WHERE id = fid;
  SELECT count(*) INTO n_sens_other FROM pub.landmark_point p WHERE NOT EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = p.id);
  PERFORM set_config('fgis.sens_scope', 'all', true);
  SELECT count(*) INTO n_all FROM pub.landmark_point WHERE id = fid;
  PERFORM set_config('fgis.sens_scope', '', true);
  UPDATE core.feature SET sensitive_mark = false WHERE id = fid;
  INSERT INTO t_result VALUES (306, '機敏：pub view 預設看不到機敏的；sensitive 只有機敏的；all 都看得到',
    COALESCE(fid IS NOT NULL AND n_def = 0 AND n_en = 0 AND n_sens = 1 AND n_sens_other = 0 AND n_all = 1, false),
    format('地標 #%s：預設 %s 筆、英文名稱 %s 筆；sensitive %s 筆（其他 %s 筆）；all %s 筆', fid, n_def, n_en, n_sens, n_sens_other, n_all));
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('fgis.sens_scope', '', true);
  INSERT INTO t_result VALUES (306, '機敏：pub view', false, SQLERRM);
END $$;

-- 307. api 函式：機敏的地標預設搜不到、查不到屬性與外框，all 才有；api 函式不准直接讀 core 的圖徵、分類、可見圖徵、屬性欄位表
DO $$
DECLARE fid bigint; nm text; q text; s_def int; s_all int; a_def boolean; a_all boolean; o_def boolean; raw text;
BEGIN
  IF to_regclass('core.v_feature_scoped') IS NULL THEN
    INSERT INTO t_result VALUES (307, '機敏：api', NULL, '0118 還沒套用');
    RETURN;
  END IF;
  PERFORM set_config('fgis.sens_scope', '', true);
  SELECT p.id, p.name INTO fid, nm FROM pub.landmark_point p WHERE length(p.name) >= 4 ORDER BY p.id DESC LIMIT 1;
  q := substr(nm, 2, 3);   -- 名稱中段（CLAUDE.md 第五節）
  UPDATE core.feature SET sensitive_mark = true WHERE id = fid;
  SELECT count(*) INTO s_def FROM api.search_features(q, NULL, NULL, 200) s WHERE s.id = fid;
  a_def := api.feature_attrs(fid) IS NOT NULL;
  o_def := api.feature_outline(fid) IS NOT NULL;
  PERFORM set_config('fgis.sens_scope', 'all', true);
  SELECT count(*) INTO s_all FROM api.search_features(q, NULL, NULL, 200) s WHERE s.id = fid;
  a_all := api.feature_attrs(fid) IS NOT NULL;
  PERFORM set_config('fgis.sens_scope', '', true);
  UPDATE core.feature SET sensitive_mark = false WHERE id = fid;
  SELECT string_agg(p.proname, '、') INTO raw FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'api' AND p.prokind = 'f'
    AND pg_get_functiondef(p.oid) ~ 'core\.(feature|feature_class|v_visible_feature|type_attr_def)(?![_a-z0-9])|core\.(path_attr_defs|feature_attrs)\(';
  INSERT INTO t_result VALUES (307, '機敏：預設搜不到、查不到屬性與外框，all 才有；api 函式不直接讀 core 的圖徵表',
    COALESCE(fid IS NOT NULL AND s_def = 0 AND s_all >= 1 AND NOT a_def AND a_all AND NOT o_def AND raw IS NULL, false),
    format('地標 #%s 搜「%s」：預設 %s 筆、all %s 筆；屬性 預設 %s、all %s；外框 預設 %s；直接讀 core 的 api 函式：%s',
           fid, q, s_def, s_all, a_def, a_all, o_def, COALESCE(raw, '沒有')));
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('fgis.sens_scope', '', true);
  INSERT INTO t_result VALUES (307, '機敏：api', false, SQLERRM);
END $$;

-- 308. 受限欄位：建物的結構設成受限，pub 的建物給空值、欄位清單不列、查詢面板沒有這一欄；all 才有
DO $$
DECLARE did integer; bid bigint; v_def text; v_all text; list_def boolean; list_all boolean; attr_def boolean; attr_all boolean;
BEGIN
  IF to_regclass('core.v_type_attr_def_scoped') IS NULL THEN
    INSERT INTO t_result VALUES (308, '機敏：受限欄位', NULL, '0118 還沒套用');
    RETURN;
  END IF;
  PERFORM set_config('fgis.sens_scope', '', true);
  SELECT d.id INTO did FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure';
  SELECT b.id INTO bid FROM pub.building_part b WHERE b.structure IS NOT NULL ORDER BY b.id LIMIT 1;
  UPDATE core.type_attr_def SET restricted = true WHERE id = did;
  SELECT max(structure) INTO v_def FROM pub.building_part WHERE id = bid;
  list_def := EXISTS (SELECT 1 FROM jsonb_array_elements(api.type_attr_defs('STR.BLD')) e WHERE e ->> 'id' = did::text);
  attr_def := core.feature_attrs_scoped(bid)::text LIKE '%"id": ' || did || ',%' OR core.feature_attrs_scoped(bid)::text LIKE '%"id": ' || did || '}%';
  PERFORM set_config('fgis.sens_scope', 'all', true);
  SELECT max(structure) INTO v_all FROM pub.building_part WHERE id = bid;
  list_all := EXISTS (SELECT 1 FROM jsonb_array_elements(api.type_attr_defs('STR.BLD')) e WHERE e ->> 'id' = did::text);
  attr_all := core.feature_attrs_scoped(bid)::text LIKE '%"id": ' || did || ',%' OR core.feature_attrs_scoped(bid)::text LIKE '%"id": ' || did || '}%';
  PERFORM set_config('fgis.sens_scope', '', true);
  UPDATE core.type_attr_def SET restricted = false WHERE id = did;
  INSERT INTO t_result VALUES (308, '機敏：受限欄位預設沒有值、不列、查詢面板沒有；all 才有',
    COALESCE(did IS NOT NULL AND bid IS NOT NULL AND v_def IS NULL AND v_all IS NOT NULL AND NOT list_def AND list_all AND NOT attr_def AND attr_all, false),
    format('結構（欄位 %s）建物 #%s：預設「%s」、all「%s」；欄位清單 預設 %s、all %s；查詢面板 預設 %s、all %s',
           did, bid, COALESCE(v_def, '空'), COALESCE(v_all, '空'), list_def, list_all, attr_def, attr_all));
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('fgis.sens_scope', '', true);
  INSERT INTO t_result VALUES (308, '機敏：受限欄位', false, SQLERRM);
END $$;

-- 309. 機敏圖磚：每個圖磚來源都有 pub.tile_r_*，固定只看機敏的（SET fgis.sens_scope = sensitive）；martin_ro 能執行
DO $$
DECLARE bad text;
BEGIN
  IF to_regclass('core.pubsrc_landmark_point') IS NULL THEN
    INSERT INTO t_result VALUES (309, '機敏圖磚', NULL, '0118 還沒套用');
    RETURN;
  END IF;
  SELECT string_agg(s, '、') INTO bad FROM unnest(tile.sources()) s
  WHERE to_regprocedure(format('pub.tile_r_%s(integer, integer, integer)', s)) IS NULL
     OR NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid = to_regprocedure(format('pub.tile_r_%s(integer, integer, integer)', s))
                    AND 'fgis.sens_scope=sensitive' = ANY (p.proconfig))
     OR NOT has_function_privilege('martin_ro', format('pub.tile_r_%s(integer, integer, integer)', s), 'EXECUTE');
  INSERT INTO t_result VALUES (309, '機敏圖磚：每個來源都有 pub.tile_r_*、只看機敏的、martin_ro 能執行',
    bad IS NULL, format('有問題的來源：%s', COALESCE(bad, '沒有')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (309, '機敏圖磚', false, SQLERRM);
END $$;

-- 310～314. 機敏的編輯隔離（0120，決策紀錄第 44 條 P4）
-- 帳號：一般編輯者（smoke-p4-ed）、編輯＋進階檢視（smoke-p4-vr：看得到、不能改）、進階編輯者（smoke-p4-er）
DO $$
DECLARE g_vr bigint; g_er bigint; u bigint;
BEGIN
  IF to_regprocedure('core.set_actor(text)') IS NULL THEN
    RETURN;
  END IF;
  INSERT INTO auth.user_group (code, name_zh) VALUES ('smoke_p4_vr', '冒煙編輯加進階檢視') RETURNING id INTO g_vr;
  INSERT INTO auth.group_permission (group_id, permission)
  SELECT g_vr, p FROM unnest(CASE WHEN EXISTS (SELECT 1 FROM auth.permission WHERE code = 'feat_edit')
                                  THEN ARRAY['temp_edit', 'temp_export', 'feat_edit', 'feat_export', 'view_r'] ELSE ARRAY['edit', 'view_r'] END) p;
  INSERT INTO auth.user_group (code, name_zh) VALUES ('smoke_p4_er', '冒煙進階編輯P4') RETURNING id INTO g_er;
  INSERT INTO auth.group_permission (group_id, permission) VALUES (g_er, 'edit_r');
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-p4-ed', '冒煙P4甲', false) RETURNING id INTO u;
  INSERT INTO auth.user_group_member (user_id, group_id) SELECT u, id FROM auth.user_group WHERE code = 'editor';
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-p4-vr', '冒煙P4乙', false) RETURNING id INTO u;
  INSERT INTO auth.user_group_member (user_id, group_id) VALUES (u, g_vr);
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-p4-er', '冒煙P4丙', false) RETURNING id INTO u;
  INSERT INTO auth.user_group_member (user_id, group_id) VALUES (u, g_er);
END $$;
-- 以某個操作者身分執行（core.set_actor：fgis.user 與看得到的範圍）；回傳錯誤訊息，成功回 NULL。身分不換（寫入防線只看操作者）
CREATE FUNCTION pg_temp.as_k(q text, actor text) RETURNS text LANGUAGE plpgsql AS $f$
BEGIN
  PERFORM core.set_actor(actor);
  EXECUTE q;
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  PERFORM set_config('fgis.user', '', true);
  PERFORM set_config('fgis.sens_scope', '', true);
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('fgis.user', '', true);
  PERFORM set_config('fgis.sens_scope', '', true);
  RETURN SQLERRM;
END $f$;

-- 310. core.set_actor：有 view_r 的範圍是 all，一般編輯者、不是帳號的都是預設（只有公開的）
DO $$
DECLARE s_ed text; s_vr text; s_er text; s_sys text;
BEGIN
  IF to_regprocedure('core.set_actor(text)') IS NULL THEN
    INSERT INTO t_result VALUES (310, '機敏編輯：操作者的範圍', NULL, '0120 還沒套用');
    RETURN;
  END IF;
  PERFORM core.set_actor('smoke-p4-ed'); s_ed := core.sens_scope();
  PERFORM core.set_actor('smoke-p4-vr'); s_vr := core.sens_scope();
  PERFORM core.set_actor('smoke-p4-er'); s_er := core.sens_scope();
  PERFORM core.set_actor('import:smoke'); s_sys := core.sens_scope();
  PERFORM set_config('fgis.user', '', true);
  PERFORM set_config('fgis.sens_scope', '', true);
  INSERT INTO t_result VALUES (310, '機敏編輯：有進階檢視的操作者看得到全部；一般編輯者、系統工作只有公開的',
    s_ed = '' AND s_vr = 'all' AND s_er = 'all' AND s_sys = '' AND current_setting('fgis.user', true) = '',
    format('一般編輯「%s」、編輯＋進階檢視「%s」、進階編輯「%s」、系統「%s」', s_ed, s_vr, s_er, s_sys));
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('fgis.sens_scope', '', true);
  INSERT INTO t_result VALUES (310, '機敏編輯：操作者的範圍', false, SQLERRM);
END $$;

-- 311. 編輯頁的讀取：機敏的地標，一般編輯者在 edit.feature、edit.shape 看不到，依編號讀的函式回 NULL、清單拿掉；有進階檢視的看得到
DO $$
DECLARE fid bigint; pid bigint; n_f int; n_s int; rel jsonb; shp jsonb; att jsonb; loc jsonb; sen jsonb; dh jsonb;
        v_f int; v_rel jsonb; ok_grant boolean;
BEGIN
  IF to_regprocedure('core.set_actor(text)') IS NULL THEN
    INSERT INTO t_result VALUES (311, '機敏編輯：讀取', NULL, '0120 還沒套用');
    RETURN;
  END IF;
  fid := pg_temp.lm('冒煙P4機敏地標', 158520, 2455520);
  pid := pg_temp.lm('冒煙P4公開地標', 158560, 2455520);
  UPDATE core.feature SET sensitive_mark = true WHERE id = fid;
  PERFORM core.set_actor('smoke-p4-ed');
  SELECT count(*) INTO n_f FROM edit.feature WHERE id = fid;
  SELECT count(*) INTO n_s FROM edit.shape WHERE feature_id = fid;
  rel := edit.feature_relations(fid); shp := edit.feature_shapes(fid); att := edit.feature_attrs(fid);
  loc := edit.locate_feature(fid); sen := edit.feature_sensitive(fid);
  dh := edit.drop_hidden(jsonb_build_array(jsonb_build_object('id', fid), jsonb_build_object('id', pid)));
  PERFORM core.set_actor('smoke-p4-vr');
  SELECT count(*) INTO v_f FROM edit.feature WHERE id = fid;
  v_rel := edit.feature_relations(fid);
  PERFORM set_config('fgis.user', '', true);
  PERFORM set_config('fgis.sens_scope', '', true);
  ok_grant := has_function_privilege('fgis_app', 'edit.feature_relations(bigint)', 'EXECUTE')
              AND NOT has_function_privilege('fgis_app', 'edit.feature_relations_all(bigint)', 'EXECUTE')
              AND NOT has_function_privilege('fgis_app', 'edit.feature_attrs_all(bigint)', 'EXECUTE');
  UPDATE core.feature SET sensitive_mark = false WHERE id = fid;
  INSERT INTO t_result VALUES (311, '機敏編輯：一般編輯者看不到機敏的（圖徵、形狀、關係、形狀樹、屬性、定位、狀態），清單拿掉；有進階檢視的看得到',
    COALESCE(fid IS NOT NULL AND n_f = 0 AND n_s = 0 AND rel IS NULL AND shp IS NULL AND att IS NULL AND loc IS NULL AND sen IS NULL
             AND dh = jsonb_build_array(jsonb_build_object('id', pid)) AND v_f = 1 AND v_rel IS NOT NULL AND ok_grant, false),
    format('地標 #%s：一般編輯 圖徵 %s、形狀 %s、關係 %s、形狀樹 %s、屬性 %s、定位 %s、狀態 %s、清單 %s；進階檢視 圖徵 %s、關係 %s；權限 %s',
           fid, n_f, n_s, rel IS NULL, shp IS NULL, att IS NULL, loc IS NULL, sen IS NULL, dh, v_f, v_rel IS NOT NULL, ok_grant));
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('fgis.sens_scope', '', true);
  INSERT INTO t_result VALUES (311, '機敏編輯：讀取', false, SQLERRM);
END $$;

-- 312. 寫入防線：機敏圖徵只有進階編輯者能改（看得到但沒有 edit_r 也不行）；系統工作不擋；一般編輯者不能把圖徵加到機敏的分類
DO $$
DECLARE fid bigint; pid bigint; tc text; e_ed text; e_vr text; e_er text; e_sys text; e_cls text; e_pub text;
BEGIN
  IF to_regprocedure('core.set_actor(text)') IS NULL THEN
    INSERT INTO t_result VALUES (312, '機敏編輯：寫入防線', NULL, '0120 還沒套用');
    RETURN;
  END IF;
  fid := pg_temp.lm('冒煙P4防線地標', 158520, 2455560);
  pid := pg_temp.lm('冒煙P4防線公開', 158560, 2455560);
  UPDATE core.feature SET sensitive_mark = true WHERE id = fid;
  e_ed := pg_temp.as_k(format('UPDATE core.feature SET name = name || %L WHERE id = %s', '甲', fid), 'smoke-p4-ed');
  e_vr := pg_temp.as_k(format('UPDATE core.feature SET name = name || %L WHERE id = %s', '乙', fid), 'smoke-p4-vr');
  e_er := pg_temp.as_k(format('UPDATE core.feature SET name = name || %L WHERE id = %s', '丙', fid), 'smoke-p4-er');
  e_sys := pg_temp.as_k(format('UPDATE core.feature SET name = name || %L WHERE id = %s', '丁', fid), 'import:smoke');
  e_pub := pg_temp.as_k(format('UPDATE core.feature SET name = name || %L WHERE id = %s', '戊', pid), 'smoke-p4-ed');
  UPDATE core.feature SET sensitive_mark = false WHERE id = fid;
  -- 改後：把公開的地標加一個機敏的分類（次要分類）
  SELECT code INTO tc FROM core.feature_type WHERE code LIKE 'LMK.%' AND code <> 'LMK.LIFE.DEPT' AND state = 'active' AND NOT sensitive ORDER BY code LIMIT 1;
  UPDATE core.feature_type SET sensitive = true WHERE code = tc;
  e_cls := pg_temp.as_k(format('INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (%s, %L, false)', pid, tc), 'smoke-p4-ed');
  UPDATE core.feature_type SET sensitive = false WHERE code = tc;
  INSERT INTO t_result VALUES (312, '機敏編輯：機敏圖徵只有進階編輯者能改（看得到也不行）、系統工作不擋；一般編輯者不能加機敏的分類',
    COALESCE(e_ed LIKE '%只有進階編輯者能改%' AND e_vr LIKE '%只有進階編輯者能改%' AND e_er IS NULL AND e_sys IS NULL AND e_pub IS NULL
             AND e_cls LIKE '%分類是機敏的%', false),
    format('一般編輯「%s」、進階檢視「%s」、進階編輯「%s」、系統「%s」、改公開的「%s」；加機敏分類 %s「%s」',
           COALESCE(e_ed, '（沒擋）'), COALESCE(e_vr, '（沒擋）'), COALESCE(e_er, '成功'), COALESCE(e_sys, '成功'), COALESCE(e_pub, '成功'),
           tc, COALESCE(e_cls, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (312, '機敏編輯：寫入防線', false, SQLERRM);
END $$;

-- 313. 受限欄位的值只有進階編輯者能改；非受限的欄位照常
DO $$
DECLARE did integer; oid_ integer; bid bigint; v jsonb; ov jsonb; e_ed text; e_er text; e_other text;
BEGIN
  IF to_regprocedure('core.set_actor(text)') IS NULL THEN
    INSERT INTO t_result VALUES (313, '機敏編輯：受限欄位', NULL, '0120 還沒套用');
    RETURN;
  END IF;
  SELECT d.id INTO did FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'structure';
  SELECT d.id INTO oid_ FROM core.type_attr_def d WHERE d.type_code = 'STR.BLD' AND d.code = 'floors_above';
  SELECT c.feature_id, c.attrs -> did::text INTO bid, v FROM core.feature_class c
  WHERE c.is_primary AND c.attrs ? did::text AND NOT EXISTS (SELECT 1 FROM core.feature_sensitive s WHERE s.feature_id = c.feature_id)
  ORDER BY c.feature_id LIMIT 1;
  SELECT c.attrs -> oid_::text INTO ov FROM core.feature_class c WHERE c.attrs ? oid_::text ORDER BY c.feature_id LIMIT 1;
  IF bid IS NULL OR ov IS NULL THEN
    INSERT INTO t_result VALUES (313, '機敏編輯：受限欄位', NULL, '沒有結構、地上樓層有值的建物，無法驗證');
    RETURN;
  END IF;
  UPDATE core.type_attr_def SET restricted = true WHERE id = did;
  -- 一般編輯者把受限欄位清成空值（改到值就擋）
  e_ed := pg_temp.as_k(format('UPDATE core.feature_class SET attrs = attrs || jsonb_build_object(%L, NULL) WHERE feature_id = %s AND is_primary', did::text, bid), 'smoke-p4-ed');
  e_er := pg_temp.as_k(format('UPDATE core.feature_class SET attrs = attrs || jsonb_build_object(%L, %L::jsonb) WHERE feature_id = %s AND is_primary', did::text, v::text, bid), 'smoke-p4-er');
  e_other := pg_temp.as_k(format('UPDATE core.feature_class SET attrs = attrs || jsonb_build_object(%L, %L::jsonb) WHERE feature_id = %s AND is_primary', oid_::text, ov::text, bid), 'smoke-p4-ed');
  UPDATE core.type_attr_def SET restricted = false WHERE id = did;
  INSERT INTO t_result VALUES (313, '機敏編輯：受限欄位的值只有進階編輯者能改，其他欄位照常',
    COALESCE(e_ed LIKE '%受限欄位只有進階編輯者能改%' AND e_er IS NULL AND e_other IS NULL, false),
    format('建物 #%s 結構（欄位 %s）：一般編輯「%s」、進階編輯「%s」；地上樓層（欄位 %s）一般編輯「%s」',
           bid, did, COALESCE(e_ed, '（沒擋）'), COALESCE(e_er, '成功'), oid_, COALESCE(e_other, '成功')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (313, '機敏編輯：受限欄位', false, SQLERRM);
END $$;

-- 314. 伺服器端連動：一般編輯者移動和機敏建物共用的角，機敏建物的那個角跟著移（看不到它）；進階編輯者存時伺服器不另外移（前端已一起送）
DO $$
DECLARE a bigint; b bigint; ga bigint; gb bigint; e text; e2 text; moved boolean; old_gone boolean; still boolean;
  x0 float8 := 158600; y0 float8 := 2455600;
BEGIN
  IF to_regprocedure('edit.comove_hidden(bigint,text,geometry,geometry)') IS NULL THEN
    INSERT INTO t_result VALUES (314, '機敏編輯：伺服器端連動', NULL, '0120 還沒套用');
    RETURN;
  END IF;
  a := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙P4甲棟', 'STR.BLD.HIGHRISE', 'footprint',
         pg_temp.w(ST_GeomFromText('POLYGON((%s %s, %s %s, %s %s, %s %s, %s %s))', 3826)))$q$,
         x0, y0, x0 + 10, y0, x0 + 10, y0 + 10, x0, y0 + 10, x0, y0));
  b := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_role, new_geom) VALUES ('冒煙P4乙棟', 'STR.BLD.HIGHRISE', 'footprint',
         pg_temp.w(ST_GeomFromText('POLYGON((%s %s, %s %s, %s %s, %s %s, %s %s))', 3826)))$q$,
         x0 + 10, y0, x0 + 20, y0, x0 + 20, y0 + 10, x0 + 10, y0 + 10, x0 + 10, y0));
  ga := pg_temp.bg(a); gb := pg_temp.bg(b);
  UPDATE core.feature SET sensitive_mark = true WHERE id = b;
  -- 甲棟的右上角 (x0+10, y0+10) 移到 (x0+11, y0+12)
  e := pg_temp.as_k(format('UPDATE edit.shape SET geom = pg_temp.w(ST_GeomFromText(%L, 3826)), base_version = %s WHERE id = %s AND feature_id = %s',
         format('MULTIPOLYGON(((%s %s, %s %s, %s %s, %s %s, %s %s)))', x0, y0, x0 + 10, y0, x0 + 11, y0 + 12, x0, y0 + 10, x0, y0),
         pg_temp.gver(ga), ga, a), 'smoke-p4-ed');
  SELECT EXISTS (SELECT 1 FROM ST_DumpPoints((SELECT geom FROM core.geom WHERE id = gb)) d WHERE ST_DWithin(pg_temp.m(d.geom), ST_SetSRID(ST_MakePoint(x0 + 11, y0 + 12), 3826), 0.0005)),
         NOT EXISTS (SELECT 1 FROM ST_DumpPoints((SELECT geom FROM core.geom WHERE id = gb)) d WHERE ST_DWithin(pg_temp.m(d.geom), ST_SetSRID(ST_MakePoint(x0 + 10, y0 + 10), 3826), 0.0005))
    INTO moved, old_gone;
  -- 進階編輯者把甲棟的右下角 (x0+10, y0) 移到 (x0+9, y0-1)：伺服器不另外移乙棟（前端看得到乙棟，會自己一起送）
  e2 := pg_temp.as_k(format('UPDATE edit.shape SET geom = pg_temp.w(ST_GeomFromText(%L, 3826)), base_version = %s WHERE id = %s AND feature_id = %s',
         format('MULTIPOLYGON(((%s %s, %s %s, %s %s, %s %s, %s %s)))', x0, y0, x0 + 9, y0 - 1, x0 + 11, y0 + 12, x0, y0 + 10, x0, y0),
         pg_temp.gver(ga), ga, a), 'smoke-p4-er');
  SELECT EXISTS (SELECT 1 FROM ST_DumpPoints((SELECT geom FROM core.geom WHERE id = gb)) d WHERE ST_DWithin(pg_temp.m(d.geom), ST_SetSRID(ST_MakePoint(x0 + 10, y0), 3826), 0.0005))
    INTO still;
  UPDATE core.feature SET sensitive_mark = false WHERE id = b;
  INSERT INTO t_result VALUES (314, '機敏編輯：一般編輯者移共用的角，看不到的機敏建物跟著移；進階編輯者存時伺服器不另外移',
    COALESCE(a IS NOT NULL AND b IS NOT NULL AND e IS NULL AND moved AND old_gone AND e2 IS NULL AND still, false),
    format('甲 #%s 乙 #%s：一般編輯存「%s」、乙跟著移 %s、舊角不在 %s；進階編輯存「%s」、乙沒被伺服器移 %s',
           a, b, COALESCE(e, '成功'), moved, old_gone, COALESCE(e2, '成功'), still));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (314, '機敏編輯：伺服器端連動', false, SQLERRM);
END $$;

-- 315. 機敏清單的統計（0121）：任何變動都自動分析、VACUUM 不縮成 0 頁；沒有的話規劃器把 0～1 筆估成 226 列，搜尋慢 0.3 s
DO $$
DECLARE opts text[]; ok boolean;
BEGIN
  SELECT c.reloptions INTO opts FROM pg_class c WHERE c.oid = 'core.feature_sensitive'::regclass;
  IF NOT EXISTS (SELECT 1 FROM schema_migrations WHERE version LIKE '0121%') AND opts IS NULL THEN
    INSERT INTO t_result VALUES (315, '機敏清單的統計設定', NULL, '0121 還沒套用');
    RETURN;
  END IF;
  ok := COALESCE(opts @> ARRAY['autovacuum_analyze_threshold=0', 'autovacuum_analyze_scale_factor=0', 'vacuum_truncate=false'], false);
  INSERT INTO t_result VALUES (315, '機敏清單任何變動都自動分析、VACUUM 不縮表（避免規劃器估錯列數）', ok,
    format('reloptions＝%s', COALESCE(array_to_string(opts, ', '), '（沒有）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (315, '機敏清單的統計設定', false, SQLERRM);
END $$;

-- 316～318. 一般編輯拆成四種（0122，決策紀錄第 44 條第 17 節）
-- 316. 搬移與隱含關係：沒有群組還有 edit；內建編輯者、管理者四種都有；四種任一 → edit（能進編輯頁）、含檢視；edit_r 含 feat_edit；四種互不包含
DO $$
DECLARE n_old int; ed text; adm text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM auth.permission WHERE code = 'feat_edit') THEN
    INSERT INTO t_result VALUES (316, '編輯拆成四種：權限與搬移', NULL, '0122 還沒套用');
    RETURN;
  END IF;
  SELECT count(*) INTO n_old FROM auth.group_permission WHERE permission = 'edit';
  SELECT string_agg(gp.permission, ',' ORDER BY gp.permission) INTO ed FROM auth.group_permission gp JOIN auth.user_group g ON g.id = gp.group_id WHERE g.code = 'editor';
  SELECT string_agg(gp.permission, ',' ORDER BY gp.permission) INTO adm FROM auth.group_permission gp JOIN auth.user_group g ON g.id = gp.group_id WHERE g.code = 'admin';
  INSERT INTO t_result VALUES (316, '編輯拆成四種：群組搬好、四種任一能進編輯頁且含檢視、進階編輯含編輯系統圖徵、四種互不包含',
    COALESCE(n_old = 0 AND NOT EXISTS (SELECT 1 FROM auth.permission WHERE code = 'edit')
      AND ed = 'feat_edit,feat_export,temp_edit,temp_export' AND adm = 'admin,feat_edit,feat_export,temp_edit,temp_export'
      AND auth.expand_permissions(ARRAY['temp_edit']) = ARRAY['edit', 'temp_edit', 'view']
      AND auth.expand_permissions(ARRAY['temp_export']) = ARRAY['edit', 'temp_export', 'view']
      AND auth.expand_permissions(ARRAY['feat_edit']) = ARRAY['edit', 'feat_edit', 'view']
      AND auth.expand_permissions(ARRAY['feat_export']) = ARRAY['edit', 'feat_export', 'view']
      AND auth.expand_permissions(ARRAY['edit_r']) = ARRAY['edit', 'edit_r', 'feat_edit', 'view', 'view_r']
      AND NOT 'edit' = ANY (auth.expand_permissions(ARRAY['admin_r', 'view_r', 'gis_r'])), false),
    format('還有 edit 的群組權限 %s 筆；編輯者 %s；管理者 %s；temp_export → %s；edit_r → %s', n_old, ed, adm,
           auth.expand_permissions(ARRAY['temp_export']), auth.expand_permissions(ARRAY['edit_r'])));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (316, '編輯拆成四種：權限與搬移', false, SQLERRM);
END $$;

-- 帳號：只有臨時圖層與匯出（smoke-split-t：temp_edit、temp_export、feat_export）、只有臨時圖層（smoke-split-n：temp_edit）、
--       匯出＋進階檢視（smoke-split-xv：feat_export、view_r）、編輯者（smoke-split-e）、只有進階編輯（smoke-split-r：edit_r）、系統管理者（smoke-split-s）、停用的編輯者（smoke-split-d）
DO $$
DECLARE g bigint; u bigint;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM auth.permission WHERE code = 'feat_edit') THEN
    RETURN;
  END IF;
  INSERT INTO auth.user_group (code, name_zh) VALUES ('smoke_split_t', '冒煙臨時與匯出') RETURNING id INTO g;
  INSERT INTO auth.group_permission (group_id, permission) VALUES (g, 'temp_edit'), (g, 'temp_export'), (g, 'feat_export');
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-split-t', '冒煙拆分甲', false) RETURNING id INTO u;
  INSERT INTO auth.user_group_member (user_id, group_id) VALUES (u, g);
  INSERT INTO auth.user_group (code, name_zh) VALUES ('smoke_split_n', '冒煙只有臨時') RETURNING id INTO g;
  INSERT INTO auth.group_permission (group_id, permission) VALUES (g, 'temp_edit');
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-split-n', '冒煙拆分乙', false) RETURNING id INTO u;
  INSERT INTO auth.user_group_member (user_id, group_id) VALUES (u, g);
  INSERT INTO auth.user_group (code, name_zh) VALUES ('smoke_split_xv', '冒煙匯出加進階檢視') RETURNING id INTO g;
  INSERT INTO auth.group_permission (group_id, permission) VALUES (g, 'feat_export'), (g, 'view_r');
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-split-xv', '冒煙拆分丙', false) RETURNING id INTO u;
  INSERT INTO auth.user_group_member (user_id, group_id) VALUES (u, g);
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-split-e', '冒煙拆分丁', false) RETURNING id INTO u;
  INSERT INTO auth.user_group_member (user_id, group_id) SELECT u, id FROM auth.user_group WHERE code = 'editor';
  INSERT INTO auth.user_group (code, name_zh) VALUES ('smoke_split_r', '冒煙只有進階編輯') RETURNING id INTO g;
  INSERT INTO auth.group_permission (group_id, permission) VALUES (g, 'edit_r');
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-split-r', '冒煙拆分戊', false) RETURNING id INTO u;
  INSERT INTO auth.user_group_member (user_id, group_id) VALUES (u, g);
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-split-s', '冒煙拆分己', false) RETURNING id INTO u;
  INSERT INTO auth.user_group_member (user_id, group_id) SELECT u, id FROM auth.user_group WHERE code = 'sysadmin';
  INSERT INTO auth.app_user (username, display_name, must_change_password, status) VALUES ('smoke-split-d', '冒煙拆分庚', false, 'disabled') RETURNING id INTO u;
  INSERT INTO auth.user_group_member (user_id, group_id) SELECT u, id FROM auth.user_group WHERE code = 'editor';
END $$;

-- 317. 系統圖徵的寫入：操作者是帳號就要有 feat_edit（臨時圖層、匯出的權限都不算）；編輯者、只有進階編輯的可以；系統工作（不是帳號）不擋
DO $$
DECLARE fid bigint; e_t text; e_n text; e_e text; e_r text; e_sys text; e_shape text;
        upd text := $q$UPDATE edit.feature SET name = name || %L, base_version = %s WHERE id = %s$q$;   -- 版本在外層算：fgis_app 讀不到 core.feature
BEGIN
  IF NOT EXISTS (SELECT 1 FROM auth.permission WHERE code = 'feat_edit') THEN
    INSERT INTO t_result VALUES (317, '編輯拆成四種：系統圖徵的寫入', NULL, '0122 還沒套用');
    RETURN;
  END IF;
  fid := pg_temp.lm('冒煙拆分寫入', 158620, 2455560);
  e_t := pg_temp.app(format(upd, '甲', pg_temp.ver(fid), fid), 'smoke-split-t');
  e_n := pg_temp.app(format(upd, '乙', pg_temp.ver(fid), fid), 'smoke-split-n');
  e_e := pg_temp.app(format(upd, '丙', pg_temp.ver(fid), fid), 'smoke-split-e');
  e_r := pg_temp.app(format(upd, '丁', pg_temp.ver(fid), fid), 'smoke-split-r');
  e_sys := pg_temp.app(format(upd, '戊', pg_temp.ver(fid), fid), 'import:smoke');
  -- 形狀的操作（另一個入口）：拿掉唯一的錨點會被別的規則擋，這裡只看是不是先被權限擋
  e_shape := pg_temp.app(format('SELECT edit.remove_shape(%s, %s, %s, %s)', fid, pg_temp.ver(fid),
                                (SELECT min(geom_id) FROM core.feature_geom WHERE feature_id = fid),
                                pg_temp.gver((SELECT min(geom_id) FROM core.feature_geom WHERE feature_id = fid))), 'smoke-split-t');
  INSERT INTO t_result VALUES (317, '編輯拆成四種：系統圖徵只有 feat_edit（或進階編輯）能改；臨時圖層、匯出的權限不行；系統工作不擋',
    COALESCE(e_t LIKE '%只有能編輯系統圖徵%' AND e_n LIKE '%只有能編輯系統圖徵%' AND e_e IS NULL AND e_r IS NULL AND e_sys IS NULL
             AND e_shape LIKE '%只有能編輯系統圖徵%', false),
    format('臨時＋匯出「%s」、只有臨時「%s」、編輯者「%s」、只有進階編輯「%s」、系統「%s」；形狀操作「%s」',
           COALESCE(e_t, '（沒擋）'), COALESCE(e_n, '（沒擋）'), COALESCE(e_e, '成功'), COALESCE(e_r, '成功'), COALESCE(e_sys, '成功'),
           COALESCE(e_shape, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (317, '編輯拆成四種：系統圖徵的寫入', false, SQLERRM);
END $$;

-- 318. 系統圖徵匯出：要 feat_export；機敏要 edit_r（只有 view_r 照公開範圍，使用者決定 B 案）
CREATE FUNCTION pg_temp.export_begin_as(actor text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE r text;
BEGIN
  SET LOCAL ROLE fgis_app;
  r := 'scope=' || api.export_begin(actor);
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  PERFORM set_config('fgis.sens_scope', '', true);
  RETURN r;
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  PERFORM set_config('fgis.sens_scope', '', true);
  RETURN SQLERRM;
END $f$;
DO $$
DECLARE r_t text; r_n text; r_xv text; r_e text; r_sys text;
BEGIN
  IF to_regprocedure('api.export_begin(text)') IS NULL THEN
    INSERT INTO t_result VALUES (318, '編輯拆成四種：系統圖徵匯出', NULL, '0122 還沒套用');
    RETURN;
  END IF;
  r_t := pg_temp.export_begin_as('smoke-split-t');
  r_n := pg_temp.export_begin_as('smoke-split-n');
  r_xv := pg_temp.export_begin_as('smoke-split-xv');
  r_e := pg_temp.export_begin_as('smoke-split-e');
  r_sys := pg_temp.export_begin_as('smoke-split-s');   -- 系統管理者（第 297 項的 smoke-perm-a 會被第 298 項停用，另建一個）
  INSERT INTO t_result VALUES (318, '編輯拆成四種：匯出要 feat_export；只有進階檢視照公開範圍，有進階編輯才含機敏',
    COALESCE(r_t = 'scope=' AND r_n LIKE '%只有能匯出系統圖徵%' AND r_xv = 'scope=' AND r_e = 'scope=' AND r_sys = 'scope=all'
             AND COALESCE(current_setting('fgis.sens_scope', true), '') = '', false),
    format('臨時＋匯出「%s」、只有臨時「%s」、匯出＋進階檢視「%s」、編輯者「%s」、系統管理者「%s」',
           r_t, r_n, r_xv, r_e, COALESCE(r_sys, '（沒有）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (318, '編輯拆成四種：系統圖徵匯出', false, SQLERRM);
END $$;

-- 319. 匯出的第二道（0123）：匯出的查詢本身問操作者有沒有 feat_export——沒呼叫 export_begin（沒有操作者）、繞過 export_begin
--      直接設成沒有 feat_export 的帳號都擋；進階檢視匯出不含機敏、系統管理者含；只有進階編輯不能匯出；停用的編輯者不能匯出也不能寫
CREATE FUNCTION pg_temp.export_n_as(actor text, use_begin boolean, p jsonb) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE r jsonb;
BEGIN
  SET LOCAL ROLE fgis_app;
  IF use_begin THEN
    PERFORM api.export_begin(actor);
  ELSE
    PERFORM set_config('fgis.user', COALESCE(actor, ''), true);
    PERFORM set_config('fgis.sens_scope', '', true);
  END IF;
  r := api.export_count(p, 'editor');
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  PERFORM set_config('fgis.sens_scope', '', true);
  RETURN 'n=' || (r ->> 'features');
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  PERFORM set_config('fgis.sens_scope', '', true);
  RETURN SQLERRM;
END $f$;
DO $$
DECLARE a bigint; b bigint; bb jsonb; p jsonb; x0 float8 := 158700; y0 float8 := 2455700;
        n_none text; n_tmp text; n_xv text; n_sys text; n_r text; n_d text; e_d text;
BEGIN
  IF to_regprocedure('api.export_geoms_sql(jsonb, text)') IS NULL
     OR pg_get_functiondef('api.export_geoms_sql(jsonb, text)'::regprocedure) NOT LIKE '%feat_export%' THEN
    INSERT INTO t_result VALUES (319, '匯出的第二道', NULL, '0123 還沒套用');
    RETURN;
  END IF;
  a := pg_temp.lm('冒煙拆分匯出公開', x0, y0);
  b := pg_temp.lm('冒煙拆分匯出機敏', x0 + 20, y0);
  UPDATE core.feature SET sensitive_mark = true WHERE id = b;
  SELECT jsonb_build_array(ST_XMin(e), ST_YMin(e), ST_XMax(e), ST_YMax(e)) INTO bb
  FROM ST_Transform(ST_MakeEnvelope(x0 - 10, y0 - 10, x0 + 30, y0 + 10, 3826), 4326) e;
  p := jsonb_build_object('scope', 'view', 'bbox', bb, 'cond', jsonb_build_object('types', jsonb_build_array('LMK.LIFE.DEPT')));
  n_none := pg_temp.export_n_as(NULL, false, p);              -- 後端漏呼叫 export_begin：沒有操作者
  n_tmp := pg_temp.export_n_as('smoke-split-n', false, p);    -- 繞過 export_begin，操作者是沒有 feat_export 的帳號
  n_xv := pg_temp.export_n_as('smoke-split-xv', true, p);     -- 匯出＋進階檢視：只有公開的 1 筆
  n_sys := pg_temp.export_n_as('smoke-split-s', true, p);     -- 系統管理者：含機敏，2 筆
  n_r := pg_temp.export_begin_as('smoke-split-r');            -- 只有進階編輯：沒有 feat_export
  n_d := pg_temp.export_begin_as('smoke-split-d');            -- 停用的編輯者
  e_d := pg_temp.app(format($q$UPDATE edit.feature SET name = name || '庚', base_version = %s WHERE id = %s$q$, pg_temp.ver(a), a), 'smoke-split-d');
  INSERT INTO t_result VALUES (319, '匯出的第二道：沒有操作者、繞過 export_begin 都擋；進階檢視不含機敏；只有進階編輯、停用的帳號不能匯出也不能寫',
    COALESCE(n_none LIKE '%只有能匯出系統圖徵%' AND n_tmp LIKE '%只有能匯出系統圖徵%' AND n_xv = 'n=1' AND n_sys = 'n=2'
             AND n_r LIKE '%只有能匯出系統圖徵%' AND n_d LIKE '%只有能匯出系統圖徵%' AND e_d LIKE '%只有能編輯系統圖徵%', false),
    format('沒有操作者「%s」、繞過「%s」、進階檢視「%s」、系統管理者「%s」、只有進階編輯「%s」、停用的匯出「%s」、停用的寫入「%s」',
           n_none, n_tmp, n_xv, n_sys, n_r, n_d, COALESCE(e_d, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (319, '匯出的第二道', false, SQLERRM);
END $$;

-- 320. 定位檔的第二道（0123）：存、刪要 temp_edit——只有編輯臨時圖層的可以；只有匯出系統圖徵（沒有臨時圖層權限）的、停用的不行
DO $$
DECLARE sha text := repeat('5e', 32); rec jsonb; p_n text; p_xv text; p_d text; d_xv text; d_n text; left_n int;
BEGIN
  IF to_regprocedure('edit.georef_put(text, jsonb)') IS NULL
     OR pg_get_functiondef('edit.georef_put(text, jsonb)'::regprocedure) NOT LIKE '%temp_edit%' THEN
    INSERT INTO t_result VALUES (320, '定位檔的第二道', NULL, '0123 還沒套用');
    RETURN;
  END IF;
  rec := jsonb_build_object('sha256', sha, 'fileName', 's.png', 'fileSize', 1, 'width', 10, 'height', 10, 'method', 'tps', 'points', '[]'::jsonb);
  p_n := pg_temp.app(format($q$SELECT edit.georef_put('smoke-split-n', %L::jsonb)$q$, rec), 'smoke-split-n');
  p_xv := pg_temp.app(format($q$SELECT edit.georef_put('smoke-split-xv', %L::jsonb)$q$, rec), 'smoke-split-xv');
  p_d := pg_temp.app(format($q$SELECT edit.georef_put('smoke-split-d', %L::jsonb)$q$, rec), 'smoke-split-d');
  -- 刪：沒有 temp_edit 的先被權限擋（刪自己名下這一份；它沒存進去，沒擋的話回 false 而不是錯誤）
  d_xv := pg_temp.app(format($q$SELECT edit.georef_delete('smoke-split-xv', 'image', %L)$q$, sha), 'smoke-split-xv');
  SELECT count(*) INTO left_n FROM core.georef_record WHERE owner = 'smoke-split-n' AND sha256 = sha;
  d_n := pg_temp.app(format($q$SELECT edit.georef_delete('smoke-split-n', 'image', %L)$q$, sha), 'smoke-split-n');
  INSERT INTO t_result VALUES (320, '定位檔的第二道：只有編輯臨時圖層的能存、刪；沒有臨時圖層權限的、停用的不行',
    COALESCE(p_n IS NULL AND p_xv LIKE '%只有能編輯臨時圖層%' AND p_d LIKE '%只有能編輯臨時圖層%'
             AND d_xv LIKE '%只有能編輯臨時圖層%' AND left_n = 1 AND d_n IS NULL
             AND NOT EXISTS (SELECT 1 FROM core.georef_record WHERE owner = 'smoke-split-n' AND sha256 = sha), false),
    format('只有臨時：存「%s」、刪「%s」；匯出＋進階檢視：存「%s」、刪「%s」；停用：存「%s」',
           COALESCE(p_n, '成功'), COALESCE(d_n, '成功'), COALESCE(p_xv, '（沒擋）'), COALESCE(d_xv, '（沒擋）'), COALESCE(p_d, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (320, '定位檔的第二道', false, SQLERRM);
END $$;

-- 321～325. 使用者自己申請帳號、邀請連結（0124；決策紀錄第 45 條）
-- 申請的帳號名稱 smoke-ap*、邀請建的 smoke-iv*；系統管理者 smoke-split-s、編輯者 smoke-split-e 是第 316 項前面建的
-- 0125 起申請要填 email（預設 <名稱>@smoke.test），確認信的權杖是 sha256('smoke-apply-<名稱>')
CREATE FUNCTION pg_temp.signup_ready() RETURNS boolean LANGUAGE sql AS $f$
  SELECT to_regprocedure('auth.signup_apply(text, text, text, text, text, text, bytea)') IS NOT NULL
     AND EXISTS (SELECT 1 FROM auth.app_user WHERE username = 'smoke-split-s')
$f$;
CREATE FUNCTION pg_temp.apply(n text, note text DEFAULT '冒煙申請說明', mail text DEFAULT NULL, loc text DEFAULT 'zh-TW') RETURNS text LANGUAGE sql AS $f$
  SELECT pg_temp.app(format($q$SELECT auth.signup_apply(%L, %L, %L, '$argon2id$smoke', %L, %L, %L::bytea)$q$,
                            n, '冒煙申請' || n, note, COALESCE(mail, n || '@smoke.test'), loc, sha256(convert_to('smoke-apply-' || n, 'UTF8'))), 'smoke-anon')
$f$;
-- 點確認連結（申請、帳號的 email 共用；權杖文字 → 雜湊）
CREATE FUNCTION pg_temp.verify(tok text) RETURNS text LANGUAGE sql AS $f$
  SELECT pg_temp.app(format('SELECT * FROM auth.email_verify(%L::bytea)', sha256(convert_to(tok, 'UTF8'))), '')
$f$;

-- 321. 公開申請：關閉時擋；格式、名稱重複（帳號、申請中）擋；滿了擋；後台建帳號不能用申請中的名稱；後端不能直接讀申請表
DO $$
DECLARE e_closed text; e_ok1 text; e_fmt text; e_dup_user text; e_dup_app text; e_ok2 text; e_cap text; e_admin text; e_read text; base int;
BEGIN
  IF NOT pg_temp.signup_ready() THEN
    INSERT INTO t_result VALUES (321, '公開申請', NULL, '0124 還沒套用');
    RETURN;
  END IF;
  UPDATE core.app_setting SET value = 0 WHERE key = 'auth.signup_open';
  e_closed := pg_temp.apply('smoke-ap1');
  UPDATE core.app_setting SET value = 1 WHERE key = 'auth.signup_open';
  SELECT count(*) INTO base FROM auth.signup_application;
  UPDATE core.app_setting SET value = base + 2, min_value = LEAST(min_value, base + 2), max_value = GREATEST(max_value, base + 2)
  WHERE key = 'auth.signup_pending_max';
  e_ok1 := pg_temp.apply('smoke-ap1', loc => 'en');   -- 0126：核准後帳號的語言要是 en（不是預設的 zh-TW）
  e_fmt := pg_temp.apply('Smoke AP');
  e_dup_user := pg_temp.apply('smoke-split-e');
  e_dup_app := pg_temp.apply('smoke-ap1');
  e_ok2 := pg_temp.apply('smoke-ap2', '冒煙申請說明乙');
  e_cap := pg_temp.apply('smoke-ap3');
  e_admin := pg_temp.app($q$INSERT INTO auth.app_user (username, display_name) VALUES ('smoke-ap1', '冒煙搶名稱')$q$, 'smoke-split-s');
  e_read := pg_temp.app('SELECT count(*) FROM auth.signup_application', 'smoke-split-s');
  INSERT INTO t_result VALUES (321, '公開申請：關閉時擋、格式與重複擋、滿了擋；後台建帳號不能用申請中的名稱；後端讀不到申請表',
    COALESCE(e_closed LIKE '%沒有開放申請%' AND e_ok1 IS NULL AND e_fmt LIKE '%帳號名稱要 3～32 個字元%'
             AND e_dup_user LIKE '%已有人使用%' AND e_dup_app LIKE '%已有人使用%' AND e_ok2 IS NULL AND e_cap LIKE '%申請已滿%'
             AND e_admin LIKE '%有人申請中%' AND e_read LIKE '%permission denied%'
             AND (SELECT count(*) FROM auth.signup_application WHERE username LIKE 'smoke-ap%') = 2, false),
    -- 結果表只顯示說明的前 90 個字：容易出問題的放前面
    format('直接讀「%s」、後台建帳號「%s」、滿了「%s」、和申請重複「%s」、第二件「%s」、關閉「%s」、申請「%s」、和帳號重複「%s」、格式「%s」',
           COALESCE(left(e_read, 30), '（讀得到）'), COALESCE(left(e_admin, 20), '（沒擋）'), COALESCE(left(e_cap, 12), '（沒擋）'),
           COALESCE(left(e_dup_app, 12), '（沒擋）'), COALESCE(e_ok2, '成功'), COALESCE(left(e_closed, 12), '（沒擋）'), COALESCE(e_ok1, '成功'),
           COALESCE(left(e_dup_user, 12), '（沒擋）'), COALESCE(left(e_fmt, 12), '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (321, '公開申請', false, SQLERRM);
END $$;

-- 322. 核准、拒絕：只有進階管理者；核准建成檢視者、不用改密碼、密碼照申請的；拒絕刪掉、異動紀錄沒有申請的內容
DO $$
DECLARE id1 bigint; id2 bigint; h text; e_list text; e_appr_e text; e_appr text; e_again text; e_rej text; uid bigint;
        grp text; mc boolean; pw text; logged text; leak int; loc text;
BEGIN
  IF NOT pg_temp.signup_ready() OR NOT EXISTS (SELECT 1 FROM auth.signup_application WHERE username = 'smoke-ap2') THEN
    INSERT INTO t_result VALUES (322, '核准、拒絕申請', NULL, '0124 還沒套用或第 321 項沒建好申請');
    RETURN;
  END IF;
  SELECT id INTO id1 FROM auth.signup_application WHERE username = 'smoke-ap1';
  SELECT id INTO id2 FROM auth.signup_application WHERE username = 'smoke-ap2';
  PERFORM pg_temp.verify('smoke-apply-smoke-ap1');   -- 0125：email 確認過的才能核准
  SET LOCAL ROLE fgis_app;
  h := auth.signup_pending_hash('smoke-ap1');
  RESET ROLE;
  e_list := pg_temp.app($q$SELECT * FROM admin.signup_list('smoke-split-e')$q$, 'smoke-split-e');
  e_appr_e := pg_temp.app(format('SELECT admin.signup_approve(%L, %s)', 'smoke-split-e', id1), 'smoke-split-e');
  e_appr := pg_temp.app(format('SELECT admin.signup_approve(%L, %s)', 'smoke-split-s', id1), 'smoke-split-s');
  e_again := pg_temp.app(format('SELECT admin.signup_approve(%L, %s)', 'smoke-split-s', id1), 'smoke-split-s');
  e_rej := pg_temp.app(format('SELECT admin.signup_reject(%L, %s)', 'smoke-split-s', id2), 'smoke-split-s');
  SELECT u.id, u.must_change_password, u.locale INTO uid, mc, loc FROM auth.app_user u WHERE u.username = 'smoke-ap1';
  SELECT string_agg(g.code, ',' ORDER BY g.code) INTO grp FROM auth.user_group_member m JOIN auth.user_group g ON g.id = m.group_id WHERE m.user_id = uid;
  SELECT password_hash INTO pw FROM auth.password_credential WHERE user_id = uid;
  SELECT changed_by INTO logged FROM core.change_log WHERE table_name = 'auth.app_user' AND row_key = jsonb_build_object('id', uid) AND op = 'I';
  SELECT count(*) INTO leak FROM core.change_log WHERE table_name LIKE 'auth.%' AND (old_row::text LIKE '%冒煙申請說明乙%' OR new_row::text LIKE '%冒煙申請說明乙%');
  INSERT INTO t_result VALUES (322, '核准、拒絕申請：只有進階管理者；核准成檢視者、不用改密碼；拒絕刪掉且異動紀錄沒有申請內容',
    COALESCE(h = '$argon2id$smoke' AND e_list LIKE '%進階管理者%' AND e_appr_e LIKE '%進階管理者%' AND e_appr IS NULL
             AND loc IS NOT DISTINCT FROM 'en'
             AND grp = 'viewer' AND mc = false AND pw = '$argon2id$smoke' AND logged = 'smoke-split-s'
             AND (SELECT email FROM auth.app_user WHERE id = uid) = 'smoke-ap1@smoke.test'
             AND e_again LIKE '%找不到這件申請%' AND e_rej IS NULL AND leak = 0
             AND NOT EXISTS (SELECT 1 FROM auth.signup_application WHERE username IN ('smoke-ap1', 'smoke-ap2'))
             AND EXISTS (SELECT 1 FROM core.change_log WHERE table_name = 'auth.signup_application' AND row_key = '{"username": "smoke-ap2"}'
                         AND op = 'D' AND changed_by = 'smoke-split-s' AND old_row IS NULL AND new_row IS NULL), false),
    format('帳號的語言 %s；申請中的雜湊 %s；編輯者列出「%s」、核准「%s」；系統管理者核准「%s」（群組 %s、要改密碼 %s、異動 %s）、再核准一次「%s」、拒絕「%s」；異動紀錄裡的申請說明 %s 筆',
           COALESCE(loc, '（沒有）'), COALESCE(h, '（沒有）'), COALESCE(e_list, '（沒擋）'), COALESCE(e_appr_e, '（沒擋）'), COALESCE(e_appr, '成功'),
           COALESCE(grp, '（沒有）'), mc, COALESCE(logged, '（沒有）'), COALESCE(e_again, '（沒擋）'), COALESCE(e_rej, '成功'), leak));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (322, '核准、拒絕申請', false, SQLERRM);
END $$;

-- 323. 邀請連結：只有進階管理者能產生、不能給比自己多的；用一次就失效；過期、作廢、產生者停用的不能用；群組照邀請給
CREATE FUNCTION pg_temp.invite(actor text, tok text, groups text[]) RETURNS text LANGUAGE sql AS $f$
  SELECT pg_temp.app(format('SELECT * FROM admin.invite_create(%L, %L::bytea, %L::bigint[], %L)', actor, sha256(convert_to(tok, 'UTF8')),
                            ARRAY(SELECT id FROM auth.user_group WHERE code = ANY (groups)), '冒煙邀請'), actor)
$f$;
CREATE FUNCTION pg_temp.redeem(tok text, n text, loc text DEFAULT NULL) RETURNS text LANGUAGE sql AS $f$
  SELECT pg_temp.app(format($q$SELECT auth.invite_redeem(%L::bytea, %L, %L, '$argon2id$smoke', %L)$q$, sha256(convert_to(tok, 'UTF8')), n, '冒煙邀請' || n, loc), '')
$f$;
DO $$
DECLARE g bigint; u bigint; e_e text; e_esc text; e1 text; n_check int; r1 text; r1b text; grp text; mc boolean; who text;
        r2 text; n2 int; e_rev text; r3 text; e_rev2 text; r4 text; r5 text; loc text;
BEGIN
  IF NOT pg_temp.signup_ready() THEN
    INSERT INTO t_result VALUES (323, '邀請連結', NULL, '0124 還沒套用');
    RETURN;
  END IF;
  -- 只有 admin_r 的進階管理者（沒有編輯權限）、會被停用的系統管理者
  INSERT INTO auth.user_group (code, name_zh) VALUES ('smoke_inv_ar', '冒煙只有進階管理') RETURNING id INTO g;
  INSERT INTO auth.group_permission (group_id, permission) VALUES (g, 'admin_r');
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-inv-a', '冒煙邀請甲', false) RETURNING id INTO u;
  INSERT INTO auth.user_group_member (user_id, group_id) VALUES (u, g);
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES ('smoke-inv-c', '冒煙邀請丙', false) RETURNING id INTO u;
  INSERT INTO auth.user_group_member (user_id, group_id) SELECT u, id FROM auth.user_group WHERE code = 'sysadmin';

  e_e := pg_temp.invite('smoke-split-e', 'smoke-tok-e', ARRAY['viewer']);
  e_esc := pg_temp.invite('smoke-inv-a', 'smoke-tok-a', ARRAY['editor']);
  e1 := pg_temp.invite('smoke-split-s', 'smoke-tok-1', ARRAY['editor']);
  SELECT count(*) INTO n_check FROM auth.invite_check(sha256(convert_to('smoke-tok-1', 'UTF8'))) c WHERE c.groups @> '[{"code": "editor"}]';
  r1 := pg_temp.redeem('smoke-tok-1', 'smoke-iv1', 'en');   -- 0126：介面語言記進帳號
  SELECT x.locale INTO loc FROM auth.app_user x WHERE x.username = 'smoke-iv1';
  r1b := pg_temp.redeem('smoke-tok-1', 'smoke-iv1b');
  SELECT string_agg(gr.code, ',' ORDER BY gr.code), bool_or(x.must_change_password) INTO grp, mc
  FROM auth.app_user x JOIN auth.user_group_member m ON m.user_id = x.id JOIN auth.user_group gr ON gr.id = m.group_id WHERE x.username = 'smoke-iv1';
  SELECT c.changed_by INTO who FROM core.change_log c JOIN auth.app_user x ON c.row_key = jsonb_build_object('id', x.id)
  WHERE c.table_name = 'auth.app_user' AND c.op = 'I' AND x.username = 'smoke-iv1';
  -- 過期
  PERFORM pg_temp.invite('smoke-split-s', 'smoke-tok-2', ARRAY['viewer']);
  UPDATE auth.signup_invite SET expires_at = now() - interval '1 second' WHERE token_hash = sha256(convert_to('smoke-tok-2', 'UTF8'));
  SELECT count(*) INTO n2 FROM auth.invite_check(sha256(convert_to('smoke-tok-2', 'UTF8')));
  r2 := pg_temp.redeem('smoke-tok-2', 'smoke-iv2');
  -- 作廢
  PERFORM pg_temp.invite('smoke-split-s', 'smoke-tok-3', ARRAY['viewer']);
  e_rev := pg_temp.app(format('SELECT admin.invite_revoke(%L, %s)', 'smoke-split-s',
                              (SELECT id FROM auth.signup_invite WHERE token_hash = sha256(convert_to('smoke-tok-3', 'UTF8')))), 'smoke-split-s');
  r3 := pg_temp.redeem('smoke-tok-3', 'smoke-iv3');
  e_rev2 := pg_temp.app(format('SELECT admin.invite_revoke(%L, %s)', 'smoke-split-s',
                               (SELECT id FROM auth.signup_invite WHERE token_hash = sha256(convert_to('smoke-tok-3', 'UTF8')))), 'smoke-split-s');
  -- 產生者之後被停用
  PERFORM pg_temp.invite('smoke-inv-c', 'smoke-tok-4', ARRAY['viewer']);
  UPDATE auth.app_user SET status = 'disabled' WHERE username = 'smoke-inv-c';
  r4 := pg_temp.redeem('smoke-tok-4', 'smoke-iv4');
  -- 帳號名稱已有人用
  PERFORM pg_temp.invite('smoke-split-s', 'smoke-tok-5', ARRAY['viewer']);
  r5 := pg_temp.redeem('smoke-tok-5', 'smoke-split-e');
  INSERT INTO t_result VALUES (323, '邀請連結：只有進階管理者、不能給比自己多的；一次性；過期、作廢、產生者停用的不能用；群組照邀請給',
    COALESCE(e_e LIKE '%進階管理者%' AND e_esc LIKE '%比自己多%' AND e1 IS NULL AND n_check = 1 AND r1 IS NULL
             AND loc IS NOT DISTINCT FROM 'en'
             AND grp = 'editor' AND mc = false AND who = 'smoke-iv1' AND r1b LIKE '%已經失效%'
             AND n2 = 0 AND r2 LIKE '%已經失效%' AND e_rev IS NULL AND r3 LIKE '%已經失效%' AND e_rev2 LIKE '%用過或作廢%'
             AND r4 LIKE '%已經失效%' AND r5 LIKE '%已有人使用%'
             AND NOT EXISTS (SELECT 1 FROM auth.app_user WHERE username IN ('smoke-iv1b', 'smoke-iv2', 'smoke-iv3', 'smoke-iv4')), false),
    format('帳號的語言 %s；編輯者產生「%s」、只有進階管理給編輯者「%s」、系統管理者產生「%s」（查得到 %s）、用「%s」（群組 %s、要改密碼 %s、異動 %s）、再用「%s」；過期（查得到 %s）「%s」；作廢「%s」→用「%s」、再作廢「%s」；產生者停用「%s」；名稱重複「%s」',
           COALESCE(loc, '（沒有）'), COALESCE(e_e, '（沒擋）'), COALESCE(e_esc, '（沒擋）'), COALESCE(e1, '成功'), n_check, COALESCE(r1, '成功'), COALESCE(grp, '（沒有）'),
           mc, COALESCE(who, '（沒有）'), COALESCE(r1b, '（沒擋）'), n2, COALESCE(r2, '（沒擋）'), COALESCE(e_rev, '成功'), COALESCE(r3, '（沒擋）'),
           COALESCE(e_rev2, '（沒擋）'), COALESCE(r4, '（沒擋）'), COALESCE(r5, '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (323, '邀請連結', false, SQLERRM);
END $$;

-- 324. 清除：30 天沒處理的申請、用過／作廢／過期滿 30 天的邀請刪掉，較新的留著；後端讀不到邀請表
DO $$
DECLARE r record; e_read text; left_old int; left_new int;
BEGIN
  IF NOT pg_temp.signup_ready() THEN
    INSERT INTO t_result VALUES (324, '清除申請與邀請', NULL, '0124 還沒套用');
    RETURN;
  END IF;
  INSERT INTO auth.signup_application (username, display_name, note, password_hash, applied_at) VALUES
    ('smoke-old1', '冒煙舊申請', '冒煙', 'x', now() - interval '31 days'),
    ('smoke-new1', '冒煙新申請', '冒煙', 'x', now() - interval '29 days');
  INSERT INTO auth.signup_invite (token_hash, created_by, created_at, expires_at) VALUES
    (sha256(convert_to('smoke-old-inv', 'UTF8')), 'smoke-split-s', now() - interval '40 days', now() - interval '33 days'),
    (sha256(convert_to('smoke-new-inv', 'UTF8')), 'smoke-split-s', now() - interval '20 days', now() - interval '13 days');
  SET LOCAL ROLE fgis_app;
  SELECT * INTO r FROM auth.signup_purge();
  RESET ROLE;
  e_read := pg_temp.app('SELECT count(*) FROM auth.signup_invite', 'smoke-split-s');
  SELECT count(*) INTO left_old FROM auth.signup_application WHERE username = 'smoke-old1';
  left_old := left_old + (SELECT count(*) FROM auth.signup_invite WHERE token_hash = sha256(convert_to('smoke-old-inv', 'UTF8')));
  SELECT count(*) INTO left_new FROM auth.signup_application WHERE username = 'smoke-new1';
  left_new := left_new + (SELECT count(*) FROM auth.signup_invite WHERE token_hash = sha256(convert_to('smoke-new-inv', 'UTF8')));
  INSERT INTO t_result VALUES (324, '清除：30 天沒處理的申請、滿 30 天的邀請刪掉，較新的留著；後端讀不到邀請表',
    COALESCE(r.applications >= 1 AND r.invites >= 1 AND left_old = 0 AND left_new = 2 AND e_read LIKE '%permission denied%', false),
    format('刪掉申請 %s、邀請 %s；舊的剩 %s、新的剩 %s（應 0、2）；直接讀「%s」', r.applications, r.invites, left_old, left_new, COALESCE(e_read, '（讀得到）')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (324, '清除申請與邀請', false, SQLERRM);
END $$;

-- 325. 改 auth.* 的系統參數不讓預先做好的圖磚全部重做；改其他參數照舊全部重做（0100）
DO $$
DECLARE a1 boolean; a2 boolean;
BEGIN
  IF to_regprocedure('auth.trg_setting_tile_dirty()') IS NULL THEN
    INSERT INTO t_result VALUES (325, '申請的系統參數不重做圖磚', NULL, '0124 還沒套用');
    RETURN;
  END IF;
  UPDATE tile.state SET all_requested_at = NULL;
  UPDATE core.app_setting SET value = 1 - value WHERE key = 'auth.signup_open';
  SELECT bool_or(all_requested_at IS NOT NULL) INTO a1 FROM tile.state;
  UPDATE core.app_setting SET value = value WHERE key = 'edit.snap_px';
  SELECT bool_or(all_requested_at IS NOT NULL) INTO a2 FROM tile.state;
  INSERT INTO t_result VALUES (325, '改申請的系統參數不重做圖磚；改其他參數照舊全部重做',
    COALESCE(NOT a1 AND a2, false), format('改 auth.signup_open 後要求重做 %s、改 edit.snap_px 後 %s（應 false、true）', a1, a2));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (325, '申請的系統參數不重做圖磚', false, SQLERRM);
END $$;

-- 326～331. 系統寄信：帳號的 email、確認信、申請的 email、忘記密碼、通知對象、寄信紀錄（0125；決策紀錄第 46 條）
-- 帳號 smoke-em-a、smoke-em-b（沒有群組）；申請 smoke-ap4～9；系統管理者 smoke-split-s、編輯者 smoke-split-e 是第 316 項前面建的
CREATE FUNCTION pg_temp.mail_ready() RETURNS boolean LANGUAGE sql AS $f$
  SELECT to_regprocedure('auth.email_request(bigint, text, bytea)') IS NOT NULL
     AND EXISTS (SELECT 1 FROM auth.app_user WHERE username = 'smoke-split-s')
$f$;
CREATE FUNCTION pg_temp.em_req(n text, mail text, tok text) RETURNS text LANGUAGE sql AS $f$
  SELECT pg_temp.app(format('SELECT * FROM auth.email_request(%s, %L, %L::bytea)', (SELECT id FROM auth.app_user WHERE username = n),
                            mail, sha256(convert_to(tok, 'UTF8'))), n)
$f$;
CREATE FUNCTION pg_temp.em_state(n text) RETURNS TABLE (email text, pending text, must_set boolean) LANGUAGE plpgsql AS $f$
BEGIN
  SET LOCAL ROLE fgis_app;
  RETURN QUERY SELECT s.email, s.pending, s.must_set FROM auth.user_email_state((SELECT u.id FROM auth.app_user u WHERE u.username = n)) s;
  RESET ROLE;
END $f$;

-- 326. 帳號的 email：沒填要先填；後端不能直接寫；格式不對擋；填了就不用先填（待確認）；一分鐘內不能再寄
DO $$
DECLARE g0 boolean; e_ins text; e_upd text; e_fmt text; e_req text; st record; e_again text;
BEGIN
  IF NOT pg_temp.mail_ready() THEN
    INSERT INTO t_result VALUES (326, '帳號的 email', NULL, '0125 還沒套用');
    RETURN;
  END IF;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES
    ('smoke-em-a', '冒煙信甲', false), ('smoke-em-b', '冒煙信乙', false);
  SELECT s.must_set INTO g0 FROM pg_temp.em_state('smoke-em-a') s;
  e_ins := pg_temp.app($q$INSERT INTO auth.app_user (username, display_name, email) VALUES ('smoke-em-x', '冒煙直接寫', 'x@smoke.test')$q$, 'smoke-split-s');
  e_upd := pg_temp.app($q$UPDATE auth.app_user SET email = 'x@smoke.test' WHERE username = 'smoke-em-a'$q$, 'smoke-split-s');
  e_fmt := pg_temp.em_req('smoke-em-a', 'not-an-email', 'smoke-em-fmt');
  e_req := pg_temp.em_req('smoke-em-a', ' Smoke-EM-A@Smoke.Test ', 'smoke-em-tok-a');
  SELECT * INTO st FROM pg_temp.em_state('smoke-em-a');
  e_again := pg_temp.em_req('smoke-em-a', 'other@smoke.test', 'smoke-em-tok-a2');
  INSERT INTO t_result VALUES (326, '帳號的 email：沒填要先填；後端不能直接寫；格式擋；填了就不用先填；一分鐘內不再寄',
    COALESCE(g0 AND e_ins LIKE '%確認信才能設定%' AND e_upd LIKE '%確認信才能設定%' AND e_fmt LIKE '%有效的 email%' AND e_req IS NULL
             AND st.email IS NULL AND st.pending = 'smoke-em-a@smoke.test' AND NOT st.must_set AND e_again LIKE '%過一分鐘%', false),
    format('沒填時要先填 %s；直接新增「%s」、直接改「%s」；格式「%s」；填「%s」→ 確認過 %s、待確認 %s、要先填 %s；再寄「%s」',
           g0, COALESCE(left(e_ins, 14), '（沒擋）'), COALESCE(left(e_upd, 14), '（沒擋）'), COALESCE(left(e_fmt, 12), '（沒擋）'),
           COALESCE(e_req, '成功'), COALESCE(st.email, '（無）'), COALESCE(st.pending, '（無）'), st.must_set, COALESCE(left(e_again, 12), '（沒擋）')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (326, '帳號的 email', false, SQLERRM);
END $$;

-- 327. 確認連結：點了 email 才生效；只能用一次、過期不能用；別的帳號不能用同一個 email；異動紀錄記本人
DO $$
DECLARE v1 text; st record; v2 text; e_dup text; e_b text; v3 text; who text;
BEGIN
  IF NOT pg_temp.mail_ready() OR NOT EXISTS (SELECT 1 FROM auth.app_user WHERE username = 'smoke-em-a') THEN
    INSERT INTO t_result VALUES (327, '確認連結', NULL, '0125 還沒套用或第 326 項沒建好帳號');
    RETURN;
  END IF;
  v1 := pg_temp.verify('smoke-em-tok-a');
  SELECT * INTO st FROM pg_temp.em_state('smoke-em-a');
  v2 := pg_temp.verify('smoke-em-tok-a');
  e_dup := pg_temp.em_req('smoke-em-b', 'SMOKE-em-a@smoke.test', 'smoke-em-tok-b0');
  e_b := pg_temp.em_req('smoke-em-b', 'smoke-em-b@smoke.test', 'smoke-em-tok-b');
  UPDATE auth.email_token SET expires_at = now() - interval '1 second' WHERE token_hash = sha256(convert_to('smoke-em-tok-b', 'UTF8'));
  v3 := pg_temp.verify('smoke-em-tok-b');
  SELECT c.changed_by INTO who FROM core.change_log c JOIN auth.app_user u ON c.row_key = jsonb_build_object('id', u.id)
  WHERE c.table_name = 'auth.app_user' AND c.op = 'U' AND u.username = 'smoke-em-a' AND c.new_row->>'email' = 'smoke-em-a@smoke.test'
  ORDER BY c.id DESC LIMIT 1;
  INSERT INTO t_result VALUES (327, '確認連結：點了才生效；只能用一次、過期不能用；別的帳號不能用同一個 email',
    COALESCE(v1 IS NULL AND st.email = 'smoke-em-a@smoke.test' AND st.pending IS NULL AND NOT st.must_set
             AND v2 LIKE '%已經失效%' AND v3 LIKE '%已經失效%' AND e_dup LIKE '%已有其他帳號使用%' AND e_b IS NULL
             AND (SELECT email FROM auth.app_user WHERE username = 'smoke-em-b') IS NULL AND who = 'smoke-em-a', false),
    format('再用一次「%s」、過期「%s」、別的帳號用同一個「%s」；第一次「%s」→ email %s、待確認 %s；乙填自己的「%s」；異動紀錄 %s',
           COALESCE(left(v2, 12), '（沒擋）'), COALESCE(left(v3, 12), '（沒擋）'), COALESCE(left(e_dup, 14), '（沒擋）'),
           COALESCE(v1, '成功'), COALESCE(st.email, '（無）'), COALESCE(st.pending, '（無）'), COALESCE(e_b, '成功'), COALESCE(who, '（沒有）')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (327, '確認連結', false, SQLERRM);
END $$;

-- 328. 申請的 email：不能用別的帳號的、不能和申請中的重複；確認前不進待核准清單、不能核准；確認後核准帳號帶這個 email；拒絕回傳 email
DO $$
DECLARE e_taken text; e5 text; n_before int; e_appr0 text; pend record; v5 text; n_after int; e_appr text; uem text;
        e6 text; e7 text; rej record; id5 bigint; id6 bigint;
BEGIN
  IF NOT pg_temp.mail_ready() OR (SELECT email FROM auth.app_user WHERE username = 'smoke-em-a') IS NULL THEN
    INSERT INTO t_result VALUES (328, '申請的 email', NULL, '0125 還沒套用或第 327 項沒確認好 email');
    RETURN;
  END IF;
  UPDATE core.app_setting SET value = 1 WHERE key = 'auth.signup_open';
  UPDATE core.app_setting SET value = (SELECT count(*) FROM auth.signup_application) + 10,
         max_value = GREATEST(max_value, (SELECT count(*) FROM auth.signup_application) + 10) WHERE key = 'auth.signup_pending_max';
  e_taken := pg_temp.apply('smoke-ap4', '冒煙申請說明', 'Smoke-EM-A@smoke.test');
  e5 := pg_temp.apply('smoke-ap5');
  SELECT id INTO id5 FROM auth.signup_application WHERE username = 'smoke-ap5';
  SET LOCAL ROLE fgis_app;
  SELECT count(*) INTO n_before FROM admin.signup_list('smoke-split-s') l WHERE l.username = 'smoke-ap5';
  RESET ROLE;
  e_appr0 := pg_temp.app(format('SELECT * FROM admin.signup_approve(%L, %s)', 'smoke-split-s', id5), 'smoke-split-s');
  v5 := pg_temp.verify('smoke-apply-smoke-ap5');
  SET LOCAL ROLE fgis_app;
  SELECT * INTO pend FROM auth.signup_pending('smoke-ap5');
  SELECT count(*) INTO n_after FROM admin.signup_list('smoke-split-s') l WHERE l.username = 'smoke-ap5' AND l.email = 'smoke-ap5@smoke.test';
  RESET ROLE;
  e_appr := pg_temp.app(format('SELECT * FROM admin.signup_approve(%L, %s)', 'smoke-split-s', id5), 'smoke-split-s');
  SELECT email INTO uem FROM auth.app_user WHERE username = 'smoke-ap5';
  e6 := pg_temp.apply('smoke-ap6', '冒煙申請說明', 'smoke-dup@smoke.test');
  e7 := pg_temp.apply('smoke-ap7', '冒煙申請說明', 'smoke-dup@smoke.test');
  SELECT id INTO id6 FROM auth.signup_application WHERE username = 'smoke-ap6';
  SET LOCAL ROLE fgis_app;
  SELECT * INTO rej FROM admin.signup_reject('smoke-split-s', id6);
  RESET ROLE;
  INSERT INTO t_result VALUES (328, '申請的 email：別的帳號的、申請中的擋；確認前不列、不能核准；核准帶 email',
    COALESCE(e_taken LIKE '%已有帳號使用%' AND e5 IS NULL AND n_before = 0 AND e_appr0 LIKE '%還沒確認%' AND v5 IS NULL
             AND pend.verified AND n_after = 1 AND e_appr IS NULL AND uem = 'smoke-ap5@smoke.test'
             AND e6 IS NULL AND e7 LIKE '%有人申請中%' AND rej.username = 'smoke-ap6' AND rej.email IS NULL
             AND NOT EXISTS (SELECT 1 FROM auth.signup_application WHERE username IN ('smoke-ap4', 'smoke-ap6', 'smoke-ap7')), false),
    format('用別的帳號的「%s」、確認前列出 %s 件、核准「%s」；確認「%s」後列出 %s 件、核准「%s」（email %s）；申請中重複「%s」；拒絕沒確認的回傳 email %s',
           COALESCE(left(e_taken, 12), '（沒擋）'), n_before, COALESCE(left(e_appr0, 14), '成功'), COALESCE(v5, '成功'), n_after,
           COALESCE(e_appr, '成功'), COALESCE(uem, '（無）'), COALESCE(left(e7, 14), '（沒擋）'), COALESCE(rej.email, '（無）')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (328, '申請的 email', false, SQLERRM);
END $$;

-- 329. 忘記密碼：只有 email 確認過的帳號建得出連結、5 分鐘內不再寄；換密碼後全部裝置登出；連結只能用一次、過期不能用
DO $$
DECLARE uid bigint; n_none int; n_unconf int; r1 record; n_again int; chk text; c1 text; pw text; n_sess int; c2 text;
        n_exp int; c3 text;
BEGIN
  IF NOT pg_temp.mail_ready() OR (SELECT email FROM auth.app_user WHERE username = 'smoke-em-a') IS NULL THEN
    INSERT INTO t_result VALUES (329, '忘記密碼', NULL, '0125 還沒套用或第 327 項沒確認好 email');
    RETURN;
  END IF;
  SELECT id INTO uid FROM auth.app_user WHERE username = 'smoke-em-a';
  INSERT INTO auth.session (token_hash, user_id, expires_at) VALUES (sha256(convert_to('smoke-em-sess', 'UTF8')), uid, now() + interval '1 hour');
  SET LOCAL ROLE fgis_app;
  SELECT count(*) INTO n_none FROM auth.reset_request('smoke-nobody-xyz', sha256(convert_to('smoke-rs-0', 'UTF8')));
  SELECT count(*) INTO n_unconf FROM auth.reset_request('smoke-em-b', sha256(convert_to('smoke-rs-b', 'UTF8')));
  SELECT * INTO r1 FROM auth.reset_request(' SMOKE-em-a@smoke.test ', sha256(convert_to('smoke-rs-1', 'UTF8')));
  SELECT count(*) INTO n_again FROM auth.reset_request('smoke-em-a', sha256(convert_to('smoke-rs-2', 'UTF8')));
  SELECT c.username INTO chk FROM auth.reset_check(sha256(convert_to('smoke-rs-1', 'UTF8'))) c;
  RESET ROLE;
  c1 := pg_temp.app(format($q$SELECT auth.reset_confirm(%L::bytea, '$argon2id$smoke-reset')$q$, sha256(convert_to('smoke-rs-1', 'UTF8'))), '');
  SELECT password_hash INTO pw FROM auth.password_credential WHERE user_id = uid;
  SELECT count(*) INTO n_sess FROM auth.session WHERE user_id = uid;
  c2 := pg_temp.app(format($q$SELECT auth.reset_confirm(%L::bytea, '$argon2id$smoke-again')$q$, sha256(convert_to('smoke-rs-1', 'UTF8'))), '');
  INSERT INTO auth.email_token (purpose, token_hash, user_id, created_at, expires_at)
  VALUES ('reset', sha256(convert_to('smoke-rs-old', 'UTF8')), uid, now() - interval '2 hours', now() - interval '1 hour');
  SELECT count(*) INTO n_exp FROM auth.reset_check(sha256(convert_to('smoke-rs-old', 'UTF8')));
  c3 := pg_temp.app(format($q$SELECT auth.reset_confirm(%L::bytea, '$argon2id$smoke-old')$q$, sha256(convert_to('smoke-rs-old', 'UTF8'))), '');
  INSERT INTO t_result VALUES (329, '忘記密碼：確認過 email 才有連結、5 分鐘不再寄；換密碼後全部登出；只能用一次、過期不能用',
    COALESCE(n_none = 0 AND n_unconf = 0 AND r1.username = 'smoke-em-a' AND r1.email = 'smoke-em-a@smoke.test' AND n_again = 0
             AND chk = 'smoke-em-a' AND c1 IS NULL AND pw = '$argon2id$smoke-reset' AND n_sess = 0
             AND c2 LIKE '%已經失效%' AND n_exp = 0 AND c3 LIKE '%已經失效%', false),
    format('換密碼後剩 session %s、再用一次「%s」、過期（查得到 %s）「%s」；沒這個人 %s、沒確認 email %s、用 email 找到 %s、5 分鐘內再要 %s；查連結 %s；換密碼「%s」（%s）',
           n_sess, COALESCE(left(c2, 12), '（沒擋）'), n_exp, COALESCE(left(c3, 12), '（沒擋）'), n_none, n_unconf,
           COALESCE(r1.username, '（沒有）'), n_again, COALESCE(chk, '（沒有）'), COALESCE(c1, '成功'), COALESCE(pw, '（無）')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (329, '忘記密碼', false, SQLERRM);
END $$;

-- 330. 通知寄給誰：只有系統管理者（admin_r）、使用中、email 確認過的
DO $$
DECLARE got text; u bigint;
BEGIN
  IF NOT pg_temp.mail_ready() THEN
    INSERT INTO t_result VALUES (330, '通知的收件人', NULL, '0125 還沒套用');
    RETURN;
  END IF;
  UPDATE auth.app_user SET email = 'smoke-split-s@smoke.test' WHERE username = 'smoke-split-s';
  UPDATE auth.app_user SET email = 'smoke-split-e@smoke.test' WHERE username = 'smoke-split-e';
  INSERT INTO auth.app_user (username, display_name, must_change_password, email, status)
  VALUES ('smoke-em-off', '冒煙停用的系統管理者', false, 'smoke-em-off@smoke.test', 'disabled') RETURNING id INTO u;
  INSERT INTO auth.user_group_member (user_id, group_id) SELECT u, id FROM auth.user_group WHERE code = 'sysadmin';
  SET LOCAL ROLE fgis_app;
  SELECT string_agg(r.username, ',' ORDER BY r.username) INTO got FROM auth.notify_recipients() r WHERE r.username LIKE 'smoke-%';
  RESET ROLE;
  INSERT INTO t_result VALUES (330, '通知的收件人：只有使用中、email 確認過的系統管理者',
    COALESCE(got = 'smoke-split-s', false), format('冒煙帳號裡的收件人：%s（應只有 smoke-split-s）', COALESCE(got, '（沒有）')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (330, '通知的收件人', false, SQLERRM);
END $$;

-- 331. 後端讀不到連結表、寄信紀錄表（只能經函式）；寄信紀錄只有進階管理者看得到；清除：沒確認的申請 24 小時、連結 30 天、紀錄 90 天
DO $$
DECLARE e_tok text; e_log text; e_add text; e_list_e text; n_seen int; r record; left_old int; left_new int;
BEGIN
  IF NOT pg_temp.mail_ready() THEN
    INSERT INTO t_result VALUES (331, '寄信的表與清除', NULL, '0125 還沒套用');
    RETURN;
  END IF;
  e_tok := pg_temp.app('SELECT count(*) FROM auth.email_token', 'smoke-split-s');
  e_log := pg_temp.app('SELECT count(*) FROM auth.mail_log', 'smoke-split-s');
  e_add := pg_temp.app($q$SELECT auth.mail_log_add('test', 0, false, '冒煙寄信失敗')$q$, 'smoke-split-s');
  e_list_e := pg_temp.app($q$SELECT * FROM admin.mail_log('smoke-split-e', 10)$q$, 'smoke-split-e');
  SET LOCAL ROLE fgis_app;
  SELECT count(*) INTO n_seen FROM admin.mail_log('smoke-split-s', 200) l WHERE l.error = '冒煙寄信失敗';
  RESET ROLE;
  INSERT INTO auth.signup_application (username, display_name, note, password_hash, email, applied_at) VALUES
    ('smoke-ap8', '冒煙沒確認舊', '冒煙', 'x', 'smoke-ap8@smoke.test', now() - interval '25 hours'),
    ('smoke-ap9', '冒煙沒確認新', '冒煙', 'x', 'smoke-ap9@smoke.test', now() - interval '23 hours');
  INSERT INTO auth.email_token (purpose, token_hash, user_id, created_at, expires_at, used_at)
  SELECT 'reset', sha256(convert_to('smoke-purge-old', 'UTF8')), id, now() - interval '40 days', now() - interval '40 days', now() - interval '31 days'
  FROM auth.app_user WHERE username = 'smoke-em-b';
  INSERT INTO auth.email_token (purpose, token_hash, user_id, created_at, expires_at)
  SELECT 'reset', sha256(convert_to('smoke-purge-new', 'UTF8')), id, now() - interval '20 days', now() - interval '20 days'
  FROM auth.app_user WHERE username = 'smoke-em-b';
  INSERT INTO auth.mail_log (kind, ok, sent_at, error) VALUES ('test', true, now() - interval '91 days', '冒煙舊紀錄'), ('test', true, now() - interval '89 days', '冒煙新紀錄');
  SET LOCAL ROLE fgis_app;
  SELECT * INTO r FROM auth.mail_purge();
  RESET ROLE;
  left_old := (SELECT count(*) FROM auth.signup_application WHERE username = 'smoke-ap8')
            + (SELECT count(*) FROM auth.email_token WHERE token_hash = sha256(convert_to('smoke-purge-old', 'UTF8')))
            + (SELECT count(*) FROM auth.mail_log WHERE error = '冒煙舊紀錄');
  left_new := (SELECT count(*) FROM auth.signup_application WHERE username = 'smoke-ap9')
            + (SELECT count(*) FROM auth.email_token WHERE token_hash = sha256(convert_to('smoke-purge-new', 'UTF8')))
            + (SELECT count(*) FROM auth.mail_log WHERE error = '冒煙新紀錄');
  INSERT INTO t_result VALUES (331, '後端讀不到連結與寄信紀錄表；紀錄只有進階管理者看得到；清除沒確認的申請、舊連結、舊紀錄',
    COALESCE(e_tok LIKE '%permission denied%' AND e_log LIKE '%permission denied%' AND e_add IS NULL AND e_list_e LIKE '%進階管理者%'
             AND n_seen = 1 AND left_old = 0 AND left_new = 3, false),
    format('直接讀連結表「%s」、紀錄表「%s」；記一筆「%s」、編輯者看「%s」、系統管理者看到 %s 筆；清除後舊的剩 %s、新的剩 %s（應 0、3）',
           COALESCE(left(e_tok, 20), '（讀得到）'), COALESCE(left(e_log, 20), '（讀得到）'), COALESCE(e_add, '成功'),
           COALESCE(left(e_list_e, 14), '（沒擋）'), n_seen, left_old, left_new));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (331, '寄信的表與清除', false, SQLERRM);
END $$;

-- 332. 搜尋的重要優先擴充到建物與線（0127，決策紀錄第 12 條補充）：同一級、名稱一樣長的兩棟建物與兩條道路，
--      後建的（編號大的）加進重要地標。同級同長度依編號，先建的排前面；重要的要排前面（故意讓答案不是「第一筆」）。
--      道路靠 0127（改壞開關 search_line_featured_off）。建物是回歸檢查，沒有專屬開關：重要建物的代表點在 pub.landmark_point（0056），
--      搜尋從地標那一支找到它，排序第一層的級數用的是重要地標提前的出現級（這裡設 15），一般建物較晚，所以排在前面；
--      2026-11-30 試跑：把建物那一支、地標點那一支的「重要」各改成 false，建物都照樣排前面（地標點那一支改壞時變紅的是第 271 項）。說明裡印出它被歸成哪一種
DO $$
DECLARE b1 bigint; b2 bigint; r1 bigint; r2 bigint; g bigint;
        pb1 bigint; pb2 bigint; pr1 bigint; pr2 bigint; fb boolean; fr boolean; kb2 text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_proc WHERE oid = 'api.search_features(text, double precision, double precision, integer)'::regprocedure
                 AND prosrc LIKE '%fl.feature_id = wa.id%') THEN   -- 看水系面那一段：兩個改壞開關都不動它
    INSERT INTO t_result VALUES (332, '搜尋的重要優先擴充到建物與線', NULL, '0127 還沒套用');
    RETURN;
  END IF;
  PERFORM set_config('fgis.source', 'test:smoke', true);
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_GeomFromText('POLYGON((217400 2669600,217430 2669600,217430 2669630,217400 2669630,217400 2669600))', 3826)), 'tc_bld') RETURNING id INTO g;
  INSERT INTO core.feature (name) VALUES ('冒煙重要甲樓') RETURNING id INTO b1;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (b1, 'STR.BLD', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (b1, g, 'footprint');
  INSERT INTO core.geom (geom, method_code)
  VALUES (pg_temp.w(ST_GeomFromText('POLYGON((217450 2669600,217480 2669600,217480 2669630,217450 2669630,217450 2669600))', 3826)), 'tc_bld') RETURNING id INTO g;
  INSERT INTO core.feature (name) VALUES ('冒煙重要乙樓') RETURNING id INTO b2;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (b2, 'STR.BLD', true);
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (b2, g, 'footprint');
  r1 := pg_temp.jx_road('冒煙重要甲路', 'TRN.9420600.LV3', 'LINESTRING(165000 2462000, 165500 2462000)', pg_temp.box(165000, 2461990, 165500, 2462010));
  r2 := pg_temp.jx_road('冒煙重要乙路', 'TRN.9420600.LV3', 'LINESTRING(165000 2462200, 165500 2462200)', pg_temp.box(165000, 2462190, 165500, 2462210));
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  INSERT INTO core.featured_landmark (feature_id, min_zoom, reason) VALUES (b2, 15, '冒煙測試：重要建物'), (r2, 12, '冒煙測試：重要道路');

  SELECT max(s.n) FILTER (WHERE s.id = b1), max(s.n) FILTER (WHERE s.id = b2),
         max(s.n) FILTER (WHERE s.id = r1), max(s.n) FILTER (WHERE s.id = r2), max(s.kind || '/' || s.layer) FILTER (WHERE s.id = b2)
  INTO pb1, pb2, pr1, pr2, kb2
  FROM api.search_features('冒煙重要', NULL, NULL, 20) WITH ORDINALITY s(kind, id, name, matched_name, match, type_code, type_name, town_name, village_name,
       lon, lat, min_zoom, label_min_zoom, layer, query_id, geom_id, min_lon, min_lat, max_lon, max_lat, n);
  fb := COALESCE(pb1 IS NOT NULL AND pb2 IS NOT NULL AND pb2 < pb1, false);
  fr := COALESCE(pr1 IS NOT NULL AND pr2 IS NOT NULL AND pr2 < pr1, false);
  INSERT INTO t_result VALUES (332, '搜尋的重要優先擴充到建物與線：同一級裡重要的建物、道路排在前面',
    fb AND fr,
    format('建物：重要的第 %s 筆（%s）、一般的第 %s 筆；道路：重要的第 %s 筆、一般的第 %s 筆（重要的都要在前面）',
           COALESCE(pb2::text, '沒找到'), kb2, COALESCE(pb1::text, '沒找到'), COALESCE(pr2::text, '沒找到'), COALESCE(pr1::text, '沒找到')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (332, '搜尋的重要優先擴充到建物與線', false, SQLERRM);
END $$;

-- 333. 地圖上的資料來源標示（0128，決策紀錄第 47 條決定二第 2 點）：依圖徵的幾何來源與外部識別碼的來源算出每個圖磚來源用到哪些資料來源。
--      兩條測試道路：甲的幾何來源是測試來源 ZZA；乙自己畫的（幾何沒有來源）但帶 ZZB 的外部識別碼（例如改過形狀的 OSM 圖徵）。
--      ZZC 沒有人用，不列；ZZD 只有「規劃」（不可見）的道路在用，也不列（資料換掉後不再標）。
--      另查真實資料：用到的來源都有地圖文字與提供機關、政府資料有年份（顯名聲明要）
DO $$
DECLARE r1 bigint; r2 bigint; r3 bigint; g bigint; r jsonb; ga text; gb text; gc boolean; gd boolean; bad text;
BEGIN
  IF to_regprocedure('api.map_attribution()') IS NULL THEN
    INSERT INTO t_result VALUES (333, '地圖上的資料來源標示', NULL, '0128 還沒套用');
    RETURN;
  END IF;
  PERFORM set_config('fgis.source', 'test:smoke', true);
  PERFORM set_config('fgis.user', 'smoke.editor', true);
  INSERT INTO core.data_source (code, title, provider, provider_en, pub_year, license_kind, map_label, map_label_en) VALUES
    ('ZZA', '冒煙來源甲', '冒煙機關甲', 'Smoke A', 2026, 'OGDL-Taiwan-1.0', '冒煙機關甲', 'Smoke A'),
    ('ZZB', '冒煙來源乙', '冒煙貢獻者', 'Smoke B', 2026, 'ODbL-1.0', '© 冒煙', '© Smoke'),
    ('ZZC', '冒煙來源丙', '冒煙機關丙', 'Smoke C', 2026, 'OGDL-Taiwan-1.0', '冒煙機關丙', 'Smoke C'),
    ('ZZD', '冒煙來源丁', '冒煙機關丁', 'Smoke D', 2026, 'OGDL-Taiwan-1.0', '冒煙機關丁', 'Smoke D');
  r1 := pg_temp.jx_road('冒煙來源甲路', 'TRN.9420600.LV3', 'LINESTRING(165000 2462400, 165500 2462400)', pg_temp.box(165000, 2462390, 165500, 2462410));
  r2 := pg_temp.jx_road('冒煙來源乙路', 'TRN.9420600.LV3', 'LINESTRING(165000 2462600, 165500 2462600)', pg_temp.box(165000, 2462590, 165500, 2462610));
  UPDATE core.geom SET source_code = 'ZZA' WHERE id IN (SELECT geom_id FROM core.feature_geom WHERE feature_id = r1);
  INSERT INTO core.external_id (scheme, external_id, source_code, feature_id) VALUES ('SMOKE', 'zzb-1', 'ZZB', r2);
  INSERT INTO core.feature (name, status) VALUES ('冒煙來源丁路', 'planned') RETURNING id INTO r3;
  INSERT INTO core.feature_class (feature_id, type_code, is_primary) VALUES (r3, 'TRN.9420600.LV3', true);
  INSERT INTO core.geom (geom, method_code, source_code) VALUES (pg_temp.w(ST_GeomFromText('LINESTRING(165000 2462800, 165500 2462800)', 3826)), 'osm', 'ZZD') RETURNING id INTO g;
  INSERT INTO core.feature_geom (feature_id, geom_id, role) VALUES (r3, g, 'centerline');
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;

  r := api.map_attribution();
  SELECT string_agg(k, ',' ORDER BY k) INTO ga FROM jsonb_each(r -> 'layers') e(k, v) WHERE v ? 'ZZA';
  SELECT string_agg(k, ',' ORDER BY k) INTO gb FROM jsonb_each(r -> 'layers') e(k, v) WHERE v ? 'ZZB';
  gc := EXISTS (SELECT 1 FROM jsonb_array_elements(r -> 'sources') x WHERE x ->> 'code' = 'ZZC')
        OR EXISTS (SELECT 1 FROM jsonb_each(r -> 'layers') e(k, v) WHERE v ? 'ZZC');
  gd := EXISTS (SELECT 1 FROM jsonb_each(r -> 'layers') e(k, v) WHERE v ? 'ZZD');
  SELECT string_agg(x ->> 'code', '、') INTO bad FROM jsonb_array_elements(r -> 'sources') x
  WHERE x ->> 'code' NOT LIKE 'ZZ_' AND (x ->> 'label' IS NULL OR x ->> 'labelEn' IS NULL OR x ->> 'provider' IS NULL
        OR (x ->> 'license' = 'OGDL-Taiwan-1.0' AND x ->> 'year' IS NULL));
  INSERT INTO t_result VALUES (333, '地圖上的資料來源標示：依幾何與外部識別碼的來源列出，沒用到的不列',
    COALESCE(ga LIKE '%tile_transport_line%' AND gb LIKE '%tile_transport_line%' AND NOT gc AND NOT gd AND bad IS NULL
             AND EXISTS (SELECT 1 FROM jsonb_array_elements(r -> 'sources') x WHERE x ->> 'code' = 'ZZA' AND x ->> 'label' = '冒煙機關甲'), false),
    format('幾何來源 ZZA 在：%s；外部識別碼 ZZB 在：%s；沒用到的 ZZC 有列：%s；只有規劃中道路的 ZZD 有列：%s；真實資料缺欄位的來源：%s；用到的來源共 %s 個',
           COALESCE(ga, '沒有'), COALESCE(gb, '沒有'), gc, gd, COALESCE(bad, '無'), jsonb_array_length(r -> 'sources')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (333, '地圖上的資料來源標示', false, SQLERRM);
END $$;

-- 334. 地圖的起始位置是系統參數（0129）：預設臺灣全島、api.map_home() 回傳三個值；改它不讓預先做好的圖磚全部重做
DO $$
DECLARE h jsonb; a1 boolean;
BEGIN
  IF to_regprocedure('api.map_home()') IS NULL THEN
    INSERT INTO t_result VALUES (334, '起始位置的系統參數', NULL, '0129 還沒套用');
    RETURN;
  END IF;
  h := api.map_home();
  UPDATE tile.state SET all_requested_at = NULL;
  UPDATE core.app_setting SET value = value + 1 WHERE key = 'view.home_zoom';
  SELECT bool_or(all_requested_at IS NOT NULL) INTO a1 FROM tile.state;
  INSERT INTO t_result VALUES (334, '起始位置的系統參數：回傳經緯度與縮放；改它不重做圖磚',
    COALESCE((h ->> 'lon')::numeric BETWEEN 119 AND 123 AND (h ->> 'lat')::numeric BETWEEN 21 AND 26
             AND (h ->> 'zoom')::numeric BETWEEN 2 AND 18 AND NOT a1, false),
    format('api.map_home()＝%s；改 view.home_zoom 後要求重做 %s（應 false）', h, a1));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (334, '起始位置的系統參數', false, SQLERRM);
END $$;

-- 335. 平面運算的當地投影（0130）：臺灣（含金門、馬祖）3826，其他地方所在的 UTM 帶；不論輸入是 3826 還是 4326
DO $$
DECLARE r text;
BEGIN
  IF to_regprocedure('core.local_srid(geometry)') IS NULL THEN
    INSERT INTO t_result VALUES (335, '當地投影', NULL, '0130 還沒套用'); RETURN;
  END IF;
  SELECT string_agg(format('%s=%s', n, core.local_srid(g)), '、' ORDER BY n) INTO r FROM (VALUES
    ('1台中', ST_SetSRID(ST_MakePoint(120.6869, 24.1373), 4326)),
    ('2台中3826', ST_SetSRID(ST_MakePoint(217000, 2670000), 3826)),
    ('3金門', ST_SetSRID(ST_MakePoint(118.32, 24.44), 4326)),
    ('4東京', ST_SetSRID(ST_MakePoint(139.69, 35.69), 4326)),
    ('5倫敦', ST_SetSRID(ST_MakePoint(-0.12, 51.5), 4326)),
    ('6雪梨', ST_SetSRID(ST_MakePoint(151.2, -33.87), 4326))) v(n, g);
  INSERT INTO t_result VALUES (335, '當地投影：臺灣 3826、其他地方 UTM 帶',
    r = '1台中=3826、2台中3826=3826、3金門=3826、4東京=32654、5倫敦=32630、6雪梨=32756', r);
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (335, '當地投影', false, SQLERRM);
END $$;

-- 336. 量測走 geography、往返精度（0130；決策紀錄第 1 條 2026-12-02 精度實測）：
--      台中 20×15 m 的面（3826 畫）geography 面積 300.052、周長 70.006；同一個面轉 4326 量一樣；
--      3826 → 4326 → 3826 往返，1,000 個點最大誤差小於 0.01 mm；經緯度小數 8 位寫出再讀回，誤差小於 1 cm
DO $$
DECLARE g3 geometry; g4 geometry; a3 float8; a4 float8; p3 float8; rt float8; r8 float8;
BEGIN
  IF to_regprocedure('core.area_m(geometry)') IS NULL THEN
    INSERT INTO t_result VALUES (336, '量測與往返精度', NULL, '0130 還沒套用'); RETURN;
  END IF;
  g3 := ST_MakeEnvelope(217000, 2670000, 217020, 2670015, 3826);
  g4 := ST_Transform(g3, 4326);
  a3 := core.area_m(g3); a4 := core.area_m(g4); p3 := core.perim_m(g3);
  SELECT max(ST_Distance(p, ST_Transform(ST_Transform(p, 4326), 3826))),
         max(ST_Distance(p, ST_Transform(ST_GeomFromText(ST_AsText(ST_Transform(p, 4326), 8), 4326), 3826)))
    INTO rt, r8
  FROM (SELECT ST_SetSRID(ST_MakePoint(160000 + random() * 200000, 2420000 + random() * 380000), 3826) p
        FROM generate_series(1, 1000)) s;
  INSERT INTO t_result VALUES (336, '量測走 geography；往返精度在公分內',
    abs(a3 - 300.052) < 0.01 AND abs(a4 - a3) < 1e-6 AND abs(p3 - 70.006) < 0.002
      AND abs(core.len_m(ST_Boundary(g3)) - p3) < 1e-6 AND rt < 1e-5 AND r8 < 0.01,
    format('面積 %s／%s（應 300.052）、周長 %s（應 70.006）、往返最大 %s m、小數 8 位最大 %s m',
           round(a3::numeric, 4), round(a4::numeric, 4), round(p3::numeric, 4), rt, round(r8::numeric, 5)));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (336, '量測與往返精度', false, SQLERRM);
END $$;

-- 337. 帳號的當地坐標系統（0130）：NULL、3826、3828、UTM 各帶可以；4326、3857、UTM 以外的代碼擋下
DO $$
DECLARE u bigint; okv int := 0; bad int := 0; v int;
BEGIN
  IF to_regprocedure('core.local_crs_ok(integer)') IS NULL THEN
    INSERT INTO t_result VALUES (337, '帳號的當地坐標系統', NULL, '0130 還沒套用'); RETURN;
  END IF;
  SELECT id INTO u FROM auth.app_user ORDER BY id LIMIT 1;
  IF u IS NULL THEN
    INSERT INTO t_result VALUES (337, '帳號的當地坐標系統', NULL, '沒有帳號'); RETURN;
  END IF;
  FOREACH v IN ARRAY ARRAY[3826, 3828, 32651, 32760] LOOP
    BEGIN UPDATE auth.app_user SET local_srid = v WHERE id = u; okv := okv + 1;
    EXCEPTION WHEN check_violation THEN NULL; END;
  END LOOP;
  UPDATE auth.app_user SET local_srid = NULL WHERE id = u;
  FOREACH v IN ARRAY ARRAY[4326, 3857, 32661, 32600] LOOP
    BEGIN UPDATE auth.app_user SET local_srid = v WHERE id = u;
    EXCEPTION WHEN check_violation THEN bad := bad + 1; END;
  END LOOP;
  INSERT INTO t_result VALUES (337, '帳號的當地坐標系統：只收 3826、3828、UTM 各帶',
    okv = 4 AND bad = 4, format('可以的 %s／4、擋下的 %s／4', okv, bad));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (337, '帳號的當地坐標系統', false, SQLERRM);
END $$;

-- 338. 儲存坐標系是 4326（0131）：core、ref、pub、admin、edit 的幾何欄位全是 4326（edit.feature 的 new_geom 不定）；
--      寫入前換成 4326：3826 的轉換、4326 的逐位元不變、沒有 SRID 的擋下；轉換時修過的形狀，差異任何一處都不到 5 mm 寬
DO $$
DECLARE other text; p geometry := ST_SetSRID(ST_MakePoint(120.6869123456, 24.1373123456), 4326); same boolean; conv boolean; e text := '沒有擋'; n_log int; n_wide int;
BEGIN
  IF to_regprocedure('edit.to_store(geometry)') IS NULL THEN
    INSERT INTO t_result VALUES (338, '儲存坐標系是 4326', NULL, '0131 還沒套用'); RETURN;
  END IF;
  SELECT string_agg(format('%s.%s.%s=%s', f_table_schema, f_table_name, f_geometry_column, srid), '、') INTO other FROM geometry_columns
  WHERE f_table_schema IN ('core', 'ref', 'pub', 'admin', 'edit') AND srid <> 4326 AND NOT (srid = 0 AND f_table_schema = 'edit');
  same := ST_AsBinary(edit.to_store(p)) = ST_AsBinary(p);
  conv := ST_SRID(edit.to_store(pg_temp.m(p))) = 4326 AND core.dist_m(edit.to_store(pg_temp.m(p)), p) < 0.0001;
  BEGIN PERFORM edit.to_store(ST_SetSRID(p, 0)); EXCEPTION WHEN OTHERS THEN e := SQLERRM; END;
  SELECT count(*) FILTER (WHERE repaired), count(*) FILTER (WHERE repaired AND wide IS DISTINCT FROM false) INTO n_log, n_wide FROM core.crs_convert_log;
  INSERT INTO t_result VALUES (338, '儲存坐標系是 4326：幾何欄位、寫入前的轉換、沒有坐標系統的擋下、修過的形狀差異不到 5 mm 寬',
    COALESCE(other IS NULL AND same AND conv AND e LIKE '%沒有坐標系統%' AND n_wide = 0, false),
    format('不是 4326 的：%s；4326 不變 %s、3826 轉換 %s；沒有 SRID「%s」；修過 %s 筆、超過 5 mm 寬 %s 筆', COALESCE(other, '無'), same, conv, e, n_log, n_wide));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (338, '儲存坐標系是 4326', false, SQLERRM);
END $$;

-- 339. 容許距離以公尺計、臺灣以外也對（0131）：在奧斯陸附近（北緯 60 度，經度 1 度只有約 55.8 km）
--      東西相距 0.5 m 的兩點：0.6 m 內算、0.4 m 內不算；外框往外擴 100 m 要包住四面八方 100 m 的點、不到 103 m；
--      依遠近排序：東邊 55.8 m 的比北邊 78 m 的近（直接比度數會排反）；跨 180 度的取短的那一邊
DO $$
DECLARE c geometry := ST_SetSRID(ST_MakePoint(10.75, 60), 4326); b geometry; w1 boolean; w2 boolean; h float8; bx geometry; inside int; tight boolean; ord boolean; wrap boolean;
BEGIN
  IF to_regprocedure('core.dwithin_m(geometry, geometry, double precision)') IS NULL THEN
    INSERT INTO t_result VALUES (339, '臺灣以外的容許距離', NULL, '0131 還沒套用'); RETURN;
  END IF;
  b := ST_Project(c::geography, 0.5, radians(90))::geometry;
  w1 := core.dwithin_m(c, b, 0.6); w2 := core.dwithin_m(c, b, 0.4); h := core.hausdorff_m(c, b);
  bx := core.expand_m(c, 100);
  SELECT count(*) INTO inside FROM generate_series(0, 350, 10) az WHERE bx && ST_Project(c::geography, 100, radians(az))::geometry;
  tight := NOT bx && ST_Project(c::geography, 103, radians(90))::geometry AND NOT bx && ST_Project(c::geography, 103, 0)::geometry;
  ord := core.near_key(ST_Translate(c, 0.001, 0), c) < core.near_key(ST_Translate(c, 0, 0.0007), c);
  wrap := core.near_key(ST_SetSRID(ST_MakePoint(-179.999, 0), 4326), ST_SetSRID(ST_MakePoint(179.999, 0), 4326)) < 0.00001;
  INSERT INTO t_result VALUES (339, '容許距離、外擴、遠近排序在高緯度與跨 180 度也對',
    COALESCE(w1 AND NOT w2 AND abs(h - 0.5) < 0.001 AND inside = 36 AND tight AND ord AND wrap, false),
    format('0.6 m 內 %s、0.4 m 內 %s、距離 %s；外框包住 %s／36、不過大 %s；東 56 m 排在北 78 m 前 %s；跨 180 度 %s', w1, w2, round(h::numeric, 5), inside, tight, ord, wrap));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (339, '臺灣以外的容許距離', false, SQLERRM);
END $$;

-- 340. 圖磚的查詢範圍（0131）：全世界都有、包住圖磚加 64/4096 的緩衝（和 ST_AsMVTGeom 裁切的緩衝相同）、不會過大；z0 是整個世界；不存在的圖磚是 NULL
DO $$
DECLARE n int := 0; ok_n int := 0; t record; bx geometry; env geometry; pad float8; o0 boolean; on_ boolean; msg text := '';
BEGIN
  IF to_regprocedure('edit.to_store(geometry)') IS NULL THEN
    INSERT INTO t_result VALUES (340, '圖磚的查詢範圍', NULL, '0131 還沒套用'); RETURN;
  END IF;
  FOR t IN SELECT * FROM (VALUES ('臺中', 15, 27370, 14114), ('奧斯陸', 14, 8681, 4760), ('雪梨', 12, 3768, 2457), ('里約', 10, 388, 578)) v(nm, z, x, y) LOOP
    n := n + 1;
    bx := pub.tile_query_box(t.z, t.x, t.y);
    pad := 40075016.68557849 / 2 ^ t.z * 64 / 4096;
    env := ST_Transform(bx, 3857);
    -- 四邊各比圖磚多出一個緩衝，差不到緩衝的 1%
    IF abs(ST_XMin(env) - ST_XMin(ST_TileEnvelope(t.z, t.x, t.y)) + pad) < pad * 0.01 AND abs(ST_XMax(env) - ST_XMax(ST_TileEnvelope(t.z, t.x, t.y)) - pad) < pad * 0.01
       AND abs(ST_YMin(env) - ST_YMin(ST_TileEnvelope(t.z, t.x, t.y)) + pad) < pad * 0.01 AND abs(ST_YMax(env) - ST_YMax(ST_TileEnvelope(t.z, t.x, t.y)) - pad) < pad * 0.01
    THEN ok_n := ok_n + 1; ELSE msg := msg || t.nm || ' 不符；'; END IF;
  END LOOP;
  o0 := ST_XMin(pub.tile_query_box(0, 0, 0)) = -180 AND ST_XMax(pub.tile_query_box(0, 0, 0)) = 180 AND ST_YMax(pub.tile_query_box(0, 0, 0)) > 85;
  on_ := pub.tile_query_box(3, 8, 0) IS NULL AND pub.tile_query_box(3, 0, -1) IS NULL;
  INSERT INTO t_result VALUES (340, '圖磚的查詢範圍：全世界都有、四邊各多一個緩衝；z0 整個世界；不存在的圖磚 NULL',
    COALESCE(ok_n = n AND o0 AND on_, false), format('%s%s／%s 張符合；z0 %s、不存在的 %s', msg, ok_n, n, o0, on_));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (340, '圖磚的查詢範圍', false, SQLERRM);
END $$;

-- 341. 形狀融合的備援（0131）：自相交的 8 字形（兩個三角形各 25 m²）和蓋到它的 10×6 m 方塊，一般的融合會拋 TopologyException；
--      core.union_safe 要回有效的面、而且面積完整（聯集 80 m²；用 ST_Buffer(g, 0) 會靜靜少一塊）；正常的形狀和一般的融合相同
DO $$
DECLARE g geometry := ST_GeomFromText('GEOMETRYCOLLECTION(POLYGON((0 0,10 10,10 0,0 10,0 0)),POLYGON((2 2,12 2,12 8,2 8,2 2)))', 3826);
        plain text := '沒有報錯'; u geometry; n geometry; same boolean;
BEGIN
  IF to_regprocedure('core.union_safe(geometry)') IS NULL THEN
    INSERT INTO t_result VALUES (341, '形狀融合的備援', NULL, '0131 還沒套用'); RETURN;
  END IF;
  BEGIN PERFORM ST_UnaryUnion(g); EXCEPTION WHEN OTHERS THEN plain := SQLERRM; END;
  u := core.union_safe(g);
  n := ST_Collect(ST_MakeEnvelope(0, 0, 10, 10, 3826), ST_MakeEnvelope(10, 0, 20, 10, 3826));
  same := ST_AsBinary(core.union_safe(n)) = ST_AsBinary(ST_UnaryUnion(n));
  INSERT INTO t_result VALUES (341, '形狀融合的備援：一般的融合報錯時仍回有效、完整的面；正常的形狀不變',
    CASE WHEN plain = '沒有報錯' THEN NULL ELSE COALESCE(ST_IsValid(u) AND abs(ST_Area(u) - 80) < 0.01 AND same, false) END,
    format('一般的融合：%s；備援：有效 %s、面積 %s（應 80）；正常的形狀不變 %s', left(plain, 60), ST_IsValid(u), round(ST_Area(u)::numeric, 3), same));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (341, '形狀融合的備援', false, SQLERRM);
END $$;

-- 342. 國外加一筆，全部重做的格數不暴增（0133）：南太平洋加一個點（不能選會有資料的地方：原本用東京，線上實測留下的地標在同一點，格子沒變多就變紅）；只多它蓋到的格（每級 1～4 格），臺灣的格一格都不少
DO $$
DECLARE n0 integer; n1 integer; g bigint; own integer; lost integer; hit integer; t0 timestamptz; ms integer;
BEGIN
  IF to_regprocedure('tile.huge(geometry)') IS NULL THEN
    INSERT INTO t_result VALUES (342, '國外加一筆，全部重做的格數不暴增', NULL, '0133 還沒套用'); RETURN;
  END IF;
  DELETE FROM tile.queue;
  t0 := clock_timestamp();
  n0 := tile.enqueue_all();
  ms := (extract(epoch FROM clock_timestamp() - t0) * 1000)::int;
  CREATE TEMP TABLE t_q342 AS SELECT z, x, y FROM tile.queue;
  DELETE FROM tile.queue;
  INSERT INTO core.geom (geom, method_code) VALUES (ST_SetSRID(ST_MakePoint(-150.3, -30.2), 4326), 'osm') RETURNING id INTO g;
  DELETE FROM tile.queue;   -- 觸發器標的
  n1 := tile.enqueue_all();
  SELECT count(*), count(q.z) INTO own, hit FROM tile.cells_for(ST_SetSRID(ST_MakePoint(-150.3, -30.2), 4326)) c
  LEFT JOIN tile.queue q ON (q.z, q.x, q.y) = (c.z, c.x, c.y);
  SELECT count(*) INTO lost FROM t_q342 a WHERE NOT EXISTS (SELECT 1 FROM tile.queue q WHERE (q.z, q.x, q.y) = (a.z, a.x, a.y));
  INSERT INTO t_result VALUES (342, '國外加一筆（南太平洋）：全部重做只多它蓋到的格，原本的格都還在',
    n0 > 1000 AND own >= 7 AND hit = own AND n1 - n0 = own AND lost = 0,
    format('原本 %s 格（%s ms）、加了之後 %s 格；它蓋到 %s 格、排到 %s 格；原本的少了 %s 格', n0, ms, n1, own, hit, lost));
  DELETE FROM tile.queue;
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (342, '國外加一筆，全部重做的格數不暴增', false, SQLERRM);
END $$;

-- 343. 特大的形狀（0133）：2°×2° 的面（z17 約 60 萬格）在太平洋上，存檔時不展開它蓋到的格、改成全部重做；全部重做也不因為它排格。
--      界線附近的一般形狀（0.9°×0.9°）照舊標記
DO $$
DECLARE n0 integer; n1 integer; req timestamptz; q integer; m text;
BEGIN
  IF to_regprocedure('tile.huge(geometry)') IS NULL THEN
    INSERT INTO t_result VALUES (343, '特大的形狀', NULL, '0133 還沒套用'); RETURN;
  END IF;
  DELETE FROM tile.queue;
  UPDATE tile.state SET all_requested_at = NULL;
  n0 := tile.enqueue_all();
  DELETE FROM tile.queue;
  INSERT INTO core.geom (geom, method_code) VALUES (ST_MakeEnvelope(-150, 10, -148, 12, 4326), 'osm');
  SELECT all_requested_at INTO req FROM tile.state;
  SELECT count(*) INTO q FROM tile.queue;
  n1 := tile.enqueue_all();
  m := format('%s、%s', tile.huge(ST_MakeEnvelope(0, 0, 2, 2, 4326)), tile.huge(ST_MakeEnvelope(0, 0, 0.9, 0.9, 4326)));
  INSERT INTO t_result VALUES (343, '特大的形狀：存檔時改成全部重做、不展開格；全部重做也不排它的格',
    req IS NOT NULL AND q = 0 AND n1 = n0 AND n0 > 1000 AND m = 't、f',
    format('要求全部重做 %s、佇列 %s 格；全部重做 %s → %s 格；2 度、0.9 度見方算特大：%s', req IS NOT NULL, q, n0, n1, m));
  DELETE FROM tile.queue;
  UPDATE tile.state SET all_requested_at = NULL;
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (343, '特大的形狀', false, SQLERRM);
END $$;

-- 344. 搜尋在國外也依遠近排（0133）：同名的兩個地標在東京與倫敦，畫面在哪裡，哪裡的排前面（兩個方向都驗，不會剛好是編號順序）；
--      沒有給或給了不合理的位置時照舊查得到
DO $$
DECLARE a bigint; b bigint; first_tokyo bigint; first_london bigint; n_bad integer; n_none integer;
BEGIN
  IF to_regprocedure('tile.huge(geometry)') IS NULL THEN
    INSERT INTO t_result VALUES (344, '搜尋在國外也依遠近排', NULL, '0133 還沒套用'); RETURN;
  END IF;
  a := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙遠方商場', 'LMK.LIFE.DEPT', ST_SetSRID(ST_MakePoint(139.767, 35.681), 4326), 'anchor')$q$);
  b := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙遠方商場', 'LMK.LIFE.DEPT', ST_SetSRID(ST_MakePoint(-0.1246, 51.5007), 4326), 'anchor')$q$);
  SELECT id INTO first_tokyo FROM api.search_features('冒煙遠方商場', 139.70, 35.60, 10) LIMIT 1;
  SELECT id INTO first_london FROM api.search_features('冒煙遠方商場', -0.2, 51.4, 10) LIMIT 1;
  SELECT count(*) INTO n_bad FROM api.search_features('冒煙遠方商場', 999, 99, 10);
  SELECT count(*) INTO n_none FROM api.search_features('冒煙遠方商場', NULL, NULL, 10);
  INSERT INTO t_result VALUES (344, '搜尋在國外也依遠近排：畫面在東京時東京的排前面、在倫敦時倫敦的排前面',
    COALESCE(first_tokyo = a AND first_london = b AND n_bad = 2 AND n_none = 2, false),
    format('東京 %s、倫敦 %s；畫面在東京第一筆 %s、在倫敦第一筆 %s；位置不合理時 %s 筆、沒給時 %s 筆', a, b, first_tokyo, first_london, n_bad, n_none));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (344, '搜尋在國外也依遠近排', false, SQLERRM);
END $$;

-- 345. 圖磚來源的說明（TileJSON 的 bounds）沒有限在臺灣（0133）
DO $$
DECLARE n integer; tw integer;
BEGIN
  IF to_regprocedure('tile.huge(geometry)') IS NULL THEN
    INSERT INTO t_result VALUES (345, '圖磚來源的說明', NULL, '0133 還沒套用'); RETURN;
  END IF;
  SELECT count(*) FILTER (WHERE d.description LIKE '%"bounds":[-180,-85.0511,180,85.0511]%'), count(*) FILTER (WHERE d.description ~ '\[118') INTO n, tw
  FROM pg_proc p JOIN pg_namespace s ON s.oid = p.pronamespace AND s.nspname = 'pub'
  JOIN pg_description d ON d.objoid = p.oid AND d.classoid = 'pg_proc'::regclass WHERE p.proname LIKE 'tile\_%';
  INSERT INTO t_result VALUES (345, '圖磚來源的說明：範圍是全世界', n >= 10 AND tw = 0, format('全世界 %s 個、還限在臺灣 %s 個', n, tw));
END $$;

-- 346. 定位檔的目標坐標系統（0134）：存、讀、清單都帶 srid；沒帶是 3826；再存一次會換成新的；不認得的擋下（函式與 CHECK 都擋）
DO $$
DECLARE rec jsonb; s text := repeat('c9', 32); s2 text := repeat('d0', 32); r1 jsonb; a text; b text; c text; d text; bad jsonb; n_bad int := 0; chk boolean := false; oks text;
BEGIN
  IF to_regprocedure('core.plane_crs_ok(integer)') IS NULL THEN
    INSERT INTO t_result VALUES (346, '定位檔的目標坐標系統', NULL, '0134 還沒套用'); RETURN;
  END IF;
  INSERT INTO auth.app_user (username, display_name) VALUES ('smoke.geosrid', '冒煙定位己');
  PERFORM pg_temp.as_editor(ARRAY['smoke.geosrid']);
  PERFORM set_config('fgis.user', 'smoke.geosrid', true);
  rec := jsonb_build_object('kind', 'image', 'sha256', s, 'fileName', 'n.png', 'fileSize', 1, 'width', 10, 'height', 10, 'method', 'affine', 'points', '[]'::jsonb);
  r1 := edit.georef_put('smoke.geosrid', rec || '{"srid":32737}');
  a := concat_ws('、', r1 ->> 'srid', edit.georef_get('smoke.geosrid', 'image', s) ->> 'srid', edit.georef_list('smoke.geosrid', 'image') -> 0 ->> 'srid');
  PERFORM edit.georef_put('smoke.geosrid', rec || '{"srid":3857}');
  b := edit.georef_get('smoke.geosrid', 'image', s) ->> 'srid';
  PERFORM edit.georef_put('smoke.geosrid', rec || jsonb_build_object('sha256', s2));
  c := edit.georef_get('smoke.geosrid', 'image', s2) ->> 'srid';
  FOREACH bad IN ARRAY ARRAY['{"srid":3828}', '{"srid":4326}', '{"srid":32661}', '{"srid":null}', '{"srid":"x"}', '{"srid":999999999999}']::jsonb[] LOOP
    BEGIN
      PERFORM edit.georef_put('smoke.geosrid', rec || bad);
    EXCEPTION WHEN SQLSTATE '22023' THEN n_bad := n_bad + 1;
    END;
  END LOOP;
  BEGIN
    UPDATE core.georef_record SET srid = 3828 WHERE owner = 'smoke.geosrid' AND sha256 = s;
  EXCEPTION WHEN check_violation THEN chk := true;
  END;
  SELECT string_agg(left(core.plane_crs_ok(x)::text, 1), '' ORDER BY o) INTO oks
  FROM unnest(ARRAY[3826, 3857, 32601, 32660, 32701, 32760, 32600, 32661, 32700, 32761, 3828, 4326, NULL]) WITH ORDINALITY u(x, o);
  INSERT INTO t_result VALUES (346, '定位檔的目標坐標系統：存、讀、清單都帶；沒帶 3826；再存會換；不認得的擋下',
    COALESCE(a = '32737、32737、32737' AND b = '3857' AND c = '3826' AND n_bad = 6 AND chk AND oks = 'ttttttfffffff', false),
    format('存讀清單 %s；再存 %s；沒帶 %s；擋下 %s／6；CHECK %s；代碼 %s', a, b, c, n_bad, chk, oks));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (346, '定位檔的目標坐標系統', false, SQLERRM);
END $$;

-- 347～350 共用：以某個帳號、後端的角色（fgis_app）呼叫，回傳 jsonb（錯誤照樣拋出）
CREATE FUNCTION pg_temp.imp(actor text, q text) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE r jsonb;
BEGIN
  SET LOCAL ROLE fgis_app;
  PERFORM core.set_actor(actor);
  EXECUTE q INTO r;
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  RETURN r;
END $f$;
-- 臺中的 20 m 見方（TWD97 TM2），左下角 (x, y)
CREATE FUNCTION pg_temp.sq3826(x float8, y float8) RETURNS jsonb LANGUAGE sql AS $f$
  SELECT ST_AsGeoJSON(ST_MakeEnvelope(x, y, x + 20, y + 20, 3826))::jsonb
$f$;
DO $$
BEGIN
  IF to_regclass('core.import_batch') IS NULL THEN RETURN; END IF;
  INSERT INTO auth.app_user (username, display_name) VALUES ('smoke.imp1', '冒煙匯入甲'), ('smoke.imp2', '冒煙匯入乙'), ('smoke.impgis', '冒煙匯入管');
  PERFORM pg_temp.as_editor(ARRAY['smoke.imp1', 'smoke.imp2', 'smoke.impgis']);
  INSERT INTO auth.user_group (code, name_zh) VALUES ('smoke_gis', '冒煙 GIS');
  INSERT INTO auth.group_permission (group_id, permission) SELECT id, 'gis' FROM auth.user_group WHERE code = 'smoke_gis';
  INSERT INTO auth.user_group_member (user_id, group_id)
  SELECT u.id, g.id FROM auth.app_user u, auth.user_group g WHERE u.username = 'smoke.impgis' AND g.code = 'smoke_gis';
END $$;

-- 347. 匯入的試算（0135）：可以的、被擋的（形狀和分類不合、沒有的分類、不認得的坐標系統）照實回報；和既有的建物同一塊面的標出疑似重複；
--      地標的面放進區塊範圍（不是建物面）；什麼都沒寫進去
DO $$
DECLARE r jsonb; ex bigint; n0 bigint; n1 bigint; ds int; ds0 int; okf text; bad jsonb; dup_ids text;
BEGIN
  IF to_regclass('core.import_batch') IS NULL THEN
    INSERT INTO t_result VALUES (347, '匯入的試算', NULL, '0135 還沒套用'); RETURN;
  END IF;
  ex := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙既有建物', 'STR.BLD', ST_Transform(ST_MakeEnvelope(215000, 2675000, 215020, 2675020, 3826), 4326), 'footprint')$q$));
  SELECT count(*) INTO n0 FROM core.feature;
  SELECT count(*) INTO ds0 FROM core.data_source WHERE code LIKE 'import:%';   -- 部署後實際匯入過的批次也在這裡
  r := pg_temp.imp('smoke.imp1', format('SELECT edit.import_check(3826, %L, %L::jsonb)', 'SMOKE', jsonb_build_array(
    jsonb_build_object('row', 0, 'type', 'STR.BLD', 'name', '冒煙匯入一', 'ext', 'A1', 'g', pg_temp.sq3826(215100, 2675000)),
    jsonb_build_object('row', 1, 'type', 'STR.BLD', 'name', '冒煙匯入點', 'g', ST_AsGeoJSON(ST_MakePoint(215200, 2675000))::jsonb),
    jsonb_build_object('row', 2, 'type', 'NOPE.X', 'name', '冒煙沒有分類', 'g', pg_temp.sq3826(215300, 2675000)),
    jsonb_build_object('row', 3, 'type', 'STR.BLD', 'name', '冒煙重複', 'g', pg_temp.sq3826(215000, 2675000)),
    jsonb_build_object('row', 4, 'type', 'LMK.LIFE.DEPT', 'name', '冒煙地標面', 'g', pg_temp.sq3826(215400, 2675000)))));
  SELECT count(*) INTO n1 FROM core.feature;
  SELECT count(*) INTO ds FROM core.data_source WHERE code LIKE 'import:%';
  SELECT string_agg(left((e ->> 'ok'), 1), '' ORDER BY (e ->> 'row')::int) INTO okf FROM jsonb_array_elements(r) e;
  SELECT string_agg(d ->> 'id', ',') INTO dup_ids FROM jsonb_array_elements(r) e, jsonb_array_elements(e -> 'dups') d WHERE (e ->> 'row') = '3';
  bad := pg_temp.imp('smoke.imp1', format('SELECT edit.import_check(3828, NULL, %L::jsonb)',
    jsonb_build_array(jsonb_build_object('row', 0, 'type', 'STR.BLD', 'g', pg_temp.sq3826(215100, 2675000)))));
  INSERT INTO t_result VALUES (347, '匯入的試算：照實回報可以與被擋的、標出疑似重複、地標的面放進區塊、不寫入',
    COALESCE(okf = 'tfftt' AND dup_ids = ex::text AND n1 = n0 AND ds = ds0 AND (bad -> 0 ->> 'ok') = 'false'
             AND jsonb_array_length(r -> 0 -> 'dups') = 0, false),
    format('結果 %s；重複 %s（應為 %s）；圖徵 %s → %s；試算留下的來源 %s；3828 %s；錯誤 %s', okf, dup_ids, ex, n0, n1, ds, bad -> 0 ->> 'ok',
           (SELECT string_agg(e ->> 'error', '／') FROM jsonb_array_elements(r) e)));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (347, '匯入的試算', false, SQLERRM);
END $$;

-- 348. 整批寫入（0135）：錯的那列記原因、其他列照寫；來源記 import:<編號>（形狀、異動紀錄、外部識別碼）；同一列再送不會重複；
--      結束後不能再寫入；一般的編輯照舊記 manual
DO $$
DECLARE bid bigint; r jsonb; r2 jsonb; ok_ids bigint[]; bsrc text; n_items text; n_log int; n_ext int; g_src text; late text; man text; mf bigint;
BEGIN
  IF to_regclass('core.import_batch') IS NULL THEN
    INSERT INTO t_result VALUES (348, '整批寫入', NULL, '0135 還沒套用'); RETURN;
  END IF;
  bid := (pg_temp.imp('smoke.imp1', $q$SELECT to_jsonb(edit.import_begin('冒煙.shp', '建物', NULL, 3826, 'SMOKE', '{"m":1}', 3))$q$))::text::bigint;
  bsrc := 'import:' || bid;
  r := pg_temp.imp('smoke.imp1', format('SELECT edit.import_rows(%s, %L::jsonb)', bid, jsonb_build_array(
    jsonb_build_object('row', 0, 'type', 'STR.BLD', 'name', '冒煙批次一', 'ext', 'B1', 'g', pg_temp.sq3826(216000, 2675000)),
    jsonb_build_object('row', 1, 'type', 'STR.BLD', 'name', '冒煙批次點', 'g', ST_AsGeoJSON(ST_MakePoint(216100, 2675000))::jsonb),
    jsonb_build_object('row', 2, 'type', 'STR.BLD', 'name', '冒煙批次二', 'ext', 'B2', 'g', pg_temp.sq3826(216200, 2675000)))));
  r2 := pg_temp.imp('smoke.imp1', format('SELECT edit.import_rows(%s, %L::jsonb)', bid, jsonb_build_array(
    jsonb_build_object('row', 0, 'type', 'STR.BLD', 'name', '冒煙批次一', 'g', pg_temp.sq3826(216000, 2675000)))));
  SELECT array_agg((e ->> 'id')::bigint ORDER BY (e ->> 'row')::int) INTO ok_ids FROM jsonb_array_elements(r) e WHERE (e ->> 'ok')::boolean;
  SELECT string_agg(status, ',' ORDER BY row_no) INTO n_items FROM core.import_item WHERE batch_id = bid;
  SELECT count(*) INTO n_log FROM core.change_log WHERE table_name = 'core.feature' AND op = 'I' AND source = bsrc
    AND (row_key ->> 'id')::bigint = ANY (ok_ids);
  SELECT count(*) INTO n_ext FROM core.external_id WHERE source_code = bsrc AND scheme = 'SMOKE';
  SELECT string_agg(DISTINCT x.source_code, ',') INTO g_src FROM core.feature_geom fg JOIN core.geom x ON x.id = fg.geom_id WHERE fg.feature_id = ANY (ok_ids);
  PERFORM pg_temp.imp('smoke.imp1', format('SELECT edit.import_finish(%s)', bid));
  BEGIN
    PERFORM pg_temp.imp('smoke.imp1', format('SELECT edit.import_rows(%s, %L::jsonb)', bid, jsonb_build_array(
      jsonb_build_object('row', 1, 'type', 'STR.BLD', 'g', pg_temp.sq3826(216300, 2675000)))));
    late := '寫得進去';
  EXCEPTION WHEN OTHERS THEN late := '擋下';
  END;
  mf := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙手動', 'STR.BLD', ST_Transform(ST_MakeEnvelope(216500, 2675000, 216520, 2675020, 3826), 4326), 'footprint')$q$);
  SELECT string_agg(DISTINCT source, ',') INTO man FROM core.change_log WHERE table_name = 'core.feature' AND op = 'I' AND (row_key ->> 'id')::bigint = mf;
  INSERT INTO t_result VALUES (348, '整批寫入：錯的列記原因、來源 import、不重複、結束後擋下、手動仍是 manual',
    COALESCE(cardinality(ok_ids) = 2 AND n_items = 'ok,failed,ok' AND n_log = 2 AND n_ext = 2 AND g_src = bsrc
             AND jsonb_array_length(r2) = 0 AND late = '擋下' AND man = 'manual', false),
    format('寫入 %s；各列 %s；異動紀錄 %s／2；外部識別碼 %s／2；形狀來源 %s；再送 %s 筆；結束後 %s；手動 %s', ok_ids, n_items, n_log, n_ext, g_src,
           jsonb_array_length(r2), late, man));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (348, '整批寫入', false, SQLERRM);
END $$;

-- 349. 批次的權限（0135）：別的編輯者看不到、寫不進、撤銷不了別人的批次；有 gis 權限的看得到也能撤銷；後端不能直接讀批次表
DO $$
DECLARE bid bigint; seen2 int; seengis int; w2 text; u2 text; ug text; direct text;
BEGIN
  IF to_regclass('core.import_batch') IS NULL THEN
    INSERT INTO t_result VALUES (349, '批次的權限', NULL, '0135 還沒套用'); RETURN;
  END IF;
  bid := (pg_temp.imp('smoke.imp1', $q$SELECT to_jsonb(edit.import_begin('冒煙權限.shp', '', NULL, 3826, NULL, '{}', 1))$q$))::text::bigint;
  PERFORM pg_temp.imp('smoke.imp1', format('SELECT edit.import_rows(%s, %L::jsonb)', bid, jsonb_build_array(
    jsonb_build_object('row', 0, 'type', 'STR.BLD', 'g', pg_temp.sq3826(217000, 2675000)))));
  SELECT count(*) INTO seen2 FROM jsonb_array_elements(pg_temp.imp('smoke.imp2', 'SELECT edit.import_batches(200)')) e WHERE (e ->> 'id')::bigint = bid;
  SELECT count(*) INTO seengis FROM jsonb_array_elements(pg_temp.imp('smoke.impgis', 'SELECT edit.import_batches(200)')) e WHERE (e ->> 'id')::bigint = bid;
  BEGIN
    PERFORM pg_temp.imp('smoke.imp2', format('SELECT edit.import_rows(%s, %L::jsonb)', bid, '[]'));
    w2 := '寫得進去';
  EXCEPTION WHEN OTHERS THEN w2 := '擋下';
  END;
  BEGIN
    PERFORM pg_temp.imp('smoke.imp2', format('SELECT edit.import_undo(%s)', bid));
    u2 := '撤銷了';
  EXCEPTION WHEN OTHERS THEN u2 := '擋下';
  END;
  BEGIN
    ug := pg_temp.imp('smoke.impgis', format('SELECT edit.import_undo(%s)', bid)) ->> 'status';
  EXCEPTION WHEN OTHERS THEN ug := SQLERRM;
  END;
  BEGIN
    SET LOCAL ROLE fgis_app;
    PERFORM 1 FROM core.import_batch LIMIT 1;
    RESET ROLE;
    direct := '讀得到';
  EXCEPTION WHEN OTHERS THEN direct := '擋下';
  END;
  INSERT INTO t_result VALUES (349, '批次的權限：別人看不到、寫不進、撤銷不了；gis 可以撤銷；後端不能直接讀表',
    COALESCE(seen2 = 0 AND seengis = 1 AND w2 = '擋下' AND u2 = '擋下' AND ug = 'undone' AND direct = '擋下', false),
    format('乙看到 %s；gis 看到 %s；乙寫入 %s；乙撤銷 %s；gis 撤銷 %s；直接讀 %s', seen2, seengis, w2, u2, ug, direct));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (349, '批次的權限', false, SQLERRM);
END $$;

-- 350. 撤銷（0135）：沒人改過的整筆刪掉（圖徵、形狀都不在）；匯入後改過名稱、改過形狀的留下並寫原因；異動紀錄記刪除與原因；再撤銷一次擋下
DO $$
DECLARE bid bigint; r jsonb; ids bigint[]; u jsonb; left_f int; left_g int; kept text; n_del int; again text; gids bigint[];
        v int; sid bigint; sv int; er text;
BEGIN
  IF to_regclass('core.import_batch') IS NULL THEN
    INSERT INTO t_result VALUES (350, '撤銷', NULL, '0135 還沒套用'); RETURN;
  END IF;
  bid := (pg_temp.imp('smoke.imp1', $q$SELECT to_jsonb(edit.import_begin('冒煙撤銷.shp', '', NULL, 3826, NULL, '{}', 4))$q$))::text::bigint;
  r := pg_temp.imp('smoke.imp1', format('SELECT edit.import_rows(%s, %L::jsonb)', bid, jsonb_build_array(
    jsonb_build_object('row', 0, 'type', 'STR.BLD', 'name', '冒煙撤一', 'g', pg_temp.sq3826(218000, 2675000)),
    jsonb_build_object('row', 1, 'type', 'STR.BLD', 'name', '冒煙撤二', 'g', pg_temp.sq3826(218100, 2675000)),
    jsonb_build_object('row', 2, 'type', 'STR.BLD', 'name', '冒煙撤三', 'g', pg_temp.sq3826(218200, 2675000)),
    jsonb_build_object('row', 3, 'type', 'STR.BLD', 'name', '冒煙撤四', 'g', pg_temp.sq3826(218300, 2675000)))));
  SELECT array_agg((e ->> 'id')::bigint ORDER BY (e ->> 'row')::int) INTO ids FROM jsonb_array_elements(r) e;
  SELECT array_agg(geom_id) INTO gids FROM core.feature_geom WHERE feature_id = ANY (ids);
  PERFORM pg_temp.imp('smoke.imp1', format('SELECT edit.import_finish(%s)', bid));
  -- 第二筆改名稱；第三筆改形狀（別的編輯者）
  SELECT version INTO v FROM core.feature WHERE id = ids[2];
  er := pg_temp.app(format($q$UPDATE edit.feature SET name = '冒煙撤二改', base_version = %s WHERE id = %s$q$, v, ids[2]));
  IF er IS NOT NULL THEN RAISE EXCEPTION '改名稱失敗：%', er; END IF;
  SELECT version INTO v FROM core.feature WHERE id = ids[3];
  SELECT fg.geom_id, x.version INTO sid, sv FROM core.feature_geom fg JOIN core.geom x ON x.id = fg.geom_id WHERE fg.feature_id = ids[3];
  er := pg_temp.app(format($q$UPDATE edit.shape SET geom = ST_Transform(ST_MakeEnvelope(218200, 2675000, 218225, 2675020, 3826), 4326),
                             base_version = %s WHERE id = %s AND feature_id = %s$q$, sv, sid, ids[3]));
  IF er IS NOT NULL THEN RAISE EXCEPTION '改形狀失敗：%', er; END IF;
  u := pg_temp.imp('smoke.imp1', format('SELECT edit.import_undo(%s)', bid));
  SELECT count(*) INTO left_f FROM core.feature WHERE id = ANY (ids);
  SELECT count(*) INTO left_g FROM core.geom WHERE id = ANY (gids);
  SELECT string_agg((e ->> 'row') || ':' || (e ->> 'error'), '；' ORDER BY (e ->> 'row')::int) INTO kept FROM jsonb_array_elements(u -> 'kept') e;
  SELECT count(*) INTO n_del FROM core.change_log WHERE table_name = 'core.feature' AND op = 'D' AND (row_key ->> 'id')::bigint = ANY (ids)
    AND reason LIKE '撤銷匯入批次 ' || bid || '%';
  BEGIN
    PERFORM pg_temp.imp('smoke.imp1', format('SELECT edit.import_undo(%s)', bid));
    again := '又撤銷一次';
  EXCEPTION WHEN OTHERS THEN again := '擋下';
  END;
  INSERT INTO t_result VALUES (350, '撤銷：沒改過的刪掉、改過的留下並寫原因、異動紀錄記刪除',
    COALESCE((u ->> 'deleted') = '2' AND left_f = 2 AND left_g = 2 AND u ->> 'status' = 'partly_undone'
             AND kept LIKE '1:%修改%' AND kept LIKE '%2:%修改%' AND n_del = 2 AND again = '又撤銷一次', false),
    format('刪掉 %s；留下圖徵 %s、形狀 %s；狀態 %s；留下的 %s；刪除紀錄 %s；再撤銷 %s', u ->> 'deleted', left_f, left_g, u ->> 'status', kept, n_del, again));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (350, '撤銷', false, SQLERRM);
END $$;

-- 351. 依外部識別碼重新匯入（0136）：對到的更新、沒對到的新增；逐欄位：匯入設的換新、人工改過的名稱與屬性不動並列為差異；
--      分類不同列為差異不改；試算不寫入；外部識別碼不重複；新版沒有的列出來
DO $$
DECLARE b1 bigint; b2 bigint; r jsonb; c jsonb; ids bigint[]; kf text := (SELECT id::text FROM core.type_attr_def WHERE type_code = 'STR.BLD' AND code = 'floors_above');
        v int; er text; acts text; confs text; nm1 text; nm2 text; fl1 text; fl2 text; tc3 text; nconf int; next int; miss jsonb; moved float8;
        chk_nm text; rows2 jsonb;
BEGIN
  IF to_regclass('core.import_batch') IS NULL OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'core' AND table_name = 'import_item' AND column_name = 'before') THEN
    INSERT INTO t_result VALUES (351, '重新匯入', NULL, '0136 還沒套用'); RETURN;
  END IF;
  b1 := (pg_temp.imp('smoke.imp1', $q$SELECT to_jsonb(edit.import_begin('冒煙重匯.shp', '', NULL, 3826, 'RE', '{}', 3))$q$))::text::bigint;
  r := pg_temp.imp('smoke.imp1', format('SELECT edit.import_rows(%s, %L::jsonb)', b1, jsonb_build_array(
    jsonb_build_object('row', 0, 'type', 'STR.BLD', 'name', '冒煙重一', 'ext', 'E1', 'attrs', jsonb_build_object(kf, 3), 'g', pg_temp.sq3826(219000, 2675000)),
    jsonb_build_object('row', 1, 'type', 'STR.BLD', 'name', '冒煙重二', 'ext', 'E2', 'attrs', jsonb_build_object(kf, 5), 'g', pg_temp.sq3826(219100, 2675000)),
    jsonb_build_object('row', 2, 'type', 'STR.BLD', 'name', '冒煙重三', 'ext', 'E3', 'g', pg_temp.sq3826(219200, 2675000)))));
  SELECT array_agg((e ->> 'id')::bigint ORDER BY (e ->> 'row')::int) INTO ids FROM jsonb_array_elements(r) e;
  PERFORM pg_temp.imp('smoke.imp1', format('SELECT edit.import_finish(%s)', b1));
  -- 別的編輯者改第二筆的名稱與地上樓層
  SELECT version INTO v FROM core.feature WHERE id = ids[2];
  er := pg_temp.app(format($q$UPDATE edit.feature SET name = '冒煙重二人工', base_version = %s WHERE id = %s$q$, v, ids[2]));
  IF er IS NOT NULL THEN RAISE EXCEPTION '改名稱失敗：%', er; END IF;
  er := pg_temp.app(format($q$SELECT edit.patch_class_attrs(%s, 'STR.BLD', %L::jsonb, %L::jsonb)$q$, ids[2], jsonb_build_object(kf, 9), jsonb_build_object(kf, 5)));
  IF er IS NOT NULL THEN RAISE EXCEPTION '改屬性失敗：%', er; END IF;
  rows2 := jsonb_build_array(
    jsonb_build_object('row', 0, 'type', 'STR.BLD', 'name', '冒煙重一新', 'ext', 'E1', 'attrs', jsonb_build_object(kf, 4), 'g', pg_temp.sq3826(219005, 2675000)),
    jsonb_build_object('row', 1, 'type', 'STR.BLD', 'name', '冒煙重二新', 'ext', 'E2', 'attrs', jsonb_build_object(kf, 6), 'g', pg_temp.sq3826(219100, 2675000)),
    jsonb_build_object('row', 2, 'type', 'LMK.LIFE.DEPT', 'name', '冒煙重三', 'ext', 'E3', 'g', pg_temp.sq3826(219200, 2675000)),
    jsonb_build_object('row', 3, 'type', 'STR.BLD', 'name', '冒煙重四', 'ext', 'E4', 'g', pg_temp.sq3826(219300, 2675000)));
  c := pg_temp.imp('smoke.imp1', format('SELECT edit.import_check(3826, %L, %L::jsonb)', 'RE', rows2));
  SELECT name INTO chk_nm FROM core.feature WHERE id = ids[1];
  b2 := (pg_temp.imp('smoke.imp1', $q$SELECT to_jsonb(edit.import_begin('冒煙重匯.shp', '', NULL, 3826, 'RE', '{}', 4))$q$))::text::bigint;
  r := pg_temp.imp('smoke.imp1', format('SELECT edit.import_rows(%s, %L::jsonb)', b2, rows2));
  PERFORM pg_temp.imp('smoke.imp1', format('SELECT edit.import_finish(%s)', b2));
  SELECT string_agg(e ->> 'action', ',' ORDER BY (e ->> 'row')::int), string_agg(e ->> 'conflicts', ',' ORDER BY (e ->> 'row')::int) INTO acts, confs FROM jsonb_array_elements(r) e;
  SELECT name INTO nm1 FROM core.feature WHERE id = ids[1];
  SELECT name INTO nm2 FROM core.feature WHERE id = ids[2];
  SELECT attrs ->> kf INTO fl1 FROM core.feature_class WHERE feature_id = ids[1] AND is_primary;
  SELECT attrs ->> kf INTO fl2 FROM core.feature_class WHERE feature_id = ids[2] AND is_primary;
  SELECT type_code INTO tc3 FROM core.feature_class WHERE feature_id = ids[3] AND is_primary;
  SELECT count(*) INTO nconf FROM core.import_conflict WHERE incoming_src = 'import:' || b2 AND status = 'open';
  SELECT count(*) INTO next FROM core.external_id WHERE scheme = 'RE';
  SELECT core.len_m(ST_MakeLine(ST_Centroid(x.geom), ST_Transform(ST_Centroid(ST_MakeEnvelope(219005, 2675000, 219025, 2675020, 3826)), 4326))) INTO moved
  FROM core.feature_geom fg JOIN core.geom x ON x.id = fg.geom_id WHERE fg.feature_id = ids[1];
  miss := pg_temp.imp('smoke.imp1', $q$SELECT edit.import_missing('RE', '["E1","E2","E4"]'::jsonb)$q$);
  PERFORM set_config('t.re_b2', b2::text, true);
  PERFORM set_config('t.re_ids', array_to_string(ids, ','), true);
  INSERT INTO t_result VALUES (351, '重新匯入：對到的更新、人工改過的欄位不動並列為差異、分類不同列為差異、新的新增、試算不寫入、列出新版沒有的',
    COALESCE(acts = 'update,same,same,new' AND confs = '0,2,1,0'
             AND (SELECT string_agg(e ->> 'action', ',' ORDER BY (e ->> 'row')::int) FROM jsonb_array_elements(c) e) = acts
             AND chk_nm = '冒煙重一' AND nm1 = '冒煙重一新' AND fl1 = '4' AND moved < 0.01 AND nm2 = '冒煙重二人工' AND fl2 = '9'
             AND tc3 = 'STR.BLD' AND nconf = 3 AND next = 4 AND (miss ->> 'n') = '1' AND miss -> 'items' -> 0 ->> 'ext' = 'E3', false),
    format('動作 %s；差異 %s（試算 %s）；試算後名稱 %s；一 %s／%s 樓、形狀差 %s m；二 %s／%s 樓；三 %s；開著的差異 %s；外部識別碼 %s；新版沒有 %s',
           acts, confs, (SELECT string_agg(e ->> 'action', ',' ORDER BY (e ->> 'row')::int) FROM jsonb_array_elements(c) e),
           chk_nm, nm1, fl1, round(moved::numeric, 3), nm2, fl2, tc3, nconf, next, miss));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (351, '重新匯入', false, SQLERRM);
END $$;

-- 352. 差異逐筆決定（0136）：採用新值寫進去（來源記匯入）、保留現值不動、寫不進去的回原因且差異還開著；別的編輯者不能處理
DO $$
DECLARE b2 bigint := NULLIF(current_setting('t.re_b2', true), '')::bigint; ids bigint[]; cl jsonb; id_name bigint; id_attr bigint; id_type bigint;
        rt jsonb; rk jsonb; rty jsonb; nm2 text; src2 text; fl2 text; st text; other text; left_open int;
BEGIN
  IF b2 IS NULL THEN
    INSERT INTO t_result VALUES (352, '差異逐筆決定', NULL, '第 351 項沒有建好批次'); RETURN;
  END IF;
  ids := string_to_array(current_setting('t.re_ids'), ',')::bigint[];
  cl := pg_temp.imp('smoke.imp1', format('SELECT edit.import_conflicts(%s)', b2));
  SELECT (e ->> 'id')::bigint INTO id_name FROM jsonb_array_elements(cl) e WHERE e ->> 'path' = 'name';
  SELECT (e ->> 'id')::bigint INTO id_attr FROM jsonb_array_elements(cl) e WHERE e ->> 'path' LIKE 'attrs.%';
  SELECT (e ->> 'id')::bigint INTO id_type FROM jsonb_array_elements(cl) e WHERE e ->> 'path' = 'type';
  BEGIN
    PERFORM pg_temp.imp('smoke.imp2', format('SELECT edit.import_resolve(%s, ARRAY[%s]::bigint[], true)', b2, id_name));
    other := '處理了';
  EXCEPTION WHEN OTHERS THEN other := '擋下';
  END;
  rt := pg_temp.imp('smoke.imp1', format('SELECT edit.import_resolve(%s, ARRAY[%s]::bigint[], true)', b2, id_name));
  rk := pg_temp.imp('smoke.imp1', format('SELECT edit.import_resolve(%s, ARRAY[%s]::bigint[], false)', b2, id_attr));
  rty := pg_temp.imp('smoke.imp1', format('SELECT edit.import_resolve(%s, ARRAY[%s]::bigint[], true)', b2, id_type));
  SELECT name, provenance -> 'name' ->> 'src' INTO nm2, src2 FROM core.feature WHERE id = ids[2];
  SELECT attrs ->> (SELECT id::text FROM core.type_attr_def WHERE type_code = 'STR.BLD' AND code = 'floors_above') INTO fl2
  FROM core.feature_class WHERE feature_id = ids[2] AND is_primary;
  SELECT string_agg(path || '=' || status, ',' ORDER BY path) INTO st FROM core.import_conflict WHERE incoming_src = 'import:' || b2;
  SELECT count(*) INTO left_open FROM core.import_conflict WHERE incoming_src = 'import:' || b2 AND status = 'open';
  INSERT INTO t_result VALUES (352, '差異逐筆決定：採用新值寫進去、保留現值不動、寫不進去的回原因、別人不能處理',
    COALESCE(jsonb_array_length(cl) = 3 AND other = '擋下' AND (rt -> 0 ->> 'ok') = 'true' AND nm2 = '冒煙重二新' AND src2 = 'import:' || b2
             AND (rk -> 0 ->> 'ok') = 'true' AND fl2 = '9' AND (rty -> 0 ->> 'ok') = 'false' AND left_open = 1
             AND st LIKE '%name=take_incoming%' AND st LIKE '%type=open%' AND st LIKE '%=keep_current%', false),
    format('差異 %s 筆；別人 %s；採用 %s → 名稱 %s（來源 %s）；保留 %s → 樓層 %s；分類 %s；狀態 %s；還開著 %s',
           jsonb_array_length(cl), other, rt, nm2, src2, rk, fl2, rty, st, left_open));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (352, '差異逐筆決定', false, SQLERRM);
END $$;

-- 353. 撤銷重新匯入的批次（0136）：更新的改回更新前的值（名稱、屬性、形狀）、新增的刪掉、之後又改過的留下並寫原因；開著的差異關掉
DO $$
DECLARE b2 bigint := NULLIF(current_setting('t.re_b2', true), '')::bigint; ids bigint[]; u jsonb; nm1 text; fl1 text; moved float8; e4 int; kept text; open_n int;
BEGIN
  IF b2 IS NULL THEN
    INSERT INTO t_result VALUES (353, '撤銷重新匯入', NULL, '第 351 項沒有建好批次'); RETURN;
  END IF;
  ids := string_to_array(current_setting('t.re_ids'), ',')::bigint[];
  u := pg_temp.imp('smoke.imp1', format('SELECT edit.import_undo(%s)', b2));
  SELECT name INTO nm1 FROM core.feature WHERE id = ids[1];
  SELECT attrs ->> (SELECT id::text FROM core.type_attr_def WHERE type_code = 'STR.BLD' AND code = 'floors_above') INTO fl1
  FROM core.feature_class WHERE feature_id = ids[1] AND is_primary;
  SELECT core.hausdorff_m(x.geom, ST_Transform(ST_MakeEnvelope(219000, 2675000, 219020, 2675020, 3826), 4326)) INTO moved
  FROM core.feature_geom fg JOIN core.geom x ON x.id = fg.geom_id WHERE fg.feature_id = ids[1];
  SELECT count(*) INTO e4 FROM core.external_id WHERE scheme = 'RE' AND external_id = 'E4';
  SELECT string_agg((e ->> 'id') || ':' || (e ->> 'error'), '；') INTO kept FROM jsonb_array_elements(u -> 'kept') e;
  SELECT count(*) INTO open_n FROM core.import_conflict WHERE incoming_src = 'import:' || b2 AND status = 'open';
  INSERT INTO t_result VALUES (353, '撤銷重新匯入：更新的還原、新增的刪掉、之後改過的留下、差異關掉',
    COALESCE((u ->> 'restored') = '1' AND (u ->> 'deleted') = '1' AND nm1 = '冒煙重一' AND fl1 = '3' AND moved < 0.01 AND e4 = 0
             AND kept = ids[2] || ':匯入後被修改過' AND open_n = 0 AND u ->> 'status' = 'partly_undone', false),
    format('還原 %s、刪掉 %s；一 %s／%s 樓、形狀差 %s m；E4 剩 %s；留下 %s；開著的差異 %s；狀態 %s',
           u ->> 'restored', u ->> 'deleted', nm1, fl1, round(moved::numeric, 3), e4, kept, open_n, u ->> 'status'));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (353, '撤銷重新匯入', false, SQLERRM);
END $$;

-- 354～356 審查流程（0137；決策紀錄第 49 條）：開關打開時直接寫入被擋；記操作（存檔後退回）、後一次存檔建立在前面的草稿上（新圖徵的編號重做時一樣）；
--   送審後不能再加；只有審查者能核可，核可時以編輯者身分重做並記審查者；資料被別人改過時核可失敗、整批退回
-- 記一次存檔：先重做自己這一批、再跑這次的語句、記下編號與動到的圖徵、退回；回 end_op 的結果加 add_op 的結果（失敗回 {error}）
CREATE FUNCTION pg_temp.rec(actor text, label text, stmts text[]) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE r jsonb; mine jsonb; s text; a jsonb;
BEGIN
  SET LOCAL ROLE fgis_app;
  PERFORM core.set_actor(actor);
  BEGIN
    mine := edit.review_mine();
    IF mine IS NOT NULL THEN PERFORM edit.review_replay((mine ->> 'id')::bigint); END IF;
    PERFORM edit.review_begin_op();
    FOREACH s IN ARRAY stmts LOOP EXECUTE s; END LOOP;
    SET CONSTRAINTS core.t95_integrity IMMEDIATE;
    SET CONSTRAINTS core.t95_integrity DEFERRED;
    r := edit.review_end_op();
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
            WHEN OTHERS THEN RESET ROLE; PERFORM set_config('fgis.user', '', true); RETURN jsonb_build_object('error', SQLERRM);
  END;
  BEGIN
    a := edit.review_add_op(label, (SELECT jsonb_agg(jsonb_build_object('sql', x, 'params', '[]'::jsonb)) FROM unnest(stmts) x),
                            r -> 'ids', ARRAY(SELECT jsonb_array_elements_text(r -> 'features')::bigint), (r ->> 'sensitive')::boolean);
  EXCEPTION WHEN OTHERS THEN a := jsonb_build_object('error', SQLERRM);
  END;
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  RETURN r || a;
END $f$;
-- 以某人身分讀自己的草稿：重做後讀一個值、退回
CREATE FUNCTION pg_temp.draft(actor text, q text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE v text; mine jsonb;
BEGIN
  SET LOCAL ROLE fgis_app;
  PERFORM core.set_actor(actor);
  BEGIN
    mine := edit.review_mine();
    IF mine IS NOT NULL THEN PERFORM edit.review_replay((mine ->> 'id')::bigint); END IF;
    EXECUTE q INTO v;
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
  END;
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  RETURN v;
END $f$;

DO $$
DECLARE direct text; r1 jsonb; r2 jsonb; fid bigint; exists_now int; draft_name text; nb int;
BEGIN
  IF to_regclass('core.review_batch') IS NULL THEN
    INSERT INTO t_result VALUES (354, '審查流程：記操作', NULL, '0137 還沒套用'); RETURN;
  END IF;
  INSERT INTO auth.app_user (username, display_name) VALUES ('smoke.rev', '冒煙審查');
  INSERT INTO auth.user_group (code, name_zh) VALUES ('smoke_rev', '冒煙審查');
  INSERT INTO auth.group_permission (group_id, permission) SELECT id, 'review' FROM auth.user_group WHERE code = 'smoke_rev';
  INSERT INTO auth.user_group_member (user_id, group_id)
  SELECT u.id, g.id FROM auth.app_user u, auth.user_group g WHERE u.username = 'smoke.rev' AND g.code = 'smoke_rev';
  UPDATE core.app_setting SET value = 1 WHERE key = 'review.required';
  direct := pg_temp.app($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙直接', 'STR.BLD', ST_Transform(ST_MakeEnvelope(222000, 2675000, 222020, 2675020, 3826), 4326), 'footprint')$q$, 'smoke.imp1');
  r1 := pg_temp.rec('smoke.imp1', '新增建物', ARRAY[
    $q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙審一', 'STR.BLD', ST_Transform(ST_MakeEnvelope(222100, 2675000, 222120, 2675020, 3826), 4326), 'footprint')$q$]);
  SELECT (x ->> 1)::bigint INTO fid FROM jsonb_array_elements(r1 -> 'ids') x WHERE x ->> 0 = 'feature';
  r2 := pg_temp.rec('smoke.imp1', '改名稱', ARRAY[format(
    $q$UPDATE edit.feature SET name = '冒煙審二', base_version = (SELECT version FROM edit.feature WHERE id = %s) WHERE id = %s$q$, fid, fid)]);
  SELECT count(*) INTO exists_now FROM core.feature WHERE id = fid;
  draft_name := pg_temp.draft('smoke.imp1', format('SELECT name FROM edit.feature WHERE id = %s', fid));
  SELECT count(*) INTO nb FROM core.review_op o JOIN core.review_batch b ON b.id = o.batch_id WHERE b.editor = 'smoke.imp1' AND b.status = 'draft';
  PERFORM set_config('t.rv_fid', fid::text, true);
  INSERT INTO t_result VALUES (354, '審查流程：直接寫入被擋；存檔記成操作、不寫入；後一次建立在前面的草稿上（新圖徵編號一樣）',
    COALESCE(direct LIKE '%審查流程已開啟%' AND r1 ->> 'error' IS NULL AND r2 ->> 'error' IS NULL AND fid IS NOT NULL
             AND exists_now = 0 AND draft_name = '冒煙審二' AND nb = 2 AND (r2 -> 'features') @> to_jsonb(fid), false),
    format('直接寫入 %s；第一次 %s；第二次 %s；正式資料 %s 筆；草稿名稱 %s；操作 %s 次', direct, r1, r2, exists_now, draft_name, nb));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (354, '審查流程：記操作', false, SQLERRM);
END $$;

DO $$
DECLARE fid bigint := NULLIF(current_setting('t.rv_fid', true), '')::bigint; bid bigint; sub jsonb; more jsonb; other text; ap jsonb;
        nm text; nlog int; nrev int; st text;
BEGIN
  IF fid IS NULL THEN
    INSERT INTO t_result VALUES (355, '審查流程：送審與核可', NULL, '第 354 項沒有建好'); RETURN;
  END IF;
  bid := (pg_temp.imp('smoke.imp1', 'SELECT edit.review_mine()') ->> 'id')::bigint;
  sub := pg_temp.imp('smoke.imp1', format($q$SELECT edit.review_submit(%s, '冒煙送審')$q$, bid));
  more := pg_temp.rec('smoke.imp1', '送審後再改', ARRAY[format(
    $q$UPDATE edit.feature SET name = '冒煙審三', base_version = (SELECT version FROM edit.feature WHERE id = %s) WHERE id = %s$q$, fid, fid)]);
  BEGIN
    PERFORM pg_temp.imp('smoke.imp2', format('SELECT edit.review_approve(%s)', bid));
    other := '核可了';
  EXCEPTION WHEN OTHERS THEN other := '擋下';
  END;
  ap := pg_temp.imp('smoke.rev', format('SELECT edit.review_approve(%s)', bid));
  SELECT name INTO nm FROM core.feature WHERE id = fid;
  SELECT count(*), count(*) FILTER (WHERE reviewed_by = 'smoke.rev' AND review_batch = bid AND changed_by = 'smoke.imp1')
  INTO nlog, nrev FROM core.change_log WHERE table_name = 'core.feature' AND row_key ->> 'id' = fid::text;
  SELECT status INTO st FROM core.review_batch WHERE id = bid;
  INSERT INTO t_result VALUES (355, '審查流程：送審後不能再改；只有審查者能核可；核可以編輯者身分重做、記審查者',
    COALESCE(sub ->> 'status' = 'submitted' AND more ->> 'error' LIKE '%已經送審%' AND other = '擋下' AND (ap ->> 'ok') = 'true'
             AND nm = '冒煙審二' AND nlog >= 2 AND nrev = nlog AND st = 'approved', false),
    format('送審 %s；送審後再改 %s；非審查者 %s；核可 %s；名稱 %s；異動紀錄 %s 筆（記審查者 %s）；狀態 %s',
           sub ->> 'status', more ->> 'error', other, ap ->> 'ok', nm, nlog, nrev, st));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (355, '審查流程：送審與核可', false, SQLERRM);
END $$;

DO $$
DECLARE fid bigint := NULLIF(current_setting('t.rv_fid', true), '')::bigint; bid bigint; v int; r jsonb; er text; ap jsonb; nm text; st text; why text;
BEGIN
  IF fid IS NULL THEN
    INSERT INTO t_result VALUES (356, '審查流程：核可時資料不一樣', NULL, '第 354 項沒有建好'); RETURN;
  END IF;
  SELECT version INTO v FROM core.feature WHERE id = fid;
  r := pg_temp.rec('smoke.imp1', '改名稱', ARRAY[format($q$UPDATE edit.feature SET name = '冒煙審四', base_version = %s WHERE id = %s$q$, v, fid)]);
  bid := (pg_temp.imp('smoke.imp1', 'SELECT edit.review_mine()') ->> 'id')::bigint;
  PERFORM pg_temp.imp('smoke.imp1', format($q$SELECT edit.review_submit(%s, NULL)$q$, bid));
  -- 別人在核可前改了同一筆（開關先關掉、直接寫）
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  er := pg_temp.app(format($q$UPDATE edit.feature SET name = '冒煙別人改', base_version = %s WHERE id = %s$q$, v, fid), 'smoke.imp2');
  UPDATE core.app_setting SET value = 1 WHERE key = 'review.required';
  ap := pg_temp.imp('smoke.rev', format('SELECT edit.review_approve(%s)', bid));
  SELECT name INTO nm FROM core.feature WHERE id = fid;
  SELECT status, return_reason INTO st, why FROM core.review_batch WHERE id = bid;
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (356, '審查流程：核可前資料被別人改過 → 核可失敗、整批不寫、退回並寫原因',
    COALESCE(r ->> 'error' IS NULL AND er IS NULL AND (ap ->> 'ok') = 'false' AND nm = '冒煙別人改' AND st = 'returned' AND why LIKE '核可時重做失敗%', false),
    format('記操作 %s；別人改 %s；核可 %s；名稱 %s；狀態 %s；原因 %s', r ->> 'error', er, ap ->> 'error', nm, st, why));
EXCEPTION WHEN OTHERS THEN
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (356, '審查流程：核可時資料不一樣', false, SQLERRM);
END $$;

-- 357 審查流程：記下的參數換回語句時一次掃過（參數值裡有「$1」不會被換第二次；陣列、NULL、引號照原樣）
DO $$
DECLARE got text; want text;
BEGIN
  IF to_regprocedure('core.review_inline(text, jsonb)') IS NULL THEN
    INSERT INTO t_result VALUES (357, '審查流程：參數換回語句', NULL, '0137 還沒套用'); RETURN;
  END IF;
  got := core.review_inline('SELECT $1, $2, $3::bigint[], $10, $1', '["A$2''B", null, "{1,2}", "x", "y", "y", "y", "y", "y", "十"]'::jsonb);
  want := $w$SELECT 'A$2''B', NULL, '{1,2}'::bigint[], '十', 'A$2''B'$w$;
  INSERT INTO t_result VALUES (357, '審查流程：參數換回語句一次掃過（值裡的 $n 不再換、$10 不當成 $1）', got = want, format('得到 %s；應為 %s', got, want));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (357, '審查流程：參數換回語句', false, SQLERRM);
END $$;

-- 358 審查者能進編輯頁（0138；決策紀錄第 49 條第 7 節）：review、review_r 算出 edit，但不含任何寫入權限
DO $$
DECLARE a text[] := auth.expand_permissions(ARRAY['review']); b text[] := auth.expand_permissions(ARRAY['review_r']);
BEGIN
  INSERT INTO t_result VALUES (358, '審查者能進編輯頁（review、review_r → edit），不含 feat_edit、temp_edit',
    'edit' = ANY (a) AND 'edit' = ANY (b) AND NOT a && ARRAY['feat_edit', 'temp_edit', 'feat_export', 'temp_export'] AND NOT b && ARRAY['feat_edit', 'temp_edit'],
    format('review → %s；review_r → %s', a, b));
END $$;

-- 359～361 審查流程 R4（0139；決策紀錄第 49 條第 8 節）：開關打開時匯入的列先暫存不寫入、收尾自成一批送審、核可時寫入；
--   送審／核可／退回寄信的收件人；前後對照以編輯者身分重做（只有 review 的帳號也能看）
DO $$
DECLARE bid bigint; st0 text; r jsonb; nfeat int; nstage int; fin jsonb; rid bigint; rk text; rst text; ap jsonb; st1 text; nfeat2 int; nstage2 int; nsrc int;
BEGIN
  IF to_regclass('core.import_stage') IS NULL THEN
    INSERT INTO t_result VALUES (359, '審查流程：匯入走審查', NULL, '0139 還沒套用'); RETURN;
  END IF;
  UPDATE core.app_setting SET value = 1 WHERE key = 'review.required';
  bid := (pg_temp.imp('smoke.imp1', $q$SELECT to_jsonb(edit.import_begin('冒煙審.shp', '', NULL, 3826, NULL, '{}', 2))$q$))::text::bigint;
  SELECT status INTO st0 FROM core.import_batch WHERE id = bid;
  r := pg_temp.imp('smoke.imp1', format('SELECT edit.import_rows(%s, %L::jsonb)', bid, jsonb_build_array(
    jsonb_build_object('row', 0, 'type', 'STR.BLD', 'name', '冒煙審匯一', 'g', pg_temp.sq3826(217000, 2675000)),
    jsonb_build_object('row', 1, 'type', 'STR.BLD', 'name', '冒煙審匯點', 'g', ST_AsGeoJSON(ST_MakePoint(217100, 2675000))::jsonb))));
  SELECT count(*) INTO nfeat FROM core.feature WHERE name = '冒煙審匯一';
  SELECT count(*) INTO nstage FROM core.import_stage WHERE batch_id = bid;
  fin := pg_temp.imp('smoke.imp1', format('SELECT edit.import_finish(%s)', bid));
  rid := (fin -> 'review' ->> 'id')::bigint;
  SELECT kind, status INTO rk, rst FROM core.review_batch WHERE id = rid;
  ap := pg_temp.imp('smoke.rev', format('SELECT edit.review_approve(%s)', rid));
  SELECT status INTO st1 FROM core.import_batch WHERE id = bid;
  SELECT count(*) INTO nfeat2 FROM core.feature WHERE name = '冒煙審匯一';
  SELECT count(*) INTO nstage2 FROM core.import_stage WHERE batch_id = bid;
  SELECT count(*) INTO nsrc FROM core.change_log WHERE table_name = 'core.feature' AND op = 'I' AND source = 'import:' || bid
    AND reviewed_by = 'smoke.rev' AND review_batch = rid;
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (359, '審查流程：開關打開時匯入的列先暫存不寫入；收尾自成一批送審；核可時以匯入者身分寫入、記審查者',
    COALESCE(st0 = 'staged' AND (r -> 0 ->> 'ok')::boolean AND (r -> 0 ->> 'staged')::boolean AND NOT (r -> 1 ->> 'ok')::boolean
             AND nfeat = 0 AND nstage = 2 AND fin ->> 'status' = 'pending' AND rk = 'import' AND rst = 'submitted'
             AND (ap ->> 'ok')::boolean AND st1 = 'done' AND nfeat2 = 1 AND nstage2 = 0 AND nsrc = 1, false),
    format('開始 %s；逐列 %s；送審前 %s 筆、暫存 %s 列；收尾 %s（待審批次 %s %s %s）；核可 %s；之後 %s、%s 筆、暫存 %s 列；異動紀錄 %s',
           st0, r, nfeat, nstage, fin ->> 'status', rid, rk, rst, ap, st1, nfeat2, nstage2, nsrc));
EXCEPTION WHEN OTHERS THEN
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (359, '審查流程：匯入走審查', false, SQLERRM);
END $$;

DO $$
DECLARE b1 bigint; b2 bigint; b3 bigint; sub text[]; subs text[]; apv text[]; self text[];
BEGIN
  IF to_regprocedure('edit.review_mail_to(bigint, text)') IS NULL THEN
    INSERT INTO t_result VALUES (360, '審查流程：寄信的收件人', NULL, '0139 還沒套用'); RETURN;
  END IF;
  INSERT INTO auth.app_user (username, display_name) VALUES ('smoke.rev2', '冒煙審查乙'), ('smoke.revr', '冒煙機敏審查');
  INSERT INTO auth.user_group (code, name_zh) VALUES ('smoke_revr', '冒煙機敏審查');
  INSERT INTO auth.group_permission (group_id, permission) SELECT id, 'review_r' FROM auth.user_group WHERE code = 'smoke_revr';
  INSERT INTO auth.user_group_member (user_id, group_id)
  SELECT u.id, g.id FROM auth.app_user u, auth.user_group g
  WHERE (u.username = 'smoke.rev2' AND g.code = 'smoke_rev') OR (u.username = 'smoke.revr' AND g.code = 'smoke_revr');
  UPDATE auth.app_user SET email = replace(username, '.', '-') || '@smoke.test' WHERE username IN ('smoke.rev', 'smoke.rev2', 'smoke.revr', 'smoke.imp1');
  -- 審查者 smoke.rev 自己送審的一批（一般、機敏）；smoke.imp1 送審、smoke.rev 核可的一批；smoke.rev 自己核可自己的一批
  INSERT INTO core.review_batch (editor, kind, status, submitted_at) VALUES ('smoke.rev', 'import', 'submitted', now()) RETURNING id INTO b1;
  INSERT INTO core.review_op (batch_id, seq, label, stmts) VALUES (b1, 1, '冒煙', '[{"sql":"SELECT 1","params":[]}]');
  SELECT array_agg(username ORDER BY username) INTO sub FROM edit.review_mail_to(b1, 'submitted') WHERE username LIKE 'smoke.%';
  UPDATE core.review_op SET sensitive = true WHERE batch_id = b1;
  SELECT array_agg(username ORDER BY username) INTO subs FROM edit.review_mail_to(b1, 'submitted') WHERE username LIKE 'smoke.%';
  INSERT INTO core.review_batch (editor, kind, status, reviewed_by) VALUES ('smoke.imp1', 'import', 'approved', 'smoke.rev') RETURNING id INTO b2;
  SELECT array_agg(username) INTO apv FROM edit.review_mail_to(b2, 'approved');
  INSERT INTO core.review_batch (editor, kind, status, reviewed_by) VALUES ('smoke.rev', 'import', 'returned', 'smoke.rev') RETURNING id INTO b3;
  SELECT array_agg(username) INTO self FROM edit.review_mail_to(b3, 'returned');
  INSERT INTO t_result VALUES (360, '審查流程：送審寄給審查者（不含自己；機敏的只寄 review_r）；核可、退回寄給編輯者（自己審自己的不寄）',
    COALESCE(sub = ARRAY['smoke.rev2', 'smoke.revr'] AND subs = ARRAY['smoke.revr'] AND apv = ARRAY['smoke.imp1'] AND self IS NULL, false),
    format('送審 %s；機敏送審 %s；核可 %s；自己退回自己 %s', sub, subs, apv, self));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (360, '審查流程：寄信的收件人', false, SQLERRM);
END $$;

DO $$
DECLARE old jsonb; r jsonb; fid bigint; bid bigint; nm text; err text;
BEGIN
  IF to_regprocedure('edit.review_replay_as_editor(bigint)') IS NULL THEN
    INSERT INTO t_result VALUES (361, '審查流程：前後對照的重做', NULL, '0139 還沒套用'); RETURN;
  END IF;
  UPDATE core.app_setting SET value = 1 WHERE key = 'review.required';
  old := pg_temp.imp('smoke.imp1', 'SELECT edit.review_mine()');
  IF old IS NOT NULL THEN PERFORM pg_temp.imp('smoke.imp1', format('SELECT edit.review_discard(%s)', old ->> 'id')); END IF;
  r := pg_temp.rec('smoke.imp1', '新增建物', ARRAY[
    $q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙對照', 'STR.BLD', ST_Transform(ST_MakeEnvelope(222300, 2675000, 222320, 2675020, 3826), 4326), 'footprint')$q$]);
  SELECT (x ->> 1)::bigint INTO fid FROM jsonb_array_elements(r -> 'ids') x WHERE x ->> 0 = 'feature';
  bid := (pg_temp.imp('smoke.imp1', 'SELECT edit.review_mine()') ->> 'id')::bigint;
  PERFORM pg_temp.imp('smoke.imp1', format('SELECT edit.review_submit(%s, NULL)', bid));
  -- 只有 review 的 smoke.rev：重做（以編輯者身分）後讀得到草稿，最後退回
  BEGIN
    SET LOCAL ROLE fgis_app;
    PERFORM core.set_actor('smoke.rev');
    PERFORM edit.review_replay_as_editor(bid);
    SELECT name INTO nm FROM edit.feature WHERE id = fid;
    err := current_setting('fgis.user', true);
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
            WHEN OTHERS THEN err := SQLERRM;
  END;
  RESET ROLE;
  PERFORM set_config('fgis.user', '', true);
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (361, '審查流程：只有 review 的帳號看前後對照（以編輯者身分重做、做完換回自己）',
    COALESCE(r ->> 'error' IS NULL AND nm = '冒煙對照' AND err = 'smoke.rev'
             AND NOT EXISTS (SELECT 1 FROM core.feature WHERE id = fid), false),
    format('記操作 %s；讀到 %s；之後的操作者 %s', r ->> 'error', nm, err));
EXCEPTION WHEN OTHERS THEN
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (361, '審查流程：前後對照的重做', false, SQLERRM);
END $$;

DO $$
DECLARE r jsonb; err text;
BEGIN
  IF to_regprocedure('edit.require_reader()') IS NULL THEN
    INSERT INTO t_result VALUES (362, '審查流程：開關打開時讀匯入批次', NULL, '0140 還沒套用'); RETURN;
  END IF;
  UPDATE core.app_setting SET value = 1 WHERE key = 'review.required';
  BEGIN
    r := pg_temp.imp('smoke.imp1', 'SELECT edit.import_batches(10)');
  EXCEPTION WHEN OTHERS THEN err := SQLERRM; RESET ROLE; PERFORM set_config('fgis.user', '', true);
  END;
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (362, '審查流程：開關打開時，編輯者讀得到自己的匯入批次清單（0140）',
    COALESCE(err IS NULL AND jsonb_typeof(r) = 'array', false), format('錯誤 %s；%s 批', err, jsonb_array_length(r)));
EXCEPTION WHEN OTHERS THEN
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (362, '審查流程：開關打開時讀匯入批次', false, SQLERRM);
END $$;

DO $$
DECLARE bid bigint; r jsonb; err text; other text;
BEGIN
  IF to_regprocedure('edit.import_batch_info(bigint)') IS NULL THEN
    INSERT INTO t_result VALUES (363, '匯入撤銷：後端的寫法', NULL, '0140 還沒套用'); RETURN;
  END IF;
  bid := (pg_temp.imp('smoke.imp1', $q$SELECT to_jsonb(edit.import_begin('冒煙撤銷權.shp', '', NULL, 3826, NULL, '{}', 1))$q$))::text::bigint;
  PERFORM pg_temp.imp('smoke.imp1', format('SELECT edit.import_rows(%s, %L::jsonb)', bid, jsonb_build_array(
    jsonb_build_object('row', 0, 'type', 'STR.BLD', 'g', pg_temp.sq3826(217300, 2675000)))));
  PERFORM pg_temp.imp('smoke.imp1', format('SELECT edit.import_finish(%s)', bid));
  -- 後端 featureImport.ts 的 undo 原文（開關關著）：以 fgis_app 執行
  BEGIN
    r := pg_temp.imp('smoke.imp1', format($q$SELECT CASE WHEN core.review_on()
        THEN edit.import_batch_info(%1$s) || jsonb_build_object('deleted', 0, 'kept', '[]'::jsonb, 'review', edit.review_queue_call(%1$s, 'undo'))
        ELSE edit.import_undo(%1$s) END$q$, bid));
  EXCEPTION WHEN OTHERS THEN err := SQLERRM; RESET ROLE; PERFORM set_config('fgis.user', '', true);
  END;
  BEGIN
    PERFORM pg_temp.imp('smoke.imp2', format('SELECT edit.import_batch_info(%s)', bid));
    other := 'smoke.imp2 讀得到';
  EXCEPTION WHEN OTHERS THEN RESET ROLE; PERFORM set_config('fgis.user', '', true);
  END;
  INSERT INTO t_result VALUES (363, '匯入撤銷：後端的寫法以 fgis_app 執行得了；批次資訊只有能管理的人看得到（0140）',
    COALESCE(err IS NULL AND (r ->> 'deleted')::int = 1 AND other IS NULL, false), format('錯誤 %s；刪 %s；%s', err, r ->> 'deleted', other));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (363, '匯入撤銷：後端的寫法', false, SQLERRM);
END $$;

-- 364～367. 外部登入（Google；0141，決策紀錄第 50 條）。帳號 smoke-id-a（有密碼）、smoke-id-b（綁好後拿掉密碼）；
-- 系統管理者 smoke-split-s、編輯者 smoke-split-e 是第 316 項前面建的
CREATE FUNCTION pg_temp.id_ready() RETURNS boolean LANGUAGE sql AS $f$
  SELECT to_regprocedure('auth.identity_link(bigint, text, text, text, text)') IS NOT NULL
     AND EXISTS (SELECT 1 FROM auth.app_user WHERE username = 'smoke-split-s')
$f$;
CREATE FUNCTION pg_temp.uid_of(n text) RETURNS bigint LANGUAGE sql AS $f$ SELECT id FROM auth.app_user WHERE username = n $f$;
CREATE FUNCTION pg_temp.id_link(n text, sub text, mail text DEFAULT NULL, prov text DEFAULT 'google', pw text DEFAULT 'x') RETURNS text LANGUAGE sql AS $f$
  SELECT pg_temp.app(format('SELECT auth.identity_link(%s, %L, %L, %L, %L)', pg_temp.uid_of(n), prov, sub, mail, pw), n)
$f$;

-- 364. 綁定與登入：依 provider＋subject 找到本人；同一個外部帳號不能綁兩個人；一個人同一種只能綁一個；停用、沒綁的找不到；
--      email 和別人帳號的 email 一樣也只認 subject；清單只有自己的
DO $$
DECLARE a bigint; b bigint; e1 text; e_dup text; e_two text; e_b text; e_prov text; e_must text; e_stale text; u1 bigint; u_mail bigint; u_none bigint; u_off bigint; n_list int; mail text;
BEGIN
  IF NOT pg_temp.id_ready() THEN
    INSERT INTO t_result VALUES (364, '外部登入的綁定', NULL, '0141 還沒套用');
    RETURN;
  END IF;
  INSERT INTO auth.app_user (username, display_name, must_change_password) VALUES
    ('smoke-id-a', '冒煙外甲', false), ('smoke-id-b', '冒煙外乙', false), ('smoke-id-c', '冒煙外丙', true);
  a := pg_temp.uid_of('smoke-id-a'); b := pg_temp.uid_of('smoke-id-b');
  UPDATE auth.app_user SET email = 'smoke-id-b@smoke.test' WHERE id = b;
  INSERT INTO auth.password_credential (user_id, password_hash) VALUES (a, 'x'), (b, 'x'), (pg_temp.uid_of('smoke-id-c'), 'x');
  e_stale := pg_temp.id_link('smoke-id-a', 'smoke-sub-1', NULL, 'google', 'old');
  -- 甲綁的 Google email 剛好是乙的 email：照樣只找得到甲
  e1 := pg_temp.id_link('smoke-id-a', 'smoke-sub-1', ' Smoke-ID-B@smoke.test ');
  e_dup := pg_temp.id_link('smoke-id-b', 'smoke-sub-1');
  e_two := pg_temp.id_link('smoke-id-a', 'smoke-sub-9');
  e_prov := pg_temp.id_link('smoke-id-b', 'smoke-sub-2', NULL, 'unknown');
  e_must := pg_temp.id_link('smoke-id-c', 'smoke-sub-3');
  e_b := pg_temp.id_link('smoke-id-b', 'smoke-sub-2');
  DELETE FROM auth.password_credential WHERE user_id = b;
  SET LOCAL ROLE fgis_app;
  u1 := auth.identity_user('google', 'smoke-sub-1');
  u_mail := auth.identity_user('google', 'smoke-id-b@smoke.test');
  u_none := auth.identity_user('google', 'smoke-sub-9');
  SELECT count(*), min(l.email) INTO n_list, mail FROM auth.identity_list(a) l;
  RESET ROLE;
  UPDATE auth.app_user SET status = 'disabled' WHERE id = b;
  SET LOCAL ROLE fgis_app;
  u_off := auth.identity_user('google', 'smoke-sub-2');
  RESET ROLE;
  UPDATE auth.app_user SET status = 'active' WHERE id = b;
  INSERT INTO t_result VALUES (364, '外部登入：只認識別碼；一個外部帳號只綁一人、一人一種只綁一個；停用、沒綁的找不到；清單只有自己的',
    COALESCE(e_stale LIKE '%密碼剛剛換過%' AND e1 IS NULL AND e_b IS NULL AND e_dup LIKE '%已經綁定其他使用者%' AND e_two LIKE '%已經綁定過%' AND e_prov LIKE '%provider_ck%'
             AND e_must LIKE '%先變更密碼%' AND u1 = a AND u_mail IS NULL AND u_none IS NULL AND u_off IS NULL AND n_list = 1 AND mail = 'smoke-id-b@smoke.test', false),
    format('密碼換過「%s」；停用的找到 %s、清單 %s 筆；綁「%s」「%s」、別人再綁「%s」、綁第二個「%s」、不認得的種類「%s」、還沒改密碼「%s」；找到本人 %s、用 email 找 %s、沒綁的 %s',
           COALESCE(left(e_stale, 7), '（沒擋）'), COALESCE(u_off::text, '（無）'), n_list, COALESCE(e1, '成功'), COALESCE(e_b, '成功'), COALESCE(left(e_dup, 16), '（沒擋）'), COALESCE(left(e_two, 10), '（沒擋）'),
           COALESCE(left(e_prov, 12), '（沒擋）'), COALESCE(left(e_must, 8), '（沒擋）'), u1 = a, COALESCE(u_mail::text, '（無）'), COALESCE(u_none::text, '（無）')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (364, '外部登入的綁定', false, SQLERRM);
END $$;

-- 365. 解除：沒有密碼的（乙）不能拿掉唯一的登入方式；有密碼的（甲）可以，解除後找不到人；沒綁的再解除報錯
DO $$
DECLARE e_last text; e_ok text; e_again text; u bigint; left_b int;
BEGIN
  IF NOT pg_temp.id_ready() OR pg_temp.uid_of('smoke-id-b') IS NULL THEN
    INSERT INTO t_result VALUES (365, '解除外部登入', NULL, '0141 還沒套用或第 364 項沒建好帳號');
    RETURN;
  END IF;
  e_last := pg_temp.app(format($q$SELECT auth.identity_unlink(%s, 'google')$q$, pg_temp.uid_of('smoke-id-b')), 'smoke-id-b');
  SELECT count(*) INTO left_b FROM auth.external_identity WHERE user_id = pg_temp.uid_of('smoke-id-b');
  e_ok := pg_temp.app(format($q$SELECT auth.identity_unlink(%s, 'google')$q$, pg_temp.uid_of('smoke-id-a')), 'smoke-id-a');
  e_again := pg_temp.app(format($q$SELECT auth.identity_unlink(%s, 'google')$q$, pg_temp.uid_of('smoke-id-a')), 'smoke-id-a');
  u := auth.identity_user('google', 'smoke-sub-1');
  INSERT INTO t_result VALUES (365, '解除外部登入：唯一的登入方式不能解除；有密碼的可以，之後不能再用它登入',
    COALESCE(e_last LIKE '%唯一的登入方式%' AND left_b = 1 AND e_ok IS NULL AND e_again LIKE '%沒有綁定%' AND u IS NULL, false),
    format('沒密碼的「%s」（剩 %s 筆）；有密碼的「%s」、再一次「%s」；解除後找到 %s',
           COALESCE(left(e_last, 14), '（沒擋）'), left_b, COALESCE(e_ok, '成功'), COALESCE(left(e_again, 10), '（沒擋）'), COALESCE(u::text, '（無）')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (365, '解除外部登入', false, SQLERRM);
END $$;

-- 366. 後端不能直接讀寫外部帳號表；異動紀錄記得到綁定與解除（本人），但沒有識別碼與 email
DO $$
DECLARE e_sel text; e_ins text; n int; who text; leak int;
BEGIN
  IF NOT pg_temp.id_ready() OR pg_temp.uid_of('smoke-id-a') IS NULL THEN
    INSERT INTO t_result VALUES (366, '外部帳號表的權限與異動紀錄', NULL, '0141 還沒套用或第 364 項沒建好帳號');
    RETURN;
  END IF;
  e_sel := pg_temp.app('SELECT count(*) FROM auth.external_identity', 'smoke-id-a');
  e_ins := pg_temp.app(format($q$INSERT INTO auth.external_identity (user_id, provider, subject) VALUES (%s, 'google', 'smoke-sub-x')$q$, pg_temp.uid_of('smoke-id-a')), 'smoke-id-a');
  SELECT count(*), min(c.changed_by) INTO n, who FROM core.change_log c
  WHERE c.table_name = 'auth.external_identity' AND (c.row_key ->> 'user_id')::bigint = pg_temp.uid_of('smoke-id-a') AND c.op IN ('I', 'D');
  SELECT count(*) INTO leak FROM core.change_log c
  WHERE c.table_name = 'auth.external_identity' AND (to_jsonb(c)::text LIKE '%smoke-sub-%' OR to_jsonb(c)::text ILIKE '%@smoke.test%');
  INSERT INTO t_result VALUES (366, '後端不能直接讀寫外部帳號表；異動紀錄有綁定與解除，沒有識別碼與 email',
    COALESCE(e_sel LIKE '%permission denied%' AND e_ins LIKE '%permission denied%' AND n = 2 AND who = 'smoke-id-a' AND leak = 0, false),
    format('帶識別碼的紀錄 %s 筆；直接讀「%s」、直接寫「%s」；綁定與解除 %s 筆（%s）', leak, COALESCE(left(e_sel, 20), '（讀得到）'), COALESCE(left(e_ins, 20), '（寫得進）'), n, who));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (366, '外部帳號表的權限與異動紀錄', false, SQLERRM);
END $$;

-- 367. 忘記密碼重設後外部登入一併解除；管理者清掉：編輯者不能、系統管理者可以
DO $$
DECLARE a bigint; e1 text; e_rs text; n1 int; e_no text; n2 int; e_ok text; n3 int; b bigint;
BEGIN
  IF NOT pg_temp.id_ready() OR pg_temp.uid_of('smoke-id-b') IS NULL THEN
    INSERT INTO t_result VALUES (367, '重設密碼解除外部登入', NULL, '0141 還沒套用或第 364 項沒建好帳號');
    RETURN;
  END IF;
  a := pg_temp.uid_of('smoke-id-a'); b := pg_temp.uid_of('smoke-id-b');
  e1 := pg_temp.id_link('smoke-id-a', 'smoke-sub-1');
  INSERT INTO auth.email_token (purpose, token_hash, user_id, expires_at) VALUES ('reset', sha256(convert_to('smoke-id-rs', 'UTF8')), a, now() + interval '1 hour');
  e_rs := pg_temp.app(format($q$SELECT auth.reset_confirm(%L::bytea, '$argon2id$smoke-id')$q$, sha256(convert_to('smoke-id-rs', 'UTF8'))), '');
  SELECT count(*) INTO n1 FROM auth.external_identity WHERE user_id = a;
  e_no := pg_temp.app(format('SELECT admin.identity_clear(%L, %s)', 'smoke-split-e', b), 'smoke-split-e');
  SELECT count(*) INTO n2 FROM auth.external_identity WHERE user_id = b;
  e_ok := pg_temp.app(format('SELECT admin.identity_clear(%L, %s)', 'smoke-split-s', b), 'smoke-split-s');
  SELECT count(*) INTO n3 FROM auth.external_identity WHERE user_id = b;
  INSERT INTO t_result VALUES (367, '重設密碼一併解除外部登入；管理者清掉要有管理帳號的權限',
    COALESCE(e1 IS NULL AND e_rs IS NULL AND n1 = 0 AND e_no IS NOT NULL AND n2 = 1 AND e_ok IS NULL AND n3 = 0, false),
    format('重設後剩 %s 筆；編輯者清「%s」剩 %s、管理者清「%s」剩 %s；綁「%s」、重設「%s」',
           n1, COALESCE(left(e_no, 16), '（沒擋）'), n2, COALESCE(e_ok, '成功'), n3, COALESCE(e1, '成功'), COALESCE(e_rs, '成功')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (367, '重設密碼解除外部登入', false, SQLERRM);
END $$;

-- 368～370. 用 Google 建立檢視者帳號（0142，決策紀錄第 50 條第 5 節）
CREATE FUNCTION pg_temp.gs_ready() RETURNS boolean LANGUAGE sql AS $f$
  SELECT to_regprocedure('auth.identity_signup(text, text, text, boolean, text, text, text, bytea)') IS NOT NULL
$f$;
CREATE FUNCTION pg_temp.gs(n text, sub text, mail text, trusted boolean DEFAULT true) RETURNS text LANGUAGE sql AS $f$
  SELECT pg_temp.app(format('SELECT auth.identity_signup(%L, %L, %L, %L, %L, %L, %L, %L::bytea)', 'google', sub, mail, trusted, n, '冒煙谷歌', 'en',
                            sha256(convert_to('smoke-gs-' || n, 'UTF8'))), '')
$f$;

-- 368. 沒開放不能建；建好只有檢視、沒有密碼、記介面語言、用同一個 Google 找得到；名稱重複擋；24 小時上限
DO $$
DECLARE e_closed text; e1 text; e_name text; e_cap text; e_tab text; u auth.app_user; perms text[]; pw boolean; found bigint; base int; st0 text; st1 text;
BEGIN
  IF NOT pg_temp.gs_ready() THEN
    INSERT INTO t_result VALUES (368, '用 Google 建立帳號', NULL, '0142 還沒套用');
    RETURN;
  END IF;
  UPDATE core.app_setting SET value = 0 WHERE key = 'auth.google_signup_open';
  st0 := auth.identity_signup_state('google', 'smoke-gsub-1', NULL);
  e_closed := pg_temp.gs('smoke-gs1', 'smoke-gsub-1', 'smoke-gs1@smoke.test');
  DELETE FROM auth.external_signup WHERE user_id = pg_temp.uid_of('smoke-gs1');
  UPDATE core.app_setting SET value = 1 WHERE key = 'auth.google_signup_open';
  st1 := auth.identity_signup_state('google', 'smoke-gsub-1', 'smoke-gs1@smoke.test');
  SELECT count(*) INTO base FROM auth.external_signup WHERE created_at > now() - interval '24 hours';
  UPDATE core.app_setting SET max_value = GREATEST(max_value, base + 1), value = base + 1 WHERE key = 'auth.google_signup_daily_max';
  e_name := pg_temp.gs('smoke-split-e', 'smoke-gsub-1', 'smoke-gs1@smoke.test');
  e1 := pg_temp.gs('smoke-gs1', 'smoke-gsub-1', ' Smoke-GS1@smoke.test ');
  e_cap := pg_temp.gs('smoke-gs2', 'smoke-gsub-2', 'smoke-gs2@smoke.test');
  e_tab := pg_temp.app('SELECT count(*) FROM auth.external_signup', 'smoke-gs1');
  UPDATE core.app_setting SET max_value = GREATEST(max_value, base + 20), value = base + 20 WHERE key = 'auth.google_signup_daily_max';
  SELECT * INTO u FROM auth.app_user WHERE username = 'smoke-gs1';
  perms := auth.user_permissions(u.id);
  pw := EXISTS (SELECT 1 FROM auth.password_credential WHERE user_id = u.id);
  found := auth.identity_user('google', 'smoke-gsub-1');
  INSERT INTO t_result VALUES (368, '用 Google 建立帳號：沒開放、滿了不能建；只有檢視、沒有密碼；名稱重複擋',
    COALESCE(st0 = 'closed' AND st1 = 'ok' AND e_closed LIKE '%沒有開放%' AND e_name LIKE '%已有人使用%' AND e1 IS NULL AND e_cap LIKE '%人數已滿%'
             AND e_tab LIKE '%permission denied%' AND perms = ARRAY['view'] AND NOT pw AND found = u.id AND u.email = 'smoke-gs1@smoke.test'
             AND u.locale = 'en' AND NOT u.must_change_password, false),
    format('沒開放「%s」；滿了「%s」；權限 %s；重複「%s」；建立「%s」；密碼 %s；email %s；語言 %s；讀紀錄表「%s」',
           COALESCE(left(e_closed, 8), '（沒擋）'), COALESCE(left(e_cap, 22), '（沒擋）'), perms, COALESCE(left(e_name, 10), '（沒擋）'), COALESCE(e1, '成功'),
           pw, u.email, u.locale, COALESCE(left(e_tab, 17), '（讀得到）')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (368, '用 Google 建立帳號', false, SQLERRM);
END $$;

-- 369. email 有人用不建也不合併；不能擔保的 email 記成待確認（不用先填、確認前不算數）；停用後同一個 Google 不能再建
DO $$
DECLARE e_same text; n_id int; e_un text; s record; st_off text; e_off text;
BEGIN
  IF NOT pg_temp.gs_ready() OR pg_temp.uid_of('smoke-gs1') IS NULL THEN
    INSERT INTO t_result VALUES (369, '用 Google 建立帳號的 email', NULL, '0142 還沒套用或第 368 項沒建好帳號');
    RETURN;
  END IF;
  e_same := pg_temp.gs('smoke-gs3', 'smoke-gsub-3', 'Smoke-GS1@smoke.test', false);
  SELECT count(*) INTO n_id FROM auth.external_identity WHERE subject = 'smoke-gsub-3';
  e_un := pg_temp.gs('smoke-gs4', 'smoke-gsub-4', 'smoke-gs4@smoke.test', false);
  SELECT * INTO s FROM auth.user_email_state(pg_temp.uid_of('smoke-gs4'));
  UPDATE auth.app_user SET status = 'disabled' WHERE username = 'smoke-gs4';
  st_off := auth.identity_signup_state('google', 'smoke-gsub-4', NULL);
  e_off := pg_temp.gs('smoke-gs5', 'smoke-gsub-4', 'smoke-gs5@smoke.test');
  INSERT INTO t_result VALUES (369, '用 Google 建立帳號：email 有人用不建不合併；不能擔保的要確認；停用的不能再建一個',
    COALESCE(e_same LIKE '%已有帳號使用%' AND n_id = 0 AND e_un IS NULL AND s.email IS NULL AND s.pending = 'smoke-gs4@smoke.test' AND NOT s.must_set
             AND st_off = 'bound' AND e_off LIKE '%已經綁定其他使用者%', false),
    format('email 相同「%s」（綁了 %s）；不能擔保的：確認過 %s、待確認 %s；停用後 %s「%s」；建立「%s」',
           COALESCE(left(e_same, 26), '（沒擋）'), n_id, COALESCE(s.email, '（無）'), COALESCE(s.pending, '（無）'), st_off, COALESCE(left(e_off, 16), '（沒擋）'), COALESCE(e_un, '成功')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (369, '用 Google 建立帳號的 email', false, SQLERRM);
END $$;

-- 370. 沒有密碼的第一次用忘記密碼設密碼：綁定保留；第二次重設（已有密碼）：解除
DO $$
DECLARE a bigint; e1 text; n1 int; e2 text; n2 int;
BEGIN
  IF NOT pg_temp.gs_ready() OR pg_temp.uid_of('smoke-gs1') IS NULL THEN
    INSERT INTO t_result VALUES (370, '第一次設密碼保留 Google 綁定', NULL, '0142 還沒套用或第 368 項沒建好帳號');
    RETURN;
  END IF;
  a := pg_temp.uid_of('smoke-gs1');
  INSERT INTO auth.email_token (purpose, token_hash, user_id, expires_at) VALUES ('reset', sha256(convert_to('smoke-gs-r1', 'UTF8')), a, now() + interval '1 hour');
  e1 := pg_temp.app(format($q$SELECT auth.reset_confirm(%L::bytea, '$argon2id$smoke-gs')$q$, sha256(convert_to('smoke-gs-r1', 'UTF8'))), '');
  SELECT count(*) INTO n1 FROM auth.external_identity WHERE user_id = a;
  INSERT INTO auth.email_token (purpose, token_hash, user_id, expires_at) VALUES ('reset', sha256(convert_to('smoke-gs-r2', 'UTF8')), a, now() + interval '1 hour');
  e2 := pg_temp.app(format($q$SELECT auth.reset_confirm(%L::bytea, '$argon2id$smoke-gs2')$q$, sha256(convert_to('smoke-gs-r2', 'UTF8'))), '');
  SELECT count(*) INTO n2 FROM auth.external_identity WHERE user_id = a;
  INSERT INTO t_result VALUES (370, '沒有密碼的第一次設密碼保留 Google 綁定；之後重設照舊解除',
    COALESCE(e1 IS NULL AND n1 = 1 AND e2 IS NULL AND n2 = 0, false),
    format('第一次後剩 %s 筆「%s」；第二次後剩 %s 筆「%s」', n1, COALESCE(e1, '成功'), n2, COALESCE(e2, '成功')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  INSERT INTO t_result VALUES (370, '第一次設密碼保留 Google 綁定', false, SQLERRM);
END $$;

-- 371、372. 編輯頁讀圖層（0143）。範圍取臺中市中心（真實資料，約 500 m）；結果要和 edit.shape 逐列相同
DO $$
DECLARE
  w float8 := 120.6800; s float8 := 24.1375; e float8 := 120.6850; n float8 := 24.1420;
  ls text[] := ARRAY['building', 'water', 'transport', 'landmark_point', 'landmark_area'];
  a_f bigint; m_f bigint; n_all int; bad1 int; bad2 int; lim int := 40; bad_near int; bad_tot int; n_bld int; n_got int; kx float8 := cos(radians(24.13975));
BEGIN
  IF to_regprocedure('edit.shapes_in_view(text[],float8,float8,float8,float8,boolean,integer)') IS NULL THEN
    INSERT INTO t_result VALUES (371, '編輯頁讀圖層', NULL, '0143 還沒套用'); RETURN;
  END IF;
  -- 範圍裡各放一筆已歇業、已合併的（真實資料那裡不一定有）：直接改狀態，最後整個退回
  SET LOCAL session_replication_role = replica;
  SELECT v.feature_id INTO a_f FROM edit.shape v WHERE v.geom && ST_MakeEnvelope(w, s, e, n, 4326) AND v.layer = 'landmark_point' AND v.status = 'active' ORDER BY v.feature_id LIMIT 1;
  SELECT v.feature_id INTO m_f FROM edit.shape v WHERE v.geom && ST_MakeEnvelope(w, s, e, n, 4326) AND v.layer = 'landmark_point' AND v.status = 'active' ORDER BY v.feature_id DESC LIMIT 1;
  UPDATE core.feature SET status = 'inactive' WHERE id = a_f;
  UPDATE core.feature SET status = 'merged' WHERE id = m_f;
  SET LOCAL session_replication_role = origin;

  SELECT count(*) INTO n_all FROM edit.shape v WHERE v.geom && ST_MakeEnvelope(w, s, e, n, 4326) AND v.layer = ANY (ls) AND v.status = 'active';
  -- 沒超過上限：和 edit.shape 一樣（兩個方向都比）；勾了與沒勾歇業
  SELECT count(*) INTO bad1 FROM (SELECT in_layer, shape_id, of_feature FROM edit.shapes_in_view(ls, w, s, e, n, false, 100000)) x
    FULL JOIN (SELECT v.layer, v.id, v.feature_id FROM edit.shape v WHERE v.geom && ST_MakeEnvelope(w, s, e, n, 4326) AND v.layer = ANY (ls) AND v.status = 'active') y
      ON y.layer = x.in_layer AND y.id = x.shape_id AND y.feature_id = x.of_feature WHERE x.shape_id IS NULL OR y.id IS NULL;
  SELECT count(*) INTO bad2 FROM (SELECT in_layer, shape_id, of_feature FROM edit.shapes_in_view(ls, w, s, e, n, true, 100000)) x
    FULL JOIN (SELECT v.layer, v.id, v.feature_id FROM edit.shape v WHERE v.geom && ST_MakeEnvelope(w, s, e, n, 4326) AND v.layer = ANY (ls)) y
      ON y.layer = x.in_layer AND y.id = x.shape_id AND y.feature_id = x.of_feature WHERE x.shape_id IS NULL OR y.id IS NULL;
  -- 超過上限：建物剛好留 lim 個、總數是全部、沒留的都不比留下來的近
  CREATE TEMP TABLE t_siv ON COMMIT DROP AS
    SELECT v.id, x.shape_id IS NOT NULL AS kept, x.layer_total,
           GREATEST((ST_XMin(v.geom) - (w + e) / 2) * kx, ((w + e) / 2 - ST_XMax(v.geom)) * kx, ST_YMin(v.geom) - (s + n) / 2, (s + n) / 2 - ST_YMax(v.geom), 0) AS d
    FROM edit.shape v LEFT JOIN edit.shapes_in_view(ARRAY['building'], w, s, e, n, false, lim) x ON x.shape_id = v.id AND x.of_feature = v.feature_id
    WHERE v.geom && ST_MakeEnvelope(w, s, e, n, 4326) AND v.layer = 'building' AND v.status = 'active';
  SELECT count(*), count(*) FILTER (WHERE kept), count(*) FILTER (WHERE kept AND layer_total <> (SELECT count(*) FROM t_siv)),
         count(*) FILTER (WHERE NOT kept AND d < (SELECT max(d) FROM t_siv WHERE kept) - 1e-12)
    INTO n_bld, n_got, bad_tot, bad_near FROM t_siv;
  INSERT INTO t_result VALUES (371, '編輯頁讀圖層：和 edit.shape 逐列相同；超過上限留靠近中心的、回報總數（0143）',
    CASE WHEN n_bld <= lim OR a_f IS NULL OR m_f IS NULL OR a_f = m_f THEN NULL
         ELSE n_all > 0 AND bad1 = 0 AND bad2 = 0 AND n_got = lim AND bad_tot = 0 AND bad_near = 0 END,
    format('範圍內 %s 個；不同 %s、含歇業不同 %s；建物 %s 棟留 %s（上限 %s）、總數不對 %s、該留沒留 %s', n_all, bad1, bad2, n_bld, n_got, lim, bad_tot, bad_near));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (371, '編輯頁讀圖層', false, SQLERRM);
END $$;

-- 372. 機敏的不算進總數；有進階檢視的才算；只有後端能執行
DO $$
DECLARE w float8 := 120.6800; s float8 := 24.1375; e float8 := 120.6850; n float8 := 24.1420;
  f bigint; t0 int; t1 int; t2 int; seen int; perm text;
BEGIN
  IF to_regprocedure('edit.shapes_in_view(text[],float8,float8,float8,float8,boolean,integer)') IS NULL OR to_regprocedure('core.set_actor(text)') IS NULL THEN
    INSERT INTO t_result VALUES (372, '編輯頁讀圖層：機敏', NULL, '0143 還沒套用'); RETURN;
  END IF;
  PERFORM core.set_actor('smoke-p4-ed');
  SELECT max(of_feature), max(layer_total) INTO f, t0 FROM edit.shapes_in_view(ARRAY['building'], w, s, e, n, false);
  INSERT INTO core.feature_sensitive (feature_id) VALUES (f);
  SELECT max(layer_total), count(*) FILTER (WHERE of_feature = f) INTO t1, seen FROM edit.shapes_in_view(ARRAY['building'], w, s, e, n, false);
  PERFORM core.set_actor('smoke-p4-vr');
  SELECT max(layer_total) INTO t2 FROM edit.shapes_in_view(ARRAY['building'], w, s, e, n, false);
  PERFORM set_config('fgis.user', '', true); PERFORM set_config('fgis.sens_scope', '', true);
  SELECT string_agg(r, '、') INTO perm FROM unnest(ARRAY['public', 'fgis_app', 'martin_ro', 'geoserver_rw']) r
    WHERE has_function_privilege(r, 'edit.shapes_in_view(text[],float8,float8,float8,float8,boolean,integer)', 'EXECUTE') <> (r = 'fgis_app');
  INSERT INTO t_result VALUES (372, '編輯頁讀圖層：看不到的機敏圖徵不列、不算進總數；只有後端能執行（0143）',
    COALESCE(f IS NOT NULL AND seen = 0 AND t1 < t0 AND t2 = t0 AND perm IS NULL, false),
    format('原本 %s；標機敏後一般編輯者 %s（列出 %s）、進階檢視 %s；權限不對：%s', t0, t1, seen, t2, COALESCE(perm, '無')));
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('fgis.user', '', true); PERFORM set_config('fgis.sens_scope', '', true);
  INSERT INTO t_result VALUES (372, '編輯頁讀圖層：機敏', false, SQLERRM);
END $$;

-- 373～379 審查流程的草稿快取（0144；決策紀錄第 49 條第 15 點）：每一種編輯操作，套上快取看到的要和整批重做的逐列相同；
--   正式資料或設定改過就不用；衝突時知道是第幾次、可以移除；套上或重做過的交易不能提交；兩個分頁不會互相蓋掉
CREATE FUNCTION pg_temp.has_0144(no int, nm text) RETURNS boolean LANGUAGE plpgsql AS $f$
BEGIN
  IF to_regprocedure('edit.review_load(bigint)') IS NOT NULL THEN RETURN true; END IF;
  INSERT INTO t_result VALUES (no, nm, NULL, '0144 還沒套用'); RETURN false;
END $f$;
-- 存檔一次，照後端的順序：鎖 → 存檔點 → 套快取（要重建就重建）→ 執行 → 收集 → 退回 → 操作與快取一起記。失敗回 {error}
CREATE FUNCTION pg_temp.rcs(actor text, label text, stmts text[]) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE mine jsonb; l jsonb; e jsonb; s text; r jsonb;
BEGIN
  SET LOCAL ROLE fgis_app;
  PERFORM core.set_actor(actor);
  BEGIN
    mine := edit.review_lock();
    BEGIN
      IF mine IS NOT NULL THEN l := edit.review_load((mine ->> 'id')::bigint); END IF;
      IF l ->> 'how' NOT IN ('cache', 'empty') THEN RAISE EXCEPTION '沒有套上快取：%', l; END IF;
      PERFORM edit.review_begin_op();
      FOREACH s IN ARRAY stmts LOOP EXECUTE s; END LOOP;
      SET CONSTRAINTS core.t95_integrity IMMEDIATE;
      SET CONSTRAINTS core.t95_integrity DEFERRED;
      e := edit.review_end_op();
      RAISE EXCEPTION USING ERRCODE = 'P0999';
    EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
    END;
    r := edit.review_save_op(label, (SELECT jsonb_agg(jsonb_build_object('sql', x, 'params', '[]'::jsonb)) FROM unnest(stmts) x), e);
  EXCEPTION WHEN OTHERS THEN
    RESET ROLE; PERFORM core.set_actor('');
    RETURN jsonb_build_object('error', label || '：' || SQLERRM);
  END;
  RESET ROLE; PERFORM core.set_actor('');
  RETURN (e - 'rows') || r || jsonb_build_object('how', l ->> 'how', 'n_rows', jsonb_array_length(e -> 'rows'));
END $f$;
-- 草稿的樣子（套快取或整批重做，讀完退回）：編輯檢視、分類屬性、快取登記的每一列（時間欄位不比）。{how, md5 們}
CREATE FUNCTION pg_temp.rcsnap(actor text, bid bigint, fs bigint[], how text) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE o jsonb := '{}'; l jsonb; r record; s record; h text; n int;
BEGIN
  BEGIN
    SET LOCAL ROLE fgis_app;
    PERFORM core.set_actor(actor);
    IF how = 'load' THEN l := edit.review_load(bid); ELSIF how = 'replay' THEN PERFORM edit.review_replay_as_editor(bid); END IF;
    SELECT md5(string_agg((to_jsonb(v) - 'updated_at')::text, '|' ORDER BY v.id)), count(*) INTO h, n FROM edit.feature v WHERE v.id = ANY (fs);
    o := o || jsonb_build_object('feature', h, 'n_feature', n);
    SELECT md5(string_agg((to_jsonb(v) - 'updated_at')::text || md5(ST_AsEWKB(v.geom)), '|' ORDER BY v.feature_id, v.id, v.role)), count(*) INTO h, n FROM edit.shape v WHERE v.feature_id = ANY (fs);
    o := o || jsonb_build_object('shape', h, 'n_shape', n);
    SELECT md5(string_agg(edit.feature_attrs(x)::text, '|' ORDER BY x)) INTO h FROM unnest(fs) x;
    o := o || jsonb_build_object('attrs', h);
    RESET ROLE;
    FOR r IN SELECT DISTINCT c.tbl FROM core.review_row c WHERE c.batch_id = bid ORDER BY 1 LOOP
      SELECT * INTO s FROM core.review_table_sql(r.tbl);
      EXECUTE format('SELECT md5(string_agg(x.key::text || jsonb_populate_record(t, $2)::text, ''|'' ORDER BY x.key)), count(t.ctid) '
                     'FROM (SELECT key FROM core.review_row WHERE batch_id = $1 AND tbl = %1$L OFFSET 0) x LEFT JOIN core.%1$I t ON %2$s', r.tbl, s.on_sql)
        INTO h, n USING bid, s.no_time;
      o := o || jsonb_build_object('t_' || r.tbl, h || '/' || n);
    END LOOP;
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
            WHEN OTHERS THEN o := jsonb_build_object('error', SQLERRM);
  END;
  RESET ROLE; PERFORM core.set_actor('');
  RETURN jsonb_build_object('l', COALESCE(l ->> 'how', ''), 'o', o);
END $f$;
-- 只讀一次快取的結果（讀完退回：套上的列、防護、這次的底都不留在測試的交易裡）
CREATE FUNCTION pg_temp.rcload(actor text, bid bigint) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE l jsonb;
BEGIN
  BEGIN
    SET LOCAL ROLE fgis_app; PERFORM core.set_actor(actor);
    l := edit.review_load(bid);
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
  END;
  RETURN l;
END $f$;
-- 新編號：這次操作取的第 k 個某表編號
CREATE FUNCTION pg_temp.rcid(r jsonb, t text, k int DEFAULT 1) RETURNS bigint LANGUAGE sql AS $f$
  SELECT (x ->> 1)::bigint FROM jsonb_array_elements(r -> 'ids') WITH ORDINALITY e (x, o) WHERE x ->> 0 = t ORDER BY o OFFSET k - 1 LIMIT 1
$f$;

DO $$
DECLARE
  me text := 'smoke-p4-er'; r jsonb; rs jsonb := '[]'; bid bigint; fs bigint[]; a jsonb; b jsonb; z jsonb; rb jsonb; k text; bad text[] := '{}';
  sq text := 'ST_Transform(ST_MakeEnvelope(%s, %s, %s, %s, 3826), 4326)'; ln text := 'ST_Transform(ST_GeomFromText(%L, 3826), 4326)';
  b1 bigint; b2 bigint; b3 bigint; b4 bigint; b5 bigint; b6 bigint; l1 bigint; l2 bigint; l3 bigint; w1 bigint; ra bigint; rc bigint; n1 bigint; nw bigint; g1 bigint; gw bigint; gn bigint; ge bigint;
  lon float8; lat float8; fl text; info jsonb; tbls text; n_before text; n_after text; steps int; caches int;
BEGIN
  IF NOT pg_temp.has_0144(373, '草稿快取：每種操作') THEN RETURN; END IF;
  -- 正式資料：建物六棟（b2、b3 相鄰；b4、b5 分開）、地標三筆、道路一條、交會的道路兩條
  PERFORM set_config('fgis.source', 'test:smoke', true);
  b1 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙快一', 'STR.BLD', %s, 'footprint')$q$, format(sq, 151000, 2441000, 151020, 2441020)));
  b2 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙快二', 'STR.BLD', %s, 'footprint')$q$, format(sq, 151100, 2441000, 151120, 2441020)));
  b3 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (type_code, new_geom, new_role) VALUES ('STR.BLD', %s, 'footprint')$q$, format(sq, 151120, 2441000, 151140, 2441020)));
  b4 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙快四', 'STR.BLD', %s, 'footprint')$q$, format(sq, 151200, 2441000, 151220, 2441020)));
  b5 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (type_code, new_geom, new_role) VALUES ('STR.BLD', %s, 'footprint')$q$, format(sq, 151240, 2441000, 151260, 2441020)));
  b6 := pg_temp.app_ins(format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙快六', 'STR.BLD', %s, 'footprint')$q$, format(sq, 151300, 2441000, 151320, 2441020)));
  l1 := pg_temp.lm('冒煙快地一', 151010, 2441010);
  l2 := pg_temp.lm('冒煙快地二', 151012, 2441012);
  l3 := pg_temp.lm('冒煙快地三', 151400, 2441400);
  ra := pg_temp.jx_road('冒煙快甲路', 'TRN.9420600.LV2', 'LINESTRING(151500 2442500, 152500 2442500)', pg_temp.box(151500, 2442490, 152500, 2442510));
  rc := pg_temp.jx_road('冒煙快乙路', 'TRN.9420600.LV3', 'LINESTRING(152000 2442000, 152000 2443000)', pg_temp.box(151992, 2442000, 152008, 2443000));
  SET CONSTRAINTS core.t95_integrity IMMEDIATE;
  SET CONSTRAINTS core.t95_integrity DEFERRED;
  SELECT ST_X(p), ST_Y(p) INTO lon, lat FROM ST_Transform(ST_SetSRID(ST_MakePoint(152000, 2442500), 3826), 4326) p;
  SELECT id::text INTO fl FROM core.type_attr_def WHERE type_code = 'STR.BLD' AND code = 'floors_above';
  g1 := pg_temp.wgeom(b1, 'footprint');
  UPDATE core.app_setting SET value = 1 WHERE key = 'review.required';
  n_before := (SELECT md5(string_agg(t::text, '|' ORDER BY t.id)) FROM core.feature t WHERE t.id = ANY (ARRAY[b1, b2, b3, b4, b5, b6, l1, l2, l3, ra, rc]));

  r := pg_temp.rcs(me, '改名、簡稱、英文名', ARRAY[format($q$UPDATE edit.feature SET name = '冒煙快一改', short_name = '快一', name_en = 'Fast 1', base_version = version WHERE id = %s$q$, b1)]); rs := rs || r;
  r := pg_temp.rcs(me, '新增建物', ARRAY[format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙快新', 'STR.BLD', %s, 'footprint')$q$, format(sq, 151600, 2441000, 151620, 2441020))]); rs := rs || r;
  n1 := pg_temp.rcid(r, 'feature');
  r := pg_temp.rcs(me, '移動形狀', ARRAY[format($q$UPDATE edit.shape SET geom = ST_Translate(geom, 0.000003, 0), base_version = version WHERE id = %s AND feature_id = %s$q$, g1, b1)]); rs := rs || r;
  r := pg_temp.rcs(me, '改剛新增的', ARRAY[format($q$UPDATE edit.feature SET name = '冒煙快新改', base_version = version WHERE id = %s$q$, n1)]); rs := rs || r;
  r := pg_temp.rcs(me, '屬性', ARRAY[format($q$SELECT set_config('fgis.reason', '編輯：修改屬性', true)$q$), format('SELECT edit.patch_class_attrs(%s, %L, %L::jsonb, %L::jsonb)', b1, 'STR.BLD', jsonb_build_object(fl, 7), '{}')]); rs := rs || r;
  r := pg_temp.rcs(me, '換分類（固定版本號，第 375 項用）', ARRAY[format($q$UPDATE edit.feature SET type_code = 'STR.BLD.HIGHRISE', base_version = %s WHERE id = %s$q$, pg_temp.ver(b6), b6)]); rs := rs || r;
  r := pg_temp.rcs(me, '坐落於', ARRAY[format($q$UPDATE edit.feature SET located_in = %s, base_version = version WHERE id = %s$q$, b1, l1)]); rs := rs || r;
  r := pg_temp.rcs(me, '收進群組', ARRAY[format('SELECT edit.set_group(%s, %s, true, %s, (SELECT version FROM edit.feature WHERE id = %s))', l3, l1, l3, l3)]); rs := rs || r;
  r := pg_temp.rcs(me, '標為重複', ARRAY[format('SELECT edit.mark_duplicate(%s, (SELECT version FROM edit.feature WHERE id = %s), %s)', l2, l2, l1)]); rs := rs || r;
  r := pg_temp.rcs(me, '標成機敏', ARRAY[format('SELECT edit.set_feature_sensitive(%L, %s, true)', me, l3)]); rs := rs || r;
  r := pg_temp.rcs(me, '加出入口', ARRAY[format($q$INSERT INTO edit.shape (feature_id, feature_base_version, role, geom) SELECT %1$s, version, 'entrance', ST_Transform(ST_SetSRID(ST_MakePoint(151005, 2441005), 3826), 4326) FROM edit.feature WHERE id = %1$s$q$, l1)]); rs := rs || r;
  ge := pg_temp.rcid(r, 'geom');
  r := pg_temp.rcs(me, '拿掉出入口', ARRAY[format('SELECT edit.remove_shape(%s, (SELECT version FROM edit.feature WHERE id = %s), %s, (SELECT version FROM edit.shape WHERE id = %s LIMIT 1))', l1, l1, ge, ge)]); rs := rs || r;
  r := pg_temp.rcs(me, '合併面', ARRAY[format('SELECT edit.shape_merge_area(%s, x.id, x.version, %s, y.id, y.version) FROM edit.shape x, edit.shape y WHERE x.feature_id = %s AND y.feature_id = %s', b2, b3, b2, b3)]); rs := rs || r;
  r := pg_temp.rcs(me, '併成多塊', ARRAY[format('SELECT edit.shape_collect(%s, x.id, x.version, %s, y.id, y.version) FROM edit.shape x, edit.shape y WHERE x.feature_id = %s AND y.feature_id = %s', b4, b5, b4, b5)]); rs := rs || r;
  -- 建物不限面數（0079）：上一步是把 b5 的面整個搬過來，b4 有兩個面，這裡把後一個整個拆出去
  r := pg_temp.rcs(me, '拆開', ARRAY[format($q$SELECT edit.shape_split(%s, (SELECT version FROM edit.feature WHERE id = %s), (SELECT jsonb_build_array(jsonb_build_object('geomId', x.id, 'version', x.version, 'parts', '[1]'::jsonb)) FROM edit.shape x WHERE x.feature_id = %s AND x.id = (SELECT max(y.id) FROM edit.shape y WHERE y.feature_id = %s)))$q$, b4, b4, b4, b4)]); rs := rs || r;
  r := pg_temp.rcs(me, '新增道路線', ARRAY[format($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙快線', 'TRN.9420600', %s, 'centerline')$q$, format(ln, 'MULTILINESTRING((153000 2441000, 153200 2441000))'))]); rs := rs || r;
  w1 := pg_temp.rcid(r, 'feature'); gw := pg_temp.rcid(r, 'geom');
  r := pg_temp.rcs(me, '截斷', ARRAY[format('SELECT edit.shape_cut(%s, %s, (SELECT version FROM edit.shape WHERE id = %s LIMIT 1), %s, %s)', w1, gw, gw,
         format(ln, 'MULTILINESTRING((153000 2441000, 153100 2441000))'), format(ln, 'MULTILINESTRING((153100 2441000, 153200 2441000))'))]); rs := rs || r;
  nw := pg_temp.rcid(r, 'feature'); gn := pg_temp.rcid(r, 'geom');
  r := pg_temp.rcs(me, '接合', ARRAY[format('SELECT edit.shape_join(%s, %s, (SELECT version FROM edit.shape WHERE id = %s LIMIT 1), %s, %s, (SELECT version FROM edit.shape WHERE id = %s LIMIT 1), %s, (SELECT version FROM edit.feature WHERE id = %s), (SELECT version FROM edit.feature WHERE id = %s))',
         w1, gw, gw, nw, gn, gn, format(ln, 'MULTILINESTRING((153000 2441000, 153100 2441000, 153200 2441000))'), w1, nw)]); rs := rs || r;
  r := pg_temp.rcs(me, '切路口', ARRAY[format('SELECT edit.cut_junction(%s, %s)', lon, lat)]); rs := rs || r;
  r := pg_temp.rcs(me, '刪剛新增的', ARRAY[format($q$UPDATE edit.feature SET status = 'demolished', base_version = version WHERE id = %s$q$, n1)]); rs := rs || r;

  SELECT count(*), count(*) FILTER (WHERE x ->> 'how' = 'cache') INTO steps, caches FROM jsonb_array_elements(rs) x;
  SELECT array_agg(COALESCE(x ->> 'error', '寫到沒登記的表 ' || (x ->> 'unsaved'))) INTO bad FROM jsonb_array_elements(rs) x WHERE x ? 'error' OR x -> 'unsaved' <> '[]';
  SELECT id INTO bid FROM core.review_batch WHERE editor = me AND kind = 'edit' AND status = 'draft';
  SELECT array_agg(DISTINCT f) INTO fs FROM core.review_op o, unnest(o.features) f WHERE o.batch_id = bid;
  SELECT string_agg(tbl || ' ' || n, '、' ORDER BY tbl) INTO tbls FROM (SELECT tbl, count(*) AS n FROM core.review_row WHERE batch_id = bid GROUP BY tbl) t;
  a := pg_temp.rcsnap(me, bid, fs, 'load');
  b := pg_temp.rcsnap(me, bid, fs, 'replay');
  z := pg_temp.rcsnap(me, bid, fs, 'none');   -- 對照：正式資料的樣子要和草稿不同（否則上面兩個相同沒有意義）
  rb := pg_temp.imp(me, format('SELECT edit.review_rebuild(%s)', bid));
  n_after := (SELECT md5(string_agg(t::text, '|' ORDER BY t.id)) FROM core.feature t WHERE t.id = ANY (ARRAY[b1, b2, b3, b4, b5, b6, l1, l2, l3, ra, rc]));
  PERFORM set_config('t.rc_b6', b6::text, true);
  PERFORM set_config('t.rc_bid', bid::text, true);
  INSERT INTO t_result VALUES (373, '草稿快取：20 種操作，套上快取看到的和整批重做的逐列相同；正式資料不變（0144）',
    COALESCE(bad IS NULL AND steps = 20 AND caches = 19 AND a ->> 'l' = 'cache' AND NOT a -> 'o' ? 'error' AND a -> 'o' = b -> 'o' AND a -> 'o' -> 'shape' <> z -> 'o' -> 'shape'
             AND a -> 'o' -> 'feature' <> z -> 'o' -> 'feature' AND rb ->> 'how' = 'cache' AND rb ->> 'differs' = '0' AND n_before = n_after, false),
    format('%s 次操作（%s 次建立在快取上）；問題 %s；不同的 %s；讀取 %s %s；重做比對 %s；正式資料%s；存了 %s', steps, caches, COALESCE(array_to_string(bad, '｜'), '無'),
           COALESCE((SELECT string_agg(x.key, '、') FROM jsonb_each(a -> 'o') x WHERE x.value IS DISTINCT FROM b -> 'o' -> x.key), '無'), a ->> 'l', a -> 'o' ->> 'error',
           rb, CASE WHEN n_before = n_after THEN '沒變' ELSE '變了' END, tbls));
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
EXCEPTION WHEN OTHERS THEN
  RESET ROLE;
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (373, '草稿快取：每種操作', false, SQLERRM);
END $$;

-- 374. 套上或重做過的交易不能提交；核可照舊寫得進去（第 355 項）
DO $$
DECLARE bid bigint := NULLIF(current_setting('t.rc_bid', true), '')::bigint; e_load text; e_replay text; h jsonb; g0 int; g1 int;
BEGIN
  IF NOT pg_temp.has_0144(374, '草稿快取：不能誤提交') THEN RETURN; END IF;
  IF bid IS NULL THEN INSERT INTO t_result VALUES (374, '草稿快取：不能誤提交', NULL, '第 373 項沒有建好'); RETURN; END IF;
  PERFORM pg_temp.imp('smoke-p4-er', format('SELECT edit.review_rebuild(%s)', bid));   -- 第 373 項最後改了系統參數，快取要重建
  BEGIN
    SET LOCAL ROLE fgis_app; PERFORM core.set_actor('smoke-p4-er');
    h := edit.review_load(bid);
    SET CONSTRAINTS ALL IMMEDIATE;
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN e_load := '（提交得了）'; WHEN OTHERS THEN e_load := SQLERRM;
  END;
  RESET ROLE;
  BEGIN
    SET LOCAL ROLE fgis_app; PERFORM core.set_actor('smoke-p4-er');
    PERFORM edit.review_replay(bid);
    SET CONSTRAINTS ALL IMMEDIATE;
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN e_replay := '（提交得了）'; WHEN OTHERS THEN e_replay := SQLERRM;
  END;
  RESET ROLE;
  -- 重建要提交得了（重做的部分已經退回，防護也一起退）
  SELECT count(*) INTO g0 FROM core.review_guard;
  PERFORM pg_temp.imp('smoke-p4-er', format('SELECT edit.review_rebuild(%s)', bid));
  SELECT count(*) INTO g1 FROM core.review_guard;
  PERFORM core.set_actor('');
  INSERT INTO t_result VALUES (374, '草稿快取：套上快取或整批重做過的交易不能提交；重建可以（0144）',
    COALESCE(h ->> 'how' = 'cache' AND e_load LIKE '草稿的內容不能直接寫進正式資料%' AND e_replay LIKE '草稿的內容不能直接寫進正式資料%' AND g1 = g0, false),
    format('套快取 %s「%s」；重做「%s」；重建留下的防護 %s 列', h, e_load, e_replay, g1 - g0));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE; PERFORM core.set_actor('');
  INSERT INTO t_result VALUES (374, '草稿快取：不能誤提交', false, SQLERRM);
END $$;

-- 375. 設定改過 → 要重建；別人改了草稿動到的那一筆 → 要重建，重建後是衝突（第幾次）、不能送審；移除那一次起的修改後又能用；別人改無關的不影響
DO $$
DECLARE bid bigint := NULLIF(current_setting('t.rc_bid', true), '')::bigint; b6 bigint := NULLIF(current_setting('t.rc_b6', true), '')::bigint; me text := 'smoke-p4-er';
        h_set text; h_ok text; h_other text; h_chg jsonb; rb jsonb; h_conf jsonb; e_sub text; js jsonb; dr jsonb; h_end text; e_big text; e_oth text; n int; first_seq int; oth bigint;
BEGIN
  IF NOT pg_temp.has_0144(375, '草稿快取：過期與衝突') THEN RETURN; END IF;
  IF bid IS NULL THEN INSERT INTO t_result VALUES (375, '草稿快取：過期與衝突', NULL, '第 373 項沒有建好'); RETURN; END IF;
  oth := pg_temp.lm('冒煙快無關', 151800, 2441800);
  UPDATE core.type_role_rule SET role = role WHERE false;   -- 沒改到列也算改過（陳述式觸發器）：多重建一次無妨
  h_set := pg_temp.rcsnap(me, bid, '{}', 'load') ->> 'l';
  PERFORM pg_temp.imp(me, format('SELECT edit.review_rebuild(%s)', bid));
  h_ok := pg_temp.rcsnap(me, bid, '{}', 'load') ->> 'l';
  UPDATE core.feature SET name_en = 'Someone else' WHERE id = oth;
  h_other := pg_temp.rcsnap(me, bid, '{}', 'load') ->> 'l';
  -- 別人（開關關著時直接寫）改了 b6：草稿第 6 次操作動到它
  PERFORM pg_temp.app(format($q$UPDATE edit.feature SET name = '冒煙快別人改', base_version = version WHERE id = %s$q$, b6), 'smoke.imp2');
  h_chg := pg_temp.rcload(me, bid);
  rb := pg_temp.imp(me, format('SELECT edit.review_rebuild(%s)', bid));
  h_conf := pg_temp.rcload(me, bid);
  js := pg_temp.imp(me, 'SELECT edit.review_mine()');
  BEGIN
    PERFORM pg_temp.imp(me, format('SELECT edit.review_submit(%s, NULL)', bid)); e_sub := '（送出了）';
  EXCEPTION WHEN OTHERS THEN e_sub := SQLERRM;
  END;
  BEGIN PERFORM pg_temp.imp(me, format('SELECT edit.review_drop_from(%s, 999)', bid)); e_big := '（沒擋）'; EXCEPTION WHEN OTHERS THEN e_big := SQLERRM; END;
  BEGIN PERFORM pg_temp.imp('smoke.imp1', format('SELECT edit.review_drop_from(%s, 1)', bid)); e_oth := '（沒擋）'; EXCEPTION WHEN OTHERS THEN e_oth := SQLERRM; END;
  first_seq := (rb ->> 'seq')::int;
  dr := pg_temp.imp(me, format('SELECT edit.review_drop_from(%s, %s)', bid, first_seq));
  SELECT count(*) INTO n FROM core.review_op WHERE batch_id = bid;
  PERFORM pg_temp.imp(me, format('SELECT edit.review_rebuild(%s)', bid));
  h_end := pg_temp.rcsnap(me, bid, '{}', 'load') ->> 'l';
  INSERT INTO t_result VALUES (375, '草稿快取：設定或那一筆改過就重建；衝突指出第幾次、擋送審、可以移除；無關的修改不影響（0144）',
    COALESCE(h_set = 'stale' AND h_ok = 'cache' AND h_other = 'cache' AND h_chg ->> 'how' = 'stale' AND (h_chg ->> 'changed')::int > 0 AND rb ->> 'how' = 'conflict' AND first_seq = 6
             AND h_conf ->> 'how' = 'conflict' AND (js -> 'conflict' ->> 'seq')::int = first_seq AND e_sub LIKE '第 % 次修改和目前的資料衝突%' AND e_big LIKE '沒有第 999 次%'
             AND e_oth LIKE '沒有這個待審批次%' AND n = first_seq - 1 AND h_end = 'cache', false),
    format('改設定 %s → 重建 %s；無關的 %s；別人改 %s；重建 %s；再讀 %s；送審「%s」；移除不存在的「%s」、別人移除「%s」；剩 %s 次 → %s', h_set, h_ok, h_other, h_chg, rb, h_conf, e_sub, e_big, e_oth, n, h_end));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE; PERFORM core.set_actor('');
  INSERT INTO t_result VALUES (375, '草稿快取：過期與衝突', false, SQLERRM);
END $$;

-- 376. 兩個分頁：都以同一份草稿為底存檔，後一個擋下；同一列改兩次，正式資料的樣子（base）留第一次的；寫到沒登記的表就不存快取
DO $$
DECLARE me text := 'smoke.imp2'; b bigint; e1 jsonb; r2 jsonb; e_tab text; b_real text; b_kept text; un jsonb; bid bigint; r3 jsonb; h_un jsonb; stm jsonb := '[{"sql": "SELECT 1", "params": []}]'; old jsonb;
BEGIN
  IF NOT pg_temp.has_0144(376, '草稿快取：兩個分頁') THEN RETURN; END IF;
  b := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙快分頁', 'STR.BLD', ST_Transform(ST_MakeEnvelope(151900, 2441000, 151920, 2441020, 3826), 4326), 'footprint')$q$);
  UPDATE core.app_setting SET value = 1 WHERE key = 'review.required';
  old := pg_temp.imp(me, 'SELECT edit.review_mine()');
  IF old IS NOT NULL THEN PERFORM pg_temp.imp(me, format('SELECT edit.review_discard(%s)', old ->> 'id')); END IF;
  -- 甲分頁：開始存（底是空的），還沒記；乙分頁先存完
  BEGIN
    SET LOCAL ROLE fgis_app; PERFORM core.set_actor(me);
    PERFORM edit.review_begin_op();
    EXECUTE format($q$UPDATE edit.feature SET name = '甲', base_version = version WHERE id = %s$q$, b);
    e1 := edit.review_end_op();
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
  END;
  RESET ROLE;
  r2 := pg_temp.rcs(me, '乙分頁', ARRAY[format($q$UPDATE edit.feature SET name = '乙', base_version = version WHERE id = %s$q$, b)]);
  BEGIN
    PERFORM pg_temp.imp(me, format('SELECT edit.review_save_op(%L, %L::jsonb, %L::jsonb)', '甲分頁', stm, e1)); e_tab := '（沒擋）';
  EXCEPTION WHEN OTHERS THEN e_tab := SQLERRM;
  END;
  r3 := pg_temp.rcs(me, '再改一次', ARRAY[format($q$UPDATE edit.feature SET name = '乙二', base_version = version WHERE id = %s$q$, b)]);
  bid := (r2 ->> 'batch')::bigint;
  SET LOCAL "TimeZone" = 'UTC';
  SELECT md5(t::text) INTO b_real FROM core.feature t WHERE t.id = b;
  SELECT base INTO b_kept FROM core.review_row WHERE batch_id = bid AND tbl = 'feature' AND key = ARRAY[b::text];
  -- 寫到沒登記的表（用擁有者身分改一個設定表）
  BEGIN
    PERFORM core.set_actor(me);
    PERFORM edit.review_load(bid);
    PERFORM edit.review_begin_op();
    UPDATE core.data_source SET title = title WHERE code = (SELECT min(code) FROM core.data_source);
    un := edit.review_end_op();
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
  END;
  PERFORM pg_temp.imp(me, format('SELECT edit.review_save_op(%L, %L::jsonb, %L::jsonb)', '沒登記', stm, un));
  h_un := pg_temp.rcload(me, bid);
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (376, '草稿快取：兩個分頁同時存，後一個擋下；同一列改兩次仍記正式資料的樣子；寫到沒登記的表就不存快取（0144）',
    COALESCE(r2 ->> 'seq' = '1' AND e_tab LIKE '你的草稿在別的分頁改過了%' AND r3 ->> 'how' = 'cache' AND r3 ->> 'seq' = '2' AND b_kept = b_real
             AND un -> 'unsaved' = '["core.data_source"]' AND h_un ->> 'how' = 'replay', false),
    format('乙 %s；甲「%s」；再改 %s；base %s；沒登記 %s → %s', COALESCE(r2 ->> 'error', r2 ->> 'seq'), e_tab, COALESCE(r3 ->> 'error', r3 ->> 'how'), CASE WHEN b_kept = b_real THEN '相同' ELSE '不同' END, un -> 'unsaved', h_un));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE; PERFORM core.set_actor('');
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (376, '草稿快取：兩個分頁', false, SQLERRM);
END $$;

-- 377. 送審後核可：照操作重做寫入、快取清掉；快取漏了東西時送審的重做比得出來（故意改掉快取裡的一列）
DO $$
DECLARE me text := 'smoke.imp2'; b bigint; r jsonb; bid bigint; s1 jsonb; s2 jsonb; ap jsonb; nm text; left_n int; old jsonb; moved int;
BEGIN
  IF NOT pg_temp.has_0144(377, '草稿快取：送審與核可') THEN RETURN; END IF;
  b := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙快送審', 'STR.BLD', ST_Transform(ST_MakeEnvelope(151950, 2441000, 151970, 2441020, 3826), 4326), 'footprint')$q$);
  UPDATE core.app_setting SET value = 1 WHERE key = 'review.required';
  old := pg_temp.imp(me, 'SELECT edit.review_mine()');
  IF old IS NOT NULL THEN PERFORM pg_temp.imp(me, format('SELECT edit.review_discard(%s)', old ->> 'id')); END IF;
  r := pg_temp.rcs(me, '改名', ARRAY[format($q$UPDATE edit.feature SET name = '冒煙快核可', base_version = version WHERE id = %s$q$, b)]);
  bid := (r ->> 'batch')::bigint;
  -- 線上存檔與送審是不同的交易，時間不同；這裡整個是同一個交易，所以把存檔的時間（含欄位來源裡的 at）改早，比對仍要是 0
  UPDATE core.review_row SET val = regexp_replace(val, '20\d\d(-\d\d-\d\d[T ]\d\d:)', '2001\1', 'g')
  WHERE batch_id = bid AND tbl = 'feature' AND val ~ '""at"": ""20\d\d-';
  GET DIAGNOSTICS moved = ROW_COUNT;
  s1 := pg_temp.imp(me, format('SELECT edit.review_submit(%s, NULL)', bid));
  PERFORM pg_temp.imp(me, format('SELECT edit.review_withdraw(%s)', bid));
  UPDATE core.review_row SET val = replace(val, '冒煙快核可', '冒煙快漏掉') WHERE batch_id = bid AND tbl = 'feature';
  s2 := pg_temp.imp(me, format('SELECT edit.review_submit(%s, NULL)', bid));
  ap := pg_temp.imp('smoke.rev', format('SELECT edit.review_approve(%s)', bid));
  SELECT name INTO nm FROM core.feature WHERE id = b;
  SELECT count(*) INTO left_n FROM core.review_row WHERE batch_id = bid;
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (377, '草稿快取：送審時完整重做比對（一樣＝0、改壞＝1）；核可照操作寫入、快取清掉（0144）',
    COALESCE(s1 ->> 'status' = 'submitted' AND s1 ->> 'cacheDiffers' = '0' AND s2 ->> 'cacheDiffers' = '1' AND ap ->> 'ok' = 'true' AND moved = 1 AND nm = '冒煙快核可' AND left_n = 0, false),
    format('存檔 %s；時間改早 %s 列；送審 %s、不同 %s；快取改壞後不同 %s；核可 %s；名稱 %s；剩 %s 列', COALESCE(r ->> 'error', '成功'), moved, s1 ->> 'status', s1 ->> 'cacheDiffers', s2 ->> 'cacheDiffers', ap ->> 'ok', nm, left_n));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE; PERFORM core.set_actor('');
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (377, '草稿快取：送審與核可', false, SQLERRM);
END $$;

-- 378. 權限：別的編輯者讀不到、審查者可以；內部函式後端不能直接執行；表不能直接讀寫；登記的表都掛了收集觸發器
DO $$
DECLARE r jsonb; bid bigint; e_oth text; h_rev text; fn text; tb text; tg text; b bigint; old jsonb;
BEGIN
  IF NOT pg_temp.has_0144(378, '草稿快取：權限') THEN RETURN; END IF;
  b := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙快權限', 'STR.BLD', ST_Transform(ST_MakeEnvelope(151980, 2441000, 152000, 2441020, 3826), 4326), 'footprint')$q$);
  UPDATE core.app_setting SET value = 1 WHERE key = 'review.required';
  old := pg_temp.imp('smoke.imp2', 'SELECT edit.review_mine()');
  IF old IS NOT NULL THEN PERFORM pg_temp.imp('smoke.imp2', format('SELECT edit.review_discard(%s)', old ->> 'id')); END IF;
  r := pg_temp.rcs('smoke.imp2', '改名', ARRAY[format($q$UPDATE edit.feature SET name = '冒煙快權限改', base_version = version WHERE id = %s$q$, b)]);
  bid := (r ->> 'batch')::bigint;
  BEGIN PERFORM pg_temp.rcload('smoke.imp1', bid); e_oth := '（沒擋）'; EXCEPTION WHEN OTHERS THEN e_oth := SQLERRM; END;
  h_rev := pg_temp.rcsnap('smoke.rev', bid, ARRAY[b], 'load') ->> 'l';
  SELECT string_agg(p.oid::regprocedure::text, '、') INTO fn FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'core' AND (p.proname LIKE 'review\_%' OR p.proname LIKE '\_review\_%') AND p.proname NOT IN ('review_on', 'review_inline') AND has_function_privilege('fgis_app', p.oid, 'EXECUTE');
  SELECT string_agg(t, '、') INTO tb FROM unnest(ARRAY['review_row', 'review_touch', 'review_guard', 'review_epoch']) t
  WHERE has_table_privilege('fgis_app', 'core.' || t, 'SELECT') OR has_table_privilege('fgis_app', 'core.' || t, 'INSERT') OR has_table_privilege('martin_ro', 'core.' || t, 'SELECT');
  SELECT string_agg(x.tbl, '、') INTO tg FROM core.review_tables() x
  WHERE NOT EXISTS (SELECT 1 FROM pg_trigger t WHERE t.tgrelid = ('core.' || x.tbl)::regclass AND t.tgname = 'zz_review_touch' AND t.tgenabled = 'O');
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (378, '草稿快取：別的編輯者讀不到、審查者可以；內部函式與表後端不能直接用（0144）',
    COALESCE(r ->> 'error' IS NULL AND e_oth LIKE '沒有這個待審批次%' AND h_rev = 'cache' AND fn IS NULL AND tb IS NULL AND tg IS NULL, false),
    format('存檔 %s；別人「%s」；審查者 %s；多給權限的函式 %s、表 %s；沒掛觸發器 %s', COALESCE(r ->> 'error', '成功'), e_oth, h_rev, COALESCE(fn, '無'), COALESCE(tb, '無'), COALESCE(tg, '無')));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE; PERFORM core.set_actor('');
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (378, '草稿快取：權限', false, SQLERRM);
END $$;

-- 379. 結束的批次、匯入的批次、核可的鎖：核可前先拿編輯者的草稿鎖（否則和編輯者的讀取互鎖）；已核可的讀起來就是沒有草稿、
--      不重建也不記成衝突；匯入的批次讀對照時不佔編輯者的鎖。鎖看 pg_locks：這個測試專用的帳號，前面的項目沒有拿過
CREATE FUNCTION pg_temp.rc_locked(ed text) RETURNS boolean LANGUAGE sql AS $f$
  SELECT EXISTS (SELECT 1 FROM pg_locks l, (SELECT hashtextextended('fgis.review:' || ed, 0) AS h) k WHERE l.locktype = 'advisory' AND l.pid = pg_backend_pid()
    AND l.granted AND l.objsubid = 1 AND ((l.classid::bigint << 32) | l.objid::bigint) = k.h)
$f$;
DO $$
DECLARE me text := 'smoke.rclock'; b bigint; bid bigint; ib bigint; ap jsonb; l0 boolean; l2 boolean; h_imp jsonb; h_end jsonb; rb jsonb; e_sub text; ce text; al boolean;
BEGIN
  IF NOT pg_temp.has_0144(379, '草稿快取：結束的批次與鎖') THEN RETURN; END IF;
  INSERT INTO auth.app_user (username, display_name) VALUES (me, '冒煙快取鎖');
  PERFORM pg_temp.as_editor(ARRAY[me]);
  b := pg_temp.app_ins($q$INSERT INTO edit.feature (name, type_code, new_geom, new_role) VALUES ('冒煙快鎖', 'STR.BLD', ST_Transform(ST_MakeEnvelope(152050, 2441000, 152070, 2441020, 3826), 4326), 'footprint')$q$);
  UPDATE core.app_setting SET value = 1 WHERE key = 'review.required';
  -- 批次與操作直接建（不經存檔：存檔本身會拿鎖）；改英文名稱：只動 core.feature，沒有新編號要記
  INSERT INTO core.review_batch (editor, status, submitted_at) VALUES (me, 'submitted', now()) RETURNING id INTO bid;
  INSERT INTO core.review_op (batch_id, seq, label, stmts, ids, features) VALUES (bid, 1, '改名',
    jsonb_build_array(jsonb_build_object('sql', format($q$UPDATE edit.feature SET name_en = 'Lock', base_version = version WHERE id = %s$q$, b), 'params', '[]'::jsonb)), '[]', ARRAY[b]);
  INSERT INTO core.review_batch (editor, kind, status, submitted_at) VALUES (me, 'import', 'submitted', now()) RETURNING id INTO ib;
  l0 := pg_temp.rc_locked(me);
  BEGIN   -- 匯入：回 replay、沒有拿鎖（在同一個子交易裡看，退回後鎖也會放開）
    SET LOCAL ROLE fgis_app; PERFORM core.set_actor('smoke.rev');
    h_imp := edit.review_load(ib);
    al := pg_temp.rc_locked(me);
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
  END;
  RESET ROLE;
  ap := pg_temp.imp('smoke.rev', format('SELECT edit.review_approve(%s)', bid));
  l2 := pg_temp.rc_locked(me);
  h_end := pg_temp.rcload(me, bid);
  rb := pg_temp.imp(me, format('SELECT edit.review_rebuild(%s)', bid));
  SELECT cache_error INTO ce FROM core.review_batch WHERE id = bid;
  BEGIN PERFORM pg_temp.imp(me, format('SELECT edit.review_submit(%s, NULL)', bid)); e_sub := '（送出了）'; EXCEPTION WHEN OTHERS THEN e_sub := SQLERRM; END;
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (379, '草稿快取：核可先拿草稿的鎖；已核可的當成沒有草稿、不重建；匯入的批次不佔編輯者的鎖（0144）',
    COALESCE(NOT l0 AND h_imp ->> 'how' = 'replay' AND NOT al AND ap ->> 'ok' = 'true' AND l2 AND h_end ->> 'how' = 'closed' AND rb ->> 'how' = 'closed' AND ce IS NULL
             AND e_sub LIKE '這一批現在不能這樣處理%', false),
    format('一開始有鎖 %s；匯入 %s、有鎖 %s；核可 %s、有鎖 %s；核可後讀 %s、重建 %s、衝突 %s；再送審「%s」', l0, h_imp ->> 'how', al, COALESCE(ap ->> 'error', ap ->> 'ok'), l2, h_end, rb, COALESCE(ce, '無'), e_sub));
EXCEPTION WHEN OTHERS THEN
  RESET ROLE; PERFORM core.set_actor('');
  UPDATE core.app_setting SET value = 0 WHERE key = 'review.required';
  INSERT INTO t_result VALUES (379, '草稿快取：結束的批次與鎖', false, SQLERRM);
END $$;

-- 380. 還原備份不會漏東西（0145）：pg_restore 還原時 search_path 是空的，定義裡沒帶 schema 的運算子（幾何的 IS DISTINCT FROM、
--      NULLIF、CASE x WHEN）會找不到而被略過。這裡同樣用空的 search_path，把觸發器的 WHEN、view、CHECK、有條件或算式的索引
--      照匯出的定義重建一遍（建在暫存表上，不鎖原本的表）；另外確認 t76_shape_width 還在、有啟用
DO $$
DECLARE r record; bad text; n_t int := 0; n_v int := 0; n_c int := 0; n_i int := 0; has_t boolean; path text := current_setting('search_path');
BEGIN
  SELECT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'core.geom'::regclass AND tgname = 't76_shape_width' AND tgenabled = 'O') INTO has_t;
  PERFORM set_config('search_path', '', true);
  FOR r IN
    WITH ours AS (
      SELECT c.oid, c.relkind, c.oid::regclass::text AS tbl FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
        AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid AND d.deptype = 'e'))
    SELECT 't' AS k, o.tbl, format('觸發器 %s.%s', o.tbl, t.tgname) AS nm, pg_get_triggerdef(t.oid) AS def
    FROM pg_trigger t JOIN ours o ON o.oid = t.tgrelid WHERE NOT t.tgisinternal AND t.tgqual IS NOT NULL
    UNION ALL
    SELECT 'v', o.tbl, 'view ' || o.tbl, pg_get_viewdef(o.oid) FROM ours o WHERE o.relkind IN ('v', 'm')
    UNION ALL
    SELECT 'c', o.tbl, format('CHECK %s.%s', o.tbl, x.conname), pg_get_constraintdef(x.oid)
    FROM pg_constraint x JOIN ours o ON o.oid = x.conrelid WHERE x.contype = 'c'
    UNION ALL
    SELECT 'i', o.tbl, '索引 ' || i.indexrelid::regclass::text, pg_get_indexdef(i.indexrelid)
    FROM pg_index i JOIN ours o ON o.oid = i.indrelid WHERE i.indexprs IS NOT NULL OR i.indpred IS NOT NULL
  LOOP
    BEGIN
      IF r.k = 'v' THEN
        n_v := n_v + 1;
        EXECUTE 'CREATE TEMP VIEW t_rp AS ' || r.def;
        EXECUTE 'DROP VIEW pg_temp.t_rp';
      ELSE
        EXECUTE format('CREATE TEMP TABLE t_rp (LIKE %s)', r.tbl);
        IF r.k = 'c' THEN
          n_c := n_c + 1;
          EXECUTE 'ALTER TABLE pg_temp.t_rp ADD ' || r.def;
        ELSE
          IF r.k = 't' THEN n_t := n_t + 1; ELSE n_i := n_i + 1; END IF;
          IF pg_temp.count_in(r.def, ' ON ' || r.tbl || ' ') <> 1 THEN RAISE EXCEPTION '定義的樣子和預期不同，沒檢查到'; END IF;
          EXECUTE replace(r.def, ' ON ' || r.tbl || ' ', ' ON pg_temp.t_rp ');
        END IF;
        EXECUTE 'DROP TABLE pg_temp.t_rp';
      END IF;
    EXCEPTION WHEN OTHERS THEN
      bad := concat_ws('；', bad, r.nm || '：' || SQLERRM);
    END;
  END LOOP;
  PERFORM set_config('search_path', path, true);
  INSERT INTO t_result VALUES (380, '還原備份不會漏東西：觸發器的 WHEN、view、CHECK、索引在空的 search_path 也建得起來（0145）',
    has_t AND bad IS NULL AND n_t > 0 AND n_v > 0 AND n_c > 0 AND n_i > 0,
    format('觸發器 %s、view %s、CHECK %s、索引 %s；t76_shape_width %s；建不起來：%s', n_t, n_v, n_c, n_i,
           CASE WHEN has_t THEN '在' ELSE '不見了或沒啟用' END, COALESCE(bad, '無')));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (380, '還原備份不會漏東西', false, SQLERRM);
END $$;

-- 381. 形狀沒變就不重算寬度（0145 換了比較的寫法，時機要和原本一樣）：先把存的寬度改成記號值，
--      存回同樣的形狀（含另外組出來的相同幾何）記號還在；真的改形狀才重算。300 × 20 m → 300 × 60 m：寬 50 m
DO $$
DECLARE f bigint; gs bigint; w_same float8; w_new float8;
BEGIN
  IF NOT pg_temp.has_0051(381, '形狀沒變就不重算寬度') THEN RETURN; END IF;
  f := pg_temp.mkwater('LINESTRING(156000 2451000, 156300 2451000)',
                       'POLYGON((156000 2450990, 156300 2450990, 156300 2451010, 156000 2451010, 156000 2450990))');
  SELECT fg.geom_id INTO gs FROM core.feature_geom fg WHERE fg.feature_id = f AND fg.role = 'surface';
  UPDATE core.feature_shape_width SET width_m = 999 WHERE feature_id = f;
  UPDATE core.geom SET geom = geom WHERE id = gs;
  UPDATE core.geom SET geom = ST_GeomFromEWKB(ST_AsEWKB(geom)) WHERE id = gs;
  SELECT width_m INTO w_same FROM core.feature_shape_width WHERE feature_id = f;
  UPDATE core.geom SET geom = pg_temp.w(ST_Multi(ST_GeomFromText(
    'POLYGON((156000 2450970, 156300 2450970, 156300 2451030, 156000 2451030, 156000 2450970))', 3826))) WHERE id = gs;
  SELECT width_m INTO w_new FROM core.feature_shape_width WHERE feature_id = f;
  INSERT INTO t_result VALUES (381, '形狀沒變就不重算寬度，改了才算（0145）',
    COALESCE(w_same = 999 AND abs(w_new - 50) < 0.01, false),
    format('存回同樣的形狀後 %s（記號 999）；改形狀後 %s m（要 50）', w_same, round(w_new::numeric, 2)));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (381, '形狀沒變就不重算寬度', false, SQLERRM);
END $$;

-- 382. 草稿不標記圖磚（0146）：記操作中、套上或重做草稿的交易一定會退回；一般的修改（核可也是）照樣標記
DO $$
DECLARE a bigint; n_normal int; n_rec int; n_guard int; n_after int;
BEGIN
  IF to_regclass('core.review_guard') IS NULL OR position('0146' IN pg_get_functiondef('tile.trg_dirty()'::regprocedure)) = 0 THEN
    INSERT INTO t_result VALUES (382, '草稿不標記圖磚', NULL, '0146 還沒套用');
    RETURN;
  END IF;
  a := pg_temp.lm('冒煙草稿圖磚', 152000, 2612000);
  DELETE FROM core.review_guard;   -- 前面的項目在同一個交易裡留下的
  DELETE FROM tile.queue;
  UPDATE core.feature SET status = status WHERE id = a;
  SELECT count(*) INTO n_normal FROM tile.queue; DELETE FROM tile.queue;
  PERFORM set_config('fgis.replay_mode', 'record', true);
  UPDATE core.feature SET status = status WHERE id = a;
  PERFORM set_config('fgis.replay_mode', '', true);
  SELECT count(*) INTO n_rec FROM tile.queue; DELETE FROM tile.queue;
  INSERT INTO core.review_guard (batch_id) VALUES (-1);
  UPDATE core.feature SET status = status WHERE id = a;
  DELETE FROM core.review_guard;
  SELECT count(*) INTO n_guard FROM tile.queue; DELETE FROM tile.queue;
  UPDATE core.feature SET status = status WHERE id = a;
  SELECT count(*) INTO n_after FROM tile.queue; DELETE FROM tile.queue;
  INSERT INTO t_result VALUES (382, '草稿的修改不標記圖磚，正式的修改照樣標記（0146）',
    n_normal >= 7 AND n_after = n_normal AND n_rec = 0 AND n_guard = 0,
    format('正式 %s 格；記操作中 %s 格；套上草稿 %s 格；之後的正式修改 %s 格', n_normal, n_rec, n_guard, n_after));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (382, '草稿不標記圖磚', false, SQLERRM);
END $$;

-- 383. 補做時不擋存檔（0146）：計算時佇列那一列沒有上鎖；計算途中又被標記過，做好的不存、留在佇列，下一次再做。
--      把其中一層的函式換成「量鎖、必要時再標記一次」的假函式，量完整段退回。兩條連線真的同時跑另外實測（決策紀錄）
DO $$
DECLARE r1 text; r2 text; c1 int; c2 int; q1 int; q2 int; locked text; lv int;
BEGIN
  IF position('0146' IN COALESCE(obj_description('tile.build_next()'::regprocedure, 'pg_proc'), '')) = 0 THEN
    INSERT INTO t_result VALUES (383, '補做時不擋存檔', NULL, '0146 還沒套用');
    RETURN;
  END IF;
  BEGIN
    EXECUTE $f$CREATE OR REPLACE FUNCTION tile.tile_building(z integer, x integer, y integer) RETURNS bytea LANGUAGE plpgsql VOLATILE AS $x$
      BEGIN
        PERFORM set_config('t.q_lock', (SELECT (q.xmax::text <> '0')::text FROM tile.queue q WHERE (q.z, q.x, q.y) = ($1, $2, $3)), true);
        IF current_setting('t.q_touch', true) = '1' THEN
          UPDATE tile.queue q SET queued_at = clock_timestamp() WHERE (q.z, q.x, q.y) = ($1, $2, $3);
        END IF;
        RETURN '\x02'::bytea;
      END $x$ $f$;
    DELETE FROM tile.queue; UPDATE tile.state SET all_requested_at = NULL;
    DELETE FROM tile.cache WHERE (z, x, y) = (15, 27369, 14118);
    INSERT INTO tile.queue (z, x, y) VALUES (15, 27369, 14118);
    PERFORM set_config('t.q_touch', '1', true);
    r1 := tile.build_next();
    locked := current_setting('t.q_lock', true);
    SELECT count(*) INTO c1 FROM tile.cache WHERE (z, x, y) = (15, 27369, 14118);
    SELECT count(*) INTO q1 FROM tile.queue;
    PERFORM set_config('t.q_touch', '0', true);
    r2 := tile.build_next();
    SELECT count(*), count(*) FILTER (WHERE mvt = '\x02'::bytea AND source = 'building') INTO c2, lv FROM tile.cache WHERE (z, x, y) = (15, 27369, 14118);
    SELECT count(*) INTO q2 FROM tile.queue;
    RAISE EXCEPTION USING ERRCODE = 'P0999';
  EXCEPTION WHEN SQLSTATE 'P0999' THEN NULL;
  END;
  INSERT INTO t_result VALUES (383, '補做時不鎖佇列；做到一半又被改的不存、留著重做（0146）',
    COALESCE(locked = 'false' AND r1 LIKE '%留著重做' AND c1 = 0 AND q1 = 1 AND r2 = '15/27369/14118' AND c2 = 10 AND lv = 1 AND q2 = 0, false),
    format('計算時上鎖 %s；第一次「%s」存 %s 層、佇列 %s；第二次「%s」存 %s 層（各層對得上 %s）、佇列 %s', locked, r1, c1, q1, r2, c2, lv, q2));
EXCEPTION WHEN OTHERS THEN
  INSERT INTO t_result VALUES (383, '補做時不擋存檔', false, SQLERRM);
END $$;

-- ok 為 NULL＝無法驗證（不算通過）
SELECT no AS "#", CASE WHEN ok THEN 'PASS' WHEN NOT ok THEN 'FAIL' ELSE '無法驗證' END AS "結果",
       item AS "項目", CASE WHEN ok THEN left(detail, 90) ELSE detail END AS "說明"
FROM t_result ORDER BY no;
SELECT count(*) FILTER (WHERE ok) AS "通過", count(*) FILTER (WHERE NOT ok) AS "失敗",
       count(*) FILTER (WHERE ok IS NULL) AS "無法驗證" FROM t_result;

ROLLBACK;
