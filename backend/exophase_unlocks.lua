--- The player's unlocks for an achievement list linked by hand from an Exophase page (ADR-0122 phase 2; 0.8.1).
---
--- Until 0.8.1 a linked list was the page's awards and nothing else: no unlock was ever asked for (8thhood, 2026-12-06,
--- Forza Horizon 5 and Tony Hawk's Pro Skater 3 + 4 linked from their Xbox pages: "the list comes, nothing is unlocked").
---
---   1. Exophase: the game on the player's public Exophase profile (Settings > Third-party > Exophase), found by the
---      page's slug; its earned awards carry the page's own ids, so they map one to one.
---   2. Xbox Live, for a page of an Xbox game when Exophase has no answer (no profile set, the game not on it yet, or
---      Exophase paused): the played title with the list's name, its unlocks matched to the list by achievement name.
---
--- Each call is one log line in the plugin log ([exophase:unlocks]) with what answered and the counts, or why
--- nothing did, per source. No name, id or address goes in it.

local M = {}

--- Injectable for tests. nil = the real dependency.
M.deps = {
  exophase = nil, -- nil = exophase_web (earned_for_page)
  xbox = nil,     -- nil = xbox_live (status, find_title, achievements)
  log = nil,      -- fun(line) ; nil = plog.event("exophase:unlocks", line)
}

local function log(line)
  if M.deps.log then return M.deps.log(line) end
  pcall(function() require("plog").event("exophase:unlocks", line) end)
end

--- An achievement name, compared without case or punctuation (pure).
function M.norm(s)
  return (tostring(s or ""):lower():gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Whether a page is an Xbox game's (its slug ends in "-xbox"). Pure.
function M.is_xbox_page(url)
  local slug = tostring(url or ""):match("/game/([^/#]+)")
  return slug ~= nil and slug:lower():match("%-xbox$") ~= nil
end

local function count(t)
  local n = 0
  for _ in pairs(t or {}) do n = n + 1 end
  return n
end

--- Exophase's earned map ({ id = unix }) kept to the list's ids, as stored unlocks. Pure.
function M.from_exophase(schema, earned)
  local ids, out, outside = {}, {}, 0
  for _, a in ipairs(type(schema.achievements) == "table" and schema.achievements or {}) do ids[tostring(a.id)] = true end
  for id, t in pairs(earned or {}) do
    if ids[tostring(id)] then out[tostring(id)] = { unlocked_time = tonumber(t) or 0 } else outside = outside + 1 end
  end
  return out, outside
end

--- Xbox Live's set ({ achievements = { {id, name} }, unlocks = { id = unix } }) mapped onto the list by name. A name the
--- list has twice is left out (it could be either). Pure. Returns unlocks, unmatched.
function M.from_xbox(schema, set)
  local by_name, twice = {}, {}
  for _, a in ipairs(type(schema.achievements) == "table" and schema.achievements or {}) do
    local n = M.norm(a.name)
    if n ~= "" then
      if by_name[n] then twice[n] = true else by_name[n] = tostring(a.id) end
    end
  end
  local names = {}
  for _, a in ipairs(type(set.achievements) == "table" and set.achievements or {}) do names[tostring(a.id)] = M.norm(a.name) end
  local out, unmatched = {}, 0
  for xid, t in pairs(set.unlocks or {}) do
    local n = names[tostring(xid)]
    local id = n and not twice[n] and by_name[n] or nil
    if id then out[id] = { unlocked_time = tonumber(t) or 0 } else unmatched = unmatched + 1 end
  end
  return out, unmatched
end

--- The unlocks for a linked list. `schema` is the stored list (exophase_url, title, achievements).
--- Returns { unlocks = { [id] = { unlocked_time } }, via = "exophase"|"xbox" } or nil and why (every source's reason).
function M.fetch(schema)
  if type(schema) ~= "table" or type(schema.exophase_url) ~= "string" then return nil, "not a linked list" end
  local total = type(schema.achievements) == "table" and #schema.achievements or 0
  local exo = M.deps.exophase or require("exophase_web")
  local ok, res, why = pcall(exo.earned_for_page, schema.exophase_url, schema.title)
  if not ok then res, why = nil, "error: " .. tostring(res):sub(1, 80) end
  if res then
    local unlocks, outside = M.from_exophase(schema, res.unlocks)
    log(string.format("answered by exophase: list=%d unlocked=%d not-in-list=%d match=%s platform=%s",
      total, count(unlocks), outside, tostring(res.match), tostring(res.env)))
    return { unlocks = unlocks, via = "exophase" }
  end
  local exo_why = tostring(why or "no answer")

  if not M.is_xbox_page(schema.exophase_url) then
    log(string.format("no unlocks: exophase=%s; xbox=not an Xbox page", exo_why))
    return nil, "exophase: " .. exo_why
  end
  local live = M.deps.xbox or require("xbox_live")
  local okS, st = pcall(live.status)
  if not okS or type(st) ~= "table" or not st.signed_in then
    log(string.format("no unlocks: exophase=%s; xbox=not signed in", exo_why))
    return nil, "exophase: " .. exo_why .. "; xbox: not signed in"
  end
  local okT, tid, terr = pcall(live.find_title, schema.title)
  if not okT or not tid then
    local w = okT and tostring(terr or "no answer") or "error"
    log(string.format("no unlocks: exophase=%s; xbox=%s", exo_why, w))
    return nil, "exophase: " .. exo_why .. "; xbox: " .. w
  end
  local okA, set, aerr = pcall(live.achievements, tid)
  if not okA or type(set) ~= "table" then
    local w = okA and tostring(aerr or "no answer") or "error"
    log(string.format("no unlocks: exophase=%s; xbox achievements=%s", exo_why, w))
    return nil, "exophase: " .. exo_why .. "; xbox: " .. w
  end
  local unlocks, unmatched = M.from_xbox(schema, set)
  log(string.format("answered by xbox (exophase=%s): list=%d xbox-list=%d xbox-unlocked=%d matched-by-name=%d unmatched=%d",
    exo_why, total, #(set.achievements or {}), count(set.unlocks), count(unlocks), unmatched))
  return { unlocks = unlocks, via = "xbox" }
end

return M
