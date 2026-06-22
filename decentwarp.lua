addon.name    = 'DecentWarp';
addon.author  = 'Aryl (ported from AkadenTK/superwarp)';
addon.version = '.06';
addon.desc    = 'Limbus, Odyssey, and Sortie NPC warp commands.';

require('common');
local chat = require('chat');

----------------------------------------------------------------------------------------------------
-- Tunables
----------------------------------------------------------------------------------------------------
local SEARCH_RANGE     = 6.0;
local SEARCH_RANGE_SO  = 20.0;
local POKE_TIMEOUT     = 3.0;   -- wait for the NPC menu after poking
local POKE_POLL        = 0.1;   -- poll interval while awaiting the menu
-- The server acks the 0x05C move and the final 0x05B completion (with a 0x05C or 0x052); those steps
-- gate on the ack (see wait_response). The 0x016 sync and the 0x05B "view options" are NOT acked, so
-- they keep a small fixed settle, matching superwarp's delay-only handling of them.
local D_AFTER_UPDATE   = 0.10;  -- settle after the 0x016 update request
local D_AFTER_OPTIONS  = 0.20;  -- settle after the 0x05B "view options" packet
local D_ENTER_GAP      = 0.30;  -- gap between the two 0x05B packets for enter/exit
local RESP_TIMEOUT     = 2.0;   -- ack backstop for Limbus/Sortie; only hit on a genuine miss
local RESP_TIMEOUT_OD  = 0.5;   -- tighter ack cap for Odyssey (slow/unreliable server responses)
local RESP_POLL        = 0.05;  -- poll interval while awaiting a server response
local D_DONE_GRACE     = 0.50;   -- grace after the final acked step before clearing busy
local STAGGER_STEP     = 0.125;  -- per party-rank delay so multisent warps don't fire on one frame
local STAGGER_MAX      = .50;  -- cap on the stagger delay
local D_SO_COMPLETE_LONG = 2.00;-- longer gap for Sortie menu 1013 (stops casket #H1 popping early)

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
    so_orig     = nil,      -- Sortie Menu Parameters byte 0x08 (gadget-hub origination)
    so_param_c  = nil,      -- Sortie Menu Parameters byte 0x0C (Aminon difficulty + repop bits)
    last_nid    = nil,      -- NPC server id of the last captured menu
    last_nidx   = nil,      -- NPC target index of the last captured menu
    last_menu   = nil,      -- last captured menu id
    last_zone   = nil,      -- zone at the time of the last captured menu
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
        if (tidx ~= nil and tidx ~= 0) then
            local sid = ent:GetServerId(tidx);
            if (sid ~= nil and sid ~= 0) then
                others = others + 1;
                if (sid < mine) then rank = rank + 1; end
            end
        end
    end
    -- a follower's rank is 0..others; slot (others + 1) is strictly past all of them.
    -- solo (others == 0) keeps slot 0 so a lone issuer isn't delayed.
    local slot = (state.local_issue and others > 0) and (others + 1) or rank;
    local d = slot * STAGGER_STEP;
    if (d > STAGGER_MAX) then d = STAGGER_MAX; end
    return d;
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
        if (sid ~= nil and sid ~= 0) then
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
    local pm = AshitaCore:GetPacketManager();
    pm:AddIncomingPacket(0x052, { 0x52, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 });
    pm:AddIncomingPacket(0x052, { 0x52, 0x04, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00 });
end

-- Menu-specific event-end, mirroring superwarp's release(menu_id). general_release() sends only the
-- two generic 0x052s; this adds the menu-specific 0x052 (subtype 0x02 + menu id) that clears a lock
-- tied to a particular menu. Body matches superwarp's ('ICHC'):pack(0,2,menu,0) -> [02, lo, hi, 00].
local function menu_release(menu)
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
    if (state.last_nid == nil or state.last_menu == nil) then return false; end
    p_event_option(state.last_nid, state.last_nidx, state.last_zone or player_zone(), state.last_menu, 0, false, 16384);
    return true;
end

-- single abort path for run_warp. warn + clear busy; release=true also feeds
-- synthetic 0x052s (use when a menu was opened/blocked). NPC-not-found and timeout
-- paths pass false, since no menu was ever blocked there.
local function abort(msg, release)
    warn(msg);
    if (release) then general_release(); end
    state.busy = false;
end

-- Block until the server acks the just-sent step (incoming 0x05C or 0x052, whichever the NPC
-- sends), then proceed; self-adapts to latency instead of a fixed gap. Falls through after
-- 'timeout' so a missing ack can't hang us. CALLER MUST set state.response_seen = false immediately
-- before the paired send, or a response in flight from an earlier step could satisfy this wait early.
local function wait_response(timeout)
    local waited = 0;
    while ((not state.response_seen) and waited < timeout) do
        coroutine.sleep(RESP_POLL);
        waited = waited + RESP_POLL;
    end
    return state.response_seen;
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
        local id, index = find_npc(plan.names, plan.range);  
        if (id == nil) then
            abort('No usable NPC within range. Stand next to ' .. (plan.what or 'the vortex/conflux') .. '.', false);
            return;
        end

        -- 2) Poke and await the menu.
        state.awaiting   = true;
        state.poke_id    = id;
        state.block_menu = true;
        state.menu_id, state.npc_id, state.npc_index = nil, nil, nil;
        state.so_orig, state.so_param_c = nil, nil;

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
            abort('Timed out waiting for the NPC menu. Try again.', false);
            return;
        end

        local zone = player_zone();
        local nid, nidx, menu = state.npc_id, state.npc_index, state.menu_id;

        -- 3) Enter / exit: two-step option confirm with a real zone change.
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
            if (dest.menu == menu) then
                abort('Already at ' .. dest.name .. '.', true);
                return;
            end
            -- Odyssey sequence differs from Limbus/Sortie: no 0x05B view-options step.
            -- NOTE: superwarp uses NO ack-wait here and a fixed 1.5s 5C->5B gap (it found waiting on
            -- the Odyssey server response unreliable); we gate with a tight 0.5s cap instead. If
            -- Odyssey warps ever act flaky, raise RESP_TIMEOUT_OD or floor this gap toward ~1.5s.
            log('Warping to ' .. dest.name .. '.');
            p_update_request(player_index());
            coroutine.sleep(D_AFTER_UPDATE);
            state.response_seen = false;  -- arm before the move request
            p_zone_move(nid, nidx, zone, menu, dest);
            wait_response(RESP_TIMEOUT_OD);
            state.response_seen = false;  -- arm before the completion option
            p_event_option(nid, nidx, zone, menu, dest.opt, false);
            wait_response(RESP_TIMEOUT_OD);
            p_update_request(player_index());  -- trailing position re-sync
            coroutine.sleep(D_DONE_GRACE);
            state.busy = false;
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
                    p_event_option(nid, nidx, zone, menu, 0, false, 16384);  -- cancel menu
                    ashita.tasks.once(1.0, function() state.busy = false; end);
                    return;
                end
                log('Rematerializing monsters...');
                -- wait for the server to ack the rematerialize selection before re-syncing.
                state.response_seen = false;  -- arm before the option
                p_event_option(nid, nidx, zone, menu, dev and 6 or 9, false);
                wait_response(RESP_TIMEOUT);
                p_update_request(player_index());
                coroutine.sleep(D_DONE_GRACE);
                state.busy = false;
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
                if (SO_DEVICE_MENU[dkey] == menu) then  -- already-at-location guard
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
            coroutine.sleep(D_AFTER_UPDATE);
            p_event_option(nid, nidx, zone, menu, 100, true);
            coroutine.sleep(D_AFTER_OPTIONS);
            -- wait for the server to ack the move request before continuing.
            state.response_seen = false;  -- arm before the move request
            p_zone_move(nid, nidx, zone, menu, dest);
            wait_response(RESP_TIMEOUT);
            state.response_seen = false;  -- arm before the 0x05B(101) step
            p_event_option(nid, nidx, zone, menu, 101, true);
            -- menu 1013 keeps a deliberate long fixed delay here -- that's a casket-timing
            -- workaround (stops casket #H1 popping early), NOT a server-ack wait. Everything
            -- else gates on the server's response.
            if (menu == 1013) then
                coroutine.sleep(D_SO_COMPLETE_LONG);
            else
                wait_response(RESP_TIMEOUT);
            end
            if (spawn_trigger) then
                p_event_option(nid, nidx, zone, menu, dest.opt, false);  -- basement-bitzer spawn trigger: opt = unknown1 (confirmed vs superwarp)
            else
                p_event_option(nid, nidx, zone, menu, 101, false);
            end
            coroutine.sleep(D_DONE_GRACE);
            state.busy = false;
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

        if (dest.menu == menu) then
            abort('Already at ' .. dest.name .. '.', true);
            return;
        end

        -- 5) Send the same-zone warp. The 0x016 sync and the 0x05B "view options" carry no
        -- server ack, so they keep a small settle; the 0x05C move and the final 0x05B
        -- completion are gated on the server's response
        log('Warping to ' .. dest.name .. '.');
        p_update_request(player_index());
        coroutine.sleep(D_AFTER_UPDATE);
        p_event_option(nid, nidx, zone, menu, 100, true);
        coroutine.sleep(D_AFTER_OPTIONS);
        state.response_seen = false;  -- arm before the move request
        p_zone_move(nid, nidx, zone, menu, dest);
        wait_response(RESP_TIMEOUT);
        state.response_seen = false;  -- arm before the completion option
        p_event_option(nid, nidx, zone, menu, dest.opt, false);
        wait_response(RESP_TIMEOUT);
        coroutine.sleep(D_DONE_GRACE);
        state.busy = false;
    end);
