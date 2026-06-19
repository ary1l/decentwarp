addon.name    = 'limbuswarp';
addon.author  = 'Aryl (ported from AkadenTK/superwarp)';
addon.version = '1.0';
addon.desc    = 'Limbus (Apollyon/Temenos) NPC warp commands. Per-character; fire across boxes via Multisend.';

require('common');
local chat = require('chat');

----------------------------------------------------------------------------------------------------
-- Tunables
----------------------------------------------------------------------------------------------------
local SEARCH_RANGE     = 6.0;   -- yalms; vortices are clustered, so keep this tight
local POKE_TIMEOUT     = 3.0;   -- seconds to wait for the NPC menu after poking
local POKE_POLL        = 0.1;   -- poll interval while awaiting the menu
local D_AFTER_UPDATE   = 0.10;  -- delay after the 0x016 update request
local D_AFTER_OPTIONS  = 0.20;  -- delay after the 0x05B "view options" packet
local D_AFTER_MOVE     = 0.40;  -- delay after the 0x05C in-zone move request
local D_ENTER_GAP      = 0.30;  -- delay between the two 0x05B packets for enter/exit

----------------------------------------------------------------------------------------------------
-- Zone constants
----------------------------------------------------------------------------------------------------
local ZONE_TEMENOS  = 37;
local ZONE_APOLLYON = 38;

----------------------------------------------------------------------------------------------------
-- NPC name sets per action
----------------------------------------------------------------------------------------------------
local NPC_WARP  = T{ ['Swirling Vortex'] = true, ['Matter Diffusion Module'] = true };
local NPC_ENTER = T{ ['Swirling Vortex'] = true };
local NPC_EXIT  = T{ ['Radiant Aureole'] = true };

