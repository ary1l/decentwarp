addon.name    = 'DecentWarp';
addon.author  = 'Aryl (ported from AkadenTK/superwarp)';
addon.version = '.21';
addon.desc    = 'Limbus, Odyssey, Sortie, and superwarp-style /sw warp commands.';

require('common');
local chat = require('chat');

-- /sw engine (superwarp port). Make sure the addon folder is on package.path for require('sw.engine').
do
    local dir = debug.getinfo(1, 'S').source:match('^@(.*[\\/])');
    if (dir and not package.path:find(dir, 1, true)) then
        package.path = dir .. '?.lua;' .. package.path;
    end
end
local sw = require('sw.engine');

----------------------------------------------------------------------------------------------------
-- Tunables
----------------------------------------------------------------------------------------------------
local SEARCH_RANGE     = 6.0;
local SEARCH_RANGE_SO  = 20.0;
local POKE_TIMEOUT     = 3.0;   -- wait for the NPC menu after poking
local POKE_POLL        = 0.01;  -- poll every frame while awaiting the menu
-- Every event update (automated 0x05B "view options", 0x05C move, final 0x05B) gets a server reply
-- (0x052 / 0x05C / 0x05B for us), so each step waits for that reply instead of a fixed sleep, like
-- superwarp's wait_packet gating. The 0x016 sync goes back-to-back, as superwarp sends it.
local OPT_REPLY_MAX    = 1.00;  -- cap on waiting for the server's reply to the "view options" 0x05B
local D_ENTER_GAP      = 0.30;  -- gap between the two 0x05B packets for enter/exit
local RESP_TIMEOUT     = 2.0;   -- ack backstop for Limbus/Sortie; only hit on a genuine miss
local RESP_TIMEOUT_OD  = 0.5;   -- tighter ack cap for Odyssey (slow/unreliable server responses)
local RESP_POLL        = 0.01;  -- poll every frame while awaiting a server response
local D_DONE_GRACE     = 0.50;   -- grace after the final acked step before clearing busy
local STAGGER_STEP     = 0.125;  -- per party-rank delay so multisent warps don't fire on one frame
local STAGGER_MAX      = .50;  -- cap on the stagger delay
local D_SO_COMPLETE_LONG = 2.00;-- longer gap for Sortie menu 1013 (stops casket #H1 popping early)
local ARRIVE_RADIUS    = 6.0;   -- <= this far from a destination pad == already there
local BUSY_WATCHDOG    = 30.0;
local MAX_RETRIES      = 10;    -- auto-retry attempts on a failed/skipped warp (IncessantVoid parity)
local ISSUER_WAIT_MAX  = 10.0;  -- enter/exit: issuer waits up to this long for nearby party members to zone first
local ISSUER_WAIT_RANGE = 15.0; -- only wait on party members this close at command time
local D_ISSUER_GRACE   = 0.50;  -- extra settle after the last follower has left the zone
local RETRY_DELAY      = 1.5;   -- delay before an auto-retry re-fires the warp  -- hard ceiling on a warp task; force-unwedges a stalled run

----------------------------------------------------------------------------------------------------
-- Zone constants
----------------------------------------------------------------------------------------------------
local ZONE_TEMENOS  = 37;
local ZONE_APOLLYON = 38;
local ODYSSEY_ZONES = T{ [298] = true, [279] = true };
local SORTIE_ZONES  = T{ [133] = true, [189] = true, [275] = true };

----------------------------------------------------------------------------------------------------
-- NPC name sets per action
----------------------------------------------------------------------------------------------------
local NPC_WARP       = T{ ['Swirling Vortex'] = true, ['Matter Diffusion Module'] = true };
local NPC_ENTER      = T{ ['Swirling Vortex'] = true };
local NPC_EXIT       = T{ ['Radiant Aureole'] = true };
local NPC_OD_CONFLUX = T{ ['Veridical Conflux'] = true };  -- 'port' (paired-conflux warp)
local NPC_OD_TRANS   = T{ ['Translocator'] = true };       -- '1/2/3' (translocator warp)
local NPC_SO_DEVICE = T{ ['Diaphanous Device'] = true };
local NPC_SO_PORT   = T{ ['Diaphanous Bitzer'] = true, ['Diaphanous Gadget'] = true };
local NPC_SO_AMINON = T{ ['Diaphanous Gadget'] = true };
local NPC_SO_REPOP  = T{ ['Diaphanous Device'] = true, ['Diaphanous Bitzer'] = true };

----------------------------------------------------------------------------------------------------
-- Destination data (parsed verbatim from superwarp/map/limbus.lua)
--   menu = the menu id that NPC's vortex opens; x/z/y/h = arrival pos + heading;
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
        N1   = { menu=1004, x=-140, z=-82.380004882812, y=376.00003051758, h=191, opt=11, u2=1, name='Northern Tower 1' },
        N2   = { menu=1005, x=-260, z=77.620002746582, y=376.00003051758, h=191, opt=12, u2=1, name='Northern Tower 2' },
        N3   = { menu=1006, x=-460.00003051758, z=-82.380004882812, y=376.00003051758, h=191, opt=13, u2=1, name='Northern Tower 3' },
        N4   = { menu=1007, x=-580, z=77.620002746582, y=376.00003051758, h=191, opt=14, u2=1, name='Northern Tower 4' },
        W1   = { menu=1011, x=-140, z=-162.38000488281, y=96.000007629395, h=191, opt=21, u2=1, name='Western Tower 1' },
        W2   = { menu=1012, x=-260, z=-2.3800001144409, y=96.000007629395, h=191, opt=22, u2=1, name='Western Tower 2' },
        W3   = { menu=1013, x=-460.00003051758, z=-162.38000488281, y=96.000007629395, h=191, opt=23, u2=1, name='Western Tower 3' },
        W4   = { menu=1014, x=-580, z=-2.3800001144409, y=96.000007629395, h=191, opt=24, u2=1, name='Western Tower 4' },
        E1   = { menu=1018, x=-140, z=-82.380004882812, y=-184.00001525879, h=191, opt=31, u2=1, name='Eastern Tower 1' },
        E2   = { menu=1019, x=-260, z=77.620002746582, y=-184.00001525879, h=191, opt=32, u2=1, name='Eastern Tower 2' },
        E3   = { menu=1020, x=-460.00003051758, z=-82.380004882812, y=-184.00001525879, h=191, opt=33, u2=1, name='Eastern Tower 3' },
        E4   = { menu=1021, x=-580, z=77.620002746582, y=-184.00001525879, h=191, opt=34, u2=1, name='Eastern Tower 4' },
        C1   = { menu=1023, x=260, z=-162.38000488281, y=-504.00003051758, h=191, opt=41, u2=1, name='Central Tower 1' },
        C2   = { menu=1024, x=20, z=-2.3800001144409, y=-544, h=191, opt=42, u2=1, name='Central Tower 2' },
        C3   = { menu=1025, x=-296, z=-162.38000488281, y=-500.00003051758, h=127, opt=43, u2=1, name='Central Tower 3' },
        CN   = { menu=1026, x=-540, z=-2.3800001144409, y=-584, h=191, opt=51, u2=1, name='Temenos CN' },
    },
    odyssey = {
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
            C4  = { menu=1003, x=180.00001525879,  z=54.000003814697, y=644.00006103516,  h=191, opt=3,  u2=1, name='Sheol B Conflux #4' }, 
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

DEST.sortie = {
    device_  = { x=-836.00006103516, y=-20,               z=-178.00001525879, h=0,   opt=1, u2=1, name='Device' },
    device_a = { x=-460.00003051758, y=96.000007629395,   z=-150,             h=63,  opt=2, u2=1, name='Device #A' },
    device_b = { x=-344.00003051758, y=-20,               z=-150,             h=127, opt=3, u2=1, name='Device #B' },
    device_c = { x=-460.00003051758, y=-136,              z=-150,             h=191, opt=4, u2=1, name='Device #C' },
    device_d = { x=-576,             y=-20,               z=-150,             h=0,   opt=5, u2=1, name='Device #D' },
    gadget_a = { x=-900.00006103516, y=416.00003051758,   z=-200.00001525879, h=63,  opt=1, u2=1, name='Gadget #A' },
    gadget_b = { x=-24.000001907349, y=420.00003051758,   z=-200.00001525879, h=127, opt=2, u2=1, name='Gadget #B' },
    gadget_c = { x=-20,              y=-456.00003051758,  z=-200.00001525879, h=191, opt=3, u2=1, name='Gadget #C' },
    gadget_d = { x=-896.00006103516, y=-460.00003051758,  z=-200.00001525879, h=0,   opt=4, u2=1, name='Gadget #D' },
    gadget_  = { x=624,              y=-620,              z=100.00000762939,  h=0,   opt=1, u2=1, name='Gadget' },
    gadget_e = { x=280,              y=276,               z=70,               h=63,  opt=5, u2=1, name='Gadget #E' },
    gadget_f = { x=876.00006103516,  y=280,               z=70,               h=127, opt=6, u2=1, name='Gadget #F' },
    gadget_g = { x=880.00006103516,  y=-316,              z=70,               h=191, opt=7, u2=1, name='Gadget #G' },
    gadget_h = { x=284,              y=-320.00,           z=70,               h=0,   opt=8, u2=1, name='Gadget #H' },
    gadget_q = { x=186.50001525879,  y=-20,               z=60.000003814697,  h=255, opt=1, u2=1, name='Gadget #?' },
    aminon_  = { x=184.00001525879,  y=-660.00006103516,  z=100.00000762939,  h=0,   opt=1, u2=1, name='Aminon (Normal)' },
    aminon_h = { x=184.00001525879,  y=-660.00006103516,  z=100.00000762939,  h=0,   opt=2, u2=1, name='Aminon (Hard)' },
    bitzer_a = { x=-460.00003051758, y=35.5,              z=-140,             h=191, opt=5, u2=1, name='Bitzer #A' },
    bitzer_b = { x=-404.50003051758, y=-20,               z=-140,             h=0,   opt=6, u2=1, name='Bitzer #B' },
    bitzer_c = { x=-460.00003051758, y=-75.5,             z=-140,             h=63,  opt=7, u2=1, name='Bitzer #C' },
    bitzer_d = { x=-515.5,           y=-20,               z=-140,             h=127, opt=8, u2=1, name='Bitzer #D' },
    bitzer_e = { x=580,              y=31.500001907349,   z=100.00000762939,  h=191, opt=1, u2=1, name='Bitzer #E' },
    bitzer_f = { x=631.5,            y=-20,               z=100.00000762939,  h=0,   opt=2, u2=1, name='Bitzer #F' },
    bitzer_g = { x=580,              y=-71.5,             z=100.00000762939,  h=63,  opt=3, u2=1, name='Bitzer #G' },
    bitzer_h = { x=528.5,            y=-20,               z=100.00000762939,  h=127, opt=4, u2=1, name='Bitzer #H' },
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
        [1000]='N1',[1004]='N2',[1005]='N3',[1006]='N4',[1007]='E',
        [1011]='W2',[1012]='W3',[1013]='W4',[1014]='E',
        [1018]='E2',[1019]='E3',[1020]='E4',[1021]='E',
        [1023]='C2',[1024]='C3',[1025]='E',[1026]='E',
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
        [1000]='C3',[1004]='E',[1005]='N1',[1006]='N2',[1007]='N3',
        [1011]='E',[1012]='W1',[1013]='W2',[1014]='W3',
        [1018]='E',[1019]='E1',[1020]='E2',[1021]='E3',
        [1023]='E',[1024]='C1',[1025]='C2',[1026]='E',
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


local SO_BITZER_PAIR = {
    [1010]='bitzer_e',[1011]='bitzer_f',[1012]='bitzer_g',[1013]='bitzer_h',
    [1014]='bitzer_a',[1015]='bitzer_b',[1016]='bitzer_c',[1017]='bitzer_d',
};
local SO_GADGET_BY_ORIG = {
    [1]='gadget_a',[2]='gadget_b',[3]='gadget_c',[4]='gadget_d',
    [10]='gadget_e',[11]='gadget_f',[12]='gadget_g',[13]='gadget_h',
};
local SO_DEVICE_BY_ARG = {
    s='device_', a='device_a', b='device_b', c='device_c', d='device_d',
};

local SO_DEVICE_MENU = {
    device_=1000, device_a=1001, device_b=1002, device_c=1003, device_d=1004,
};

----------------------------------------------------------------------------------------------------
-- State
----------------------------------------------------------------------------------------------------
local state = {
    busy        = false,    -- a warp task is running
    awaiting    = false,    -- waiting for a menu packet after a poke
    response_seen = false,  -- set when the server's per-step ack (0x05C/0x052) arrives during a warp
    poke_id     = nil,      -- server id of the NPC we poked
    menu_id     = nil,      -- live menu id captured from the menu packet
    npc_id      = nil,      -- live NPC server id from the menu packet
    npc_index   = nil,      -- live NPC target index from the menu packet
    block_menu  = false,    -- block the NPC menu packet so the client UI doesn't fight the injected sequence
    local_issue = false,    -- true when THIS box typed the command (vs received it via Multisend relay)
    relayed     = false,    -- command arrived via Multisend (mode 0/-1), not typed/macro (mode 1/2)
    so_orig     = nil,      -- Sortie Menu Parameters byte 0x08 (gadget-hub origination)
    so_param_c  = nil,      -- Sortie Menu Parameters byte 0x0C (Aminon difficulty + repop bits)
    last_nid    = nil,      -- NPC server id of the last captured menu
    last_nidx   = nil,      -- NPC target index of the last captured menu
    last_menu   = nil,      -- last captured menu id
    last_zone   = nil,      -- zone at the time of the last captured menu
    last_plan   = nil,      -- plan of the most recent warp (auto-retry replays this)
    retries     = 0,        -- auto-retry counter for the current warp attempt chain
    retry_pending = false,  -- a retry is queued (only ever one: an interrupt can be reported twice)
    chain_npc   = nil,      -- NPC server id the chain's first attempt used; a retry only fires from that NPC
    in_event    = false,    -- the live attempt has a captured menu (event open) that it has not released yet
    interrupted = false,    -- the server cancelled the live attempt's event (e.g. a monster hit us mid-warp)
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
    if (ODYSSEY_ZONES[zone]) then return 'odyssey'; end
    if (SORTIE_ZONES[zone]) then return 'sortie'; end
    return nil;
end

-- Player target index / zone / position via the memory manager
local function player_index()
    return AshitaCore:GetMemoryManager():GetParty():GetMemberTargetIndex(0);
end
local function player_zone()
    return AshitaCore:GetMemoryManager():GetParty():GetMemberZone(0);
end

-- Multisend injects the relayed command into EVERY box, so e.injected can't single out the issuer.
-- GetForegroundWindow() is system-wide: every box reads the same hwnd, but only the issuer's box
-- owns that window's process id, so a pid match identifies the box that physically typed the command.
-- Falls back to false (-> stagger_delay uses plain rank) if FFI is unavailable or nothing is focused.
local is_foreground;
do
    local ok, ffi = pcall(require, 'ffi');
    if (ok) then
        pcall(ffi.cdef, [[
            void* GetForegroundWindow(void);
            unsigned long GetWindowThreadProcessId(void* hWnd, unsigned long* lpdwProcessId);
            unsigned long GetCurrentProcessId(void);
        ]]);
        local pidbuf = ffi.new('unsigned long[1]');
        is_foreground = function()
            local matched, res = pcall(function()
                local hwnd = ffi.C.GetForegroundWindow();
                if (hwnd == nil) then return false; end
                ffi.C.GetWindowThreadProcessId(hwnd, pidbuf);
                return pidbuf[0] == ffi.C.GetCurrentProcessId();
            end);
            return matched and res or false;
        end
    else
        is_foreground = function() return false; end  -- FFI unavailable: degrade to plain rank ordering
    end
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

-- Stagger multisent warps: rank this box among the local party by server id and delay by
-- rank * STAGGER_STEP so the crew don't poke/resolve the NPC on the same frame. The issuing box
-- yields to everyone else -- it fires one slot past the highest follower so its poke lands last
-- (a solo issuer still gets 0). Followers keep their server-id order.
local function stagger_delay()
    if (not state.relayed) then return 0; end  -- typed/macro on one box: other party members aren't ours
    local mm    = AshitaCore:GetMemoryManager();
    local party = mm:GetParty();
    local ent   = mm:GetEntity();
    local self_idx = party:GetMemberTargetIndex(0);
    if (self_idx == nil or self_idx == 0) then return 0; end
    local mine = ent:GetServerId(self_idx);
    if (mine == nil or mine == 0) then return 0; end
    local rank, others = 0, 0;
    for i = 1, 5 do
        local tidx = party:GetMemberTargetIndex(i);
        if (tidx ~= nil and tidx ~= 0 and ent:GetTrustOwnerTargetIndex(tidx) == 0) then  -- trusts never warp
            local sid = ent:GetServerId(tidx);
            if (sid ~= nil and sid ~= 0) then
                others = others + 1;
                if (sid < mine) then rank = rank + 1; end
            end
        end
    end
    -- a follower's rank is 0..others; slot (others + 1) is strictly past all of them.
    -- solo (others == 0) keeps slot 0 so a lone issuer isn't delayed.
    -- issuer goes strictly past the cap; otherwise the cap can tie it with the last followers.
    if (state.local_issue and others > 0) then return STAGGER_MAX + STAGGER_STEP; end
    local d = rank * STAGGER_STEP;
    if (d > STAGGER_MAX) then d = STAGGER_MAX; end
    return d;
end

-- Server ids of active party members in 'zone' within ISSUER_WAIT_RANGE of us (snapshot at dispatch).
local function nearby_followers(zone)
    local mm    = AshitaCore:GetMemoryManager();
    local party = mm:GetParty();
    local ent   = mm:GetEntity();
    local list  = {};
    local pidx  = party:GetMemberTargetIndex(0);
    if (pidx == nil or pidx == 0) then return list; end
    local px, py, pz = ent:GetLocalPositionX(pidx), ent:GetLocalPositionY(pidx), ent:GetLocalPositionZ(pidx);
    for i = 1, 5 do
        if (party:GetMemberIsActive(i) ~= 0 and party:GetMemberZone(i) == zone) then
            local tidx = party:GetMemberTargetIndex(i);
            local sid  = party:GetMemberServerId(i);
            if (tidx ~= 0 and sid ~= 0 and ent:GetTrustOwnerTargetIndex(tidx) == 0) then
                local dx = ent:GetLocalPositionX(tidx) - px;
                local dy = ent:GetLocalPositionY(tidx) - py;
                local dz = ent:GetLocalPositionZ(tidx) - pz;
                if ((dx*dx + dy*dy + dz*dz) <= (ISSUER_WAIT_RANGE * ISSUER_WAIT_RANGE)) then
                    list[#list + 1] = sid;
                end
            end
        end
    end
    return list;
end

-- True while that party member is still active, in 'zone', and has a target index here.
local function follower_present(sid, zone)
    local party = AshitaCore:GetMemoryManager():GetParty();
    for i = 1, 5 do
        if (party:GetMemberIsActive(i) ~= 0 and party:GetMemberServerId(i) == sid) then
            return party:GetMemberZone(i) == zone and party:GetMemberTargetIndex(i) ~= 0;
        end
    end
    return false;
end

-- Find the nearest valid NPC whose name contains a key in 'nameset', within SEARCH_RANGE.
-- Returns id, index, name | nil
local function find_npc(nameset, range)
    range = range or SEARCH_RANGE;
    local ent  = AshitaCore:GetMemoryManager():GetEntity();
    local pidx = player_index();
    if (pidx == nil or pidx == 0) then return nil; end
    local px = ent:GetLocalPositionX(pidx);
    local py = ent:GetLocalPositionY(pidx);
    local pz = ent:GetLocalPositionZ(pidx);

    local best_id, best_index, best_d = nil, nil, nil;
    local count = ent:GetEntityMapSize();

    for i = 0, count - 1 do
        local sid = ent:GetServerId(i);
        -- valid, rendered NPCs only (superwarp valid_target; Ashita render flag 0x200 per Thorny)
        if (sid ~= nil and sid ~= 0 and ent:GetRawEntity(i) ~= nil and bit.band(ent:GetRenderFlags0(i), 0x200) ~= 0) then
            local name = ent:GetName(i);
            if (name ~= nil and #name > 0) then
                for key, _ in pairs(nameset) do
                    if (name:find(key, 1, true)) then
                        local dx = ent:GetLocalPositionX(i) - px;
                        local dy = ent:GetLocalPositionY(i) - py;
                        local dz = ent:GetLocalPositionZ(i) - pz;
                        local d  = math.sqrt(dx*dx + dy*dy + dz*dz);
                        if (d <= range and (best_d == nil or d < best_d)) then
                            best_id, best_index, best_d = sid, i, d;
                        end
                        break;  -- one match per NPC is enough
                    end
                end
            end
        end
    end
    return best_id, best_index;
end

-- True when we are already standing on a destination pad. DEST x/y/z share the entity's
-- coordinate convention (p_zone_move packs them as x, z, y for the wire).
local function at_dest(d)
    if (d == nil or d.x == nil) then return false; end
    local pidx = player_index();
    if (pidx == nil or pidx == 0) then return false; end
    local ent = AshitaCore:GetMemoryManager():GetEntity();
    local dx = ent:GetLocalPositionX(pidx) - d.x;
    local dy = ent:GetLocalPositionY(pidx) - (d.y or 0);
    local dz = ent:GetLocalPositionZ(pidx) - (d.z or 0);
    return (dx*dx + dy*dy + dz*dz) <= (ARRIVE_RADIUS * ARRIVE_RADIUS);
end
----------------------------------------------------------------------------------------------------
-- Packet construction
--   Ashita's AddOutgoingPacket takes the FULL packet (4-byte header included) as a byte table.
--   Header word = (id & 0x1FF) | (size_in_dwords << 9); the sync bytes are left 0 for the client.
----------------------------------------------------------------------------------------------------
local function make_packet(id, fmt, ...)
    local payload = struct.pack(fmt, ...);
    local pad = (4 - #payload % 4) % 4;
    if (pad > 0) then payload = payload .. string.rep('\0', pad); end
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
local function p_event_option(npc_id, npc_index, zone, menu, opt, automated, u1)
    -- u1 (_unknown1) defaults to 0; the repop/aminon cancel packet needs 16384.
    inject_out(0x05B, 'IHHHBBHH', npc_id, opt, u1 or 0, npc_index, automated and 1 or 0, 0, zone, menu);
end

-- 0x05C : same-zone move request (carries the arrival position + heading)
local function p_zone_move(npc_id, npc_index, zone, menu, d)
    inject_out(0x05C, 'fffIIHHHBB', d.x, d.z, d.y, npc_id, d.opt, zone, menu, npc_index, d.u2, d.h);
end

-- Inject synthetic event-end (0x052) packets to release the client when we blocked a menu
-- but then aborted the warp, so the box isn't left locked mid-event.
local function general_release()
    state.in_event = false;  -- we are closing it ourselves: an event-end/cancel after this is not an interrupt
    local pm = AshitaCore:GetPacketManager();
    pm:AddIncomingPacket(0x052, { 0x52, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 });
    pm:AddIncomingPacket(0x052, { 0x52, 0x04, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00 });
end

-- Menu-specific event-end, mirroring superwarp's release(menu_id). general_release() sends only the
-- two generic 0x052s; this adds the menu-specific 0x052 (subtype 0x02 + menu id) that clears a lock
-- tied to a particular menu. Body matches superwarp's ('ICHC'):pack(0,2,menu,0) -> [02, lo, hi, 00].
local function menu_release(menu)
    state.in_event = false;
    if (menu == nil) then return; end
    local pm = AshitaCore:GetPacketManager();
    local lo = bit.band(menu, 0xFF);
    local hi = bit.band(bit.rshift(menu, 8), 0xFF);
    pm:AddIncomingPacket(0x052, { 0x52, 0x04, 0x00, 0x00, 0x02, lo, hi, 0x00 });
    pm:AddIncomingPacket(0x052, { 0x52, 0x04, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00 });
end

-- Tell the server the event is over. general_release()/menu_release() only inject incoming 0x052s
-- (client side); a skipped/interrupted warp can leave the server event-locked, so every subsequent
-- poke times out. This replays superwarp's reset cancel-0x05B (opt 0, u1 16384) against the last
-- captured menu to drop the event server-side.
local function server_release()
    state.in_event = false;
    if (state.last_nid == nil or state.last_menu == nil) then return false; end
    local zid = player_zone();
    -- Stale cross-zone snapshot: that NPC id does not exist here. Firing a 0x05B at it is itself a
    -- lockup source, so drop the snapshot instead.
    if (state.last_zone ~= nil and state.last_zone ~= zid) then
        state.last_nid, state.last_nidx, state.last_menu, state.last_zone = nil, nil, nil, nil;
        return false;
    end
    p_event_option(state.last_nid, state.last_nidx, state.last_zone or zid, state.last_menu, 0, false, 16384);
    return true;
end

-- Both halves of an event-end. Use this any time we blocked a menu and then bailed out: the client
-- needs the synthetic 0x052 and the SERVER needs the cancel-0x05B. Doing only the client half is
-- what leaves the box frozen (server still thinks you are mid-event; every later poke is ignored).
local function full_release(menu)
    general_release();
    menu_release(menu or state.menu_id or state.last_menu);
    return server_release();
end

-- Single abort path for run_warp.
--   release=false : no menu was ever opened/blocked (NPC-not-found, poke timeout). Touch nothing.
--   release=true  : a menu WAS captured and blocked. The old code only injected the client-side
--                   0x052 here, which left the SERVER event-locked -- that is the "already at that
--                   porter" freeze: client thinks it is free, server thinks you are mid-event, so
--                   you cannot move or poke anything until you zone or relog. Send BOTH halves.
--   retry         : a reason string queues one retry of the same plan; nil ends the retry chain.
local end_chain, schedule_retry;  -- defined with the warp task below
local function abort(msg, release, retry)
    warn(msg);
    if (release) then full_release(state.menu_id or state.last_menu); end
    state.awaiting      = false;
    state.block_menu    = false;
    state.response_seen = false;
    state.busy          = false;
    if (retry) then schedule_retry(retry); else end_chain(); end
end

-- Block until the server acks the just-sent step (incoming 0x05C or 0x052, whichever the NPC
-- sends), then proceed; self-adapts to latency instead of a fixed gap. Falls through after
-- 'timeout' so a missing ack can't hang us. CALLER MUST set state.response_seen = false immediately
-- before the paired send, or a response in flight from an earlier step could satisfy this wait early.
-- Returns at once (false) if the server cancels the event meanwhile, so an interrupted warp stops sending steps.
local function now_s() return ashita.time.clock().ms / 1000; end

local function wait_response(timeout)
    local t_end = now_s() + timeout;
    while ((not state.response_seen) and (not state.interrupted) and now_s() < t_end) do
        coroutine.sleep(RESP_POLL);
    end
    return state.response_seen and not state.interrupted;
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
-- warp_seq is bumped by every attempt and by /dw reset|unlock or the watchdog. A warp task whose seq is no longer
-- current has been taken over and stops at its next wait without touching anything: only one attempt ever
-- drives the shared state. (A stale attempt left running beside its own retry would cancel the retry's menu
-- server-side and clear busy under it, so the retry never got through.)
local warp_seq  = 0;
local retry_gen = 0;  -- bumped when a retry chain ends or a new command replaces it: drops a queued retry
local run_warp;

-- The retry chain is over: the warp went through, failed for good, or a new command / reset replaced it.
end_chain = function()
    retry_gen = retry_gen + 1;
    state.retry_pending = false;
    state.retries   = 0;
    state.last_plan = nil;
    state.chain_npc = nil;
end

-- Auto-retry (ported from IncessantVoid): on a failed, skipped or interrupted warp, re-fire the same plan after
-- RETRY_DELAY, up to MAX_RETRIES times. One retry is queued at a time, and it is never dropped silently.
schedule_retry = function(reason)
    local plan = state.last_plan;
    if (plan == nil) then return false; end
    if (state.retry_pending) then return true; end  -- the same failure reported twice
    if (state.retries >= MAX_RETRIES) then
        warn(('Warp failed after %d retries.'):format(MAX_RETRIES));
        end_chain();
        return false;
    end
    state.retries       = state.retries + 1;
    state.retry_pending = true;
    local gen = retry_gen;
    warn(('%s - retrying [%d/%d]...'):format(reason, state.retries, MAX_RETRIES));
    ashita.tasks.once(RETRY_DELAY, function()
        local t_end = now_s() + BUSY_WATCHDOG;
        while ((state.busy or sw.active()) and retry_gen == gen and now_s() < t_end) do
            coroutine.sleep(0.1);
        end
        if (retry_gen ~= gen) then return; end  -- reset or a new warp command since
        state.retry_pending = false;
        if (state.busy or sw.active()) then
            warn('Retry dropped: another warp is still running.');
            end_chain();
            return;
        end
        run_warp(plan);
    end);
    return true;
end

run_warp = function(plan)
    state.busy        = true;
    state.last_plan   = plan;
    state.in_event    = false;
    state.interrupted = false;
    warp_seq = warp_seq + 1;
    local my_seq = warp_seq;

    -- Hard ceiling: if the task dies or stalls, do not leave the box busy AND event-locked forever.
    ashita.tasks.once(BUSY_WATCHDOG, function()
        if (state.busy and warp_seq == my_seq) then
            warn('Warp task stalled - force clearing.');
            warp_seq = warp_seq + 1;  -- the stalled task must not touch anything if it ever wakes up
            full_release(nil);
            state.awaiting   = false;
            state.block_menu = false;
            state.busy       = false;
            end_chain();
        end
    end);

    local function stale() return warp_seq ~= my_seq; end

    -- Call after every wait. True when this attempt must stop: it was taken over (touch nothing), or the
    -- server cancelled its event mid-warp ("Event skipped", e.g. a monster hit us). Then send no more steps:
    -- release our side and queue one retry of the same plan.
    local function stopped(menu)
        if (stale()) then return true; end
        if (not state.interrupted) then return false; end
        state.interrupted = false;
        full_release(menu);
        state.awaiting      = false;
        state.block_menu    = false;
        state.response_seen = false;
        state.busy          = false;
        schedule_retry('Warp interrupted');
        return true;
    end

    -- enter/exit zone the box out. If the issuer zones first, followers on /follow lose their target
    -- and keep running. So the issuer waits for nearby party members to leave the zone, then fires.
    local zoner = (plan.kind == 'enter' or plan.kind == 'exit');
    local wz    = player_zone();
    local watch = (zoner and state.local_issue and state.relayed) and nearby_followers(wz) or nil;
    if (watch ~= nil and #watch == 0) then watch = nil; end

    ashita.tasks.once((watch ~= nil) and 0 or stagger_delay(), function()
        if (stale()) then return; end
        if (watch ~= nil) then
            local t0 = now_s();
            local waited = 0;
            while (waited < ISSUER_WAIT_MAX) do
                local left = 0;
                for _, sid in ipairs(watch) do
                    if (follower_present(sid, wz)) then left = left + 1; end
                end
                if (left == 0) then break; end
                coroutine.sleep(POKE_POLL);
                if (stale()) then return; end
                waited = now_s() - t0;
            end
            if (waited >= ISSUER_WAIT_MAX) then
                warn('Not all followers zoned in time; going anyway.');
            end
            coroutine.sleep(D_ISSUER_GRACE);
            if (stale()) then return; end
        end

        -- 0) Already standing on the pad? Do not poke at all.
        --    The menu-time guards below still exist as a backstop, but every one of them has to
        --    open an event first; not opening it is strictly safer.
        do
            local pd;
            if (plan.kind == 'direct') then
                local zk0 = zonekey(player_zone());
                pd = zk0 and DEST[zk0] and DEST[zk0][plan.key];
            elseif (plan.kind == 'so_device') then
                pd = DEST.sortie[plan.dkey];
            end
            if (pd and at_dest(pd)) then
                warn('Already at ' .. (pd.name or 'that destination') .. '.');
                state.busy = false;
                end_chain();
                return;
            end
        end

        -- 1) Find the NPC.
        local id, index = find_npc(plan.names, plan.range);
        if (id == nil) then
            abort(((state.retries > 0) and 'Retry stopped: no usable NPC within range. Stand next to ' or 'No usable NPC within range. Stand next to ')
                .. (plan.what or 'the vortex/conflux') .. '.', false);
            return;
        end
        -- A retry redoes the warp from the NPC it started at. At a different one the interrupted attempt already
        -- moved us (or we walked off), and firing again would take a port/back warp one step further.
        if (state.retries > 0 and state.chain_npc ~= nil and id ~= state.chain_npc) then
            abort('Retry stopped: a different warp NPC is nearest now, so the interrupted warp likely went through.', false);
            return;
        end
        state.chain_npc = id;

        -- 2) Poke and await the menu.
        state.awaiting   = true;
        state.poke_id    = id;
        state.block_menu = true;
        state.menu_id, state.npc_id, state.npc_index = nil, nil, nil;
        state.so_orig, state.so_param_c = nil, nil;

        local repoked = false;
        local t0 = now_s();
        p_poke(id, index);
        while (state.awaiting and (now_s() - t0) < POKE_TIMEOUT) do
            coroutine.sleep(POKE_POLL);
            if (stale()) then return; end
            if (not repoked and (now_s() - t0) >= (POKE_TIMEOUT * 0.5) and state.awaiting) then
                repoked = true;
                p_poke(id, index);
            end
        end
        if (stopped(state.menu_id)) then return; end

        if (state.awaiting) then
            state.awaiting = false;
            abort('Timed out waiting for the NPC menu.', false, 'No NPC menu');
            return;
        end

        local zone = player_zone();
        local nid, nidx, menu = state.npc_id, state.npc_index, state.menu_id;

        if (nid == nil or menu == nil) then
            abort('Warp sequence interrupted or missing menu data.', false, 'Interrupted warp');
            return;
        end

        -- 3) Enter / exit: two-step option confirm with a real zone change.
        if (plan.kind == 'enter' or plan.kind == 'exit') then
            log((plan.kind == 'enter') and 'Entering Limbus...' or 'Exiting Limbus...');
            p_update_request(player_index());
            p_event_option(nid, nidx, zone, menu, 0, true);
            coroutine.sleep(D_ENTER_GAP);
            if (stopped(menu)) then return; end
            p_event_option(nid, nidx, zone, menu, 1, false);
            state.block_menu = false;
            state.in_event   = false;
            end_chain();
            ashita.tasks.once(2.0, function() if (not stale()) then state.busy = false; end end);
            -- If the zone change never happened (server refused: no item, party check, etc.) the
            -- event is still open server-side and the menu we blocked never reached the client.
            -- Unwedge instead of leaving the box frozen. server_release() self-cancels on a zone
            -- mismatch, so this is a no-op when the warp did work.
            local z0 = zone;
            ashita.tasks.once(6.0, function()
                if (not state.busy and player_zone() == z0) then
                    full_release(menu);
                end
            end);
            return;
        end

        -- 4) Floor warps need a resolved destination from the live menu id.
        local zk = zonekey(zone);
        if (zk == nil) then
            abort('Not inside Limbus.', true);
            return;
        end

        -- Odyssey: detect sheol from the NPC id, then resolve within it.
        if (plan.kind == 'od_conflux' or plan.kind == 'od_trans') then
            local sheol = odyssey_sheol(nid);
            if (sheol == nil) then
                abort('Could not identify the Sheol from NPC id ' .. tostring(nid) .. '.', true);
                return;
            end
            local dtab = DEST.odyssey[sheol];
            local dest;
            if (plan.kind == 'od_conflux') then
                if (menu < 1000 or menu > 1011) then
                    abort('Stand at a Veridical Conflux to use port.', true);
                    return;
                end
                dest = dtab[OD_CONFLUX_PAIR[menu] or ''];
            else
                if (menu < 1020 or menu > 1022) then
                    abort('Stand at a Translocator to warp 1/2/3.', true);
                    return;
                end
                dest = dtab[OD_TRANS[plan.tnum] or ''];
            end
            if (dest == nil) then
                abort('No such destination in Sheol ' .. sheol:upper() .. '.', true);
                return;
            end
            if (dest.menu == menu or at_dest(dest)) then
                abort('Already at ' .. dest.name .. '.', true);
                return;
            end
            -- Odyssey sequence differs from Limbus/Sortie: no 0x05B view-options step.
            -- NOTE: superwarp uses NO ack-wait here and a fixed 1.5s 5C->5B gap (it found waiting on
            -- the Odyssey server response unreliable); we gate with a tight 0.5s cap instead. If
            -- Odyssey warps ever act flaky, raise RESP_TIMEOUT_OD or floor this gap toward ~1.5s.
            log('Warping to ' .. dest.name .. '.');
            p_update_request(player_index());
            state.response_seen = false;  -- arm before the move request
            p_zone_move(nid, nidx, zone, menu, dest);
            wait_response(RESP_TIMEOUT_OD);
            if (stopped(menu)) then return; end
            state.response_seen = false;  -- arm before the completion option
            p_event_option(nid, nidx, zone, menu, dest.opt, false);
            local od_acked = wait_response(RESP_TIMEOUT_OD);
            if (stopped(menu)) then return; end
            if (not od_acked) then
                server_release();          -- completion unacked: do not leave the event open
                menu_release(menu);
            end
            state.in_event = false;
            p_update_request(player_index());  -- trailing position re-sync
            coroutine.sleep(D_DONE_GRACE);
            if (stale()) then return; end
            state.block_menu = false;
            state.busy = false;
            if (not od_acked) then schedule_retry('No server response'); else end_chain(); end
            return;
        end

        --   Destination is resolved from the live menu id, plus origination/difficulty read
        --   from the menu packet's Menu Parameters (state.so_orig / state.so_param_c).
        if (plan.kind == 'so_device' or plan.kind == 'so_port'
            or plan.kind == 'so_aminon' or plan.kind == 'so_repop') then
            if (not SORTIE_ZONES[zone]) then
                abort('Not inside Sortie.', true);
                return;
            end
            local orig = state.so_orig;
            local pc   = state.so_param_c or 0;

            -- repop: rematerialize monsters (devices 1001-1004, basement bitzers 1014-1017).
            if (plan.kind == 'so_repop') then
                local dev = (menu >= 1001 and menu <= 1004);
                local bas = (menu >= 1014 and menu <= 1017);
                if (not dev and not bas) then
                    abort('Rematerialize only works at devices or basement bitzers.', true);
                    return;
                end
                -- device checks bit37 (0x20), basement bitzer checks bit36 (0x10), both in byte 0x0C
                -- (confirmed vs superwarp: rematerialization_checker 36, +1 for devices).
                local avail;
                if (dev) then avail = (bit.band(pc, 0x20) == 0);
                else          avail = (bit.band(pc, 0x10) == 0); end
                if (not avail) then
                    warn('Rematerialization is not possible yet.');
                    p_event_option(nid, nidx, zone, menu, 0, false, 16384);  -- cancel menu (server)
                    general_release();                                       -- and release the client
                    menu_release(menu);
                    state.block_menu = false;
                    end_chain();
                    ashita.tasks.once(1.0, function() if (not stale()) then state.busy = false; end end);
                    return;
                end
                log('Rematerializing monsters...');
                -- wait for the server to ack the rematerialize selection before re-syncing.
                state.response_seen = false;  -- arm before the option
                p_event_option(nid, nidx, zone, menu, dev and 6 or 9, false);
                local remat_acked = wait_response(RESP_TIMEOUT);
                if (stopped(menu)) then return; end
                if (not remat_acked) then
                    server_release();
                    menu_release(menu);
                end
                state.in_event = false;
                p_update_request(player_index());
                coroutine.sleep(D_DONE_GRACE);
                if (stale()) then return; end
                state.block_menu = false;
                state.busy = false;
                end_chain();
                return;
            end

            -- Resolve the destination key for device / aminon / port.
            local dkey, spawn_trigger;
            if (plan.kind == 'so_device') then
                if (menu < 1000 or menu > 1004) then
                    abort('Stand at a Diaphanous Device to use the device command.', true);
                    return;
                end
                dkey = plan.dkey;
                if (SO_DEVICE_MENU[dkey] == menu or at_dest(DEST.sortie[dkey])) then  -- already-at-location guard
                    abort('Already at ' .. (DEST.sortie[dkey] and DEST.sortie[dkey].name or 'that device') .. '.', true);
                    return;
                end
            elseif (plan.kind == 'so_aminon') then
                if (menu ~= 1022) then
                    abort('Use normal/hard at Aminon\'s gadget.', true);
                    return;
                end
                -- difficulty locks instance-wide once any member sets it. Honor the live
                -- bit (pc) over the typed command so a cross-grained normal/hard still warps to
                -- the valid chamber instead of a dead option index (matches superwarp). pc: 0 =
                -- Normal locked, 2 = Hard locked, 1 = unset (the typed command sets it).
                if (pc == 0) then
                    if (plan.diff == 'hard') then log('Hard unavailable this instance (Normal already set); warping Normal.'); end
                    dkey = 'aminon_';
                elseif (pc == 2) then
                    if (plan.diff == 'normal') then log('Normal unavailable this instance (Hard already set); warping Hard.'); end
                    dkey = 'aminon_h';
                else
                    dkey = (plan.diff == 'hard') and 'aminon_h' or 'aminon_';
                end
            else -- so_port
                if (menu >= 1000 and menu <= 1004) then
                    abort('Use the device command for devices.', true);
                    return;
                elseif (menu >= 1010 and menu <= 1017) then
                    dkey = SO_BITZER_PAIR[menu];
                    spawn_trigger = (menu >= 1010 and menu <= 1013);  -- basement bitzers fire a spawn trigger
                elseif (menu >= 1005 and menu <= 1008) or (menu >= 1018 and menu <= 1021) then
                    dkey = 'gadget_';                  -- every gadget warps to the single hub
                elseif (menu == 1009) then
                    if (orig == nil or SO_GADGET_BY_ORIG[orig] == nil) then
                        abort('Could not tell which gadget you came from.', true);
                        return;
                    end
                    dkey = SO_GADGET_BY_ORIG[orig];    -- hub -> the gadget you arrived from
                elseif (menu == 1023 and orig == 14) then
                    dkey = 'gadget_q';
                elseif (menu == 1022) then
                    if (pc == 0) then dkey = 'aminon_';
                    elseif (pc == 2) then dkey = 'aminon_h';
                    else
                        abort('Set difficulty first with normal/hard.', true);
                        return;
                    end
                end
            end

            local dest = dkey and DEST.sortie[dkey];
            if (dest == nil) then
                abort('Could not resolve a Sortie destination from menu ' .. tostring(menu) .. '.', true);
                return;
            end

            -- Fire the Sortie sequence: 0x016 / 0x05B(100) / 0x05C / 0x05B(101) / final 0x05B.
            log('Warping to ' .. dest.name .. '.');
            p_update_request(player_index());
            state.response_seen = false;  -- arm before the options (superwarp waits for this reply)
            p_event_option(nid, nidx, zone, menu, 100, true);
            wait_response(OPT_REPLY_MAX);
            if (stopped(menu)) then return; end
            -- wait for the server to ack the move request before continuing.
            state.response_seen = false;  -- arm before the move request
            p_zone_move(nid, nidx, zone, menu, dest);
            wait_response(RESP_TIMEOUT);
            if (stopped(menu)) then return; end
            state.response_seen = false;  -- arm before the 0x05B(101) step
            p_event_option(nid, nidx, zone, menu, 101, true);
            -- menu 1013 keeps a deliberate long fixed delay here -- that's a casket-timing
            -- workaround (stops casket #H1 popping early), NOT a server-ack wait. Everything
            -- else gates on the server's response.
            local so_acked;
            if (menu == 1013) then
                coroutine.sleep(D_SO_COMPLETE_LONG);
                so_acked = true;   -- fixed casket-timing delay, not an ack wait
            else
                so_acked = wait_response(RESP_TIMEOUT);
            end
            if (stopped(menu)) then return; end
            state.response_seen = false;  -- arm before the final option
            if (spawn_trigger) then
                p_event_option(nid, nidx, zone, menu, dest.opt, false);  -- basement-bitzer spawn trigger: opt = unknown1 (confirmed vs superwarp)
            else
                p_event_option(nid, nidx, zone, menu, 101, false);
            end
            local so_final = wait_response(RESP_TIMEOUT);
            if (stopped(menu)) then return; end
            if (not so_final or not so_acked) then
                -- Same safeguard as the Limbus path: an unacked completion leaves the event open
                -- server-side and the box locked. Re-clear it.
                server_release();
                menu_release(menu);
            end
            state.in_event = false;
            coroutine.sleep(D_DONE_GRACE);
            if (stale()) then return; end
            state.block_menu = false;
            state.busy = false;
            if (not so_final or not so_acked) then schedule_retry('No server response'); else end_chain(); end
            return;
        end

        local dest;
        if (plan.kind == 'direct') then
            dest = DEST[zk][plan.key];
            if (dest == nil) then
                abort('Unknown floor for this zone: ' .. tostring(plan.key), true);
                return;
            end
            if (not cross_tower_ok(zone, menu, dest.menu)) then
                abort('Cannot warp to other towers from here (return to the entrance first).', true);
                return;
            end
        else -- 'port' / 'back'
            local mapp = (plan.kind == 'port') and PORT[zone] or BACK[zone];
            local key  = mapp and mapp[menu];
            dest = key and DEST[zk][key];
            if (dest == nil) then
                abort('Could not resolve the ' .. plan.kind .. ' destination from menu ' .. tostring(menu) .. '.', true);
                return;
            end
        end

        if (dest.menu == menu or at_dest(dest)) then
            abort('Already at ' .. dest.name .. '.', true);
            return;
        end

        -- 5) Send the same-zone warp. Each step after the 0x016 sync waits for the server's reply.
        log('Warping to ' .. dest.name .. '.');
        p_update_request(player_index());
        state.response_seen = false;  -- arm before the options (superwarp waits for this reply)
        p_event_option(nid, nidx, zone, menu, 100, true);
        wait_response(OPT_REPLY_MAX);
        if (stopped(menu)) then return; end
        state.response_seen = false;  -- arm before the move request
        p_zone_move(nid, nidx, zone, menu, dest);
        wait_response(RESP_TIMEOUT);
        if (stopped(menu)) then return; end
        state.response_seen = false;  -- arm before the completion option
        p_event_option(nid, nidx, zone, menu, dest.opt, false);
        local acked = wait_response(RESP_TIMEOUT);
        if (stopped(menu)) then return; end
        if (not acked) then
            -- Safeguard (mirrors superwarp's limbus state-check): the move can still go through
            -- while the completion goes unacked -- e.g. interrupted by taking damage mid-warp --
            -- leaving the SOURCE floor event locked server-side: missing floor data-bar and a dead
            -- destination transporter. Re-clear the server event so the next poke isn't blocked.
            server_release();
            menu_release(menu);
        end
        state.in_event = false;
        coroutine.sleep(D_DONE_GRACE);
        if (stale()) then return; end
        state.block_menu = false;
        state.busy = false;
        if (not acked) then schedule_retry('No server response'); else end_chain(); end
    end);
end

----------------------------------------------------------------------------------------------------
-- Command parsing
----------------------------------------------------------------------------------------------------
local function show_help()
    log('DecentWarp: /dw shows this help. Warp with /lb, /od, /so.');
	log('  reset           - forcefully reset the addon state if it gets stuck');
    log('  unlock          - clear a SERVER-side event lock (after an interrupted warp)');
    log('  (warping to a pad you are already standing on is now a no-op, not a lock)');
    log(('  Failed/skipped warps auto-retry up to %d times (%.1fs apart).'):format(MAX_RETRIES, RETRY_DELAY));
    log('Limbus warp commands (/lb or /limbus):');
    log('  enter           - zone into Limbus (stand at the entrance Swirling Vortex)');
    log('  exit            - leave Apollyon (stand at the Radiant Aureole)');
    log('  port            - advance one floor (or back to the entrance)');
    log('  back            - retreat one floor');
    log('  <floor>         - direct: e.g. nw1, se3, n7, c4, cn, e (entrance)');
    log('Odyssey commands (/od or /odyssey):');
    log('  port            - warp to the paired Conflux (the other side)');
    log('  1 | 2 | 3       - warp to Translocator #1/#2/#3 in this Sheol');
    log('Sortie commands (/so or /sortie):');
    log('  port            - smart warp (gadget hub <-> gadget, bitzer pair, Aminon)');
    log('  device <s|a|b|c|d> - warp to a Diaphanous Device');
    log('  normal | hard   - set Aminon difficulty (at Aminon\'s gadget)');
    log('  repop           - rematerialize monsters (devices / basement bitzers)');
    log('Other warps (/sw <system> ...), superwarp syntax with fuzzy zone names:');
    log('  hp | wp | sg | pw | un | ew | ab | po | vw | ca | in | we | mg | ds | to | spd');
    log('  e.g. /sw hp jeuno 1, /sw wp ... , /sw ew enter, /sw ab enter, /sw hp missing');
    log('  /sw <zone>       - use the nearest warp NPC (e.g. at a homepoint: /sw boyahda)');
    log('  /sw              - smart: enter/exit/return at the nearest warp NPC');
    log('  /sw help         - full per-system help');
    log('  /uw ...          - Uberwarp syntax works too (/uw help)');
    log('Windower superwarp parity: /sw so|se <s/a/b/c/d or 0-4|port|normal|hard|repop>,');
    log('  /sw od|ody <1-3|port>, /sw li|te|ap <floor|port|back|enter|exit>, /sw order;');
    log('  smart /sw, /sw 1, /sw b, /sw nw1, /sw port inside Sortie/Odyssey/Limbus.');
    log('  aliases          - edit aliases.lua (e.g. /sw eastah), then /addon reload decentwarp');
    log('  /sw reset|cancel - cancel a /sw warp and release the menu');
    log('  /sw default      - toggle homepoint defaults (Legacy / New)');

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

----------------------------------------------------------------------------------------------------
-- Uberwarp syntax (/uw, /uberwarp) translated onto /sw, so Uberwarp macros/aliases keep working.
----------------------------------------------------------------------------------------------------
local UW_SAME = { hp = 'hp', wp = 'wp', sg = 'sg', pw = 'pw', ab = 'ab', aw = 'ab', uc = 'un', ep = 'ew', rp = 'po' };
local UW_NONE = {
    ea = 'Al\'Taieu entry (ea)', cw = 'Adoulin crystal warp (cw)', sa = 'scalable areas (sa)',
    cu = 'castoff points (cu)',   cp = 'castoff points (cp)',
};

local function show_uw_help()
    log('Uberwarp syntax (/uw) runs through DecentWarp /sw:');
    log('  ad [zone] or [zone] -> /sw [zone]   (nearest warp NPC)');
    log('  hp wp sg pw ab -> same     uc -> un   ep -> ew   rp -> po   aw -> ab');
    log('  ev -> /sw ew domain        ae -> /sw ab enter');
    log('  ee -> /sw ew enter (outside escha) / ew exit (inside escha)');
    log('  CHECK -> missing           reset -> /sw reset');
    log('  Not supported: ea, cw, sa, cu, cp, NOWARP (no verified packet data).');
end

-- Returns a /sw argument list, or nil plus a message ('help' = show help).
local function uw_to_sw(args)
    local sys  = args[2] and args[2]:lower() or 'ad';
    local rest = {};
    for i = 3, #args do
        local a = args[i];
        if (a:upper() == 'NOWARP') then
            return nil, 'NOWARP is not supported (superwarp\'s domain always warps after getting Elvorseal).';
        end
        rest[#rest + 1] = (a:upper() == 'CHECK') and 'missing' or a;
    end
    local out = { '/sw' };
    local function add(...) for _, v in ipairs({ ... }) do out[#out + 1] = v; end end
    if (sys == 'help' or sys == '?') then return nil, 'help'; end
    if (sys == 'reset' or sys == 'cancel') then add('reset'); return out; end
    if (UW_NONE[sys]) then return nil, UW_NONE[sys] .. ' is not supported (no verified packet data).'; end
    if (sys == 'ad') then
        add(unpack(rest));
    elseif (UW_SAME[sys]) then
        add(UW_SAME[sys], unpack(rest));
    elseif (sys == 'ev') then
        add('ew', 'domain');
    elseif (sys == 'ae') then
        add('ab', 'enter');
    elseif (sys == 'ee') then
        local z  = player_zone();
        local ez = sw.maps.escha and sw.maps.escha.escha_zones;
        if (z == 33) then return nil, 'Exiting Al\'Taieu (ee) is not supported (no verified packet data).'; end
        add('ew', (ez and ez:contains(z)) and 'exit' or 'enter');
    else
        -- Not a system name: treat as a zone, same as /uw ad <zone>.
        add(args[2], unpack(rest));
    end
    return out;
end

----------------------------------------------------------------------------------------------------
-- Windower superwarp parity: /sw so|se, /sw od|ody|oy, /sw li|te|ap and the smart /sw inside
-- Sortie / Odyssey / Limbus are translated onto DecentWarp's /so /od /lb handlers.
-- Semantics follow AkadenTK/superwarp (superwarp.lua handle_warp/smart_command, map/sortie.lua,
-- map/odyssey.lua, map/limbus.lua).
----------------------------------------------------------------------------------------------------
local SWP_SO = { so = true, se = true };
local SWP_OD = { od = true, ody = true, oy = true };
local SWP_LB = { li = true, te = true, ap = true, lb = true };
local SWP_ALL   = { all = true, ['@all'] = true, party = true, ['@party'] = true };
local SWP_SO_DEV = { ['0'] = 's', ['1'] = 'a', ['2'] = 'b', ['3'] = 'c', ['4'] = 'd',
                     s = 's', a = 'a', b = 'b', c = 'c', d = 'd' };
-- map/sortie.lua temp_item_ids
local SO_SHARD    = { B = 9907, C = 9908, E = 9910, F = 9911, G = 9912, H = 9913 };
local SO_FRAG_D   = 9917;
local swp_reverse_order = false;   -- superwarp "sw order" (ABC vs CBA)

local function has_temp_item(id)
    local inv = AshitaCore:GetMemoryManager():GetInventory();
    for i = 0, inv:GetContainerCountMax(3) - 1 do   -- container 3 = temporary items
        local it = inv:GetContainerItem(3, i);
        if (it ~= nil and it.Id == id) then return true; end
    end
    return false;
end

-- superwarp sortie auto_select_sub_zone (no device given)
local function so_auto_device()
    if (has_temp_item(SO_SHARD.G)) then return 'c'; end
    if (has_temp_item(SO_SHARD.F)) then return 'b'; end
    if (has_temp_item(SO_SHARD.E)) then return 'a'; end
    if (has_temp_item(SO_SHARD.H)) then return 'd'; end
    local job = AshitaCore:GetMemoryManager():GetPlayer():GetMainJob();
    if (job == 17 and not has_temp_item(SO_SHARD.B)) then return 'b'; end                     -- COR
    if ((job == 21 or job == 19) and not has_temp_item(SO_SHARD.C)) then return 'c'; end      -- GEO / DNC
    if (swp_reverse_order and has_temp_item(SO_FRAG_D)) then return 'c'; end
    return 's';
end

local function swp_strip(rest)
    local r = {};
    for _, v in ipairs(rest) do r[#r + 1] = v; end
    if (r[1] and (r[1]:lower() == 'warp' or r[1]:lower() == 'w')) then table.remove(r, 1); end
    -- superwarp: all/@all/party/@party always; a/p only when another arg follows
    local f = r[1] and r[1]:lower();
    if (f and (SWP_ALL[f] or ((f == 'a' or f == 'p') and r[2] ~= nil))) then
        return nil, 'all/party is Windower IPC; on Ashita use Multisend: /ms send /sw ...';
    end
    return r;
end

local function swp_sortie(r)
    local first = r[1] and r[1]:lower() or '';
    if (first == 'port' or first == 'normal' or first == 'hard' or first == 'repop') then
        return { '/so', first };
    end
    local last = r[#r] and r[#r]:lower():gsub('^#', '') or '';
    local dev  = SWP_SO_DEV[last] or so_auto_device();
    return { '/so', 'device', dev };
end

local function swp_odyssey(r)
    local first = r[1] and r[1]:lower() or '';
    if (first == 'port') then return { '/od', 'port' }; end
    if (first == 'exit') then return nil, 'Odyssey exit (Otherworldly Vortex) is not ported yet.'; end
    local last = r[#r] and r[#r]:lower() or '';
    if (last == '1' or last == '2' or last == '3') then return { '/od', last }; end
    return nil, 'Odyssey: 1/2/3 (translocator) or port.';
end

local function swp_limbus(r)
    local first = r[1] and r[1]:lower() or '';
    if (first == 'port' or first == 'back' or first == 'enter' or first == 'exit') then
        return { '/lb', first };
    end
    if (first == 'next' or first == 'random') then
        return nil, 'Limbus ' .. first .. ' (floor-data tracking) is not ported yet. Use port/back or a floor (nw1, se3, n2...).';
    end
    local last = r[#r];
    if (last) then return { '/lb', last }; end
    return nil, 'Limbus: floor (nw1/se3/n2/...), port, back, enter or exit.';
end

local function nearest_name(nameset, range)
    local _, idx = find_npc(nameset, range);
    if (idx == nil) then return nil; end
    return AshitaCore:GetMemoryManager():GetEntity():GetName(idx);
end

-- Returns native args, or nil + message, or false (not a Sortie/Odyssey/Limbus command).
local function sw_parity(args)
    local sys = args[2] and args[2]:lower() or '';
    local rest = {};
    for i = 3, #args do rest[#rest + 1] = args[i]; end
    local tr = SWP_SO[sys] and swp_sortie or SWP_OD[sys] and swp_odyssey or SWP_LB[sys] and swp_limbus;
    if (tr) then
        local r, msg = swp_strip(rest);
        if (r == nil) then return nil, msg; end
        return tr(r);
    end

    -- a real /sw system name (hp, wp, ...) or missing keeps going to the /sw engine
    if (sys == 'missing' or sw.map_by_short(sys) ~= nil) then return false; end

    -- smart /sw [args] inside Sortie / Odyssey / Limbus (superwarp the_superwarp + smart_command)
    local zone = player_zone();
    local zk   = zonekey(zone);
    local r = {};
    for i = 2, #args do r[#r + 1] = args[i]; end
    if (zk == 'sortie') then
        if (#r == 1 and r[1]:lower() == 'a') then r[1] = '#a'; end   -- superwarp: bare "a" in Sortie = device A
        local r2, msg = swp_strip(r);
        if (r2 == nil) then return nil, msg; end
        if (#r2 == 1 and r2[1]:lower() == 'p') then return nil, 'all/party is Windower IPC; on Ashita use Multisend: /ms send /sw ...'; end
        if (#r2 > 0) then return swp_sortie(r2); end
        local n = nearest_name({ ['Diaphanous Device'] = true, ['Diaphanous Bitzer'] = true, ['Diaphanous Gadget'] = true }, SEARCH_RANGE_SO);
        if (n == nil) then return nil, 'No Diaphanous objects nearby.'; end
        if (n:find('Device', 1, true)) then return { '/so', 'device', so_auto_device() }; end
        if (n:find('?', 1, true)) then return { '/so', 'normal' }; end
        return { '/so', 'port' };
    elseif (zk == 'odyssey') then
        local r2, msg = swp_strip(r);
        if (r2 == nil) then return nil, msg; end
        if (#r2 > 0) then return swp_odyssey(r2); end
        local n = nearest_name({ ['Translocator'] = true, ['Veridical Conflux'] = true, ['Otherworldly Vortex'] = true });
        if (n == nil) then return nil, 'No Odyssey warp NPCs nearby.'; end
        if (n:find('Conflux', 1, true)) then return { '/od', 'port' }; end
        if (n:find('Vortex', 1, true)) then return nil, 'Odyssey exit (Otherworldly Vortex) is not ported yet.'; end
        return nil, 'At a Translocator: /sw 1, /sw 2 or /sw 3.';
    elseif (zk == 'apollyon' or zk == 'temenos') then
        local r2, msg = swp_strip(r);
        if (r2 == nil) then return nil, msg; end
        if (#r2 > 0) then return swp_limbus(r2); end
        if (nearest_name(NPC_EXIT)) then return { '/lb', 'exit' }; end
        return nil, 'Limbus next (floor-data tracking) is not ported yet. Use /sw port, /sw back or /sw <floor>.';
    elseif (zone == 33 and #r == 0 and nearest_name(NPC_ENTER)) then
        return { '/lb', 'enter' };
    end
    local f = r[1] and r[1]:lower();
    if (f and (SWP_ALL[f] or (#r == 1 and (f == 'a' or f == 'p')))) then
        return nil, 'all/party is Windower IPC; on Ashita use Multisend: /ms send /sw ...';
    end
    return false;
end

ashita.events.register('command', 'command_cb', function(e)
    local args = e.command:args();
    if (#args == 0 or not args[1]:any('/dw', '/decentwarp', '/lb', '/limbus', '/od', '/odyssey', '/so', '/sortie', '/sw', '/superwarp', '/uw', '/uberwarp')) then
        return;
    end
    e.blocked = true;
    -- Ashita CommandMode: Typed = 1, Macro = 2; Multisend relays via QueueCommand(0 or -1).
    state.relayed = (e.mode ~= nil and e.mode <= 0);

    -- Auto-translate tags -> plain text before parsing (superwarp: windower.convert_auto_trans).
    -- Raw tags are binary; lowercasing them corrupts the tag and fuzzy-matching them picks garbage.
    if (args[1]:any('/sw', '/superwarp', '/uw', '/uberwarp')) then
        -- Pad each tag (0xFD ... 0xFD) with spaces first: "[Kamihr Drifts]4" must become "Kamihr Drifts 4".
        local AT   = string.char(0xFD);
        local line = e.command:gsub(AT .. '[^' .. AT .. ']*' .. AT, ' %0 ');
        local okat, conv = pcall(function()
            return AshitaCore:GetChatManager():ParseAutoTranslate(line, false);
        end);
        if (okat and type(conv) == 'string' and conv ~= '') then
            conv = conv:gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '');
            args = conv:args();
        end
    end

    if (args[1]:any('/uw', '/uberwarp')) then
        local out, msg = uw_to_sw(args);
        if (out == nil) then
            if (msg == 'help') then show_uw_help(); else warn(msg); end
            return;
        end
        args = out;
    end

    -- Windower parity: Sortie / Odyssey / Limbus through /sw land on /so /od /lb below.
    if (args[1]:any('/sw', '/superwarp')) then
        local sys0 = args[2] and args[2]:lower() or '';
        if (sys0 == 'order') then
            swp_reverse_order = not swp_reverse_order;
            log('Sortie smart order: ' .. (swp_reverse_order and 'CBA' or 'ABC'));
            return;
        end
        if (not (sys0 == 'help' or sys0 == '?' or sys0 == 'reset' or sys0 == 'cancel' or sys0 == 'debug' or sys0 == 'default' or sys0 == 'hpdefault')) then
            local native, msg = sw_parity(args);
            if (native == nil) then warn(msg); return; end
            if (native) then args = native; end
        end
    end

    -- /sw: superwarp-style systems (homepoints, waypoints, survival guides, escha, abyssea, ...)
    if (args[1]:any('/sw', '/superwarp')) then
        local sys = args[2] and args[2]:lower() or 'smart';
        if (sys == 'help' or sys == '?') then
            sw.help();
            return;
        end
        if (sys == 'reset' or sys == 'cancel') then
            sw.reset(false);
            return;
        end
        if (sys == 'default' or sys == 'hpdefault') then
            sw.settings.hp_legacy_defaults = not sw.settings.hp_legacy_defaults;
            log('/sw homepoint defaults: ' .. (sw.settings.hp_legacy_defaults and 'Legacy (first homepoint)' or 'New (popular homepoint per zone)'));
            return;
        end
        if (sys == 'debug') then
            sw.settings.debug = not sw.settings.debug;
            log('/sw debug ' .. (sw.settings.debug and 'on' or 'off'));
            return;
        end
        if (state.busy or sw.active()) then
            warn('A warp is already in progress.');
            return;
        end
        state.local_issue = is_foreground();
        end_chain();   -- drop any queued /lb /od /so retry: it must not replay an old plan under this warp
        if (sw.map_by_short(sys) == nil) then
            -- superwarp smart command: "/sw <zone>" or bare "/sw" -> system of the nearest warp NPC
            local rest = {};
            for i = 2, #args do rest[#rest + 1] = args[i]; end
            ashita.tasks.once(stagger_delay(), function() sw.smart(rest); end);
            return;
        end
        local rest = {};
        for i = 3, #args do rest[#rest + 1] = args[i]; end
        ashita.tasks.once(stagger_delay(), function() sw.command(sys, rest); end);
        return;
    end
    local is_dw = args[1]:any('/dw', '/decentwarp');  -- help front-door only; warps stay on /lb /od /so
    local is_od = args[1]:any('/od', '/odyssey');
    local is_so = args[1]:any('/so', '/sortie');

	-- /dw front-door: help for bare/help/?, but reset/unlock fall through to the handler below.
    if (#args < 2 or args[2]:any('help', '?') or (is_dw and not args[2]:any('reset', 'unlock'))) then
        show_help();
        return;
    end

    local sub = args[2]:lower();
    -- reset = full clear (also forgets the live poke ids); unlock = lighter (keeps them).
    -- Both also fire server_release(): general_release() only injects a client-side incoming
    -- 0x052, so if the SERVER stays event-locked after an interrupted warp, pokes time out
    -- forever until we replay a cancel-0x05B against the last captured menu.
    if (sub == 'reset' or sub == 'unlock') then
        warp_seq = warp_seq + 1;   -- a warp task still running stops at its next wait instead of fighting on
        state.busy        = false;
        state.awaiting    = false;
        state.block_menu  = false;
        state.interrupted = false;
        if (sub == 'reset') then
            state.poke_id    = nil;
            state.menu_id    = nil;
            state.npc_id     = nil;
            state.npc_index  = nil;
            state.so_orig    = nil;
            state.so_param_c = nil;
            end_chain();           -- also drops a queued retry
        end
        -- order mirrors superwarp's reset: client-side clears first, server cancel last.
        general_release();                  -- incoming generic event-end to the client UI
        menu_release(state.last_menu);      -- incoming menu-specific event-end (superwarp's release())
        local sent = server_release();      -- outgoing event-end to the SERVER (uses last-event snapshot)
        if (sent) then
            log((sub == 'reset' and 'State reset' or 'Unlock sent') .. ': server + client event-end fired.');
        else
            log('Cleared client UI; no stored event to cancel server-side. Zone or relog if still locked.');
        end
        return;
    end

    if (state.busy or sw.active()) then
        warn('A warp is already in progress.');
        return;
    end

    -- resolve window-focus identity only when a warp is actually about to dispatch
    -- (not on help/reset/busy), so non-warp commands skip the FFI calls.
    state.local_issue = is_foreground();
    end_chain();   -- a new command replaces any queued retry of the last one

    local zone = player_zone();
    local zk   = zonekey(zone); 

    if (is_od) then
        if (zk ~= 'odyssey') then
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

    -- Sortie dispatch.
    if (is_so) then
        if (zk ~= 'sortie') then
            warn('Not inside Sortie.');
            return;
        end
        if (sub == 'port' or sub == 'p') then
            run_warp({ kind = 'so_port', names = NPC_SO_PORT, range = SEARCH_RANGE_SO, what = 'a Diaphanous Gadget or Bitzer (port is in-sector, not the device floor)' });
            return;
        end
        -- superwarp form: /so s/a/b/c/d, /so #b, /so 0-4 (0=S 1=A 2=B 3=C 4=D). "/so d" alone = Device D.
        local sdev = SWP_SO_DEV[(sub:gsub('^#', ''))];
        if (sdev and not (sub == 'd' and args[3] ~= nil)) then
            run_warp({ kind = 'so_device', dkey = SO_DEVICE_BY_ARG[sdev], names = NPC_SO_DEVICE, range = SEARCH_RANGE_SO, what = 'a Diaphanous Device' });
            return;
        end
        if (sub == 'device' or sub == 'dev' or sub == 'd') then
            local a = args[3];
            a = a and a:lower() or 's';
            if (a:sub(1, 1) == '#') then a = a:sub(2); end
            local dkey = SO_DEVICE_BY_ARG[a];
            if (dkey == nil) then
                warn('Device must be s, a, b, c, or d.');
                return;
            end
            run_warp({ kind = 'so_device', dkey = dkey, names = NPC_SO_DEVICE, range = SEARCH_RANGE_SO, what = 'a Diaphanous Device' });
            return;
        end
        if (sub == 'normal' or sub == 'hard') then
            run_warp({ kind = 'so_aminon', diff = sub, names = NPC_SO_AMINON, range = SEARCH_RANGE_SO, what = 'Aminon\'s Diaphanous Gadget' });
            return;
        end
        if (sub == 'repop' or sub == 'remat') then
            run_warp({ kind = 'so_repop', names = NPC_SO_REPOP, range = SEARCH_RANGE_SO, what = 'a Diaphanous Device or basement Bitzer' });
            return;
        end
        warn('Sortie: use s/a/b/c/d or 0-4, port, device <s/a/b/c/d>, normal, hard, or repop.');
        return;
    end

    -- /lb from here. If we are standing in Odyssey or Sortie, redirect.
    if (zk == 'odyssey') then
        warn('You are in Odyssey. Use /od commands.');
        return;
    end
    if (zk == 'sortie') then
        warn('You are in Sortie. Use /so commands.');
        return;
    end

    if (sub == 'enter') then
        if (zk ~= nil) then
            warn('You are already inside Limbus.');
            return;
        end
        run_warp({ kind = 'enter', names = NPC_ENTER });
        return;
    end

    if (sub == 'exit') then
        if (zk == nil) then
            warn('Use exit from inside Limbus, at the Radiant Aureole.');
            return;
        end
        run_warp({ kind = 'exit', names = NPC_EXIT });
        return;
    end

    -- Everything else requires being inside a Limbus zone.
    if (zk == nil) then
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
--   The menu IS blocked (block_menu is set for every warp) so the client's own UI
--   doesn't fight our injected option/move packets; aborts call general_release().
----------------------------------------------------------------------------------------------------
ashita.events.register('packet_in', 'packet_in_cb', function(e)
    -- Server replies to an event update (XiPackets 0x052: clears the client's pending flag; superwarp
    -- waits on 0x052 / 0x05C / 0x05B-for-me per step). 0x052 mode 2 is an event cancel/skip, not a reply:
    -- from the server while our event is open, it means the warp was interrupted (superwarp's event-skip check).
    if (state.busy) then
        if (e.id == 0x05C) then
            state.response_seen = true;
        elseif (e.id == 0x052) then
            if (bit.band(struct.unpack('B', e.data_modified, 0x04 + 1), 0x0F) ~= 2) then
                state.response_seen = true;
            elseif (state.in_event and not e.injected) then
                state.interrupted = true;
            end
        elseif (e.id == 0x05B) then
            local me = AshitaCore:GetMemoryManager():GetParty():GetMemberServerId(0);
            if (struct.unpack('I', e.data_modified, 0x10 + 1) == me) then state.response_seen = true; end
        end
    end
    if (not state.awaiting) then return; end
    if (e.id ~= 0x032 and e.id ~= 0x034) then return; end

    local data = e.data_modified;
    local npc_id = struct.unpack('I', data, 0x04 + 1);  -- NPC server id (both packets)

    local npc_index, menu_id, so_orig, so_param_c;
    if (e.id == 0x032) then
        npc_index = struct.unpack('H', data, 0x08 + 1);
        menu_id   = struct.unpack('H', data, 0x0C + 1);
    else -- 0x034
        npc_index  = struct.unpack('H', data, 0x28 + 1);
        menu_id    = struct.unpack('H', data, 0x2C + 1);
        -- Menu Parameter is a 32-byte blob at 0x08 (Windower fields.incoming[0x034]).
        so_orig    = struct.unpack('B', data, 0x08 + 1);  -- byte 1: gadget-hub origination
        so_param_c = struct.unpack('B', data, 0x0C + 1);  -- byte 5: Aminon difficulty (0/1/2) + repop bits 0x10/0x20
    end

    -- Only accept the menu from the NPC we actually poked.
    if (state.poke_id ~= nil and npc_id ~= state.poke_id) then return; end

    state.npc_id     = npc_id;
    state.npc_index  = npc_index;
    state.menu_id    = menu_id;
    state.so_orig    = so_orig;     -- (nil for 0x032 menus, which carry no parameters)
    state.so_param_c = so_param_c;


    state.last_nid  = npc_id;
    state.last_nidx = npc_index;
    state.last_menu = menu_id;
    state.last_zone = player_zone();
    state.awaiting   = false;
    state.in_event   = true;

    if (state.block_menu) then
        e.blocked = true;
    end
end);

-- "Event skipped" auto-retry (ported from IncessantVoid): a skipped event (e.g. a monster hit us mid-warp)
-- aborts the warp but can leave the server event-locked. The server's 0x052 cancel (packet_in) is the main
-- signal; this chat line is the backup. Only the game's own line, "Event skipped." alone on its line (colour and auto-translate codes and a timestamp
-- addon's [hh:mm:ss] aside): a player's say / tell / party / linkshell line starts with their name, so one that
-- only says "event skipped" no longer sets off a retry.
local function plain_line(s)
    s = s:gsub('[\30\31].', ''):gsub('\253.-\253', ''):gsub('%c', '');
    s = s:gsub('^%s+', ''):gsub('%s+$', ''):gsub('^%[[%d:]+%]%s*', '');
    return s;
end
-- The line only flags the live warp as interrupted: that warp stops at its next step, releases the event and
-- queues the one retry itself. (Releasing and re-firing from here left the old warp task running beside its own
-- retry; it then cancelled the retry's menu and cleared busy under it, so no retry ever went through.)
-- Outside a live warp with an open event the line is ignored: a failed warp has already queued its retry.
ashita.events.register('text_in', 'dw_text_in', function(e)
    if (plain_line(e.message or '') ~= 'Event skipped.') then return; end
    if (sw.active()) then return; end  -- /sw handles its own event skips (0x052 mode 2)
    if (state.busy and state.in_event) then state.interrupted = true; end
end);

ashita.events.register('load', 'load_cb', function()
    sw.init({ log = log, warn = warn });
    log('Loaded. /dw for commands.');
end);

ashita.events.register('unload', 'unload_cb', function()
    pcall(sw.unload);
    -- Unloading mid-warp with a blocked menu would strand the event server-side.
    if (state.busy or state.awaiting) then
        pcall(full_release, state.menu_id or state.last_menu);
    end
    state.busy       = false;
    state.awaiting   = false;
    state.block_menu = false;
end);