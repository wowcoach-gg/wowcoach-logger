-- Where each boss fight stands in the world, and the game's own picture of that
-- place. The pictures are files of the game client, named by their number:
-- nothing is copied into the addon.

local _, ns = ...
ns = ns or {}

local Maps = {}
ns.PlanMaps = Maps

local TILE = 1600 / 3          -- yards along one side of a terrain tile
local CORNER = 32 * TILE       -- from the middle of the world to its corner

-- light: how bright the picture is drawn. Snow would swallow the markers.
Maps.places = {
  [249] = { name = "Onyxia's Lair", light = 0.62 },
  [2981] = { name = "Hyjal Summit", light = 0.72, tiles = {
    ["5,40"] = 7303682, ["5,41"] = 7303690,
    ["21,42"] = 7268906, ["22,41"] = 7268900, ["22,42"] = 7268908,
    ["23,40"] = 7268950, ["23,41"] = 7268956, ["24,41"] = 7268958,
    ["24,42"] = 7268964, ["25,41"] = 7268960, ["25,42"] = 7268966,
    ["21,40"] = 7268890, ["22,40"] = 7268892, ["24,40"] = 7268952, ["25,40"] = 7268954,
    ["21,41"] = 7268898, ["23,42"] = 7268962,
  } },
  [3052] = { name = "The Barrow Deeps", light = 0.72, tiles = {
    ["30,29"] = 7642971, ["31,29"] = 7642973, ["32,29"] = 7643021,
    ["30,30"] = 7642977, ["31,30"] = 7642979, ["32,30"] = 7643025,
    ["30,31"] = 7643055, ["31,31"] = 7643057, ["32,31"] = 7643089,
  } },
}

-- A drawn map instead of terrain: the world place of its top left corner, the
-- yards along one side of a tile, and the files row by row.
Maps.places[249].sheet = { north = 98.2458, west = 111.383, tile = 123.4313, columns = 4,
  448070, 448074, 448075, 448076, 448077, 448078, 448079, 448080, 448081, 448071, 448072, 448073 }

-- encounter = { instance, north, west, light }: the world place of a plan's 0,0.
Maps.bosses = {
  [1084] = { 249, 16.26, -220.52 },              -- Onyxia
  [3337] = { 2981, -5048.51, 4859.33 },          -- Bandalar, Summit Guardian
  [3338] = { 2981, -4728.26, 4696 },             -- Old Gloomlurker
  [3339] = { 2981, -5054.34, 4157.74 },          -- Time-Lost Battalion
  [3340] = { 2981, -5049.14, 3846.29, 0.5 },     -- Sylvestris and Stormwraith
  [3341] = { 2981, -5323.08, 5009.28, 0.55 },    -- Priestess of the Eclipse
  [3342] = { 2981, -5656.66, 5128.32, 0.45 },    -- The Restoration of Ala'ro
  [3343] = { 2981, -5568, 5353.38, 0.45 },       -- Tracker Stillwind
  [3344] = { 2981, -5058.71, 4515.84 },          -- Ancient of Decay
  [3345] = { 2981, -4916.39, 4403.99 },          -- Gharalis the Abyssal
  [3346] = { 2981, -5365.52, 3701.12 },          -- Kathris the Haunted
  [3347] = { 2981, -5049.01, 5024 },             -- Council of Thorns
  [3348] = { 2981, -5047.06, 5065.36 },          -- Nythus the Dreambound
  [3349] = { 2981, -4802.49, 14273.96 },         -- The Wild King
  [3483] = { 3052, 1004.19, 578.9 },             -- Well of Sorrow
  [3484] = { 3052, 781.21, -5.31, 0.45 },        -- Amethrax
  [3485] = { 3052, 545.19, -114.36 },            -- Torment of the Sayaad
  [3486] = { 3052, 409.97, -39.06 },             -- Elder Tangleclaw
  [3487] = { 3052, 982.01, -101.31 },            -- Del'lynar Songwood
  [3489] = { 3052, 1222.45, 290.24 },            -- Khalith the Dreadspinner
  [3490] = { 3052, 1049.53, -455.89 },           -- Sonya Darkhallow
  [3491] = { 3052, 779.02, 218.89, 0.45 },       -- Chillhowl
}

function Maps.PlaceName(encounter)
  local boss = Maps.bosses[encounter]
  return boss and Maps.places[boss[1]].name or nil
end

-- The pieces of picture inside a window of the plan, in the plan's own yards
-- (x to the east, y to the south, the boss at 0,0):
-- { file, x, y, width, height, left, right, top, bottom }, the last four being
-- the part of the file to show. Nil when we have no picture of that place, or
-- when more than a tenth of the window would stay empty.
function Maps.Pieces(encounter, x1, y1, x2, y2)
  local boss = Maps.bosses[encounter]
  local place = boss and Maps.places[boss[1]]
  if not place or x2 <= x1 or y2 <= y1 then return end
  local sheet, size, west, north = place.sheet, TILE, CORNER, CORNER
  if sheet then size, west, north = sheet.tile, sheet.west, sheet.north end
  -- A plan's x is west of the boss minus west of the place, its y the same to the north.
  local originX, originY = boss[3] - west, boss[2] - north
  local out, covered = {}, 0
  for row = math.floor((y1 - originY) / size), math.floor((y2 - originY) / size) do
    for column = math.floor((x1 - originX) / size), math.floor((x2 - originX) / size) do
      local file
      if sheet then
        if column >= 0 and column < sheet.columns and row >= 0 then file = sheet[row * sheet.columns + column + 1] end
      else
        file = place.tiles[column .. "," .. row]
      end
      local left, top = originX + column * size, originY + row * size
      local x, y = math.max(x1, left), math.max(y1, top)
      local width, height = math.min(x2, left + size) - x, math.min(y2, top + size) - y
      if file and width > 0 and height > 0 then
        covered = covered + width * height
        out[#out + 1] = { file, x, y, width, height, (x - left) / size, (x + width - left) / size, (y - top) / size, (y + height - top) / size }
      end
    end
  end
  if covered < 0.9 * (x2 - x1) * (y2 - y1) then return end
  return out, boss[4] or place.light
end

return Maps