----------------------------------------------------------------------------------------------------
-- Destination data (parsed verbatim from superwarp/map/limbus.lua)
--   menu = the menu id that NPC's vortex opens; x/z/y/h = arrival pos + heading;
--   opt  = menu option index (superwarp 'unknown1'); u2 = superwarp 'unknown2' (always 1)
----------------------------------------------------------------------------------------------------
local DEST = {
    apollyon = {
        E1   = { menu=102, x=-608, z=0, y=-600, h=126, opt=1, u2=1, name='Entrance 1' },
        E2   = { menu=103, x=608, z=0, y=-600, h=0, opt=1, u2=1, name='Entrance 2' },
        NW1  = { menu=104, x=-440.00003051758, z=0, y=-88.000007629395, h=191, opt=11, u2=1, name='Northwest 1' },
        NW2  = { menu=105, x=-534, z=0, y=171.00001525879, h=159, opt=12, u2=1, name='Northwest 2' },
        NW3  = { menu=106, x=-294, z=0, y=171.00001525879, h=159, opt=13, u2=1, name='Northwest 3' },
        NW4  = { menu=107, x=-628, z=0, y=497.00003051758, h=223, opt=14, u2=1, name='Northwest 4' },
        NW5  = { menu=108, x=-388, z=0, y=498.00003051758, h=223, opt=15, u2=1, name='Northwest 5' },
        SW1  = { menu=109, x=-468.00003051758, z=0, y=-625, h=223, opt=21, u2=1, name='Southwest 1' },
        SW2  = { menu=110, x=-576, z=0, y=-428.00003051758, h=159, opt=22, u2=1, name='Southwest 2' },
        SW3  = { menu=111, x=-428.00003051758, z=0, y=-385.00003051758, h=223, opt=23, u2=1, name='Southwest 3' },
        SW4  = { menu=112, x=-176.00001525879, z=0, y=-628, h=159, opt=24, u2=1, name='Southwest 4' },
        NE1  = { menu=113, x=440.00003051758, z=0, y=-88.000007629395, h=191, opt=31, u2=1, name='Northeast 1' },
        NE2  = { menu=114, x=534, z=0, y=171.00001525879, h=223, opt=32, u2=1, name='Northeast 2' },
        NE3  = { menu=115, x=294, z=0, y=171.00001525879, h=223, opt=33, u2=1, name='Northeast 3' },
        NE4  = { menu=116, x=628, z=0, y=497.00003051758, h=159, opt=34, u2=1, name='Northeast 4' },
        NE5  = { menu=117, x=388.00003051758, z=0, y=498.00003051758, h=159, opt=35, u2=1, name='Northeast 5' },
        SE1  = { menu=118, x=468.00003051758, z=0, y=-625, h=159, opt=41, u2=1, name='Southeast 1' },
        SE2  = { menu=119, x=576, z=0, y=-428.00003051758, h=223, opt=42, u2=1, name='Southeast 2' },
        SE3  = { menu=120, x=428.00003051758, z=0, y=-385.00003051758, h=159, opt=43, u2=1, name='Southeast 3' },
        SE4  = { menu=121, x=176.00001525879, z=0, y=-628, h=223, opt=44, u2=1, name='Southeast 4' },
        CN   = { menu=123, x=0, z=0, y=196.00001525879, h=63, opt=51, u2=1, name='Apollyon CN' },
    },
    temenos = {
        E    = { menu=1000, x=580, z=0, y=86.000007629395, h=63, opt=1, u2=1, name='Entrance' },
        N1   = { menu=1001, x=380.00003051758, z=71.620002746582, y=376.00003051758, h=191, opt=11, u2=1, name='Northern Tower 1' },
        N2   = { menu=1002, x=180.00001525879, z=-82.380004882812, y=376.00003051758, h=191, opt=12, u2=1, name='Northern Tower 2' },
        N3   = { menu=1003, x=60.000003814697, z=71.620002746582, y=376.00003051758, h=191, opt=13, u2=1, name='Northern Tower 3' },
        N4   = { menu=1004, x=-140, z=-82.380004882812, y=376.00003051758, h=191, opt=14, u2=1, name='Northern Tower 4' },
        N5   = { menu=1005, x=-260, z=77.620002746582, y=376.00003051758, h=191, opt=15, u2=1, name='Northern Tower 5' },
        N6   = { menu=1006, x=-460.00003051758, z=-82.380004882812, y=376.00003051758, h=191, opt=16, u2=1, name='Northern Tower 6' },
        N7   = { menu=1007, x=-580, z=77.620002746582, y=376.00003051758, h=191, opt=17, u2=1, name='Northern Tower 7' },
        W1   = { menu=1008, x=380.00003051758, z=-2.3800001144409, y=96.000007629395, h=191, opt=21, u2=1, name='Western Tower 1' },
        W2   = { menu=1009, x=180.00001525879, z=-162.38000488281, y=96.000007629395, h=191, opt=22, u2=1, name='Western Tower 2' },
        W3   = { menu=1010, x=60.000003814697, z=-2.3800001144409, y=96.000007629395, h=191, opt=23, u2=1, name='Western Tower 3' },
        W4   = { menu=1011, x=-140, z=-162.38000488281, y=96.000007629395, h=191, opt=24, u2=1, name='Western Tower 4' },
        W5   = { menu=1012, x=-260, z=-2.3800001144409, y=96.000007629395, h=191, opt=25, u2=1, name='Western Tower 5' },
        W6   = { menu=1013, x=-460.00003051758, z=-162.38000488281, y=96.000007629395, h=191, opt=26, u2=1, name='Western Tower 6' },
        W7   = { menu=1014, x=-580, z=-2.3800001144409, y=96.000007629395, h=191, opt=27, u2=1, name='Western Tower 7' },
        E1   = { menu=1015, x=380.00003051758, z=71.620002746582, y=-184.00001525879, h=191, opt=31, u2=1, name='Eastern Tower 1' },
        E2   = { menu=1016, x=180.00001525879, z=-82.380004882812, y=-184.00001525879, h=191, opt=32, u2=1, name='Eastern Tower 2' },
        E3   = { menu=1017, x=60.000003814697, z=71.620002746582, y=-184.00001525879, h=191, opt=33, u2=1, name='Eastern Tower 3' },
        E4   = { menu=1018, x=-140, z=-82.380004882812, y=-184.00001525879, h=191, opt=34, u2=1, name='Eastern Tower 4' },
        E5   = { menu=1019, x=-260, z=77.620002746582, y=-184.00001525879, h=191, opt=35, u2=1, name='Eastern Tower 5' },
        E6   = { menu=1020, x=-460.00003051758, z=-82.380004882812, y=-184.00001525879, h=191, opt=36, u2=1, name='Eastern Tower 6' },
        E7   = { menu=1021, x=-580, z=77.620002746582, y=-184.00001525879, h=191, opt=37, u2=1, name='Eastern Tower 7' },
        C1   = { menu=1022, x=580, z=-2.3800001144409, y=-544, h=191, opt=41, u2=1, name='Central Tower 1' },
        C2   = { menu=1023, x=260, z=-162.38000488281, y=-504.00003051758, h=191, opt=42, u2=1, name='Central Tower 2' },
        C3   = { menu=1024, x=20, z=-2.3800001144409, y=-544, h=191, opt=43, u2=1, name='Central Tower 3' },
        C4   = { menu=1025, x=-296, z=-162.38000488281, y=-500.00003051758, h=127, opt=44, u2=1, name='Central Tower 4' },
        CN   = { menu=1026, x=-540, z=-2.3800001144409, y=-584, h=191, opt=51, u2=1, name='Temenos CN' },
    },
};

