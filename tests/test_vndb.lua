package.path = "./backend/?.lua;" .. package.path

local function stub_json()
  local ok, mod = pcall(require, "json")
  if ok then return mod end
  error("json module is required to run test_vndb.lua")
end

-- Stub Millennium/backend runtime modules when running standalone
package.preload["net"] = function()
  return {
    post = function() return nil, "stubbed" end,
    get = function() return nil, "stubbed" end,
    is_paused = function() return false end,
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
package.preload["platforms"] = function()
  return {
    BY_ID = {
      ps3 = { id = "ps3", name = "PlayStation 3", tags = { "ps3", "playstation 3" } },
      win = { id = "pc", name = "PC", tags = { "windows" } },
    },
  }
end

local json = stub_json()
local vndb = require("web_vndb")

-- 1. parse_id
assert(vndb.parse_id(2002) == 2002)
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

-- 3. parse_released
assert(vndb.parse_released("TBA") == 0)
assert(vndb.parse_released("1970-01-01") == 0)
assert(vndb.parse_released("2009-10-15") > 0)
assert(vndb.parse_released("1969-12-31") == -86400)

-- 4. is_safe_image
assert(vndb.is_safe_image({ url = "https://t.vndb.org/cv/68/93368.jpg", sexual = 0.47, violence = 0 }) == true)
assert(vndb.is_safe_image({ url = "https://t.vndb.org/cv/00/1.jpg", sexual = 1.5, violence = 0 }) == false)
assert(vndb.is_safe_image({ url = "https://t.vndb.org/cv/00/2.jpg", sexual = 0, violence = 1.8 }) == false)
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

local picked = vndb.pick_best_candidate({ sya }, "Hollow Knight")
assert(picked == nil, "non-VN title must not match")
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

-- 7. Stubbed network calls: fetch_by_id, fetch_by_ids, fetch_media
vndb._post = function(_, body)
  local req = json.decode(body)
  if req.filters[1] == "id" and req.filters[3] == "v2002" then
    return {
      status = 200,
      body = json.encode({
        results = {
          {
            id = "v2002",
            title = "STEINS;GATE",
            released = "2009-10-15",
            platforms = { "win" },
            image = { url = "https://t.vndb.org/cv/19/77819.jpg", sexual = 0, violence = 0, dims = { 786, 1125 } },
            screenshots = {
              { url = "https://t.vndb.org/sf/31/251231.jpg", thumbnail = "https://t.vndb.org/sf.t/31/251231.jpg", sexual = 0, violence = 0, dims = { 1920, 1080 } },
              { url = "https://t.vndb.org/sf/31/lewd.jpg", sexual = 1.6, violence = 0, dims = { 1920, 1080 } },
            },
          },
        },
      }),
    }
  end
  return { status = 200, body = json.encode({ results = {} }) }
end

local fetched = vndb.fetch_by_id(3000000001, "v2002")
assert(fetched and fetched.vndb_id == 2002)
local batch = vndb.fetch_by_ids({ { appid = 3000000001, vndb_id = 2002 } })
assert(batch[3000000001] and batch[3000000001].vndb_id == 2002)
local media = vndb.fetch_media(2002)
assert(media and #media == 2)
assert(media[1].kind == "screenshot" and media[1].source == "vndb")
assert(media[2].kind == "artwork" and media[2].source == "vndb")

print("test_vndb.lua: all assertions passed")
