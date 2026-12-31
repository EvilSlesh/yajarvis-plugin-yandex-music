-- Run from the plugin directory with lua tests/dont_recommend.lua (Lua 5.4).
-- Substitute only the audio and network boundaries, never contact a service.
local f = assert(io.open("main.lua", "r"))
local code = f:read("*a")
f:close()
local start = assert(code:find("\nreturn {\n  init = init,", 1, true))
local test = [=[
local store = {}
local calls = {}
local clock = 0

jarvis = {
  now = function() return clock end,
  log = function() end,
  status = function() end,
  json = {
    decode = function(s) if s == "[]" then return {} end return {} end,
    encode = function() return "{}" end,
  },
  urlencode = tostring,
  norm = function(s) return tostring(s or ""):lower():gsub("%s+", " "):match("^%s*(.-)%s*$") end,
  md5 = function(s) return "deadbeef" end,
  random = function(a, b) return a end,
  store = {
    get = function(k) return store[k] end,
    set = function(k, v) store[k] = v end,
  },
  audio = {
    play = function(url, opts) return { generation = 1 } end,
    stop = function() end,
    state = function() return { generation = 1, playing = true, pos = 12, dur = 180 } end,
  },
  timers = { every = function() end, after = function() end },
}

state.accounts = {{ id = "a", token = "fixture", uid = 42, verified = true, label = "Test", aliases = {}, voiceprint_id = "" }}
state.default_account_id = "a"
state.playback_account_id = "a"

resolve_stream_url = function() return "https://example.invalid/stream.mp3" end
api_request = function(method, path, body)
  calls[#calls + 1] = { method = method, path = path, body = body }
  if path:match("^/search%?type=artist") then
    if path:find("Несуществующий", 1, true) then
      return { artists = { results = { { id = 888, name = "Другой Артист" } } } }
    end
    return { artists = { results = { { id = 777, name = "Тестовый Артист" } } } }
  end
  if path:match("^/tracks/[^/]+/similar") then
    return {
      similarTracks = {
        { id = 201, title = "Blocked Sim", artists = { { id = 500, name = "Bad Band" } } },
        { id = 202, title = "Good Sim", artists = { { id = 600, name = "Good Band" } } },
      }
    }
  end
  if path:match("^/rotor/session/.+/tracks") then
    return {
      batchId = "b2",
      sequence = {
        { id = 301, title = "Blocked Wave", artists = { { id = 500, name = "Bad Band" } } },
        { id = 302, title = "Good Wave", artists = { { id = 601, name = "Nice Band" } } },
      }
    }
  end
  return { result = "ok" }
end

local parsed = parse_track({
  id = 100,
  title = "First Song",
  artists = { { id = 500, name = "Bad Band" }, { id = 501, name = "Other" } },
  durationMs = 180000,
})
assert(parsed.Author == "Bad Band, Other")
assert(#parsed.Artists == 2 and parsed.Artists[1].ID == "500" and parsed.Artists[1].Name == "Bad Band")

local t2 = parse_track({ id = 101, title = "Same Band Song", artists = { { id = 500, name = "Bad Band" } } })
local t3 = parse_track({ id = 102, title = "Clean Song", artists = { { id = 600, name = "Good Band" } } })
state.wave_mode = true
state.wave_session = "s1"
state.wave_batch_id = "b1"
state.phase = "playing"
state.is_repeat = true
state.track = parsed
state.related = { t2, t3 }

local res = music({ op = "dont_recommend", args = { kind = "artist", id = "100", skip = true } })
assert(res.value.kind == "artist")
assert(not state.is_repeat, "excluded song must not be repeated")
assert(state.track.ID == "102", "expected skip past blocked artist to track 102, got " .. tostring(state.track.ID))
assert(#state.related == 0, "expected blocked track 101 purged from related")

local saw_artist_add = false
for _, c in ipairs(calls) do
  if c.method == "POST" and c.path == "/users/42/dislikes/artists/add-multiple" and c.body == "artist-ids=500,501" then
    saw_artist_add = true
  end
end
assert(saw_artist_add, "expected official artist dislike API call")

-- fill_wave must filter out blocked artist
state.wave_fill_at = 0
fill_wave()
assert(#state.related == 1 and state.related[1].ID == "302")

-- fill_similar must filter out blocked artist
state.wave_mode = false
state.radio = true
state.playlist = false
state.repeat_all = false
state.similar_requests = 0
state.similar_seen = {}
state.wave_fill_at = 0
fill_similar()
for _, tr in ipairs(state.related) do
  assert(tr.ID ~= "201", "blocked similar track leaked")
end

-- track dont_recommend + allow_recommend
local tr_res = music({ op = "dont_recommend", args = { kind = "track", id = "102", title = "Clean Song", skip = false } })
assert(tr_res.value.kind == "track" and tr_res.value.id == "102")
local saw_track_add = false
for _, c in ipairs(calls) do
  if c.method == "POST" and c.path == "/users/42/dislikes/tracks/add-multiple" and c.body == "track-ids=102" then
    saw_track_add = true
  end
end
assert(saw_track_add, "expected official track dislike API call")
assert(is_blocked_track(t3))

music({ op = "allow_recommend", args = { kind = "track", id = "102" } })
assert(not is_blocked_track(t3))
local saw_track_remove = false
for _, c in ipairs(calls) do
  if c.method == "POST" and c.path == "/users/42/dislikes/tracks/remove" and c.body == "track-ids=102" then
    saw_track_remove = true
  end
end
assert(saw_track_remove, "expected official track dislike remove API call")

-- named artist lookup + allow_recommend
local named = music({ op = "dont_recommend", args = { kind = "artist", name = "Тестовый Артист", skip = false } })
assert(named.value.artists[1].ID == "777")
music({ op = "allow_recommend", args = { kind = "artist", id = "777", name = "Тестовый Артист" } })
local saw_artist_remove = false
for _, c in ipairs(calls) do
  if c.method == "POST" and c.path == "/users/42/dislikes/artists/remove" and c.body == "artist-ids=777" then
    saw_artist_remove = true
  end
end
assert(saw_artist_remove, "expected official artist dislike remove API call")

-- non-exact search match must return nil (never ban an unrelated artist)
assert(api_search_artist("Несуществующий") == nil, "expected nil for non-exact artist match")

-- A same-name artist with a different provider id is not the excluded artist.
assert(not is_blocked_track(parse_track({id=88, title="New", artists={{id=800, name="Bad Band"}}})))
local function change(op, args)
  return music({op=op, args=args})
end
local before = #calls
assert(not pcall(change, "dont_recommend", {kind="artist", id="999", account="a"}))
assert(not pcall(change, "dont_recommend", {kind="artist", id="102", account="b"}))
assert(not pcall(change, "allow_recommend", {kind="artist", id="888", name="Bad Band"}))
assert(not pcall(change, "allow_recommend", {kind="artist", id="500", account="b"}))
assert(#calls == before, "stale requests must not touch the account")
assert(not pcall(change, "dont_recommend", {kind="artist", name="Несуществующий"}))

local saved_request = api_request
api_request = function(_, path)
  if path:find("/remove", 1, true) then error("offline") end
  if path:find("/search", 1, true) then
    return {artists={results={{id=123,name="Band"},{id=124,name="Band"}}}}
  end
  error("unexpected call")
end
assert(not pcall(change, "allow_recommend", {kind="artist", id="500"}))
assert(not pcall(change, "dont_recommend", {kind="artist", name="Band"}))
load_blocked()
assert(is_blocked_track(t2), "failed undo must preserve the exclusion")
api_request = saved_request

local acc_a = state.accounts[1]
local acc_b = {id="b",token="fixture",uid=99,verified=true,label="B",aliases={}}
state.accounts[2] = acc_b
activate_playback_account(acc_b)
assert(not is_blocked_track(t2))
assert(#build_snapshot().blocked.artists == 0)
change("dont_recommend", {kind="track", name="Local test", account="b"})
assert(#state.blocked.tracks == 1)
change("allow_recommend", {kind="track", name="Local test", account="b"})
assert(store[blocked_store_key()] == nil)
local saved_set = jarvis.store.set
jarvis.store.set = function() error("full") end
assert(not pcall(change, "dont_recommend", {kind="track", name="Local test", account="b"}))
assert(#state.blocked.tracks == 0, "failed storage write must not leave a phantom exclusion")
jarvis.store.set = saved_set
activate_playback_account(acc_a)
assert(is_blocked_track(t2))
assert(#build_snapshot().blocked.artists == 2)

-- Removing one of two tracks with the same title must not touch the other.
add_blocked_track("700", "Same", "A")
add_blocked_track("701", "Same", "B")
assert(not pcall(change, "allow_recommend", {kind="track", name="Same"}))
change("allow_recommend", {kind="track", id="700", name="Same"})
assert(not is_blocked_track({ID="700",Title="Same"}))
assert(is_blocked_track({ID="701",Title="Same"}))
change("allow_recommend", {kind="track", name="Same"})
assert(not is_blocked_track({ID="701",Title="Same"}))

-- No blocked fallback when every wave candidate is excluded, even on a long list.
local wave = {}
for i=1,25 do wave[i] = t2 end
api_wave_start = function() return "one",wave end
api_wave_tracks = function() return "two",wave end
assert(not pcall(start_wave))
state.wave_mode, state.playlist, state.is_repeat = true, false, false
state.track, state.related, state.queue = t3, wave, {}
assert(advance_next(false) == nil)
assert(not is_playing())
-- Explicit playback is still permitted.
assert(start_track(t2,0).ID=="101")
print("Yandex Music dont_recommend tests passed")
]=]
assert(load(code:sub(1, start) .. test, "@main.lua"))()
