--[[
    Windower -> Ashita v4 compatibility layer for superwarp's map files.
    Only the pieces the bundled maps actually use are provided:
      T{} / S{} / L{}, packets.new / packets.inject, windower.ffxi.get_player,
      has_bit, wiggle_value, sw_bits, and a "Menu Parameters" object with
      Windower-style :unpack(fmt, pos, bit) and :sub(i, j).
    Bit fields are read LSB-first (Windower semantics; confirmed by superwarp reading
    the 0x052 Mode low nibble with ('b4', 5)).
]]

local compat = {};

----------------------------------------------------------------------------------------------------
-- Tables
----------------------------------------------------------------------------------------------------
local Tm = {};
Tm.__index = Tm;
function Tm:append(v) self[#self + 1] = v; return self; end
function Tm:length() return #self; end
function Tm:last() return self[#self]; end
function Tm:remove(i) return table.remove(self, i); end
function Tm:insert(i, v) table.insert(self, i, v); return self; end
function Tm:concat(sep) return table.concat(self, sep or ''); end
function Tm:contains(v)
    for _, x in pairs(self) do if x == v then return true; end end
    return false;
end
function Tm:copy()
    local t = setmetatable({}, Tm);
    for k, v in pairs(self) do t[k] = v; end
    return t;
end
function Tm:extend(o)
    for _, v in ipairs(o) do self[#self + 1] = v; end
    return self;
end
function Tm:any(fn)
    for _, v in pairs(self) do if fn(v) then return true; end end
    return false;
end
local function T(t) return setmetatable(t or {}, Tm); end

-- Sets: values stored as keys (=true). Methods live in the metatable, so pairs() only sees members.
local Sm = {};
Sm.__index = Sm;
function Sm:contains(v) return rawget(self, v) == true; end
function Sm:any(fn)
    for k in pairs(self) do if fn(k) then return true; end end
    return false;
end
local function S(list)
    local s = setmetatable({}, Sm);
    for _, v in pairs(list or {}) do s[v] = true; end
    return s;
end

compat.T, compat.S, compat.L = T, S, T;
compat.is_set = function(t) return getmetatable(t) == Sm; end

----------------------------------------------------------------------------------------------------
-- Windower-style binary reads
----------------------------------------------------------------------------------------------------
local function rd_uint(str, pos, n)
    local v = 0;
    for i = n - 1, 0, -1 do v = v * 256 + (str:byte(pos + i) or 0); end
    return v;
end

local function rd_bits(str, pos, bitpos, count)
    local start = (pos - 1) * 8 + (bitpos - 1);  -- absolute bit index, LSB-first
    local v, mul = 0, 1;
    for i = 0, count - 1 do
        local b  = start + i;
        local by = str:byte(math.floor(b / 8) + 1) or 0;
        if (math.floor(by / (2 ^ (b % 8))) % 2 == 1) then v = v + mul; end
        mul = mul * 2;
    end
    return v;
end

local MPm = {};
MPm.__index = MPm;
local function MP(str) return setmetatable({ s = str or '' }, MPm); end
compat.MP = MP;

function MPm:unpack(fmt, pos, bitpos)
    pos, bitpos = pos or 1, bitpos or 1;
    local c, n = fmt:match('^(%a)(%d*)$');
    n = tonumber(n);
    if (c == 'I') then return rd_uint(self.s, pos, 4); end
    if (c == 'i') then
        local v = rd_uint(self.s, pos, 4);
        if (v >= 0x80000000) then v = v - 0x100000000; end
        return v;
    end
    if (c == 'H') then return rd_uint(self.s, pos, 2); end
    if (c == 'C') then return rd_uint(self.s, pos, 1); end
    if (c == 'b') then return rd_bits(self.s, pos, bitpos, n or 1); end
    if (c == 'q') then return rd_bits(self.s, pos, bitpos, 1) == 1; end
    error('sw compat: unsupported unpack format ' .. tostring(fmt));
end
function MPm:sub(i, j) return MP(self.s:sub(i, j)); end
function MPm:byte(i) return self.s:byte(i); end

function compat.has_bit(data, x)
    if (data == nil) then return false; end
    return data:unpack('q', math.floor(x / 8) + 1, x % 8 + 1);
end

-- Replaces ('b7b4b3'):pack(a, b, c):unpack('b14') style packing: LSB-first concatenation of bit fields.
function compat.sw_bits(...)
    local v, shift = 0, 0;
    for _, f in ipairs({ ... }) do
        local val, width = f[1] or 0, f[2];
        v = v + (val % (2 ^ width)) * (2 ^ shift);
        shift = shift + width;
    end
    return v;
end

function compat.wiggle_value(value, variation)
    return math.max(0, value + (math.random() * 2 * variation - variation));
end

----------------------------------------------------------------------------------------------------
-- Packets (outgoing build per Windower fields.lua, cross-checked with atom0s/XiPackets)
----------------------------------------------------------------------------------------------------
local OUT = {
    [0x016] = { 'HH',         { 'Target Index', '_junk1' } },
    [0x01A] = { 'IHHHHfff',   { 'Target', 'Target Index', 'Category', 'Param', '_unknown1', 'X Offset', 'Z Offset', 'Y Offset' } },
    [0x05B] = { 'IHHHBBHH',   { 'Target', 'Option Index', '_unknown1', 'Target Index', 'Automated Message', '_unknown2', 'Zone', 'Menu ID' } },
    [0x05C] = { 'fffIIHHHBB', { 'X', 'Z', 'Y', 'Target ID', '_unknown1', 'Zone', 'Menu ID', 'Target Index', '_unknown2', 'Rotation' } },
    [0x114] = { '',           {} },  -- header only (map request)
};
local FLOATS = { ['X'] = true, ['Y'] = true, ['Z'] = true, ['X Offset'] = true, ['Y Offset'] = true, ['Z Offset'] = true };

local function make_packet(id, fmt, vals)
    local payload = (fmt ~= '') and struct.pack(fmt, unpack(vals)) or '';
    local pad = (4 - #payload % 4) % 4;
    if (pad > 0) then payload = payload .. string.rep('\0', pad); end
    local dwords = (4 + #payload) / 4;
    local header = struct.pack('H', bit.bor(bit.band(id, 0x1FF), bit.lshift(dwords, 9))) .. '\0\0';
    return (header .. payload):totable();
end

local packets = {};
function packets.new(dir, id, fields)
    assert(dir == 'outgoing' and OUT[id], ('sw compat: packet %s 0x%03X not supported'):format(dir, id));
    local p = { __id = id };
    if (id == 0x05C) then p['_unknown2'] = 1; end  -- Windower const=1
    for k, v in pairs(fields or {}) do p[k] = v; end
    return p;
end

function packets.inject(p)
    local def  = OUT[p.__id];
    local vals = {};
    for i, name in ipairs(def[2]) do
        local v = p[name];
        if (type(v) == 'boolean') then v = v and 1 or 0; end
        v = tonumber(v) or 0;
        if (not FLOATS[name]) then v = math.floor(v + 0.5); end
        vals[i] = v;
    end
    AshitaCore:GetPacketManager():AddOutgoingPacket(p.__id, make_packet(p.__id, def[1], vals));
end
compat.packets = packets;

----------------------------------------------------------------------------------------------------
-- Incoming parse (only the fields the engine and maps read)
----------------------------------------------------------------------------------------------------
function compat.parse_in(id, data)
    if (id == 0x034) then
        return {
            ['NPC']             = struct.unpack('I', data, 0x04 + 1),
            ['Menu Parameters'] = MP(data:sub(0x08 + 1, 0x08 + 32)),
            ['NPC Index']       = struct.unpack('H', data, 0x28 + 1),
            ['Zone']            = struct.unpack('H', data, 0x2A + 1),
            ['Menu ID']         = struct.unpack('H', data, 0x2C + 1),
        };
    elseif (id == 0x032) then
        return {
            ['NPC']       = struct.unpack('I', data, 0x04 + 1),
            ['NPC Index'] = struct.unpack('H', data, 0x08 + 1),
            ['Zone']      = struct.unpack('H', data, 0x0A + 1),
            ['Menu ID']   = struct.unpack('H', data, 0x0C + 1),
        };
    elseif (id == 0x05C) then
        return { ['Menu Parameters'] = MP(data:sub(0x04 + 1, 0x04 + 32)) };
    elseif (id == 0x05B) then
        return { ['ID'] = struct.unpack('I', data, 0x10 + 1), ['Index'] = struct.unpack('H', data, 0x14 + 1) };
    end
    return {};
end

----------------------------------------------------------------------------------------------------
-- windower.ffxi subset
----------------------------------------------------------------------------------------------------
compat.windower = {
    ffxi = {
        get_player = function()
            local party = AshitaCore:GetMemoryManager():GetParty();
            return {
                index = party:GetMemberTargetIndex(0),
                id    = party:GetMemberServerId(0),
                name  = party:GetMemberName(0),
            };
        end,
    },
};

return compat;
