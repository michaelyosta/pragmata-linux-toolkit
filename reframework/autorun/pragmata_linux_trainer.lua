-- PRAGMATA Native Linux / REFramework Trainer Core
-- All 27 features + In-Game ImGui Menu (Insert) + Bidirectional JSON IPC for GTK4 Linux App

local VERSION = "1.0.0-linux"
local STATE_FILE = "pragmata_trainer_state.json"
local CMD_FILE = "pragmata_trainer_cmd.json"
local CONFIG_FILE = "pragmata_trainer_config.json"
local ITEMS_FILE = "pragmata_trainer_items.json"

--------------------------------------------------------------------------------
-- Configuration State (all 27 features)
--------------------------------------------------------------------------------
local cfg = {
    -- Combat & Survival
    god_mode = false,                 -- 1. God Mode / Ignore Hits
    inf_health = false,               -- 2. Infinite Health
    inf_thrust = false,               -- 3. Infinite Thrust
    max_hacking_gauge = false,        -- 4. Max Hacking Gauge
    inf_repair_cartridge = false,     -- 5. Infinite Repair Cartridge
    -- Weapons
    inf_ammo = false,                 -- 6. Infinite Ammo
    no_recoil = false,                -- 7. No Recoil
    rapid_fire = false,               -- 8. Rapid Fire
    -- Hacking & Combat Multipliers
    inf_hacking_time = false,         -- 9. Infinite Hacking Time
    super_hacking_damage = false,     -- 10. Super Hacking Damage
    hacking_damage_mult_on = false,   -- 11. Hacking Damage Multiplier (toggle)
    hacking_damage_mult = 2.0,        -- 11. Hacking Damage Multiplier (value)
    super_damage = false,             -- 12. Super Damage / One Hit Kill
    damage_mult_on = false,           -- 13. Damage Multiplier (toggle)
    damage_mult = 2.0,                -- 13. Damage Multiplier (value)
    defense_mult_on = false,          -- 14. Defense Multiplier (toggle)
    defense_mult = 2.0,               -- 14. Defense Multiplier (value)
    -- Stats & Timers & Speed
    edit_max_health_on = false,       -- 15. Edit Max Health (lock)
    max_health_value = 5000,          -- 15. Edit Max Health (value)
    edit_max_thrust_on = false,       -- 16. Edit Max Thrust (lock)
    max_thrust_value = 5000.0,        -- 16. Edit Max Thrust (value)
    freeze_puzzle_timer = false,      -- 17. Freeze Puzzle Timer
    freeze_training_timer = false,    -- 18. Freeze Training Timer
    game_speed_on = false,            -- 19. Set Game Speed (toggle)
    game_speed = 2.0,                 -- 19. Set Game Speed (value)
    -- Currencies / Resources (Edit values + Multipliers)
    lunafilament_val = 9999999,       -- 20. Edit Lunafilament
    lunafilament_mult_on = false,     -- 21. Lunafilament Multiplier (toggle)
    lunafilament_mult = 2.0,          -- 21. Lunafilament Multiplier (value)
    upgrade_comp_val = 9999999,       -- 22. Edit Upgrade Components
    upgrade_comp_mult_on = false,     -- 23. Upgrade Components Multiplier (toggle)
    upgrade_comp_mult = 2.0,          -- 23. Upgrade Components Multiplier (value)
    pure_lunum_val = 9999999,         -- 24. Edit Pure Lunum
    pure_lunum_mult_on = false,       -- 25. Pure Lunum Multiplier (toggle)
    pure_lunum_mult = 2.0,            -- 25. Pure Lunum Multiplier (value)
    cabin_coins_val = 9999999,        -- 26. Edit Cabin Coins
    cabin_coins_mult_on = false,      -- 27. Cabin Coins Multiplier (toggle)
    cabin_coins_mult = 2.0,           -- 27. Cabin Coins Multiplier (value)
}

-- Load saved config if present
local function load_saved_config()
    local ok, data = pcall(json.load_file, CONFIG_FILE)
    if ok and type(data) == "table" then
        for k, v in pairs(cfg) do
            if data[k] ~= nil and type(data[k]) == type(v) then
                cfg[k] = data[k]
            end
        end
    end
end

local function save_config()
    pcall(json.dump_file, CONFIG_FILE, cfg)
end

load_saved_config()

--------------------------------------------------------------------------------
-- Runtime State & Caches
--------------------------------------------------------------------------------
local hooks_installed = {}
local hook_errors = {}
local state_rev = 1
local last_cmd_seq = 0

-- Ensure CMD_FILE exists so REFramework never logs missing-file JSON parse errors
local function ensure_cmd_file()
    local ok, data = pcall(json.load_file, CMD_FILE)
    if not ok or type(data) ~= "table" then
        pcall(json.dump_file, CMD_FILE, { seq = 0 })
    else
        local s = tonumber(data.seq) or 0
        if s > last_cmd_seq then last_cmd_seq = s end
    end
end
ensure_cmd_file()
local frame_counter = 0
local state_dirty = true
local bypass_acquire_hook = false

-- Previous toggle states so we cleanly restore on toggle-off
local prev_state = {
    inf_ammo = false,
    inf_thrust = false,
    max_hacking_gauge = false,
    god_mode = false,
    game_speed_on = false,
    edit_max_health_on = false,
    edit_max_thrust_on = false,
}
local orig_max_hp = nil
local orig_max_thrust = nil

-- Cached player pointers (refreshed periodically on main frame)
local cached_player_go = nil
local cached_player_hp = nil
local cached_player_hit_ctrl = nil

-- Discovered item IDs (exact verified PRAGMATA ObjectIDs)
local KNOWN_IDS = {
    repair_cartridge = 2870192522, -- It00010: Ремонтный картридж
    lunafilament     = 179699175,  -- It00020: Луноволокно
    upgrade_comp     = 1984889503, -- It00033: Компоненты для улучшения (also It00034 = 187746965)
    upgrade_comp_alt = 187746965,  -- It00034: Компоненты для улучшения (alt/drop)
    pure_lunum       = 2107318115, -- It00036: Чистый лунит
    cabin_coins      = 701076331,  -- It00035: Жетон Кубика (Cabin Coins)
}
local items_discovered = false
local item_catalog = {}       -- list of { id, field, variety, name }
local item_by_key = {
    lunafilament = KNOWN_IDS.lunafilament,
    upgrade_comp = KNOWN_IDS.upgrade_comp,
    pure_lunum = KNOWN_IDS.pure_lunum,
    cabin_coins = KNOWN_IDS.cabin_coins,
    repair_cartridge = KNOWN_IDS.repair_cartridge,
}
local currency_id_sets = {
    lunafilament = { [KNOWN_IDS.lunafilament] = true },
    upgrade_comp = { [KNOWN_IDS.upgrade_comp] = true, [KNOWN_IDS.upgrade_comp_alt] = true },
    pure_lunum = { [KNOWN_IDS.pure_lunum] = true },
    cabin_coins = { [KNOWN_IDS.cabin_coins] = true },
    medicine = { [KNOWN_IDS.repair_cartridge] = true },
}

