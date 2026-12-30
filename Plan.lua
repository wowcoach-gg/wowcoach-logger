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
Plan.MAX_PARTS = 24
Plan.PART_SIZE = 220        -- the game takes 255 bytes in one message
Plan.CHAT_SIZE = 240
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
  if #text > Plan.MAX_TEXT + 100 then return nil, "This is not a WowCoach plan. Copy it from the raid plan page." end
  text = text:gsub("[\r\n]", ""):match("^%s*(.-)%s*$")
  if text:sub(1, 4) ~= "WC1~" then
    if text:match("^WC%d+~") then return nil, "This plan needs a newer version of the addon." end
    return nil, "This is not a WowCoach plan. Copy it from the raid plan page."
  end
  local f = split(text, "~")
  if #text > Plan.MAX_TEXT or #f ~= 10 or Plan.Check(table.concat(f, "~", 1, 9)) ~= f[10] then
    return nil, "Part of the plan is missing. Copy it again."
  end
  local BROKEN = "This plan has a mistake in it. Copy it again from the raid plan page."
  local plan = { text = text, encounter = number(f[2], 1e7), boss = unescape(f[4]), counts = {}, spots = {}, floor = {}, enemies = {}, home = {}, moments = {}, jobs = {} }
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
    local spot = { label = c[1], x = number(c[2], Plan.MAX_YARDS), y = number(c[3], Plan.MAX_YARDS) }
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
    plan.moments[i] = { title = c[1], when = c[2] or "", note = c[3] or "", moves = moves }
  end
  for i, c in ipairs(jobs) do
    local job = { moment = plan.moments[number(c[1], 100) or 0], label = c[4], hint = c[5] or "" }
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
  for _, job in ipairs(plan.jobs) do job.seat = job.key end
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
  local place = {}
  for i, seat in ipairs(seats) do place[seat] = i end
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
  return out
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
    picked.role = Plan.IsOpen(seat) and Plan.JobsOf(plan, seat)[1].roles:sub(1, 1) or seat:sub(1, 1)
  end
  out[seat] = name
  if old then out[old] = other and Plan.Fits(plan, old, other.role) and Plan.Can(plan, old, other.class) and was or nil end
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
function Plan.Away(plan, p)
  local boss = plan.enemies[1] and plan.enemies[1].label or ""
  return "about " .. math.floor(yards(p, { x = 0, y = 0 }) + 0.5) .. " yards from " .. (boss ~= "" and boss or "the boss")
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
      if yards(other, to) < 2 then n = n or other.number end
    end
    if not n then last = last + 1; n = last end
    out[#out + 1] = { moment = moment, x = to.x, y = to.y, number = n, from = from, spot = spot }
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
function Plan.ChatLines(plan, names, show)
  show = show or function(name) return name end
  local out = { (cut("WowCoach plan: " .. plan.boss, Plan.CHAT_SIZE)) }
  for _, moment in ipairs(plan.moments) do
    local head = cut(moment.title, 60) .. ": "
    local line, empty = head, true
    local function add(part)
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
    for _, spot in ipairs(plan.spots) do
      local to = moment.moves[spot]
      if to and yards(to, spot) >= 1 then add(spot.label .. " moves: " .. Plan.Away(plan, to)) end
    end
    for _, job in ipairs(plan.jobs) do
      if job.moment == moment then
        local hint = job.hint .. (job.at and (job.hint ~= "" and ", " or "") .. Plan.Away(plan, job.at) or "")
        local who = names[job.seat] and show(names[job.seat]) or Plan.IsOpen(job.seat) and "nobody yet" or Plan.SeatName(job.seat)
        add(job.label .. " = " .. who .. (hint ~= "" and " (" .. hint .. ")" or ""))
      end
    end
    if moment.note ~= "" then add(moment.note) end
    if not empty then out[#out + 1] = line end
  end
  return out
end

-- Messages between raiders -----------------------------------------------------
--   P:id:part:parts:text   a piece of the plan line and the names
--   G:id                   "it arrived"
--   R:id                   "I pressed Got it"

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
  return string.format("%d%010d%s", count, math.max(now, last and last + 1 or 0), Plan.Check(sender))
end

-- Does a plan that just came in replace the one we have? Everybody ends with
-- the same one, whatever arrived first, because this is one fixed order: the
-- later plan counts; in the same second the raid leader's; then one of the two
-- assistants', always the same.
-- new, old: { id, rank }
function Plan.Replaces(new, old)
  if new.id == old.id then return false end  -- the same plan again
  local function parts(id) return tostring(id or ""):match("(%d%d%d%d%d%d%d%d%d%d)(%x%x%x%x%x%x%x%x)$") end
  local at, by = parts(new.id)
  local was, from = parts(old.id)
  if not at or not was then return true end
  if at ~= was then return at > was end
  if new.rank ~= old.rank then return (new.rank or 0) > (old.rank or 0) end
  return by < from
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
  local f = split(table.concat(w.parts), "~")
  if #f ~= 12 or Plan.Check(f[11]) ~= f[12] then return end
  local plan = Plan.Read(table.concat(f, "~", 1, 10))
  if not plan then return end
  local names, used = {}, {}
  if f[11] ~= "" then
    for _, pair in ipairs(split(f[11], ";")) do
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
