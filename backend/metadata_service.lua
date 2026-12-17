--- Metadata resolution: which Game Info to show for a shortcut? (migration plan M5a).
---
--- A port of frontend/features/game-info/policy.ts `gameInfoPlan` plus
--- features/steam-store/index.ts `loadNative` and web_rpc.lua `GetGameMetadata`,
--- called from one place (record_rpc.lua `EnsureFresh`) instead of being spread
--- across the frontend.
---
--- Needs identity: EnsureFresh(appid, {"identity","metadata"}, ctx) resolves
--- identity first in the same call; {"metadata"} alone reads the saved identity
--- (resolve_identity.saved) without a network call for identity.

local resolve_identity = require("resolve_identity")
local metadata_db      = require("web_metadata_db")
local appdetails       = require("steam_store_appdetails")
local igdb             = require("web_igdb")
local vndb             = require("web_vndb")
local vn_detect        = require("vn_detect")

local M = {}

--- A line in the plugin log (plog.lua): which tier answered and why, so "it did not fetch" can be traced.
local function note(msg)
  local ok, plog = pcall(require, "plog")
  if ok then plog.event("metadata", msg) end
end

--- Injectable for tests. nil = the real dependency.
M.deps = {
  fresh = nil,            -- nil = fresh_policy (M7a): when a local record is stale
  screenscraper_fetch = nil, -- nil = ScreenScraper jeuInfos (screenscraper_media.fetch_jeu) mapped by
                             -- M.screenscraper_to_metadata; fun(appid, title, shortcut_info) -> meta|nil
  igdb_fetch = nil,       -- nil = igdb.fetch_game_metadata
  igdb_by_id = nil,       -- fun(appid, igdb_id, title) -> meta|nil, err ; nil = igdb.fetch_by_id (a linked game's refresh)
  igdb_batch = nil,       -- fun(items) -> { [appid] = meta } ; nil = igdb.fetch_by_ids
  vndb_fetch = nil,       -- nil = vndb.fetch_game_metadata
  vndb_by_id = nil,       -- fun(appid, vndb_id, title) -> meta|nil, err ; nil = vndb.fetch_by_id
  vndb_batch = nil,       -- fun(items) -> { [appid] = meta } ; nil = vndb.fetch_by_ids
  vn_detect = nil,        -- fun(entry) -> { is_vn, engine?, label? } ; nil = vn_detect.detect
  screenscraper_by_id = nil, -- fun(appid, ss_id, title) -> meta|nil, err ; nil = screenscraper_media.jeu_by_id, mapped
  appdetails_fetch = nil, -- nil = appdetails.fetch
  web_creds = nil,          -- fun() -> { igdb = bool, screenscraper = bool } ; nil = the accounts on disk (web_config, no network)
  provided = nil,         -- fun(appid) -> pushed record | nil ; nil = provided_store.get (ADR-0067)
  shortcut_info = nil,    -- nil = registry.shortcut (the shortcuts.vdf entry)
  now = function() return os.time() end,
}

--- Names other sources already gave this game: the title of its RetroAchievements set (found by ROM hash, or by name on
--- its console), which spells the game right where the shortcut may not ("Aliens vs. Predator" is RetroAchievements'
--- and IGDB's "Alien vs. Predator"). Read from the stored list only: no network.
local function known_names(appid)
  local ok, names = pcall(function()
    local st = require("achievements_store").get_state(appid)
    local id = st and st.schema_appid
    local title = st and st.schema and st.schema.title
    if type(id) == "string" and id:match("^ra_") and type(title) == "string" and title ~= "" then return { title } end
    return nil
  end)
  return ok and names or nil
end

local function igdb_fetch(appid, title, shortcut_info)
  return (M.deps.igdb_fetch or igdb.fetch_game_metadata)(appid, title, shortcut_info, known_names(appid))
end

local function vndb_fetch(appid, title, shortcut_info)
  return (M.deps.vndb_fetch or vndb.fetch_game_metadata)(appid, title, shortcut_info, known_names(appid))
end

local function has_vn_genre(meta)
  if type(meta) ~= "table" or type(meta.genres) ~= "table" then return false end
  for _, g in ipairs(meta.genres) do
    if type(g) == "string" and g:lower():find("visual novel", 1, true) then return true end
  end
  return false
end

--- Deterministic gate for automatic VNDB lookups: local VN engine marker, or existing Visual Novel genre.
local function vn_eligible(info, existing_meta)
  if has_vn_genre(existing_meta) then return true, "genre" end
  local detect_fn = M.deps.vn_detect or vn_detect.detect
  local ok, res = pcall(detect_fn, info)
  if ok and type(res) == "table" and res.is_vn then
    return true, res.engine or "engine"
  end
  return false, "no-vn-marker"
end

local function appdetails_fetch(steam_appid)
  return (M.deps.appdetails_fetch or appdetails.fetch)(steam_appid)
end

--- The game a link names, by its id (ADR-0087): no title search, so a refresh can never swap the game for another.
local function fetch_linked(appid, linked, title)
  if linked.source == "igdb" then
    return (M.deps.igdb_by_id or igdb.fetch_by_id)(appid, linked.id, title)
  end
  if linked.source == "vndb" then
    return (M.deps.vndb_by_id or vndb.fetch_by_id)(appid, linked.id, title)
  end
  if M.deps.screenscraper_by_id then return M.deps.screenscraper_by_id(appid, linked.id, title) end
  local jeu, err = require("screenscraper_media").jeu_by_id(appid, linked.id)
  if not jeu then return nil, err end
  return M.screenscraper_to_metadata(jeu, appid, title or "")
end

--- A record linked to one IGDB, ScreenScraper, or VNDB game: { source = "igdb" | "screenscraper" | "vndb", id } or nil.
local function linked_of(rec)
  local l = type(rec) == "table" and rec.linked or nil
  if type(l) ~= "table" or (l.source ~= "igdb" and l.source ~= "screenscraper" and l.source ~= "vndb") or tonumber(l.id) == nil then return nil end
  return { source = l.source, id = tonumber(l.id) }
end
M.linked_of = linked_of

--- The platform IGDB and the other sources search on: the one the user confirmed in Library Setup, else the one an
--- emulator runs alone (RPCS3 -> ps3, shadPS4 -> ps4, Vita3K -> vita, Xenia -> xbox360). Without it, a PS3 game
--- launched by RPCS3 was matched to its PS5 remake (Demon's Souls, 2026-12-04: no hint at all).
function M.platform_of(appid, info)
  local ok, choice = pcall(function() return require("choices_store").get(appid) end)
  local platforms = require("platforms")
  if ok and type(choice) == "table" and type(choice.platform) == "string" and platforms.BY_ID[choice.platform] then
    return choice.platform, "confirmed"
  end
  if type(info) == "table" and info.exe then
    local prog = require("steam_store_emulators").program(info.exe)
    local list = platforms.PROGRAMS[prog]
    if type(list) == "table" and #list == 1 then return list[1], "emulator" end
  end
  return nil
end

local conflict_noted = {}

--- A shortcut entry with the platform every search uses (M.platform_of), as a copy; the entry itself when it has one
--- or none is known. Shared with media_service: community content searched ScreenScraper with no platform, found
--- nothing for an RPCS3 Demon's Souls and remembered the miss for the session (2026-12-05).
function M.with_platform(appid, info)
  if type(info) ~= "table" or info.platform ~= nil then return info end
  local platform = M.platform_of(appid, info)
  if not platform then return info end
  local copy = {}
  for k, v in pairs(info) do copy[k] = v end
  copy.platform = platform
  return copy
end

local function shortcut_info(appid)
  if M.deps.shortcut_info then return M.deps.shortcut_info(appid) end
  return M.with_platform(appid, require("registry").shortcut(appid))
end

--- Whether a searched record (no manual link, no user edit) is a release on another platform than the game's own
--- (confirmed, or the only one its emulator runs): Demon's Souls on RPCS3 was stored as the PS5 remake. Such a record
--- is searched again with the platform. A PC / Steam game is never judged (store names vary too much).
function M.platform_conflict(appid, rec)
  if type(rec) ~= "table" or rec.custom_override or linked_of(rec) then return false end
  if type(rec.platforms) ~= "table" or #rec.platforms == 0 then return false end
  local info = shortcut_info(appid)
  local want = type(info) == "table" and info.platform or nil
  local platforms = require("platforms")
  local p = want and platforms.BY_ID[want]
  if not p or platforms.STEAM_SIDE[want] then return false end
  -- Already searched with this platform: the best IGDB had, kept (no search at every ask).
  if rec.platform_searched == want then return false end
  local names = { [p.id:lower()] = true, [tostring(p.name):lower()] = true }
  for _, t in ipairs(p.tags or {}) do names[tostring(t):lower()] = true end
  for _, n in ipairs(rec.platforms) do
    if names[tostring(n):lower()] then return false end
  end
  return true
end

--- ScreenScraper `jeu` record -> our metadata (M5d). Field mapping (decided with the user):
---   synopsis -> description (English first, else the first language available)
---   developpeur -> developers, editeur -> publishers, familles -> franchises, genres -> genres
---   dates -> release_date = the EARLIEST regional date (Steam shows one original release date)
---   joueurs -> single_player (min players is 1) and multiplayer (max players > 1)
---   systeme -> platforms (the system of the release ScreenScraper matched; the frontend infers controller
---              support from a console, ADR-0073)
--- Co-op, split screen and controller flags are not provided by ScreenScraper (controller support
--- keeps coming from the emulator and platform inference, ADR-0038 / ADR-0073), so they are left unset.
local function text_of(v)
  if type(v) == "string" then return v end
  if type(v) ~= "table" then return nil end
  if type(v.text) == "string" then return v.text end
  for _, k in ipairs({ "nom", "nomcomplet", "nomfamille", "nomgenre" }) do
    if type(v[k]) == "string" then return v[k] end
  end
  return nil
end

--- A list of {langue|region, text} (or a bare string / {text}): English first, else the first.
local function localized(list)
  if type(list) == "string" then return list end
  if type(list) ~= "table" then return nil end
  if type(list.text) == "string" then return list.text end
  local first
  for _, e in ipairs(list) do
    local t = text_of(e)
    if t and t ~= "" then
      first = first or t
      if type(e) == "table" and (e.langue == "en" or e.region == "us" or e.region == "wor") then return t end
    end
  end
  return first
end

--- Names from an entry that is a single {text} object or a list of entries (each a string,
--- {text}, or {noms = {{langue, text}}}).
local function names_of(v)
  local out, seen = {}, {}
  local function add(t)
    if t and t ~= "" and not seen[t] then seen[t] = true; out[#out + 1] = t end
  end
  if type(v) == "string" then add(v) return out end
  if type(v) ~= "table" then return out end
  if type(v.text) == "string" then add(v.text) return out end
  for _, e in ipairs(v) do
    if type(e) == "table" and type(e.noms) == "table" then add(localized(e.noms)) else add(text_of(e)) end
  end
  return out
end

local function days_from_civil(y, m, d)
  if m <= 2 then y = y - 1 end
  local era = math.floor((y >= 0 and y or y - 399) / 400)
  local yoe = y - era * 400
  local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end

--- "1991-06-23" | "1991-06" | "1991" -> epoch (UTC); else nil.
local function parse_iso(s)
  s = tostring(s or "")
  local y, m, d = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
  if not y then y, m = s:match("^(%d%d%d%d)%-(%d%d)$"); d = "1" end
  if not y then y = s:match("^(%d%d%d%d)$"); m = "1"; d = "1" end
  if not y then return nil end
  return days_from_civil(tonumber(y), tonumber(m), tonumber(d)) * 86400
end

local function earliest_date(dates)
  local best
  local list = type(dates) == "table" and (dates.text and { dates } or dates) or {}
  for _, e in ipairs(list) do
    local t = parse_iso(text_of(e))
    if t and (not best or t < best) then best = t end
  end
  return best or 0
end

function M.screenscraper_to_metadata(jeu, appid, title)
  if type(jeu) ~= "table" then return nil end
  local nums = {}
  for n in tostring(localized(jeu.joueurs) or ""):gmatch("%d+") do nums[#nums + 1] = tonumber(n) end
  local min_p, max_p = nums[1], nums[#nums]
  return {
    appid = appid,
    title = title,
    ss_id = tonumber(jeu.id),
    matched_title = localized(jeu.noms) or text_of(jeu.nom) or title,
    description = localized(jeu.synopsis) or "",
    developers = names_of(jeu.developpeur),
    publishers = names_of(jeu.editeur),
    franchises = names_of(jeu.familles),
    release_date = earliest_date(jeu.dates),
    genres = names_of(jeu.genres),
    platforms = names_of(jeu.systeme),
    categories = {
      single_player = min_p == nil or min_p <= 1,
      multiplayer = max_p ~= nil and max_p > 1,
    },
    custom_override = false,
  }
end

local function default_screenscraper_fetch(appid, title, info)
  -- The same `jeu` the media source (features plan F2) lists its images from.
  local jeu = require("screenscraper_media").jeu_for(appid, title, info)
  if not jeu then return nil end
  return M.screenscraper_to_metadata(jeu, appid, title)
end

local function screenscraper_fetch(appid, title, info)
  local ok, meta = pcall(M.deps.screenscraper_fetch or default_screenscraper_fetch, appid, title, info)
  if ok then return meta end
  return nil -- ADR-0014: a failing provider is silent, the next tier runs
end

local function fresh()
  return M.deps.fresh or require("fresh_policy")
end

--- What an extension pushed for the shortcut (ADR-0067: Epic, Xbox, ... found by steam-cartridges-third-party), or nil.
--- Disk only: the core never asks a store.
local function provided(appid)
  if M.deps.provided then return M.deps.provided(appid) end
  return require("provided_store").get(appid)
end

--- The pushed Game Info, ready to store, or nil.
local function provided_meta(rec)
  if type(rec) ~= "table" or type(rec.metadata) ~= "table" then return nil end
  local meta = {}
  for k, v in pairs(rec.metadata) do meta[k] = v end
  meta.store_source = rec.source -- the record remembers who wrote it (pushed data found later replaces others)
  return meta
end

local function now_ms()
  return math.floor((M.deps.now or os.time)() * 1000)
end

--- Disk only: the local library_metadata.json record as a metadata part, or nil.
function M.local_part(appid)
  local rec = metadata_db.get(appid)
  if not rec then return nil end
  return { status = "ok", data = rec, source = rec.custom_override and "custom" or "local_db", checkedAt = now_ms() }
end

local SHORTCUT_MIN = 0x80000000

--- A user's manual edit (Game Data editor, features plan F1): the whole record is stored with
--- custom_override = true, which no refresh ever replaces (K15, ensure() and fresh_policy).
---@return table|nil part, string|nil err
function M.save_custom(appid, meta)
  local n = tonumber(appid)
  if not n or n < SHORTCUT_MIN then return nil, "not a shortcut" end
  if type(meta) ~= "table" or type(meta.title) ~= "string" or meta.title == "" then return nil, "invalid metadata" end
  meta.appid = n
  meta.custom_override = true
  -- An edit on a linked game keeps the link, so Revert goes back to the linked game, not to a title search.
  meta.linked = linked_of(meta) or linked_of(metadata_db.get(n))
  local saved = metadata_db.set(n, meta, true)
  return { status = "ok", data = saved, source = "custom", checkedAt = now_ms() }
end

--- Revert, one layer at a time (ADR-0087): an edit on a linked game goes back to the linked game (fetched again by id on
--- the next ensure()); an edit, or a link, alone is removed, so the next ensure() resolves the game from its sources by
--- name. A record that is neither is left alone.
---@return boolean|nil removed, string|nil err
function M.clear_custom(appid)
  local n = tonumber(appid)
  if not n or n < SHORTCUT_MIN then return nil, "not a shortcut" end
  local rec = metadata_db.get(n)
  local linked = linked_of(rec)
  if not (rec and (rec.custom_override or linked)) then return false end
  if rec.custom_override and linked then
    metadata_db.set(n, {
      appid = n, title = rec.title, matched_title = rec.matched_title, linked = linked, custom_override = false,
      igdb_id = linked.source == "igdb" and linked.id or nil,
      ss_id = linked.source == "screenscraper" and linked.id or nil,
      vndb_id = linked.source == "vndb" and linked.id or nil,
    }, true)
    pcall(function() require("fresh_policy").forget_part(n, "metadata") end)
    return true
  end
  return metadata_db.delete(n)
end

--- The fallback record exactly as web_rpc.lua GetGameMetadata builds and persists it.
local function fallback_record(appid, title)
  return {
    appid = appid,
    title = title,
    igdb_id = nil,
    matched_title = title,
    description = "",
    developers = {},
    publishers = {},
    franchises = {},
    release_date = 0,
    genres = {},
    categories = {
      single_player = true,
      multiplayer = false,
      coop = false,
      split_screen = false,
      full_controller = true,
    },
    custom_override = false,
    fallback = true, -- no source knew the game: asked again as soon as one may be (is_fallback)
  }
end

--- A record no source filled in: the fallback written when nothing knew the game (marked `fallback`, or, for one saved
--- before the mark, no source id and no text). Looked up again when a source is set up after the game was added.
local function is_fallback(rec)
  if type(rec) ~= "table" or rec.custom_override then return false end
  if rec.fallback == true then return true end
  return not rec.igdb_id and not rec.ss_id and not rec.vndb_id and not rec.store_source and not rec.steam_appid
    and (rec.description or "") == "" and not (rec.developers and rec.developers[1])
    and not (rec.publishers and rec.publishers[1]) and not (rec.genres and rec.genres[1])
end
M.is_fallback = is_fallback

--- Which web sources could answer a lookup right now: the accounts on disk, never the network. A source that
--- is off or has no account is never asked (ADR-0096).
local function web_creds()
  if M.deps.web_creds then return M.deps.web_creds() or {} end
  local ok, web_config = pcall(require, "web_config")
  if not ok then return {} end
  local function has(get)
    local ok_v, v = pcall(get)
    return ok_v and v and true or false
  end
  local vndb_on = false
  pcall(function()
    local svc = require("settings_store").get_all().services
    vndb_on = type(svc) == "table" and svc.vndbEnabled == true
  end)
  return {
    igdb = has(web_config.get_twitch_credentials),
    screenscraper = has(web_config.get_screenscraper_credentials),
    vndb = vndb_on,
  }
end

--- What the web tier could answer when a fallback was saved (or now): "igdb=0/1,ss=0/1,vndb=0/1". A source that gains an
--- account or is enabled changes the signature, so the games saved before it are asked again.
function M.answer_signature()
  local c = web_creds()
  return "igdb=" .. (c.igdb and "1" or "0") .. ",ss=" .. (c.screenscraper and "1" or "0") .. ",vndb=" .. (c.vndb and "1" or "0")
end

--- A saved fallback is due when the web tier can answer more than when it was saved, else on the normal 24 h
--- cadence like any other record. A fallback from before the stamp asks once.
function M.fallback_due(appid, rec, now)
  local stamped = type(rec) == "table" and rec.answer_sig
  if stamped ~= M.answer_signature() then return true end
  return fresh().is_stale(appid, "metadata", { status = "ok" }, now)
end

--- The Game Info fields a source may leave empty that another can fill (titles and player flags never mix).
M.GAP_FIELDS = { "description", "developers", "publishers", "release_date", "genres", "franchises" }

--- Whether a record has an empty GAP_FIELDS entry (a store's data without genres, say).
function M.has_gaps(rec)
  for _, k in ipairs(M.GAP_FIELDS) do
    if M.empty_field(rec[k]) then return true end
  end
  return false
end

local function empty(v)
  if v == nil then return true end
  if type(v) == "string" then return v:match("^%s*$") ~= nil end
  if type(v) == "number" then return v <= 0 end
  if type(v) == "table" then return next(v) == nil end
  return false
end

--- `meta` with its empty GAP_FIELDS (and `platforms`) taken from `other()` -> other meta, other source name, asked only
--- when a field is empty. Records where they came from in `filled_from` (field -> source). The record keeps its own
--- `source` and ids; the other source's id is added when the record has none.
M.empty_field = function(v) return empty(v) end
function M.fill_gaps(meta, source, other)
  local missing = {}
  for _, k in ipairs(M.GAP_FIELDS) do
    if empty(meta[k]) then missing[#missing + 1] = k end
  end
  if #missing == 0 or type(other) ~= "function" then return meta end
  local ok, extra, extra_source = pcall(other)
  if not ok or type(extra) ~= "table" then return meta end
  meta.filled_from = type(meta.filled_from) == "table" and meta.filled_from or {}
  for _, k in ipairs(missing) do
    if not empty(extra[k]) then
      meta[k] = extra[k]
      meta.filled_from[k] = extra_source
    end
  end
  if empty(meta.platforms) and not empty(extra.platforms) then meta.platforms = extra.platforms end
  if meta.igdb_id == nil and extra.igdb_id ~= nil then meta.igdb_id = extra.igdb_id end
  if meta.ss_id == nil and extra.ss_id ~= nil then meta.ss_id = extra.ss_id end
  if meta.vndb_id == nil and extra.vndb_id ~= nil then meta.vndb_id = extra.vndb_id end
  if meta.vndb_cover == nil and extra.vndb_cover ~= nil then meta.vndb_cover = extra.vndb_cover end
  if meta.vndb_hero == nil and extra.vndb_hero ~= nil then meta.vndb_hero = extra.vndb_hero end
  if next(meta.filled_from) == nil then meta.filled_from = nil end
  return meta
end

--- Full resolution: local db -> steam appdetails / storeItem -> igdb -> fallback.
--- Returns a Part (table). ctx = { title=, route={bucket=,via=}, owned=?, storeItem=?,
--- allowWeb=?, noNetwork=? }
function M.ensure(appid, ctx)
  ctx = ctx or {}
  local route = ctx.route or {}
  local title = ctx.title or ""

  local local_rec = metadata_db.get(appid)
  if local_rec and local_rec.custom_override then
    return { status = "ok", data = local_rec, source = "custom", checkedAt = now_ms() }
  end

  if route.via == "pending" then
    if local_rec then return { status = "ok", data = local_rec, source = "local_db", checkedAt = now_ms() } end
    return { status = "pending", checkedAt = now_ms() }
  end

  if route.bucket == "steam-store" then
    -- The frontend passes the identity it knows (an "ok" result with no native match is
    -- never persisted, so the disk alone cannot tell "no match" from "not known yet").
    local identity = ctx.identity or resolve_identity.saved(appid)
    local native = identity and identity.data and identity.data.native

    if native then
      if ctx.storeItem ~= nil then
        return { status = "ok", data = ctx.storeItem, source = "steam-store", checkedAt = now_ms() }
      end
      if ctx.noNetwork then
        -- The view's paint (ADR-0060): a match's Game Info is Steam's own store item, never stored; the
        -- refresh that follows brings it (or asks appdetails).
        return { status = "pending", stale = true, checkedAt = now_ms() }
      end
      local data, err = appdetails_fetch(native.appid)
      if data then
        local meta = appdetails.to_metadata(data, appid)
        return { status = "ok", data = meta, source = "steam-appdetails", checkedAt = now_ms() }
      end
      if local_rec then
        return { status = "error", data = local_rec, message = err, checkedAt = now_ms() }
      end
      return { status = "error", message = err, checkedAt = now_ms() }
    end

    -- Not resolved yet (or failed): local only. "ok" (no match) and "unsupported"
    -- (emulator launcher) fall through to the web tier, as the old ADR-0036 fallback did.
    if not identity or identity.status == "pending" or identity.status == "error" then
      if local_rec then return { status = "ok", data = local_rec, source = "local_db", checkedAt = now_ms() } end
      return { status = "pending", checkedAt = now_ms() }
    end
    -- identity ok, no native match: falls through to the igdb/fallback tier below.
  elseif route.bucket ~= "web-scraping" then
    -- route.bucket == "none"
    if local_rec then return { status = "ok", data = local_rec, source = "local_db", checkedAt = now_ms() } end
    return { status = "unsupported", checkedAt = now_ms() }
  end

  -- web-scraping, or steam-store identity ok without a native match:
  -- the local record while it is fresh, else what an extension pushed (Epic, Xbox: the game's own data, ADR-0067; no
  -- network) -> igdb -> screenscraper -> the fallback record.
  -- A linked game (ADR-0087): refreshed from the game the user linked, by its id; never searched by name, never mixed
  -- with another source's search (no store copy, no gap filling), so the answer stays the user's.
  local linked = linked_of(local_rec)
  if linked then
    local allowed = (linked.source == "igdb" and ctx.allowWeb)
      or (linked.source == "screenscraper" and ctx.allowScreenscraper)
      or (linked.source == "vndb" and ctx.allowVndb)
    local due = ctx.force or fresh().is_stale(appid, "metadata", { status = "ok", source = "local_db" }, now_ms())
    if not (due and allowed and not ctx.noNetwork) then
      local stale = (ctx.noNetwork and due and allowed) and true or nil
      return { status = "ok", data = local_rec, source = "local_db", stale = stale, checkedAt = now_ms() }
    end
    local meta, err = fetch_linked(appid, linked, title)
    note("linked " .. linked.source .. " " .. tostring(linked.id) .. " for " .. tostring(appid) .. ": " .. (meta and "ok" or tostring(err)))
    if not meta then
      fresh().touch(appid, "metadata", now_ms(), "error")
      return { status = "ok", data = local_rec, source = "local_db", checkedAt = now_ms() }
    end
    meta.linked, meta.custom_override = linked, false
    metadata_db.set(appid, meta)
    fresh().touch(appid, "metadata", now_ms())
    return { status = "ok", data = meta, source = linked.source, checkedAt = now_ms() }
  end

  local pushed = provided(appid)
  local pushed_meta = provided_meta(pushed)
  local use_store = pushed_meta ~= nil
  local may_fill = use_store and pushed.fill ~= false
  -- A game a store pushed that is also on Steam (a saved match: the user's, or the one the achievements check made) takes
  -- Steam's own page info first; the store's data only fills what Steam leaves empty (the user, 2026-11-19).
  local saved_id = use_store and resolve_identity.saved(appid) or nil
  local steam_native = saved_id and saved_id.data and saved_id.data.native and tonumber(saved_id.data.native.appid) or nil
  local any_web = ctx.allowWeb or ctx.allowScreenscraper or ctx.allowVndb
  local can_fetch = (any_web and not ctx.noNetwork) or use_store
  if local_rec then
    -- Stale (M7a: 24 h, or ctx.force) records are refreshed when a source may be asked. A custom_override
    -- record never reaches here (K15), so a manual edit is never refreshed. A record its store did not write is due
    -- as soon as the copy is known (the store comes first).
    local conflict = M.platform_conflict(appid, local_rec) and not conflict_noted[appid]
    if conflict then
      conflict_noted[appid] = true
      note("record for " .. tostring(appid) .. " is another platform's release (" .. tostring(local_rec.platforms[1])
        .. "): searched again with the game's platform")
      igdb.put_cached_metadata(appid, nil)
    end
    local due = ctx.force or conflict or fresh().is_stale(appid, "metadata", { status = "ok", source = "local_db" }, now_ms())
      or (use_store and local_rec.store_source ~= pushed.source)
      or (steam_native and local_rec.steam_appid ~= steam_native)
      -- A store's record with gaps (no genres) is completed once, and again when an account is added (answer_signature)
      or (may_fill and not ctx.noNetwork and any_web and local_rec.gaps_sig ~= M.answer_signature()
        and M.has_gaps(local_rec))
      -- An empty fallback record is asked again when the web tier can answer more than when it was saved (an
      -- account was added: the signature changed), else on the normal 24 h cadence. Re-asking every 30 min kept a
      -- setup with no accounts re-fetching its whole library on every sync (ADR-0096: a source with no account is
      -- never asked).
      or (is_fallback(local_rec) and any_web
        and M.fallback_due(appid, local_rec, now_ms()))
    if not (due and can_fetch) then
      -- The view's paint (ADR-0060) shows the record now and flags it when a source would refresh it.
      local stale = (ctx.noNetwork and due and any_web) and true or nil
      return { status = "ok", data = local_rec, source = "local_db", stale = stale, checkedAt = now_ms() }
    end
  elseif not can_fetch then
    return { status = "pending", checkedAt = now_ms() }
  end

  -- Why a settled game is fetched again, in the log (a quiet skip needs no line: the sync summary covers it).
  if local_rec and is_fallback(local_rec) and any_web
    and local_rec.answer_sig ~= M.answer_signature() then
    note("answer-sig changed for " .. tostring(appid) .. " (a source gained an account): asking again")
  end
  local info = shortcut_info(appid)
  note(string.format("fetch for %s (%q): bucket=%s via=%s allowWeb=%s allowScreenscraper=%s allowVndb=%s force=%s store=%s",
    tostring(appid), title, tostring(route.bucket), tostring(route.via), tostring(ctx.allowWeb),
    tostring(ctx.allowScreenscraper), tostring(ctx.allowVndb), tostring(ctx.force), tostring(use_store)))
  -- IGDB first when the user has it (a plain ScreenScraper account is the easy one, so it fills
  -- in when IGDB is not configured or finds no match), then the fallback record (M5d).
  local meta, source
  if steam_native and not ctx.noNetwork then
    local data, err = appdetails_fetch(steam_native)
    if data then
      meta, source = appdetails.to_metadata(data, appid), "steam-appdetails"
      meta.steam_appid = steam_native
      meta.store_source = pushed.source -- the store still wrote part of it: not asked again every time
      local pm = pushed_meta
      meta = M.fill_gaps(meta, source, function() return pm, pushed.source end)
    end
    note("steam page info for " .. tostring(appid) .. ": " .. (meta and "used" or tostring(err)))
  end
  if not meta and use_store then
    meta, source = pushed_meta, pushed.source
  end
  if not meta and ctx.allowWeb and not ctx.noNetwork then
    meta = igdb_fetch(appid, title, info)
    if meta then
      source = "igdb"
      meta.platform_searched = type(info) == "table" and info.platform or nil
    end
    note("igdb for " .. tostring(appid) .. ": " .. (meta and ("matched " .. tostring(meta.matched_title) .. " (id " .. tostring(meta.igdb_id) .. ")") or "no match"))
  elseif not meta then
    note("igdb skipped for " .. tostring(appid) .. ": allowWeb=" .. tostring(ctx.allowWeb) .. " noNetwork=" .. tostring(ctx.noNetwork))
  end
  if not meta and ctx.allowScreenscraper and not ctx.noNetwork then
    meta = screenscraper_fetch(appid, title, info)
    if meta then source = "screenscraper" end
    note("screenscraper for " .. tostring(appid) .. ": " .. (meta and ("matched " .. tostring(meta.matched_title) .. " (id " .. tostring(meta.ss_id) .. ")") or "no match"))
  elseif not meta then
    note("screenscraper skipped for " .. tostring(appid) .. ": allowScreenscraper=" .. tostring(ctx.allowScreenscraper) .. " noNetwork=" .. tostring(ctx.noNetwork))
  end
  if not meta and ctx.allowVndb and not ctx.noNetwork then
    local eligible, vn_why = vn_eligible(info, nil)
    if eligible then
      meta = vndb_fetch(appid, title, info)
      if meta then source = "vndb" end
      note("vndb for " .. tostring(appid) .. " (marker=" .. tostring(vn_why) .. "): " .. (meta and ("matched v" .. tostring(meta.vndb_id)) or "no match"))
    else
      note("vndb skipped for " .. tostring(appid) .. ": " .. tostring(vn_why))
    end
  elseif not meta then
    note("vndb skipped for " .. tostring(appid) .. ": allowVndb=" .. tostring(ctx.allowVndb) .. " noNetwork=" .. tostring(ctx.noNetwork))
  end
  if meta then
    meta = M.fill_gaps(meta, source, function()
      -- The other web source, only for the fields this one left empty (ADR-0078): a user with one account still gets
      -- what the other has, and one with both gets the union.
      if ctx.noNetwork then return nil end
      -- A store's data (Xbox has no tags, say): IGDB, else ScreenScraper, else VNDB (only when VN-eligible).
      if use_store and may_fill and source == pushed.source then
        if ctx.allowWeb then
          local m = igdb_fetch(appid, title, info)
          note("igdb gap fill for " .. tostring(appid) .. ": " .. (m and ("matched " .. tostring(m.matched_title)) or "no match"))
          if m then return m, "igdb" end
        end
        if ctx.allowScreenscraper then
          local m = screenscraper_fetch(appid, title, info)
          if m then return m, "screenscraper" end
        end
        if ctx.allowVndb and vn_eligible(info, meta) then
          local m = vndb_fetch(appid, title, info)
          if m then return m, "vndb" end
        end
        return nil
      end
      if source == "igdb" then
        if ctx.allowScreenscraper then
          local m = screenscraper_fetch(appid, title, info)
          if m then return m, "screenscraper" end
        end
        if ctx.allowVndb and vn_eligible(info, meta) then
          local m = vndb_fetch(appid, title, info)
          if m then return m, "vndb" end
        end
      end
      if source == "screenscraper" then
        if ctx.allowWeb then
          local m = igdb_fetch(appid, title, info)
          if m then return m, "igdb" end
        end
        if ctx.allowVndb and vn_eligible(info, meta) then
          local m = vndb_fetch(appid, title, info)
          if m then return m, "vndb" end
        end
      end
      if source == "vndb" then
        if ctx.allowWeb then
          local m = igdb_fetch(appid, title, info)
          if m then return m, "igdb" end
        end
        if ctx.allowScreenscraper then
          local m = screenscraper_fetch(appid, title, info)
          if m then return m, "screenscraper" end
        end
      end
      return nil
    end)
    if use_store and not ctx.noNetwork then meta.gaps_sig = M.answer_signature() end -- asked for this set of accounts: not again until it changes
    metadata_db.set(appid, meta)
    fresh().touch(appid, "metadata", now_ms())
    return { status = "ok", data = meta, source = source, checkedAt = now_ms() }
  end

  if local_rec then
    -- A refresh that found nothing keeps what we have and comes due again after the short error TTL. A fallback
    -- kept this way stamps what was tried, so it settles instead of asking every 30 min (M.fallback_due).
    fresh().touch(appid, "metadata", now_ms(), "error")
    if is_fallback(local_rec) and local_rec.answer_sig ~= M.answer_signature() then
      local_rec.answer_sig = M.answer_signature()
      metadata_db.set(appid, local_rec)
    end
    return { status = "ok", data = local_rec, source = "local_db", checkedAt = now_ms() }
  end

  -- A paused source (429, or 5 failures) is not "no match": do not write the fallback record over the
  -- chance of real data; ask again once it is free.
  local net = require("net")
  if (ctx.allowWeb and net.is_paused("igdb"))
    or (ctx.allowScreenscraper and net.is_paused("screenscraper"))
    or (ctx.allowVndb and net.is_paused("vndb")) then
    note("source paused for " .. tostring(appid) .. ": not saving the fallback, will ask again")
    return { status = "pending", message = "paused", checkedAt = now_ms() }
  end

  note("no source had " .. tostring(appid) .. " (" .. title .. "): saving the empty fallback record")
  local fallback = fallback_record(appid, title)
  fallback.answer_sig = M.answer_signature()
  metadata_db.set(appid, fallback)
  fresh().touch(appid, "metadata", now_ms())
  return { status = "ok", data = fallback, source = "fallback", checkedAt = now_ms() }
end


--- Link a shortcut to an IGDB game by id and take its Game Info. The record keeps the link (`linked`, ADR-0087): a refresh
--- fetches that game by id again, never by title (a refresh by title replaced a link within a day, found 2026-10-19), so
--- the Game Info stays the linked game's and stays current. Revert unlinks it.
--- `preview`: what the id is, for the user to confirm, nothing saved (ADR-0079). Moved from record_rpc's IgdbLink
--- (Library Setup phase 3: a service, so the setup service can use it too).
---@return table { ok, metadata, preview? } | { error }
function M.link_igdb(s_appid, igdb_id, title, preview)
  local meta, err = igdb.fetch_by_id(s_appid, igdb_id, title)
  pcall(function() require("plog").event("metadata", "IgdbLink " .. tostring(s_appid) .. " id " .. tostring(igdb_id) .. (preview and " (preview)" or "") .. ": " .. (meta and "ok" or tostring(err))) end)
  if not meta then
    return { error = err or "could not fetch IGDB metadata" }
  end
  if preview then return { ok = true, preview = true, metadata = meta } end
  meta.linked, meta.custom_override = { source = "igdb", id = tonumber(igdb_id) }, false
  metadata_db.set(s_appid, meta, true)
  require("fresh_policy").touch(s_appid, "metadata", now_ms())
  pcall(function() require("fresh_policy").forget_part(s_appid, "media") end)
  pcall(function() require("choices_store").validate_manual(s_appid, { igdb_id = tonumber(igdb_id) }) end)
  return { ok = true, metadata = meta }
end

--- Link a shortcut to a ScreenScraper game by id and take its Game Info, as link_igdb (refreshed by id, ADR-0087).
function M.link_screenscraper(s_appid, ss_id, title, preview)
  -- `preview`: not kept as the session's media game either (ADR-0079).
  local jeu, err = require("screenscraper_media").jeu_by_id(not preview and s_appid or nil, ss_id)
  pcall(function() require("plog").event("metadata", "ScreenscraperLink " .. tostring(s_appid) .. " id " .. tostring(ss_id) .. (preview and " (preview)" or "") .. ": " .. (jeu and "ok" or tostring(err))) end)
  if not jeu then return { error = err == "no-credentials" and "Add your ScreenScraper account first (Metadata > Add service)." or "Could not read that ScreenScraper game." } end
  local meta = M.screenscraper_to_metadata(jeu, s_appid, title or "")
  if not meta then return { error = "Could not read that ScreenScraper game." } end
  if preview then return { ok = true, preview = true, metadata = meta } end
  meta.linked, meta.custom_override = { source = "screenscraper", id = tonumber(ss_id) }, false
  metadata_db.set(s_appid, meta, true)
  require("fresh_policy").touch(s_appid, "metadata", now_ms())
  pcall(function() require("fresh_policy").forget_part(s_appid, "media") end)
  pcall(function() require("choices_store").validate_manual(s_appid, { ss_id = tonumber(ss_id) }) end)
  return { ok = true, metadata = meta }
end

--- Link multiple shortcuts to IGDB in a single batched query and store their Game Info.
---@param items table { { appid = number, igdb_id = number, raw_title? = string }, ... }
---@return table<number, table> map of appid -> metadata
function M.link_igdb_batch(items)
  if type(items) ~= "table" or #items == 0 then return {} end
  local fetch_fn = M.deps.igdb_batch or igdb.fetch_by_ids
  local metas = fetch_fn(items)
  local now = now_ms()
  local fresh = require("fresh_policy")
  local out = {}
  if type(metas) == "table" then
    for _, it in ipairs(items) do
      local meta = metas[it.appid]
      if meta then
        meta.linked, meta.custom_override = { source = "igdb", id = tonumber(it.igdb_id) }, false
        metadata_db.set(it.appid, meta, true)
        fresh.touch(it.appid, "metadata", now)
        out[it.appid] = meta
      end
    end
  end
  return out
end

--- Link a shortcut to a VNDB visual novel by id and take its Game Info (refreshed by id, ADR-0087).
---@return table { ok, metadata, preview? } | { error }
function M.link_vndb(s_appid, vndb_id, title, preview)
  local num_id = vndb.parse_id(vndb_id)
  if not num_id then return { error = "invalid vndb id" } end
  local meta, err = (M.deps.vndb_by_id or vndb.fetch_by_id)(s_appid, num_id, title)
  pcall(function() require("plog").event("metadata", "VndbLink " .. tostring(s_appid) .. " id v" .. tostring(num_id) .. (preview and " (preview)" or "") .. ": " .. (meta and "ok" or tostring(err))) end)
  if not meta then
    return { error = err or "could not fetch VNDB metadata" }
  end
  if preview then return { ok = true, preview = true, metadata = meta } end
  meta.linked, meta.custom_override = { source = "vndb", id = num_id }, false
  metadata_db.set(s_appid, meta, true)
  require("fresh_policy").touch(s_appid, "metadata", now_ms())
  pcall(function() require("fresh_policy").forget_part(s_appid, "media") end)
  pcall(function() require("fresh_policy").forget_part(s_appid, "artwork") end)
  pcall(function() require("choices_store").validate_manual(s_appid, { vndb_id = num_id }) end)
  return { ok = true, metadata = meta }
end

--- Link multiple shortcuts to VNDB in batched queries and store their Game Info.
---@param items table { { appid = number, vndb_id = number, raw_title? = string }, ... }
---@return table<number, table> map of appid -> metadata
function M.link_vndb_batch(items)
  if type(items) ~= "table" or #items == 0 then return {} end
  local fetch_fn = M.deps.vndb_batch or vndb.fetch_by_ids
  local metas = fetch_fn(items)
  local now = now_ms()
  local fresh = require("fresh_policy")
  local out = {}
  if type(metas) == "table" then
    for _, it in ipairs(items) do
      local meta = metas[it.appid]
      local num_id = vndb.parse_id(it.vndb_id)
      if meta and num_id then
        meta.linked, meta.custom_override = { source = "vndb", id = num_id }, false
        metadata_db.set(it.appid, meta, true)
        fresh.touch(it.appid, "metadata", now)
        out[it.appid] = meta
      end
    end
  end
  return out
end

return M