end

----------------------------------------------------------------------------------------------------
-- Command parsing
----------------------------------------------------------------------------------------------------
local function show_help()
    log('DecentWarp: /dw shows this help. Warp with /lb, /od, /so.');
    log('Limbus warp commands (/lb or /limbus):');
    log('  enter           - zone into Limbus (stand at the entrance Swirling Vortex)');
    log('  exit            - leave Apollyon (stand at the Radiant Aureole)');
    log('  port            - advance one floor (or to the entrance off a tower)');
    log('  back            - retreat one floor');
    log('  <floor>         - direct: e.g. nw1, se3, n7, c4, cn, e (entrance)');
    log('  reset           - forcefully reset the addon state if it gets stuck');
    log('  unlock          - clear a SERVER-side event lock (after an interrupted warp)');
    log('Odyssey commands (/od or /odyssey):');
    log('  port            - warp to the paired Conflux (the other side)');
    log('  1 | 2 | 3       - warp to Translocator #1/#2/#3 in this Sheol');
    log('  reset           - forcefully reset the addon state if it gets stuck');
    log('  unlock          - clear a SERVER-side event lock (after an interrupted warp)');
    log('Sortie commands (/so or /sortie):');
    log('  port            - smart warp (gadget hub <-> gadget, bitzer pair, Aminon)');
    log('  device <s|a|b|c|d> - warp to a Diaphanous Device');
    log('  normal | hard   - set Aminon difficulty (at Aminon\'s gadget)');
    log('  repop           - rematerialize monsters (devices / basement bitzers)');
    log('  reset           - forcefully reset the addon state if it gets stuck');
    log('  unlock          - clear a SERVER-side event lock (after an interrupted warp)');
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
    if (#args == 0 or not args[1]:any('/dw', '/decentwarp', '/lb', '/limbus', '/od', '/odyssey', '/so', '/sortie')) then
        return;
    end
    e.blocked = true;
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
        state.busy       = false;
        state.awaiting   = false;
        state.block_menu = false;
        if (sub == 'reset') then
            state.poke_id    = nil;
            state.menu_id    = nil;
            state.npc_id     = nil;
            state.npc_index  = nil;
            state.so_orig    = nil;
            state.so_param_c = nil;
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

    if (state.busy) then
        warn('A warp is already in progress.');
        return;
    end

    -- resolve window-focus identity only when a warp is actually about to dispatch
    -- (not on help/reset/busy), so non-warp commands skip the FFI calls.
    state.local_issue = is_foreground();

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
        warn('Sortie: use port, device <s/a/b/c/d>, normal, hard, or repop.');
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
    if (state.busy and (e.id == 0x052 or e.id == 0x05C)) then
        state.response_seen = true;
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

    if (state.block_menu) then
        e.blocked = true;
    end
end);

ashita.events.register('load', 'load_cb', function()
    log('Loaded. /dw for commands.');
end);

ashita.events.register('unload', 'unload_cb', function()
    state.busy       = false;
    state.awaiting   = false;
    state.block_menu = false;
end);
