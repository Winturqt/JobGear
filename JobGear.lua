_addon.name = 'JobGear'
_addon.author = 'Wintur'
_addon.version = '1.3.1'
_addon.commands = {'jobgear', 'jg'}

local res = require('resources')
local config = require('config')
local packets = require('packets')
local slips = require('slips')
require('strings')
require('tables')
require('pack')
require('chat')

-- Bag IDs in FFXI / Windower
local WARDROBES = { 8, 10, 11, 12, 13, 14, 15, 16 }
local SCAN_BAGS = { 0, 5, 6, 7, 8, 10, 11, 12, 13, 14, 15, 16, 1, 9, 2, 4 }
local SLIP_HOLDING_BAGS = { 0, 5, 6, 7, 1, 9, 2, 4 }

local BAG_NAMES = {
    [0]='Inventory', [1]='Safe', [2]='Storage', [4]='Locker',
    [5]='Satchel', [6]='Sack', [7]='Case',
    [8]='Wardrobe', [9]='Safe 2', [10]='Wardrobe 2', [11]='Wardrobe 3',
    [12]='Wardrobe 4', [13]='Wardrobe 5', [14]='Wardrobe 6', [15]='Wardrobe 7', [16]='Wardrobe 8',
}

-- Porter Moogle retrieve menu IDs per zone (store menu is retrieve - 1)
local PO_ZONES = {
    [26] = 621, [50] = 959, [53] = 330, [80] = 661, [87] = 603, [94] = 525, [231] = 874,
    [235] = 547, [240] = 870, [245] = 10106, [247] = 138, [248] = 1139, [249] = 338,
    [250] = 309, [252] = 246, [256] = 43, [280] = 802,
}

local PO_EVENTS = {}
for zid, v in pairs(PO_ZONES) do
    PO_EVENTS[zid] = { store = v - 1, retrieve = v }
end

local defaults = {
    move_delay = 0.25,
    porter_delay = 1.0,
    unequip_before_run = true,
    unequip_delay = 1.2,
    move_retrieved_to_wardrobe = true,
    inv_wardrobe_threshold = 60,
    always_keep = {
        'Warp Ring',
        'Dim. Ring (Holla)',
        'Dim. Ring (Dem)',
        'Dim. Ring (Mea)',
        'Trizek Ring',
        'Echad Ring',
        'Capacity Ring',
        'Endorsement Ring',
        'Facility Ring',
        'Nexus Cape',
    },
    job_files = {},
}

local settings = config.load(defaults)

-- ============================================================================
-- Chat helpers
-- ============================================================================

local function log_msg(msg, color)
    windower.add_to_chat(color or 207, '[JobGear] ' .. tostring(msg))
end

local function log_err(msg)
    windower.add_to_chat(123, '[JobGear] ' .. tostring(msg))
end

local function log_ok(msg)
    windower.add_to_chat(158, '[JobGear] ' .. tostring(msg))
end

-- ============================================================================
-- Fast O(1) resource & slip lookup tables
-- ============================================================================

local name_to_ids = nil
local item_to_slip = nil

