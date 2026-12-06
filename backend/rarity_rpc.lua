--- steam-cartridges - rarity an extension provides for emulator trophy lists (core API 1.4.0, ADR-0123).
---
--- RPCS3, shadPS4, Vita3K and Xenia files hold no rarity: their sets carry a per-grade default (5 / 15 / 30 / 60 %).
--- An extension (steam-cartridges-third-party, from Exophase) reads the real figures and writes them here. The core never
--- asks the web for them and never needs them: without a provider, or when the provider's site is down, the sets keep
--- their defaults and everything else works as before.
---
---   ListRaritySets       {}                                    -> { ok, sets = { { appid, title, platform, achievements = { {id, name} } } } }
---   SetAchievementRarity { appid, rarity = { [id] = pct }, provider } -> { ok, written, part } | { error }

local core  = require("rpc")
local store = require("achievements_store")

local method = core.method
local M = {}

--- At most this many sets per answer (an extension works through them a few per start).
M.MAX_SETS = 50

function M.list_sets(_)
  local sets = store.rarity_wanted()
  local out = {}
  for i = 1, math.min(#sets, M.MAX_SETS) do out[i] = sets[i] end
  -- A Lua empty table reaches the frontend as {} (guardrail 21): the caller coerces with Array.isArray.
  return { ok = true, sets = out, total = #sets }
end

function M.set_rarity(data)
  local appid = tonumber(data and data.appid)
  if not appid or appid < 0x80000000 then return { error = "not a shortcut appid" } end
  if type(data.rarity) ~= "table" then return { error = "no rarity" } end
  local provider = tostring(data.provider or "provider"):gsub("[^%w%-_]", ""):sub(1, 32)
  local n, why = store.set_rarity(appid, data.rarity, provider)
  if not n then return { error = why } end
  require("logger"):info(string.format("[rarity] %s wrote %d figure(s) for shortcut %d", provider, n, appid))
  return { ok = true, written = n, part = require("ach_service").local_part(appid) }
end

M.ListRaritySets = method("ListRaritySets", M.list_sets)
M.SetAchievementRarity = method("SetAchievementRarity", M.set_rarity)

--- Hand-linked Exophase shortcuts (`source == "exophase"`). Disk only.
function M.list_exophase_sets(_)
  local sets = store.exophase_wanted()
  local out = {}
  for i = 1, math.min(#sets, M.MAX_SETS) do out[i] = sets[i] end
  return { ok = true, sets = out, total = #sets }
end

--- Updates unlocks on a hand-linked Exophase shortcut from a provider (Exophase public profile or Xbox Live fallback).
function M.report_exophase_unlocks(data)
  local appid = tonumber(data and data.appid)
  if not appid or appid < 0x80000000 then return { error = "not a shortcut appid" } end
  if type(data.unlocks) ~= "table" then return { error = "no unlocks" } end
  local provider = tostring(data.provider or "provider"):gsub("[^%w%-_]", ""):sub(1, 32)
  local via = tostring(data.via or provider):gsub("[^%w%-_]", ""):sub(1, 32)
  local matched, new_ids = store.set_exophase_unlocks(appid, data.unlocks, data.items)
  if not matched then return { error = new_ids } end
  require("logger"):info(string.format("[exophase:unlocks] appid=%d provider=%s via=%s matched=%d new=%d",
    appid, provider, via, matched, #new_ids))
  return { ok = true, matched = matched, new = new_ids, part = require("ach_service").local_part(appid) }
end

M.ListExophaseLinkedSets = method("ListExophaseLinkedSets", M.list_exophase_sets)
M.ReportExophaseUnlocks  = method("ReportExophaseUnlocks", M.report_exophase_unlocks)

return M
