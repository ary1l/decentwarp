--[[
    DecentWarp /sw engine: Ashita v4 port of superwarp's (AkadenTK) warp flow.
    Runs superwarp's map files (sw/map/*.lua) in a sandbox with a Windower compat layer.
    Limbus / Odyssey / Sortie stay on DecentWarp's own /lb /od /so code.
]]

local compat = require('sw.compat');
local T, S   = compat.T, compat.S;

local sw = {};

----------------------------------------------------------------------------------------------------
-- Settings (superwarp defaults; edit here)
----------------------------------------------------------------------------------------------------
local settings = {
    debug                        = false,
    max_retries                  = 6,      -- retries for finding/poking NPCs and menu timeouts
    retry_delay                  = 2,      -- seconds between retries
    simulated_response_time      = 0,      -- per-menu-step delay (seconds)
    simulated_response_variation = 0,      -- +/- random variation on the above
    default_packet_wait_timeout  = 3,      -- seconds to wait for a server response per step
    enable_same_zone_teleport    = true,   -- same-zone warps use the in-zone move like the client does
    use_tabs_at_survival_guides  = false,  -- pay with tabs instead of gil at survival guides
    hp_legacy_defaults           = true,   -- homepoint default sub-zone selection (superwarp default)
    sortie_reverse_order         = false,
    search_range                 = 6.0,    -- yalms; superwarp uses 6
};
sw.settings = settings;

local host = { log = print, warn = print, stagger = function() return 0; end };

local function log(msg) host.log(msg); end
local function dbg(msg) if (settings.debug) then host.log('debug: ' .. tostring(msg)); end end

