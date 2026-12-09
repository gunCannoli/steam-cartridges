--- Source `steam` of the achievements service (ach_service.lua): a native Steam game's achievement
--- schema, keyless, from the public percentages WebAPI and the Community HTML page (ADR-0032 & P5).
--- Moved out of achievements_store.lua (M10): the store stores, this fetches.

local json  = require("json")
local store = require("achievements_store")

local M = {}

function M.strip_html(s)
  s = tostring(s or "")
  s = s:gsub("<br%s*/?>", " "):gsub("<[^>]*>", "")
  s = s:gsub("&quot;", '"'):gsub("&#39;", "'"):gsub("&#039;", "'")
  s = s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&nbsp;", " "):gsub("&amp;", "&")
  return (s:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

--- The stored schema's layout. 3: adds Steam native achievement `groups` and per-achievement `group_id`
--- (v2 had names, descriptions, icons and `hidden` matched by `api_name` without groups); get_or_fetch rebuilds older ones.
M.SCHEMA_VERSION = 3

--- Text of the page's embedded JSON (a JSON string inside a script's JS string literal): one JS unescape, then JSON's.
local function unescape_embedded(s)
  s = s:gsub("\\(.)", "%1")
  local ok, decoded = pcall(json.decode, '"' .. s .. '"')
  return ok and type(decoded) == "string" and decoded or s
end

--- Extracts a balanced JSON array `[...]` starting at `start_pos` in plain JSON text `s`.
local function extract_json_array(s, start_pos)
  if s:sub(start_pos, start_pos) ~= "[" then return nil end
  local depth = 0
  local in_str = false
  local esc = false
  local len = #s
  for i = start_pos, len do
    local b = s:byte(i)
    if in_str then
      if esc then
        esc = false
      elseif b == 92 then -- '\'
        esc = true
      elseif b == 34 then -- '"'
        in_str = false
      end
    else
      if b == 34 then -- '"'
        in_str = true
      elseif b == 91 then -- '['
        depth = depth + 1
      elseif b == 93 then -- ']'
        depth = depth - 1
        if depth == 0 then
          return s:sub(start_pos, i), i
        end
      end
    end
  end
  return nil
end

--- Finds the end of a JS double-quoted string literal starting from `pos` (inside the string).
local function find_js_string_end(s, pos)
  local len = #s
  local i = pos
  while i <= len do
    local b = s:byte(i)
    if b == 92 then -- '\' skips next char
      i = i + 2
    elseif b == 34 then -- unescaped '"'
      return i
    else
      i = i + 1
    end
  end
  return len + 1
end

--- Decodes the dehydrated `groups` array from Steam's Community achievements page, returning (items, groups) or nil.
local function parse_community_groups_json(html)
  local function try_decode(arr_json)
    if not arr_json or arr_json:sub(1, 1) ~= "[" then return nil end
    local ok, decoded = pcall(json.decode, arr_json)
    if not ok or type(decoded) ~= "table" or #decoded == 0 then return nil end

    local items, groups, seen = {}, {}, {}
    local found_any_ach = false
    for idx, g in ipairs(decoded) do
      if type(g) == "table" and type(g.achievements) == "table" then
        if g.developeronly ~= true and g.ispublic ~= false then
          local gid = tonumber(g.id) or 0
          local group_has_ach = false
          for _, a in ipairs(g.achievements) do
            if type(a) == "table" and type(a.api_name) == "string" and #a.api_name > 0 then
              found_any_ach = true
              group_has_ach = true
              if not seen[a.api_name] then
                seen[a.api_name] = true
                items[#items + 1] = {
                  api_name = a.api_name,
                  name = tostring(a.name or ""),
                  description = tostring(a.description or ""),
                  hidden = a.hidden == true,
                  icon = tostring(a.icon_achieved or ""),
                  icon_locked = tostring(a.icon_unachieved or ""),
                  group_id = tonumber(a.groupid) or gid,
                }
              end
            end
          end
          if group_has_ach then
            local dlc = tonumber(g.dlcappid) or 0
            groups[#groups + 1] = {
              id = gid,
              name = tostring(g.name or ""),
              dlc_appid = dlc > 0 and dlc or 0,
              order = tonumber(g.order) or (idx - 1),
              kind = dlc > 0 and "dlc" or "base",
            }
          end
        end
      end
    end
    if found_any_ach and #items > 0 then
      return items, groups
    end
    return nil
  end

  -- 1. Escaped JSON inside a JS string literal (current React SSR dehydrated state): \"groups\":[...]
  local pos = 1
  while true do
    local s_pos, e_pos = html:find('\\"groups\\":%[', pos)
    if not s_pos then break end
    local js_end = find_js_string_end(html, e_pos)
    local raw = html:sub(e_pos, js_end - 1)
    local unescaped = raw:gsub("\\(.)", "%1")
    local arr_json = extract_json_array(unescaped, 1)
    local items, groups = try_decode(arr_json)
    if items then return items, groups end
    pos = e_pos + 1
  end

  -- 2. Raw unescaped JSON (e.g. <script type="application/json">): "groups":[...]
  pos = 1
  while true do
    local s_pos, e_pos = html:find('"groups":%[', pos)
    if not s_pos then break end
    local arr_json = extract_json_array(html, e_pos)
    local items, groups = try_decode(arr_json)
    if items then return items, groups end
    pos = e_pos + 1
  end

  return nil
