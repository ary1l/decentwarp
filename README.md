# DecentWarp (Ashita v4 addon)

Install: copy the `decentwarp` folder to `Ashita/addons/` and run `/addon load decentwarp`.
Or tick **DecentWarp** under Updates on the GoomSuite app's Home: it installs and keeps it updated.

- `/lb` `/od` `/so`: Limbus, Odyssey and Sortie (unchanged).
- `/sw <system> ...`: superwarp's other systems, ported from AkadenTK/superwarp with fuzzy zone matching.
- `/sw <zone>` (no system): uses the nearest warp NPC, e.g. `/sw boyahda` at a homepoint.
- Named waypoint with no zone (`/sw wharf`, `/uw ad wharf`): if your zone has no waypoint by that name, the one zone that does is used (Wharf = Eastern Adoulin #4). Names in both Adoulins (Mog House, Auction House) need the zone: `/sw wp east mh`. Bare `/sw` = enter/exit/return at the nearest NPC. Auto-translate works anywhere in `/sw`.

| System | Example |
|---|---|
| hp  Homepoints | `/sw hp port jeuno 2`, `/sw hp set`, `/sw hp missing` |
| wp  Waypoints | `/sw wp western adoulin mh`, `/sw wp ceizak` |
| sg  Survival guides | `/sw sg la theine` |
| pw  Proto-waypoints | `/sw pw ...` |
| un  Unity | `/sw un ...` |
| ew  Escha / Reisenjima | `/sw ew 3`, `/sw ew enter`, `/sw ew exit`, `/sw ew domain` |
| ab  Abyssea | `/sw ab 2`, `/sw ab enter`, `/sw ab exit` |
| po  Runic portals | `/sw po ...`, `/sw po return`, `/sw po assault` |
| vw  Voidwatch | `/sw vw ...` |
| ca  Campaign | `/sw ca ...`, `/sw ca return`, `/sw ca port` |
| in  Incursion | `/sw in ...` |
| we  Walk of Echoes | `/sw we enter`, `/sw we exit`, `/sw we medal`, `/sw we zone` |
| mg  Mog Garden | `/sw mg` (at Mog Dinghy / Adoulin NPC) |
| ds  Dynamis | `/sw ds zone` |
| to  Tomes | `/sw to zone` |
| spd Spatial displacement | `/sw spd enter` |

Windower superwarp parity:
- Sortie: `/so s/a/b/c/d` or `/so 0-4` (`/so d` = Device D), `/sw so|se s/a/b/c/d` or `0-4` (0=S, 1=A ... 4=D), `/sw so port|normal|hard|repop`. No device given = superwarp's shard/job auto-pick. `/sw order` toggles ABC/CBA.
- Odyssey: `/sw od|ody|oy 1/2/3`, `/sw od port`.
- Limbus: `/sw li|te|ap nw1/se3/n2/...`, `/sw li port|back|enter|exit`.
- Smart inside those zones: `/sw` (nearest object decides), `/sw 1`, `/sw a` (Sortie: device A), `/sw nw1`, `/sw port`.

Uberwarp syntax: `/uw ...` / `/uberwarp ...` is translated onto `/sw` (so `/alias /warp /uw ad` keeps working).
`ad`=nearest NPC, `uc`=un, `ep`=ew, `rp`=po, `aw`=ab, `ev`=ew domain, `ae`=ab enter, `ee`=ew enter/exit, `CHECK`=missing.
Not supported: `ea` (Al'Taieu), `cw`, `sa`, `cu`, `cp`, `NOWARP`. `/uw help` lists it in game.

Aliases: edit `aliases.lua` (e.g. `eastah` = Eastern Adoulin AH waypoint), then `/addon reload decentwarp`.
They work with `/sw wp eastah`, `/sw eastah` (nearest NPC) and `/uw`.

Other: `/sw help`, `/sw reset` (or `/sw cancel`), `/sw default` (homepoint defaults Legacy/New), `/sw debug`.

Settings (retries, response delays, SG tabs, same-zone teleport) are at the top of `sw/engine.lua`.

An update from the GoomSuite app replaces `aliases.lua` and `sw/engine.lua` too. Your edited copies are kept in
`config\addons\decentwarp\backup\<old version>\`: copy your changes back after an update.

Not ported: `all`/`party`/`a`/`p` sending (use Multisend: `/ms send /sw ...`, which staggers warps per box; typed or macro commands fire at once), `li next/random`, chest tracking/sync, `od exit`, leaving the Mog House via `mg`, favorites/shortcuts config, stop-autorun, before/after commands.

## Credits

- **superwarp:** Akaden (BSD 3-clause, see [LICENSE](LICENSE)): the `/sw` warp tables, zone matching and warp flow.
- **Uberwarp:** Thorny: the `/uw` command words.