----------------------------------------------------------------------------------------------------
-- Relative-step maps (current menu id -> destination floor key), parsed from superwarp logic
----------------------------------------------------------------------------------------------------
local PORT = {
    [ZONE_APOLLYON] = {
        [102]='NW1',[103]='NW1',[104]='NW2',[105]='NW3',[106]='NW4',[107]='NW5',[108]='E1',
        [109]='SW2',[110]='SW3',[111]='SW4',[112]='E1',
        [113]='NE2',[114]='NE3',[115]='NE4',[116]='NE5',[117]='E1',
        [118]='SE2',[119]='SE3',[120]='SE4',[121]='E1',[123]='E1',
    },
    [ZONE_TEMENOS] = {
        [1000]='N1',[1001]='N2',[1002]='N3',[1003]='N4',[1004]='N5',[1005]='N6',[1006]='N7',[1007]='E',
        [1008]='W2',[1009]='W3',[1010]='W4',[1011]='W5',[1012]='W6',[1013]='W7',[1014]='E',
        [1015]='E2',[1016]='E3',[1017]='E4',[1018]='E5',[1019]='E6',[1020]='E7',[1021]='E',
        [1022]='C2',[1023]='C3',[1024]='C4',[1025]='E',[1026]='E',
    },
};
local BACK = {
    [ZONE_APOLLYON] = {
        [102]='SE4',[103]='SE4',[104]='E1',[105]='NW1',[106]='NW2',[107]='NW3',[108]='NW4',
        [109]='E1',[110]='SW1',[111]='SW2',[112]='SW3',
        [113]='E1',[114]='NE1',[115]='NE2',[116]='NE3',[117]='NE4',
        [118]='E1',[119]='SE1',[120]='SE2',[121]='SE3',[123]='E1',
    },
    [ZONE_TEMENOS] = {
        [1000]='C4',[1001]='E',[1002]='N1',[1003]='N2',[1004]='N3',[1005]='N4',[1006]='N5',[1007]='N6',
        [1008]='E',[1009]='W1',[1010]='W2',[1011]='W3',[1012]='W4',[1013]='W5',[1014]='W6',
        [1015]='E',[1016]='E1',[1017]='E2',[1018]='E3',[1019]='E4',[1020]='E5',[1021]='E6',
        [1022]='E',[1023]='C1',[1024]='C2',[1025]='C3',[1026]='E',
    },
};

----------------------------------------------------------------------------------------------------
-- State
----------------------------------------------------------------------------------------------------
local state = {
    busy        = false,    -- a warp task is running
    awaiting    = false,    -- waiting for a menu packet after a poke
    poke_id     = nil,      -- server id of the NPC we poked
    menu_id     = nil,      -- live menu id captured from the menu packet
    npc_id      = nil,      -- live NPC server id from the menu packet
    npc_index   = nil,      -- live NPC target index from the menu packet
    block_menu  = false,    -- block the NPC menu packet (floor warps only) so the client UI doesn't fight the injected sequence
};

----------------------------------------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------------------------------------
local function log(msg)
    print(chat.header(addon.name):append(chat.message(msg)));
end
local function warn(msg)
    print(chat.header(addon.name):append(chat.error(msg)));
end

local function zonekey(zone)
    if (zone == ZONE_APOLLYON) then return 'apollyon'; end
    if (zone == ZONE_TEMENOS) then return 'temenos'; end
    return nil;
end

-- Player target index / zone / position via the memory manager
local function player_index()
    return AshitaCore:GetMemoryManager():GetParty():GetMemberTargetIndex(0);
end
local function player_zone()
    return AshitaCore:GetMemoryManager():GetParty():GetMemberZone(0);
end