-- Telemetry snapshot for GTK app
local telemetry = {
    in_game = false,
    hp = 0,
    max_hp = 0,
    thrust = 0.0,
    max_thrust = 0.0,
    hacking_gauge = 0.0,
    hacking_gauge_max = 0.0,
    lunafilament = 0,
    upgrade_comp = 0,
    pure_lunum = 0,
    cabin_coins = 0,
    repair_cartridge = 0,
    game_speed = 1.0,
    last_message = "Initializing...",
}

local function set_msg(msg)
    telemetry.last_message = tostring(msg)
    state_dirty = true
end

--------------------------------------------------------------------------------
-- Safe Helpers
--------------------------------------------------------------------------------
local function unpack_u32(val)
    if type(val) == "number" then
        return val & 0xFFFFFFFF
    end
    if val ~= nil then
        local ok, mv = pcall(function() return val:get_field("m_value") end)
        if ok and type(mv) == "number" then
            return mv & 0xFFFFFFFF
        end
    end
    return nil
end

local function safe_get_singleton(name)
    local ok, inst = pcall(sdk.get_managed_singleton, name)
    if ok then return inst end
    return nil
end

local function get_player_objects()
    local cm = safe_get_singleton("app.CharacterManager")
    if not cm then return nil, nil, nil end
    local ok_h, ph = pcall(function() return cm:call("getPlayerHandle") end)
    if not ok_h or not ph then return nil, nil, nil end
    local ok_a, active = pcall(function() return ph:call("get_IsActive") end)
    if not ok_a or not active then return ph, nil, nil end
    local ok_u, upd = pcall(function() return ph:call("get_Updater") end)
    if not ok_u or not upd then return ph, nil, nil end
    local ok_go, go = pcall(function() return upd:call("get_GameObject") end)
    return ph, upd, (ok_go and go or nil)
end

local function get_native_app()
    local ok1, app = pcall(sdk.get_native_singleton, "via.Application")
    local ok2, td = pcall(sdk.find_type_definition, "via.Application")
    if ok1 and ok2 and app and td then return app, td end
    return nil, nil
end

local function set_game_speed(val)
    local app, td = get_native_app()
    if app and td then
        pcall(sdk.call_native_func, app, td, "set_GlobalSpeed", val)
        telemetry.game_speed = val
    end
    local clk = safe_get_singleton("app.GameClock")
    if clk then
        pcall(function() clk:call("set_IllegalGameSpeed", false) end)
    end
end

--------------------------------------------------------------------------------
-- Dynamic Item & Currency Discovery (from app.ObjectIDs + app.ItemManager)
--------------------------------------------------------------------------------
local function discover_items()
    if items_discovered then return end
    local td_oids = sdk.find_type_definition("app.ObjectIDs")
    local td_var = sdk.find_type_definition("app.ObjectIDs.Variety")
    local itm = safe_get_singleton("app.ItemManager")
    local msg = safe_get_singleton("app.MessageManager")
    if not td_oids or not td_var then return end

    local hash_to_field = {}
    local ok_f, fields = pcall(function() return td_oids:get_fields() end)
    if ok_f and fields then
        for _, f in ipairs(fields) do
            if f:is_static() then
                local okv, v = pcall(function() return f:get_data(nil) end)
                if okv and type(v) == "number" then
                    hash_to_field[v & 0xFFFFFFFF] = f:get_name()
                end
            end
        end
    end

    local get_hashes_m = td_oids:get_method("getItemHashes(System.UInt32)")
    if not get_hashes_m then return end

    local varieties = {
        "Medicine",
        "Filament",
        "SPFilament",
        "EnhanceData",
        "Trade",
        "BasementUpgradeItem",
        "Currency",
        "Recover",
        "Minor",
    }

    local inv = safe_get_singleton("app.InventoryManager")
    local seen = {}
    item_catalog = {}
    item_by_key = {
        lunafilament = KNOWN_IDS.lunafilament,
        upgrade_comp = KNOWN_IDS.upgrade_comp,
        pure_lunum = KNOWN_IDS.pure_lunum,
        cabin_coins = KNOWN_IDS.cabin_coins,
        repair_cartridge = KNOWN_IDS.repair_cartridge,
    }
    currency_id_sets = {
        lunafilament = { [KNOWN_IDS.lunafilament] = true },
        upgrade_comp = { [KNOWN_IDS.upgrade_comp] = true, [KNOWN_IDS.upgrade_comp_alt] = true },
        pure_lunum = { [KNOWN_IDS.pure_lunum] = true },
        cabin_coins = { [KNOWN_IDS.cabin_coins] = true },
        medicine = { [KNOWN_IDS.repair_cartridge] = true },
    }

    for _, vname in ipairs(varieties) do
        local vf = td_var:get_field(vname)
        local okv, vhash = pcall(function() return vf and vf:get_data(nil) end)
        if okv and type(vhash) == "number" then
            local ok_a, arr = pcall(function() return get_hashes_m:call(nil, vhash) end)
            if ok_a and arr then
                local ok_e, elems = pcall(function() return arr:get_elements() end)
                if ok_e and elems then
                    for _, raw_id in ipairs(elems) do
                        local id = unpack_u32(raw_id)
                        if id and id ~= 0 then
                            local fname = hash_to_field[id] or ("Item_" .. tostring(id))
                            local is_managed = false
                            if inv then
                                local okm_inv, mres = pcall(function() return inv:call("isItemSlotManagedItem", id) end)
                                if okm_inv and mres then is_managed = true end
                            end
                            local loc_name = ""
                            if itm then
                                local okn, tmd = pcall(function() return itm:call("getNameData", id) end)
                                if okn and tmd then
                                    local okm, s = pcall(function() return tmd:call("getMessage") end)
                                    if okm and type(s) == "string" and s ~= "" then
                                        loc_name = s
                                    else
                                        local okg, g = pcall(function() return tmd:call("get_MessageId") end)
                                        if okg and g and msg then
                                            local okm2, s2 = pcall(function() return msg:call("getMessage", g) end)
                                            if okm2 and type(s2) == "string" then loc_name = s2 end
                                        end
                                    end
                                end
                            end

                            if not seen[id] then
                                seen[id] = { id = id, field = fname, varieties = { vname }, managed = is_managed, name = loc_name }
                                table.insert(item_catalog, seen[id])
                            else
                                table.insert(seen[id].varieties, vname)
                                if seen[id].name == "" and loc_name ~= "" then
                                    seen[id].name = loc_name
                                end
                            end

                            -- Categorize into currency / medicine multiplier sets (primary IDs stay pinned to verified KNOWN_IDS)
                            local lname = loc_name:lower()
                            if vname == "Medicine" or lname:find("repair") or lname:find("ремонт") then
                                currency_id_sets.medicine[id] = true
                            end
                            if vname == "Filament" or lname:find("lunafilament") or lname:find("луноволокно") then
                                if vname ~= "SPFilament" then
                                    currency_id_sets.lunafilament[id] = true
                                end
                            end
                            if vname == "SPFilament" or lname:find("pure lunum") or lname:find("чистый лунит") then
                                currency_id_sets.pure_lunum[id] = true
                            end
                            if vname == "EnhanceData" or lname:find("компоненты для улучшения") or lname:find("upgrade component") then
                                currency_id_sets.upgrade_comp[id] = true
                            end
                            if fname == "It00035" or lname:find("жетон кубика") or lname:find("cabin coin") then
                                currency_id_sets.cabin_coins[id] = true
                            end
                        end
                    end
                end
            end
        end
    end

    items_discovered = true
    pcall(json.dump_file, ITEMS_FILE, {
        mapped = item_by_key,
        catalog = item_catalog,
    })
    state_dirty = true
