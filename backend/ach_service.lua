--- Achievement schema and unlocks for a shortcut: which source answers? (migration plan M6a).
---
--- Sources, in this order (the chain CartridgesAchievementsGet used to hard-code), each with a
--- `supports` rule so a source is only asked when the shortcut can be one of its games:
---   provided          an extension pushed the player's achievements (ADR-0067: Epic, Xbox from
---                     steam-cartridges-third-party): the stored set is the answer, no network; refreshed only by
---                     the extension's next push
---   (steam            removed, ADR-0088: the Steam Store Mirror is a visual list, not a source)
---   native_port       the shortcut launches a native port (src_native_ports.supports; ADR-0072); this service
---                     persists what the source answers, the source never writes the store
---   rpcs3             a PS3 trophy directory is found from the launch command
---   shadps4           a PS4 trophy directory is found from the launch command
---   vita3k            a Vita title id in a Vita3K command, its trophy files found (vita3k_trophies.lua)
---   xenia             a Xenia command whose game has a .gpd profile file (xenia_achievements.lua)
---   retroachievements a ROM path is found from the launch command
---   pack              an achievement pack matches the shortcut (achievement_packs.lua, ADR-0081): the last resort.
---                     A pack can also answer at native_port's place, replacing a built-in port that it is at least
---                     as complete as (D11); the part's source is then "pack" too.
---
--- K2: a PC game with no ROM path is never sent to RetroAchievements, and a shortcut no source
--- supports is `unsupported` and silent (no log line, no request).

local store       = require("achievements_store")

local M = {}

--- Injectable for tests. nil = the real dependency.
M.deps = {
  entry = nil, -- fun(appid) -> { exe, launch_options } | nil ; nil = shortcuts.vdf lookup
  ps3 = nil,   -- fun(appid) -> res, err          ; nil = ps3_trophies.get_or_fetch
  ps4 = nil,   -- fun(appid) -> res, err          ; nil = ps4_trophies.get_or_fetch
  native_port = nil, -- fun(entry, stored) -> answer, err ; nil = src_native_ports.fetch
  native_port_supports = nil, -- fun(entry) -> boolean ; nil = src_native_ports.supports
  pack = nil,          -- fun(entry, stored) -> answer, err ; nil = src_native_ports.fetch_pack
  pack_supports = nil, -- fun(entry) -> boolean ; nil = src_native_ports.pack_supports
  pack_signature = nil, -- fun() -> string ; nil = achievement_packs.signature
  ra = nil,    -- fun(appid, hardcore) -> res, err ; nil = retroachievements.get_or_fetch
  ps3_dir = nil,  -- fun(exe, launch_options) -> dir | nil ; nil = ps3_trophies.find_trophy_dir
  ps4_dir = nil,  -- fun(exe, launch_options) -> dir | nil ; nil = ps4_trophies.find_trophy_dir
  vita = nil,     -- fun(appid) -> res, err          ; nil = vita3k_trophies.get_or_fetch
  vita_dir = nil, -- fun(exe, launch_options) -> files | nil ; nil = vita3k_trophies.find_trophy_dir
  xenia = nil,    -- fun(appid) -> res, err          ; nil = xenia_achievements.get_or_fetch
  xenia_game = nil, -- fun(exe, launch_options, name) -> game | nil ; nil = xenia_achievements.find_game
  rom_path = nil, -- fun(exe, launch_options) -> path | nil ; nil = retroachievements.extract_rom_path
  provided = nil,    -- fun(appid) -> pushed record | nil ; nil = provided_store.get (ADR-0067)
  now = function() return os.time() end,
}

local function now_ms()
  return math.floor((M.deps.now or os.time)() * 1000)
end

local function default_entry(appid)
  return require("registry").shortcut(appid)
end

local function dep(name, module_name, fn_name)
  return M.deps[name] or function(...) return require(module_name)[fn_name](...) end
end

--- An extension pushed this shortcut's achievements (ADR-0067): the stored set, whose `source` is the pushed one.
local function provided_set(appid)
  local rec = M.deps.provided and M.deps.provided(appid) or require("provided_store").get(appid)
  if type(rec) ~= "table" then return nil end
  local st = store.get_state(appid)
  if not st or not st.schema or st.source ~= rec.source then return nil end
  return { schema = st.schema, unlocks = st.unlocks or {}, source = st.source }
end

--- Persists what src_native_ports answered (a rebuilt schema with every unlock, or only the added unlocks) and
--- names the part's source: "native_port", or "pack" when an achievement pack answered.
local function persist_port(appid, res, err)
  if not res then return nil, err end
  local source = res.source or "native_port"
  if res.rebuilt then
    store.save_schema_and_sync(appid, res.key, res.schema, res.unlocks, source)
  else
    for id, info in pairs(res.added or {}) do store.unlock(appid, id, info.unlocked_time) end
  end
  return { schema = res.schema, unlocks = res.unlocks, answered_by = source }
end