-- Find the nearest valid NPC whose name is in 'nameset', within SEARCH_RANGE.
-- Returns id, index, name | nil
local function find_npc(nameset)
    local ent  = AshitaCore:GetMemoryManager():GetEntity();
    local pidx = player_index();
    if (pidx == nil or pidx == 0) then return nil; end
    local px = ent:GetLocalPositionX(pidx);
    local py = ent:GetLocalPositionY(pidx);
    local pz = ent:GetLocalPositionZ(pidx);

    local best_id, best_index, best_name, best_d = nil, nil, nil, nil;
    local count = ent:GetEntityMapSize();
    for i = 0, count - 1 do
        local sid = ent:GetServerId(i);
        if (sid ~= nil and sid ~= 0) then
            local name = ent:GetName(i);
            if (name ~= nil and #name > 0) then
                name = name:gsub('%z.*$', '');         -- trim at first null
                if (nameset[name] == true) then
                    local dx = ent:GetLocalPositionX(i) - px;
                    local dy = ent:GetLocalPositionY(i) - py;
                    local dz = ent:GetLocalPositionZ(i) - pz;
                    local d  = math.sqrt(dx*dx + dy*dy + dz*dz);
                    if (d <= SEARCH_RANGE and (best_d == nil or d < best_d)) then
                        best_id, best_index, best_name, best_d = sid, i, name, d;
                    end
                end
            end
        end
    end
    return best_id, best_index, best_name;
end

----------------------------------------------------------------------------------------------------
-- Packet construction
--   Ashita's AddOutgoingPacket takes the FULL packet (4-byte header included) as a byte table.
--   Header word = (id & 0x1FF) | (size_in_dwords << 9); the sync bytes are left 0 for the client.
----------------------------------------------------------------------------------------------------
local function make_packet(id, fmt, ...)
    local payload = struct.pack(fmt, ...);
    while ((4 + #payload) % 4) ~= 0 do payload = payload .. '\0'; end  -- dword align (defensive)
    local dwords  = (4 + #payload) / 4;
    local header  = struct.pack('H', bit.bor(bit.band(id, 0x1FF), bit.lshift(dwords, 9))) .. '\0\0';
    return (header .. payload):totable();
end

local function inject_out(id, fmt, ...)
    AshitaCore:GetPacketManager():AddOutgoingPacket(id, make_packet(id, fmt, ...));
end

-- 0x016 : update / sync request for our own entity
local function p_update_request(pidx)
    inject_out(0x016, 'HH', pidx, 0);
end

-- 0x01A : action packet, Category 0 = interact (the "poke")
local function p_poke(npc_id, npc_index)
    inject_out(0x01A, 'IHHHHfff', npc_id, npc_index, 0, 0, 0, 0, 0, 0);
end

-- 0x05B : event option / dialogue response
local function p_event_option(npc_id, npc_index, zone, menu, opt, automated)
    inject_out(0x05B, 'IHHHBBHH', npc_id, opt, 0, npc_index, automated and 1 or 0, 0, zone, menu);
end

-- 0x05C : same-zone move request (carries the arrival position + heading)
local function p_zone_move(npc_id, npc_index, zone, menu, d)
    inject_out(0x05C, 'fffIIHHHBB', d.x, d.z, d.y, npc_id, d.opt, zone, menu, npc_index, d.u2, d.h);
end

-- Inject synthetic event-end (0x052) packets to release the client when we blocked a menu
-- but then aborted the warp, so the box isn't left locked mid-event.
local function general_release()
    local pm = AshitaCore:GetPacketManager();
    pm:AddIncomingPacket(0x052, { 0x52, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 });
    pm:AddIncomingPacket(0x052, { 0x52, 0x04, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00 });
end

----------------------------------------------------------------------------------------------------
-- Routing / validation (faithful to superwarp's tower gating)
----------------------------------------------------------------------------------------------------
local function tower_of(zone, menu)
    if (zone == ZONE_APOLLYON) then
        if (menu == 102 or menu == 103) then return 'ENT'; end
        if (menu >= 104 and menu <= 108) then return 'NW'; end
        if (menu >= 109 and menu <= 112) then return 'SW'; end
        if (menu >= 113 and menu <= 117) then return 'NE'; end
        if (menu >= 118 and menu <= 121) then return 'SE'; end
        if (menu == 123) then return 'CN'; end
    elseif (zone == ZONE_TEMENOS) then
        if (menu == 1000) then return 'ENT'; end
        if (menu >= 1001 and menu <= 1007) then return 'N'; end
        if (menu >= 1008 and menu <= 1014) then return 'W'; end
        if (menu >= 1015 and menu <= 1021) then return 'E'; end
        if (menu >= 1022 and menu <= 1025) then return 'C'; end
        if (menu == 1026) then return 'CN'; end
    end
    return nil;
end

-- Returns true if a direct warp from cur_menu -> dest_menu is allowed.
local function cross_tower_ok(zone, cur_menu, dest_menu)
    local ct, dt = tower_of(zone, cur_menu), tower_of(zone, dest_menu);
    if (dt == 'ENT') then return true; end   -- can always retreat to the entrance
    if (ct == 'ENT') then return true; end   -- from the entrance you may enter any tower (incl CN)
    return ct == dt;                          -- otherwise only within the same tower
end

----------------------------------------------------------------------------------------------------
-- The warp task
--   plan = { kind = 'direct'|'port'|'back'|'enter'|'exit', key = <floor key for 'direct'>, names = <set> }
----------------------------------------------------------------------------------------------------
local function run_warp(plan)
    state.busy = true;

    ashita.tasks.once(0, function()
        -- 1) Find the NPC.
        local id, index, name = find_npc(plan.names);
        if (id == nil) then
            warn('No usable NPC within range. Stand next to the vortex.');
            state.busy = false;
            return;
        end

        -- 2) Poke and await the menu.
        state.awaiting   = true;
        state.poke_id    = id;
        state.block_menu = (plan.kind == 'direct' or plan.kind == 'port' or plan.kind == 'back');
        state.menu_id, state.npc_id, state.npc_index = nil, nil, nil;

        local waited, repoked = 0, false;
        p_poke(id, index);
        while (state.awaiting and waited < POKE_TIMEOUT) do
            coroutine.sleep(POKE_POLL);
            waited = waited + POKE_POLL;
            if (not repoked and waited >= (POKE_TIMEOUT * 0.5) and state.awaiting) then
                repoked = true;
                p_poke(id, index);
            end
        end

        if (state.awaiting) then
            state.awaiting = false;
            warn('Timed out waiting for the NPC menu. Try again.');
            state.busy = false;
            return;
        end

        local zone = player_zone();
        local nid, nidx, menu = state.npc_id, state.npc_index, state.menu_id;

        -- 3) Enter / exit are simple two-step option confirmations (a real zone change).
        if (plan.kind == 'enter' or plan.kind == 'exit') then
            log((plan.kind == 'enter') and 'Entering Limbus...' or 'Exiting Limbus...');
            p_update_request(player_index());
            coroutine.sleep(D_AFTER_UPDATE);
            p_event_option(nid, nidx, zone, menu, 0, true);
            coroutine.sleep(D_ENTER_GAP);
            p_event_option(nid, nidx, zone, menu, 1, false);
            ashita.tasks.once(2.0, function() state.busy = false; end);
            return;
        end

        -- 4) Floor warps need a resolved destination from the live menu id.
        local zk = zonekey(zone);
        if (zk == nil) then
            warn('Not inside Limbus.');
            general_release();
            state.busy = false;
            return;
        end

        local dest;
        if (plan.kind == 'direct') then
            dest = DEST[zk][plan.key];
            if (dest == nil) then
                warn('Unknown floor for this zone: ' .. tostring(plan.key));
                general_release();
                state.busy = false;
                return;
            end
            if (not cross_tower_ok(zone, menu, dest.menu)) then
                warn('Cannot warp to other towers from here (return to the entrance first).');
                general_release();
                state.busy = false;
                return;
            end
        else -- 'port' / 'back'
            local mapp = (plan.kind == 'port') and PORT[zone] or BACK[zone];
            local key  = mapp and mapp[menu];
            dest = key and DEST[zk][key];
            if (dest == nil) then
                warn('Could not resolve the ' .. plan.kind .. ' destination from menu ' .. tostring(menu) .. '.');
                general_release();
                state.busy = false;
                return;
            end
        end

        if (dest.menu == menu) then
            warn('Already at ' .. dest.name .. '.');
            general_release();
            state.busy = false;
            return;
        end

        -- 5) Send the four-packet same-zone warp.
        log('Warping to ' .. dest.name .. '.');
        p_update_request(player_index());
        coroutine.sleep(D_AFTER_UPDATE);
        p_event_option(nid, nidx, zone, menu, 100, true);
        coroutine.sleep(D_AFTER_OPTIONS);
        p_zone_move(nid, nidx, zone, menu, dest);
        coroutine.sleep(D_AFTER_MOVE);
        p_event_option(nid, nidx, zone, menu, dest.opt, false);
        ashita.tasks.once(2.0, function() state.busy = false; end);
    end);