end

--------------------------------------------------------------------------------
-- Inventory / Currency Read & Write Helpers
--------------------------------------------------------------------------------
local function get_item_qty(id)
    if not id then return 0 end
    local inv = safe_get_singleton("app.InventoryManager")
    if not inv then return 0 end
    local ok, q = pcall(function() return inv:call("getItemQuantity", id) end)
    if ok and type(q) == "number" then return q end
    return 0
end

local function set_item_qty(id, target_qty)
    if not id then return false, "Item ID not mapped yet" end
    local inv = safe_get_singleton("app.InventoryManager")
    if not inv then return false, "InventoryManager unavailable" end

    target_qty = math.max(0, math.min(99999999, math.floor(target_qty)))
    local ok_m, mode = pcall(function() return inv:call("getCurrentSlotMode") end)
    if not ok_m then mode = 0 end

    -- Try updating existing ItemInventoryInfo slot directly
    local ok_s, slots = pcall(function() return inv:call("getItemSlotsImpl", mode) end)
    if ok_s and slots then
        local ok_c, cnt = pcall(function() return slots:call("get_Count") end)
        if ok_c and type(cnt) == "number" then
            for i = 0, cnt - 1 do
                local ok_g, info = pcall(function() return slots:call("get_Item", i) end)
                if ok_g and info then
                    local ok_id, sid = pcall(function() return info:call("get_ID") end)
                    if ok_id and (unpack_u32(sid) == id) then
                        local ok_set = pcall(function() info:call("setQuantity", target_qty) end)
                        if ok_set then
                            return true, "Updated slot directly"
                        end
                    end
                end
            end
        end
    end

    -- Fallback: acquire delta (or acquire target_qty if missing from inventory)
    local cur = get_item_qty(id)
    local delta = target_qty - cur
    if delta > 0 then
        bypass_acquire_hook = true
        local ok_acq = pcall(function() inv:call("acquireInventoryItem", id, delta, nil) end)
        bypass_acquire_hook = false
        if ok_acq then return true, "Acquired delta" end
    elseif delta < 0 then
        local ok_use = pcall(function() inv:call("useInventoryItem", id, -delta) end)
        if ok_use then return true, "Reduced via useInventoryItem" end
    end
    return false, "Could not update item quantity"
end

local function apply_currency_edit(key, value)
    if not items_discovered then discover_items() end
    local id = item_by_key[key]
    -- For Upgrade Components, prefer whichever of It00033 / It00034 currently exists in player inventory
    if key == "upgrade_comp" then
        local q33 = get_item_qty(KNOWN_IDS.upgrade_comp)
        local q34 = get_item_qty(KNOWN_IDS.upgrade_comp_alt)
        if q34 > 0 and q33 == 0 then
            id = KNOWN_IDS.upgrade_comp_alt
        end
    end
    if not id then
        set_msg("Item ID not found for " .. key .. " (load a save first)")
        return
    end
    local ok, detail = set_item_qty(id, value)
    if ok then
        set_msg(string.format("%s = %d (%s)", key, math.floor(value), detail))
    else
        set_msg("Error " .. key .. ": " .. tostring(detail))
    end
end

local function apply_max_hp(val)
    local _, upd = get_player_objects()
    if not upd then set_msg("Player not active (load a save)"); return end
    local ok_hp, hp = pcall(function() return upd:call("get_HitPoint") end)
    if not ok_hp or not hp then return end
    if orig_max_hp == nil then
        local ok_d, d = pcall(function() return hp:call("get_DefaultHitPoint") end)
        if ok_d and type(d) == "number" and d > 0 then orig_max_hp = d end
    end
    local ival = math.max(100, math.floor(val))
    pcall(function() hp:call("set_DefaultHitPoint", ival) end)
    pcall(function() hp:call("overwriteCurrentHitPoint", ival) end)
    set_msg("Max HP = " .. tostring(ival))
end

local function apply_max_thrust(val)
    local _, upd = get_player_objects()
    if not upd then set_msg("Player not active (load a save)"); return end
    local ok_t, tg = pcall(function() return upd:call("get_ThrusterGauge") end)
    if not ok_t or not tg then return end
    if orig_max_thrust == nil then
        local ok_d, d = pcall(function() return tg:call("get_TotalPoint") end)
        if ok_d and type(d) == "number" and d > 0 then orig_max_thrust = d end
    end
    local fval = math.max(10.0, tonumber(val) or 100.0)
    pcall(function() tg:call("set_TotalPoint", fval) end)
    pcall(function() tg:call("set_RemainingPoint", fval) end)
    set_msg(string.format("Max Thrust = %.0f", fval))
end

--------------------------------------------------------------------------------
-- Hook Registration Helper
--------------------------------------------------------------------------------
local function register_hook(tag, type_name, method_sig, pre_fn, post_fn)
    local ok, err = pcall(function()
        local td = sdk.find_type_definition(type_name)
        if not td then error("Type not found: " .. type_name) end
        local m = td:get_method(method_sig)
        if not m then error("Method not found: " .. type_name .. "." .. method_sig) end
        sdk.hook(m, pre_fn, post_fn)
    end)
    if ok then
        hooks_installed[tag] = true
    else
        hooks_installed[tag] = false
        hook_errors[tag] = tostring(err)
    end
