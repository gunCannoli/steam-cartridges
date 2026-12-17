--- VNDB Kana API v2 client (no API key required).
--- Provides visual novel search, ID lookup, metadata normalization, and SFW community media.

local net = require("net")
local json = require("json")
local logger = require("logger")

local vndb = {}

local API_URL = "https://api.vndb.org/kana/vn"
local FIELDS = "id, title, alttitle, titles{lang,title,official,main}, aliases, released, description, rating, votecount, platforms, image{url,sexual,violence,dims}, screenshots{url,thumbnail,sexual,violence,dims}, developers{id,name,original}, tags{name,rating,spoiler,category}"
local MEDIA_FIELDS = "id, image{url,sexual,violence,dims}, screenshots{url,thumbnail,sexual,violence,dims}"
local SEARCH_FIELDS = "id, title, alttitle, titles{lang,title,official,main}, aliases, released, platforms"

local HEADERS = {
  ["Content-Type"] = "application/json",
  ["Accept"] = "application/json",
  ["User-Agent"] = "steam-cartridges/1.0",
}

local VNDB_PLATFORMS = {
  win = "Windows",
  lin = "Linux",
  mac = "macOS",
  dos = "DOS",
  psp = "PlayStation Portable",
  psv = "PlayStation Vita",
  ps1 = "PlayStation",
  ps2 = "PlayStation 2",
  ps3 = "PlayStation 3",
  ps4 = "PlayStation 4",
  ps5 = "PlayStation 5",
  swi = "Nintendo Switch",
  sw2 = "Nintendo Switch 2",
  nds = "Nintendo DS",
  n3d = "Nintendo 3DS",
  wii = "Wii",
  wiu = "Wii U",
  xb3 = "Xbox 360",
  xbo = "Xbox One",
  xxs = "Xbox Series X|S",
  xbs = "Xbox",
  drc = "Dreamcast",
  sat = "Sega Saturn",
  gba = "Game Boy Advance",
  gbc = "Game Boy Color",
  sfc = "Super Nintendo",
  nes = "NES",
  pce = "PC Engine",
  ["and"] = "Android",
  ios = "iOS",
  web = "Web",
}

--- Injectable for unit tests; nil = real network via net.post.
vndb._post = nil

local function query_vndb(payload)
  local body = json.encode(payload)
  local res, err
  if vndb._post then
    res, err = vndb._post(API_URL, body, HEADERS)
  else
    res, err = net.post(API_URL, body, { source = "vndb", headers = HEADERS, timeout = 15 })
  end
  if not res or res.status ~= 200 or not res.body then
    logger:warn("VNDB API query failed (status " .. tostring(res and res.status or err) .. ")")
    return nil, res and res.status or err
  end
  local ok, data = pcall(json.decode, res.body)
  if not ok or type(data) ~= "table" then
    logger:warn("VNDB returned invalid JSON response")
    return nil, "invalid_json"
  end
  return data
end

--- Extract positive numeric VNDB ID from "v2002", "2002", or "https://vndb.org/v2002".
---@param input number|string|nil
---@return number|nil
function vndb.parse_id(input)
  if type(input) == "number" then
    local n = math.floor(input)
    return (n > 0 and n == input) and n or nil
  end
  if type(input) ~= "string" then return nil end
  local s = input:match("^%s*(.-)%s*$") or ""
  local digits = s:match("^v?(%d+)$") or s:match("^[Vv](%d+)$") or s:match("vndb%.org/[Vv](%d+)")
  local n = tonumber(digits)
  return (n and n > 0) and math.floor(n) or nil
end