end

----------------------------------------------------------------------------------------------------
-- Command parsing
----------------------------------------------------------------------------------------------------
local function show_help()
    log('Limbus warp commands (/lb or /limbus):');
    log('  enter           - zone into Limbus (stand at the entrance Swirling Vortex)');
    log('  exit            - leave Apollyon (stand at the Radiant Aureole)');
    log('  port            - advance one floor (or to the entrance off a tower)');
    log('  back            - retreat one floor');
    log('  <floor>         - direct: e.g. nw1, se3, n7, c4, cn, e (entrance)');
end

local function resolve_direct_key(zone, token)
    token = token:upper();
    if (token == 'ENTRANCE' or token == 'ENT' or token == 'E') then
        return (zone == ZONE_TEMENOS) and 'E' or 'E1';
    end
    local zk = zonekey(zone);
    if (zk and DEST[zk][token]) then return token; end
    return nil;
end

ashita.events.register('command', 'command_cb', function(e)
    local args = e.command:args();
    if (#args == 0 or not args[1]:any('/lb', '/limbus')) then
        return;
    end
    e.blocked = true;

    if (#args < 2 or args[2]:any('help', '?')) then
        show_help();
        return;
    end

    if (state.busy) then
        warn('A warp is already in progress.');
        return;
    end

    local sub  = args[2]:lower();
    local zone = player_zone();

    if (sub == 'enter') then
        if (zonekey(zone) ~= nil) then
            warn('You are already inside Limbus.');
            return;
        end
        run_warp({ kind = 'enter', names = NPC_ENTER });
        return;
    end

    if (sub == 'exit') then
        if (zonekey(zone) == nil) then
            warn('Use exit from inside Limbus, at the Radiant Aureole.');
            return;
        end
        run_warp({ kind = 'exit', names = NPC_EXIT });
        return;
    end

    -- Everything else requires being inside a Limbus zone.
    if (zonekey(zone) == nil) then
        warn('Not inside Limbus.');
        return;
    end

    if (sub == 'port') then
        run_warp({ kind = 'port', names = NPC_WARP });
        return;
    end
    if (sub == 'back') then
        run_warp({ kind = 'back', names = NPC_WARP });
        return;
    end

    -- Direct floor warp.
    local key = resolve_direct_key(zone, sub);
    if (key == nil) then
        warn('Unknown floor "' .. args[2] .. '" for this zone.');
        return;
    end
    run_warp({ kind = 'direct', key = key, names = NPC_WARP });
end);

----------------------------------------------------------------------------------------------------
-- Capture the NPC menu packet (0x032 / 0x034) while awaiting a poke response.
--   The packet is NOT blocked; the client opens the menu briefly and our injected option
--   packets resolve it. This avoids leaving the client "stuck in menu" on any failure.
----------------------------------------------------------------------------------------------------
ashita.events.register('packet_in', 'packet_in_cb', function(e)
    if (not state.awaiting) then return; end
    if (e.id ~= 0x032 and e.id ~= 0x034) then return; end

    local data = e.data_modified;
    local npc_id = struct.unpack('I', data, 0x04 + 1);  -- NPC server id (both packets)

    local npc_index, menu_id;
    if (e.id == 0x032) then
        npc_index = struct.unpack('H', data, 0x08 + 1);
        menu_id   = struct.unpack('H', data, 0x0C + 1);
    else -- 0x034
        npc_index = struct.unpack('H', data, 0x28 + 1);
        menu_id   = struct.unpack('H', data, 0x2C + 1);
    end

    -- Only accept the menu from the NPC we actually poked.
    if (state.poke_id ~= nil and npc_id ~= state.poke_id) then return; end

    state.npc_id    = npc_id;
    state.npc_index = npc_index;
    state.menu_id   = menu_id;
    state.awaiting  = false;

    -- For floor warps, suppress the client's own menu so only our injected
    -- option/move packets drive the event (enter/exit are left unblocked).
    if (state.block_menu) then
        e.blocked = true;
    end
end);

ashita.events.register('load', 'load_cb', function()
    log('Loaded. /lb help for commands.');
end);

ashita.events.register('unload', 'unload_cb', function()
    state.busy       = false;
    state.awaiting   = false;
    state.block_menu = false;
end);