end

--------------------------------------------------------------------------------
-- Install All Game Engine Hooks
--------------------------------------------------------------------------------
local function is_player_hit_controller(ctrl)
    if not ctrl then return false end
    if cached_player_hit_ctrl and ctrl == cached_player_hit_ctrl then return true end
    if cached_player_go then
        local ok1, owner = pcall(function() return ctrl:call("get_DamageOwner") end)
        if ok1 and owner == cached_player_go then
            cached_player_hit_ctrl = ctrl
            return true
        end
        local ok2, go = pcall(function() return ctrl:call("get_GameObject") end)
        if ok2 and go == cached_player_go then
            cached_player_hit_ctrl = ctrl
            return true
        end
    end
    return false
end

-- [1] God Mode / Ignore Hits: HitManager.hitSetting
local hit_setting_skip_stack = {}
register_hook("god_hit_setting", "app.HitManager",
    "hitSetting(app.HitController.DamageInfo, app.HitController, app.HitController)",
    function(args)
        local skip = false
        if cfg.god_mode then
            local ok, dmg_ctrl = pcall(sdk.to_managed_object, args[5])
            local ok2, dmg_info = pcall(sdk.to_managed_object, args[3])
            local from_enemy = false
            if ok2 and dmg_info then
                local ok_fe, fe = pcall(function() return dmg_info:call("isFromEnemy") end)
                if ok_fe and fe then from_enemy = true end
            end
            if (ok and is_player_hit_controller(dmg_ctrl)) or from_enemy then
                skip = true
            end
        end
        table.insert(hit_setting_skip_stack, skip)
        if skip then return sdk.PreHookResult.SKIP_ORIGINAL end
    end,
    function(retval)
        local skip = table.remove(hit_setting_skip_stack)
        if skip then return sdk.to_ptr(0) end
        return retval
    end
)

-- [1] God Mode: PlayerDamageDriver.onPreHitDamage & requestForceDamage
register_hook("god_pre_hit", "app.PlayerDamageDriver",
    "onPreHitDamage(app.HitController.DamageInfo, System.Boolean)",
    function(args)
        if cfg.god_mode then return sdk.PreHookResult.SKIP_ORIGINAL end
    end, nil
)

register_hook("god_force_dmg", "app.PlayerDamageDriver",
    "requestForceDamage(app.HitController.DamageInfo, app.AttackPower, System.UInt32)",
    function(args)
        if cfg.god_mode then return sdk.PreHookResult.SKIP_ORIGINAL end
    end, nil
)

-- [2] Infinite Health: prevent direct HP drain & keep player HP full
register_hook("inf_hp_direct", "app.CharacterHandle",
    "addDamageDirectlyHitpoint(System.Int32)",
    function(args)
        if cfg.god_mode or cfg.inf_health then
            local ok, ch = pcall(sdk.to_managed_object, args[2])
            if ok and ch then
                local ok_u, upd = pcall(function() return ch:call("get_Updater") end)
                if ok_u and upd and cached_player_go then
                    local ok_g, go = pcall(function() return upd:call("get_GameObject") end)
                    if ok_g and go == cached_player_go then
                        return sdk.PreHookResult.SKIP_ORIGINAL
                    end
                end
            end
        end
    end, nil
)

-- [3] Infinite Thrust: reduceThrusterGauge
register_hook("inf_thrust_reduce", "app.PlayerThrusterGaugeDriver",
    "reduceThrusterGauge(System.Single)",
    function(args)
        if cfg.inf_thrust then
            args[3] = sdk.float_to_ptr(0.0)
        end
    end, nil
)

-- [16] Edit Max Thrust: get_MaxPoint
register_hook("max_thrust_get", "app.PlayerThrusterGaugeDriver",
    "get_MaxPoint()",
    nil,
    function(retval)
        if cfg.edit_max_thrust_on and cfg.max_thrust_value > 0 then
            return sdk.float_to_ptr(cfg.max_thrust_value)
        end
        return retval
    end
)

-- [5] Infinite Repair Cartridge: InventoryManager.useInventoryItem
register_hook("inf_repair_use", "app.InventoryManager",
    "useInventoryItem(System.UInt32, System.Int32)",
    function(args)
        if cfg.inf_repair_cartridge then
            local id = sdk.to_int64(args[3]) & 0xFFFFFFFF
            if currency_id_sets.medicine[id] or (item_by_key.repair_cartridge and id == item_by_key.repair_cartridge) then
                args[4] = sdk.to_ptr(0)
            end
        end
    end, nil
)

-- [6] Infinite Ammo: InventoryManager.useBullet
register_hook("inf_ammo_use", "app.InventoryManager",
    "useBullet(System.UInt64, System.Int32)",
    function(args)
        if cfg.inf_ammo then
            args[4] = sdk.to_ptr(0)
        end
    end, nil
)

-- [7] No Recoil: CameraRecoilUpdater.requestRecoil & Weapon.requestRecoil
register_hook("no_recoil_cam", "app.PlayerCameraController.CameraRecoilUpdater",
    "requestRecoil(app.CameraRecoilParam, System.Single)",
    function(args)
        if cfg.no_recoil then return sdk.PreHookResult.SKIP_ORIGINAL end
    end, nil
)

register_hook("no_recoil_wpn", "app.Weapon",
    "requestRecoil()",
    function(args)
        if cfg.no_recoil then return sdk.PreHookResult.SKIP_ORIGINAL end
    end, nil
)

-- [8] Rapid Fire: WeaponCoolTimeController, WeaponWaitShotController, WeaponReloadController
register_hook("rapid_cooltime", "app.Weapon.WeaponCoolTimeController",
    "startCoolTime(System.Single)",
    function(args)
        if cfg.rapid_fire then
            args[3] = sdk.float_to_ptr(0.02)
        end
    end, nil
)

register_hook("rapid_waitshot", "app.Weapon.WeaponWaitShotController",
    "isWaitShot()",
    nil,
    function(retval)
        if cfg.rapid_fire then return sdk.to_ptr(0) end
        return retval
    end
)

register_hook("rapid_reload", "app.Weapon.WeaponReloadController",
    "startReload(System.Single)",
    function(args)
        if cfg.rapid_fire then
            args[3] = sdk.float_to_ptr(0.05)
        end
    end, nil
)

