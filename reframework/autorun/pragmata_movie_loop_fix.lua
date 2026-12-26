-- PRAGMATA Linux Toolkit: Looping H.264 Video Fix for GE-Proton 11
--
-- Workaround for an upstream GE-Proton 11 mfreadwrite.dll regression
-- (0002-mfreadwrite-make-source-reader-video-playback-resili.patch):
-- When RE Engine calls IMFSourceReader::ReadSample(MF_SOURCE_READER_ANY_STREAM)
-- on non-WMV H.264 MP4 streams, EOS returns stream_index = 0xfffffffe instead
-- of 0. RE Engine ignores that stream index, so looping background/monitor
-- videos (e.g. Title Screen ma1022_Movie, Cabin monitors) freeze on their last
-- frame after one playback cycle (~5-6s) and spin ReadSample continuously.
--
-- Calling via.movie.Movie:reset() right before the final video frame cleanly
-- re-prepares and resumes playback from frame 0 while preventing the stuck
-- EOS spin loop. Safe to leave enabled or disable via REFramework's
-- Script Generated UI once upstream GE-Proton fixes mfreadwrite.

local enabled = true
local LEAD_MS = 67          -- ~2 frames at 30 fps (triggers right before EOS)
local MIN_DURATION_MS = 500 -- ignore uninitialized / stub clips
local MIN_ELAPSED_MS = 200  -- avoid re-triggering on a stale video timestamp right after restart
local COOLDOWN_SEC = 1.5    -- guard against double-reset during async state transition

local mgr = nil
local mgr_td = nil
local scene_mgr = nil
local scene_mgr_td = nil
local movie_rt = nil

local frame_counter = 0
local last_reset_time = {}
local reset_table_size = 0
local total_loops_fixed = 0
local last_movie_info = "none"

local function ensure_types()
    if not mgr_td then
        mgr_td = sdk.find_type_definition("via.movie.MovieManager")
    end
    if not mgr and mgr_td then
        mgr = sdk.get_native_singleton("via.movie.MovieManager")
    end
end

local function ensure_scene_fallback()
    if not scene_mgr_td then
        scene_mgr_td = sdk.find_type_definition("via.SceneManager")
    end
    if not scene_mgr and scene_mgr_td then
        scene_mgr = sdk.get_native_singleton("via.SceneManager")
    end
    if not movie_rt then
        local mtd = sdk.find_type_definition("via.movie.Movie")
        if mtd then
            movie_rt = mtd:get_runtime_type()
        end
    end
end

local function get_movie_array()
    ensure_types()
    if mgr and mgr_td then
        local ok_num, playing = pcall(sdk.call_native_func, mgr, mgr_td, "get_PlayingInstanceNum")
        if ok_num and playing == 0 then
            return nil
        end
        local ok_tbl, tbl = pcall(sdk.call_native_func, mgr, mgr_td, "get_ComponentTbl")
        if ok_tbl and tbl then
            local ok_sz, sz = pcall(function() return tbl:get_size() end)
            if ok_sz and type(sz) == "number" and sz > 0 then
                return tbl
            end
        end
    end

    -- Fallback: query active scene if MovieManager table is unavailable
    ensure_scene_fallback()
    if scene_mgr and scene_mgr_td and movie_rt then
        local ok_sc, scene = pcall(sdk.call_native_func, scene_mgr, scene_mgr_td, "get_CurrentScene")
        if ok_sc and scene then
            local ok_arr, arr = pcall(function()
                return scene:call("findComponents(System.Type)", movie_rt)
            end)
            if ok_arr and arr then
                return arr
            end
        end
    end
    return nil
end

local function get_movie_key(m)
    local ok, addr = pcall(function() return m:get_address() end)
    if ok and addr then
        return addr
    end
    return tostring(m)
end

local function prune_cooldowns(now)
    if reset_table_size <= 64 then return end
    local kept = 0
    for k, ts in pairs(last_reset_time) do
        if (now - ts) > 60.0 then
            last_reset_time[k] = nil
        else
            kept = kept + 1
        end
    end
    reset_table_size = kept
end

local function check_movie(m, now)
    local ok_ctx, ctx = pcall(function() return m:call("get_Context") end)
    if not ok_ctx or not ctx then return end

    local ok_loop, is_loop = pcall(function() return ctx:call("get_Loop") end)
    local ok_strat, strat = pcall(function() return ctx:call("get_Strategy") end)
    if not ((ok_loop and is_loop == true) or (ok_strat and strat == 1)) then
        return
    end

    local ok_pv, play_video = pcall(function() return ctx:call("get_PlaybackVideo") end)
    if ok_pv and play_video == false then return end

    -- CosmeticState.Playing == 2, PlayState.Playing == 7
    local ok_st, state = pcall(function() return m:call("get_State") end)
    if not ok_st or state ~= 2 then return end

    local ok_ist, istate = pcall(function() return m:call("get_InternalState") end)
    if not ok_ist or istate ~= 7 then return end

    local ok_paused, paused = pcall(function() return m:call("get_Paused") end)
    if ok_paused and paused == true then return end

    local ok_dur, dur = pcall(function() return m:call("get_DurationTime") end)
    local ok_elap, elap = pcall(function() return m:call("get_ElapsedTime") end)
    local ok_vid, vid = pcall(function() return m:call("get_CurrentVideoTime") end)
    if not (ok_dur and ok_elap and ok_vid) then return end
    if type(dur) ~= "number" or type(elap) ~= "number" or type(vid) ~= "number" then return end
    if dur < MIN_DURATION_MS or elap < MIN_ELAPSED_MS then return end

    local near_end = (vid >= dur - LEAD_MS)
    local stalled_past_end = (elap >= dur + 100 and vid >= dur - 120)
    if not (near_end or stalled_past_end) then return end

    local key = get_movie_key(m)
    local prev = last_reset_time[key]
    if prev and (now - prev) < COOLDOWN_SEC then
        return
    end

    local ok_rst = pcall(function() m:call("reset") end)
    if ok_rst then
        if not prev then
            reset_table_size = reset_table_size + 1
        end
        last_reset_time[key] = now
        total_loops_fixed = total_loops_fixed + 1

        local ok_go, go = pcall(function() return m:call("get_GameObject") end)
        local name = "?"
        if ok_go and go then
            local ok_n, n = pcall(function() return go:call("get_Name") end)
            if ok_n and type(n) == "string" then name = n end
        end
        last_movie_info = string.format("%s (%d/%d ms)", name, math.floor(vid), math.floor(dur))
        prune_cooldowns(now)
    end
end

re.on_frame(function()
    if not enabled then return end
    frame_counter = frame_counter + 1
    if (frame_counter % 2) ~= 0 then return end

    local arr = get_movie_array()
    if not arr then return end

    local ok_sz, n = pcall(function() return arr:get_size() end)
    if not ok_sz or type(n) ~= "number" or n <= 0 then return end

    local now = os.clock()
    for i = 0, n - 1 do
        local ok_el, m = pcall(function() return arr:get_element(i) end)
        if ok_el and m then
            check_movie(m, now)
        end
    end
end)

re.on_draw_ui(function()
    if imgui.tree_node("PRAGMATA Movie Loop Fix (GE-Proton 11)") then
        local changed, val = imgui.checkbox("Enable seamless video loop fix", enabled)
        if changed then enabled = val end
        imgui.text("Loops restarted: " .. tostring(total_loops_fixed))
        imgui.text("Last movie: " .. tostring(last_movie_info))
        imgui.tree_pop()
    end
end)