end

--- Parses the achievements embedded in the community page's dehydrated React query state into a list of
--- { api_name, name, description, hidden, icon, icon_locked, group_id? } plus optional `groups` list,
--- keyed by Steam's own api_name (no row order to trust).
function M.parse_community_state(html)
  local items, seen = {}, {}
  if not html or #html == 0 then return items, nil end

  local json_items, json_groups = parse_community_groups_json(html)
  if json_items and #json_items > 0 then
    return json_items, json_groups
  end

  local q = '\\"'
  local pattern = table.concat({
    q, 'api_name', q, ':', q, '(.-)', q, ',', q, 'name', q, ':', q, '(.-)', q, ',', q, 'description', q, ':', q, '(.-)', q, ',',
    q, 'hidden', q, ':(%a+),', q, 'archived', q, ':%a+,', q, 'icon_achieved', q, ':', q, '(.-)', q, ',',
    q, 'icon_unachieved', q, ':', q, '(.-)', q,
  })
  for api_name, name, desc, hidden, icon, icon_locked in html:gmatch(pattern) do
    api_name = unescape_embedded(api_name)
    -- A `.-` that ran past a missing field is far longer than any real value; the state also appears twice.
    if not seen[api_name] and #name < 600 and #desc < 2000 then
      seen[api_name] = true
      items[#items + 1] = {
        api_name = api_name,
        name = unescape_embedded(name),
        description = unescape_embedded(desc),
        hidden = hidden == "true",
        icon = icon:gsub("\\", ""),
        icon_locked = icon_locked:gsub("\\", ""),
      }
    end
  end
  return items, nil
end

--- Parses Steam Community achievements HTML page into list of { icon, name, description }
--- (the page before 2026; rows carry no api_name, so they can only be paired by position).
function M.parse_community_html(html)
  local items = {}
  if not html or #html == 0 then return items end

  for block in html:gmatch('<div class="achieveRow%s*">(.-)<div style="clear: both;"></div>') do
    local icon = block:match('<div class="achieveImgHolder">%s*<img src="([^"]+)"')
    local title = block:match('<div class="achieveTxt">.-<h3>(.-)</h3>')
    local desc  = block:match('<div class="achieveTxt">.-<h5>(.-)</h5>')
    items[#items + 1] = {
      icon = icon or "",
      name = M.strip_html(title or ""),
      description = M.strip_html(desc or ""),
    }
  end

  return items
end

--- Parses Steam WebAPI GetGlobalAchievementPercentagesForApp response into list of { id, percent }
function M.parse_webapi_percentages(body)
  local items = {}
  if not body or #body == 0 then return items end
  local ok, data = pcall(json.decode, body)
  if not ok or type(data) ~= "table" then return items end
  local pct_table = data.achievementpercentages
  if type(pct_table) ~= "table" or type(pct_table.achievements) ~= "table" then return items end

  for _, entry in ipairs(pct_table.achievements) do
    if entry.name then
      items[#items + 1] = {
        id = tostring(entry.name),
        percent = tonumber(entry.percent) or 0,
      }
    end
  end
  return items
end