-- [9] Infinite Hacking Time: EnemyHackingDriver.onUpdateHacking & DisconnectHackingTime
register_hook("inf_hack_time_drv", "app.EnemyHackingDriver",
    "onUpdateHacking()",
    function(args)
        if cfg.inf_hacking_time then
            local ok, drv = pcall(sdk.to_managed_object, args[2])
            if ok and drv then
                local ok_t, t = pcall(function() return drv:call("get__ApplyHackingTimer") end)
                if ok_t and t then
                    pcall(function() t:call("setTransitTime", 0.0) end)
                end
            end
        end
    end, nil
)

register_hook("inf_hack_time_disc", "app.PlayerCoreData",
    "get_DisconnectHackingTime()",
    nil,
    function(retval)
        if cfg.inf_hacking_time then
            return sdk.float_to_ptr(9999.0)
        end
        return retval
    end
)

-- [10 & 11] Super Hacking Damage & Hacking Damage Multiplier
register_hook("hack_damage_calc", "app.HackingManager.HackingDamageInfo",
    "calcTotalDamage()",
    nil,
    function(retval)
        if cfg.super_hacking_damage then
            return sdk.float_to_ptr(999999.0)
        elseif cfg.hacking_damage_mult_on and cfg.hacking_damage_mult ~= 1.0 then
            local base = sdk.to_float(retval)
            return sdk.float_to_ptr(base * cfg.hacking_damage_mult)
        end
        return retval
    end
)

-- [12, 13, 14] Super Damage / One Hit Kill, Damage Multiplier, Defense Multiplier
local calc_info_stack = {}
register_hook("combat_calc_info", "app.HitManager",
    "calcInfo(app.HitController.DamageInfo, app.HitController, app.HitController)",
    function(args)
        local ok1, dmg_info = pcall(sdk.to_managed_object, args[3])
        local ok2, dmg_ctrl = pcall(sdk.to_managed_object, args[5])
        table.insert(calc_info_stack, {
            info = ok1 and dmg_info or nil,
            ctrl = ok2 and dmg_ctrl or nil,
        })
    end,
    function(retval)
        local entry = table.remove(calc_info_stack)
        if not entry or not entry.info then return retval end
        pcall(function()
            local info = entry.info
            local is_enemy_atk = false
            local ok_e, fe = pcall(function() return info:call("isFromEnemy") end)
            if ok_e and fe then is_enemy_atk = true end
            local is_player_tgt = is_player_hit_controller(entry.ctrl) or is_enemy_atk

            if is_player_tgt then
                if cfg.god_mode then
                    info:call("set_Damage", 0)
                    info:call("set_DisplayDamage", 0)
                elseif cfg.defense_mult_on and cfg.defense_mult > 0.01 then
                    local d = info:call("get_Damage")
                    if type(d) == "number" and d > 0 then
                        local nd = math.floor(d / cfg.defense_mult)
                        info:call("set_Damage", nd)
                        info:call("set_DisplayDamage", nd)
                    end
                end
            else
                if cfg.super_damage then
                    info:call("set_Damage", 999999)
                    info:call("set_DisplayDamage", 999999)
                elseif cfg.damage_mult_on and cfg.damage_mult ~= 1.0 then
                    local d = info:call("get_Damage")
                    if type(d) == "number" and d > 0 then
                        local nd = math.max(1, math.floor(d * cfg.damage_mult))
                        info:call("set_Damage", nd)
                        info:call("set_DisplayDamage", nd)
                    end
                end
            end
        end)
        return retval
    end
)

-- [17] Freeze Puzzle Timer: PuzzleCircuitWithTimer, PuzzleButtonTiming, PuzzleSnake
register_hook("puzzle_circuit_timer", "app.PuzzleCircuitWithTimer",
    "updateInput()",
    function(args)
        if cfg.freeze_puzzle_timer then
            local ok, pz = pcall(sdk.to_managed_object, args[2])
            if ok and pz then
                local ok_t, t = pcall(function() return pz:get_field("_Timer") end)
                if ok_t and t then pcall(function() t:call("setTransitTime", 0.0) end) end
            end
        end
    end, nil
)

register_hook("puzzle_button_timer", "app.PuzzleButtonTiming",
    "updateInput()",
    function(args)
        if cfg.freeze_puzzle_timer then
            local ok, pz = pcall(sdk.to_managed_object, args[2])
            if ok and pz then
                for _, fname in ipairs({ "_FailedTimer", "_ResetTimer" }) do
                    local ok_t, t = pcall(function() return pz:get_field(fname) end)
                    if ok_t and t then pcall(function() t:call("setTransitTime", 0.0) end) end
                end
            end
        end
    end, nil
)

register_hook("puzzle_snake_timer", "app.PuzzleSnake",
    "onUpdate()",
    function(args)
        if cfg.freeze_puzzle_timer then
            local ok, pz = pcall(sdk.to_managed_object, args[2])
            if ok and pz then
                for _, fname in ipairs({ "_DeadFilamentTimer", "_GridResetTimer" }) do
                    local ok_t, t = pcall(function() return pz:get_field(fname) end)
                    if ok_t and t then pcall(function() t:call("setTransitTime", 0.0) end) end
                end
            end
        end
    end, nil
)

-- [18] Freeze Training Timer: ActiveMissionWork.update
register_hook("training_timer", "app.ActiveMissionWork",
    "update(app.MissionUserdata.Unit, System.Single)",
    function(args)
        if cfg.freeze_training_timer then
            args[4] = sdk.float_to_ptr(0.0)
        end
    end, nil
)

-- [21, 23, 25, 27] Currency Multipliers: InventoryManager.acquireInventoryItem
register_hook("currency_mult_acq", "app.InventoryManager",
    "acquireInventoryItem(System.UInt32, System.Int32, app.InventoryManager.AcquireItemOptions)",
    function(args)
        if bypass_acquire_hook then return end
        local id = sdk.to_int64(args[3]) & 0xFFFFFFFF
        local qty = sdk.to_int64(args[4])
        if qty <= 0 then return end

        local mult = 1.0
        if cfg.lunafilament_mult_on and (currency_id_sets.lunafilament[id] or id == item_by_key.lunafilament) then
            mult = cfg.lunafilament_mult
        elseif cfg.upgrade_comp_mult_on and (currency_id_sets.upgrade_comp[id] or id == item_by_key.upgrade_comp) then
            mult = cfg.upgrade_comp_mult
        elseif cfg.pure_lunum_mult_on and (currency_id_sets.pure_lunum[id] or id == item_by_key.pure_lunum) then
            mult = cfg.pure_lunum_mult
        elseif cfg.cabin_coins_mult_on and (currency_id_sets.cabin_coins[id] or id == item_by_key.cabin_coins) then
            mult = cfg.cabin_coins_mult
        end

        if mult ~= 1.0 and mult > 0 then
            local new_qty = math.max(1, math.floor(qty * mult))
            args[4] = sdk.to_ptr(new_qty)
        end
    end, nil
)

