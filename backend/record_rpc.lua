--- The record facade: EnsureFresh (resolves stale parts) and GetAllRecords (disk only).
--- Migration plan M4b; M5a adds "metadata" and GetAllRecords; M10 removed GetGameRecord (never called).

local core             = require("rpc")
local resolve_identity  = require("resolve_identity")
local metadata_service  = require("metadata_service")
local art_service       = require("art_service")
local media_service     = require("media_service")
local provided_store    = require("provided_store")
local metadata_db       = require("web_metadata_db")
local steam_store_store = require("steam_store_store")

local method = core.method

-- Achievements modules are loaded on first use: they pull in the trophy and RetroAchievements
-- readers, which the record facade's other parts (and their test suites) do not need.
local function ach() return require("ach_service") end
local function fresh() return require("fresh_policy") end
local function now_ms() return math.floor(os.time() * 1000) end

local RPC = {}

--- The `provided` part (ADR-0067): which source an extension pushed for the shortcut, and its title. Disk only.
local function provided_part(appid)
  local rec = provided_store.get(appid)
  local now = os.time() * 1000
  if type(rec) ~= "table" then return { status = "unsupported", checkedAt = now } end
  return { status = "ok", source = rec.source, data = { source = rec.source, title = rec.title, provider = rec.provider }, checkedAt = now }
end

local function need(data, field)
  if data[field] == nil then error("missing " .. field) end
  return data[field]
end

local SHORTCUT_MIN = 0x80000000

local function is_shortcut(appid)
  local n = tonumber(appid)
  return n ~= nil and n >= SHORTCUT_MIN
end

-- A forced lookup answered from disk only is worth one line per game per session: without it a "Fetch now"
-- that fetches nothing (the setup gate, or a game the user never validated) succeeds silently.
local forced_disk_logged = {}
-- A game not confirmed in Library Setup's Games step gets no achievements (ADR-0086, kept by ADR-0121): one line per game
-- per session, so a report of "no achievements" says why (Sparks, 0.7.7-beta: the log said nothing).
local unconfirmed_logged = {}

