--[[
    DecentWarp /sw aliases (like Uberwarp's [Alias] / superwarp's shortcuts).

    [system] = { [alias] = { 'Zone name', 'sub-destination' } }
      system: any /sw short name (hp, wp, sg, pw, un, ew, ab, po, vw, ca, in ...)
      alias : what you type, lower-case, no spaces (it is matched with spaces removed)
      zone / sub-destination: fuzzy-matched exactly like a typed command; sub may be omitted.

    Works with /sw <system> <alias>, bare /sw <alias> (nearest NPC's system), and /uw.
    Reload after editing: /addon reload decentwarp
]]
return {
    wp = {
        eastah = { 'Eastern Adoulin', 'Auction House' },
    },
    hp = {
    },
};