--------------------------------------------------------------------------------
-- Per-Frame Enforcement & Telemetry Update
--------------------------------------------------------------------------------
local function apply_continuous_features()
    local ph, upd, go = get_player_objects()
    cached_player_go = go

    if not upd then
        telemetry.in_game = false
        cached_player_hp = nil
        cached_player_hit_ctrl = nil
    else
        telemetry.in_game = true

        -- Health & Max Health
        local ok_hp, hp = pcall(function() return upd:call("get_HitPoint") end)
        if ok_hp and hp then
            cached_player_hp = hp
            local ok_c, cur_hp = pcall(function() return hp:call("get_CurrentHitPoint") end)
            local ok_m, max_hp = pcall(function() return hp:call("get_DefaultHitPoint") end)
            if ok_m and type(max_hp) == "number" then
                if orig_max_hp == nil and max_hp > 0 then orig_max_hp = max_hp end
                if cfg.edit_max_health_on and max_hp ~= math.floor(cfg.max_health_value) then
                    local target = math.max(100, math.floor(cfg.max_health_value))
                    pcall(function() hp:call("set_DefaultHitPoint", target) end)
                    max_hp = target
                elseif (not cfg.edit_max_health_on) and prev_state.edit_max_health_on and orig_max_hp then
                    pcall(function() hp:call("set_DefaultHitPoint", orig_max_hp) end)
                    max_hp = orig_max_hp
                end
                telemetry.max_hp = max_hp
            end
            if ok_c and type(cur_hp) == "number" then
                if (cfg.inf_health or cfg.god_mode) and telemetry.max_hp > 0 and cur_hp < telemetry.max_hp then
                    pcall(function() hp:call("overwriteCurrentHitPoint", telemetry.max_hp) end)
                    cur_hp = telemetry.max_hp
                end
                telemetry.hp = cur_hp
            end
        end

        -- God Mode: keep PlayerDamageDriver muteki active
        local ok_dd, ddrv = pcall(function() return upd:get_field("<PlayerDamageDriver>k__BackingField") end)
        if ok_dd and ddrv then
            if cfg.god_mode then
                pcall(function() ddrv:call("setMuteki", 1.0) end)
            elseif prev_state.god_mode then
                pcall(function() ddrv:call("setMuteki", 0.0) end)
            end
        end

        -- Thruster Gauge & Max Thrust
        local ok_tg, tg = pcall(function() return upd:call("get_ThrusterGauge") end)
        if ok_tg and tg then
            local ok_tm, tmax = pcall(function() return tg:call("get_TotalPoint") end)
            if ok_tm and type(tmax) == "number" then
                if orig_max_thrust == nil and tmax > 0 then orig_max_thrust = tmax end
                if cfg.edit_max_thrust_on and math.abs(tmax - cfg.max_thrust_value) > 0.5 then
                    pcall(function() tg:call("set_TotalPoint", cfg.max_thrust_value) end)
                    tmax = cfg.max_thrust_value
                elseif (not cfg.edit_max_thrust_on) and prev_state.edit_max_thrust_on and orig_max_thrust then
                    pcall(function() tg:call("set_TotalPoint", orig_max_thrust) end)
                    tmax = orig_max_thrust
                end
                telemetry.max_thrust = tmax
            end
            if cfg.inf_thrust then
                pcall(function() tg:call("set_NoSub", true) end)
                if telemetry.max_thrust > 0 then
                    pcall(function() tg:call("set_RemainingPoint", telemetry.max_thrust) end)
                end
            elseif prev_state.inf_thrust then
                pcall(function() tg:call("set_NoSub", false) end)
            end
            local ok_tr, trem = pcall(function() return tg:call("get_RemainingPoint") end)
            if ok_tr and type(trem) == "number" then telemetry.thrust = trem end
        end

        -- Hacking Gauge
        local ok_pd, pdrv = pcall(function() return upd:get_field("<PlayerPuzzleControlDriver>k__BackingField") end)
        if ok_pd and pdrv then
            local ok_hg, hg = pcall(function() return pdrv:call("get_HackingGauge") end)
            if ok_hg and hg then
                local ok_hm, hmax = pcall(function() return hg:call("get_TotalPoint") end)
                if ok_hm and type(hmax) == "number" then telemetry.hacking_gauge_max = hmax end
                if cfg.max_hacking_gauge then
                    pcall(function() hg:call("set_NoSub", true) end)
                    if telemetry.hacking_gauge_max > 0 then
                        pcall(function() hg:call("set_RemainingPoint", telemetry.hacking_gauge_max) end)
                    end
                elseif prev_state.max_hacking_gauge then
                    pcall(function() hg:call("set_NoSub", false) end)
                end
                local ok_hr, hrem = pcall(function() return hg:call("get_RemainingPoint") end)
                if ok_hr and type(hrem) == "number" then telemetry.hacking_gauge = hrem end
            end
        end
    end

    -- Infinite Ammo (native WeaponManager flag)
    local wm = safe_get_singleton("app.WeaponManager")
    if wm then
        if cfg.inf_ammo then
            if not prev_state.inf_ammo or (frame_counter % 60 == 0) then
                pcall(function() wm:call("setActiveInfiniteBullet", true) end)
            end
        elseif prev_state.inf_ammo then
            pcall(function() wm:call("setActiveInfiniteBullet", false) end)
        end
    end

    -- Game Speed
    if cfg.game_speed_on then
        if not prev_state.game_speed_on or (frame_counter % 30 == 0) then
            set_game_speed(cfg.game_speed)
        end
    elseif prev_state.game_speed_on then
        set_game_speed(1.0)
    end

    -- Update currency telemetry periodically
    if items_discovered and (frame_counter % 30 == 0) then
        telemetry.lunafilament = get_item_qty(item_by_key.lunafilament)
        local uc33 = get_item_qty(KNOWN_IDS.upgrade_comp)
        local uc34 = get_item_qty(KNOWN_IDS.upgrade_comp_alt)
        telemetry.upgrade_comp = (uc33 > 0) and uc33 or uc34
        telemetry.pure_lunum = get_item_qty(item_by_key.pure_lunum)
        telemetry.cabin_coins = get_item_qty(item_by_key.cabin_coins)
        telemetry.repair_cartridge = get_item_qty(item_by_key.repair_cartridge)
    end

    prev_state.inf_ammo = cfg.inf_ammo
    prev_state.inf_thrust = cfg.inf_thrust
    prev_state.max_hacking_gauge = cfg.max_hacking_gauge
    prev_state.god_mode = cfg.god_mode
    prev_state.game_speed_on = cfg.game_speed_on
    prev_state.edit_max_health_on = cfg.edit_max_health_on
    prev_state.edit_max_thrust_on = cfg.edit_max_thrust_on