--- A list the user linked by hand on the Cartridge page from an Exophase game page (ADR-0122 phase 2): it wins over every
--- detected source until another choice replaces it. The list is kept as stored (the page changes rarely; Link again to
--- read it anew); the player's unlocks are asked for at most every EXOPHASE_UNLOCKS_S per game (exophase_unlocks.lua).
--- A link whose list is not stored (0.8.1: the lists that shared key "0" and were cleared by the repair) is supported
--- too: its list is read again from the page its key names.
local function exophase_link(appid)
  local st = store.get_state(appid)
  if st and st.source == "exophase" and type(st.schema_appid) == "string" and st.schema_appid:match("^exo_.") then return st end
  return nil
end

M.EXOPHASE_UNLOCKS_S = 10 * 60
--- 2: Exophase schema parsed with Achievement Sets (`groups` + `group_id`); v1 schemas migrate once on next fetch.
M.EXOPHASE_SCHEMA_VERSION = 2
local exo_unlocks_at = {} -- [appid] = os.time() of the last ask this session (the first view of a session always asks)
function M._exo_reset() exo_unlocks_at = {} end

--- The list of a link that lost it or needs a schema migration, read again from its page (an Xbox/Steam/PC page is
--- ".../achievements/", a PlayStation one ".../trophies/"). Reuses already-local icons from `st.schema`.
--- Returns the schema or nil, why.
local function exophase_rebuild(appid, st)
  local slug = st.schema_appid:match("^exo_(.+)$")
  local page_fn = M.deps.exophase_page or require("exophase_rarity").page
  local page, why
  local urls = {}
  if type(st.schema) == "table" and type(st.schema.exophase_url) == "string" and st.schema.exophase_url ~= "" then
    urls[#urls + 1] = st.schema.exophase_url
  else
    urls[#urls + 1] = "https://www.exophase.com/game/" .. slug .. "/achievements/"
    urls[#urls + 1] = "https://www.exophase.com/game/" .. slug .. "/trophies/"
  end
  for _, url in ipairs(urls) do
    page, why = page_fn(url)
    if page then break end
  end
  if not page then
    require("plog").event("ach", string.format("game %s: Exophase link's list could not be read again (%s)", tostring(appid), tostring(why)))
    return nil, "Exophase list to read again: " .. tostring(why)
  end
  local native_appid = nil
  pcall(function()
    local m = require("steam_store_store").get_mapping(appid)
    native_appid = m and tonumber(m.steam_appid) or nil
  end)
  local key, schema, made, failed, reused = M.exophase_schema(page, native_appid, st.schema)
  store.save_schema_and_sync(appid, key, schema, st.unlocks or {}, "exophase")
  require("plog").event("ach", string.format("game %s: Exophase link's list read again from its page: v=%d awards=%d groups=%d icons made=%d failed=%d reused=%d",
    tostring(appid), tonumber(schema.schema_version) or 0, schema.total, schema.groups and #schema.groups or 0, made, failed, reused or 0))
  return schema
end

--- Asks for the player's unlocks of a linked list when due, and stores what changed (a new unlock is added, an older
--- time kept; Exophase and Xbox never take one back). Returns the unlocks to answer with.
local function exophase_poll(appid, schema_key, schema, unlocks)
  local t = (M.deps.now or os.time)()
  local key = tostring(appid)
  if exo_unlocks_at[key] and t - exo_unlocks_at[key] < M.EXOPHASE_UNLOCKS_S then return unlocks end
  exo_unlocks_at[key] = t
  local ok, res = pcall(M.deps.exophase_unlocks or require("exophase_unlocks").fetch, schema)
  if not ok then
    require("plog").event("ach", string.format("game %s: Exophase link: the unlock check threw (%s)", key, tostring(res):sub(1, 120)))
    return unlocks
  end
  if not res then return unlocks end -- exophase_unlocks logged why
  local merged, added = {}, 0
  for id, u in pairs(unlocks or {}) do merged[id] = u end
  for id, u in pairs(res.unlocks or {}) do
    if not merged[id] then merged[id], added = u, added + 1 end
  end
  if added > 0 then
    store.save_schema_and_sync(appid, schema_key, schema, merged, "exophase")
    require("plog").event("ach", string.format("game %s: Exophase link: %d new unlock(s) from %s", key, added, tostring(res.via)))
  end
  return merged
end

local SOURCES = {
  {
    name = "exophase",
    supports = function(ctx) return ctx.appid ~= nil and exophase_link(ctx.appid) ~= nil end,
    fetch = function(appid, ctx)
      local st = exophase_link(appid)
      if not st then return nil, "no Exophase link" end
      local schema = st.schema
      if type(schema) ~= "table" or type(schema.exophase_url) ~= "string" then
        if ctx and ctx.local_only then return nil, "Exophase list to read again (web)" end
        if not require("exophase_switch").on("rebuild") then return nil, "Exophase is off (ADR-0137): no list stored" end
        local err
        schema, err = exophase_rebuild(appid, st)
        if not schema then return nil, err end
        st = store.get_state(appid)
      elseif require("exophase_switch").ENABLED and not (ctx and ctx.local_only) and (tonumber(schema.schema_version) or 0) < M.EXOPHASE_SCHEMA_VERSION then
        -- One-time next-fetch migration of pre-groups Exophase schemas; keeps existing schema & unlocks if offline.
        local rebuilt = exophase_rebuild(appid, st)
        if rebuilt then
          schema = rebuilt
          st = store.get_state(appid)
        end
      end
      -- Icons the link's save had no time for are written a batch per refresh (a save converts only a few seconds' worth:
      -- Millennium ends an RPC after 30 s, and a 37-icon list took 35 s).
      if M.exophase_icons_due(schema) then
        local made, failed = M.exophase_icons(schema)
        store.save_schema_and_sync(appid, st.schema_appid, schema, st.unlocks or {}, "exophase")
        require("plog").event("ach", string.format("game %s: Exophase icons batch: made=%d failed=%d left=%s", tostring(appid), made, failed, tostring(M.exophase_icons_due(schema))))
      end
      local unlocks = st.unlocks or {}
      if not (ctx and ctx.local_only) then unlocks = exophase_poll(appid, st.schema_appid, schema, unlocks) end
      return { schema = schema, unlocks = unlocks }
    end,
  },
  {
    name = "provided",
    supports = function(ctx) return ctx.appid ~= nil and provided_set(ctx.appid) ~= nil end,
    fetch = function(appid)
      local set = provided_set(appid)
      if not set then return nil, "nothing pushed" end
      return set
    end,
  },
  -- No "steam" source (ADR-0088): the Steam Store Mirror is a visual list that cannot be unlocked in a custom game.
  {
    name = "native_port",
    supports = function(_, entry)
      return entry ~= nil and dep("native_port_supports", "src_native_ports", "supports")(entry) == true
    end,
    fetch = function(appid, _, entry)
      return persist_port(appid, dep("native_port", "src_native_ports", "fetch")(entry, store.get_state(appid)))
    end,
  },
  {
    name = "rpcs3",
    supports = function(_, entry)
      return entry ~= nil and dep("ps3_dir", "ps3_trophies", "find_trophy_dir")(entry.exe, entry.launch_options,
        { names = { entry.name, entry.appname } }) ~= nil
    end,
    fetch = function(appid) return dep("ps3", "ps3_trophies", "get_or_fetch")(appid) end,
  },
  {
    name = "shadps4",
    supports = function(_, entry)
      return entry ~= nil and dep("ps4_dir", "ps4_trophies", "find_trophy_dir")(entry.exe, entry.launch_options,
        { names = { entry.name, entry.appname } }) ~= nil
    end,
    fetch = function(appid) return dep("ps4", "ps4_trophies", "get_or_fetch")(appid) end,
  },
  {
    name = "vita3k",
    supports = function(_, entry)
      return entry ~= nil and dep("vita_dir", "vita3k_trophies", "find_trophy_dir")(entry.exe, entry.launch_options,
        { names = { entry.name, entry.appname } }) ~= nil
    end,
    fetch = function(appid) return dep("vita", "vita3k_trophies", "get_or_fetch")(appid) end,
  },
  {
    name = "xenia",
    supports = function(_, entry)
      return entry ~= nil
        and dep("xenia_game", "xenia_achievements", "find_game")(entry.exe, entry.launch_options, entry.name or entry.appname) ~= nil
    end,
    fetch = function(appid) return dep("xenia", "xenia_achievements", "get_or_fetch")(appid) end,
  },
  {
    name = "retroachievements",
    -- The only source that asks the web: never asked while Library Setup lists the games (M.ensure_local).
    network = true,
    supports = function(_, entry)
      if M.deps.rom_path == nil and not require("retroachievements").enabled() then return false end
      return entry ~= nil and dep("rom_path", "retroachievements", "extract_rom_path")(entry.exe, entry.launch_options) ~= nil
    end,
    fetch = function(appid, ctx) return dep("ra", "retroachievements", "get_or_fetch")(appid, ctx.hardcore) end,
  },
  {
    name = "pack",
    supports = function(_, entry)
      return entry ~= nil and dep("pack_supports", "src_native_ports", "pack_supports")(entry) == true
    end,
    fetch = function(appid, _, entry)
      return persist_port(appid, dep("pack", "src_native_ports", "fetch_pack")(entry, store.get_state(appid)))
    end,
  },
}

--- Which sources support a shortcut right now: { shortcut = bool, program = ".ext", options = bool, [source] = bool }.
--- File and string checks only, no network (the same `supports` rules `_resolve` asks). For log lines: no path, no name.
function M.supports_report(appid)
  local entry = (M.deps.entry or default_entry)(appid)
  local out = { shortcut = entry ~= nil, order = {} }
  if entry then
    local exe = tostring(entry.exe or ""):gsub('"', "")
    out.program = (exe:match("%.([%w]+)$") or "none"):lower()
    local ok, name = pcall(function() return require("steam_store_emulators").emulator_name(entry.exe) end)
    out.emulator = ok and name or nil
    out.options = tostring(entry.launch_options or ""):match("%S") ~= nil
  end
  local ctx = { appid = appid }
  for _, source in ipairs(SOURCES) do
    local ok, supported = pcall(source.supports, ctx, entry)
    out[source.name] = ok and supported == true
    out.order[#out.order + 1] = source.name
  end
  return out
end

--- The report as one log cell: "shortcut=found program=exe options=no; native_port=yes rpcs3=no ...".
function M.supports_text(r)
  local cells = {}
  for _, name in ipairs(r.order or {}) do cells[#cells + 1] = name .. "=" .. (r[name] and "yes" or "no") end
  return string.format("shortcut=%s program=%s%s options=%s; %s", r.shortcut and "found" or "missing",
    tostring(r.program or "none"), r.emulator and (" emulator=" .. r.emulator) or "", r.options and "yes" or "no", table.concat(cells, " "))
end

-- A game's unsupported / error outcome is logged once per session (K2 kept these silent; a report then said nothing).
local told = {}
local function tell_once(appid, status, detail)
  local k = tostring(appid) .. ":" .. status .. ":" .. tostring(detail)
  if told[k] then return end
  told[k] = true
  pcall(function()
    local why = M.supports_text(M.supports_report(appid))
    require("plog").event("ach", string.format("game %s: %s%s (%s)", tostring(appid), status,
      detail and (": " .. tostring(detail):sub(1, 160)) or "", why))
  end)
end

local answered = {} -- [appid] = "source:list:unlocked" last told
--- Sensor (0.8.1): which source answered a game's achievements, the list and unlock counts and the list's key kind, told
--- when any of them changes (a game's first answer this session, a new unlock, another source). A source asked before
--- it that had no answer is named with why. With it a report shows the whole path: what answered, with how much.
function M.tell_answer(appid, source, schema, unlocks, tried)
  local total = type(schema) == "table" and type(schema.achievements) == "table" and #schema.achievements or 0
  local unlocked = 0
  for _ in pairs(type(unlocks) == "table" and unlocks or {}) do unlocked = unlocked + 1 end
  local sig = tostring(source) .. ":" .. total .. ":" .. unlocked
  local k = tostring(appid)
  if answered[k] == sig then return end
  answered[k] = sig
  pcall(function()
    local st = store.get_state(appid)
    local key = st and st.schema_appid
    local kind = type(key) == "number" and "steam" or tostring(type(key) == "string" and (key:match("^(%a+)_") or key) or "none")
    require("plog").event("ach", string.format("game %s: answered by %s: list=%d unlocked=%d key=%s%s", k, tostring(source), total,
      unlocked, kind, (tried and #tried > 0) and (" (before it: " .. table.concat(tried, "; ") .. ")") or ""))
  end)
end
M._tell_reset = function() told = {}; answered = {} end

--- Resolve, returning the part and the raw source result (the old RPC's response shape).
--- ctx = { native = number|nil, hardcore = boolean|nil, title = string }
function M._resolve(appid, ctx)
  ctx = ctx or {}
  ctx.appid = appid
  local st = store.get_state(appid)
  if st and (st.source == "none" or st.schema_appid == "none") then
    return { status = "none", source = "none", data = { schema = st.schema, unlocks = {} }, checkedAt = now_ms() }, nil
  end
  local entry = (M.deps.entry or default_entry)(appid)

  local asked, last_err, tried = false, nil, {}
  for _, source in ipairs(SOURCES) do
    local okS, supported = pcall(source.supports, ctx, entry)
    if okS and supported and not (ctx.local_only and source.network) then
      asked = true
      local okF, res, err = pcall(source.fetch, appid, ctx, entry)
      if okF and type(res) == "table" and res.schema then
        local name = (source.name == "provided" and res.source) or res.answered_by or source.name
        M.tell_answer(appid, name, res.schema, res.unlocks, tried)
        local cur = store.get_state(appid)
        return {
          status = "ok",
          source = name,
          data = { schema = res.schema, unlocks = res.unlocks or {}, disabled_groups = cur and cur.disabled_groups or {} },
          checkedAt = now_ms(),
        }, res
      end
      last_err = (okF and (err or (res and res.error))) or (not okF and tostring(res)) or last_err
      tried[#tried + 1] = source.name .. "=" .. tostring((okF and (err or (res and res.error))) or (not okF and "threw") or "no list"):sub(1, 60)
    end
  end

  if not asked then
    -- A Steam list an earlier version stored and the user has unlocks in (ADR-0088 repair 4 keeps those) is no longer
    -- refreshed, but it must not turn into "unsupported" and hide.
    if st and st.schema and st.source == nil and type(st.schema_appid) == "number" then return M.local_part(appid), nil end
    tell_once(appid, "unsupported", entry == nil and "the shortcut is not in shortcuts.vdf" or "no source supports it")
    return { status = "unsupported", checkedAt = now_ms() }, nil
  end
  -- A definite "this ROM has no set" is not a failure: the sync used to count it as one ("8 failed") and the game kept
  -- being asked. It lands as unsupported (remembered, "Missing achievements").
  local why = tostring(last_err or "")
  if why == "unsupported rom hash" or why == "cannot verify the ROM hash" or why == "cannot extract rom path from shortcut" then
    tell_once(appid, "unsupported", why)
    return { status = "unsupported", message = why, checkedAt = now_ms() }, nil
  end
  tell_once(appid, "error", (last_err or "no source returned a schema") .. (#tried > 1 and (" [tried: " .. table.concat(tried, "; ") .. "]") or ""))
  return { status = "error", message = tostring(last_err or "no source returned a schema"), checkedAt = now_ms() }, nil
end

--- Whether a pack's stored schema can be rebuilt with more icons now (see src_native_ports.icons_due), or an emulator
--- set still has icons to convert (emu_icons: a batch per call, Steam refuses file:///), or a RetroAchievements set still
--- has badges to write as files (ra_badges.due). Disk only.
function M.icons_due(appid)
  local entry = (M.deps.entry or default_entry)(appid)
  if entry == nil then return false end
  local st = store.get_state(appid)
  if st and st.schema and require("achievements_store").RARITY_SOURCES[tostring(st.source)] then
    local okE, dueE = pcall(require("emu_icons").due, st.schema)
    if okE and dueE then return true end
  end
  -- The RetroAchievements source's badges still on RetroAchievements' host (ADR-0126: a batch per fetch).
  if st and st.schema and tostring(st.source) == "retroachievements" then
    local okR, dueR = pcall(require("ra_badges").due, st.schema.achievements)
    if okR and dueR then return true end
  end
  -- An Exophase link whose icons are still partly on Exophase's host (a batch per refresh).
  if st and st.schema and tostring(st.source) == "exophase" and M.exophase_icons_due(st.schema) then return true end
  local ok, due = pcall(dep("icons_due", "src_native_ports", "icons_due"), entry, st)
  return ok and due == true
end

local signature = nil
--- What this build can answer: the plugin version, the source names, every native port definition id and the
--- achievement packs (id and revision). A remembered "unsupported" found with another signature is asked again
--- (record_rpc, fresh_policy.remembered). The version is in it because an update can teach a source something without
--- renaming it (0.7.7-beta: RPCS3 disc images; Sparks kept 0.7.6's verdict for 24 h). Only the build's part is cached:
--- packs can be added or edited without a restart.
function M.signature()
  if not signature then
    local names = {}
    for _, source in ipairs(SOURCES) do names[#names + 1] = source.name end
    local ok, defs = pcall(function() return require("native_ports").definitions() end)
    local ids = {}
    for _, def in ipairs(ok and defs or {}) do ids[#ids + 1] = tostring(def.id) end
    table.sort(ids)
    local okv, version = pcall(function() return require("plugin_version").get().version end)
    signature = "v" .. tostring(okv and version or "?") .. "|" .. table.concat(names, ",") .. "|" .. table.concat(ids, ",")
  end
  -- Turning RetroAchievements on or off changes what can be answered: a remembered "unsupported" is asked again.
  local okr, ra_on = pcall(function() return require("retroachievements").enabled() end)
  local base = signature .. ((okr and ra_on) and "|ra" or "")
  local ok, packs = pcall(M.deps.pack_signature or function() return require("achievement_packs").signature() end)
  if ok and type(packs) == "string" and packs ~= "" then return base .. "|" .. packs end
  return base
end

--- Full resolution. Returns a Part<{ schema, unlocks }>.
function M.ensure(appid, ctx)
  return (M._resolve(appid, ctx))
end

--- The first source that reads only the user's own files (not the web) and supports this shortcut, or nil. File and
--- string checks only. Library Setup's list asks it for a confirmed game with no stored list (library_service.row).
function M.local_supported(appid)
  local entry = (M.deps.entry or default_entry)(appid)
  if entry == nil then return nil end
  local ctx = { appid = appid }
  for _, source in ipairs(SOURCES) do
    if not source.network then
      local ok, supported = pcall(source.supports, ctx, entry)
      if ok and supported then return source.name end
    end
  end
  return nil
end

--- Resolve with the local sources only (no web request): for Library Setup's list, which must stay offline. A confirmed
--- RPCS3 game showed "Achievements missing" there because the list only tried packs and native ports (Sparks, 0.7.7-beta).
function M.ensure_local(appid)
  return (M._resolve(appid, { local_only = true }))
end

--- Disk only: the stored schema and unlocks as a part, or nil. Never writes or fetches.
function M.local_part(appid)
  local st = store.get_state(appid)
  if not st or not st.schema then return nil end
  if st.source == "none" or st.schema_appid == "none" then
    return { status = "none", source = "none", data = { schema = st.schema, unlocks = {} }, checkedAt = now_ms() }
  end
  -- `source` tells a synced part (a store's, or RetroAchievements': its freshness is short, fresh_policy) from a local
  -- one. Entries written before the source was stored are RetroAchievements' when their list is ("ra_<game>").
  local source = st.source
  if not source and type(st.schema_appid) == "string" and st.schema_appid:match("^ra_") then source = "retroachievements" end
  return { status = "ok", source = source, data = { schema = st.schema, unlocks = st.unlocks or {}, disabled_groups = st.disabled_groups or {} }, checkedAt = now_ms() }
end

--- Every shortcut appid (a number) the store holds an entry for, with or without a schema. Disk only;
--- GetAllRecords uses it so a shortcut with no metadata and no mapping still gets its part (ADR-0045).
function M.stored_appids()
  local ids = {}
  for _, key in ipairs(store.shortcut_keys()) do
    local n = tonumber(key)
    if n then ids[#ids + 1] = n end
  end
  return ids
end


--- The hash check of a RetroAchievements link: does the shortcut's ROM hash to game `gid`? (ADR-0122: shown before saving.)
local function ra_hash_status(entry, gid)
  if not entry then return "none" end
  local ra = require("retroachievements")
  local rom = ra.extract_rom_path(entry.exe, entry.launch_options)
  if not rom then return "no_rom" end
  local md5 = ra.compute_rom_md5(rom)
  if not md5 then return "hash_failed" end
  local matched_id = ra.get_game_id_by_md5(md5)
  if matched_id and tonumber(matched_id) == gid then return "verified" end
  return matched_id and "mismatch" or "unmapped"
end

local preview_cache = {} -- s_appid -> { gid, schema, unlocks, at } (ms); read by set_source within 5 min
local PREVIEW_TTL_MS = 5 * 60 * 1000

local function ra_gid(target)
  if not target or target == "" then return nil, "missing RetroAchievements URL or game id" end
  local gid = tonumber(tostring(target):match("/game/(%d+)") or tostring(target):match("(%d+)"))
  if not gid or gid <= 0 then return nil, "invalid RetroAchievements game id" end
  return gid
end

--- Fetch a RetroAchievements set (or the preview's copy) without saving it.
local function ra_fetch(s_appid, gid, entry)
  local c = preview_cache[s_appid]
  if c and c.gid == gid and now_ms() - c.at < PREVIEW_TTL_MS then return c.schema, c.unlocks end
  local ra = require("retroachievements")
  if require("net").is_paused("retroachievements") then
    require("plog").event("ach", "RetroAchievements set not fetched now: the source is paused after a 429")
    return nil, "RetroAchievements is rate-limiting requests; the set will be fetched shortly"
  end
  local creds = ra.get_credentials(entry and entry.exe) or {}
  local schema, unlocks = ra.fetch_game_data(gid, creds.username, creds.token, true, creds.api_key)
  if not schema then return nil, "could not fetch game data for RetroAchievements game " .. tostring(gid) end
  preview_cache[s_appid] = { gid = gid, schema = schema, unlocks = unlocks or {}, at = now_ms() }
  return schema, unlocks or {}
end

--- PreviewAchievementSource: the game a RetroAchievements link would give, and the hash check, nothing saved.
function M.preview_ra(s_appid, target)
  local gid, err = ra_gid(target)
  if not gid then return { error = err } end
  local entry = (M.deps.entry or default_entry)(s_appid)
  local schema, ferr = ra_fetch(s_appid, gid, entry)
  if not schema then return { error = ferr } end
  local hash_status = ra_hash_status(entry, gid)
  require("plog").event("ach", "RetroAchievements preview ok=true total=" .. tostring(schema.total) .. " hash=" .. hash_status)
  return { ok = true, game_id = gid, title = schema.title, console = schema.console, total = schema.total, hash_status = hash_status }
end

M.EXOPHASE_ICON_MAX = 200
--- Icons written per call, and the seconds a call may spend on them (whichever ends first): far under the 30 s RPC limit.
M.EXOPHASE_ICON_BATCH = 12
M.EXOPHASE_ICON_SECONDS = 8

--- What the popup says for an Exophase failure.
function M.exophase_error(why)
  local w = tostring(why or "")
  if w == "disabled" then return require("exophase_switch").MESSAGE end
  if w == "address" then return "That is not an Exophase game page. Paste the address of the game's Achievements or Trophies page on exophase.com." end
  if w == "paused" or w == "cloudflare" or w:match("^status%-[45]") or w == "network" then
    return "Exophase did not answer (" .. w .. "). Try again later."
  end
  if w == "no awards" then return "That Exophase page lists no achievements." end
  return "Could not read that Exophase page (" .. w .. ")."
end

--- Whether an Exophase list still has icons on Exophase's host that were not tried yet.
function M.exophase_icons_due(schema)
  if not require("exophase_switch").ENABLED then return false end -- ADR-0137: icons stay as stored
  if type(schema) ~= "table" or type(schema.icon_key) ~= "string" then return false end
  local tried = 0
  for _, a in ipairs(type(schema.achievements) == "table" and schema.achievements or {}) do
    if a.icon_file ~= true and tostring(a.icon or ""):find("^https?://") then
      if a.icon_failed ~= true then return tried < M.EXOPHASE_ICON_MAX end
    elseif a.icon_file == true then
      tried = tried + 1
    end
  end
  return false
end

--- Write a batch of an Exophase list's icons as PNG files under steamui (ADR-0126, so a locked one can be greyed); an
--- icon that cannot be fetched keeps Exophase's address and is not tried again. Changes the schema. Returns made, failed.
function M.exophase_icons(schema)
  local files = require("icon_files")
  local get = M.deps.icon_get or require("net").get_binary -- binary: a plain get cuts a PNG at its first NUL
  local clock = M.deps.clock or os.time
  local started = clock()
  local made, failed = 0, 0
  for i, a in ipairs(type(schema.achievements) == "table" and schema.achievements or {}) do
    if made + failed >= M.EXOPHASE_ICON_BATCH or clock() - started >= M.EXOPHASE_ICON_SECONDS then break end
    local icon = tostring(a.icon or "")
    if icon:find("^https?://") and a.icon_failed ~= true and a.icon_file ~= true then
      local ok, res = pcall(get, icon, { source = "exophase-icons", max_bytes = 2 * 1024 * 1024 })
      local png = ok and type(res) == "table" and tonumber(res.status) == 200 and res.body or nil
      local addr = png and files.put_png(schema.icon_key .. "/" .. i .. ".png", png) or nil
      if addr then a.icon, a.icon_file, made = addr, true, made + 1 else a.icon_failed, failed = true, failed + 1 end
    end
  end
  return made, failed
end

local function norm_group_name(s)
  return (tostring(s or ""):lower():gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Enriches Exophase group `dlc_appid` values from a Steam schema's `groups` by matching normalized names (pure).
--- Returns the number of groups enriched with a real Steam DLC AppID.
function M.enrich_exophase_dlc_appids(groups, steam_groups, game_title)
  if type(groups) ~= "table" or #groups == 0 or type(steam_groups) ~= "table" or #steam_groups == 0 then return 0 end
  local by_name = {}
  local steam_dlcs = {}
  for _, sg in ipairs(steam_groups) do
    local dlc = tonumber(sg and sg.dlc_appid) or 0
    local n = norm_group_name(sg and sg.name)
    if dlc > 0 and n ~= "" then
      by_name[n] = dlc
      steam_dlcs[#steam_dlcs + 1] = { name = n, dlc = dlc }
    end
  end
  if #steam_dlcs == 0 then return 0 end
  local prefix = norm_group_name(game_title)
  local matched = 0
  for _, g in ipairs(groups) do
    if type(g) == "table" and (tonumber(g.id) or 0) > 0 and (tonumber(g.dlc_appid) or 0) == 0 then
      local gn = norm_group_name(g.name)
      local stripped = gn
      if prefix ~= "" and gn:sub(1, #prefix + 1) == prefix .. " " then
        stripped = gn:sub(#prefix + 2)
      end
      local dlc = by_name[gn] or by_name[stripped]
      if not dlc then
        for _, sd in ipairs(steam_dlcs) do
          if #sd.name >= 4 and gn:sub(-#sd.name) == sd.name then
            dlc = sd.dlc
            break
          end
        end
      end
      if dlc and dlc > 0 then
        g.dlc_appid = dlc
        matched = matched + 1
      end
    end
  end
  return matched
end

--- An Exophase page as a stored list (its icons stay on Exophase's address until written: a first batch now, the rest
--- a batch per refresh). When `prev_schema` is given, already-local icons (`steamloopback.host` / `data:`) are reused.
--- Returns key, schema, made, failed, reused.
function M.exophase_schema(page, native_appid, prev_schema)
  local key = "exo_" .. tostring(page.slug)
  local prev_icons = {}
  if type(prev_schema) == "table" and type(prev_schema.achievements) == "table" then
    for _, pa in ipairs(prev_schema.achievements) do
      local ic = type(pa) == "table" and type(pa.icon) == "string" and pa.icon or ""
      if ic:find("^https://steamloopback%.host/", 1, false) or ic:find("^data:", 1, false) then
        prev_icons[tostring(pa.id)] = ic
      end
    end
  end
  local list, reused = {}, 0
  for _, a in ipairs(page.awards or {}) do
    local id = tostring(a.id)
    local icon = prev_icons[id]
    if icon then
      reused = reused + 1
    else
      icon = tostring(a.icon or "")
    end
    list[#list + 1] = {
      id = id, name = tostring(a.name or a.id), description = tostring(a.description or ""),
      icon = icon, icon_locked = "", hidden = a.hidden == true, global_pct = tonumber(a.global_pct),
      group_id = type(a.group_id) == "number" and a.group_id or nil,
    }
  end
  local groups = nil
  if type(page.groups) == "table" and #page.groups > 0 then
    groups = {}
    for _, g in ipairs(page.groups) do
      if type(g) == "table" then
        groups[#groups + 1] = {
          id = tonumber(g.id) or 0,
          name = tostring(g.name or ""),
          dlc_appid = tonumber(g.dlc_appid) or 0,
          order = tonumber(g.order) or (tonumber(g.id) or 0),
          kind = g.kind,
        }
      end
    end
    -- Optional Steam DLC AppID enrichment when the shortcut has a Steam mapping (e.g. Old World + Exophase).
    local nid = tonumber(native_appid) or 0
    if nid > 0 then
      local ss = require("steam_schema")
      local steam_s = store.get_schema(nid)
      if (not steam_s or (tonumber(steam_s.version) or 0) < ss.SCHEMA_VERSION) and tostring(page.slug or ""):match("%-steam$") then
        local ok_f, fetched = pcall(M.deps.steam_fetch or ss.fetch, nid)
        if ok_f and type(fetched) == "table" then
          store.save_schema(nid, fetched)
          steam_s = fetched
        end
      end
      if type(steam_s) == "table" and type(steam_s.groups) == "table" and #steam_s.groups > 0 then
        M.enrich_exophase_dlc_appids(groups, steam_s.groups, page.title)
      end
    end
  end
  local schema = {
    title = tostring(page.title or page.slug), total = #list, achievements = list, platform = page.platform,
    groups = groups, exophase_url = page.url, fetched_at = os.time(), icon_key = key,
    schema_version = M.EXOPHASE_SCHEMA_VERSION,
  }
  local made, failed = M.exophase_icons(schema)
  return key, schema, made, failed, reused
end

--- PreviewExophaseSource: a title (Exophase's search, every platform) or a page address (that page), nothing saved.
--- { ok, choices = { { url, title, details } } } | { error }.
function M.preview_exophase(text)
  local ex = M.deps.exophase or require("exophase_rarity")
  local t = tostring(text or ""):match("^%s*(.-)%s*$")
  if t == "" then return { error = "Type the game's title or paste its exophase.com page address." } end
  if t:find("exophase%.com") then
    local page, why = ex.page(t)
    if not page then return { error = M.exophase_error(why) } end
    return { ok = true, choices = { { url = page.url, title = page.title,
      details = table.concat({ page.platform or "", #page.awards .. " achievements" }, page.platform and " · " or "") } } }
  end
  local games, why = ex.search(t, nil)
  if not games then return { error = M.exophase_error(why) } end
  local choices = {}
  for i, g in ipairs(games) do
    if i > 12 then break end
    choices[#choices + 1] = { url = g.url, title = g.title, details = (g.platforms ~= "" and (g.platforms .. " · ") or "") .. g.total .. " achievements" }
  end
  if #choices == 0 then return { error = "Exophase has no game with that title." } end
  return { ok = true, choices = choices }
end

--- Set a shortcut's achievement source by hand (the Game Data editor, Library Setup's validation): "ra" (a
--- RetroAchievements game id or url), "steam" (refused, ADR-0088), "pack" (an achievement pack's id) or "none".
--- Any choice but "pack" drops a pack the user gave the game. Fetches the chosen list now. Moved from record_rpc's
--- SetAchievementSource (Library Setup phase 3: a service, so the setup service can use it too).
---@return table { ok, source, ... } | { error }
function M.set_source(s_appid, source, target)
  local store = require("achievements_store")
  local packs = require("achievement_packs")
  if source ~= "pack" then packs.assign(s_appid, nil) end

  if source == "pack" then
    packs.reload()
    local def = type(target) == "string" and packs.by_id(target) or nil
    if not def then return { error = "no achievement pack named " .. tostring(target) } end
    packs.assign(s_appid, def.pack.id)
    store.sync(s_appid, nil, {}, nil)
    local part = require("ach_service").ensure(s_appid, {})
    require("fresh_policy").touch(s_appid, "achievements", now_ms())
    if not part or part.status ~= "ok" then
      return { error = "the pack " .. def.pack.id .. " gave no achievements: " .. tostring(part and part.message or "unknown") }
    end
    return { ok = true, source = "pack", pack = def.pack.id, total = def.pack.count }
  elseif source == "none" then
    store.sync(s_appid, "none", {}, "none")
    require("fresh_policy").touch(s_appid, "achievements", now_ms())
    return { ok = true, source = "none" }
  elseif source == "ra" then
    local gid, err = ra_gid(target)
    if not gid then return { error = err } end
    local entry = (M.deps.entry or default_entry)(s_appid)
    local schema, unlocks = ra_fetch(s_appid, gid, entry)
    if not schema then return { error = unlocks } end
    preview_cache[s_appid] = nil
    store.save_schema_and_sync(s_appid, "ra_" .. tostring(gid), schema, unlocks, "retroachievements")
    require("fresh_policy").touch(s_appid, "achievements", now_ms())
    return { ok = true, source = "retroachievements", title = schema.title, total = schema.total, game_id = gid, hash_status = ra_hash_status(entry, gid) }
  elseif source == "exophase" then
    local page, why = (M.deps.exophase_page or require("exophase_rarity").page)(target)
    if not page then return { error = M.exophase_error(why) } end
    local native_appid = nil
    pcall(function()
      local m = require("steam_store_store").get_mapping(s_appid)
      native_appid = m and tonumber(m.steam_appid) or nil
    end)
    local key, schema, made, failed = M.exophase_schema(page, native_appid)
    -- The same page linked again keeps the unlocks already found; another page starts with none.
    local prev = store.get_state(s_appid)
    local keep = prev and prev.source == "exophase" and prev.schema_appid == key and prev.unlocks or {}
    store.save_schema_and_sync(s_appid, key, schema, keep, "exophase")
    require("fresh_policy").touch(s_appid, "achievements", now_ms())
    require("plog").event("ach", string.format("game %s: Exophase list linked by hand: awards=%d groups=%d platform=%s icons made=%d failed=%d left=%s",
      tostring(s_appid), schema.total, schema.groups and #schema.groups or 0, tostring(schema.platform), made, failed, tostring(M.exophase_icons_due(schema))))
    -- The player's unlocks now, so the page shows them on the Link (one profile list, cached 5 min, and one earned call).
    exo_unlocks_at[tostring(s_appid)] = nil
    local okP, unlocks = pcall(exophase_poll, s_appid, key, schema, keep)
    local unlocked = 0
    for _ in pairs(okP and unlocks or {}) do unlocked = unlocked + 1 end
    return { ok = true, source = "exophase", title = schema.title, total = schema.total, platform = schema.platform, unlocked = unlocked }
  elseif source == "steam" then
    return { error = "a Steam achievement list is a visual list only and cannot be unlocked in a custom game: use RetroAchievements or an achievement pack" }
  else
    return { error = "unsupported source: " .. tostring(source) }
  end
end

return M
