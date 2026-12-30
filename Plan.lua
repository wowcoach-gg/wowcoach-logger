-- Raid plans: reading the line of text, giving seats to people, and the
-- messages between raiders. No game calls here, so all of it runs in tests.
--
-- A plan is made on the website and names seats ("Tank 1"), never people:
--   WC1~encounter~version~boss~seats per role~spots~floor outline~moments~jobs~check
-- "~" splits fields, ";" rows and "," cells. It carries its own job names, so
-- a new boss needs no new version of this addon. Nothing in it is ever run.
-- A group can stand elsewhere at one moment, and so can one person with a job:
-- a moment's fifth cell "2:-14:30+3:0:22" moves the groups of spots 2 and 3,
-- and a job's tenth cell "-14:30" is that person's own place then.
-- What a leader drew on the map comes behind it, with a check of its own:
--   ...~check~drawings~check
-- One drawing is "moment,kind,colour,places,words", places in tenths of a yard.
-- Moment 0 is the start. A plan without drawings has no such fields.

local _, ns = ...
ns = ns or {}

local Plan = {}
ns.Plan = Plan

Plan.ROLES = { "T", "H", "M", "R" }
Plan.OPEN = "J"             -- a job the website had no seat for: "J3" is job 3
Plan.ROLE_NAMES = { T = "Tank", H = "Healer", M = "Melee", R = "Ranged" }
Plan.MAX_TEXT = 4000        -- a real plan is about 1,000 to 1,700 characters
Plan.MAX_ROLE = 40          -- seats of one role
Plan.MAX_SPOTS, Plan.MAX_MOMENTS, Plan.MAX_JOBS = 12, 8, 36
Plan.MAX_LABEL, Plan.MAX_NOTE, Plan.MAX_NAME = 260, 500, 64   -- bytes
Plan.MAX_YARDS = 200
Plan.MAX_FLOOR = 80         -- corners of the room's outline
Plan.MAX_DRAWN, Plan.MAX_MARKS, Plan.MAX_POINTS = 2600, 40, 24   -- drawings: bytes, how many, corners of one
Plan.MAX_WORDS = 40         -- bytes of one word on the map
Plan.MAX_PARTS = 40
Plan.PART_SIZE = 220        -- the game takes 255 bytes in one message
Plan.CHAT_SIZE = 240
Plan.MAX_LINES = 40         -- lines in raid chat; a real plan has about 10 to 20
Plan.WAIT = 60              -- seconds to wait for the next piece of a plan

-- The classes a job may name, for "remove the curses" and the like.
local CLASSES = { WAR = "WARRIOR", PAL = "PALADIN", HUN = "HUNTER", ROG = "ROGUE", PRI = "PRIEST", SHA = "SHAMAN", MAG = "MAGE", WLK = "WARLOCK", DRU = "DRUID" }

-- Text ---------------------------------------------------------------------

-- "|" starts colours, links and pictures in the game, so it never gets in.
local function clean(s)
  return (tostring(s or ""):gsub("[%z\1-\31\127|]", ""))
end

local function escape(s)
  return (clean(s):gsub("[%%~,;=]", function(c) return string.format("%%%02x", c:byte()) end))
end

local function unescape(s)
  return clean((s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)))
end