end

--------------------------------------------------------------------------------
-- Bidirectional JSON IPC for Native Linux GTK4 App
--------------------------------------------------------------------------------
local function dump_state_json()
    local hooks_ok = 0
    local hooks_total = 0
    for _, v in pairs(hooks_installed) do
        hooks_total = hooks_total + 1
        if v then hooks_ok = hooks_ok + 1 end
    end
    local payload = {
        version = VERSION,
        rev = state_rev,
        last_cmd_seq = last_cmd_seq,
        frame = frame_counter,
        hooks_ok = hooks_ok,
        hooks_total = hooks_total,
        hook_errors = hook_errors,
        items_discovered = items_discovered,
        item_ids = item_by_key,
        telemetry = telemetry,
        cfg = cfg,
    }
    pcall(json.dump_file, STATE_FILE, payload)
    state_dirty = false
end

local function poll_gtk_commands()
    local ok, cmd = pcall(json.load_file, CMD_FILE)
    if not ok or type(cmd) ~= "table" then return end
    local seq = tonumber(cmd.seq) or 0
    if seq <= last_cmd_seq then return end
    last_cmd_seq = seq

    -- Apply updated config fields
    if type(cmd.cfg) == "table" then
        for k, v in pairs(cfg) do
            if cmd.cfg[k] ~= nil and type(cmd.cfg[k]) == type(v) then
                cfg[k] = cmd.cfg[k]
            end
        end
        save_config()
    end

    -- Apply optional item ID overrides from GTK app
    if type(cmd.item_override) == "table" then
        local k = cmd.item_override.key
        local id = tonumber(cmd.item_override.id)
        if k and id then
            item_by_key[k] = id
            set_msg("Mapped " .. tostring(k) .. " -> " .. tostring(id))
        end
    end

    -- Execute one-shot action if present
    local action = cmd.action
    if action == "apply_max_hp" then
        apply_max_hp(cfg.max_health_value)
    elseif action == "apply_max_thrust" then
        apply_max_thrust(cfg.max_thrust_value)
    elseif action == "apply_lunafilament" then
        apply_currency_edit("lunafilament", cfg.lunafilament_val)
    elseif action == "apply_upgrade_comp" then
        apply_currency_edit("upgrade_comp", cfg.upgrade_comp_val)
    elseif action == "apply_pure_lunum" then
        apply_currency_edit("pure_lunum", cfg.pure_lunum_val)
    elseif action == "apply_cabin_coins" then
        apply_currency_edit("cabin_coins", cfg.cabin_coins_val)
    elseif action == "refill_repair" then
        local inv = safe_get_singleton("app.InventoryManager")
        if inv then pcall(function() inv:call("resetRepairKit") end) end
        set_msg("Repair cartridges refilled")
    elseif action == "rediscover_items" then
        items_discovered = false
        discover_items()
        set_msg("Item catalog refreshed")
    elseif action == "reset_all" then
        for k, v in pairs(cfg) do
            if type(v) == "boolean" then cfg[k] = false end
        end
        set_game_speed(1.0)
        save_config()
        set_msg("All toggles disabled")
    end

    state_rev = state_rev + 1
    state_dirty = true
end

--------------------------------------------------------------------------------
-- Main Frame Loop
--------------------------------------------------------------------------------
local was_in_game = false
re.on_frame(function()
    frame_counter = frame_counter + 1

    if not items_discovered and frame_counter >= 60 then
        pcall(discover_items)
        set_msg("Ready (REFramework Linux)")
    end

    pcall(apply_continuous_features)

    -- Refresh item catalog once gameplay loads (localized names & live inventory become available)
    if telemetry.in_game and not was_in_game then
        was_in_game = true
        items_discovered = false
        pcall(discover_items)
    elseif not telemetry.in_game then
        was_in_game = false
    end

    if frame_counter % 10 == 0 then
        pcall(poll_gtk_commands)
    end

    if state_dirty or (frame_counter % 25 == 0) then
        pcall(dump_state_json)
    end
end)

--------------------------------------------------------------------------------
-- In-Game ImGui Menu (inside REFramework overlay -> Insert key)
--------------------------------------------------------------------------------
local function ui_changed(changed)
    if changed then
        state_rev = state_rev + 1
        state_dirty = true
        save_config()
    end
end