----------------------------------------------------------------------------------------------------
-- Map loading (sandboxed so the Windower-style globals never touch Ashita's)
----------------------------------------------------------------------------------------------------
local base = debug.getinfo(1, 'S').source:match('^@(.*[\\/])') or '';
local env = setmetatable({
    T = T, S = S, L = compat.L,
    packets = compat.packets, windower = compat.windower,
    has_bit = compat.has_bit, wiggle_value = compat.wiggle_value, sw_bits = compat.sw_bits,
    log = log, debug = dbg,
}, { __index = _G });

local MAP_FILES = {
    'homepoints', 'waypoints', 'survivalguides', 'escha', 'unity', 'abyssea', 'protowaypoints',
    'portals', 'voidwatch', 'spd', 'campaign', 'incursion', 'walkofechoes', 'garden', 'dynamis', 'tomes',
};
local maps = {};
for _, name in ipairs(MAP_FILES) do
    local chunk, err = loadfile(base .. 'map/' .. name .. '.lua');
    if (chunk == nil) then
        print('[DecentWarp] failed to load map ' .. name .. ': ' .. tostring(err));
    else
        setfenv(chunk, env);
        local ok, m = pcall(chunk);
        if (ok and type(m) == 'table') then
            maps[name] = m;
        else
            print('[DecentWarp] map ' .. name .. ' errored: ' .. tostring(m));
        end
    end
end
-- maps.lua: tag sub-destinations with their key
for _, map in pairs(maps) do
    for _, zone_data in pairs(map.warpdata or {}) do
        if (type(zone_data) == 'table' and not zone_data.index) then
            for key, npc in pairs(zone_data) do
                if (type(npc) == 'table') then npc.key = key; end
            end
        end
    end
end
sw.maps = maps;

-- User aliases (../aliases.lua): { [short name] = { [alias] = { zone, sub } } } -> keyed by map key.
local aliases = {};
do
    local chunk = loadfile(base .. '../aliases.lua');
    local ok, t = false, nil;
    if (chunk) then ok, t = pcall(chunk); end
    if (ok and type(t) == 'table') then
        for sys, list in pairs(t) do
            local mkey;
            for k, m in pairs(maps) do
                local sn = m.short_name;
                if (k == sys or sn == sys) then mkey = k; end
                if (type(sn) == 'table') then
                    for _, a in ipairs(sn) do if (a == sys) then mkey = k; end end
                end
            end
            if (mkey and type(list) == 'table') then
                aliases[mkey] = aliases[mkey] or {};
                for a, dest in pairs(list) do
                    aliases[mkey][tostring(a):lower():gsub('%s', '')] = dest;
                end
            elseif (mkey == nil) then
                print('[DecentWarp] aliases.lua: unknown system "' .. tostring(sys) .. '"');
            end
        end
    elseif (chunk) then
        print('[DecentWarp] aliases.lua failed to load: ' .. tostring(t));
    end
end

local fmatch;
do
    local chunk = assert(loadfile(base .. 'fuzzyfind.lua'));
    local fenv = setmetatable({}, { __index = _G });
    setfenv(chunk, fenv);
    chunk();
    fmatch = fenv.fmatch;
end

local sub_zone_aliases = {
    ['e'] = 'Entrance', ['ah'] = 'Auction House', ['auction'] = 'Auction House',
    ['mh'] = 'Mog House', ['mog'] = 'Mog House', ['house'] = 'Mog House',
    ['fs'] = 'Frontier Station', ['ed'] = 'Enigmatic Device',
};

----------------------------------------------------------------------------------------------------
-- Game state helpers
----------------------------------------------------------------------------------------------------
local function party() return AshitaCore:GetMemoryManager():GetParty(); end
local function my_zone() return party():GetMemberZone(0); end
local function my_index() return party():GetMemberTargetIndex(0); end
local function my_id() return party():GetMemberServerId(0); end
local function zone_name(z)
    local ok, n = pcall(function() return AshitaCore:GetResourceManager():GetString('zones.names', z); end);
    return ok and n or nil;
end

-- One pass over the entity list per command (the nearest-NPC search used to rescan all ~2300
-- entities once per system/interaction). Only names/indexes are cached (positions are read live),
-- and only for 0.25s, so a command reuses it but the next command rescans.
local snap, snap_t;
local function entity_snapshot()
    local now = os.clock();
    if (snap and snap_t and now >= snap_t and (now - snap_t) < 0.25) then return snap; end
    local ent = AshitaCore:GetMemoryManager():GetEntity();
    snap = {};
    for i = 0, ent:GetEntityMapSize() - 1 do
        local sid = ent:GetServerId(i);
        -- superwarp only uses valid_target NPCs. Ashita equivalent (Thorny: Bellhop, LuAshitacast):
        -- entity exists and render flag 0x200 is set. Skips stale/unrendered entries (left-over HPs).
        if (sid ~= nil and sid ~= 0 and ent:GetRawEntity(i) ~= nil and bit.band(ent:GetRenderFlags0(i), 0x200) ~= 0) then
            local name = ent:GetName(i);
            if (name ~= nil and name ~= '') then snap[#snap + 1] = { i, name }; end
        end
    end
    snap_t = now;
    return snap;
end

-- Replaces each map's zone_npc_list (Windower get_mob_list): scan loaded entities whose name starts
-- with one of the map's NPC names. key = trailing number of the name (homepoint/SG style); waypoints
-- number by zone-wide index order in superwarp, which loaded entities can't reproduce, so no key.
local function zone_npc_list(map_name, type_)
    local map = maps[map_name];
    local names = {};
    for k, v in pairs(map.npc_names[type_] or {}) do
        names[#names + 1] = (v == true) and k or v;
    end
    local out = {};
    for _, e in ipairs(entity_snapshot()) do
        local i, name = e[1], e[2];
        for _, needle in ipairs(names) do
            if (name:sub(1, #needle) == needle) then
                local num = name:match('%d+$');
                out[i] = { name = name, key = (map_name ~= 'waypoints' and map_name ~= 'garden' and num) and tostring(num) or nil };
                break;
            end
        end
    end
    return out;
end

-- Nearest listed NPC within 50 yalms. Returns npc{id,index,name}, squared distance, key.
local function find_npc(needles)
    local ent  = AshitaCore:GetMemoryManager():GetEntity();
    local pidx = my_index();
    if (pidx == nil or pidx == 0) then return nil; end
    local px, py, pz = ent:GetLocalPositionX(pidx), ent:GetLocalPositionY(pidx), ent:GetLocalPositionZ(pidx);
    local best, bestd, bestkey;
    for index, data in pairs(needles) do
        local dx = ent:GetLocalPositionX(index) - px;
        local dy = ent:GetLocalPositionY(index) - py;
        local dz = ent:GetLocalPositionZ(index) - pz;
        local d  = dx * dx + dy * dy + dz * dz;
        if (d < 2500 and (bestd == nil or d < bestd)) then
            best    = { id = ent:GetServerId(index), index = index, name = data.name };
            bestd, bestkey = d, data.key;
        end
    end
    return best, bestd, bestkey;
end

----------------------------------------------------------------------------------------------------
-- Event release (Ivaar's, as in superwarp) + reset
----------------------------------------------------------------------------------------------------
local function general_release()
    local pm = AshitaCore:GetPacketManager();
    pm:AddIncomingPacket(0x052, { 0x52, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 });
    pm:AddIncomingPacket(0x052, { 0x52, 0x04, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00 });
end
local function release(menu)
    local pm = AshitaCore:GetPacketManager();
    pm:AddIncomingPacket(0x052, { 0x52, 0x04, 0x00, 0x00, 0x02, bit.band(menu, 0xFF), bit.band(bit.rshift(menu, 8), 0xFF), 0x00 });
    pm:AddIncomingPacket(0x052, { 0x52, 0x04, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00 });
end

local st = {
    activity   = nil,  -- current_activity
    loop_count = 0,
    ident      = 0,    -- warp_ident
    interrupted = false,
    fast_retry = false,
    cur_warp = nil, cur_args = nil, cur_sub = nil,
    last_npc = nil, last_npc_index = nil, last_menu = nil,
};

-- Schedule a retry that is dropped if /sw reset runs in between.
local function later(delay, fn)
    local gen = st.cancel_gen or 0;
    ashita.tasks.once(delay, function() if ((st.cancel_gen or 0) == gen) then fn(); end end);
end

local function reset(quiet)
    if (st.last_npc ~= nil and st.last_menu ~= nil) then
        general_release();
        release(st.last_menu);
        local p = compat.packets.new('outgoing', 0x05B);
        p['Target'] = st.last_npc;
        p['Option Index'] = 0;
        p['_unknown1'] = 16384;
        p['Target Index'] = st.last_npc_index;
        p['Automated Message'] = false;
        p['_unknown2'] = 0;
        p['Zone'] = my_zone();
        p['Menu ID'] = st.last_menu;
        compat.packets.inject(p);
    else
        general_release();
    end
    if (st.activity) then st.activity.canceled = true; end
    st.activity, st.last_npc, st.last_npc_index, st.last_menu = nil, nil, nil, nil;
    if (not quiet) then
        st.loop_count = 0;
        st.cancel_gen = (st.cancel_gen or 0) + 1;  -- drop pending NPC-search retries
        log('No warp scheduled.');
    end
end
sw.reset = reset;

function sw.active() return st.activity ~= nil; end

----------------------------------------------------------------------------------------------------
-- Warp resolution (superwarp resolve_warp, minus favorites/shortcuts config)
----------------------------------------------------------------------------------------------------
local function get_keys(t)
    local keys = {};
    for k in pairs(t) do keys[#keys + 1] = k; end
    return keys;
end
local function resolve_alias(raw)
    if (raw == nil or type(raw) == 'number') then return raw; end
    return sub_zone_aliases[raw:lower()] or raw;
end
local function resolve_shortcuts(t, sel)
    if (sel == nil or sel.shortcut == nil) then return sel; end
    return resolve_shortcuts(t, t[sel.shortcut]);
end

local function resolve_waypoint_subzone(map_name, term)
    local bz, bsz, bs, bm;
    for zn, zm in pairs(maps[map_name].warpdata) do
        if (type(zm) == 'table' and not (zm.index or zm.shortcut)) then
            local sn, ss = fmatch(term, get_keys(zm));
            if (sn and ss) then
                local szm = resolve_shortcuts(zm, zm[sn]);
                if (szm and szm.index and (not bs or ss > bs)) then
                    bz, bsz, bs, bm = zn, sn, ss, szm;
                end
            end
        end
    end
    return bz, bsz, bm, bs;
end

-- Exact (case-insensitive) waypoint name lookup across all zones. Returns zone, key of the single
-- zone that has it; nil if none; nil, nil, list if more than one zone has it.
local function find_named_waypoint(here, sub)
    local s = tostring(sub):lower();
    local hits = {};
    for zn, zm in pairs(maps.waypoints.warpdata) do
        if (type(zm) == 'table' and not (zm.index or zm.shortcut)) then
            for k in pairs(zm) do
                if (tostring(k):lower() == s) then
                    if (zn == here) then return zn, k; end  -- current zone has it: keep it local
                    hits[#hits + 1] = { zn, k };
                end
            end
        end
    end
    if (#hits == 1) then return hits[1][1], hits[1][2]; end
    if (#hits > 1) then
        local names = {};
        for _, h in ipairs(hits) do names[#names + 1] = h[1]; end
        table.sort(names);
        return nil, nil, names;
    end
    return nil;
end

local function resolve_warp(map_name, zone, sub_zone)
    local cname, cval = fmatch(zone, get_keys(maps[map_name].warpdata));
    if (cname and cval >= 3 and cval >= #zone) then
        local zm = maps[map_name].warpdata[cname];
        if (type(zm) == 'table' and not (zm.index or zm.shortcut)) then
            if (sub_zone ~= nil) then
                local sname = fmatch(tostring(sub_zone), get_keys(zm));
                local szm = resolve_shortcuts(zm, zm[sname]);
                if (szm and szm.index) then
                    return szm, cname .. ' - ' .. sname;
                elseif (szm) then
                    log('Found closest sub-zone, but index is not specified.');
                else
                    log('Found zone (' .. cname .. '), but not sub zone: "' .. tostring(sub_zone) .. '"');
                end
                return nil;
            end
            -- README: "the first homepoint will be chosen (from the mapping)". pairs() order is
            -- arbitrary, so pick '1' if present, else the lowest-sorted key that resolves.
            if (zm['1'] ~= nil) then
                local szm = resolve_shortcuts(zm, zm['1']);
                if (szm) then return szm, cname .. ' - 1'; end
            end
            local keys = get_keys(zm);
            table.sort(keys, function(x, y) return tostring(x) < tostring(y); end);
            for _, sz in ipairs(keys) do
                local szm = resolve_shortcuts(zm, zm[sz]);
                if (szm and szm.index) then return szm, cname .. ' - ' .. sz; end
            end
        else
            return zm, cname;
        end
    elseif (map_name == 'waypoints') then
        local term = zone and zone:match('([^%s]+)$') or zone;
        local gz, gsz, gm, gs = resolve_waypoint_subzone(map_name, term);
        if (gm and gs and gs >= 3 and gs >= #term) then
            return gm, gz .. ' - ' .. gsz;
        end
        log('Search returned no matches in ' .. (maps[map_name].long_name or map_name) .. ': ' .. tostring(zone) .. (st.smart_npc and (' (nearest warp NPC: ' .. st.smart_npc .. ')') or ''));
    else
        log('Search returned no matches in ' .. (maps[map_name].long_name or map_name) .. ': ' .. tostring(zone) .. (st.smart_npc and (' (nearest warp NPC: ' .. st.smart_npc .. ')') or ''));
    end
    return nil;
end

----------------------------------------------------------------------------------------------------
-- Action queue (superwarp perform_next_action)
----------------------------------------------------------------------------------------------------
local handle_warp;
local perform_next_action;

local function finish_activity()
    st.loop_count = 0;
    st.activity = nil;
end

local function retry_warp(delay, loop)
    local w, a, sc = st.cur_warp, st.cur_args, st.cur_sub;
    if (w == nil or a == nil) then return; end
    later(delay, function() handle_warp(w, a:copy(), false, loop, sc); end);
end

perform_next_action = function()
    local ca = st.activity;
    if (not (ca and ca.running and ca.action_queue and ca.action_index > 0) or ca.canceled) then return; end
    local action = ca.action_queue[ca.action_index];

    if (action == nil) then
        dbg('all actions complete');
        finish_activity();
        return;
    end

    if (not st.fast_retry and action.wait_packet) then
        dbg(('waiting for 0x%03X for action %d %s'):format(action.wait_packet, ca.action_index, action.description or ''));
        local i, p, wi = ca.action_index, action.wait_packet, st.ident;
        ashita.tasks.once(action.timeout or settings.default_packet_wait_timeout, function()
            local a = ca.action_queue[i];
            if (a and ca.action_index == i and wi == st.ident and a.wait_packet == p and not ca.canceled) then
                dbg(('timed out waiting for 0x%03X for action %d'):format(p, i));
                reset(true);
                if (st.loop_count > 0) then
                    log('Timed out waiting for response from the menu. Retrying...');
                    retry_warp(settings.retry_delay, st.loop_count - 0.2);
                else
                    log('Timed out waiting for response from the menu.');
                end
            end
        end);
        return;
    end

    if (not st.fast_retry and action.delay and action.delay > 0) then
        local d = action.delay;
        action.delay = nil;
        ashita.tasks.once(d, perform_next_action);
        return;
    end

    if (action.packet) then
        dbg(('injecting packet %d %s'):format(ca.action_index, action.description or ''));
        compat.packets.inject(action.packet);
        ca.action_index = ca.action_index + 1;
        if (action.message) then log(action.message); end
        return perform_next_action();
    end

    if (action.fn ~= nil) then
        local cont = action.fn(action.incoming_packet);
        ca.action_index = ca.action_index + 1;
        if (action.message) then log(action.message); end
        if (cont) then return perform_next_action(); end
        reset(true);
        if (st.loop_count > 0) then
            log('Teleport aborted. Retrying...');
            retry_warp(settings.retry_delay, st.loop_count - 1);
        end
        return;
    end

    -- empty action: skip
    ca.action_index = ca.action_index + 1;
    return perform_next_action();
end

----------------------------------------------------------------------------------------------------
-- Poke (superwarp poke_npc: first wait 1.5s, then re-poke every 1.75s while retries remain)
----------------------------------------------------------------------------------------------------
local function inject_poke(id, index)
    compat.packets.inject({ __id = 0x01A, ['Target'] = id, ['Target Index'] = index, ['Category'] = 0, ['Param'] = 0, ['_unknown1'] = 0 });
end

local function poke_npc(ca, id, index)
    ca.poked_npc_id, ca.poked_npc_index = id, index;
    local first_retry = true;
    local function step(first)
        if (st.activity ~= ca or ca.caught_poke or ca.canceled) then return; end
        if (not first) then
            if (st.loop_count > 0) then
                st.loop_count = st.loop_count - 1;
                if (not first_retry) then log('Timed out waiting for response from the poke. Retrying...'); end
                first_retry = false;
            else
                log('Timed out waiting for response from the poke.');
                st.activity = nil;
                return;
            end
        end
        dbg('poke npc: ' .. tostring(id) .. ' ' .. tostring(index));
        inject_poke(id, index);
        ashita.tasks.once(first and 1.5 or 1.75, function() step(false); end);
    end
    step(true);
end

----------------------------------------------------------------------------------------------------
-- do_warp / do_sub_cmd / do_find_missing
----------------------------------------------------------------------------------------------------
local function range_sq() return settings.search_range * settings.search_range; end


local function locate(map_name, kind, retry_fn)
    local map = maps[map_name];
    local npc, dist, key = find_npc(zone_npc_list(map_name, kind));
    if (not npc) then
        if (st.loop_count > 0) then
            log('No ' .. map.npc_plural .. ' found! Retrying...');
            st.loop_count = st.loop_count - 1;
            later(settings.retry_delay, retry_fn);
        else
            log('No ' .. map.npc_plural .. ' found!');
        end
        return nil;
    end
    if (dist > range_sq()) then
        if (st.loop_count > 0) then
            log(npc.name .. ' found, but too far! Retrying...');
            st.loop_count = st.loop_count - 1;
            later(settings.retry_delay, retry_fn);
        else
            log(npc.name .. ' found, but too far!');
        end
        return nil;
    end
    return npc, dist, key;
end

local function do_warp(map_name, zone, sub_zone)
    local ws, display = resolve_warp(map_name, zone, sub_zone);
    if (not (ws and ws.index)) then
        st.loop_count = 0;
        return;
    end
    local npc, _, npc_key = locate(map_name, 'warp', function() do_warp(map_name, zone, sub_zone); end);
    if (not npc) then return; end
    ws.npc = ws.npc or npc.index;  -- superwarp: warp_settings.npc = npc and npc.index or warp_settings.npc
    if (npc_key and (ws.key == npc_key or (npc_key == '1' and not ws.key and ws.npc == npc.index)) and ws.zone == my_zone()) then
        log('You are already at ' .. display .. '! Teleport canceled.');
        st.loop_count = 0;
        return;
    end
    local ca = { type = map_name, npc = npc, activity_settings = ws, zone = zone, sub_zone = sub_zone, warp_ident = st.ident };
    st.activity = ca;
    log('Warping via ' .. npc.name .. ' to ' .. display .. '.');
    poke_npc(ca, npc.id, npc.index);
end

local function do_sub_cmd(map_name, sub_cmd, args)
    local npc = locate(map_name, sub_cmd, function() do_sub_cmd(map_name, sub_cmd, args); end);
    if (not npc) then return; end
    local ca = { type = map_name, sub_cmd = sub_cmd, args = args, npc = npc, warp_ident = st.ident };
    st.cur_sub = sub_cmd;
    st.activity = ca;
    poke_npc(ca, npc.id, npc.index);
end

local function do_find_missing(map_name, args)
    local npc = locate(map_name, 'warp', function() do_find_missing(map_name, args); end);
    if (not npc) then return; end
    local ca = { type = map_name, find_missing = true, missing_max = tonumber(args[1]) or 999999, args = args, npc = npc, warp_ident = st.ident };
    st.activity = ca;
    poke_npc(ca, npc.id, npc.index);
end

local function report_missing(map, missing, err, ca)
    if (err) then
        log('Error: ' .. err);
    elseif (missing ~= nil) then
        if (#missing > 0) then
            log('You are missing these ' .. map.long_name .. ' destinations: ');
            for i = 1, math.min(#missing, ca.missing_max) do log(missing[i] or 'nil'); end
            if (#missing > ca.missing_max) then log('..and ' .. (#missing - ca.missing_max) .. ' more...'); end
        else
            log('You are not missing any destinations.');
        end
        return true;
    end
    return false;
end

----------------------------------------------------------------------------------------------------
-- Command entry (superwarp handle_warp)
----------------------------------------------------------------------------------------------------
local function map_by_short(name)
    name = name:lower();
    for key, map in pairs(maps) do
        local sn = map.short_name;
        if (type(sn) == 'string' and sn:lower() == name) then return key, map; end
        if (type(sn) == 'table') then
            for _, a in ipairs(sn) do if (a:lower() == name) then return key, map; end end
        end
    end
    return nil;
end
sw.map_by_short = map_by_short;

handle_warp = function(warp, args, fast_retry, retries_remaining, current_sub_cmd)
    warp = warp:lower();
    st.loop_count  = retries_remaining or settings.max_retries;
    st.fast_retry  = fast_retry;
    st.interrupted = false;
    if (#args == 0) then args:append(''); end
    if (args[1]:lower() == 'warp' or args[1]:lower() == 'w') then
        args:remove(1);
        if (#args == 0) then args:append(''); end
    end
    st.ident = st.ident + 1;

    local key, map = map_by_short(warp);
    if (key == nil) then
        host.warn('Unknown warp system: ' .. warp .. '. /sw help');
        return;
    end
    if (key == 'garden') then current_sub_cmd = 'zone'; end  -- Mog House exit (0x05E) not ported

    if (args[1]:lower() == 'missing') then
        args:remove(1);
        do_find_missing(key, args);
        return;
    end

    st.cur_warp = warp;
    st.cur_args = args:copy();
    st.cur_sub  = current_sub_cmd;

    local sub_cmd;
    if (map.sub_commands) then
        for sc in pairs(map.sub_commands) do
            if (sc:lower() == args[1]:lower()) then sub_cmd = sc; end
        end
    end
    if (current_sub_cmd) then
        do_sub_cmd(key, current_sub_cmd, args);
        return;
    end
    if (sub_cmd) then
        args:remove(1);
        do_sub_cmd(key, sub_cmd, args);
        return;
    end

    local alias = aliases[key] and aliases[key][args:concat(''):lower():gsub('%s', '')];
    if (type(alias) == 'table' and alias[1]) then
        dbg('alias -> ' .. alias[1] .. ' / ' .. tostring(alias[2]));
        do_warp(key, alias[1], alias[2]);
        return;
    end

    -- "norg2" -> "norg 2": only when the number is a valid destination for this system and the text
    -- as typed doesn't already match a zone (so names with digits, e.g. Riverne #B01, are untouched).
    do
        local word, num = (args:last() or ''):match('^(.-%a)(%d+)$');
        if (word and map.sub_zone_targets and map.sub_zone_targets:contains(num) and map.warpdata) then
            local whole = args:concat(' ');
            local cname, cval = fmatch(whole, get_keys(map.warpdata));
            if (not (cname and cval >= 3 and cval >= #whole)) then
                args[#args] = word;
                args:append(num);
            end
        end
    end

    local sub_zone_target;
    if (map.sub_zone_targets) then
        local cand = resolve_alias(args:last() or '');
        if (map.sub_zone_targets:contains(cand:lower())) then
            sub_zone_target = cand;
            args:remove(#args);
        end
    end
    local zone = my_zone();
    local zone_target = args:concat(' ');
    local zone_typed = (zone_target ~= '');
    if (zone_target == '') then zone_target = zone_name(zone) or ''; end
    -- "/sw wharf" (no zone typed): superwarp fuzzy-matches the name against the CURRENT zone, so from
    -- Kamihr Drifts it picked Kamihr's Frontier Station. If this zone has no waypoint by that exact name,
    -- use the one zone that does (Wharf -> Eastern Adoulin #4). Numbers stay local.
    if (key == 'waypoints' and not zone_typed and sub_zone_target and not tonumber(sub_zone_target)) then
        local gz, gk, many = find_named_waypoint(zone_target, sub_zone_target);
        if (gz) then
            zone_target, sub_zone_target = gz, gk;
        elseif (many) then
            log('"' .. sub_zone_target .. '" is in ' .. table.concat(many, ' and ') .. '. Add the zone, e.g. /sw wp ' .. many[1] .. ' ' .. sub_zone_target);
            st.loop_count = 0;
            return;
        end
    end
    if (map.auto_select_zone and map.auto_select_zone(zone)) then zone_target = map.auto_select_zone(zone); end
    local specified = { zone = zone_target, subzone = sub_zone_target, legacy = settings.hp_legacy_defaults, order = settings.sortie_reverse_order };
    if (map.auto_select_sub_zone and map.auto_select_sub_zone(zone, specified)) then
        sub_zone_target = map.auto_select_sub_zone(zone, specified);
    end
    do_warp(key, zone_target, sub_zone_target);
end

-- Entry from the /sw command. args = list of strings after the system name.
function sw.command(system, args)
    st.smart_npc = nil;
    local list = T{};
    for _, a in ipairs(args) do list:append(a); end
    local ok, err = pcall(handle_warp, system, list);
    if (not ok) then
        host.warn('sw error: ' .. tostring(err));
        st.activity = nil;
    end
end

-- Smart command (superwarp magic_map + smart_command): "/sw <zone>" or bare "/sw".
-- Finds the nearest warp NPC of any system and uses that system. Limbus/Sortie/Odyssey branches
-- are omitted (those stay on /lb /so /od).
local function magic_map()
    local zone = my_zone();
    local best = {};
    for map_name, map in pairs(maps) do
        if (map.npc_names and (not map.all_warp_zones or map.all_warp_zones:contains(zone))) then
            for interaction in pairs(map.npc_names) do
                local npc, d = find_npc(zone_npc_list(map_name, interaction));
                if (npc and (best.distance == nil or d < best.distance)) then
                    best = { map_name = map_name, interaction = interaction, distance = d, npc = npc };
                end
                if (best.distance and best.distance < 36) then return best; end
            end
        end
    end
    return best;
end

local function smart_command(best, short_name)
    local zone = my_zone();
    local ab, es = maps.abyssea, maps.escha;
    if (best.interaction == 'enter') then
        if ((ab and ab.abyssea_zones and ab.abyssea_zones:contains(zone)) or (es and es.escha_zones and es.escha_zones:contains(zone))) then
            best.interaction = 'exit';
        end
    elseif (best.interaction == 'exit') then
        if (best.npc.name:find('Maw', 1, true)) then
            if (ab and ab.entry_zones and ab.entry_zones:contains(zone)) then best.interaction = 'enter'; end
        elseif (best.map_name == 'escha') then
            if (es.escha_zones and not es.escha_zones:contains(zone)) then best.interaction = 'enter'; end
        end
    elseif (best.map_name == 'portals') then
        best.interaction = (zone == 50) and 'assault' or 'return';
    elseif (best.map_name == 'walkofechoes' and best.interaction == 'zone' and best.npc.name:find('#', 1, true)) then
        best.interaction = 'enter';
    elseif (best.map_name == 'campaign' and best.interaction == 'port') then
        if (ab and ab.target_ids:contains(best.npc.id)) then
            short_name = 'ab';
            best.interaction = 'enter';
        end
    end
    return best.interaction, short_name;
end

local function the_superwarp(args, retries)
    local loop = retries or settings.max_retries;
    local result = magic_map();
    if (not result.map_name) then
        if (loop > 0) then
            log('Searching for warp NPCs...');
            later(3, function() the_superwarp(args, loop - 1); end);
        else
            log('No warp NPCs nearby.');
        end
        return;
    end
    if (result.map_name == 'campaign' and result.interaction == 'port' and maps.abyssea.target_ids:contains(result.npc.id)) then
        result.map_name, result.interaction = 'abyssea', 'enter';
    end
    local map = maps[result.map_name];
    local short_name = (type(map.short_name) == 'table') and map.short_name[1] or map.short_name;
    st.smart_npc = result.npc.name .. ' #' .. tostring(result.npc.index) .. ', ' .. ('%.1f'):format(math.sqrt(result.distance)) .. 'y';
    local list = T{};
    for _, a in ipairs(args) do list:append(a); end
    if (#list == 0) then
        local cmd;
        cmd, short_name = smart_command(result, short_name);
        if (cmd ~= 'warp' and short_name ~= 'hp') then list:append(cmd); end
    else
        dbg('Using ' .. result.npc.name .. ' for ' .. result.map_name .. '.');
    end
    handle_warp(short_name, list);
end

function sw.smart(args)
    local ok, err = pcall(the_superwarp, args);
    if (not ok) then
        host.warn('sw error: ' .. tostring(err));
        st.activity = nil;
    end
end

function sw.help()
    local seen = {};
    for _, name in ipairs(MAP_FILES) do
        local m = maps[name];
        if (m and m.help_text and not seen[m]) then
            seen[m] = true;
            for line in m.help_text:gmatch('[^\n]+') do
                if (not line:match('^%-%-%-')) then log(line); end
            end
        end
    end
end

----------------------------------------------------------------------------------------------------
-- Incoming packets (superwarp 'incoming chunk')
----------------------------------------------------------------------------------------------------
local function on_packet_in(e)
    local id, data = e.id, e.data_modified;
    local ca = st.activity;

    -- per-step wait
    if (ca and ca.action_queue and ca.running) then
        local action = ca.action_queue[ca.action_index];
        if (action and action.wait_packet == id and not st.interrupted) then
            local mtype = (id == 0x052) and bit.band(data:byte(5) or 0, 0x0F) or nil;
            local ok = (id == 0x05C) or (id == 0x052 and mtype ~= 2)
                or (id == 0x05B and compat.parse_in(0x05B, data)['ID'] == my_id());
            if (ok) then
                dbg(('received 0x%03X for action %d'):format(id, ca.action_index));
                action.wait_packet = nil;
                action.incoming_packet = compat.parse_in(id, data);
                perform_next_action();  -- same event, like superwarp (no frame lost per step)
            end
        end
    end

    -- campaign checks arrive on 0x05C
    if (id == 0x05C and ca and ca.type == 'campaign' and not ca.sub_cmd) then
        local env5c = compat.parse_in(0x05C, data);
        local map = maps.campaign;
        if (ca.find_missing) then
            local missing, err = map.missing(map.warpdata, my_zone(), env5c, true);
            report_missing(map, missing, err, ca);
            return;
        end
        local campnpc    = struct.unpack('I', data, 4 + 1);
        local campparam1 = struct.unpack('I', data, 8 + 1);
        if (campnpc ~= 0) then
            local perm = env5c['Menu Parameters']:unpack('I', 1);
            if (bit.band(perm, ca.activity_settings.permission or 0) ~= 0) then
                dbg('Destination is unlocked...');
            else
                log('Destination not unlocked yet...');
                reset(true);
            end
        elseif ((env.allied_notes or 0) < campparam1) then
            log('Insufficient Allied Notes');
            reset(true);
        end
    end

    -- event skip -> retry
    if (id == 0x052 and ca and ca.running and bit.band(data:byte(5) or 0, 0x0F) == 2) then
        if (st.loop_count > 0) then
            log('Detected event-skip. Retrying...');
            st.interrupted = true;
            retry_warp(0.1, st.loop_count - 0.2);
        end
    end

    -- menu capture
    if ((id == 0x034 or id == 0x032) and ca and not ca.running) then
        local p = compat.parse_in(id, data);
        ca.caught_poke = true;
        local zone = my_zone();
        local map  = maps[ca.type];
        st.last_menu, st.last_npc, st.last_npc_index = p['Menu ID'], p['NPC'], p['NPC Index'];

        if (ca.poked_npc_id ~= p['NPC'] or ca.poked_npc_index ~= p['NPC Index']) then
            log('This is not the NPC the warp was meant for. Shutting it down.');
            finish_activity();
            ashita.tasks.once(0.5, function() reset(true); end);
            e.blocked = true;
            return;
        end

        if (ca.find_missing) then
            if (map.missing) then
                local ok, missing, err = pcall(map.missing, map.warpdata, zone, p);
                if (not ok) then err = tostring(missing); missing = nil; end
                if (not report_missing(map, missing, err, ca) and not err and ca.type ~= 'campaign') then
                    log('An unknown error occurred when finding missing destinations.');
                end
            end
            ashita.tasks.once(ca.type == 'campaign' and 1 or 0.1, function() reset(true); end);
            e.blocked = true;
            return;
        end

        local vmsg;
        if (map.validate) then
            local ok, r = pcall(map.validate, p['Menu ID'], zone, ca, p, settings);
            if (ok) then vmsg = r; else vmsg = 'validate error: ' .. tostring(r); end
        end
        if (vmsg ~= nil) then
            log('WARNING: ' .. vmsg .. ' Canceling action.');
            finish_activity();
            reset(true);
            e.blocked = true;
            return;
        end

        ca.action_index = 1;
        local ok, q;
        if (ca.sub_cmd) then
            ok, q = pcall(map.sub_commands[ca.sub_cmd], ca, zone, p, settings);
        else
            ok, q = pcall(map.build_warp_packets, ca, zone, p, settings);
        end
        if (not ok) then
            host.warn('sw error building actions: ' .. tostring(q));
            finish_activity();
            reset(true);
            e.blocked = true;
            return;
        end
        if (type(q) == 'table') then
            ca.action_queue = q;
            ca.running = true;
            e.blocked = true;
            perform_next_action();  -- start right away instead of next frame
        else
            log('No action required.');
            finish_activity();
        end
    end
end

function sw.init(h)
    for k, v in pairs(h or {}) do host[k] = v; end
    ashita.events.register('packet_in', 'dw_sw_packet_in', function(e)
        local ok, err = pcall(on_packet_in, e);
        if (not ok) then host.warn('sw packet error: ' .. tostring(err)); end
    end);
end

function sw.unload()
    if (st.activity) then pcall(reset, true); end
    ashita.events.unregister('packet_in', 'dw_sw_packet_in');
end

return sw;
