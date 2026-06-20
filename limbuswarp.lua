addon.name    = 'limbuswarp';
addon.author  = 'Aryl (ported from AkadenTK/superwarp)';
addon.version = '.02';
addon.desc    = 'Limbus and Odyssey NPC warp commands.';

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
local D_OD_MOVE        = 1.50;  -- gap between 0x05C and the final 0x05B in Odyssey (server is slow there)
local STAGGER_STEP     = 0.50;  -- per party-rank delay so multisent warps don't fire on the same frame
local STAGGER_MAX      = 3.00;  -- safety cap on the stagger delay

----------------------------------------------------------------------------------------------------
-- Zone constants
----------------------------------------------------------------------------------------------------
local ZONE_TEMENOS  = 37;
local ZONE_APOLLYON = 38;
local ZONE_ODYSSEY  = 298 or 279;

----------------------------------------------------------------------------------------------------
-- NPC name sets per action
----------------------------------------------------------------------------------------------------
local NPC_WARP       = T{ ['Swirling Vortex'] = true, ['Matter Diffusion Module'] = true };
local NPC_ENTER      = T{ ['Swirling Vortex'] = true };
local NPC_EXIT       = T{ ['Radiant Aureole'] = true };
local NPC_OD_CONFLUX = T{ ['Veridical Conflux'] = true };  -- 'port' (paired-conflux warp)
local NPC_OD_TRANS   = T{ ['Translocator'] = true };       -- '1/2/3' (translocator warp)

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
    odyssey = {
        -- Sheol A/B/C share menu ids 1000-1011 (confluxes) and 1020-1022 (translocators);
        -- the active Sheol is identified at runtime from the NPC server id (see odyssey_sheol).
        -- opt = superwarp 'unknown1'; u2 = 'unknown2' (always 1). Coords copied by label, not order.
        a = {
            C1  = { menu=1000, x=166.00001525879,  z=30.000001907349, y=220.00001525879,  h=0,   opt=2,  u2=1, name='Sheol A Conflux #1' },
            C2  = { menu=1001, x=-86.000007629395, z=0,               y=-660.00006103516, h=127, opt=1,  u2=1, name='Sheol A Conflux #2' },
            C3  = { menu=1002, x=-220.00001525879, z=0,               y=-446.00003051758, h=63,  opt=4,  u2=1, name='Sheol A Conflux #3' },
            C4  = { menu=1003, x=260,              z=0,               y=-674.00006103516, h=191, opt=3,  u2=1, name='Sheol A Conflux #4' },
            C5  = { menu=1004, x=380.00003051758,  z=18,              y=-606,             h=63,  opt=6,  u2=1, name='Sheol A Conflux #5' },
            C6  = { menu=1005, x=-140,             z=6.0000004768372, y=-274,             h=191, opt=5,  u2=1, name='Sheol A Conflux #6' },
            C7  = { menu=1006, x=-46.000003814697, z=24.000001907349, y=-300,             h=127, opt=8,  u2=1, name='Sheol A Conflux #7' },
            C8  = { menu=1007, x=-474.00003051758, z=14.000000953674, y=-20,              h=0,   opt=7,  u2=1, name='Sheol A Conflux #8' },
            C9  = { menu=1008, x=-366.00003051758, z=14.000000953674, y=-20,              h=127, opt=10, u2=1, name='Sheol A Conflux #9' },
            C10 = { menu=1009, x=-634,             z=0,               y=620,              h=0,   opt=9,  u2=1, name='Sheol A Conflux #10' },
            C11 = { menu=1010, x=-526,             z=18,              y=700.00006103516,  h=127, opt=12, u2=1, name='Sheol A Conflux #11' },
            C12 = { menu=1011, x=-314,             z=0,               y=580,              h=0,   opt=11, u2=1, name='Sheol A Conflux #12' },
            T1  = { menu=1020, x=160,              z=59.500003814697, y=156,              h=63,  opt=1,  u2=1, name='Sheol A Translocator #1' },
            T2  = { menu=1021, x=332.00003051758,  z=-0.5,            y=-600,             h=127, opt=2,  u2=1, name='Sheol A Translocator #2' },
            T3  = { menu=1022, x=-420.00003051758, z=19.5,            y=-218.00001525879, h=191, opt=3,  u2=1, name='Sheol A Translocator #3' },
        },
        b = {
            C1  = { menu=1000, x=700.00006103516,  z=54.000003814697, y=-644.00006103516, h=63,  opt=2,  u2=1, name='Sheol B Conflux #1' },
            C2  = { menu=1001, x=-700.00006103516, z=12.000000953674, y=-756.00006103516, h=191, opt=1,  u2=1, name='Sheol B Conflux #2' },
            C3  = { menu=1002, x=-620,             z=6.0000004768372, y=-644.00006103516, h=63,  opt=4,  u2=1, name='Sheol B Conflux #3' },
            C4  = { menu=1003, x=180.0000152879,   z=54.000003814697, y=644.00006103516,  h=191, opt=3,  u2=1, name='Sheol B Conflux #4' },
            C5  = { menu=1004, x=396.00003051758,  z=72,              y=740.00006103516,  h=127, opt=6,  u2=1, name='Sheol B Conflux #5' },
            C6  = { menu=1005, x=524,              z=17.5,            y=700.00006103516,  h=0,   opt=5,  u2=1, name='Sheol B Conflux #6' },
            C7  = { menu=1006, x=756.00006103516,  z=17.5,            y=540,              h=127, opt=8,  u2=1, name='Sheol B Conflux #7' },
            C8  = { menu=1007, x=284,              z=107.50000762939, y=-100.00000762939, h=0,   opt=7,  u2=1, name='Sheol B Conflux #8' },
            C9  = { menu=1008, x=140,              z=17.5,            y=-284,             h=63,  opt=10, u2=1, name='Sheol B Conflux #9' },
            C10 = { menu=1009, x=-500.00003051758, z=35.5,            y=204.00001525879,  h=191, opt=9,  u2=1, name='Sheol B Conflux #10' },
            T1  = { menu=1020, x=680.00006103516,  z=36,              y=-788.00006103516, h=191, opt=1,  u2=1, name='Sheol B Translocator #1' },
            T2  = { menu=1021, x=212.00001525879,  z=17.5,            y=560,              h=0,   opt=2,  u2=1, name='Sheol B Translocator #2' },
            T3  = { menu=1022, x=-552,             z=-0.5,            y=320,              h=127, opt=3,  u2=1, name='Sheol B Translocator #3' },
        },
        c = {
            C1  = { menu=1000, x=630,              z=-0.5,              y=340.00003051758,  h=127, opt=2, u2=1, name='Sheol C Conflux #1' },
            C2  = { menu=1001, x=-750.00006103516, z=0.5,               y=-420.00003051758, h=0,   opt=1, u2=1, name='Sheol C Conflux #2' },
            C3  = { menu=1002, x=-650.00006103516, z=-0.10000000149012, y=-420.00003051758, h=127, opt=4, u2=1, name='Sheol C Conflux #3' },
            C4  = { menu=1003, x=650,              z=35.5,              y=-140,             h=0,   opt=3, u2=1, name='Sheol C Conflux #4' },
            C5  = { menu=1004, x=670.00006103516,  z=35.5,              y=-260,             h=127, opt=6, u2=1, name='Sheol C Conflux #5' },
            C6  = { menu=1005, x=-350.00003051758, z=23.500001907349,   y=180.00001525879,  h=0,   opt=5, u2=1, name='Sheol C Conflux #6' },
            T1  = { menu=1020, x=526,              z=59.500003814697,   y=234.00001525879,  h=31,  opt=1, u2=1, name='Sheol C Translocator #1' },
            T2  = { menu=1021, x=-700.00006103516, z=-18.10000038147,   y=-338.00003051758, h=63,  opt=2, u2=1, name='Sheol C Translocator #2' },
        },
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
-- Odyssey step maps (menu id -> destination key within the detected Sheol)
----------------------------------------------------------------------------------------------------
-- Confluxes only warp to their paired partner, so 'port' just toggles to the other side.
local OD_CONFLUX_PAIR = {
    [1000]='C2', [1001]='C1', [1002]='C4', [1003]='C3', [1004]='C6',  [1005]='C5',
    [1006]='C8', [1007]='C7', [1008]='C10',[1009]='C9', [1010]='C12', [1011]='C11',
};
-- Translocators are picked explicitly with /od 1|2|3.
local OD_TRANS = { [1]='T1', [2]='T2', [3]='T3' };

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
    if (zone == ZONE_ODYSSEY) then return 'odyssey'; end
    return nil;
end

-- Player target index / zone / position via the memory manager
local function player_index()
    return AshitaCore:GetMemoryManager():GetParty():GetMemberTargetIndex(0);
end
local function player_zone()
    return AshitaCore:GetMemoryManager():GetParty():GetMemberZone(0);
end

-- Identify the active Sheol from a poked NPC's server id (menu ids are reused across A/B/C).
-- Ranges cover both [P1] and [P2] target ids. Returns 'a' | 'b' | 'c' | nil.
local function odyssey_sheol(sid)
    if (sid == nil) then return nil; end
    if ((sid >= 20951602 and sid <= 20951616) or (sid >= 20955698 and sid <= 20955712)) then return 'a'; end
    if ((sid >= 20959897 and sid <= 20959909) or (sid >= 20963993 and sid <= 20964005)) then return 'b'; end
    if ((sid >= 20967988 and sid <= 20967995) or (sid >= 20972084 and sid <= 20972091)) then return 'c'; end
    return nil;
end

-- Stagger multisent warps: rank this character among the local party by server id and delay
-- by rank * STAGGER_STEP so five boxes don't poke/resolve the NPC on the same frame.
-- Solo or party-leader-by-id -> rank 0 -> no delay. Uses only entity/party ids already proven elsewhere.
local function stagger_delay()
    local mm    = AshitaCore:GetMemoryManager();
    local party = mm:GetParty();
    local ent   = mm:GetEntity();
    local self_idx = party:GetMemberTargetIndex(0);
    if (self_idx == nil or self_idx == 0) then return 0; end
    local mine = ent:GetServerId(self_idx);
    if (mine == nil or mine == 0) then return 0; end
    local rank = 0;
    for i = 1, 5 do
        local tidx = party:GetMemberTargetIndex(i);
        if (tidx ~= nil and tidx ~= 0) then
            local sid = ent:GetServerId(tidx);
            if (sid ~= nil and sid ~= 0 and sid < mine) then
                rank = rank + 1;
            end
        end
    end
    local d = rank * STAGGER_STEP;
    if (d > STAGGER_MAX) then d = STAGGER_MAX; end
    return d;
end

-- Find the nearest valid NPC whose name contains a key in 'nameset', within SEARCH_RANGE.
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

                for key, _ in pairs(nameset) do
                    -- If the name contains the key (e.g., "Translocator #3" contains "Translocator")
                    if (name:find(key, 1, true)) then
                        local dx = ent:GetLocalPositionX(i) - px;
                        local dy = ent:GetLocalPositionY(i) - py;
                        local dz = ent:GetLocalPositionZ(i) - pz;
                        local d  = math.sqrt(dx*dx + dy*dy + dz*dz);
                        if (d <= SEARCH_RANGE and (best_d == nil or d < best_d)) then
                            best_id, best_index, best_name, best_d = sid, i, name, d;
                        end
                        -- Stop checking other keys once we have a match for this NPC
                        break; 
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

    ashita.tasks.once(stagger_delay(), function()
        -- 1) Find the NPC.
        local id, index, name = find_npc(plan.names);
        if (id == nil) then
            warn('No usable NPC within range. Stand next to the vortex/conflux.');
            state.busy = false;
            return;
        end

        -- 2) Poke and await the menu.
        state.awaiting   = true;
        state.poke_id    = id;
        state.block_menu = true;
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
            p_event_option(nid, nidx, zone, menu, 1, true);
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

        -- Odyssey: detect sheol from the NPC id, then resolve within it.
        if (plan.kind == 'od_conflux' or plan.kind == 'od_trans') then
            local sheol = odyssey_sheol(nid);
            if (sheol == nil) then
                warn('Could not identify the Sheol from NPC id ' .. tostring(nid) .. '.');
                general_release();
                state.busy = false;
                return;
            end
            local dtab = DEST.odyssey[sheol];
            local dest;
            if (plan.kind == 'od_conflux') then
                if (menu < 1000 or menu > 1011) then
                    warn('Stand at a Veridical Conflux to use port.');
                    general_release();
                    state.busy = false;
                    return;
                end
                dest = dtab[OD_CONFLUX_PAIR[menu] or ''];
            else
                if (menu < 1020 or menu > 1022) then
                    warn('Stand at a Translocator to warp 1/2/3.');
                    general_release();
                    state.busy = false;
                    return;
                end
                dest = dtab[OD_TRANS[plan.tnum] or ''];
            end
            if (dest == nil) then
                warn('No such destination in Sheol ' .. sheol:upper() .. '.');
                general_release();
                state.busy = false;
                return;
            end
            if (dest.menu == menu) then
                warn('Already at ' .. dest.name .. '.');
                general_release();
                state.busy = false;
                return;
            end
            -- Odyssey sequence differs from Limbus: no 0x05B view-options step, and a
            -- mandatory ~1.5s gap before the final 0x05B (the server is sluggish in here).
            log('Warping to ' .. dest.name .. '.');
            p_update_request(player_index());
            coroutine.sleep(D_AFTER_UPDATE);
            p_zone_move(nid, nidx, zone, menu, dest);
            coroutine.sleep(D_OD_MOVE);
            p_event_option(nid, nidx, zone, menu, dest.opt, false);
            coroutine.sleep(0.20);
            p_update_request(player_index());
            ashita.tasks.once(2.0, function() state.busy = false; end);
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
    log('  reset           - forcefully reset the addon state if it gets stuck');
    log('Odyssey commands (/od or /odyssey):');
    log('  port            - warp to the paired Conflux (the other side)');
    log('  1 | 2 | 3       - warp to Translocator #1/#2/#3 in this Sheol');
    log('  reset           - forcefully reset the addon state if it gets stuck');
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
    if (#args == 0 or not args[1]:any('/lb', '/limbus', '/od', '/odyssey')) then
        return;
    end
    e.blocked = true;
    local is_od = args[1]:any('/od', '/odyssey');

    if (#args < 2 or args[2]:any('help', '?')) then
        show_help();
        return;
    end

    if (state.busy) then
        warn('A warp is already in progress.');
        return;
    end

    local sub  = args[2]:lower();
	
	if (#args < 2 or args[2]:any('help', '?')) then
        show_help();
        return;
    end

    local sub  = args[2]:lower();

    if (sub == 'reset') then
        state.busy       = false;
        state.awaiting   = false;
        state.poke_id    = nil;
        state.menu_id    = nil;
        state.npc_id     = nil;
        state.npc_index  = nil;
        state.block_menu = false;
        
        -- Fire the synthetic menu-release packets so your client UI unfreezes
        general_release();
        
        log('State reset. Menu locks cleared.');
        return;
    end

    if (state.busy) then
        warn('A warp is already in progress.');
        return;
    end

    local zone = player_zone();
	
    local zone = player_zone();

    if (is_od) then
        if (zonekey(zone) ~= 'odyssey') then
            warn('Not inside Odyssey.');
            return;
        end
        if (sub == 'port' or sub == 'back') then
            run_warp({ kind = 'od_conflux', names = NPC_OD_CONFLUX });
            return;
        end
        local tnum = sub:match('^t?([123])$');
        if (tnum ~= nil) then
            run_warp({ kind = 'od_trans', tnum = tonumber(tnum), names = NPC_OD_TRANS });
            return;
        end
        warn('Odyssey: use "port" (confluxes) or 1/2/3 (translocators).');
        return;
    end

    -- /lb from here. If we are standing in Odyssey, redirect.
    if (zonekey(zone) == 'odyssey') then
        warn('You are in Odyssey. Use /od commands.');
        return;
    end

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
    log('Loaded. /lb help or /od help for commands.');
end);

ashita.events.register('unload', 'unload_cb', function()
    state.busy       = false;
    state.awaiting   = false;
    state.block_menu = false;
end);