re.on_draw_ui(function()
    if imgui.tree_node("PRAGMATA Linux Trainer (27 Features)") then
        local hooks_ok, hooks_total = 0, 0
        for _, v in pairs(hooks_installed) do
            hooks_total = hooks_total + 1
            if v then hooks_ok = hooks_ok + 1 end
        end
        imgui.text(string.format("Status: %s | Hooks: %d/%d",
            telemetry.in_game and "In-Game" or "Menu / Loading", hooks_ok, hooks_total))
        if telemetry.in_game then
            imgui.text(string.format("HP: %d/%d | Thrust: %.0f/%.0f | Hack: %.0f/%.0f",
                telemetry.hp, telemetry.max_hp, telemetry.thrust, telemetry.max_thrust,
                telemetry.hacking_gauge, telemetry.hacking_gauge_max))
        end
        imgui.text("Info: " .. tostring(telemetry.last_message))
        imgui.separator()

        if imgui.tree_node("Combat & Survival") then
            local c
            c, cfg.god_mode = imgui.checkbox("1. God Mode / Ignore Hits", cfg.god_mode); ui_changed(c)
            c, cfg.inf_health = imgui.checkbox("2. Infinite Health", cfg.inf_health); ui_changed(c)
            c, cfg.inf_thrust = imgui.checkbox("3. Infinite Thrust", cfg.inf_thrust); ui_changed(c)
            c, cfg.max_hacking_gauge = imgui.checkbox("4. Max Hacking Gauge", cfg.max_hacking_gauge); ui_changed(c)
            c, cfg.inf_repair_cartridge = imgui.checkbox("5. Infinite Repair Cartridge", cfg.inf_repair_cartridge); ui_changed(c)
            if imgui.button("Refill Repair Cartridges") then
                local inv = safe_get_singleton("app.InventoryManager")
                if inv then pcall(function() inv:call("resetRepairKit") end) end
                set_msg("Repair cartridges refilled")
            end
            imgui.tree_pop()
        end

        if imgui.tree_node("Weapons") then
            local c
            c, cfg.inf_ammo = imgui.checkbox("6. Infinite Ammo", cfg.inf_ammo); ui_changed(c)
            c, cfg.no_recoil = imgui.checkbox("7. No Recoil", cfg.no_recoil); ui_changed(c)
            c, cfg.rapid_fire = imgui.checkbox("8. Rapid Fire & Fast Reload", cfg.rapid_fire); ui_changed(c)
            imgui.tree_pop()
        end

        if imgui.tree_node("Hacking, Damage & Defense") then
            local c
            c, cfg.inf_hacking_time = imgui.checkbox("9. Infinite Hacking Time", cfg.inf_hacking_time); ui_changed(c)
            c, cfg.super_hacking_damage = imgui.checkbox("10. Super Hacking Damage", cfg.super_hacking_damage); ui_changed(c)
            c, cfg.hacking_damage_mult_on = imgui.checkbox("11. Hacking Damage Multiplier", cfg.hacking_damage_mult_on); ui_changed(c)
            c, cfg.hacking_damage_mult = imgui.slider_float("Hacking Damage x", cfg.hacking_damage_mult, 0.5, 50.0); ui_changed(c)
            c, cfg.super_damage = imgui.checkbox("12. Super Damage / One Hit Kill", cfg.super_damage); ui_changed(c)
            c, cfg.damage_mult_on = imgui.checkbox("13. Damage Multiplier", cfg.damage_mult_on); ui_changed(c)
            c, cfg.damage_mult = imgui.slider_float("Weapon Damage x", cfg.damage_mult, 0.5, 50.0); ui_changed(c)
            c, cfg.defense_mult_on = imgui.checkbox("14. Defense Multiplier", cfg.defense_mult_on); ui_changed(c)
            c, cfg.defense_mult = imgui.slider_float("Defense x", cfg.defense_mult, 0.5, 50.0); ui_changed(c)
            imgui.tree_pop()
        end

        if imgui.tree_node("Stats, Timers & Game Speed") then
            local c
            c, cfg.edit_max_health_on = imgui.checkbox("15. Lock Max Health", cfg.edit_max_health_on); ui_changed(c)
            c, cfg.max_health_value = imgui.drag_int("Max Health Value", cfg.max_health_value, 100, 100, 99999); ui_changed(c)
            if imgui.button("Apply Max Health") then apply_max_hp(cfg.max_health_value) end

            c, cfg.edit_max_thrust_on = imgui.checkbox("16. Lock Max Thrust", cfg.edit_max_thrust_on); ui_changed(c)
            c, cfg.max_thrust_value = imgui.drag_float("Max Thrust Value", cfg.max_thrust_value, 50.0, 50.0, 50000.0); ui_changed(c)
            if imgui.button("Apply Max Thrust") then apply_max_thrust(cfg.max_thrust_value) end

            c, cfg.freeze_puzzle_timer = imgui.checkbox("17. Freeze Puzzle Timer", cfg.freeze_puzzle_timer); ui_changed(c)
            c, cfg.freeze_training_timer = imgui.checkbox("18. Freeze Training Timer", cfg.freeze_training_timer); ui_changed(c)

            c, cfg.game_speed_on = imgui.checkbox("19. Set Game Speed", cfg.game_speed_on); ui_changed(c)
            c, cfg.game_speed = imgui.slider_float("Game Speed x", cfg.game_speed, 0.1, 10.0); ui_changed(c)
            imgui.tree_pop()
        end

        if imgui.tree_node("Resources & Currencies") then
            local c
            c, cfg.lunafilament_val = imgui.drag_int("20. Lunafilament (cur: " .. tostring(telemetry.lunafilament) .. ")", cfg.lunafilament_val, 1000, 0, 99999999); ui_changed(c)
            if imgui.button("Set Lunafilament") then apply_currency_edit("lunafilament", cfg.lunafilament_val) end
            c, cfg.lunafilament_mult_on = imgui.checkbox("21. Lunafilament Multiplier", cfg.lunafilament_mult_on); ui_changed(c)
            c, cfg.lunafilament_mult = imgui.slider_float("Lunafilament x", cfg.lunafilament_mult, 1.0, 50.0); ui_changed(c)

            c, cfg.upgrade_comp_val = imgui.drag_int("22. Upgrade Components (cur: " .. tostring(telemetry.upgrade_comp) .. ")", cfg.upgrade_comp_val, 100, 0, 99999999); ui_changed(c)
            if imgui.button("Set Upgrade Components") then apply_currency_edit("upgrade_comp", cfg.upgrade_comp_val) end
            c, cfg.upgrade_comp_mult_on = imgui.checkbox("23. Upgrade Components Multiplier", cfg.upgrade_comp_mult_on); ui_changed(c)
            c, cfg.upgrade_comp_mult = imgui.slider_float("Upgrade Components x", cfg.upgrade_comp_mult, 1.0, 50.0); ui_changed(c)

            c, cfg.pure_lunum_val = imgui.drag_int("24. Pure Lunum (cur: " .. tostring(telemetry.pure_lunum) .. ")", cfg.pure_lunum_val, 100, 0, 99999999); ui_changed(c)
            if imgui.button("Set Pure Lunum") then apply_currency_edit("pure_lunum", cfg.pure_lunum_val) end
            c, cfg.pure_lunum_mult_on = imgui.checkbox("25. Pure Lunum Multiplier", cfg.pure_lunum_mult_on); ui_changed(c)
            c, cfg.pure_lunum_mult = imgui.slider_float("Pure Lunum x", cfg.pure_lunum_mult, 1.0, 50.0); ui_changed(c)

            c, cfg.cabin_coins_val = imgui.drag_int("26. Cabin Coins (cur: " .. tostring(telemetry.cabin_coins) .. ")", cfg.cabin_coins_val, 100, 0, 99999999); ui_changed(c)
            if imgui.button("Set Cabin Coins") then apply_currency_edit("cabin_coins", cfg.cabin_coins_val) end
            c, cfg.cabin_coins_mult_on = imgui.checkbox("27. Cabin Coins Multiplier", cfg.cabin_coins_mult_on); ui_changed(c)
            c, cfg.cabin_coins_mult = imgui.slider_float("Cabin Coins x", cfg.cabin_coins_mult, 1.0, 50.0); ui_changed(c)
            imgui.tree_pop()
        end

        imgui.separator()
        if imgui.button("Disable All Toggles") then
            for k, v in pairs(cfg) do
                if type(v) == "boolean" then cfg[k] = false end
            end
            set_game_speed(1.0)
            ui_changed(true)
            set_msg("All toggles disabled")
        end
        imgui.tree_pop()
    end
end)