-- Splits on one character and keeps empty parts.
local function split(s, separator)
  local out, from = {}, 1
  while true do
    local at = s:find(separator, from, true)
    if not at then
      out[#out + 1] = s:sub(from)
      return out
    end
    out[#out + 1] = s:sub(from, at - 1)
    from = at + 1
  end
end

local function rows(field)
  local out = {}
  if field == "" then return out end
  for i, row in ipairs(split(field, ";")) do
    local cells = split(row, ",")
    for c = 1, #cells do cells[c] = unescape(cells[c]) end
    out[i] = cells
  end
  return out
end

-- Never cuts a letter such as "é" or "Ж" in half.
local function cut(s, size)
  if #s <= size then return s, "" end
  local at = size
  while at > 1 do
    local nextByte = s:byte(at + 1)
    if nextByte < 128 or nextByte >= 192 then break end
    at = at - 1
  end
  return s:sub(1, at), s:sub(at + 1)
end

function Plan.Check(s)
  local a, b = 1, 0
  for i = 1, #s do
    a = (a + s:byte(i)) % 65521
    b = (b + a) % 65521
  end
  return string.format("%04x%04x", b, a)
end

-- Who sent a plan, as eight signs. Unlike Check it tells short names apart.
function Plan.Mark(s)
  local h = 5381
  for i = 1, #s do h = (h * 65599 + s:byte(i)) % 4294967296 end
  return string.format("%04x%04x", math.floor(h / 65536), h % 65536)
end

local function number(s, limit)
  local n = tonumber(s)
  if n and n == n and n >= -limit and n <= limit then return n end
end

-- "-14:30" is a place on the map, in yards from the boss.
local function place(s)
  local x, y = tostring(s or ""):match("^(%-?%d%d?%d?):(%-?%d%d?%d?)$")
  x, y = number(x, Plan.MAX_YARDS), number(y, Plan.MAX_YARDS)
  return x and y and { x = x, y = y } or nil
end

-- Drawings: A an arrow and L a line (places), C a circle (its middle and how
-- wide), T words, M one of the game's eight raid signs (its number as colour).
local KINDS = { A = { 4, 4 }, L = { 4, Plan.MAX_POINTS * 2 }, C = { 3, 3 }, T = { 2, 2 }, M = { 2, 2 } }

local function readMarks(field, moments)
  local out = {}
  for i, c in ipairs(rows(field)) do
    local kind, moment, color = KINDS[c[2] or ""], tonumber((c[1] or ""):match("^%d%d?$")), tonumber((c[3] or ""):match("^%d$"))
    if i > Plan.MAX_MARKS or not kind or not moment or moment > moments or not color or color < 1 or color > (c[2] == "M" and 8 or 5) then return end
    local at = {}
    for _, v in ipairs(split(c[4] or "", ":")) do
      local n = v:match("^%-?%d%d?%d?%d?$") and number(v, Plan.MAX_YARDS * 10)
      if not n or #at >= kind[2] then return end
      at[#at + 1] = n / 10
    end
    if #at < kind[1] or #at % 2 ~= kind[1] % 2 or c[2] == "C" and at[3] <= 0 then return end
    local text = c[5] or ""
    if #text > Plan.MAX_WORDS or (c[2] == "T") ~= (text ~= "") then return end
    out[i] = { moment = moment, kind = c[2], color = color, at = at, text = text }
  end
  return out
end

local function writeMarks(marks)
  local out = {}
  for i, mark in ipairs(marks) do
    local at = {}
    for k, v in ipairs(mark.at) do at[k] = string.format("%d", math.floor(v * 10 + 0.5)) end
    out[i] = table.concat({ mark.moment, mark.kind, mark.color, table.concat(at, ":"), escape(mark.text) }, ",")
  end
  return table.concat(out, ";")
end

local function short(s, size) return s ~= nil and #s <= size end

function Plan.IsOpen(seat) return seat:sub(1, 1) == Plan.OPEN end

function Plan.SeatName(seat)
  if Plan.IsOpen(seat) then return "Open job" end
  return Plan.ROLE_NAMES[seat:sub(1, 1)] .. " " .. seat:sub(2)
end

-- Returns the plan, or nil and what to tell the player. The check at the end
-- only finds copying mistakes: anybody can write a line that passes it. So
-- every value is checked too, and a plan that makes no sense is refused whole.
function Plan.Read(text)
  text = tostring(text or "")
  if #text > Plan.MAX_TEXT + Plan.MAX_DRAWN + 100 then return nil, "This is not a WowCoach plan. Copy it from the raid plan page." end
  text = text:gsub("[\r\n]", ""):match("^%s*(.-)%s*$")
  if text:sub(1, 4) ~= "WC1~" then
    if text:match("^WC%d+~") then return nil, "This plan needs a newer version of the addon." end
    return nil, "This is not a WowCoach plan. Copy it from the raid plan page."
  end
  local f = split(text, "~")
  if (#f ~= 10 and #f ~= 12) or #table.concat(f, "~", 1, 10) > Plan.MAX_TEXT or Plan.Check(table.concat(f, "~", 1, 9)) ~= f[10]
    or f[11] and (#f[11] > Plan.MAX_DRAWN or Plan.Check(f[11]) ~= f[12]) then
    return nil, "Part of the plan is missing. Copy it again."
  end
  local BROKEN = "This plan has a mistake in it. Copy it again from the raid plan page."
  local plan = { text = text, encounter = f[2]:match("^[1-9]%d?%d?%d?%d?%d?%d?$") and tonumber(f[2]), boss = unescape(f[4]), counts = {}, spots = {}, floor = {}, enemies = {}, home = {}, moments = {}, jobs = {} }
  local spots, floor, moments, jobs = rows(f[6]), rows(f[7]), rows(f[8]), rows(f[9])
  if not plan.encounter or not short(plan.boss, Plan.MAX_LABEL) or #spots < 1 or #spots > Plan.MAX_SPOTS
    or #moments < 1 or #moments > Plan.MAX_MOMENTS or #jobs > Plan.MAX_JOBS or #floor > Plan.MAX_FLOOR then return nil, BROKEN end
  for i, n in ipairs(split(f[5], ".")) do
    n = number(n, Plan.MAX_ROLE)
    if not n or n < 0 or n % 1 ~= 0 or i > 4 then return nil, BROKEN end
    plan.counts[Plan.ROLES[i]] = n
  end
  local byRow = {}
  for i, c in ipairs(spots) do
    local spot = { row = i, label = c[1], x = number(c[2], Plan.MAX_YARDS), y = number(c[3], Plan.MAX_YARDS) }
    if not short(spot.label, Plan.MAX_LABEL) or not spot.x or not spot.y then return nil, BROKEN end
    -- The last cell says which roles stand here, such as "HMR", or E for an
    -- enemy and F for a friend, somebody the raid has to keep alive.
    if c[4] == "E" or c[4] == "F" then
      spot.friend = c[4] == "F" or nil
      plan.enemies[#plan.enemies + 1] = spot
    else
      plan.spots[#plan.spots + 1], byRow[i] = spot, spot
      for role in (c[4] or ""):gmatch("[THMR]") do plan.home[role] = plan.home[role] or spot end
    end
  end
  for _, role in ipairs(Plan.ROLES) do
    if not plan.home[role] or not plan.counts[role] then return nil, BROKEN end
  end
  for i, c in ipairs(floor) do
    local x, y = number(c[1], Plan.MAX_YARDS), number(c[2], Plan.MAX_YARDS)
    if not x or not y then return nil, BROKEN end
    plan.floor[i] = { x = x, y = y }
  end
  for i, c in ipairs(moments) do
    if not short(c[1], Plan.MAX_LABEL) or not short(c[2] or "", Plan.MAX_LABEL) or not short(c[3] or "", Plan.MAX_NOTE) then return nil, BROKEN end
    -- The fourth cell is for the website: whose moment it is.
    if not (c[4] or ""):match("^o?%d?%d?$") then return nil, BROKEN end
    local moves = {}
    if (c[5] or "") ~= "" then
      for _, part in ipairs(split(c[5], "+")) do
        local row, where = part:match("^(%d%d?):(.+)$")
        local spot, to = byRow[tonumber(row or 0)], place(where)
        if not spot or not to or moves[spot] then return nil, BROKEN end
        moves[spot] = to
      end
    end
    plan.moments[i] = { row = i, title = c[1], when = c[2] or "", note = c[3] or "", moves = moves }
  end
  for i, c in ipairs(jobs) do
    local job = { row = i, moment = plan.moments[number(c[1], 100) or 0], label = c[4], hint = c[5] or "" }
    -- Who can do it. An empty cell means anybody.
    if (c[6] or "") ~= "" then
      if not c[6]:match("^[THMR]+$") then return nil, BROKEN end
      job.roles = c[6]
    end
    local role, seat = (c[2] or ""):match("^([THMR])(%d%d?)$")
    if role then
      if tonumber(seat) < 1 or tonumber(seat) > plan.counts[role] or (job.roles and not job.roles:find(role, 1, true)) then return nil, BROKEN end
      job.seat = role .. tonumber(seat)
    elseif c[2] ~= "-" then return nil, BROKEN end
    if c[3] ~= "0" then
      job.spot = byRow[number(c[3], 100) or 0]
      if not job.spot then return nil, BROKEN end
    end
    if not job.moment or not short(job.label, Plan.MAX_LABEL) or job.label == "" or not short(job.hint, Plan.MAX_LABEL) then return nil, BROKEN end
    -- Only some classes can do it: removing a curse, stopping a cast.
    if (c[8] or "") ~= "" then
      job.classes = {}
      for _, code in ipairs(split(c[8], "+")) do
        if not CLASSES[code] then return nil, BROKEN end
        job.classes[CLASSES[code]] = true
      end
    end
    job.same = tonumber((c[9] or ""):match("%d+$"))
    if (c[10] or "") ~= "" then
      job.at = place(c[10])
      if not job.at then return nil, BROKEN end
    end
    plan.jobs[i] = job
  end
  plan.marks = readMarks(f[11] or "", #plan.moments)
  if not plan.marks then return nil, BROKEN end
  -- Two jobs of one person sit on one seat. A job nobody had room for gets a
  -- seat of its own here, so the leader sees it and can give it to somebody.
  for i, job in ipairs(plan.jobs) do
    local root, steps = i, 0
    while plan.jobs[root].same do
      root, steps = plan.jobs[root].same, steps + 1
      if not plan.jobs[root] or steps > #plan.jobs then return nil, BROKEN end
    end
    if job.seat ~= plan.jobs[root].seat then return nil, BROKEN end
    job.key = job.seat or Plan.OPEN .. root
  end
  -- One person stands in one place at a time: the first one counts.
  local places = {}
  for _, job in ipairs(plan.jobs) do
    job.seat = job.key
    if job.at then
      local key = job.seat .. ":" .. job.moment.row
      places[key] = places[key] or job.at
      job.at = places[key]
    end
  end
  return plan
end

-- Seats and people -----------------------------------------------------------

-- The seats that have a job, tanks first and open jobs last. Only these need a name.
function Plan.Seats(plan)
  local out, seen, order = {}, {}, { T = 1, H = 2, M = 3, R = 4, [Plan.OPEN] = 5 }
  for _, job in ipairs(plan.jobs) do
    if job.seat and not seen[job.seat] then
      seen[job.seat] = true
      out[#out + 1] = job.seat
    end
  end
  table.sort(out, function(a, b)
    local ra, rb = order[a:sub(1, 1)], order[b:sub(1, 1)]
    if ra ~= rb then return ra < rb end
    return tonumber(a:sub(2)) < tonumber(b:sub(2))
  end)
  return out
end

local MELEE = { ROGUE = true, WARRIOR = true, PALADIN = true, SHAMAN = true, DRUID = true }

local SURE = { ROGUE = "M", MAGE = "R", WARLOCK = "R", HUNTER = "R" }

-- Returns the role and whether we know it. What the leader picked counts as
-- long as the game still says what it said then; then the role set in the
-- game; then the class. A priest without a role may be a healer or not, so
-- that is only a guess, and the leader sees it as one.
function Plan.RoleOf(picked, gameRole, class)
  gameRole = gameRole or "NONE"
  if type(picked) == "table" and Plan.ROLE_NAMES[picked.role] and picked.game == gameRole then return picked.role, true end
  if gameRole == "TANK" then return "T", true end
  if gameRole == "HEALER" then return "H", true end
  if SURE[class or ""] then return SURE[class], true end
  return MELEE[class or ""] and "M" or "R", gameRole == "DAMAGER" and class ~= "DRUID" and class ~= "SHAMAN"
end

-- Can somebody with this role sit here? The seat's own role can, and so can
-- another one if every job of the seat allows it: a mage removes a curse as
-- well as a healing druid does.
function Plan.Fits(plan, seat, role)
  if role == seat:sub(1, 1) then return true end
  for _, job in ipairs(Plan.JobsOf(plan, seat)) do
    if job.roles and not job.roles:find(role or "?", 1, true) or not job.roles and not Plan.IsOpen(seat) then return false end
  end
  return true
end

-- Can this class do every job of the seat? Returns the first job it can't.
function Plan.Can(plan, seat, class)
  for _, job in ipairs(Plan.JobsOf(plan, seat)) do
    if class and job.classes and not job.classes[class] then return false, job end
  end
  return true
end

-- Gives every seat a name. People keep the seat they have, then the seat they
-- had last time. An empty seat goes to somebody whose class can do its jobs,
-- the seats with the fewest such people first. Nobody else moves, and a seat
-- nobody can fill stays empty, so the leader sees it.
-- raid: a list of { name, role, class, guess, offline }. now and last: seat -> name.
function Plan.Fill(plan, raid, now, last)
  local here, used, out, seats = {}, {}, {}, Plan.Seats(plan)
  for _, person in ipairs(raid) do here[person.name] = person end
  local function take(seat, name, forced)
    local person = name and here[name]
    if out[seat] or not person or used[name] or not Plan.Fits(plan, seat, person.role) then return end
    -- The plan may have changed since: a job never stays with a class that can't do it.
    if not Plan.Can(plan, seat, person.class) then return end
    -- Somebody who loses the connection keeps the seat; nobody offline gets one.
    if person.offline and not forced then return end
    out[seat], used[name] = name, true
  end
  for _, seat in ipairs(seats) do take(seat, now and now[seat], true) end
  for _, seat in ipairs(seats) do take(seat, last and last[seat]) end
  local order, able = {}, {}
  for i, seat in ipairs(seats) do
    able[seat], order[i] = 0, seat
    for _, person in ipairs(raid) do
      if Plan.Fits(plan, seat, person.role) and Plan.Can(plan, seat, person.class) then able[seat] = able[seat] + 1 end
    end
  end
  local place, kept = {}, {}
  for i, seat in ipairs(seats) do place[seat], kept[seat] = i, out[seat] ~= nil end
  table.sort(order, function(a, b)
    if able[a] ~= able[b] then return able[a] < able[b] end
    return place[a] < place[b]
  end)
  -- The seat's own role comes before other roles that can do it too, and
  -- people whose role we know before people we only guess.
  for _, own in ipairs({ true, false }) do
    for _, guess in ipairs({ false, true }) do
      for _, seat in ipairs(order) do
        for _, person in ipairs(raid) do
          if (person.guess or false) == guess and (person.role == seat:sub(1, 1)) == own then take(seat, person.name) end
        end
      end
    end
  end
  -- Still empty: somebody we just seated may be the only one who can do it,
  -- while others can take over from each other. Nobody the leader chose moves.
  local seatOf = {}
  for seat, name in pairs(out) do seatOf[name] = seat end
  local function find(seat, seen)
    for _, moving in ipairs({ false, true }) do
      for _, person in ipairs(raid) do
        local name = person.name
        local from = seatOf[name]
        if not seen[name] and not person.offline and (from ~= nil) == moving and not (from and kept[from])
          and Plan.Fits(plan, seat, person.role) and Plan.Can(plan, seat, person.class) then
          seen[name] = true
          if not from or find(from, seen) then
            out[seat], seatOf[name] = name, seat
            return true
          end
        end
      end
    end
  end
  for _, seat in ipairs(order) do if not out[seat] then find(seat, {}) end end
  return out
end

-- A role that every job of the seat allows, or nil.
function Plan.RoleFor(plan, seat)
  if not Plan.IsOpen(seat) then return seat:sub(1, 1) end
  for _, role in ipairs(Plan.ROLES) do
    if Plan.Fits(plan, seat, role) then return role end
  end
end

-- The leader's own pick wins over ours, unless the person's class can't do the
-- job: then nothing changes, and the job is returned. If the person had another
-- seat, the two swap when the other one can do that job; otherwise that seat is
-- filled again.
function Plan.Put(plan, raid, names, seat, name)
  local out, was, old, here = {}, names[seat], nil, {}
  for s, n in pairs(names) do
    out[s] = n
    if n == name then old = s end
  end
  if was == name then return out end
  for _, person in ipairs(raid) do here[person.name] = person end
  local picked, other = here[name], was and here[was]
  if not picked then return out end
  local can, job = Plan.Can(plan, seat, picked.class)
  if not can then return out, job end
  if not Plan.Fits(plan, seat, picked.role) then
    local role = Plan.RoleFor(plan, seat)
    if not role then return out, Plan.JobsOf(plan, seat)[1] end
    picked.role = role
  end
  out[seat] = name
  if old then out[old] = other and not other.offline and Plan.Fits(plan, old, other.role) and Plan.Can(plan, old, other.class) and was or nil end
  return Plan.Fill(plan, raid, out)
end

-- What changed between two lists of names, in words for the leader. show turns
-- a full name into the one people read.
function Plan.Changes(plan, before, after, show)
  local out = {}
  show = show or function(name) return name end
  for _, seat in ipairs(Plan.Seats(plan)) do
    if before[seat] ~= after[seat] then
      local job = Plan.JobsOf(plan, seat)[1]
      local what = Plan.IsOpen(seat) and "an open job: " or Plan.SeatName(seat) .. ": "
      out[#out + 1] = (after[seat] and show(after[seat]) .. " takes " or "Nobody here can take ") .. what .. job.label .. "."
    end
  end
  return out
end

function Plan.SeatOf(names, name)
  for seat, n in pairs(names or {}) do
    if n == name then return seat end
  end
end

-- Where a seat stands: a place of its own if any job gives one.
function Plan.SpotOf(plan, seat)
  local home = plan.home[seat:sub(1, 1)]
  for _, job in ipairs(Plan.JobsOf(plan, seat)) do
    if job.spot and job.spot ~= home then return job.spot end
  end
  return home
end

-- The same for one person. Somebody who takes a seat with another role, or an
-- open job, stands with their own group. If we only guess the role, there is an
-- answer only when every role but tanks stands in one place. A wrong place is
-- worse than none.
function Plan.PlaceOf(plan, seat, role, known)
  if seat then
    local spot = Plan.SpotOf(plan, seat)
    local other = known and role and role ~= seat:sub(1, 1) and Plan.Fits(plan, seat, role)
    if spot and not (other and spot == plan.home[seat:sub(1, 1)]) then return spot end
  end
  -- An open job their own role can't do: they do it as somebody who can.
  if seat and known and role and Plan.IsOpen(seat) and not Plan.Fits(plan, seat, role) then role = Plan.RoleFor(plan, seat) or role end
  if known and role then return plan.home[role] end
  if plan.home.H == plan.home.M and plan.home.M == plan.home.R then return plan.home.H end
end

-- Where a group stands at a moment. No moment means its usual place.
function Plan.Stand(spot, moment) return moment and moment.moves[spot] or spot end

-- Where one person stands at a moment: a place of their own if their job then
-- has one, else with their group, wherever that is then.
function Plan.PlaceAt(plan, seat, role, known, moment)
  for _, job in ipairs(Plan.JobsOf(plan, seat)) do
    if job.at and job.moment == moment then return job.at end
  end
  local spot = Plan.PlaceOf(plan, seat, role, known)
  return spot and Plan.Stand(spot, moment)
end

local function yards(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end

-- How far from the boss, for everybody who reads it without the map.
-- side: also to which side of the boss. Without a real map: where on the drawing.
local WINDS = { "east", "southeast", "south", "southwest", "west", "northwest", "north", "northeast" }
local SIDES = { "right", "lower right", "bottom", "lower left", "left", "upper left", "top", "upper right" }
function Plan.Away(plan, p, side)
  local enemy = plan.enemies[1]
  local boss, from = enemy and enemy.label or "", enemy or { x = 0, y = 0 }
  local far = math.floor(yards(p, from) + 0.5)
  local real = ns.PlanMaps and ns.PlanMaps.bosses[plan.encounter]
  local wind = side and far > 0 and (real and WINDS or SIDES)[math.floor(math.atan2(p.y - from.y, p.x - from.x) / (math.pi / 4) + 0.5) % 8 + 1]
  return "about " .. far .. " yards " .. (wind and real and wind .. " of " or "from ") .. (boss ~= "" and boss or "the boss")
    .. (wind and not real and ", " .. wind .. " on the map" or "")
end

-- The moments at which one person leaves their usual place. The same place has
-- the same number, so the map shows it once. from: their usual place. If we
-- don't know which group is theirs, they get every group's moves, with its name
-- in spot.
function Plan.Moves(plan, seat, role, known)
  local usual, out, last = Plan.PlaceOf(plan, seat, role, known), {}, 0
  local function go(moment, to, from, spot)
    if from and yards(to, from) < 1 then return end
    local n
    for _, other in ipairs(out) do
      -- Only the place the map shows counts, or many small steps end up far away.
      if other.first and yards(other, to) < 2 then n = n or other.number end
    end
    local first = not n or nil
    if first then last = last + 1; n = last end
    out[#out + 1] = { first = first, moment = moment, x = to.x, y = to.y, number = n, from = from, spot = spot }
  end
  for _, moment in ipairs(plan.moments) do
    local to = Plan.PlaceAt(plan, seat, role, known, moment)
    if to then go(moment, to, usual)
    else
      for _, spot in ipairs(plan.spots) do
        if moment.moves[spot] then go(moment, moment.moves[spot], spot, spot) end
      end
    end
  end
  return out
end

function Plan.JobsOf(plan, seat)
  local out = {}
  for _, job in ipairs(plan.jobs) do
    if seat and job.seat == seat then out[#out + 1] = job end
  end
  return out
end

-- Raid chat, for people without the addon: one moment a line, cut at a comma,
-- and inside a long part between two letters.
-- short: too many lines with whole headings, so long ones are cut, and groups
-- that stay where the moment above sent them aren't told again one by one.
function Plan.ChatLines(plan, names, show, short)
  show = show or function(name) return name end
  local out = { (cut("WowCoach plan: " .. plan.boss, Plan.CHAT_SIZE)) }
  local before   -- where the groups stood at the moment above
  for _, moment in ipairs(plan.moments) do
    local parts, longest = {}, 0
    local function add(part)
      parts[#parts + 1] = part
      longest = math.max(longest, #part)
    end
    local moves, places = {}, {}
    for _, spot in ipairs(plan.spots) do
      local to = moment.moves[spot]
      if to and yards(to, spot) >= 1 then
        moves[#moves + 1] = spot.label .. " moves: " .. Plan.Away(plan, to, true)
      end
      -- Every group, also one whose step is too small to tell.
      to = to or spot
      places[#places + 1] = to.x .. ":" .. to.y
    end
    places = table.concat(places, " ")
    if short and #moves > 1 and places == before then moves = { "Groups stay where the last moment sent them" } end
    before = places
    for _, move in ipairs(moves) do add(move) end
    for _, job in ipairs(plan.jobs) do
      if job.moment == moment then
        -- One person stands in one place, also with two jobs.
        local at, hint = nil, job.hint
        for _, other in ipairs(Plan.JobsOf(plan, job.seat)) do
          if other.moment == moment then at = at or other.at end
        end
        local spot = not at and Plan.SpotOf(plan, job.seat)
        if spot and spot ~= plan.home[job.seat:sub(1, 1)] and spot.label ~= "" and job.hint ~= spot.label then hint = (hint ~= "" and hint .. ", " or "") .. spot.label end
        hint = hint .. (at and (hint ~= "" and ", " or "") .. Plan.Away(plan, at, true) or "")
        local who = names[job.seat] and show(names[job.seat]) or Plan.IsOpen(job.seat) and "nobody yet" or Plan.SeatName(job.seat)
        add(job.label .. " = " .. who .. (hint ~= "" and " (" .. hint .. ")" or ""))
      end
    end
    if moment.note ~= "" then add(moment.note) end
    -- What doesn't fit whole gets its number, so two long ones stay two.
    local head = moment.title .. (moment.when ~= "" and " (" .. moment.when .. ")" or "")
    if #head > 160 and (short or #head + 2 + longest > Plan.CHAT_SIZE) then head = cut(moment.title, 60) .. (moment.when ~= "" and " (" .. cut(moment.when, 80) .. "...)" or "") .. " #" .. moment.row end
    head = head .. ": "
    local line, empty = head, true
    for _, part in ipairs(parts) do
      while part ~= "" do
        local room = Plan.CHAT_SIZE - #line - (empty and 0 or 2)
        if #part > room and not empty then
          out[#out + 1] = line
          line, empty = head, true
        else
          local now
          now, part = cut(part, room)
          line, empty = line .. (empty and "" or ", ") .. now, false
        end
      end
    end
    if not empty then out[#out + 1] = line end
  end
  if not short and #out > Plan.MAX_LINES then return Plan.ChatLines(plan, names, show, true) end
  return out
end

-- Changing a plan ---------------------------------------------------------------
-- The leader's changes are made on the rows of the text, not on the plan that
-- was read from it: cells this addon doesn't know stay as they are, and the new
-- text goes through Plan.Read like any other. So a changed plan is still a plan
-- for every raider's addon and for the website.

local Edit = {}
Plan.Edit = Edit

local settle
function Edit.Open(text)
  local f = split(text, "~")
  return settle { head = { f[1], f[2], f[3], f[4] }, counts = split(f[5], "."), spots = rows(f[6]), floor = f[7], moments = rows(f[8]), jobs = rows(f[9]),
    marks = Plan.Read(text).marks, kept = nil }
end

function Edit.Text(doc)
  local function field(list)
    local out = {}
    for i, cells in ipairs(list) do
      local row = {}
      for c = 1, #cells do row[c] = escape(cells[c]) end
      out[i] = table.concat(row, ",")
    end
    return table.concat(out, ";")
  end
  local text = table.concat({ doc.head[1], doc.head[2], doc.head[3], doc.head[4], table.concat(doc.counts, "."), field(doc.spots), doc.floor, field(doc.moments), field(doc.jobs) }, "~")
  text = text .. "~" .. Plan.Check(text)
  if #doc.marks == 0 then return text end
  local drawn = writeMarks(doc.marks)
  return text .. "~" .. drawn .. "~" .. Plan.Check(drawn)
end

-- Too long for one plan? In words for the leader, before Plan.Read refuses it.
function Edit.Problem(doc)
  local f = split(Edit.Text(doc), "~")
  if #table.concat(f, "~", 1, 10) > Plan.MAX_TEXT then return "The plan is as long as it can be. Shorten or remove something first." end
  if #doc.marks > Plan.MAX_MARKS or #(f[11] or "") > Plan.MAX_DRAWN then return "That is as much as the map can hold. Remove a drawing first." end
end

local function put(cells, i, value)
  for c = #cells + 1, i do cells[c] = "" end
  cells[i] = tostring(value)
end

-- Cuts at a whole letter, so what is typed always fits.
-- Lines typed below each other stay apart.
local function typed(value) return clean((tostring(value or ""):gsub("%s*[\r\n]+%s*", " "))) end
function Edit.Words(value) return (cut(typed(value), Plan.MAX_WORDS)) end
function Edit.Set(cells, i, value, size) put(cells, i, (cut(typed(value), size or Plan.MAX_LABEL))) end

-- "same" links jobs of one person: the row of the first one.
local function root(doc, i)
  for _ = 1, #doc.jobs do
    local same = tonumber((doc.jobs[i][9] or ""):match("%d+$"))
    if not same or not doc.jobs[same] then break end
    i = same
  end
  return i
end

-- One person stands in one place at a time, as Plan.Read says.
function settle(doc)
  local places = {}
  for i, cells in ipairs(doc.jobs) do
    if (cells[10] or "") ~= "" then
      local key = cells[1] .. ":" .. (cells[2] ~= "-" and cells[2] or root(doc, i))
      places[key] = places[key] or cells[10]
      cells[10] = places[key]
    end
  end
  return doc
end

local function link(cells, to) put(cells, 9, (cells[9] or ""):match("^%a*") .. (to or "")) end

-- Keeps the jobs for which keep(row, cells) is true. doc.kept is for the names
-- of open jobs, which are called by the first job of one person: where that one
-- went, or the first that is left of them.
local function keepJobs(doc, keep)
  local roots, jobs, first, kept = {}, {}, {}, {}
  for i in ipairs(doc.jobs) do roots[i] = root(doc, i) end
  for i, cells in ipairs(doc.jobs) do
    if keep(i, cells) then
      jobs[#jobs + 1] = cells
      link(cells, first[roots[i]])
      first[roots[i]] = first[roots[i]] or #jobs
    end
  end
  for i in ipairs(roots) do if roots[i] == i then kept[i] = first[i] end end
  doc.jobs, doc.kept = jobs, kept
end

function Edit.RemoveJob(doc, row) keepJobs(doc, function(i) return i ~= row end) end

function Edit.AddJob(doc, moment)
  doc.jobs[#doc.jobs + 1] = { tostring(moment), "-", "0", "New job", "", "", "", "", "", "" }
end

-- Only this one job goes to another seat ("T1", or "-" for an open job). The
-- same person's other jobs stay together where they are.
function Edit.SetSeat(doc, row, seat)
  local cells, old, first, open = doc.jobs[row], root(doc, row), nil, {}
  for i in ipairs(doc.jobs) do if root(doc, i) == i then open[i] = i end end
  for i, other in ipairs(doc.jobs) do
    if i ~= row and root(doc, i) == old then first = first or i end
  end
  local mates = {}
  for i in ipairs(doc.jobs) do if i ~= row and root(doc, i) == old then mates[#mates + 1] = i end end
  for _, i in ipairs(mates) do link(doc.jobs[i], i ~= first and first or nil) end
  if first and old == row then
    doc.kept = open
    doc.kept[row] = first   -- the person stays with the others
  end
  link(cells)
  -- The job's only person goes with it, if the new seat has nobody yet.
  local from, to = cells[2] ~= "-" and cells[2] or Plan.OPEN .. row, seat ~= "-" and seat or Plan.OPEN .. row
  local alone = old == row and not first and from ~= to
  for i, other in ipairs(doc.jobs) do if i ~= row and (other[2] == from or other[2] == to) then alone = false end end
  if alone then doc.given = { from, to } end
  put(cells, 2, seat)
  -- One person stands in one place at a time: the one they already have.
  for i, other in ipairs(doc.jobs) do
    if i ~= row and seat ~= "-" and other[2] == seat and other[1] == cells[1] and (other[10] or "") ~= "" and (cells[10] or "") ~= "" then
      put(cells, 10, other[10])
      break
    end
  end
  -- The leader's word counts: a role that couldn't take the job now can.
  local role = seat:match("^[THMR]")
  if role and (cells[6] or "") ~= "" and not cells[6]:find(role, 1, true) then put(cells, 6, cells[6] .. role) end
end

-- to: old row -> new row, or nil when the moment is gone with its jobs.
local function renumberMoments(doc, to)
  keepJobs(doc, function(_, cells) return to[tonumber(cells[1])] ~= nil end)
  for _, cells in ipairs(doc.jobs) do cells[1] = tostring(to[tonumber(cells[1])]) end
  local marks = {}
  for _, mark in ipairs(doc.marks) do
    if mark.moment == 0 or to[mark.moment] then
      mark.moment = mark.moment == 0 and 0 or to[mark.moment]
      marks[#marks + 1] = mark
    end
  end
  doc.marks = marks
end

function Edit.AddMoment(doc, behind)
  local to = {}
  for i = 1, #doc.moments do to[i] = i > behind and i + 1 or i end
  renumberMoments(doc, to)
  table.insert(doc.moments, behind + 1, { "New moment", "", "", "o", "" })
end

function Edit.RemoveMoment(doc, row)
  local to = {}
  for i = 1, #doc.moments do if i ~= row then to[i] = i > row and i - 1 or i end end
  renumberMoments(doc, to)
  table.remove(doc.moments, row)
end

function Edit.MoveMoment(doc, row, by)
  local other, to = row + by, {}
  if not doc.moments[other] then return end
  for i = 1, #doc.moments do to[i] = i == row and other or i == other and row or i end
  renumberMoments(doc, to)
  doc.moments[row], doc.moments[other] = doc.moments[other], doc.moments[row]
end

-- "2:-14:30+3:0:22" as a table, row -> place, and back.
local function readMoves(cell)
  local out = {}
  for _, part in ipairs((cell or "") ~= "" and split(cell, "+") or {}) do
    local row, where = part:match("^(%d%d?):(.+)$")
    if row then out[tonumber(row)] = where end
  end
  return out
end

local function writeMoves(cells, moves)
  local list, out = {}, {}
  for row in pairs(moves) do list[#list + 1] = row end
  table.sort(list)
  for i, row in ipairs(list) do out[i] = row .. ":" .. moves[row] end
  put(cells, 5, table.concat(out, "+"))
end

local function yard(v) return math.max(-Plan.MAX_YARDS, math.min(Plan.MAX_YARDS, math.floor(v + 0.5))) end

-- Moves a group: its usual place (moment 0), or where it stands at one moment.
-- Back on its usual place it has no move any more.
function Edit.MoveGroup(doc, row, moment, x, y)
  x, y = yard(x), yard(y)
  local spot = doc.spots[row]
  if moment == 0 then
    put(spot, 2, x)
    put(spot, 3, y)
    return
  end
  local moves, dx, dy = readMoves(doc.moments[moment][5]), tonumber(spot[2]) - x, tonumber(spot[3]) - y
  moves[row] = dx * dx + dy * dy >= 1 and x .. ":" .. y or nil
  writeMoves(doc.moments[moment], moves)
end

-- One person's own place at the moment of their job.
function Edit.MovePerson(doc, job, x, y)
  local cells = doc.jobs[job]
  local where, seat, first = yard(x) .. ":" .. yard(y), cells[2], root(doc, job)
  put(cells, 10, where)
  -- Their other jobs then are done in the same place.
  for i, other in ipairs(doc.jobs) do
    if other[1] == cells[1] and (other[10] or "") ~= "" and (seat ~= "-" and other[2] == seat or root(doc, i) == first) then put(other, 10, where) end
  end
end

function Edit.AddGroup(doc) doc.spots[#doc.spots + 1] = { "New group", "0", "14", "" } end

-- A role stands with one group.
function Edit.SetRole(doc, row, role)
  -- Jobs that stood with the role's old group go along. A job that has this
  -- group for itself keeps it, also when the role leaves again: its 11th cell
  -- says so, because then both look the same.
  for i, cells in ipairs(doc.jobs) do
    local old = doc.spots[tonumber(cells[3]) or 0]
    if old and (doc.jobs[root(doc, i)][2] or ""):sub(1, 1) == role and not (old[4] or ""):find("[EF]") then
      if not (old[4] or ""):find(role, 1, true) then
        if old == doc.spots[row] then put(cells, 11, "own") end
      elseif cells[11] ~= "own" then put(cells, 3, "0") end
    end
  end
  for i, cells in ipairs(doc.spots) do
    if cells[4] ~= "E" and cells[4] ~= "F" then
      local rest = (cells[4] or ""):gsub(role, "")
      put(cells, 4, i == row and rest .. role or rest)
    end
  end
end

-- Its roles go to the first other group, its jobs back to their role's group.
function Edit.RemoveGroup(doc, row)
  local heir
  for i, cells in ipairs(doc.spots) do
    if i ~= row and cells[4] ~= "E" and cells[4] ~= "F" then heir = heir or i end
  end
  if not heir then return "A plan needs at least one group." end
  put(doc.spots[heir], 4, (doc.spots[heir][4] or "") .. (doc.spots[row][4] or ""))
  local function new(i) if i ~= row then return i > row and i - 1 or i end end
  for _, cells in ipairs(doc.moments) do
    if (cells[5] or "") ~= "" then
      local moves = {}
      for i, where in pairs(readMoves(cells[5])) do if new(i) then moves[new(i)] = where end end
      writeMoves(cells, moves)
    end
  end
  for _, cells in ipairs(doc.jobs) do
    if cells[3] ~= "0" then cells[3] = tostring(new(tonumber(cells[3])) or 0) end
    -- The groups a job is for, in order.
    if (cells[7] or "") ~= "" then
      local list = {}
      for n in cells[7]:gmatch("%d+") do list[#list + 1] = new(tonumber(n)) end
      cells[7] = table.concat(list, "+")
    end
  end
  table.remove(doc.spots, row)
end

-- How many of a role the plan is for. Seats with a job stay.
function Edit.SetCount(doc, role, by)
  for i, r in ipairs(Plan.ROLES) do
    if r == role then
      local n = tonumber(doc.counts[i]) + by
      if n < 0 or n > Plan.MAX_ROLE then return "" end
      for _, cells in ipairs(doc.jobs) do
        if cells[2]:sub(1, 1) == role and tonumber(cells[2]:sub(2)) > n then
          return Plan.SeatName(role .. n + 1) .. " still has a job. Give it to somebody else first."
        end
      end
      doc.counts[i] = tostring(n)
    end
  end
end

-- Messages between raiders -----------------------------------------------------
--   P:id:part:parts:text   a piece of the plan line and the names
--   G:id                   "it arrived"
--   R:id                   "I pressed Got it"
--   N:id:3.7               "pieces 3 and 7 didn't arrive"
--   Q                      "I'm new here: is there a plan?"

function Plan.Pack(plan, names, id)
  local list = {}
  for _, seat in ipairs(Plan.Seats(plan)) do
    if names[seat] then list[#list + 1] = seat .. "=" .. escape(names[seat]) end
  end
  local body = table.concat(list, ";")
  local rest, parts, out = plan.text .. "~" .. body .. "~" .. Plan.Check(body), {}, {}
  while rest ~= "" do parts[#parts + 1], rest = cut(rest, Plan.PART_SIZE) end
  for i, part in ipairs(parts) do out[i] = string.format("P:%s:%d:%d:%s", id, i, #parts, part) end
  return out
end

-- The number of a sent plan: how many this sender sent, the server's time, and
-- the sender. It is always later than the plan the sender has seen last, so
-- whoever sends on purpose is never overruled by an older one.
function Plan.NewId(count, now, sender, seen)
  local last = tonumber(tostring(seen or ""):match("(%d%d%d%d%d%d%d%d%d%d)%x%x%x%x%x%x%x%x$"))
  return string.format("%d%010d%s", count, math.max(now, last and last + 1 or 0), Plan.Mark(sender))
end

-- An id only its own addon would write: the time in it isn't in the future, or
-- nobody could ever send a later plan. A few minutes are for clocks that differ.
function Plan.GoodId(id, now)
  local at = tostring(id or ""):match("^%d%d?%d?%d?(%d%d%d%d%d%d%d%d%d%d)%x%x%x%x%x%x%x%x$")
  return at ~= nil and tonumber(at) <= now + 300
end

-- Does a plan that just came in replace the one we have? Everybody ends with
-- the same one, whatever arrived first, because this is one fixed order: the
-- later plan counts, and in the same second one of the two, always the same. Not
-- the raid leader's: a rank can change while the pieces are on their way.
-- new, old: { id, by = who sent it }
function Plan.Replaces(new, old)
  if new.id == old.id and new.by == old.by then return false end  -- the same plan again
  local function parts(id) return tostring(id or ""):match("(%d%d%d%d%d%d%d%d%d%d)(%x%x%x%x%x%x%x%x)$") end
  local at, by = parts(new.id)
  local was, from = parts(old.id)
  if not at or not was then return true end
  if at ~= was then return at > was end
  if by ~= from then return by < from end
  return tostring(new.by) < tostring(old.by)
end

-- The pieces of a sender's plan that didn't come, once nothing has for a while.
-- Asked at most three times for one plan; Plan.Asked counts what really went out.
function Plan.Missing(waiting, sender, id, now, quiet)
  local w = waiting[sender] and waiting[sender][id]
  if not w or now - w.at < quiet or (w.asked or 0) >= 3 then return end
  local out = {}
  for i = 1, w.n do if not w.parts[i] then out[#out + 1] = i end end
  return table.concat(out, ".")
end

-- The pieces we have wait for the answer, however long the fight before it was.
function Plan.Asked(waiting, sender, id, now)
  local w = waiting[sender] and waiting[sender][id]
  if w then w.asked, w.at = (w.asked or 0) + 1, now end
end

-- Is a plan on its way to us right now?
function Plan.Coming(waiting, now)
  for _, plans in pairs(waiting) do
    for _, w in pairs(plans) do
      if now - w.at <= Plan.WAIT then return true end
    end
  end
  return false
end

-- Collects the pieces. Returns the plan and the names once all are here.
-- waiting: a table the caller keeps. A damaged or endless plan is dropped.
-- Every plan has its own pieces: a late one of the last plan disturbs nothing.
function Plan.Take(waiting, sender, message, now)
  local id, i, n, part = tostring(message):match("^P:(%w+):(%d+):(%d+):(.*)$")
  i, n = tonumber(i), tonumber(n)
  if not id or #id > 32 or n < 1 or n > Plan.MAX_PARTS or i < 1 or i > n or #part > 255 then return end
  local mine = waiting[sender] or {}
  waiting[sender] = mine
  local w = mine[id]
  if not w or w.n ~= n or now - w.at > Plan.WAIT then
    -- At most four unfinished plans of one sender: the one that waits longest goes.
    local open, oldest = 0, nil
    for other, x in pairs(mine) do
      if now - x.at > Plan.WAIT then mine[other] = nil
      else
        open = open + 1
        if not oldest or x.at < mine[oldest].at then oldest = other end
      end
    end
    if open >= 4 and oldest ~= id then mine[oldest] = nil end
    w = { n = n, got = 0, parts = {}, at = now }
    mine[id] = w
  end
  if not w.parts[i] then w.got = w.got + 1 end
  w.parts[i], w.at = part, now
  if w.got < n then return end
  mine[id] = nil
  if not next(mine) then waiting[sender] = nil end
  local f = split(table.concat(w.parts), "~")
  -- 10 or 12 fields of the plan, then the names and their check.
  if (#f ~= 12 and #f ~= 14) or Plan.Check(f[#f - 1]) ~= f[#f] then return end
  local given = f[#f - 1]
  local plan = Plan.Read(table.concat(f, "~", 1, #f - 2))
  if not plan then return end
  local names, used = {}, {}
  if given ~= "" then
    for _, pair in ipairs(split(given, ";")) do
      local seat, name = pair:match("^([THMRJ]%d%d?)=(.+)$")
      name = name and unescape(name)
      -- A seat of this plan, and nobody in two of them.
      if not seat or #name > Plan.MAX_NAME or used[name] or names[seat] or #Plan.JobsOf(plan, seat) == 0 then return end
      names[seat], used[name] = name, true
    end
  end
  return plan, names, id
end

return Plan