--- Strip VNDB BBCode markup and spoiler blocks from description text.
---@param text string|nil
---@return string
function vndb.clean_description(text)
  if type(text) ~= "string" or text == "" then return "" end
  local s = text:gsub("\r\n", "\n")
  -- Strip [spoiler]...[/spoiler] case-insensitively
  s = s:gsub("%[[Ss][Pp][Oo][Ii][Ll][Ee][Rr]%].-%[/[Ss][Pp][Oo][Ii][Ll][Ee][Rr]%]", "")
  -- Replace [url=...]label[/url] with label, and [url]...[/url] with inner text
  s = s:gsub("%[[Uu][Rr][Ll]=[^%]]*%](.-)%[/[Uu][Rr][Ll]%]", "%1")
  s = s:gsub("%[[Uu][Rr][Ll]%](.-)%[/[Uu][Rr][Ll]%]", "%1")
  -- Strip common formatting tags
  for _, tag in ipairs({ "b", "i", "u", "s", "quote", "code", "raw" }) do
    local pat = ""
    for i = 1, #tag do
      local c = tag:sub(i, i)
      pat = pat .. "[" .. c:upper() .. c:lower() .. "]"
    end
    s = s:gsub("%[" .. pat .. "%]", "")
    s = s:gsub("%[/" .. pat .. "%]", "")
  end
  s = s:gsub("\n\n\n+", "\n\n")
  s = s:match("^%s*(.-)%s*$") or ""
  return s
end

local function truncate_smart(text, target_len, max_leeway)
  if not text or text == "" then return "" end
  text = text:match("^%s*(.-)%s*$") or ""
  target_len = target_len or 600
  max_leeway = max_leeway or 200
  if #text <= target_len then return text end

  local best_cut = nil
  local pos = 1
  local len = #text
  while pos <= len do
    local dot_start, dot_end = text:find("[%.%!%?][%s\r\n]", pos)
    if not dot_start then break end
    if dot_start >= 80 then
      if dot_start <= target_len + max_leeway then
        best_cut = dot_start
        if dot_start >= target_len - 50 then break end
      else
        if not best_cut then best_cut = dot_start end
        break
      end
    end
    pos = dot_end + 1
  end
  if best_cut and best_cut > 0 then
    return text:sub(1, best_cut):match("^%s*(.-)%s*$") or ""
  end
  if #text > target_len + max_leeway then
    local cut = text:sub(1, target_len + max_leeway)
    local last_space = cut:match("^(.*)%s")
    return (last_space or cut) .. "..."
  end
  return text
end

local function days_from_civil(y, m, d)
  if m <= 2 then y = y - 1 end
  local era = math.floor((y >= 0 and y or y - 399) / 400)
  local yoe = y - era * 400
  local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end

--- Parse VNDB released date ("YYYY-MM-DD", "YYYY-MM", "YYYY", or "TBA") into UTC epoch seconds.
---@param str string|nil
---@return number
function vndb.parse_released(str)
  if type(str) ~= "string" then return 0 end
  local s = str:match("^%s*(.-)%s*$") or ""
  if s == "" or s:upper() == "TBA" then return 0 end
  local y, m, d = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
  if not y then
    y, m = s:match("^(%d%d%d%d)%-(%d%d)$")
    d = "1"
  end
  if not y then
    y = s:match("^(%d%d%d%d)$")
    m = "1"
    d = "1"
  end
  if not y then return 0 end
  return days_from_civil(tonumber(y), tonumber(m), tonumber(d)) * 86400
end

--- Safe-for-work image check: VNDB sexual and violence ratings are floats from 0 to 2.
---@param img table|nil
---@return boolean
function vndb.is_safe_image(img)
  if type(img) ~= "table" or type(img.url) ~= "string" or img.url == "" then return false end
  local sexual = tonumber(img.sexual) or 0
  local violence = tonumber(img.violence) or 0
  return sexual < 1.0 and violence < 1.5
end