local function build_name_index()
    if name_to_ids then return name_to_ids end
    name_to_ids = {}
    for id, item in pairs(res.items) do
        if type(item) == 'table' then
            local en = item.en and item.en:lower()
            local enl = item.enl and item.enl:lower()
            if en then
                name_to_ids[en] = name_to_ids[en] or {}
                name_to_ids[en][#name_to_ids[en] + 1] = id
            end
            if enl and enl ~= en then
                name_to_ids[enl] = name_to_ids[enl] or {}
                name_to_ids[enl][#name_to_ids[enl] + 1] = id
            end
        end
    end
    return name_to_ids
end

local function build_slip_index()
    if item_to_slip then return item_to_slip end
    item_to_slip = {}
    for _, sid in ipairs(slips.storages) do
        local list = slips.items[sid]
        if list then
            for _, iid in ipairs(list) do
                if iid and iid ~= 0 then
                    item_to_slip[iid] = sid
                end
            end
        end
    end
    return item_to_slip
end

local function slip_id_for_item(item_id)
    build_slip_index()
    return item_to_slip[item_id]
end

local function is_equippable(id)
    local r = res.items[id]
    return r ~= nil and type(r.slots) == 'table' and next(r.slots) ~= nil
end

local function item_name(id)
    local r = res.items[id]
    return (r and r.en) or ('Item #' .. tostring(id))
end

local function resolve_equippable_ids(name)
    if type(name) ~= 'string' or name == '' then return nil end
    build_name_index()
    local ids = name_to_ids[name:lower()]
    if not ids then return nil end
    local out = {}
    for _, id in ipairs(ids) do
        if is_equippable(id) then
            out[#out + 1] = id
        end
    end
    return #out > 0 and out or nil
end

-- ============================================================================
-- Persistent retrieved-gear log (per character, used as store template)
-- ============================================================================

local function ensure_data_dir()
    local dir = windower.addon_path .. 'data'
    if windower.dir_exists and not windower.dir_exists(dir) then
        windower.create_dir(dir)
    end
    return dir
end

local function retrieved_log_path()
    local p = windower.ffxi.get_player()
    local cname = ((p and p.name) or 'default'):gsub('[^%w_%-]', '')
    return ensure_data_dir() .. '/retrieved_' .. cname .. '.txt'
end

-- Returns map: item_id -> slip_id
local function load_retrieved_log()
    local out = {}
    local f = io.open(retrieved_log_path(), 'r')
    if not f then return out end
    for line in f:lines() do
        local iid, sid = line:match('^%s*(%d+)%s*=%s*(%d+)')
        if iid and sid then
            out[tonumber(iid)] = tonumber(sid)
        end
    end
    f:close()
    return out
end

local function save_retrieved_log(map)
    local lines = { '# JobGear retrieved items log (item_id=slip_id) - used as store template on next job swap' }
    local entries = {}
    for iid, sid in pairs(map or {}) do
        entries[#entries + 1] = { id = iid, sid = sid, name = item_name(iid) }
    end
    table.sort(entries, function(a, b) return a.name < b.name end)
    for _, e in ipairs(entries) do
        lines[#lines + 1] = ('%d=%d # %s'):format(e.id, e.sid, e.name)
    end
    local f = io.open(retrieved_log_path(), 'w')
    if f then
        f:write(table.concat(lines, '\n') .. '\n')
        f:close()
    end
end

local function log_add_retrieved(item_id, slip_id)
    if not item_id or not slip_id then return end
    local m = load_retrieved_log()
    m[item_id] = slip_id
    save_retrieved_log(m)
end

local function log_remove_stored(item_ids)
    local m = load_retrieved_log()
    local changed = false
    for iid in pairs(item_ids or {}) do
        if m[iid] then
            m[iid] = nil
            changed = true
        end
    end
    if changed then save_retrieved_log(m) end
end

-- ============================================================================
-- Bag helpers
-- ============================================================================

local function bag_count(bag_id)
    local info = windower.ffxi.get_bag_info(bag_id)
    if not info or not info.enabled then return 0 end
    return info.count or 0
end

local function bag_free_space(bag_id)
    local info = windower.ffxi.get_bag_info(bag_id)
    if not info or not info.enabled then return 0 end
    return math.max(0, (info.max or 0) - (info.count or 0))
end

local function get_unlocked_wardrobes()
    local out = {}
    for _, bid in ipairs(WARDROBES) do
        local info = windower.ffxi.get_bag_info(bid)
        if info and info.enabled and (info.max or 0) > 0 then
            out[#out + 1] = bid
        end
    end
    return out
end

local function find_item_slot_in_bag(bag_id, item_id)
    local items = windower.ffxi.get_items(bag_id)
    if type(items) ~= 'table' then return nil end
    for s = 1, (items.max or 80) do
        local it = items[s]
        if type(it) == 'table' and it.id == item_id and it.id ~= 0 and (it.status == nil or it.status == 0) then
            return it.slot or s, it
        end
    end
    return nil
end

-- ============================================================================
-- GearSwap .lua parser
-- ============================================================================

local function get_gearswap_data_dir()
    if windower.windower_path and windower.windower_path ~= '' then
        local wp = windower.windower_path:gsub('[/\\]+$', '')
        return wp .. '\\addons\\GearSwap\\data\\'
    end
    local base = windower.addon_path:gsub('[/\\][^/\\]+[/\\]?$', '')
    return base .. '\\GearSwap\\data\\'
end

local function file_exists(path)
    local f = io.open(path, 'r')
    if f then f:close(); return true end
    return false
end

local function resolve_job_lua(job_arg)
    local job = job_arg:upper()
    local data_dir = get_gearswap_data_dir()
    local player = windower.ffxi.get_player()
    local pname = player and player.name or ''

    if type(settings.job_files) == 'table' then
        local ov = settings.job_files[job] or settings.job_files[job:lower()]
        if type(ov) == 'string' and ov ~= '' then
            local p = ov:find('[/\\]') and ov or (data_dir .. ov)
            if file_exists(p) then return p end
        end
    end

    local candidates = {}
    if pname ~= '' then
        candidates[#candidates + 1] = data_dir .. pname .. '_' .. job .. '.lua'
        candidates[#candidates + 1] = data_dir .. pname .. '-' .. job .. '.lua'
        candidates[#candidates + 1] = data_dir .. pname .. '_' .. job:lower() .. '.lua'
        candidates[#candidates + 1] = data_dir .. pname .. '-' .. job:lower() .. '.lua'
    end
    candidates[#candidates + 1] = data_dir .. job .. '.lua'
    candidates[#candidates + 1] = data_dir .. job:lower() .. '.lua'

    for _, p in ipairs(candidates) do
        if file_exists(p) then return p end
    end
    return nil
end

local function strip_lua_comments(src)
    src = src:gsub('%-%-%[(=*)%[.-%]%1%]', '')
    src = src:gsub('%-%-[^\r\n]*', '')
    return src
end

local SKIP_INCLUDES = {
    ['mote-include.lua'] = true,
    ['mote-include'] = true,
    ['organizer-lib'] = true,
    ['organizer-lib.lua'] = true,
    ['sel-include.lua'] = true,
    ['sel-include'] = true,
    ['rev-include.lua'] = true,
}

local function parse_gearswap_file(path, visited, wanted_ids, found_names)
    visited = visited or {}
    wanted_ids = wanted_ids or {}
    found_names = found_names or {}

    local norm = path:lower()
    if visited[norm] then return wanted_ids, found_names end
    visited[norm] = true

    local f = io.open(path, 'r')
    if not f then return wanted_ids, found_names end
    local raw = f:read('*a')
    f:close()
    if not raw or raw == '' then return wanted_ids, found_names end

    local cleaned = strip_lua_comments(raw)

    local data_dir = get_gearswap_data_dir()
    for inc in cleaned:gmatch("include%s*%(%s*['\"]([^'\"]+)['\"]%s*%)") do
        local inc_low = inc:lower()
        if not SKIP_INCLUDES[inc_low] then
            local inc_path = data_dir .. inc
            if not inc_path:lower():endswith('.lua') then
                if not file_exists(inc_path) and file_exists(inc_path .. '.lua') then
                    inc_path = inc_path .. '.lua'
                end
            end
            if file_exists(inc_path) then
                parse_gearswap_file(inc_path, visited, wanted_ids, found_names)
            end
        end
    end

    local function try_string(s)
        if not s or #s < 2 or #s > 48 then return end
        local ids = resolve_equippable_ids(s)
        if ids then
            found_names[s:lower()] = res.items[ids[1]].en or s
            for _, id in ipairs(ids) do
                wanted_ids[id] = true
            end
        end
    end

    for s in cleaned:gmatch('"([^"\r\n]+)"') do
        try_string(s)
    end
    for s in cleaned:gmatch("'([^'\r\n]+)'") do
        try_string(s)
    end

    return wanted_ids, found_names
end

local function add_always_keep(wanted_ids)
    if type(settings.always_keep) ~= 'table' then return end
    for _, nm in pairs(settings.always_keep) do
        if type(nm) == 'string' and nm ~= '' then
            local ids = resolve_equippable_ids(nm)
            if ids then
                for _, id in ipairs(ids) do
                    wanted_ids[id] = true
                end
            end
        end
    end
end

-- ============================================================================
-- Porter Moogle slip helpers
-- ============================================================================

local function find_porter_moogle()
    local npc = windower.ffxi.get_mob_by_name('Porter Moogle')
    if npc and npc.distance and math.sqrt(npc.distance) < 6 then
        return npc
    end
    return nil
end

local function find_owned_slips()
    local owned = {}
    for _, bid in ipairs(SLIP_HOLDING_BAGS) do
        local info = windower.ffxi.get_bag_info(bid)
        if info and info.enabled then
            local items = windower.ffxi.get_items(bid)
            if type(items) == 'table' then
                for s = 1, (items.max or 80) do
                    local it = items[s]
                    if type(it) == 'table' and it.id and it.id ~= 0 and slips.items[it.id] then
                        owned[it.id] = bid
                    end
                end
            end
        end
    end
    return owned
end

local function is_item_slip_storable(it, slip_id)
    if not it or not slip_id then return false end
    if type(it.extdata) ~= 'string' or #it.extdata < 12 then return true end
    local slip13 = slips.storages[13]
    if slip_id ~= slip13 then
        return it.extdata:byte(1) ~= 2
    else
        return (it.extdata:byte(2) % 0x80 >= 0x40) and (it.extdata:byte(12) >= 0x80)
    end
end

-- ============================================================================
-- Planning (Porter Moogle items ONLY, using retrieved log as store template)
-- ============================================================================

-- mode:
--   'both'     : store logged retrieved items not needed by <JOB(s)> + retrieve <JOB(s)> from Porter Moogle
--   'retrieve' : retrieve <JOB(s)> from Porter Moogle only
--   'return'   : store ALL logged retrieved items back to Porter Moogle (no job Lua needed)
--   'storeall' : sweep ALL unused slip-storable items in bags/wardrobes (not just logged ones) for <JOB(s)>
local function build_plan(job_args, mode)
    mode = mode or 'both'

    local job_list = {}
    if type(job_args) == 'table' then
        for _, j in ipairs(job_args) do
            if type(j) == 'string' and j ~= '' then
                job_list[#job_list + 1] = j:upper()
            end
        end
    elseif type(job_args) == 'string' and job_args ~= '' then
        job_list[1] = job_args:upper()
    end

    local lua_paths = {}
    local visited, wanted_ids, found_names = {}, {}, {}
    if mode ~= 'return' then
        if #job_list == 0 then
            return nil, 'No job specified.'
        end
        for _, j in ipairs(job_list) do
            local lp = resolve_job_lua(j)
            if not lp then
                return nil, 'Could not find GearSwap file for "' .. tostring(j) .. '" in ' .. get_gearswap_data_dir()
            end
            lua_paths[#lua_paths + 1] = lp
            parse_gearswap_file(lp, visited, wanted_ids, found_names)
        end
        add_always_keep(wanted_ids)
    else
        add_always_keep(wanted_ids)
    end
    local lua_path = #lua_paths > 0 and table.concat(lua_paths, ', ') or nil

    local retrieved_log = load_retrieved_log()
    local owned_slips = find_owned_slips()
    local porter_near = find_porter_moogle() ~= nil

    local ok_slips, player_slip_items = pcall(slips.get_player_items)
    if not ok_slips or type(player_slip_items) ~= 'table' then
        player_slip_items = {}
    end

    -- item_id -> slip_id for everything currently stored on slips this character holds
    local on_slip = {}
    for sid, list in pairs(player_slip_items) do
        if owned_slips[sid] and type(list) == 'table' then
            for _, iid in ipairs(list) do
                on_slip[iid] = sid
            end
        end
    end

    -- Clean up any retrieved_log entries that are ALREADY back on a slip
    local already_back = {}
    for iid in pairs(retrieved_log) do
        if on_slip[iid] then already_back[iid] = true end
    end
    if next(already_back) then
        log_remove_stored(already_back)
        for iid in pairs(already_back) do retrieved_log[iid] = nil end
    end

    local owned_in_bags = {}
    local equipped_skipped = {}   -- items we wanted to store, skipped because currently equipped/locked
    local missing_slip_skipped = {} -- logged items whose slip isn't in an accessible bag
    local slip_store_items = {}
    local slip_retrieve_ids = {}
    local planned_store_id = {}

    local use_template = (mode == 'both' or mode == 'return')
    local sweep_all = (mode == 'storeall')

    for _, bid in ipairs(SCAN_BAGS) do
        local info = windower.ffxi.get_bag_info(bid)
        if info and info.enabled then
            local items = windower.ffxi.get_items(bid)
            if type(items) == 'table' then
                for s = 1, (items.max or 80) do
                    local it = items[s]
                    if type(it) == 'table' and it.id and it.id ~= 0 then
                        owned_in_bags[it.id] = true

                        local should_store = false
                        if use_template then
                            should_store = (retrieved_log[it.id] ~= nil) and not wanted_ids[it.id]
                        elseif sweep_all then
                            should_store = is_equippable(it.id) and not wanted_ids[it.id]
                        end

                        if should_store and not on_slip[it.id] and not planned_store_id[it.id] then
                            local sid = retrieved_log[it.id] or slip_id_for_item(it.id)
                            if sid and is_item_slip_storable(it, sid) then
                                if (it.status or 0) ~= 0 then
                                    equipped_skipped[it.id] = item_name(it.id)
                                elseif not owned_slips[sid] then
                                    missing_slip_skipped[it.id] = item_name(it.id) .. ' (' .. item_name(sid) .. ')'
                                else
                                    planned_store_id[it.id] = true
                                    slip_store_items[#slip_store_items + 1] = {
                                        id = it.id, bag = bid, slot = it.slot or s, slip_id = sid
                                    }
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    if mode == 'both' or mode == 'retrieve' then
        for iid, sid in pairs(on_slip) do
            if wanted_ids[iid] and not owned_in_bags[iid] then
                slip_retrieve_ids[iid] = sid
            end
        end
    end

    local unique_count = 0
    for _ in pairs(found_names) do unique_count = unique_count + 1 end
    local log_count = 0
    for _ in pairs(retrieved_log) do log_count = log_count + 1 end

    return {
        job = (#job_list > 0) and table.concat(job_list, '+') or 'RETURN',
        mode = mode,
        lua_path = lua_path,
        unique_lua_items = unique_count,
        log_count = log_count,
        wanted_ids = wanted_ids,
        wardrobes = get_unlocked_wardrobes(),
        owned_slips = owned_slips,
        porter_near = porter_near,
        slip_store_items = slip_store_items,
        slip_retrieve_ids = slip_retrieve_ids,
        equipped_skipped = equipped_skipped,
        missing_slip_skipped = missing_slip_skipped,
    }
end

-- ============================================================================
-- Execution engine (Porter Moogle store/retrieve ONLY)
-- ============================================================================

local run = nil
local pending_start = false
local move_queue = {}
local move_last_t = 0

local po = {
    state = 0,       -- 0=idle, 1=traded (await 0x034), 2=in menu, 3=closing (await 0x052)
    mode = nil,      -- 'store' | 'retrieve'
    store_ids = {},
    retrieve_ids = {},
    requested_ids = {}, -- item_id -> slip_id actually requested during this retrieve trade
    start_inv_count = 0,
    paused_for_inv = false,
    last_update = nil,
    return_slips = {}, -- slip_id -> origin_bag
    on_done = nil,
    started_at = 0,
}

local function reset_porter()
    po.state = 0
    po.mode = nil
    po.store_ids = {}
    po.retrieve_ids = {}
    po.requested_ids = {}
    po.start_inv_count = 0
    po.paused_for_inv = false
    po.last_update = nil
    po.on_done = nil
    po.started_at = 0
end

local function enqueue_move(fn)
    move_queue[#move_queue + 1] = fn
end

local function cancel_run(reason)
    run = nil
    pending_start = false
    move_queue = {}
    reset_porter()
    if reason then log_msg(reason) end
end

local function po_inject_option(npc_id, npc_index, zone_id, menu_id, option_index, automated)
    windower.packets.inject_outgoing(0x5B, ('I3H4'):pack(0, npc_id, option_index, npc_index, automated, zone_id, menu_id))
    return true
end

local function po_trade_npc(npc, slots)
    local fields = { ['Target'] = npc.id, ['Target Index'] = npc.index, ['Number of Items'] = math.min(#slots, 8) }
    for i = 1, 8 do
        fields['Item Count ' .. i] = slots[i] and 1 or 0
        fields['Item Index ' .. i] = slots[i] or 0
    end
    pcall(packets.inject, packets.new('outgoing', 0x036, fields))
    po.state = 1
    po.started_at = os.clock()
end

local function po_return_pulled_slips(cb)
    local to_return = po.return_slips
    po.return_slips = {}
    for sid, orig_bag in pairs(to_return) do
        local s_id, o_bag = sid, orig_bag
        enqueue_move(function()
            local slot = find_item_slot_in_bag(0, s_id)
            if slot and bag_free_space(o_bag) > 0 then
                pcall(windower.ffxi.move_item, 0, o_bag, slot, 1)
            end
        end)
    end
    if cb then
        enqueue_move(cb)
    end
end

-- Move ONLY the items we just retrieved from Porter Moogle out of Inventory into unlocked Wardrobes
local function move_retrieved_to_wardrobes(retrieved_set, wardrobes)
    if not settings.move_retrieved_to_wardrobe then return end
    if not retrieved_set or not next(retrieved_set) then return end
    for iid in pairs(retrieved_set) do
        local id = iid
        enqueue_move(function()
            local cur_slot = find_item_slot_in_bag(0, id)
            if not cur_slot then return end
            for _, wb in ipairs(wardrobes) do
                if bag_free_space(wb) > 0 then
                    pcall(windower.ffxi.move_item, 0, wb, cur_slot, 1)
                    return
                end
            end
        end)
    end
end

local function advance_run()
    if not run then return end
    local r = run

    -- PHASE 1: Store items onto Porter Moogle slips
    if r.phase == 'slip_store' then
        if not r.slip_store_groups then
            r.slip_store_groups = {}
            local by_slip = {}
            for _, entry in ipairs(r.plan.slip_store_items) do
                by_slip[entry.slip_id] = by_slip[entry.slip_id] or {}
                by_slip[entry.slip_id][#by_slip[entry.slip_id] + 1] = entry
            end
            for sid, list in pairs(by_slip) do
                r.slip_store_groups[#r.slip_store_groups + 1] = { slip_id = sid, items = list, idx = 1 }
            end
            r.slip_store_gidx = 1
            if #r.slip_store_groups > 0 then
                log_msg(('Storing %d piece(s) onto Porter Moogle slip(s)...'):format(#r.plan.slip_store_items))
            end
        end

        local grp = r.slip_store_groups[r.slip_store_gidx]
        if not grp then
            po_return_pulled_slips(function()
                r.phase = 'slip_retrieve'
                advance_run()
            end)
            return
        end

        if grp.idx > #grp.items then
            r.slip_store_gidx = r.slip_store_gidx + 1
            advance_run()
            return
        end

        local npc = find_porter_moogle()
        if not npc then
            log_err('Porter Moogle no longer in range; stopping.')
            po_return_pulled_slips(function()
                r.phase = 'done'
                advance_run()
            end)
            return
        end

        local slip_in_inv = find_item_slot_in_bag(0, grp.slip_id) ~= nil
        local free_inv = bag_free_space(0)
        local needed_for_slip = slip_in_inv and 0 or 1
        local batch_cap = math.min(7, free_inv - needed_for_slip)
        if batch_cap <= 0 then
            log_err('Inventory full; need at least 2 free inventory slots to store on Porter Moogle.')
            po_return_pulled_slips(function()
                r.phase = 'done'
                advance_run()
            end)
            return
        end

        local batch = {}
        while #batch < batch_cap and grp.idx <= #grp.items do
            batch[#batch + 1] = grp.items[grp.idx]
            grp.idx = grp.idx + 1
        end

        if not slip_in_inv then
            local slip_bag = r.plan.owned_slips[grp.slip_id]
            if slip_bag and slip_bag ~= 0 then
                enqueue_move(function()
                    local sslot = find_item_slot_in_bag(slip_bag, grp.slip_id)
                    if sslot and bag_free_space(0) > 0 then
                        po.return_slips[grp.slip_id] = slip_bag
                        pcall(windower.ffxi.move_item, slip_bag, 0, sslot, 1)
                    end
                end)
            end
        end

        local batch_ids = {}
        for _, entry in ipairs(batch) do
            local iid, fbag = entry.id, entry.bag
            batch_ids[iid] = true
            if fbag ~= 0 then
                enqueue_move(function()
                    local slot = find_item_slot_in_bag(fbag, iid)
                    if slot and bag_free_space(0) > 0 then
                        pcall(windower.ffxi.move_item, fbag, 0, slot, 1)
                    end
                end)
            end
        end

        r.wait_for = {
            kind = 'slip_store_trade',
            slip_id = grp.slip_id,
            item_ids = batch_ids,
            deadline = 0,
            armed = false,
        }
        enqueue_move(function()
            if run and run.wait_for then
                run.wait_for.deadline = os.clock() + 8.0
                run.wait_for.armed = true
            end
        end)
        return
    end

    -- PHASE 2: Retrieve needed items from Porter Moogle slips
    if r.phase == 'slip_retrieve' then
        if not r.slip_ret_groups then
            r.slip_ret_groups = {}
            local by_slip = {}
            local total_ret = 0
            for iid, sid in pairs(r.plan.slip_retrieve_ids) do
                by_slip[sid] = by_slip[sid] or {}
                by_slip[sid][iid] = true
                total_ret = total_ret + 1
            end
            for sid, idset in pairs(by_slip) do
                r.slip_ret_groups[#r.slip_ret_groups + 1] = { slip_id = sid, ids = idset, tries = 0 }
            end
            r.slip_ret_gidx = 1
            if total_ret > 0 then
                log_msg(('Retrieving %d piece(s) from Porter Moogle slip(s)...'):format(total_ret))
            end
        end

        local grp = r.slip_ret_groups[r.slip_ret_gidx]
        if not grp then
            po_return_pulled_slips(function()
                r.phase = 'done'
                advance_run()
            end)
            return
        end

        local remaining = {}
        local rem_count = 0
        for iid in pairs(grp.ids) do
            remaining[iid] = true
            rem_count = rem_count + 1
        end
        if rem_count == 0 or (grp.stalls or 0) >= 3 then
            r.slip_ret_gidx = r.slip_ret_gidx + 1
            advance_run()
            return
        end

        local npc = find_porter_moogle()
        if not npc then
            log_err('Porter Moogle no longer in range; stopping.')
            po_return_pulled_slips(function()
                r.phase = 'done'
                advance_run()
            end)
            return
        end

        local slip_in_inv = find_item_slot_in_bag(0, grp.slip_id) ~= nil
        local free_inv = bag_free_space(0)
        if free_inv <= (slip_in_inv and 0 or 1) then
            log_err('Inventory full; cannot retrieve more items from Porter Moogle.')
            po_return_pulled_slips(function()
                r.phase = 'done'
                advance_run()
            end)
            return
        end

        if not slip_in_inv then
            local slip_bag = r.plan.owned_slips[grp.slip_id]
            if slip_bag and slip_bag ~= 0 then
                enqueue_move(function()
                    local sslot = find_item_slot_in_bag(slip_bag, grp.slip_id)
                    if sslot and bag_free_space(0) > 0 then
                        po.return_slips[grp.slip_id] = slip_bag
                        pcall(windower.ffxi.move_item, slip_bag, 0, sslot, 1)
                    end
                end)
            end
        end

        r.wait_for = {
            kind = 'slip_retrieve_trade',
            slip_id = grp.slip_id,
            item_ids = remaining,
            deadline = 0,
            armed = false,
        }
        enqueue_move(function()
            if run and run.wait_for then
                run.wait_for.deadline = os.clock() + 8.0
                run.wait_for.armed = true
            end
        end)
        return
    end

    -- PHASE 3: Done
    if r.phase == 'done' then
        local st = r.stats
        log_ok(('Done (%s): stored %d to Porter Moogle, retrieved %d from Porter Moogle.'):format(
            r.plan.job, st.stored_slips, st.retrieved_slips))

        local eq_list = {}
        for _, nm in pairs(r.plan.equipped_skipped or {}) do eq_list[#eq_list + 1] = nm end
        if #eq_list > 0 then
            table.sort(eq_list)
            log_err(('Skipped %d equipped item(s) (unequip/swap job & re-run): %s'):format(
                #eq_list, table.concat(eq_list, ', ')))
        end

        local ms_list = {}
        for _, nm in pairs(r.plan.missing_slip_skipped or {}) do ms_list[#ms_list + 1] = nm end
        if #ms_list > 0 then
            table.sort(ms_list)
            log_err(('Skipped %d item(s) (slip not in accessible bag): %s'):format(
                #ms_list, table.concat(ms_list, ', ')))
        end

        run = nil
    end
end

-- ============================================================================
-- Porter Moogle packet handling
-- ============================================================================

local function handle_porter_menu(data, update)
    local zone_id, menu_id = data:unpack('H2', 0x2A + 1)
    local ev = PO_EVENTS[zone_id]
    if not ev then return false end

    if po.mode == 'store' and menu_id == ev.store then
        po.state = 2
        if data:byte(0x0C + 1) == 0 then
            return data:sub(1, 8) .. string.char(1, 0, 0, 0, 1) .. data:sub(14)
        end
        return false
    elseif po.mode == 'retrieve' and menu_id == ev.retrieve then
        if update and update == po.last_update then return true end
        po.state = 2
        po.last_update = update

        local npc_id = data:unpack('I', 0x04 + 1)
        local npc_index = data:unpack('H', 0x28 + 1)

        local threshold = tonumber(settings.inv_wardrobe_threshold) or 60
        local inv_info = windower.ffxi.get_bag_info(0)
        local inv_max = (inv_info and inv_info.max) or 80
        local inv_cnt = (inv_info and inv_info.count) or 0
        local effective_cap = threshold
        if po.start_inv_count >= threshold then
            effective_cap = math.min(inv_max - 1, po.start_inv_count + 5)
        end

        if bag_free_space(0) > 0 and inv_cnt < effective_cap then
            local option_index = 0
            local stored_items = update and update:sub(5, 28) or data:sub(9, 32)
            local slip_number = data:unpack('I', 0x24 + 1) + 1
            local slip_id = slips.storages[slip_number]
            local slip_table = slip_id and slips.items[slip_id]
            if slip_table then
                for bit_pos = 0, 191 do
                    if stored_items:unpack('b', math.floor(bit_pos / 8) + 1, bit_pos % 8 + 1) == 1 then
                        local item_id = slip_table[bit_pos + 1]
                        if item_id and po.retrieve_ids[item_id] then
                            if update and bit_pos == update:unpack('I', 0x2A + 1) then
                                po.retrieve_ids[item_id] = nil
                            else
                                po.requested_ids[item_id] = slip_id
                                return po_inject_option(npc_id, npc_index, zone_id, menu_id, option_index, 1)
                            end
                        end
                        option_index = option_index + 1
                    end
                end
            end
        elseif inv_cnt >= effective_cap then
            po.paused_for_inv = true
        end

        po.state = 3
        return po_inject_option(npc_id, npc_index, zone_id, menu_id, 0x40000000, 0)
    end
    return false
end

windower.register_event('incoming chunk', function(id, data)
    if po.state == 0 then return nil end

    local delay = tonumber(settings.porter_delay) or 1.0
    if id == 0x034 and po.state == 1 then
        return handle_porter_menu(data, nil)
    elseif id == 0x05C and po.state == 2 then
        local last34 = windower.packets.last_incoming(0x34)
        if last34 then handle_porter_menu(last34, data) end
    elseif id == 0x052 and po.state ~= 0 then
        if po.state == 3 then
            local cb = po.on_done
            reset_porter()
            if cb then coroutine.schedule(cb, delay) end
        elseif po.state == 2 and data:byte(5) == 2 then
            local last34 = windower.packets.last_incoming(0x34)
            if last34 then
                local zone_id, menu_id = last34:unpack('H2', 0x2A + 1)
                if menu_id == data:unpack('H', 6) then
                    local npc_id = last34:unpack('I', 5)
                    local npc_index = last34:unpack('H', 0x28 + 1)
                    po_inject_option(npc_id, npc_index, zone_id, menu_id, 0x40000000, 0)
                    local cb = po.on_done
                    reset_porter()
                    if cb then coroutine.schedule(cb, delay) end
                end
            end
        end
    end
end)

windower.register_event('outgoing chunk', function(id, original, modified, injected)
    if id == 0x05B and not injected and po.state ~= 0 then
        po.state = 3
    end
end)

windower.register_event('zone change', function()
    if run or #move_queue > 0 or po.state ~= 0 then
        cancel_run('Cancelled due to zone change.')
    end
end)

-- ============================================================================
-- Prerender tick
-- ============================================================================

windower.register_event('prerender', function()
    local now = os.clock()

    if #move_queue > 0 and (now - move_last_t) >= (settings.move_delay or 0.25) then
        move_last_t = now
        local fn = table.remove(move_queue, 1)
        if fn then
            local ok, err = xpcall(fn, debug.traceback)
            if not ok then log_err('Move error: ' .. tostring(err)) end
        end
        return
    end

    if po.state ~= 0 and po.started_at > 0 and (now - po.started_at) > 15 then
        log_err('Porter Moogle interaction timed out; moving on.')
        local cb = po.on_done
        reset_porter()
        if cb then pcall(cb) end
        return
    end

    if run and run.wait_for and run.wait_for.armed and #move_queue == 0 and po.state == 0 then
        local wf = run.wait_for
        local slip_slot = find_item_slot_in_bag(0, wf.slip_id)

        if wf.kind == 'slip_store_trade' then
            local all_ready = slip_slot ~= nil
            local trade_slots = slip_slot and { slip_slot } or {}
            local ready_ids = {}
            local count_ready = 0
            for iid in pairs(wf.item_ids) do
                local islot = find_item_slot_in_bag(0, iid)
                if islot then
                    trade_slots[#trade_slots + 1] = islot
                    ready_ids[iid] = true
                    count_ready = count_ready + 1
                else
                    all_ready = false
                end
            end

            if all_ready or now >= wf.deadline then
                run.wait_for = nil
                local npc = find_porter_moogle()
                if npc and slip_slot and count_ready > 0 then
                    po.mode = 'store'
                    po.store_ids = ready_ids
                    po.on_done = function()
                        if not run then return end
                        -- Only remove from retrieved log if the item actually left Inventory
                        local confirmed = {}
                        local confirmed_n = 0
                        for iid in pairs(ready_ids) do
                            if not find_item_slot_in_bag(0, iid) then
                                confirmed[iid] = true
                                confirmed_n = confirmed_n + 1
                            end
                        end
                        log_remove_stored(confirmed)
                        run.stats.stored_slips = run.stats.stored_slips + confirmed_n
                        advance_run()
                    end
                    po_trade_npc(npc, trade_slots)
                else
                    advance_run()
                end
            end

        elseif wf.kind == 'slip_retrieve_trade' then
            if slip_slot ~= nil or now >= wf.deadline then
                run.wait_for = nil
                local npc = find_porter_moogle()
                if npc and slip_slot then
                    run.just_retrieved = {}
                    po.mode = 'retrieve'
                    po.retrieve_ids = wf.item_ids
                    po.requested_ids = {}
                    po.start_inv_count = bag_count(0)
                    po.paused_for_inv = false
                    local req_ref = po.requested_ids
                    po.on_done = function()
                        if not run then return end
                        local grp = run.slip_ret_groups and run.slip_ret_groups[run.slip_ret_gidx]
                        local newly_got = {}
                        local got_n = 0
                        for iid, sid in pairs(req_ref) do
                            if find_item_slot_in_bag(0, iid) then
                                log_add_retrieved(iid, sid)
                                newly_got[iid] = true
                                got_n = got_n + 1
                                run.stats.retrieved_slips = run.stats.retrieved_slips + 1
                                if grp then grp.ids[iid] = nil end
                            end
                        end
                        local more = grp ~= nil and next(grp.ids) ~= nil
                        if got_n > 0 then
                            if grp then grp.stalls = 0 end
                            if more and bag_count(0) >= (tonumber(settings.inv_wardrobe_threshold) or 60) then
                                log_msg(('Inventory at %d/%d; moving %d retrieved piece(s) to wardrobes before continuing...'):format(
                                    bag_count(0), (windower.ffxi.get_bag_info(0) or {}).max or 80, got_n))
                            end
                        else
                            if grp then grp.stalls = (grp.stalls or 0) + 1 end
                        end
                        move_retrieved_to_wardrobes(newly_got, run.plan.wardrobes)
                        if not more then
                            run.slip_ret_gidx = run.slip_ret_gidx + 1
                        end
                        enqueue_move(function() advance_run() end)
                    end
                    po_trade_npc(npc, { slip_slot })
                else
                    run.slip_ret_gidx = run.slip_ret_gidx + 1
                    advance_run()
                end
            end
        end
    end
end)

-- ============================================================================
-- Preview & Command handlers
-- ============================================================================

local function write_preview_log(plan)
    local dir = ensure_data_dir()
    local lines = {}
    lines[#lines + 1] = ('JobGear Porter Preview for %s (%s)'):format(plan.job, os.date('%Y-%m-%d %H:%M:%S'))
    lines[#lines + 1] = ('GearSwap file: %s (%d unique equippable items)'):format(tostring(plan.lua_path), plan.unique_lua_items)
    lines[#lines + 1] = ('Retrieved log tracked items: %d'):format(plan.log_count)
    lines[#lines + 1] = ('Porter Moogle nearby: %s'):format(tostring(plan.porter_near))
    lines[#lines + 1] = ''

    lines[#lines + 1] = ('--- Store to Porter Moogle (%d) ---'):format(#plan.slip_store_items)
    for _, e in ipairs(plan.slip_store_items) do
        lines[#lines + 1] = ('  %s  (%s -> %s)'):format(item_name(e.id), BAG_NAMES[e.bag] or e.bag, item_name(e.slip_id))
    end
    lines[#lines + 1] = ''

    local sret = {}
    for iid, sid in pairs(plan.slip_retrieve_ids) do
        sret[#sret + 1] = ('  %s  (from %s)'):format(item_name(iid), item_name(sid))
    end
    table.sort(sret)
    lines[#lines + 1] = ('--- Retrieve from Porter Moogle (%d) ---'):format(#sret)
    for _, l in ipairs(sret) do lines[#lines + 1] = l end

    local eq = {}
    for _, nm in pairs(plan.equipped_skipped or {}) do eq[#eq + 1] = nm end
    if #eq > 0 then
        table.sort(eq)
        lines[#lines + 1] = ''
        lines[#lines + 1] = ('--- Skipped (Currently Equipped) (%d) ---'):format(#eq)
        for _, nm in ipairs(eq) do lines[#lines + 1] = '  ' .. nm end
    end

    local f = io.open(dir .. '/last_preview.txt', 'w')
    if f then f:write(table.concat(lines, '\n') .. '\n'); f:close() end
end

local function show_preview(job_arg)
    local plan, err = build_plan(job_arg, 'both')
    if not plan then log_err(err); return end
    write_preview_log(plan)

    local ret_n = 0
    for _ in pairs(plan.slip_retrieve_ids) do ret_n = ret_n + 1 end
    local eq_n = 0
    for _ in pairs(plan.equipped_skipped or {}) do eq_n = eq_n + 1 end

    log_ok(('Preview for %s (%d Lua items, %d in retrieved log) | Porter nearby: %s'):format(
        plan.job, plan.unique_lua_items, plan.log_count, plan.porter_near and 'YES' or 'NO'))
    log_msg(('  Store to Porter Moogle (from log): %d piece(s)'):format(#plan.slip_store_items))
    log_msg(('  Retrieve from Porter Moogle:       %d piece(s)'):format(ret_n))
    if eq_n > 0 then
        log_err(('  Equipped (cannot store until unequipped): %d piece(s)'):format(eq_n))
    end
    log_msg('  Full list -> addons/JobGear/data/last_preview.txt')
end

local function execute_job(job_arg, mode)
    pending_start = false
    local plan, err = build_plan(job_arg, mode)
    if not plan then log_err(err); return end

    local ret_n = 0
    for _ in pairs(plan.slip_retrieve_ids) do ret_n = ret_n + 1 end

    if #plan.slip_store_items == 0 and ret_n == 0 then
        log_ok(('Nothing to store or retrieve at the Porter Moogle for %s.'):format(plan.job))
        local eq_list = {}
        for _, nm in pairs(plan.equipped_skipped or {}) do eq_list[#eq_list + 1] = nm end
        if #eq_list > 0 then
            table.sort(eq_list)
            log_err(('Note: %d logged item(s) are currently equipped: %s'):format(#eq_list, table.concat(eq_list, ', ')))
        end
        return
    end

    if not plan.porter_near then
        log_err(('Stand within 6 yalms of a Porter Moogle first (%d to store, %d to retrieve for %s).'):format(
            #plan.slip_store_items, ret_n, plan.job))
        return
    end

    log_ok(('Porter Moogle (%s): %d to store, %d to retrieve...'):format(
        plan.job, #plan.slip_store_items, ret_n))

    run = {
        plan = plan,
        phase = (#plan.slip_store_items > 0) and 'slip_store' or 'slip_retrieve',
        just_retrieved = {},
        stats = {
            stored_slips = 0,
            retrieved_slips = 0,
        },
    }
    advance_run()
end

local function start_job(job_arg, mode)
    mode = mode or 'both'
    if run or pending_start or #move_queue > 0 or po.state ~= 0 then
        log_err('Already running. Wait for it to finish or run //jg stop.')
        return
    end

    -- Check Porter Moogle proximity up front so we don't unequip gear if you're not at a Porter Moogle
    if not find_porter_moogle() then
        log_err('Stand within 6 yalms of a Porter Moogle first.')
        return
    end

    if settings.unequip_before_run ~= false then
        pending_start = true
        local wait_s = tonumber(settings.unequip_delay) or 1.2
        log_msg('Unequipping gear (//gs equip naked)...')
        windower.send_command('gs equip naked')
        coroutine.schedule(function()
            if not pending_start then return end
            local ok, err = xpcall(function() execute_job(job_arg, mode) end, debug.traceback)
            if not ok then
                pending_start = false
                log_err('Start error: ' .. tostring(err))
            end
        end, wait_s)
    else
        execute_job(job_arg, mode)
    end
end

local function get_default_job(arg)
    if arg and arg ~= '' then return arg end
    local p = windower.ffxi.get_player()
    return p and p.main_job or nil
end

local function parse_job_list(args, start_idx)
    local jobs, seen = {}, {}
    for i = start_idx, #args do
        local raw = tostring(args[i] or '')
        for token in raw:gmatch('[^,/+%s]+') do
            local j = token:upper()
            if j ~= '' and not seen[j] then
                seen[j] = true
                jobs[#jobs + 1] = j
            end
        end
    end
    if #jobs == 0 then
        local def = get_default_job(nil)
        if def then jobs[1] = def:upper() end
    end
    return jobs
end

local function print_help()
    log_ok('Commands (Porter Moogle only):')
    log_msg('  //jg <JOB> [JOB2 ...]       - Store logged gear not in listed job(s) & retrieve all listed job(s)')
    log_msg('  //jg get <JOB> [JOB2 ...]   - Retrieve ONLY listed job(s) from Porter Moogle (keeps current gear out)')
    log_msg('  //jg return                 - Store ALL previously retrieved gear back to Porter Moogle')
    log_msg('  //jg storeall <JOB> [...]   - Sweep & store ALL unused slip-storable gear not in listed job(s)')
    log_msg('  //jg log                    - Show items currently tracked in your retrieved-gear log')
    log_msg('  //jg clearlog               - Clear your retrieved-gear log')
    log_msg('  //jg preview <JOB> [...]    - Dry-run (writes addons/JobGear/data/last_preview.txt)')
    log_msg('  //jg keep [item name]       - List or add an item to never store')
    log_msg('  //jg unkeep <item name>     - Remove an item from always_keep')
    log_msg('  //jg file <JOB> <file>      - Map a job to a custom GearSwap .lua filename')
    log_msg('  //jg maxinv [number]        - Set inventory count threshold to flush to wardrobes (default 60)')
    log_msg('  //jg stop                   - Cancel an in-progress run')
end

local function handle_command(...)
    local args = { ... }
    local cmd = (args[1] or ''):lower()

    if cmd == 'help' or cmd == 'h' or cmd == '?' then
        print_help()
    elseif cmd == 'stop' or cmd == 'cancel' then
        cancel_run('Stopped.')
    elseif cmd == 'log' then
        local m = load_retrieved_log()
        local names = {}
        for iid in pairs(m) do names[#names + 1] = item_name(iid) end
        table.sort(names)
        if #names == 0 then
            log_msg('Retrieved-gear log is empty.')
        else
            log_ok(('Retrieved-gear log (%d item(s)): %s'):format(#names, table.concat(names, ', ')))
        end
    elseif cmd == 'clearlog' then
        save_retrieved_log({})
        log_ok('Cleared retrieved-gear log.')
    elseif cmd == 'preview' or cmd == 'check' or cmd == 'dry' then
        local jobs = parse_job_list(args, 2)
        if #jobs == 0 then log_err('Could not determine job.'); return end
        show_preview(jobs)
    elseif cmd == 'get' or cmd == 'pull' or cmd == 'retrieve' then
        local jobs = parse_job_list(args, 2)
        if #jobs == 0 then log_err('Could not determine job.'); return end
        start_job(jobs, 'retrieve')
    elseif cmd == 'return' or cmd == 'store' or cmd == 'put' then
        start_job(nil, 'return')
    elseif cmd == 'storeall' then
        local jobs = parse_job_list(args, 2)
        if #jobs == 0 then log_err('Could not determine job.'); return end
        start_job(jobs, 'storeall')
    elseif cmd == 'keep' then
        if #args < 2 then
            local list = {}
            for _, v in pairs(settings.always_keep or {}) do
                if type(v) == 'string' and v ~= '' then list[#list + 1] = v end
            end
            table.sort(list)
            log_msg('always_keep: ' .. table.concat(list, ', '))
        else
            local nm = table.concat(args, ' ', 2)
            local list = {}
            local exists = false
            for _, v in pairs(settings.always_keep or {}) do
                if type(v) == 'string' and v ~= '' then
                    list[#list + 1] = v
                    if v:lower() == nm:lower() then exists = true end
                end
            end
            if not exists then list[#list + 1] = nm end
            settings.always_keep = list
            settings:save()
            log_ok(exists and ('Already in always_keep: ' .. nm) or ('Added to always_keep: ' .. nm))
        end
    elseif cmd == 'unkeep' then
        local nm = table.concat(args, ' ', 2):lower()
        if nm == '' then log_err('Usage: //jg unkeep <item name>'); return end
        local new_list = {}
        local removed = false
        for _, v in pairs(settings.always_keep or {}) do
            if type(v) == 'string' and v ~= '' then
                if v:lower() == nm then
                    removed = true
                else
                    new_list[#new_list + 1] = v
                end
            end
        end
        settings.always_keep = new_list
        settings:save()
        log_msg(removed and ('Removed from always_keep: ' .. nm) or ('Not found in always_keep: ' .. nm))
    elseif cmd == 'maxinv' then
        if #args < 2 then
            log_msg('inv_wardrobe_threshold: ' .. tostring(tonumber(settings.inv_wardrobe_threshold) or 60))
        else
            local n = tonumber(args[2])
            if not n or n < 10 or n > 79 then
                log_err('Usage: //jg maxinv <10-79> (default 60)')
                return
            end
            settings.inv_wardrobe_threshold = math.floor(n)
            settings:save()
            log_ok(('Set inv_wardrobe_threshold to %d.'):format(settings.inv_wardrobe_threshold))
        end
    elseif cmd == 'file' then
        local job = (args[2] or ''):upper()
        local fname = args[3]
        if job == '' or not fname then
            log_err('Usage: //jg file <JOB> <filename.lua>')
            return
        end
        settings.job_files = settings.job_files or {}
        settings.job_files[job] = fname
        settings:save()
        log_ok(('Mapped %s -> %s'):format(job, fname))
    elseif cmd == '' then
        local jobs = parse_job_list(args, 1)
        if #jobs == 0 then log_err('Could not detect current job.'); return end
        start_job(jobs, 'both')
    else
        local jobs = parse_job_list(args, 1)
        if #jobs == 0 then log_err('Could not determine job.'); return end
        start_job(jobs, 'both')
    end
end

windower.register_event('addon command', function(...)
    local args = { ... }
    local ok, err = xpcall(function() handle_command(unpack(args)) end, debug.traceback)
    if not ok then
        log_err('Command error: ' .. tostring(err))
    end
end)