RPC.EnsureFresh = method("EnsureFresh", function(data)
  local appid = need(data, "appid")
  if not is_shortcut(appid) then return { error = "not a shortcut" } end
  local requested = need(data, "parts")
  local ctx = data.context or {}
  local caller_offline = ctx.noNetwork == true -- a paint from disk; a fetch follows it
  -- Library Setup (ADR-0086): until the user has run it, and for a game the user has not validated (a new game, a
  -- skipped one), a view or the sync answers from disk only. A game from before setup ("existing") fetches as before.
  local gate_open = require("setup_store").gate_open()
  local may_fetch = require("choices_store").may_fetch(appid)
  -- A game a store pushed (steam-cartridges-third-party) was never in Library Setup's list; the extension's "fill in missing game
  -- info" setting is the user's say for it (once setup is done): its Game Info and media may be completed from the web sources.
  if not may_fetch then
    local pushed = provided_store.get(appid)
    may_fetch = type(pushed) == "table" and pushed.fill ~= false
  end
  -- Fallback for games already manually linked by hand (IGDB, ScreenScraper, or manual Steam mapping) before manual links
  -- recorded a validated choice in choices_store: the user explicitly chose the game, so let it fetch its media and updates.
  if not may_fetch then
    local ok_m, rec = pcall(function() return require("web_metadata_db").get(appid) end)
    if ok_m and type(rec) == "table" and type(rec.linked) == "table" and rec.linked.source and rec.linked.id then
      may_fetch = true
    else
      local ok_s, entry = pcall(function() return require("steam_store_store").get(appid) end)
      if ok_s and type(entry) == "table" and type(entry.mapping) == "table" and entry.mapping.source == "manual" then
        may_fetch = true
      end
    end
  end
  if not gate_open or not may_fetch then ctx.noNetwork = true end
  if gate_open and not may_fetch and data.context and data.context.noNetwork ~= true and not unconfirmed_logged[appid] then
    unconfirmed_logged[appid] = true
    pcall(function()
      local c = require("choices_store").get(appid)
      require("plog").event("ach", "game " .. tostring(appid) .. ": not confirmed in Library Setup (Games step, state="
        .. tostring(c and c.kind or "no answer") .. "): no achievements or game info fetched until it is")
    end)
  end
  if ctx.force and (not gate_open or not may_fetch) and not forced_disk_logged[appid] then
    forced_disk_logged[appid] = true
    local why = not gate_open and "library setup not finished" or "game not validated in library setup"
    pcall(function()
      require("plog").event("fetch", "forced lookup of \"" .. tostring(ctx.title or appid) .. "\" answered from disk (" .. why .. ")")
    end)
  end

  -- A background run (the sync) asks for many games: the achievements file is written in batches, closed by MarkKnown{final}.
  if ctx.deferSave then require("achievements_store").begin_batch(); fresh().begin_batch() end
  local calls_before = 0
  for _, n in pairs(require("net").stats().http_calls) do calls_before = calls_before + n end

  local parts = {}
  for _, name in ipairs(requested) do
    if name == "identity" and ctx.noNetwork then
      -- Disk only (ADR-0060's paint, and before Library Setup): the saved link, else not known yet. No search, no
      -- freshness stamp, no remembered error.
      parts.identity = resolve_identity.saved(appid) or { status = "pending", checkedAt = now_ms() }
      ctx.identity = parts.identity
    elseif name == "identity" then
      -- A lookup that failed less than 30 min ago is answered from memory (a saved mapping always wins).
      local recent = not ctx.force and not resolve_identity.saved(appid) and fresh().recent_error(appid, "identity", now_ms())
      if recent then
        parts.identity = recent
      else
        parts.identity = resolve_identity.ensure(appid, ctx)
        if parts.identity.status == "ok" or parts.identity.status == "error" then
          fresh().touch(appid, "identity", now_ms(), parts.identity.status)
        end
        if parts.identity.status == "error" then
          fresh().remember_error(appid, "identity", now_ms(), parts.identity)
        else
          fresh().forget_error(appid, "identity")
        end
      end
      ctx.identity = parts.identity -- later parts of this same call see the fresh identity
    elseif name == "provided" then
      -- What an extension pushed for the shortcut (ADR-0067), disk only.
      parts.provided = provided_part(appid)
    elseif name == "metadata" then
      parts.metadata = metadata_service.ensure(appid, ctx)
      -- The view's paint (ADR-0060): nothing usable on disk yet means the page asks its sources next.
      if ctx.noNetwork and parts.metadata.status == "pending" then parts.metadata.stale = true end
    elseif name == "artwork" then
      -- Only a lookup without a Steam match can fail (SteamGridDB); a failure less than 30 min ago is answered
      -- from memory. A Steam match (a new mapping) always asks again.
      local identity = ctx.identity
      local native = identity and identity.data and identity.data.native
      local recent = not ctx.force and not native and fresh().recent_error(appid, "artwork", now_ms())
      if recent then
        parts.artwork = recent
      else
        parts.artwork = art_service.ensure(appid, ctx)
        if parts.artwork.status == "error" then
          fresh().remember_error(appid, "artwork", now_ms(), parts.artwork)
        else
          fresh().forget_error(appid, "artwork")
        end
      end
    elseif name == "media" then
      -- Community media (features plan F2): a failure less than 30 min ago is answered from memory, as for artwork.
      local recent = not ctx.force and fresh().recent_error(appid, "media", now_ms())
      if recent then
        parts.media = recent
      else
        parts.media = media_service.ensure(appid, ctx)
        -- Held back by Library Setup, not by a paint: no fetch will follow, so the answer is final. "pending" kept Steam's
        -- Community Content placeholder loading for nothing (public PR #11).
        if parts.media.status == "pending" and not caller_offline and (not gate_open or not may_fetch) then
          parts.media = { status = "unsupported", message = "library setup", checkedAt = now_ms() }
        end
        if parts.media.status == "error" then
          fresh().remember_error(appid, "media", now_ms(), parts.media)
        else
          fresh().forget_error(appid, "media")
        end
      end
    elseif name == "achievements" then
      -- The native app comes from the identity: this call's fresh one, else the frontend's, else disk.
      -- Only a steam-store route uses a Steam match (a shortcut moved to web-scraping is unmatched here).
      local identity = ctx.identity
      if not identity and (ctx.route or {}).bucket == "steam-store" then identity = resolve_identity.saved(appid) end
      local native = identity and identity.data and identity.data.native
      -- The schema is refreshed at most every 24 h; unlocks are read by their own channels (Flow C).
      local now = now_ms()
      local cached = ach().local_part(appid)
      local due = ctx.force or not cached or fresh().is_stale(appid, "achievements", cached, now)
      -- A pack's schema is also due when its icon sources now hold more than it was built with (a RetroAchievements key
      -- added since): without this the 24 h cache kept the game's icon until it expired.
      if not due and ach().icons_due(appid) then due = true end
      -- A Steam schema is also due when it belongs to another Steam game than the shortcut's match now (a re-link), or
      -- when it was built by an older reader (steam_schema.SCHEMA_VERSION; tried again at most every error TTL).
      local stored = cached and cached.data and cached.data.schema
      if not due and type(stored) == "table" and stored.native_appid then
        local linked = native and tonumber(native.appid)
        local checked = fresh().checked_at(appid, "achievements") or 0
        if linked and linked > 0 and linked ~= tonumber(stored.native_appid) then
          due = true
        elseif (tonumber(stored.version) or 0) < require("steam_schema").SCHEMA_VERSION and now - checked >= fresh().TTL.error then
          due = true
        end
      end
      -- ADR-0060: with nothing stored, a lookup that found no source or failed is not repeated until it comes
      -- due (24 h / 30 min): every view, ingest run and observer poll used to ask the sources again.
      -- An "unsupported" memo carries the source list it was found with (ach_service.signature): an update that adds a
      -- source or a native port (ADR-0072) asks once again instead of waiting out the 24 h.
      local remembered = not cached and not ctx.force and fresh().remembered(appid, "achievements", now, ach().signature())
      if cached and not due then
        parts.achievements = cached
      elseif remembered then
        local memo = fresh().recent_error(appid, "achievements", now)
        parts.achievements = memo or { status = remembered.status, checkedAt = remembered.at }
      elseif ctx.noNetwork then
        -- The view's paint (ADR-0060): what is stored, flagged when a refresh is due; never a source.
        parts.achievements = cached or { status = "pending", checkedAt = now }
        parts.achievements.stale = true
      else
        parts.achievements = ach().ensure(appid, {
          native = native and native.appid or nil,
          hardcore = ctx.hardcore ~= false,
          title = ctx.title,
        })
        local st = parts.achievements.status
        if st == "ok" or st == "error" or st == "unsupported" then fresh().touch(appid, "achievements", now_ms(), st, ach().signature()) end
        if st == "error" then
          fresh().remember_error(appid, "achievements", now_ms(), parts.achievements)
          -- A failed refresh keeps what is stored (as metadata does), and comes due again after 30 min.
          if cached then parts.achievements = cached end
        else
          fresh().forget_error(appid, "achievements")
        end
      end
    end
    -- Unknown part names are ignored (not an error).
  end

  -- Which sources are paused right now (M7a breakers), so a background run can stop instead of hammering.
  local result = { appid = tonumber(appid), parts = parts }
  local calls_after = 0
  for _, n in pairs(require("net").stats().http_calls) do calls_after = calls_after + n end
  result.requests = calls_after - calls_before -- the caller paces itself by this: a game served from disk costs no pause
  local paused = require("net").stats().paused
  if next(paused) ~= nil then result.paused = paused end
  return result
end)

--- Game Data editor (features plan F1): { appid, metadata } stores a manual edit and returns the
--- metadata part (source "custom") for the record; no network, no refresh.
RPC.SaveCustomMetadata = method("SaveCustomMetadata", function(data)
  local part, err = metadata_service.save_custom(need(data, "appid"), need(data, "metadata"))
  if not part then return { error = err } end
  return { part = part }
end)

--- { appid }: drop the manual edit. The caller then runs EnsureFresh(["metadata"]) to get the fetched data.
RPC.ClearCustomMetadata = method("ClearCustomMetadata", function(data)
  local removed, err = metadata_service.clear_custom(need(data, "appid"))
  if removed == nil then return { error = err } end
  return { removed = removed }
end)

--- Every DB record and every saved mapping, disk only. Replaces the frontend's
--- getAllMetadata preload in M5b. Millennium refuses an answer over 8 MB, and the stored achievements carry their icons
--- (a 219-game library reached 11 MB), so a caller may ask for a page: `{ max_bytes, after }` answers the records whose key
--- sorts after `after`, up to about `max_bytes` of JSON, and `next` (the last key sent) while more remain. Without
--- `max_bytes` everything is answered at once.
RPC.GetAllRecords = method("GetAllRecords", function(data)
  local records = {}
  -- `only` (an appid, signed or not): just that game's record. A single game's page asked for the whole library (5 MB, read
  -- and encoded again for every page) to show one game, 2026-12-05.
  local only = data and tonumber(data.only) or nil
  if only and only < 0 then only = only + 4294967296 end
  local only_key = only and string.format("%d", only) or nil
  local all_meta = metadata_db.get_all()
  for key, rec in pairs(all_meta) do
    if only_key and key ~= only_key then goto skip_meta end
    records[key] = records[key] or {}
    records[key].metadata = { status = "ok", data = rec, source = rec.custom_override and "custom" or "local_db" }
    ::skip_meta::
  end
  for key, mapping in pairs(steam_store_store.get_state().mappings) do
    if only_key and key ~= only_key then goto skip_map end
    records[key] = records[key] or {}
    records[key].identity = {
      status = "ok",
      data = { native = { appid = mapping.steam_appid, source = mapping.source } },
      source = "steam-store",
    }
    ::skip_map::
  end
  for _, key in ipairs(provided_store.keys()) do
    local p = (not only_key or tostring(key) == only_key) and provided_part(tonumber(key)) or { status = "skipped" }
    if p.status == "ok" then
      records[key] = records[key] or {}
      records[key].provided = p
    end
  end
  for key in pairs(records) do
    local achievements = ach().local_part(tonumber(key))
    if achievements then records[key].achievements = achievements end
  end
  -- A shortcut with stored achievements but no metadata and no mapping (ADR-0045: the frontend preloads
  -- every stored part into Steam's progress cache at start-up).
  for _, appid in ipairs(ach().stored_appids()) do
    local key = tostring(appid)
    if not records[key] and (not only_key or key == only_key) then
      local achievements = ach().local_part(appid)
      if achievements then records[key] = { achievements = achievements } end
    end
  end
  local max_bytes = tonumber(data and data.max_bytes)
  if not max_bytes then return { records = records } end
  local keys = {}
  for key in pairs(records) do keys[#keys + 1] = key end
  table.sort(keys)
  local after = data.after ~= nil and tostring(data.after) or nil
  local page, used, last = {}, 0, nil
  for _, key in ipairs(keys) do
    if after == nil or key > after then
      local size = #require("json").encode(records[key]) + #key + 4
      if next(page) ~= nil and used + size > max_bytes then return { records = page, next = last } end
      page[key], used, last = records[key], used + size, key
    end
  end
  return { records = page }
end)

--- New unlocks since the last check (Flow C, M6b polls this every 2 s). K1: `new_unlocks` is always a list.
RPC.CheckUnlocks = method("CheckUnlocks", function(data)
  local appid = need(data, "appid")
  if not is_shortcut(appid) then return { error = "not a shortcut" } end
  return require("achievements_observer").check_unlocks(tonumber(appid), tonumber(data.native) or 0, data.title, { final = data.final == true })
end)

--- Shortcuts in shortcuts.vdf the plugin has not seen before (Flow B). The first call seeds the file
--- with the current library and returns none, so an existing library is never fetched in one storm.
RPC.GetNewShortcuts = method("GetNewShortcuts", function(_)
  return { shortcuts = require("registry").new_shortcuts() }
end)

--- Mark shortcuts as handled: { appids = [...] }.
RPC.MarkKnown = method("MarkKnown", function(data)
  if #need(data, "appids") > 0 then require("registry").mark_known(data.appids) end
  if data.final then
    local st = require("achievements_store")
    st.end_batch()
    fresh().end_batch()
    -- One line closing a background run: what the network cost and what the file cost, no names or paths.
    pcall(function()
      local stats = st.stats()
      require("plog").event("sync", string.format("run closed: net [%s]; achievements.json saves=%d (%d KB written)",
        require("net").summary(), stats.saves, math.floor(stats.bytes / 1024)))
    end)
  end
  return { ok = true }
end)

--- { appid, key, title?, cacheDays? }: one ScreenScraper image of the media part, as base64 (features plan F2b). The
--- bytes come from disk when kept (cacheDays > 0, ADR-0051), else are downloaded; the answer never carries the URL.
RPC.GetMediaImage = method("GetMediaImage", function(data)
  local appid = need(data, "appid")
  if not is_shortcut(appid) then return { error = "not a shortcut" } end
  local image, err = media_service.image(tonumber(appid), need(data, "key"), data.title, data.cacheDays)
  if not image then return { error = err } end
  return image
end)

RPC.GetManualChunk = method("GetManualChunk", function(data)
  local appid = need(data, "appid")
  if not is_shortcut(appid) then return { error = "not a shortcut" } end
  local chunk, err = media_service.manual_chunk(tonumber(appid), need(data, "key"), data.title, data.index, data.cacheDays)
  if not chunk then return { error = err } end
  return chunk
end)


--- { appid, key }: the stored first-page cover of a manual as base64, or {} (features plan F2c).
RPC.GetManualCover = method("GetManualCover", function(data)
  local appid = need(data, "appid")
  if not is_shortcut(appid) then return { error = "not a shortcut" } end
  local cover, err = media_service.manual_cover(tonumber(appid), need(data, "key"), data.cacheDays)
  if not cover then return { error = err } end
  return cover
end)

--- { appid, key, base64 }: store a manual's rendered first page as its cover.
RPC.SaveManualCover = method("SaveManualCover", function(data)
  local appid = need(data, "appid")
  if not is_shortcut(appid) then return { error = "not a shortcut" } end
  local res, err = media_service.save_manual_cover(tonumber(appid), need(data, "key"), need(data, "base64"), data.cacheDays)
  if not res then return { error = err } end
  return res
end)

--- { days }: delete the downloads of every game not opened in the last `days` days, all of them for 0 (ADR-0051).
RPC.PruneMediaCache = method("PruneMediaCache", function(data)
  return media_service.prune_cache(data.days)
end)

--- { appid, source, target }: manually link or override achievement source.
--- source: "ra" | "steam" | "none" | "pack"
--- target: RA game id or url, Steam appid or url, an achievement pack's id, or nil
--- Any choice but "pack" drops a pack the user gave the game (achievement_packs.assign).
RPC.SetAchievementSource = method("SetAchievementSource", function(data)
  local appid = need(data, "appid")
  if not is_shortcut(appid) then return { error = "not a shortcut" } end
  local source = need(data, "source")
  local res = ach().set_source(tonumber(appid), source, data.target)
  if type(res) == "table" and res.ok and source ~= "none" then
    pcall(function() require("choices_store").validate_manual(tonumber(appid), { achievements = source }) end)
  end
  return res
end, { user_action = true })

--- { appid, target }: what a RetroAchievements link would give (title, console, total, hash_status), nothing saved (ADR-0122).
RPC.PreviewAchievementSource = method("PreviewAchievementSource", function(data)
  local appid = need(data, "appid")
  if not is_shortcut(appid) then return { error = "not a shortcut" } end
  return ach().preview_ra(tonumber(appid), data.target)
end)

--- { appid, target }: the Exophase games a title or a page address gives (ADR-0122 phase 2), nothing saved.
RPC.PreviewExophaseSource = method("PreviewExophaseSource", function(data)
  local appid = need(data, "appid")
  if not is_shortcut(appid) then return { error = "not a shortcut" } end
  return ach().preview_exophase(data.target)
end)

RPC.ClearAchievementSource = method("ClearAchievementSource", function(data)
  local appid = need(data, "appid")
  if not is_shortcut(appid) then return { error = "not a shortcut" } end
  local s_appid = tonumber(appid)
  local store = require("achievements_store")
  require("achievement_packs").assign(s_appid, nil)
  store.sync(s_appid, nil, {}, nil)
  fresh().touch(s_appid, "achievements", now_ms())
  return { ok = true }
end)

--- { appid, igdb_id, title }: Link a game to an IGDB game ID and fetch its full metadata
RPC.IgdbLink = method("IgdbLink", function(data)
  local appid = need(data, "appid")
  if not is_shortcut(appid) then return { error = "not a shortcut" } end
  return metadata_service.link_igdb(tonumber(appid), need(data, "igdb_id"), data.title, data.preview)
end, { user_action = true })

--- { title }: the IGDB games a title finds, for the link popup; nothing is saved.
RPC.IgdbSearch = method("IgdbSearch", function(data)
  local choices, err = require("web_igdb").search_candidates(need(data, "title"))
  return { candidates = choices or {}, error = err }
end, { user_action = true })

--- { appid, ss_id, title }: link a game to a ScreenScraper game and take its Game Info, saved as the user's own edit (as
--- IgdbLink).
RPC.ScreenscraperLink = method("ScreenscraperLink", function(data)
  local appid = need(data, "appid")
  if not is_shortcut(appid) then return { error = "not a shortcut" } end
  return metadata_service.link_screenscraper(tonumber(appid), need(data, "ss_id"), data.title, data.preview)
end, { user_action = true })

--- { appid, vndb_id, title }: Link a game to a VNDB visual novel ID and fetch its full metadata
RPC.VndbLink = method("VndbLink", function(data)
  local appid = need(data, "appid")
  if not is_shortcut(appid) then return { error = "not a shortcut" } end
  return metadata_service.link_vndb(tonumber(appid), need(data, "vndb_id"), data.title, data.preview)
end, { user_action = true })

--- { title }: the VNDB entries a title finds, for the link popup; nothing is saved.
RPC.VndbSearch = method("VndbSearch", function(data)
  local choices, err = require("web_vndb").search_candidates(need(data, "title"))
  return { candidates = choices or {}, error = err }
end, { user_action = true })

return RPC