--- Clean shortcut title before searching VNDB.
local function clean_title(name)
  if type(name) ~= "string" or name == "" then return "" end
  local cleaned = name
  cleaned = cleaned:gsub("%.%w%w%w?%w?$", "")
  cleaned = cleaned:gsub("%b()", "")
  cleaned = cleaned:gsub("%b[]", "")
  if cleaned:find("/") then
    local first = cleaned:match("^(.-)%s*/")
    if first and #first:gsub("%s+", "") >= 2 then cleaned = first end
  end
  cleaned = cleaned:gsub("_", " ")
  cleaned = cleaned:gsub('"', "")
  cleaned = cleaned:gsub("%s+", " ")
  cleaned = cleaned:match("^%s*(.-)%s*$") or ""
  return cleaned
end

local FOLD_RANGES = {
  { 0xC0, 0xC5, "a" }, { 0xC7, 0xC7, "c" }, { 0xC8, 0xCB, "e" }, { 0xCC, 0xCF, "i" }, { 0xD1, 0xD1, "n" },
  { 0xD2, 0xD6, "o" }, { 0xD8, 0xD8, "o" }, { 0xD9, 0xDC, "u" }, { 0xDD, 0xDD, "y" }, { 0xDF, 0xDF, "ss" },
  { 0xE0, 0xE5, "a" }, { 0xE7, 0xE7, "c" }, { 0xE8, 0xEB, "e" }, { 0xEC, 0xEF, "i" }, { 0xF1, 0xF1, "n" },
  { 0xF2, 0xF6, "o" }, { 0xF8, 0xF8, "o" }, { 0xF9, 0xFC, "u" }, { 0xFD, 0xFF, "y" },
  { 0x100, 0x105, "a" }, { 0x106, 0x10D, "c" }, { 0x10E, 0x111, "d" }, { 0x112, 0x11B, "e" }, { 0x11C, 0x123, "g" },
  { 0x124, 0x127, "h" }, { 0x128, 0x131, "i" }, { 0x134, 0x135, "j" }, { 0x136, 0x138, "k" }, { 0x139, 0x142, "l" },
  { 0x143, 0x14B, "n" }, { 0x14C, 0x151, "o" }, { 0x154, 0x159, "r" }, { 0x15A, 0x161, "s" }, { 0x162, 0x167, "t" },
  { 0x168, 0x173, "u" }, { 0x174, 0x175, "w" }, { 0x176, 0x178, "y" }, { 0x179, 0x17E, "z" },
}

local function fold_accents(s)
  return (s:gsub("([\195-\197])([\128-\191])", function(a, b)
    local cp = (a:byte() - 0xC0) * 64 + (b:byte() - 0x80)
    for _, r in ipairs(FOLD_RANGES) do
      if cp >= r[1] and cp <= r[2] then return r[3] end
    end
    return a .. b
  end))
end

function vndb.name_key(s)
  s = fold_accents(tostring(s or "")):lower():gsub("&", " and "):gsub("\226\128\153", ""):gsub("['`]", "")
  s = s:gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", ""):gsub("^the ", "")
  return s
end