--- Merges WebAPI percentages and Community HTML into canonical schema.
function M.merge_schema(native_appid, webapi_items, html_items, html_groups)
  local achievements = {}
  html_items = html_items or {}

  -- The current page names every achievement by its api_name: pair by that. Only the old page's rows (no api_name)
  -- are paired by position, and only when their count is the API's (a different count means they are not its list).
  local by_name, positional = {}, #html_items == #webapi_items
  for _, item in ipairs(html_items) do
    if item.api_name then by_name[item.api_name] = item end
  end

  for i, api_item in ipairs(webapi_items) do
    local html = by_name[api_item.id] or (positional and not html_items[i].api_name and html_items[i]) or nil
    local name = (html and #html.name > 0) and html.name or api_item.id
    achievements[#achievements + 1] = {
      id = api_item.id,
      name = name,
      description = html and html.description or "",
      icon = html and html.icon or "",
      hidden = html and html.hidden == true or nil,
      global_pct = api_item.percent,
      group_id = html and html.group_id or nil,
    }
  end

  return {
    native_appid = tonumber(native_appid) or 0,
    version = M.SCHEMA_VERSION,
    total = #achievements,
    fetched_at = os.time(),
    achievements = achievements,
    groups = (type(html_groups) == "table" and #html_groups > 0) and html_groups or nil,
  }
end

local function default_http_get(url, is_json)
  local net = require("net")
  local accept = is_json and "application/json" or "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
  local ok, res = pcall(net.get, url, {
    source = "steam-web",
    headers = {
      ["Accept"] = accept,
      ["User-Agent"] = "steam-cartridges (Millennium plugin)",
    },
    timeout = 10,
  })
  if not ok or not res or not res.status or res.status ~= 200 or not res.body then
    return nil, (res and res.status) and ("HTTP " .. tostring(res.status)) or "request failed"
  end
  return res.body
end

--- Fetches a schema keylessly from Steam public endpoints (not stored: get_or_fetch stores it).
function M.fetch(native_appid, http_get_json, http_get_html)
  local id = tostring(math.floor(tonumber(native_appid) or 0))
  if id == "0" then return nil, "invalid native appid" end

  local get_json = http_get_json or function(u) return default_http_get(u, true) end
  local get_html = http_get_html or function(u) return default_http_get(u, false) end

  local api_url = "https://api.steampowered.com/ISteamUserStats/GetGlobalAchievementPercentagesForApp/v0002/?gameid=" .. id
  local api_body, err = get_json(api_url)
  if not api_body then
    return nil, "percentages fetch failed: " .. tostring(err)
  end

  local webapi_items = M.parse_webapi_percentages(api_body)
  if #webapi_items == 0 then
    return nil, "no achievements found in percentages"
  end

  local html_url = "https://steamcommunity.com/stats/" .. id .. "/achievements/"
  local html_body = get_html(html_url)
  local html_items, html_groups
  if html_body then
    html_items, html_groups = M.parse_community_state(html_body)
  else
    html_items = {}
  end
  if #html_items == 0 and html_body then
    html_items = M.parse_community_html(html_body)
    html_groups = nil
  end

  local schema = M.merge_schema(id, webapi_items, html_items, html_groups)
  -- A page we could not read leaves raw ids and no icons: kept (the API's list is true), built again at the next refresh.
  if #html_items == 0 then schema.unreadable = true end
  return schema
end

--- The shortcut's schema (stored, else fetched and stored) and its unlocks.
function M.get_or_fetch(shortcut_appid, native_appid, http_get_json, http_get_html)
  local nid = tonumber(native_appid) or 0
  local sc = store.ensure_shortcut(shortcut_appid, nid)
  local schema = (nid > 0) and store.get_schema(nid) or nil
  -- A schema from before SCHEMA_VERSION, or one built without the page's names and icons, is rebuilt; if that fails,
  -- it is kept rather than lost.
  local outdated = schema ~= nil and ((tonumber(schema.version) or 0) < M.SCHEMA_VERSION or schema.unreadable == true)
  if (not schema or outdated) and nid > 0 then
    local fetched, err = M.fetch(nid, http_get_json, http_get_html)
    if fetched then
      store.save_schema(nid, fetched)
      schema = fetched
    elseif not schema then
      return { schema = nil, unlocks = sc.unlocks, error = err }
    end
  end
  return {
    schema = schema,
    unlocks = sc.unlocks or {},
  }
end

return M
