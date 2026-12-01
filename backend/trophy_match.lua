--- steam-cartridges - match a game to an emulator's installed trophy set by title, when its files give no set id.
---
--- RPCS3 and shadPS4 keep every game's trophy set the user played in a folder named by its NP communication id
--- (`NPWR00305_00`), each with the game's title (`<title-name>` in TROPCONF.SFM / TROP.XML). A shortcut whose command does
--- not lead to the id (a disc image RPCS3 was not asked about, a game outside the emulator's folder, a CUSA id current
--- shadPS4 no longer keys by) is matched to a set by title, only when the match is certain:
---   * the same words, after taking out what does not name the game: (...) and [...] tags, trademarks, punctuation,
---     "the", "of", edition words ("Game of the Year Edition", "Special Edition", "Remastered"...); Roman numerals = digits;
---   * one game only: sets with that title must all be the same game (regional copies), the one with unlocks first.
--- Anything less is no match, with the reason, so a log says why (Sparks, 0.7.7-beta).
---
---   trophy_match.words(title)            -> sorted word list joined by spaces ("" when nothing names a game)
---   trophy_match.best(names, sets)       -> set | nil, reason
---     names: { "LittleBigPlanet - Game of the Year Edition (Europe)", "<file name>" }
---     sets:  { { id = "NPWR00305_00", title = "LittleBigPlanet™", unlocked = 3, ... }, ... }
---     reason: "matched" | "no installed sets" | "no names" | "no title match (N sets)"

local M = {}

local DROP = {
  ["the"] = true, ["of"] = true, ["a"] = true, ["an"] = true, ["and"] = true,
  ["edition"] = true, ["game"] = true, ["year"] = true, ["goty"] = true, ["special"] = true, ["collector"] = true,
  ["collectors"] = true, ["deluxe"] = true, ["complete"] = true, ["definitive"] = true, ["remastered"] = true,
  ["hd"] = true, ["ultimate"] = true, ["digital"] = true, ["limited"] = true, ["standard"] = true, ["bundle"] = true,
}
local ROMAN = { ii = "2", iii = "3", iv = "4", v = "5", vi = "6", vii = "7", viii = "8", ix = "9", x = "10" }

function M.words(title)
  local s = tostring(title or "")
  s = s:gsub("\226\132\162", " "):gsub("\194\174", " "):gsub("\194\169", " ") -- ™ ® ©
  s = s:gsub("%b()", " "):gsub("%b[]", " ")
  s = s:lower():gsub("'", ""):gsub("[^%w]+", " ")
  local list, seen = {}, {}
  for w in s:gmatch("%S+") do
    w = ROMAN[w] or w
    if not DROP[w] and not seen[w] then
      seen[w] = true
      list[#list + 1] = w
    end
  end
  table.sort(list)
  return table.concat(list, " ")
end

function M.best(names, sets)
  if type(sets) ~= "table" or #sets == 0 then return nil, "no installed sets" end
  local keys = {}
  for _, n in ipairs(names or {}) do
    local k = M.words(n)
    if k ~= "" then keys[k] = true end
  end
  if next(keys) == nil then return nil, "no names" end
  local hits = {}
  for _, set in ipairs(sets) do
    local k = M.words(set.title)
    if k ~= "" and keys[k] then hits[#hits + 1] = set end
  end
  if #hits == 0 then return nil, "no title match (" .. #sets .. " sets)" end
  -- Several sets with the same title are the same game (regional ids): the one with unlocks first, then the most.
  table.sort(hits, function(a, b) return (tonumber(a.unlocked) or 0) > (tonumber(b.unlocked) or 0) end)
  return hits[1], "matched"
end

return M
