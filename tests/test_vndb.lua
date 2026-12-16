package.path = "./backend/?.lua;" .. package.path

-- Lightweight pure-Lua JSON fallback when running outside Millennium's Lua host
local function install_json_fallback()
  if pcall(require, "json") then return require("json") end
  local M = {}
  local esc_map = { ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
  local function is_array(t)
    local n = #t
    local count = 0
    for k in pairs(t) do
      if type(k) ~= "number" or k < 1 or k > n or math.floor(k) ~= k then return false end
      count = count + 1
    end
    return count == n
  end
  function M.encode(v)
    local tp = type(v)
    if v == nil then return "null" end
    if tp == "boolean" then return v and "true" or "false" end
    if tp == "number" then return tostring(v) end
    if tp == "string" then
      return '"' .. v:gsub('[\\"%z\1-\31]', function(c)
        return esc_map[c] or string.format("\\u%04x", c:byte())
      end) .. '"'
    end
    if tp == "table" then
      local out = {}
      if is_array(v) then
        for i = 1, #v do out[#out + 1] = M.encode(v[i]) end
        return "[" .. table.concat(out, ",") .. "]"
      else
        for k, val in pairs(v) do
          if val ~= nil then
            out[#out + 1] = M.encode(tostring(k)) .. ":" .. M.encode(val)
          end
        end
        return "{" .. table.concat(out, ",") .. "}"
      end
    end
    error("unsupported type: " .. tp)
  end

  local function skip_ws(s, i)
    return s:match("^%s*()", i)
  end
  local parse_val
  local function parse_str(s, i)
    i = i + 1
    local buf = {}
    while i <= #s do
      local c = s:sub(i, i)
      if c == '"' then return table.concat(buf), i + 1 end
      if c == "\\" then
        local nxt = s:sub(i + 1, i + 1)
        if nxt == "u" then
          local hex = s:sub(i + 2, i + 5)
          local cp = tonumber(hex, 16) or 32
          if cp < 0x80 then
            buf[#buf + 1] = string.char(cp)
          elseif cp < 0x800 then
            buf[#buf + 1] = string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64))
          else
            buf[#buf + 1] = string.char(0xE0 + math.floor(cp / 4096), 0x80 + (math.floor(cp / 64) % 64), 0x80 + (cp % 64))
          end
          i = i + 6
        else
          local map = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }
          buf[#buf + 1] = map[nxt] or nxt
          i = i + 2
        end
      else
        buf[#buf + 1] = c
        i = i + 1
      end
    end
    error("unterminated string")
  end
  local function parse_arr(s, i)
    local arr = {}
    i = skip_ws(s, i + 1)
    if s:sub(i, i) == "]" then return arr, i + 1 end
    while true do
      local val
      val, i = parse_val(s, i)
      arr[#arr + 1] = val
      i = skip_ws(s, i)
      local c = s:sub(i, i)
      if c == "]" then return arr, i + 1 end
      assert(c == ",", "expected , in array at " .. i)
      i = skip_ws(s, i + 1)
    end
  end
  local function parse_obj(s, i)
    local obj = {}
    i = skip_ws(s, i + 1)
    if s:sub(i, i) == "}" then return obj, i + 1 end
    while true do
      assert(s:sub(i, i) == '"', "expected string key at " .. i)
      local k
      k, i = parse_str(s, i)
      i = skip_ws(s, i)
      assert(s:sub(i, i) == ":", "expected : at " .. i)
      local val
      val, i = parse_val(s, skip_ws(s, i + 1))
      obj[k] = val
      i = skip_ws(s, i)
      local c = s:sub(i, i)
      if c == "}" then return obj, i + 1 end
      assert(c == ",", "expected , in object at " .. i)
      i = skip_ws(s, i + 1)
    end
  end
  parse_val = function(s, i)
    i = skip_ws(s, i)
    local c = s:sub(i, i)
    if c == '"' then return parse_str(s, i) end
    if c == "{" then return parse_obj(s, i) end
    if c == "[" then return parse_arr(s, i) end
    if s:sub(i, i + 3) == "true" then return true, i + 4 end
    if s:sub(i, i + 4) == "false" then return false, i + 5 end
    if s:sub(i, i + 3) == "null" then return nil, i + 4 end
    local num_s, nxt = s:match("^(%-?%d+%.?%d*[eE]?[%+%-]?%d*)()", i)
    assert(num_s and #num_s > 0, "invalid JSON token at " .. i)
    return tonumber(num_s), nxt
  end
  function M.decode(str)
    assert(type(str) == "string", "expected JSON string")
    local val = parse_val(str, 1)
    return val
  end
  package.preload["json"] = function() return M end
  return M
end

local json = install_json_fallback()

-- In-memory virtual filesystem and stubs for Millennium modules
local vfiles = {}
local net_calls = {}
local mock_http = { post = nil, get = nil }

package.preload["fs"] = function()
  return {
    is_file = function(p) return vfiles[p] ~= nil end,
    exists = function(p) return vfiles[p] ~= nil end,
    join = function(...) return table.concat({ ... }, "/") end,
    remove = function(p) vfiles[p] = nil end,
  }
end
package.preload["utils"] = function()
  return {
    read_file = function(p) return vfiles[p] end,
    write_file = function(p, c) vfiles[p] = c; return true end,
    url_encode = function(s) return tostring(s) end,
  }
end
package.preload["data_dir"] = function()
  return {
    path = function() return "mem" end,
    file = function(f) return "mem/" .. f end,
  }
end
package.preload["logger"] = function()
  return {
    info = function() end,
    warn = function() end,
    error = function() end,
    debug = function() end,
  }
end
package.preload["plog"] = function()
  return {
    event = function() end,
    write = function() end,
    forget_known = function() end,
  }
end
package.preload["http"] = function()
  return {
    post = function(url, opts)
      net_calls[#net_calls + 1] = { url = url, opts = opts }
      if mock_http.post then return mock_http.post(url, opts) end
      return { status = 404, body = "{}" }
    end,
    get = function(url, opts)
      if mock_http.get then return mock_http.get(url, opts) end
      return { status = 404, body = "{}" }
    end,
  }
end
package.preload["steam_paths"] = function()
  return { resolve = function() return nil, "stubbed" end }
end
package.preload["registry"] = function()
  return { shortcut = function() return nil end, entries = function() return {} end }
end
-- steam_store_emulators.lua is pure Lua; let the real module load
package.preload["steam_store_normalize"] = function()
  return { normalize = function(s) return tostring(s or ""):lower():gsub("%s+", " ") end }
end
package.preload["steam_store_appdetails"] = function()
  return { fetch = function() return nil end, to_metadata = function() return nil end }
end
package.preload["web_sgdb"] = function()
  return {
    search_game = function() return nil end,
    fetch_artwork_urls = function() return {} end,
    fetch_icon_url = function() return nil end,
  }
end
package.preload["media_cache"] = function()
  return {
    days = function(d) return tonumber(d) or 0 end,
    get = function() return nil end,
    set = function() return true end,
    touch = function() end,
    prune = function() return { removed = 0, kept = 0 } end,
  }
end
package.preload["provided_store"] = function()
  return { get = function() return nil end }
end
package.preload["achievements_store"] = function()
  return {
    get_state = function() return nil end,
    begin_batch = function() end,
    end_batch = function() end,
    stats = function() return { saves = 0 } end,
    sync = function() end,
    rebind = function() end,
  }
end
package.preload["parallel_http"] = function()
  return { is_available = function() return false end }
end

-- Check for zero global leaks when requiring and exercising web_vndb
local before_globals = {}
for k in pairs(_G) do before_globals[k] = true end

local vndb = require("web_vndb")

-- 1. parse_id
assert(vndb.parse_id(2002) == 2002)
assert(vndb.parse_id("2002") == 2002)
assert(vndb.parse_id("v2002") == 2002)
assert(vndb.parse_id("V97") == 97)
assert(vndb.parse_id("https://vndb.org/v2002") == 2002)
assert(vndb.parse_id("https://vndb.org/v2002/chars") == 2002)
assert(vndb.parse_id("0") == nil)
assert(vndb.parse_id("-10") == nil)
assert(vndb.parse_id("Steins;Gate") == nil)

-- 2. clean_description
local cleaned = vndb.clean_description("[b]Hello[/b] [url=https://vndb.org]VNDB[/url] [spoiler]Secret ending[/spoiler]!\n\n\n\nNext line.")
assert(cleaned == "Hello VNDB !\n\nNext line.", "unexpected cleaned description: " .. cleaned)

-- 3. parse_released (including pre-1970 negative timestamps)
assert(vndb.parse_released("TBA") == 0)
assert(vndb.parse_released("1970-01-01") == 0)
assert(vndb.parse_released("2009-10-15") > 0)
assert(vndb.parse_released("1969-12-31") == -86400)

-- 4. is_safe_image (float thresholds: sexual < 1.0, violence < 1.5)
assert(vndb.is_safe_image({ url = "https://t.vndb.org/cv/68/93368.jpg", sexual = 0.47, violence = 0 }) == true)
assert(vndb.is_safe_image({ url = "https://t.vndb.org/cv/00/1.jpg", sexual = 1.0, violence = 0 }) == false)
assert(vndb.is_safe_image({ url = "https://t.vndb.org/cv/00/2.jpg", sexual = 0, violence = 1.5 }) == false)
assert(vndb.is_safe_image({ url = "", sexual = 0, violence = 0 }) == false)

-- 5. name_match & pick_best_candidate
local sya = {
  id = "v97",
  title = "Saya no Uta",
  alttitle = "沙耶の唄",
  titles = { { lang = "en", title = "Saya no Uta ~ The Song of Saya" } },
  aliases = { "Song of Saya" },
  platforms = { "win" },
  votecount = 8000,
  developers = { { name = "NITRO PLUS" } },
  description = "A dark horror visual novel about Fuminori Sakisaka after a tragic accident.",
}
assert(vndb.name_match(sya, "Saya no Uta") == "exact")
assert(vndb.name_match(sya, "Song of Saya") == "alternative")
assert(vndb.name_match(sya, "沙耶の唄") == "alternative")
assert(vndb.name_match(sya, "Hollow Knight") == nil)

assert(vndb.pick_best_candidate({ sya }, "Hollow Knight") == nil, "non-VN title must not match")
local picked_sya = vndb.pick_best_candidate({ sya }, "Song of Saya")
assert(picked_sya and picked_sya.id == "v97")

-- 6. to_consolidated_metadata
local meta = vndb.to_consolidated_metadata(3000000001, "Steins;Gate", {
  id = "v2002",
  title = "STEINS;GATE",
  released = "2009-10-15",
  description = "[b]Time travel[/b] VN.",
  developers = { { name = "NITRO PLUS" }, { name = "MAGES." } },
  platforms = { "win", "swi" },
  image = { url = "https://t.vndb.org/cv/19/77819.jpg", sexual = 0, violence = 0, dims = { 786, 1125 } },
  screenshots = {
    { url = "https://t.vndb.org/sf/31/251231.jpg", thumbnail = "https://t.vndb.org/sf.t/31/251231.jpg", sexual = 0, violence = 0, dims = { 1920, 1080 } },
    { url = "https://t.vndb.org/sf/31/nsfw.jpg", sexual = 1.8, violence = 0, dims = { 3840, 2160 } },
  },
  tags = {
    { name = "Time Travel", rating = 2.9, spoiler = 0, category = "cont" },
    { name = "Major Twist", rating = 3.0, spoiler = 2, category = "cont" },
    { name = "Explicit", rating = 2.8, spoiler = 0, category = "ero" },
  },
})
assert(meta.vndb_id == 2002)
assert(meta.matched_title == "STEINS;GATE")
assert(meta.vndb_cover == "https://t.vndb.org/cv/19/77819.jpg")
assert(meta.vndb_hero == "https://t.vndb.org/sf/31/251231.jpg")
assert(meta.genres[1] == "Visual Novel" and meta.genres[2] == "Time Travel" and #meta.genres == 2)
assert(meta.developers[1] == "NITRO PLUS" and meta.developers[2] == "MAGES.")

-- 7. Stubbed HTTP calls: fetch_game_metadata, search_candidates, fetch_by_id, fetch_by_ids, fetch_media, check
local sample_sg = {
  id = "v2002",
  title = "STEINS;GATE",
  released = "2009-10-15",
  description = "[b]Steins;Gate[/b] follows a rag-tag band of students.",
  developers = { { name = "NITRO PLUS" } },
  platforms = { "win", "swi" },
  votecount = 12000,
  image = { url = "https://t.vndb.org/cv/19/77819.jpg", sexual = 0, violence = 0, dims = { 786, 1125 } },
  screenshots = {
    { url = "https://t.vndb.org/sf/31/251231.jpg", thumbnail = "https://t.vndb.org/sf.t/31/251231.jpg", sexual = 0, violence = 0, dims = { 1920, 1080 } },
    { url = "https://t.vndb.org/sf/31/lewd.jpg", sexual = 1.6, violence = 0, dims = { 1920, 1080 } },
  },
  tags = { { name = "Time Travel", rating = 2.9, spoiler = 0, category = "cont" } },
}
vndb._post = function(_, body)
  local req = json.decode(body)
  if req.filters[1] == "or" then
    return { status = 200, body = json.encode({ results = { sample_sg, sya } }) }
  end
  if req.filters[1] == "id" and req.filters[3] == "v2002" then
    return { status = 200, body = json.encode({ results = { sample_sg } }) }
  end
  if req.filters[1] == "id" and req.filters[3] == "v97" then
    return { status = 200, body = json.encode({ results = { sya } }) }
  end
  if req.filters[1] == "search" and req.filters[3] == "Steins;Gate" then
    return { status = 200, body = json.encode({ results = { sample_sg } }) }
  end
  if req.filters[1] == "search" and req.filters[3] == "Saya no Uta" then
    return { status = 200, body = json.encode({ results = { sya } }) }
  end
  return { status = 200, body = json.encode({ results = {} }) }
end

local fetched_search = vndb.fetch_game_metadata(3000000001, "Steins;Gate")
assert(fetched_search and fetched_search.vndb_id == 2002)

local choices, cerr = vndb.search_candidates("Steins;Gate")
assert(not cerr and choices and #choices == 1 and choices[1].vndb_id == 2002 and choices[1].year == 2009)

local fetched = vndb.fetch_by_id(3000000001, "v2002")
assert(fetched and fetched.vndb_id == 2002)

local batch = vndb.fetch_by_ids({
  { appid = 3000000001, vndb_id = 2002 },
  { appid = 3000000002, vndb_id = 97 },
})
assert(batch[3000000001] and batch[3000000001].vndb_id == 2002)
assert(batch[3000000002] and batch[3000000002].vndb_id == 97)

local media = vndb.fetch_media(2002)
assert(media and #media == 2)
assert(media[1].kind == "screenshot" and media[1].source == "vndb")
assert(media[2].kind == "artwork" and media[2].source == "vndb")

-- Check global leaks after exercising web_vndb
for k in pairs(_G) do
  assert(before_globals[k], "unexpected global leaked by web_vndb: " .. tostring(k))
end

-- 8. Integration: net.lua spacing & vndb.check()
local net = require("net")
assert(net.SPACING.vndb == 0.5)
mock_http.post = function()
  return { status = 200, body = json.encode({ results = { { id = "v17", title = "Ever17 -the out of infinity-" } } }) }
end
local ok_chk, chk_msg = vndb.check()
assert(ok_chk == true, "vndb.check failed: " .. tostring(chk_msg))

-- 9. Integration: settings_summary.lua
local summary = require("settings_summary")
local lines = summary.lines({ services = { vndbEnabled = true } })
assert(lines[1]:find("vndb=on", 1, true), "expected vndb=on in settings summary: " .. lines[1])

-- 10. Integration: metadata_service.lua
local metadata_db = require("web_metadata_db")
local fresh = require("fresh_policy")
local choices_store = require("choices_store")
local settings_store = require("settings_store")
metadata_db._reset(); fresh._reset(); choices_store._reset(); settings_store._reset()
settings_store.apply({ services = { vndbEnabled = true } })

local meta_svc = require("metadata_service")
meta_svc.deps.vndb_fetch = function(appid, title) return vndb.fetch_game_metadata(appid, title) end
meta_svc.deps.vndb_by_id = function(appid, id, title) return vndb.fetch_by_id(appid, id, title) end
meta_svc.deps.vndb_batch = function(items) return vndb.fetch_by_ids(items) end
meta_svc.deps.web_creds = function() return { igdb = false, screenscraper = false, vndb = true } end

assert(meta_svc.answer_signature():find("vndb=1", 1, true))
local part = meta_svc.ensure(3000000001, {
  route = { bucket = "web-scraping", via = "default" },
  title = "Steins;Gate",
  allowWeb = false,
  allowScreenscraper = false,
  allowVndb = true,
})
assert(part.status == "ok" and part.source == "vndb" and part.data.vndb_id == 2002)
assert(meta_svc.is_fallback({ appid = 3000000001, vndb_id = 2002 }) == false)

local link_res = meta_svc.link_vndb(3000000002, "v97", "Saya no Uta", false)
assert(link_res.ok and link_res.metadata.vndb_id == 97 and link_res.metadata.linked.source == "vndb")

local batch_res = meta_svc.link_vndb_batch({
  { appid = 3000000003, vndb_id = 2002, raw_title = "Steins;Gate" },
  { appid = 3000000004, vndb_id = 97, raw_title = "Saya no Uta" },
})
assert(batch_res[3000000003].vndb_id == 2002 and batch_res[3000000004].vndb_id == 97)

-- 11. Integration: media_service.lua
local media_store = require("media_store")
media_store._reset()
local media_svc = require("media_service")
media_svc.deps.vndb_media = function(id) return vndb.fetch_media(id) end
local mpart = media_svc.ensure(3000000001, {
  route = { bucket = "web-scraping", via = "default" },
  title = "Steins;Gate",
  allowWeb = false,
  allowScreenscraper = false,
  allowVndb = true,
})
assert(mpart.status == "ok" and mpart.data.vndb_id == 2002 and #mpart.data.items == 2)

-- 12. Integration: art_service.lua (VNDB cover/hero fallback when SGDB is off; never overwrites user slots)
local steam_store = require("steam_store_store")
steam_store._reset()
local art_svc = require("art_service")
art_svc.deps.grid_exists = function(name)
  -- Pretend user already placed a custom portrait file (slot 0 = <appid>p.png)
  return name:find("p%.png$") ~= nil
end
art_svc.deps.shortcut_icon = function() return "" end
local apart = art_svc.ensure(3000000001, {
  route = { bucket = "web-scraping", via = "default" },
  title = "Steins;Gate",
  allowSgdb = false,
  allowVndb = true,
})
assert(apart.status == "ok" and apart.data.origin == "vndb")
assert(apart.data.urls.portrait == "https://t.vndb.org/cv/19/77819.jpg")
assert(apart.data.urls.hero == "https://t.vndb.org/sf/31/251231.jpg")
assert(apart.data.urls.wide == "https://t.vndb.org/sf/31/251231.jpg")
-- emptySlots excludes slot 0 (portrait) because user file exists
local has_slot_0 = false
for _, s in ipairs(apart.data.emptySlots) do if s == 0 then has_slot_0 = true end end
assert(not has_slot_0, "existing user portrait slot must not be in emptySlots")

-- 13. Integration: library_service.lua (detect, validate yes, validate no)
local proposals = require("proposals_store")
proposals._reset(); choices_store._reset()
local lib_svc = require("library_service")
lib_svc.deps.entries = function()
  return {
    { appid = 3000000005, name = "Steins;Gate", exe = "C:/Games/SG/sg.exe", launch_options = "" },
  }
end
lib_svc.deps.ra = function() return nil end
lib_svc.deps.steam = function() return nil end
lib_svc.deps.igdb = function() return nil end
lib_svc.deps.screenscraper = function() return nil end
lib_svc.deps.vndb = function(appid, title) return vndb.fetch_game_metadata(appid, title) end

local detected = lib_svc.detect(3000000005)
assert(detected.status == "proposed" and detected.proposal.vndb_id == 2002)

local validated = lib_svc.validate(3000000005, { yes = true })
assert(validated.status == "validated" and validated.choice.vndb_id == 2002)

-- Verify validate({ no = true }) records rejection
proposals._reset(); choices_store._reset()
lib_svc.detect(3000000005)
lib_svc.validate(3000000005, { no = true })
assert(proposals.is_rejected(3000000005, "vndb:2002") == true)

-- Verify validate_all batches VNDB proposals via link_vndb_batch
vfiles["mem/proposals.json"] = nil
vfiles["mem/game_choices.json"] = nil
proposals._reset(); choices_store._reset(); metadata_db._reset()
lib_svc.deps.entries = function()
  return {
    { appid = 3000000006, name = "Steins;Gate", exe = "C:/Games/SG/sg.exe", launch_options = "" },
    { appid = 3000000007, name = "Saya no Uta", exe = "C:/Games/Saya/saya.exe", launch_options = "" },
  }
end
lib_svc.detect(3000000006)
lib_svc.detect(3000000007)
local va = lib_svc.validate_all({ 3000000006, 3000000007 })
assert(#va.confirmed == 2 and choices_store.get(3000000006).vndb_id == 2002 and choices_store.get(3000000007).vndb_id == 97)

print("test_vndb.lua: all unit and integration assertions passed")
