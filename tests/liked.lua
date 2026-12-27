-- Run from the plugin directory with lua tests/liked.lua (Lua 5.4).
-- «Мне нравится» на тысячи треков: ядро прерывает вызов плагина через 20 секунд
-- (и через 2 секунды собственной работы), поэтому список грузится частями.
local f = assert(io.open("main.lua", "r"))
local code = f:read("*a")
f:close()
local start = assert(code:find("\nreturn {\n  init = init,", 1, true))
local test = [=[
local clock, cpu, timers, total, fail_at = 0, 0, {}, 2201, 0
local requests = 0
jarvis = {
  now = function() return clock end,
  log = function() end,
  random = function(a) return a end,
  json = {decode = function() return {} end, encode = function() return "" end, array = function(l) return l end},
  urlencode = tostring,
  norm = tostring,
  audio = {play = function() return {} end, stop = function() end},
  timers = {after = function(_, fn) timers[#timers+1] = fn end},
}
local LIMIT = "Lua: вызов прерван или превышено время выполнения"
-- Один вход в плагин: свой запас времени, как в ядре.
local function enter(fn, ...)
  local from = clock
  cpu = 0
  local r = table.pack(pcall(fn, ...))
  if clock - from > 20000 or cpu > 2000 then error(LIMIT, 0) end
  if not r[1] then error(r[2], 0) end
  return table.unpack(r, 2, r.n)
end
local function run_timers(max)
  local n = 0
  while #timers > 0 and n < (max or 1000) do enter(table.remove(timers, 1)); n = n + 1 end
  return n
end
resolve_stream_url = function() return "fixture" end
api_wave_feedback = function() end
account_status = function() return {uid = 1} end
resolve_playback_account = function() return nil end
activate_playback_account = function() end
api_liked_ids = function()
  local ids = {}
  for i = 1, total do ids[i] = tostring(i) end
  return ids
end
api_request = function(_, path, form)
  assert(path == "/tracks", path)
  requests = requests + 1
  clock, cpu = clock + 900, cpu + 120
  if requests == fail_at then error("сеть моргнула") end
  local out = {}
  for id in form:gsub("track%-ids=", ""):gmatch("%d+") do
    out[#out+1] = {id = id, title = "Track " .. id, artists = {{name = "Band"}}}
  end
  return out
end
local function call(op, args) return enter(music, {op=op, args=args or {}}).value end
local function reset(n)
  timers, total, requests, fail_at = {}, n, 0, 0
  state.liked_cache = nil
  begin_batch({{ID="x", Title="x"}}, false, "", false)
end
local function in_order(list, n)
  assert(#list == n, "треков " .. #list .. " вместо " .. n)
  for i, t in ipairs(list) do assert(t.ID == tostring(i), i .. ": " .. t.ID) end
end

-- маленький список приходит сразу целиком
reset(63)
local r = call("playlist_items", {id="liked"})
in_order(r.tracks, 63)
assert(not r.partial and #timers == 0)

-- 2201 трек: первый ответ вовремя, это начало списка, остальное догружается само
reset(2201)
r = call("playlist_items", {id="liked"})
assert(r.partial and r.total == 2201 and #r.tracks >= 100 and #r.tracks < 2201)
in_order(r.tracks, #r.tracks)
-- «Обновить» посреди загрузки не начинает её заново
run_timers(2)
local before = requests
call("playlist_items", {id="liked", refresh=true})
assert(requests == before)
run_timers()
r = call("playlist_items", {id="liked"})
in_order(r.tracks, 2201)
assert(not r.partial and requests == 23)

-- включили с трека 63, не дожидаясь списка: в очередь попадут все остальные
reset(2201)
call("play_liked", {index=62})
assert(state.track.ID == "63")
run_timers()
assert(#state.played == 62 and #state.queue == 2201 - 63)
for i, t in ipairs(state.queue) do assert(t.ID == tostring(63 + i)) end

-- вперемешку тоже все и без повторов
reset(2201)
call("play_liked", {shuffle=true})
run_timers()
local seen = {[state.track.ID]=true}
for _, t in ipairs(state.queue) do assert(not seen[t.ID], t.ID); seen[t.ID] = true end
assert(#state.queue == 2200)

-- включили другое, пока список догружался: чужие треки в очередь не лезут
reset(2201)
call("play_liked")
run_timers(3)
begin_batch({{ID="a", Title="a"}, {ID="b", Title="b"}}, false, "", true)
run_timers()
assert(#state.queue == 1 and state.queue[1].ID == "b")

-- лайк посреди загрузки не обрывает очередь
reset(2201)
call("play_liked")
run_timers(3)
state.liked_cache = nil
run_timers()
assert(#state.queue == 2200, #state.queue)

-- сеть моргнула на одной части: она запрашивается ещё раз, дыры в списке нет
reset(2201)
fail_at = 9
call("playlist_items", {id="liked"})
run_timers()
in_order(call("playlist_items", {id="liked"}).tracks, 2201)

-- сменили аккаунт: загрузка чужого списка прекращается
reset(2201)
call("play_liked")
reset_account_caches()
before = requests
run_timers()
assert(requests == before and #state.queue == 0)
]=]
assert(load(code:sub(1, start) .. test, "=main.lua"))()
print("Yandex Music liked tests passed")