local function tokenize_words(s)
  local list = {}
  for w in s:gmatch("%S+") do list[#list + 1] = w end
  return list
end

local function check_word_order(target_words, cand_words)
  if #target_words == 0 or #cand_words == 0 then return 0, false end
  local ti = 1
  local matched = 0
  for _, cw in ipairs(cand_words) do
    if ti <= #target_words and cw == target_words[ti] then
      matched = matched + 1
      ti = ti + 1
    end
  end
  return matched, (matched == #target_words)
end

local function raw_norm(s)
  return (tostring(s or ""):lower():gsub("%s+", " "):match("^%s*(.-)%s*$") or "")
end

local function same_name(a, b)
  local ka, kb = vndb.name_key(a), vndb.name_key(b)
  if ka ~= "" and kb ~= "" and (ka == kb or ka:gsub(" ", "") == kb:gsub(" ", "")) then
    return true
  end
  local ra, rb = raw_norm(a), raw_norm(b)
  return ra ~= "" and rb ~= "" and ra == rb
end

function vndb.name_match(vn, title)
  if type(vn) ~= "table" or type(title) ~= "string" then return nil end
  local want_raw = raw_norm(title)
  local want = vndb.name_key(title)
  if want == "" and want_raw == "" then return nil end

  if same_name(vn.title, title) then return "exact" end
  if type(vn.alttitle) == "string" and same_name(vn.alttitle, title) then return "alternative" end
  if type(vn.titles) == "table" then
    for _, t in ipairs(vn.titles) do
      if type(t) == "table" and type(t.title) == "string" and same_name(t.title, title) then
        return "alternative"
      end
    end
  end
  if type(vn.aliases) == "table" then
    for _, alias in ipairs(vn.aliases) do
      if type(alias) == "string" and same_name(alias, title) then return "alternative" end
    end
  end

  local name = vndb.name_key(vn.title)
  if want ~= "" and name ~= "" then
    if name:sub(1, #want) == want then
      local rest = name:sub(#want + 1)
      if rest:match("^ [%divx]+$") or rest:match("^ [%divx]+ ") then return "sequel" end
    end
    local tw = tokenize_words(want)
    local cw = tokenize_words(name)
    local _, in_order = check_word_order(tw, cw)
    if in_order and #tw > 0 and #cw > 0 then return "contains" end
    if name:find(want, 1, true) or want:find(name, 1, true) then return "contains" end
  end

  local name_raw = raw_norm(vn.title)
  if want_raw ~= "" and name_raw ~= "" and (name_raw:find(want_raw, 1, true) or want_raw:find(name_raw, 1, true)) then
    return "contains"
  end
  return nil
end

local MATCH_RANK = { exact = 4, alternative = 3, contains = 2, sequel = 1 }

function vndb.best_name_match(vn, names)
  local best
  for _, n in ipairs(names) do
    local kind = vndb.name_match(vn, n)
    if kind and (not best or MATCH_RANK[kind] > MATCH_RANK[best]) then best = kind end
  end
  return best
end

local function map_platforms(codes)
  local out, seen = {}, {}
  if type(codes) ~= "table" then return out end
  for _, code in ipairs(codes) do
    local name = VNDB_PLATFORMS[tostring(code)]
    if name and not seen[name] then
      seen[name] = true
      out[#out + 1] = name
    end
  end
  return out
end

--- Score a VNDB candidate against target title, platform hints, and community engagement.
function vndb.score_candidate(cand, clean_lower, hints, names)
  local score = 0
  local kind = vndb.best_name_match(cand, names or { clean_lower })
  if kind == "exact" then
    score = score + 250
  elseif kind == "alternative" then
    score = score + 200
  elseif kind == "sequel" then
    score = score - 50
  elseif kind == "contains" then
    score = score + 30
    local target_k = vndb.name_key(clean_lower)
    local cand_k = vndb.name_key(cand.title)
    if target_k ~= "" and (" " .. cand_k .. " "):find(" " .. target_k .. " ", 1, true) then
      score = score + 50
    end
  else
    score = score - 200
  end

  local want_words = tokenize_words(vndb.name_key(clean_lower))
  local cand_words = tokenize_words(vndb.name_key(cand.title))
  if #want_words > 0 and #cand_words > 0 then
    score = score - (math.abs(#cand_words - #want_words) * 15)
  end

  if type(cand.developers) == "table" and #cand.developers > 0 then score = score + 20 end
  if type(cand.description) == "string" and #cand.description > 80 then score = score + 15 end

  local votes = tonumber(cand.votecount) or 0
  if votes > 0 then
    score = score + math.min(40, math.floor(math.log(votes + 1) * 5))
  end

  local target_plat = type(hints) == "table" and hints.platform or nil
  if type(target_plat) == "string" and type(cand.platforms) == "table" and #cand.platforms > 0 then
    local p_entry = require("platforms").BY_ID[target_plat]
    local mapped = map_platforms(cand.platforms)
    if p_entry then
      local want_names = { [p_entry.name:lower()] = true, [p_entry.id:lower()] = true }
      for _, t in ipairs(p_entry.tags or {}) do want_names[tostring(t):lower()] = true end
      local matched = false
      for _, mp in ipairs(mapped) do
        if want_names[mp:lower()] then matched = true break end
      end
      score = score + (matched and 150 or -100)
    end
  end

  return score
end

--- Pick the best candidate only if it passes strict match and score floors (prevents false positives).
function vndb.pick_best_candidate(results, raw_title, shortcut_info, extra_names)
  if type(results) ~= "table" or #results == 0 then return nil, -9999 end
  local clean = clean_title(raw_title)
  local clean_lower = clean:lower()
  local names = { clean }
  for _, n in ipairs(extra_names or {}) do
    if type(n) == "string" and n ~= "" and not n:find("~", 1, true) then names[#names + 1] = n end
  end
  local hints = { platform = type(shortcut_info) == "table" and shortcut_info.platform or nil }
  local best, best_sc = nil, -99999
  for _, cand in ipairs(results) do
    local sc = vndb.score_candidate(cand, clean_lower, hints, names)
    if sc > best_sc then best, best_sc = cand, sc end
  end
  if not best then return nil, -9999 end
  local kind = vndb.best_name_match(best, names)
  if not kind or kind == "sequel" then return nil, -9999 end
  -- Require a solid score floor: exact/alternative >= 100, contains >= 80.
  local floor = (kind == "contains") and 80 or 100
  if best_sc < floor then return nil, best_sc end
  return best, best_sc
end

--- Pick the highest-resolution landscape SFW screenshot for hero/wide artwork.
local function pick_hero_url(screenshots)
  if type(screenshots) ~= "table" then return nil end
  local best_url, best_sexual, best_area = nil, 99, -1
  for _, s in ipairs(screenshots) do
    if vndb.is_safe_image(s) and type(s.dims) == "table" then
      local w = tonumber(s.dims[1]) or 0
      local h = tonumber(s.dims[2]) or 0
      if w > h and w >= 640 then
        local sex = tonumber(s.sexual) or 0
        local area = w * h
        if sex < best_sexual or (sex == best_sexual and area > best_area) then
          best_url, best_sexual, best_area = s.url, sex, area
        end
      end
    end
  end
  return best_url
end

--- Convert a VNDB VN object into consolidated steam-cartridges metadata.
---@param appid number
---@param raw_title string
---@param vn table
---@return table
function vndb.to_consolidated_metadata(appid, raw_title, vn)
  local num_id = vndb.parse_id(vn.id)

  local devs, seen_devs = {}, {}
  if type(vn.developers) == "table" then
    for _, d in ipairs(vn.developers) do
      if type(d) == "table" and type(d.name) == "string" and d.name ~= "" and not seen_devs[d.name] then
        seen_devs[d.name] = true
        devs[#devs + 1] = d.name
      end
    end
  end

  local genres = { "Visual Novel" }
  local seen_genres = { ["Visual Novel"] = true }
  if type(vn.tags) == "table" then
    local good = {}
    for _, t in ipairs(vn.tags) do
      if type(t) == "table" and type(t.name) == "string" and t.name ~= ""
        and (tonumber(t.spoiler) or 0) == 0
        and t.category ~= "ero"
        and (tonumber(t.rating) or 0) >= 2.0 then
        good[#good + 1] = t
      end
    end
    table.sort(good, function(a, b) return (tonumber(a.rating) or 0) > (tonumber(b.rating) or 0) end)
    for _, t in ipairs(good) do
      if #genres >= 7 then break end
      if not seen_genres[t.name] then
        seen_genres[t.name] = true
        genres[#genres + 1] = t.name
      end
    end
  end

  local platforms = map_platforms(vn.platforms)
  local cover = vndb.is_safe_image(vn.image) and vn.image.url or nil
  local hero = pick_hero_url(vn.screenshots)

  return {
    appid = appid,
    title = raw_title,
    vndb_id = num_id,
    matched_title = vn.title,
    description = truncate_smart(vndb.clean_description(vn.description), 600, 200),
    developers = devs,
    publishers = {},
    franchises = {},
    release_date = vndb.parse_released(vn.released),
    genres = genres,
    platforms = platforms,
    platform_names = platforms,
    categories = {
      single_player = true,
      multiplayer = false,
      coop = false,
      split_screen = false,
    },
    vndb_cover = cover,
    vndb_hero = hero,
    custom_override = false,
  }
end

local meta_cache = {}

function vndb.put_cached_metadata(appid, meta)
  if appid then meta_cache[appid] = meta end
end

--- Search VNDB by title and return consolidated metadata for the best match.
function vndb.fetch_game_metadata(appid, raw_title, shortcut_info, extra_names)
  if appid and meta_cache[appid] then return meta_cache[appid] end
  local clean = clean_title(raw_title)
  if clean == "" then return nil end

  logger:info("Searching VNDB for appid " .. tostring(appid))
  local data = query_vndb({
    filters = { "search", "=", clean },
    fields = FIELDS,
    sort = "searchrank",
    results = 15,
  })
  local results = data and data.results
  if type(results) ~= "table" or #results == 0 then
    return nil
  end

  local best, best_score = vndb.pick_best_candidate(results, raw_title, shortcut_info, extra_names)
  if not best then
    return nil
  end

  logger:info("Matched VNDB entry: " .. tostring(best.id) .. " (score: " .. tostring(best_score) .. ")")
  return vndb.to_consolidated_metadata(appid, raw_title, best)
end

--- Interactive search for the manual link picker (VndbSearch). Nothing is saved.
---@param title string
---@return table|nil choices  { { vndb_id, name, year?, platforms }, ... }
---@return string|nil error
function vndb.search_candidates(title)
  local q = type(title) == "string" and title:gsub('["\\%c]', " "):gsub("%s+", " "):match("^%s*(.-)%s*$") or ""
  if #q < 2 then return nil, "Enter at least two characters." end
  if #q > 120 then q = q:sub(1, 120):gsub("[\194-\244][\128-\191]*$", "") end

  local data = query_vndb({
    filters = { "search", "=", q },
    fields = SEARCH_FIELDS,
    sort = "searchrank",
    results = 20,
  })
  if not data or type(data.results) ~= "table" then
    return nil, "VNDB did not answer. Check your connection and press Retry."
  end

  local choices, exact = {}, 0
  for _, vn in ipairs(data.results) do
    local num_id = vndb.parse_id(vn.id)
    if type(vn) == "table" and num_id and type(vn.title) == "string" then
      local year_str = type(vn.released) == "string" and vn.released:match("^(%d%d%d%d)") or nil
      local same = vndb.name_match(vn, q) == "exact"
      if same then exact = exact + 1 end
      table.insert(choices, same and exact or #choices + 1, {
        vndb_id = num_id,
        name = vn.title,
        platforms = map_platforms(vn.platforms),
        year = year_str and tonumber(year_str) or nil,
      })
    end
  end
  return choices
end

--- Fetch full metadata for a specific VNDB ID.
---@param appid number
---@param vndb_id number|string
---@param raw_title? string
---@return table|nil, string|nil
function vndb.fetch_by_id(appid, vndb_id, raw_title)
  local id = vndb.parse_id(vndb_id)
  if not id then return nil, "invalid vndb id" end
  local data = query_vndb({
    filters = { "id", "=", "v" .. tostring(id) },
    fields = FIELDS,
    results = 1,
  })
  local results = data and data.results
  if type(results) ~= "table" or #results == 0 then return nil, "visual novel not found on vndb" end
  local cand = results[1]
  return vndb.to_consolidated_metadata(appid, raw_title or cand.title, cand)
end

--- Fetch full metadata for multiple VNDB IDs in batched queries.
---@param items table { { appid = number, vndb_id = number, raw_title? = string }, ... }
---@return table<number, table>
function vndb.fetch_by_ids(items)
  if type(items) ~= "table" or #items == 0 then return {} end
  local valid = {}
  local by_id = {}
  for _, it in ipairs(items) do
    local id = vndb.parse_id(it.vndb_id)
    if id then
      valid[#valid + 1] = id
      by_id[id] = it
    end
  end
  if #valid == 0 then return {} end

  local out = {}
  local chunk_size = 50
  for i = 1, #valid, chunk_size do
    local filters
    if i == #valid or chunk_size == 1 then
      filters = { "id", "=", "v" .. tostring(valid[i]) }
    else
      filters = { "or" }
      for j = i, math.min(i + chunk_size - 1, #valid) do
        filters[#filters + 1] = { "id", "=", "v" .. tostring(valid[j]) }
      end
      if #filters == 2 then filters = filters[2] end
    end

    local data = query_vndb({
      filters = filters,
      fields = FIELDS,
      results = chunk_size,
    })
    if data and type(data.results) == "table" then
      for _, cand in ipairs(data.results) do
        local num_id = vndb.parse_id(cand.id)
        local it = num_id and by_id[num_id]
        if it then
          out[it.appid] = vndb.to_consolidated_metadata(it.appid, it.raw_title or cand.title, cand)
        end
      end
    end
  end
  return out
end

--- Fetch SFW screenshots and cover artwork for Community Content.
---@param vndb_id number|string
---@return table|nil items
function vndb.fetch_media(vndb_id)
  local id = vndb.parse_id(vndb_id)
  if not id then return nil end
  local data = query_vndb({
    filters = { "id", "=", "v" .. tostring(id) },
    fields = MEDIA_FIELDS,
    results = 1,
  })
  local results = data and data.results
  if type(results) ~= "table" or #results == 0 then return nil end
  local vn = results[1]
  local items = {}

  if type(vn.screenshots) == "table" then
    local safe_shots = {}
    for _, s in ipairs(vn.screenshots) do
      if vndb.is_safe_image(s) then safe_shots[#safe_shots + 1] = s end
    end
    table.sort(safe_shots, function(a, b)
      return (tonumber(a.sexual) or 0) < (tonumber(b.sexual) or 0)
    end)
    for _, s in ipairs(safe_shots) do
      local dims = type(s.dims) == "table" and s.dims or {}
      items[#items + 1] = {
        kind = "screenshot",
        source = "vndb",
        url = s.url,
        thumb = (type(s.thumbnail) == "string" and s.thumbnail ~= "") and s.thumbnail or s.url,
        width = tonumber(dims[1]) or 1920,
        height = tonumber(dims[2]) or 1080,
      }
    end
  end

  if vndb.is_safe_image(vn.image) then
    local dims = type(vn.image.dims) == "table" and vn.image.dims or {}
    items[#items + 1] = {
      kind = "artwork",
      source = "vndb",
      url = vn.image.url,
      thumb = vn.image.url,
      width = tonumber(dims[1]) or 600,
      height = tonumber(dims[2]) or 900,
    }
  end

  return items
end

--- Verify connectivity to the VNDB API (Settings: TestServiceConnection).
---@return boolean ok
---@return string message
function vndb.check()
  local body = json.encode({
    filters = { "id", "=", "v17" },
    fields = "id, title",
    results = 1,
  })
  local res, err = net.post(API_URL, body, { source = "vndb", headers = HEADERS, timeout = 15, force = true })
  if not res then
    return false, "VNDB could not be reached (" .. tostring(err) .. ")."
  end
  if res.status == 200 and type(res.body) == "string" then
    local ok, data = pcall(json.decode, res.body)
    if ok and type(data) == "table" and type(data.results) == "table" then
      return true, "VNDB API is reachable."
    end
    return false, "VNDB returned an unexpected response."
  end
  return false, "VNDB answered HTTP " .. tostring(res.status) .. "."
end

vndb._clean_title = clean_title
vndb._pick_hero_url = pick_hero_url

return vndb
