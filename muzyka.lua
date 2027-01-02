-- CRAFTIFY: odtwarzacz muzyki z YouTube dla CC: Tweaked (Minecraft 1.21.1)
-- Potrzebne: Advanced Computer, Advanced Monitor (najlepiej 5x3 lub wiekszy), 1+ Speaker, wlaczone HTTP.
-- Wpisz tytul albo link w komputerze, steruj dotykiem na monitorze. Pomoc: /help
-- Bezprzewodowe glosniki: drugi komputer + Speaker + Wireless/Ender Modem i "muzyka glosnik"

local ARGS = { ... }
local VERSION = 9

local dfpwm = require("cc.audio.dfpwm")

---------------------------------------------------------------- USTAWIENIA
local SERVERS = {
  "wss://youcube.onrender.com",      -- darmowy serwer, po przerwie budzi sie do minuty
  "wss://youcube.knijn.one",
  "wss://us-ky.youcube.knijn.one",
  "wss://youcube.madefor.cc/",
}
local IPOD = "https://ipod-2to6magyna-uc.a.run.app/?v=2.1"   -- serwer z github.com/terreng/computercraft-streaming-music
local HOME = "https://raw.githubusercontent.com/vn0j/ver/main/muzyka.lua"
local SAVE = "craftify.json"
local SESSION = "craftify_kolejka.json"
local CHUNK = 4096                   -- bajty w paczce (serwer YouCube)
local RATE = 48000
local CHUNK_T = CHUNK * 8 / RATE     -- sekundy w paczce
local AHEAD, BEHIND = 900, 300       -- ile paczek trzymac w pamieci
local BANDS, SLICES = 8, 8
local LEAD = 1                       -- sekundy na przygotowanie bezprzewodowych glosnikow przed startem
local CHANNEL = 4207                 -- kanal bezprzewodowych glosnikow

local THEMES = {
  { "Zielony", 0x1DB954 }, { "Rozowy", 0xFF4F9A }, { "Niebieski", 0x2E9BFF },
  { "Pomarancz", 0xFF8A1F }, { "Fiolet", 0xA56BFF },
}
local VIS = { "Slupki", "Lustro", "Fala", "Wylaczony" }
local LOOPS = { "off", "all", "one" }
local SLEEPS = { 0, 15, 30, 60 }

---------------------------------------------------------------- STAN
local cfg = { volume = 1, loop = "off", shuffle = false, theme = 1, vis = 1, autoplay = true, liked = {}, history = {}, lists = {} }
local S = {
  cur = nil, queue = {}, back = {}, paused = false, muted = false, pos = 0, gen = 0,
  plan = {}, endT = 0, buffering = false, tab = "queue", scroll = 0, net = "Laczenie...", toast = nil, toastT = 0,
  sleepAt = nil, sleepI = 1, speakers = 0, running = true,
}
local function now() return os.epoch("utc") / 1000 end
local function wake() os.queueEvent("craftify_wake") end
local function clamp(v, a, b) return math.max(a, math.min(b, v)) end
local function toast(s) S.toast, S.toastT = s, now() + 4 end

-- JSON z UTF-8 (rosyjskie i polskie litery w tytulach)
local function json(x)
  local ok, s = pcall(textutils.serializeJSON, x, { unicode_strings = true })
  return ok and s or textutils.serializeJSON(x)
end
local function utf(s)            -- znaki z klawiatury CC -> UTF-8
  if not s or utf8.len(s) then return s end
  return (s:gsub("[\128-\255]", function(c) return utf8.char(c:byte()) end))
end
local function save()
  pcall(function()
    local f = fs.open(SAVE, "w")
    if f then f.write(json(cfg)) f.close() end
  end)
end
local function load_()
  pcall(function()
    if not fs.exists(SAVE) then return end
    local f = fs.open(SAVE, "r")
    local d = textutils.unserializeJSON(f.readAll())
    f.close()
    if type(d) ~= "table" then return end
    for k, v in pairs(cfg) do if type(d[k]) == type(v) then cfg[k] = d[k] end end
  end)
  cfg.volume = clamp(cfg.volume, 0, 3)
  if not THEMES[cfg.theme] then cfg.theme = 1 end
  if not VIS[cfg.vis] then cfg.vis = 1 end
end

---------------------------------------------------------------- TEKST
local PL = {
  [0x104]="A",[0x105]="a",[0x106]="C",[0x107]="c",[0x118]="E",[0x119]="e",[0x141]="L",[0x142]="l",
  [0x143]="N",[0x144]="n",[0x15A]="S",[0x15B]="s",[0x179]="Z",[0x17A]="z",[0x17B]="Z",[0x17C]="z",
  [0x160]="S",[0x161]="s",[0x17D]="Z",[0x17E]="z",[0x10C]="C",[0x10D]="c",[0x2013]="-",[0x2014]="-",
  [0x2018]="'",[0x2019]="'",[0x201C]='"',[0x201D]='"',[0x201E]='"',[0x2026]="...",[0x2022]="\7",
}
-- rosyjskie litery -> lacinskie (czcionka CC nie ma cyrylicy)
do
  local low = { "a","b","v","g","d","e","zh","z","i","j","k","l","m","n","o","p","r","s","t","u","f","h","c","ch","sh","sch","","y","","e","yu","ya" }
  for i, v in ipairs(low) do PL[0x42F + i], PL[0x40F + i] = v, v:sub(1, 1):upper() .. v:sub(2) end
  PL[0x451], PL[0x401], PL[0x456], PL[0x406], PL[0x457], PL[0x407], PL[0x454], PL[0x404] = "e", "E", "i", "I", "yi", "Yi", "ye", "Ye"
end
-- UTF-8 -> znaki, ktore umie monitor
local function clean(s)
  s = tostring(s or "")
  local out, i = {}, 1
  while i <= #s do
    local b = s:byte(i)
    local n = b >= 0xF0 and b < 0xF8 and 3 or b >= 0xE0 and b < 0xF0 and 2 or b >= 0xC2 and b < 0xE0 and 1 or 0
    local cp = n == 3 and b % 8 or n == 2 and b % 16 or n == 1 and b % 32 or b
    local good = n > 0
    for k = 1, n do
      local c = s:byte(i + k)
      if not c or c < 128 or c > 191 then good = false break end
      cp = cp * 64 + c % 64
    end
    if good then
      out[#out + 1] = PL[cp] or (cp >= 160 and cp < 256 and string.char(cp)) or ""
      i = i + n + 1
    else
      out[#out + 1] = b >= 32 and string.char(b) or " "
      i = i + 1
    end
  end
  return (table.concat(out):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end
local function fit(s, w)
  if w <= 0 then return "" end
  if #s <= w then return s end
  if w <= 2 then return s:sub(1, w) end
  return s:sub(1, w - 2) .. ".."
end
local function clock(t)
  t = math.max(0, math.floor(t or 0))
  if t >= 3600 then return ("%d:%02d:%02d"):format(t / 3600, t / 60 % 60, t % 60) end
  return ("%d:%02d"):format(math.floor(t / 60), t % 60)
end
local function names(t)
  local full = clean(t.title or t.q or "?")
  local a, b = full:match("^(.-)%s+%-%s+(.+)$")
  if a and #a > 0 then return b, a end
  return full, t.id and "YouTube" or ""
end

---------------------------------------------------------------- KOLEJKA
local function newTrack(q, title, id)
  return { q = q, title = title and clean(title) or nil, vid = id, chunks = {}, lo = -1, need = 0, fails = 0, bands = {} }
end
local function fresh(t) return newTrack(t.q, t.title, t.vid) end
local function linkOf(t) return t.vid and ("https://www.youtube.com/watch?v=" .. t.vid) or t.q end

local speakers = {}
local function findSpeakers()
  local ok, list = pcall(function() return { peripheral.find("speaker") } end)
  speakers = ok and list or {}
  S.speakers = #speakers
end
-- bezprzewodowe glosniki: kazdy to osobny komputer z programem "muzyka glosnik"
local modems, remote = {}, {}
local function findModems()
  local ok, list = pcall(function() return { peripheral.find("modem", function(_, m) return m.isWireless() end) } end)
  modems = ok and list or {}
  for _, m in ipairs(modems) do pcall(m.open, CHANNEL) end
end
local function remotes()
  local n = 0
  for id, t in pairs(remote) do if now() - t > 12 then remote[id] = nil else n = n + 1 end end
  return n
end
local function send(msg)
  msg.craftify, msg.v = true, VERSION
  for _, m in ipairs(modems) do pcall(m.transmit, CHANNEL, CHANNEL, msg) end
end
local function silence()
  for _, s in ipairs(speakers) do pcall(s.stop) end
  send({ kind = "stop" })
end

local function curPos()
  if S.paused or not S.cur then return S.pos end
  local n, p = now(), S.pos
  for _, e in ipairs(S.plan) do
    if n >= e.start then p = e.pos + math.min(n - e.start, e.len) end
  end
  return p
end
local function cut(pos)         -- wszystko, co przerywa dzwiek, idzie tedy
  S.pos, S.plan, S.endT = pos or 0, {}, 0
  S.gen = S.gen + 1
  silence() wake()
end
local function remember(t)
  if not t.vid then return end
  for i = #cfg.history, 1, -1 do if cfg.history[i].id == t.vid then table.remove(cfg.history, i) end end
  table.insert(cfg.history, 1, { id = t.vid, title = utf(t.title) })
  while #cfg.history > 50 do table.remove(cfg.history) end
  save()
end
local function start(t) S.cur, S.paused = t, false cut(0) end

local function fillQueue()
  if #S.queue > 0 or not cfg.autoplay or #cfg.liked == 0 then return end
  local l = cfg.liked[math.random(#cfg.liked)]
  S.queue[1] = newTrack("https://www.youtube.com/watch?v=" .. l.id, l.title, l.id)
end
local function nextTrack(auto)
  local old = S.cur
  if old then
    if auto and cfg.loop == "one" and not old.err then return start(old) end
    if not old.err then
      S.back[#S.back + 1] = fresh(old)
      if #S.back > 30 then table.remove(S.back, 1) end
      if cfg.loop == "all" then S.queue[#S.queue + 1] = fresh(old) end
    end
    fillQueue()
  end
  local t = table.remove(S.queue, 1)
  S.cur = nil
  if t then start(t) else S.paused = false cut(0) end
end
local function prevTrack()
  if S.cur and (curPos() > 4 or #S.back == 0) then return start(S.cur) end
  local t = table.remove(S.back)
  if not t then return end
  if S.cur then table.insert(S.queue, 1, fresh(S.cur)) end
  start(t)
end
local function add(q, title, id, first)
  local t = newTrack(q, title, id)
  if not S.cur then start(t) return end
  if first then table.insert(S.queue, 1, t)
  elseif cfg.shuffle and #S.queue > 0 then table.insert(S.queue, math.random(#S.queue + 1), t)
  else S.queue[#S.queue + 1] = t end
  toast("Dodano: " .. (title and clean(title) or q))
  wake()
end
local function togglePause()
  if not S.cur then
    if #S.queue == 0 then fillQueue() end
    if #S.queue > 0 then nextTrack() else toast("Wpisz tytul w komputerze") end
    return
  end
  if S.paused then S.paused = false wake()
  else local p = curPos() S.paused = true cut(p) end
end
local function seek(p)
  if S.cur and S.cur.id then cut(clamp(p, 0, math.max(0, (S.cur.total or 1e6) * CHUNK_T - 1))) end
end
local function setShuffle()
  cfg.shuffle = not cfg.shuffle
  if cfg.shuffle then
    for i = #S.queue, 2, -1 do local j = math.random(i) S.queue[i], S.queue[j] = S.queue[j], S.queue[i] end
    wake()
  end
  save()
end
local function setLoop()
  for i, v in ipairs(LOOPS) do if v == cfg.loop then cfg.loop = LOOPS[i % 3 + 1] break end end
  save()
end
local function setVolume(v) cfg.volume = clamp(math.floor(v * 20 + .5) / 20, 0, 3) S.muted = false save() send({ kind = "volume", volume = cfg.volume }) end
local function setMute()
  S.muted = not S.muted
  if S.cur and not S.paused then cut(curPos()) end      -- od razu, bez czekania na bufor
end
local function likedAt(id) for i, l in ipairs(cfg.liked) do if l.id == id then return i end end end
local function like(t)
  if not t or not t.vid then return end
  local i = likedAt(t.vid)
  if i then table.remove(cfg.liked, i) toast("Usunieto z polubionych")
  else table.insert(cfg.liked, 1, { id = t.vid, title = utf(t.title) }) toast("Dodano do polubionych") end
  save()
end
local function setSleep()
  S.sleepI = S.sleepI % #SLEEPS + 1
  S.sleepAt = SLEEPS[S.sleepI] > 0 and now() + SLEEPS[S.sleepI] * 60 or nil
end

-- kolejka przezywa wylaczenie programu i restart serwera
local lastSession
local function saveSession()
  pcall(function()
    local d = { pos = math.floor(curPos()), paused = S.paused, playing = S.cur ~= nil, remotes = remotes(), items = {} }
    local function one(t) if t and not t.err then d.items[#d.items + 1] = { q = utf(t.q), title = utf(t.title), id = t.vid } end end
    one(S.cur)
    for _, t in ipairs(S.queue) do one(t) end
    local text = json(d)
    if text == lastSession then return end
    local f = fs.open(SESSION .. ".tmp", "w")       -- najpierw obok, zeby awaria nie zepsula pliku
    f.write(text)
    f.close()
    if fs.exists(SESSION) then fs.delete(SESSION) end
    fs.move(SESSION .. ".tmp", SESSION)
    lastSession = text
  end)
end
local function loadSession()
  for _, name in ipairs({ SESSION, SESSION .. ".tmp" }) do
    local ok, d = pcall(function()
      local f = fs.open(name, "r")
      local text = f.readAll()
      f.close()
      return textutils.unserializeJSON(text)
    end)
    if ok and type(d) == "table" and type(d.items) == "table" then
      for _, e in ipairs(d.items) do
        if type(e) == "table" and type(e.q) == "string" then S.queue[#S.queue + 1] = newTrack(e.q, e.title, e.id) end
      end
      if d.playing and #S.queue > 0 then
        S.cur = table.remove(S.queue, 1)
        S.pos, S.paused = math.max(0, tonumber(d.pos) or 0), d.paused == true
        S.cur.need = math.floor(S.pos / CHUNK_T)
      end
      S.waitFor, S.waitTill = tonumber(d.remotes) or 0, now() + 12     -- poczekaj, az glosniki tez wstana
      if S.cur or #S.queue > 0 then toast("Wczytano kolejke") end
      return
    end
  end
end
local function sessionThread() while true do sleep(5) saveSession() end end

---------------------------------------------------------------- SIEC (YouCube)
local ws
local function closeWs() if ws then pcall(ws.close) end ws = nil end
local lastServer = 1
local function connect()
  if ws then return true end
  for k = 0, #SERVERS - 1 do
    local i = (lastServer - 1 + k) % #SERVERS + 1
    S.net = "Laczenie z serwerem " .. i .. "/" .. #SERVERS
    local ok, h = pcall(http.websocket, { url = SERVERS[i], timeout = 60 })
    if ok and h then ws, lastServer = h, i S.net = "Polaczono" return true end
  end
  S.net = "Brak polaczenia, probuje dalej"
  return false
end

local B64 = {}
do
  local abc = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  for i = 1, 64 do B64[abc:byte(i)] = i - 1 end
end
local function unb64(s)
  local out, n, char, floor = {}, 0, string.char, math.floor
  for i = 1, #s - 3, 4 do
    local a, b, c, d = s:byte(i, i + 3)
    local v = (B64[a] or 0) * 262144 + (B64[b] or 0) * 4096 + (B64[c] or 0) * 64 + (B64[d] or 0)
    n = n + 1
    if c == 61 then out[n] = char(floor(v / 65536))
    elseif d == 61 then out[n] = char(floor(v / 65536), floor(v / 256) % 256)
    else out[n] = char(floor(v / 65536), floor(v / 256) % 256, v % 256) end
  end
  return table.concat(out)
end

local function httpGet(url, bin, limit)
  local ok, r = pcall(http.get, { url = url, binary = bin, timeout = limit or 15, headers = url:find("youtube%.com") and { Cookie = "SOCS=CAI" } or nil })
  if not ok or not r then return nil end
  local good, d = pcall(r.readAll)
  pcall(r.close)
  return good and d or nil
end
local function encode(s) return textutils.urlEncode(s) end


local function unjson(x) local ok, v = pcall(textutils.unserializeJSON, x or "") return ok and v or nil end
-- lista piosenek z linku: playlista/album/utwor Spotify albo playlista YouTube
local function readList(q)
  local out = {}
  for _, kind in ipairs({ "playlist", "album", "track", "artist" }) do
    local id = q:find("spotify") and (q:match("/" .. kind .. "/(%w+)") or q:match(":" .. kind .. ":(%w+)"))
    if id then
      local page = httpGet("https://open.spotify.com/embed/" .. kind .. "/" .. id) or ""
      local d = unjson(page:match('<script id="__NEXT_DATA__"[^>]*>(.-)</script>'))
      local ok, e = pcall(function() return d.props.pageProps.state.data.entity end)
      if not ok or type(e) ~= "table" then return out, true end
      local function one(title, artist)
        if type(title) == "string" then
          local name = (type(artist) == "string" and artist ~= "" and artist:gsub("\194\160", " ") .. " - " or "") .. title
          out[#out + 1] = { q = name, title = name }
        end
      end
      if kind == "track" then one(e.name or e.title, e.artists and e.artists[1] and e.artists[1].name)
      else for _, t in ipairs(e.trackList or {}) do one(t.title, t.subtitle) end end
      return out, true
    end
  end
  local list = q:match("youtu") and q:match("[?&]list=([%w_%-]+)")
  if not list or list:match("^RD") then return out, false end
  local page = httpGet("https://www.youtube.com/playlist?list=" .. list, false, 30) or ""
  local pos, seen = 1, {}
  while #out < 300 do
    local _, b, title = page:find('"lockupMetadataViewModel":{"title":{"content":"(.-)"[,}]', pos)
    if not b then break end
    local _, c, id = page:find('"contentId":"([%w_%-]+)","contentType":"LOCKUP_CONTENT_TYPE_VIDEO"', b)
    if not c then break end
    if not seen[id] then
      seen[id] = true
      out[#out + 1] = { q = "https://www.youtube.com/watch?v=" .. id, title = unjson('"' .. title .. '"'), id = id }
    end
    pos = c
  end
  return out, true
end
-- pierwszy film z wyszukiwarki YouTube
local function search(q)
  local page = httpGet("https://www.youtube.com/results?search_query=" .. textutils.urlEncode(q), false, 30) or ""
  local _, b, id = page:find('"videoRenderer":{"videoId":"([%w_%-]+)"')
  if id then
    local title = page:sub(b, b + 6000):match('"title":{"runs":%[{"text":"(.-)"}%]')
    return id, title and unjson('"' .. title .. '"')
  end
  local d = unjson(httpGet(IPOD .. "&search=" .. textutils.urlEncode(q), false, 30))
  if type(d) == "table" and type(d[1]) == "table" and type(d[1].id) == "string" and d[1].type ~= "playlist" then return d[1].id, d[1].name end
end

local function wanted(t) return t == S.cur or t == S.queue[1] end
-- wysyla pytanie i czeka na odpowiedz o danej nazwie; nil = zerwane, przerwane albo za dlugo
local function ask(t, msg, want, limit)
  if not connect() then return nil, "offline" end
  if not pcall(ws.send, json(msg)) then closeWs() return nil, "send" end
  local stop = now() + limit
  while now() < stop do
    local ok, data, bin = pcall(ws.receive, 1)
    if not ok then closeWs() return nil, "closed" end
    if data then
      local good, m = pcall(textutils.unserializeJSON, data)
      if good and type(m) == "table" then
        if m.action == want then return m end
        if m.action == "error" then return nil, "server", clean(m.message) end
        if m.action == "status" then t.status = clean(m.message) stop = now() + limit end
      elseif bin and want == "chunk" then return { raw = data } end
    end
    if want == "media" and not wanted(t) then closeWs() return nil, "cancel" end
  end
  closeWs()
  return nil, "timeout"
end

local function giveUp(t, why)
  t.err = why or "Nie udalo sie pobrac"
  toast("Pominieto: " .. fit(t.title or t.q, 30) .. " (" .. t.err .. ")")
  if t == S.cur then nextTrack(true)
  else for i, q in ipairs(S.queue) do if q == t then table.remove(S.queue, i) break end end end
end

local function expand(t)          -- podmienia link do listy na piosenki z niej
  local items, isList = readList(t.q)
  if not isList then return false end
  if not wanted(t) then return true end
  if #items == 0 then giveUp(t, "nie moge otworzyc listy, moze prywatna") return true end
  if cfg.shuffle then for i = #items, 2, -1 do local j = math.random(i) items[i], items[j] = items[j], items[i] end end
  local cur, at = t == S.cur, 1
  if not cur then
    for i, q in ipairs(S.queue) do if q == t then table.remove(S.queue, i) at = i break end end
  end
  for i = cur and 2 or 1, #items do
    table.insert(S.queue, at, newTrack(items[i].q, items[i].title, items[i].id))
    at = at + 1
  end
  if #items > 1 then toast("Dodano " .. #items .. " utworow") end
  if cur then
    local paused = S.paused
    start(newTrack(items[1].q, items[1].title, items[1].id))
    S.paused = paused
  end
  wake()
  return true
end

-- caly utwor naraz, jednym pobraniem
local function download(t)
  t.status = "Pobieram..."
  local data
  parallel.waitForAny(
    function() data = httpGet(IPOD .. "&id=" .. textutils.urlEncode(t.vid), true, 60) end,
    function() repeat sleep(.5) until not wanted(t) end)
  if not data or #data < 6000 then return false end
  local n = 0
  for i = 1, #data, CHUNK do t.chunks[n] = data:sub(i, i + CHUNK - 1) n = n + 1 end
  t.full, t.total, t.id, t.status = true, n, t.vid, nil
  if t == S.cur then remember(t) end
  wake()
  return true
end

local function resolve(t)
  t.status = "Szukam..."
  if not t.vid then
    if not t.checked then
      if expand(t) then return end
      t.checked = true
    end
    local id, title
    if t.q:match("youtu") and t.q:match("^%S+$") then
      id = t.q:match("[?&]v=([%w_%-]+)") or t.q:match("youtu%.be/([%w_%-]+)") or t.q:match("/shorts/([%w_%-]+)")
    elseif not t.q:match("^https?://") then id, title = search(t.q) end
    if not wanted(t) then return end
    if id and #id == 11 then t.vid = id end
    if title and not t.title then t.title = clean(title) end
  end
  if t.vid and not t.tried then
    if not t.title then
      local d = unjson(httpGet("https://www.youtube.com/oembed?format=json&url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D" .. t.vid))
      if type(d) == "table" and type(d.title) == "string" then t.title = clean(d.title) end
    end
    if download(t) then return end
    if not wanted(t) then return end
    t.tried = true              -- zapasowo serwer YouCube
  end
  t.status = "Serwer zapasowy..."
  local m, why, text = ask(t, { action = "request_media", url = linkOf(t) }, "media", 90)
  if not m then
    if why == "cancel" then return end
    if why == "offline" then sleep(3) return end
    t.fails = t.fails + 1
    if why == "server" or t.fails >= 4 then giveUp(t, text) else sleep(3) end
    return
  end
  if type(m.id) ~= "string" then return giveUp(t, "zla odpowiedz serwera") end
  t.id, t.title, t.views, t.status = m.id, t.title or clean(m.title or t.q), tonumber(m.view_count), nil
  if m.id:match("^[%w_%-]+$") and #m.id == 11 then t.vid = m.id end
  if type(m.playlist_videos) == "table" and not t.listed then
    t.listed = true
    local at = t == S.cur and 1 or 2
    for i, id in ipairs(m.playlist_videos) do
      if type(id) == "string" and id ~= m.id and i <= 200 then
        table.insert(S.queue, math.min(at, #S.queue + 1), newTrack("https://www.youtube.com/watch?v=" .. id, nil, id))
        at = at + 1
      end
    end
  end
  if t == S.cur then remember(t) end
  wake()
end

local function fetch(t, i)
  local m, why = ask(t, { action = "get_chunk", chunkindex = i, id = t.id }, "chunk", 20)
  if not m then
    if why == "offline" then sleep(3) return end
    t.fails = t.fails + 1
    if t.fails >= 8 then giveUp(t, "serwer nie oddaje dzwieku")
    elseif t.fails % 3 == 0 then t.id = nil end        -- serwer zapomnial plik: popros od nowa
    if why ~= "closed" then sleep(.5) end
    return
  end
  t.fails = 0
  local data = m.raw or unb64(m.chunk or "")
  if #data == 0 then
    t.hi = math.min(t.hi or i, i)
    if i == 0 then return giveUp(t, "pusty utwor") end
  else
    t.lo = math.max(t.lo, i)
    t.chunks[i] = data
  end
  if t.hi and t.hi - t.lo <= 1 then t.total = t.hi end
  wake()
end
-- zwraca true, gdy bylo cos do zrobienia
local function work(t, ahead)
  if not t or t.err then return false end
  if not t.id then resolve(t) return true end
  if t.full then return false end
  local from = t.need
  local top = math.min(from + ahead, (t.total or 1e9) - 1)
  local miss
  for i = from, top do if not t.chunks[i] then miss = i break end end
  if miss and miss - from < 6 then fetch(t, miss) return true end
  if not t.total then           -- dlugosc utworu: szukanie polowkowe konca pliku
    fetch(t, t.hi and math.floor((t.lo + t.hi) / 2) or math.max(256, t.lo * 2))
    return true
  end
  if miss then fetch(t, miss) return true end
  for i in pairs(t.chunks) do if i < from - BEHIND then t.chunks[i] = nil end end
  return false
end
local function netThread()
  S.net = "Gotowe"
  while true do
    if not work(S.cur, AHEAD) and not (S.cur and work(S.queue[1], 20)) then
      os.pullEvent("craftify_wake")
    end
  end
end

---------------------------------------------------------------- DZWIEK
local CUTS = { .012, .03, .07, .15, .28, .45, .7 }
local lp = { 0, 0, 0, 0, 0, 0, 0 }
-- prawdziwy poziom 8 pasm w 8 kawalkach paczki (proste filtry, co czwarta probka)
local function analyse(buf)
  local out, step = {}, math.max(1, math.floor(#buf / SLICES))
  for s = 1, SLICES do
    local e = { 0, 0, 0, 0, 0, 0, 0, 0 }
    local n = 0
    for i = (s - 1) * step + 1, math.min(#buf, s * step), 4 do
      local x, prev = buf[i], 0
      for b = 1, 7 do
        local v = lp[b] + CUTS[b] * (x - lp[b])
        lp[b] = v
        local d = v - prev
        e[b] = e[b] + d * d
        prev = v
      end
      e[8] = e[8] + (x - prev) * (x - prev)
      n = n + 1
    end
    for b = 1, 8 do e[b] = math.min(1, math.sqrt(e[b] / math.max(1, n)) / 13 * (.6 + b * .1)) ^ .75 end
    out[s] = e
  end
  return out
end

local function push(buf, gen)
  if #speakers == 0 then        -- graja same bezprzewodowe: tempo z zegara
    while S.gen == gen and S.endT - now() > .5 do sleep(.1) end
    return S.gen == gen
  end
  local jobs = {}
  for _, s in ipairs(speakers) do
    local okN, name = pcall(peripheral.getName, s)
    jobs[#jobs + 1] = function()
      while S.gen == gen do
        local ok, took = pcall(s.playAudio, buf, S.muted and 0 or cfg.volume)
        if not ok or took then return end
        repeat
          local ev, who = os.pullEvent()
        until ev == "craftify_wake" or ev == "peripheral_detach" or ev == "speaker_audio_empty" and (not okN or who == name)
      end
    end
  end
  parallel.waitForAll(table.unpack(jobs))
  return S.gen == gen
end

-- Wszystkie glosniki graja wedlug jednej osi czasu: base = chwila, w ktorej zaczyna sie sekunda 0 utworu.
-- Bezprzewodowe dostaja dzwiek z wyprzedzeniem, a potem wszyscy ruszaja na jeden sygnal "go".
-- Lag serwera: gdy tick trwa za dlugo, dzwiek u graczy moze sie urwac. Wtedy: wieksze paczki (mniej miejsc,
-- w ktorych lag moze zaszkodzic) i wspolne wyrownanie, ale dopiero gdy serwer sie uspokoi.
local lastSync, lastLag, wantSync = 0, 0, false
local function lagThread()
  while true do
    local a = now()
    sleep(.25)
    local b = now()
    if b - a > .5 then lastLag = b end
    if wantSync and b - lastLag > 2 and b - lastSync > 10 and S.cur and not S.paused and #S.plan > 0 then
      wantSync, lastSync = false, b
      cut(curPos())
    end
  end
end
local function playTrack(t)
  local gen = S.gen
  sleep(.1)                     -- glosnik musi zdazyc wykonac stop()
  while S.waitFor and S.gen == gen do
    if remotes() >= S.waitFor or now() > S.waitTill then S.waitFor = nil else sleep(.25) end
  end
  if S.gen ~= gen then return end
  wantSync = false
  local idx = math.floor(S.pos / CHUNK_T)      -- zawsze od pelnej paczki: krotka pierwsza paczka = dziura w dzwieku u graczy
  local dec, warm = dfpwm.make_decoder(), idx > 0
  local first, base, lastLen = true, nil, 0
  local blocks, sent = {}, idx                 -- blok = kilka paczek naraz; wszyscy dostaja te same bloki
  local function share()
    while #blocks < 3 do
      local n = (sent == idx and first) and 1 or now() - lastLag < 300 and 4 or 2
      if t.total then n = math.min(n, t.total - sent) end
      local parts = {}
      for i = sent, sent + n - 1 do
        if not t.chunks[i] then break end
        parts[#parts + 1] = t.chunks[i]
      end
      if #parts == 0 or #parts < n and #blocks > 0 then break end
      local m = { idx = sent, n = #parts, data = table.concat(parts) }
      send({ kind = "play", gen = gen, idx = m.idx, n = m.n, data = m.data, before = first and #blocks == 0 and t.chunks[sent - 1] or nil,
        base = base, wait = first, volume = S.muted and 0 or cfg.volume })
      blocks[#blocks + 1] = m
      sent = sent + m.n
    end
  end
  while S.gen == gen and S.cur == t and not S.paused do
    t.need = idx
    if (#blocks > 0 or t.chunks[idx]) and (#speakers > 0 or remotes() > 0) then
      S.buffering = false
      local group, at = remotes() > 0, 0
      -- serwer budzi wszystkie komputery w tym samym ticku, wiec start w polowie miedzy tickami = ten sam tick dla kazdego
      if first and group then
        sleep(.05)
        at = now() + LEAD + .025
        base = at - idx * CHUNK_T
      end
      share()
      if warm and t.chunks[idx - 1] then dec(t.chunks[idx - 1]) end
      warm = false
      local m = table.remove(blocks, 1)
      local buf = dec(m.data)
      if #buf > 0 then
        local bands = {}
        for k = 0, m.n - 1 do
          local part = {}
          for i = 1, math.min(CHUNK_T * RATE, #buf - k * CHUNK_T * RATE) do part[i] = buf[k * CHUNK_T * RATE + i] end
          if #part > 0 then bands[k + 1] = analyse(part) end
        end
        if first and group then
          while S.gen == gen and now() < at do sleep(.05) end
          if S.gen ~= gen then return end
          base = now() - idx * CHUNK_T
          send({ kind = "go", gen = gen, base = base })
        end
        if not push(buf, gen) then return end
        -- push wraca, gdy serwer wyslal poprzedni blok; jesli zrobil to za pozno, u graczy byla dziura
        local hole = first and 0 or now() - (S.endT - lastLen)
        if hole > .08 and #speakers > 0 then
          S.endT = S.endT + hole
          for _, e in ipairs(S.plan) do if e.start + e.len > now() then e.start = e.start + hole end end
          if hole > .15 then lastLag = now() wantSync = group end
        end
        local st, len = math.max(now(), S.endT), #buf / RATE
        if not base or math.abs(st - idx * CHUNK_T - base) > .02 then
          base = st - idx * CHUNK_T
          send({ kind = "base", gen = gen, base = base })
        end
        first, lastLen = false, len
        for k = 0, #bands - 1 do
          S.plan[#S.plan + 1] = { start = st + k * CHUNK_T, len = math.min(CHUNK_T, len - k * CHUNK_T), pos = (idx + k) * CHUNK_T, bands = bands[k + 1] }
        end
        while #S.plan > 14 do table.remove(S.plan, 1) end
        S.endT = st + len
      end
      idx = idx + m.n
      wake()
    elseif t.total and idx >= t.total then
      while now() < S.endT and S.gen == gen do sleep(.1) end
      if S.gen == gen then
        nextTrack(true)
        if S.updateReady then S.restart, S.running = true, false wake() end    -- aktualizacja miedzy piosenkami
      end
      return
    else
      if now() > S.endT then S.buffering = true end
      os.pullEvent("craftify_wake")
    end
  end
end
local function playThread()
  while S.running do
    local t = S.cur
    if t and t.id and not S.paused then if t.full then remember(t) end playTrack(t) else os.pullEvent("craftify_wake") end
  end
end

---------------------------------------------------------------- JPEG (wlasny dekoder, pol rozdzielczosci)
local ZZ = { 0,1,8,16,9,2,3,10,17,24,32,25,18,11,4,5,12,19,26,33,40,48,41,34,27,20,13,6,7,14,21,28,35,42,49,56,57,50,43,36,29,22,15,23,30,37,44,51,58,59,52,45,38,31,39,46,53,60,61,54,47,55,62,63 }
local COS = {}
for x = 0, 3 do COS[x] = {} for u = 0, 3 do COS[x][u] = math.cos((2 * x + 1) * u * math.pi / 8) * (u == 0 and .5 or math.sqrt(.5)) end end
local function rest() os.queueEvent("craftify_rest") os.pullEvent("craftify_rest") end

local function jpeg(s)
  assert(s:byte(1) == 0xFF and s:byte(2) == 0xD8, "to nie JPG")
  local floor = math.floor
  local function u16(p) return s:byte(p) * 256 + s:byte(p + 1) end
  local qt, hdc, hac, comps, W, H, ri, p = {}, {}, {}, {}, 0, 0, 0, 3
  while true do
    while s:byte(p) == 0xFF and s:byte(p + 1) == 0xFF do p = p + 1 end
    assert(s:byte(p) == 0xFF, "zly znacznik")
    local m, len = s:byte(p + 1), u16(p + 2)
    local a, e = p + 4, p + 2 + len
    if m == 0xDB then
      while a < e do
        local pq, tq = floor(s:byte(a) / 16), s:byte(a) % 16
        a = a + 1
        local q = {}
        for i = 1, 64 do
          if pq == 0 then q[i] = s:byte(a) a = a + 1 else q[i] = u16(a) a = a + 2 end
        end
        qt[tq] = q
      end
    elseif m == 0xC4 then
      while a < e do
        local tc, th = floor(s:byte(a) / 16), s:byte(a) % 16
        local tree, code, k = {}, 0, a + 17
        for l = 1, 16 do
          for _ = 1, s:byte(a + l) do
            tree[l * 65536 + code] = s:byte(k)
            k, code = k + 1, code + 1
          end
          code = code * 2
        end
        if tc == 0 then hdc[th] = tree else hac[th] = tree end
        a = k
      end
    elseif m == 0xC0 or m == 0xC1 then
      H, W = u16(a + 1), u16(a + 3)
      for i = 1, s:byte(a + 5) do
        local c = a + 6 + (i - 1) * 3
        comps[i] = { id = s:byte(c), h = floor(s:byte(c + 1) / 16), v = s:byte(c + 1) % 16, q = s:byte(c + 2), dc = 0 }
      end
    elseif m == 0xC2 then error("progresywny JPG")
    elseif m == 0xDD then ri = u16(a)
    elseif m == 0xDA then
      for i = 1, s:byte(a) do
        local id, tb = s:byte(a + i * 2 - 1), s:byte(a + i * 2)
        for _, c in ipairs(comps) do if c.id == id then c.td, c.ta = floor(tb / 16), tb % 16 end end
      end
      p = e
      break
    end
    p = e
  end
  local acc, nb = 0, 0
  local function bit()
    if nb == 0 then
      acc = s:byte(p) or 0
      if acc == 0xFF then
        if s:byte(p + 1) == 0 then p = p + 2 else acc = 0 end
      else p = p + 1 end
      nb = 8
    end
    nb = nb - 1
    local v = 2 ^ nb
    if acc >= v then acc = acc - v return 1 end
    return 0
  end
  local function huff(tree)
    local code = 0
    for l = 1, 16 do
      code = code * 2 + bit()
      local v = tree[l * 65536 + code]
      if v then return v end
    end
    error("zly kod")
  end
  local function value(n)
    if n == 0 then return 0 end
    local v = 0
    for _ = 1, n do v = v * 2 + bit() end
    if v < 2 ^ (n - 1) then v = v - 2 ^ n + 1 end
    return v
  end
  local hm, vm = 1, 1
  for _, c in ipairs(comps) do hm, vm = math.max(hm, c.h), math.max(vm, c.v) end
  local mx, my = math.ceil(W / 8 / hm), math.ceil(H / 8 / vm)
  for _, c in ipairs(comps) do c.w = mx * c.h * 4 c.px = {} end
  local left, co, tmp = ri, {}, {}
  for m = 0, mx * my - 1 do
    if ri > 0 and left == 0 then
      nb = 0
      while not (s:byte(p) == 0xFF and (s:byte(p + 1) or 0) >= 0xD0 and s:byte(p + 1) <= 0xD7) do
        p = p + 1
        assert(p < #s, "urwany plik")
      end
      p, left = p + 2, ri
      for _, c in ipairs(comps) do c.dc = 0 end
    end
    left = left - 1
    for _, c in ipairs(comps) do
      local q = qt[c.q]
      for by = 0, c.v - 1 do
        for bx = 0, c.h - 1 do
          for i = 0, 27 do co[i] = 0 end
          c.dc = c.dc + value(huff(hdc[c.td]))
          co[0] = c.dc * q[1]
          local k = 2
          while k <= 64 do
            local rs = huff(hac[c.ta])
            local r, n = floor(rs / 16), rs % 16
            if n == 0 then
              if r < 15 then break end
              k = k + 16
            else
              k = k + r
              local v, z = value(n), ZZ[k]
              if z and z < 28 then co[z] = v * q[k] end
              k = k + 1
            end
          end
          for v = 0, 3 do
            local a, b, d, e = co[v * 8], co[v * 8 + 1], co[v * 8 + 2], co[v * 8 + 3]
            for x = 0, 3 do local t = COS[x] tmp[v * 4 + x] = a * t[0] + b * t[1] + d * t[2] + e * t[3] end
          end
          local ox, oy = (m % mx * c.h + bx) * 4, (floor(m / mx) * c.v + by) * 4
          for y = 0, 3 do
            local t, row = COS[y], (oy + y) * c.w + ox
            for x = 0, 3 do
              c.px[row + x] = (tmp[x] * t[0] + tmp[4 + x] * t[1] + tmp[8 + x] * t[2] + tmp[12 + x] * t[3]) / 2 + 128
            end
          end
        end
      end
    end
    if m % 24 == 23 then rest() end
  end
  local Y, B, R = comps[1], comps[2], comps[3]
  return floor(W / 2), floor(H / 2), function(x, y)
    local l = Y.px[y * Y.w + x] or 0
    if not R then return l, l, l end
    local cx, cy = floor(x * B.h / hm), floor(y * B.v / vm)
    local cb, cr = (B.px[cy * B.w + cx] or 128) - 128, (R.px[cy * R.w + cx] or 128) - 128
    return clamp(l + 1.402 * cr, 0, 255), clamp(l - .344 * cb - .714 * cr, 0, 255), clamp(l + 1.772 * cb, 0, 255)
  end
end

---------------------------------------------------------------- OKLADKA
-- 8 kolorow ma interfejs, 8 dobieramy do okladki
local C = {
  bg = colors.black, card = colors.gray, card2 = colors.brown, accent = colors.green,
  text = colors.white, dim = colors.lightGray, tint = colors.blue, dark = colors.purple,
}
local FREE = { colors.orange, colors.magenta, colors.lightBlue, colors.yellow, colors.lime, colors.pink, colors.cyan, colors.red }
local UI = { [C.bg] = 0x121212, [C.card] = 0x181818, [C.card2] = 0x2A2A2A, [C.text] = 0xFFFFFF, [C.dim] = 0xB3B3B3 }
local function rgb(h) return math.floor(h / 65536), math.floor(h / 256) % 256, h % 256 end
local function hex(r, g, b) return math.floor(r + .5) * 65536 + math.floor(g + .5) * 256 + math.floor(b + .5) end
local function mixc(h, k, h2)
  local r, g, b = rgb(h)
  local x, y, z = rgb(h2 or 0)
  return hex(r * k + x * (1 - k), g * k + y * (1 - k), b * k + z * (1 - k))
end

local function quantise(px, n)
  local fixed = {}
  for _, h in pairs(UI) do fixed[#fixed + 1] = { rgb(h) } end
  local c, step = {}, math.max(1, math.floor(n / 1200))
  for i = 1, 8 do                       -- start: najdalszy od juz wybranych
    local best, bd = px[1], -1
    for k = 1, n, step * 2 do
      local p, d = px[k], 1e9
      for j = 1, i - 1 do local q = c[j] d = math.min(d, (p[1]-q[1])^2 + (p[2]-q[2])^2 + (p[3]-q[3])^2) end
      if d > bd then best, bd = p, d end
    end
    c[i] = { best[1], best[2], best[3] }
  end
  local size = {}
  for _ = 1, 7 do
    local sum = {}
    for i = 1, 8 do sum[i] = { 0, 0, 0, 0 } end
    for k = 1, n, step do
      local p, b, bd = px[k], 1, 1e9
      for i = 1, 8 do
        local q = c[i]
        local d = (p[1]-q[1])^2 + (p[2]-q[2])^2 + (p[3]-q[3])^2
        if d < bd then b, bd = i, d end
      end
      local t = sum[b]
      t[1], t[2], t[3], t[4] = t[1] + p[1], t[2] + p[2], t[3] + p[3], t[4] + 1
    end
    for i = 1, 8 do
      local t = sum[i]
      size[i] = t[4]
      if t[4] > 0 then c[i] = { t[1] / t[4], t[2] / t[4], t[3] / t[4] } end
    end
    rest()
  end
  return c, size
end

-- proceduralna okladka: symetryczny pixel-art z nazwy
local function fakeArt(name)
  local seed = 7
  for i = 1, #name do seed = (seed * 31 + name:byte(i)) % 2147483 end
  local function rnd() seed = (seed * 1103 + 12345) % 2147483 return seed / 2147483 end
  local function hue(h, s, v)
    local function f(n) local k = (n + h * 6) % 6 return (v - v * s * math.max(0, math.min(k, 4 - k, 1))) * 255 end
    return { f(5), f(3), f(1) }
  end
  local h = rnd()
  local a, b, c = hue(h, .75, .45), hue((h + .12) % 1, .7, .95), hue((h + .5) % 1, .6, 1)
  local cell = {}
  for y = 0, 8 do cell[y] = {} for x = 0, 4 do local r = rnd() cell[y][x] = r < .42 and 0 or r < .8 and 1 or 2 end end
  return 99, 99, function(x, y)
    local gx, gy = math.floor((x - 9) / 9), math.floor((y - 9) / 9)
    local k = y / 99
    if gx >= 0 and gx <= 8 and gy >= 0 and gy <= 8 then
      local v = cell[gy][gx > 4 and 8 - gx or gx]
      if v > 0 then local q = v == 1 and b or c local e = 1 - k * .35 return q[1] * e, q[2] * e, q[3] * e end
    end
    return a[1] * (1 - k * .7), a[2] * (1 - k * .7), a[3] * (1 - k * .7)
  end
end

-- obraz -> wiersze blit w sub-pikselach 2x3
local function render(w, h, get, cw, ch)
  local pw, ph = cw * 2, ch * 3
  local side = math.min(w, h)
  local ox, oy, k = (w - side) / 2, (h - side) / 2, side / math.max(pw, ph)
  local px = {}
  for y = 0, ph - 1 do
    for x = 0, pw - 1 do
      local r, g, b, n = 0, 0, 0, 0
      for d = 0, 1 do for e = 0, 1 do
        local q, u, v = get(clamp(math.floor(ox + (x + .25 + d * .5) * k), 0, w - 1), clamp(math.floor(oy + (y + .25 + e * .5) * k), 0, h - 1))
        r, g, b, n = r + q, g + u, b + v, n + 1
      end end
      px[y * pw + x + 1] = { r / n, g / n, b / n }
    end
    if y % 16 == 15 then rest() end
  end
  local c, size = quantise(px, #px)
  local pal, set = {}, {}
  for i = 1, 8 do pal[FREE[i]] = hex(c[i][1], c[i][2], c[i][3]) set[#set + 1] = { c[i][1], c[i][2], c[i][3], colors.toBlit(FREE[i]) } end
  for col, v in pairs(UI) do local r, g, b = rgb(v) set[#set + 1] = { r, g, b, colors.toBlit(col) } end
  local function dist(p, q) return (p[1]-q[1])^2 * .6 + (p[2]-q[2])^2 + (p[3]-q[3])^2 * .4 end
  local rows = {}
  for cy = 0, ch - 1 do
    local tx, fg, bg = {}, {}, {}
    for cx = 0, cw - 1 do
      local six, cand, seen = {}, {}, {}
      for i = 0, 5 do
        local p = px[(cy * 3 + math.floor(i / 2)) * pw + cx * 2 + i % 2 + 1]
        six[i + 1] = p
        local b, bd = 1, 1e9
        for j = 1, #set do local d = dist(p, set[j]) if d < bd then b, bd = j, d end end
        if not seen[b] then seen[b] = true cand[#cand + 1] = b end
      end
      local A, B, be = cand[1], cand[1], 1e18
      for i = 1, #cand do for j = i, #cand do
        local e = 0
        for n = 1, 6 do e = e + math.min(dist(six[n], set[cand[i]]), dist(six[n], set[cand[j]])) end
        if e < be then A, B, be = cand[i], cand[j], e end
      end end
      local bits, last = 0, dist(six[6], set[A]) <= dist(six[6], set[B])
      if last then A, B = B, A end      -- szosty piksel zawsze jest tlem
      for n = 1, 5 do if dist(six[n], set[A]) < dist(six[n], set[B]) then bits = bits + 2 ^ (n - 1) end end
      tx[#tx + 1], fg[#fg + 1], bg[#bg + 1] = string.char(128 + bits), set[A][4], set[B][4]
    end
    rows[cy + 1] = { table.concat(tx), table.concat(fg), table.concat(bg) }
    if cy % 4 == 3 then rest() end
  end
  local best, score = { 60, 60, 60 }, -1  -- kolor gornego pasa: czesty i nasycony
  for i = 1, 8 do
    local q = c[i]
    local hi, lo = math.max(q[1], q[2], q[3]), math.min(q[1], q[2], q[3])
    local v = (size[i] or 0) * (.15 + (hi - lo) / 255)
    if v > score then best, score = q, v end
  end
  return { rows = rows, pal = pal, tint = mixc(hex(best[1], best[2], best[3]), .55, 0x121212), w = cw, h = ch }
end

local function getLyrics(t)
  local name = (t.q:match("^https?:") and t.title or t.q):gsub("%b()", ""):gsub("%b[]", ""):gsub("%s+", " ")
  local d = httpGet("https://lrclib.net/api/search?q=" .. encode(name))
  local ok, list = pcall(textutils.unserializeJSON, d or "")
  if not ok or type(list) ~= "table" then return {} end
  local len, best, bd = t.total and t.total * CHUNK_T, nil, 1e9
  for _, e in ipairs(list) do
    if type(e) == "table" and type(e.syncedLyrics) == "string" then
      local d2 = len and tonumber(e.duration) and math.abs(e.duration - len) or 0
      if d2 < bd then best, bd = e, d2 end
    end
  end
  if not best or bd > 25 then return {} end
  local out = {}
  for line in best.syncedLyrics:gmatch("[^\n]+") do
    local m, s, x = line:match("^%[(%d+):([%d%.]+)%]%s*(.*)$")
    if m then out[#out + 1] = { m * 60 + s, clean(x) } end
  end
  return out
end

local coverW, coverH = 0, 0
local function artThread()
  while true do
    local t, done = S.cur, true
    if t and t.id and coverW > 0 then
      if not t.art or t.art.w ~= coverW or t.art.h ~= coverH then
        done = false
        local cw, ch = coverW, coverH
        local ok, art
        if t.vid and not t.noArt then
          if not t.jpg then t.jpg = httpGet("https://i.ytimg.com/vi/" .. t.vid .. "/mqdefault.jpg", true) end
          ok, art = pcall(function() local w, h, get = jpeg(t.jpg) return render(w, h, get, cw, ch) end)
          if not ok then
            if tostring(art):find("Terminated") then error(art, 0) end
            t.noArt = true
          end
        end
        if not ok then local w, h, get = fakeArt(t.title or t.q) art = render(w, h, get, cw, ch) end
        t.art = art
      elseif not t.lyrics and (t.total or t.need > 12) then
        done = false
        t.lyrics = {}
        local ok, l = pcall(getLyrics, t)
        if ok then t.lyrics = l end
      end
    end
    if done then os.pullEvent("craftify_wake") end
  end
end

---------------------------------------------------------------- EKRAN
local mon, monName, win, W, H, shown = nil, nil, nil, 0, 0, {}
local hits, palNow = {}, {}
local bars = {}
local function findMonitor()
  local best, area = nil, -1
  for _, m in ipairs({ peripheral.find("monitor") }) do
    if m.isColour() then
      m.setTextScale(.5)
      local w, h = m.getSize()
      if w * h > area then best, area = m, w * h end
    end
  end
  mon = best
  shown, palNow = {}, {}
  if not mon then win, W, H = nil, 0, 0 return end
  monName = peripheral.getName(mon)
  W, H = mon.getSize()
  win = window.create(mon, 1, 1, W, H, false)
  coverW = math.min(math.floor(W * .36), math.floor((H - 15) * 1.5))
  coverW = coverW - coverW % 3
  if coverW < 9 or W < 50 then coverW = 0 end
  coverH = coverW * 2 / 3
  bars = {}
  wake()
end
local function paint(col, h)
  if palNow[col] ~= h then palNow[col] = h mon.setPaletteColor(col, h) end
end
local function palette()
  local acc = THEMES[cfg.theme][2]
  for c, h in pairs(UI) do paint(c, h) end
  paint(C.accent, acc)
  paint(C.dark, mixc(acc, .35, 0x181818))
  local art = S.cur and S.cur.art
  paint(C.tint, art and art.tint or 0x24382B)
  if art then for c, h in pairs(art.pal) do paint(c, h) end end
end

local function box(x, y, w, h, col)
  if w <= 0 then return end
  win.setBackgroundColor(col)
  local s = (" "):rep(w)
  for i = y, y + h - 1 do win.setCursorPos(x, i) win.write(s) end
end
local function put(x, y, s, fg, bg)
  win.setCursorPos(x, y)
  win.setTextColor(fg)
  win.setBackgroundColor(bg)
  win.write(s)
end
local function hit(x, y, w, h, fn) hits[#hits + 1] = { x, y, x + w - 1, y + h - 1, fn } end
-- rysunek z krzyzykow w sub-pikselach 2x3
local function sprite(x, y, art, fg, bg)
  local f, b = colors.toBlit(fg), colors.toBlit(bg)
  for cy = 0, math.ceil(#art / 3) - 1 do
    local tx, tf, tb = "", "", ""
    for cx = 0, math.ceil(#art[1] / 2) - 1 do
      local v = 0
      for i = 0, 5 do
        local row = art[cy * 3 + math.floor(i / 2) + 1] or ""
        if row:sub(cx * 2 + i % 2 + 1, cx * 2 + i % 2 + 1) == "#" then v = v + 2 ^ i end
      end
      if v >= 32 then tx, tf, tb = tx .. string.char(128 + 63 - v), tf .. b, tb .. f
      else tx, tf, tb = tx .. string.char(128 + v), tf .. f, tb .. b end
    end
    win.setCursorPos(x, y + cy)
    win.blit(tx, tf, tb)
  end
end
local I = {
  play = { "   ######   ", " ########## ", " ###  ##### ", "####   #####", "####    ####", "####   #####", " ###  ##### ", " ########## ", "   ######   " },
  pause = { "   ######   ", " ########## ", " ##  ##  ## ", "###  ##  ###", "###  ##  ###", "###  ##  ###", " ##  ##  ## ", " ########## ", "   ######   " },
  prev = { "        ", "        ", "##    ##", "##  ####", "########", "##  ####", "##    ##", "        ", "        " },
  next = { "        ", "        ", "##    ##", "####  ##", "########", "####  ##", "##    ##", "        ", "        " },
  shuffle = { "          ", "       #  ", "##   #### ", "  # #  #  ", "   #      ", "  # #  #  ", "##   #### ", "       #  ", "          " },
  loop = { "          ", "     #    ", "  ######  ", " #   #  # ", " #      # ", " #  #   # ", "  ######  ", "    #     ", "          " },
  one = { "          ", "     #    ", "  ######  ", " #   #  # ", " #  ##  # ", " #   #  # ", "  ######  ", "          ", "          " },
  vol = { "        ", "   #  # ", " ###   #", "#### # #", "#### # #", "#### # #", " ###   #", "   #  # ", "        " },
  mute = { "        ", "   #    ", " ###    ", "####  # #", "####   # ", "####  # #", " ###    ", "   #    ", "        " },
}
-- pasek z dokladnoscia do pol znaku
local function slider(x, y, w, k, bg)
  local half = math.floor(clamp(k, 0, 1) * w * 2 + .5)
  local full = math.floor(half / 2)
  for i = 0, w - 1 do
    local on = i < full
    if i == full and half % 2 == 1 then put(x + i, y, "\129", C.accent, bg) else put(x + i, y, "\131", on and C.accent or C.card2, bg) end
  end
  local kx = clamp(math.floor(k * w), 0, w - 1)
  put(x + kx, y, "\7", C.text, bg)
end

local function levels()
  if S.paused or not S.cur or S.muted then return nil end
  local n = now()
  for _, e in ipairs(S.plan) do
    if n >= e.start and n < e.start + e.len then return e.bands[clamp(math.floor((n - e.start) / e.len * SLICES) + 1, 1, SLICES)] end
  end
end
local function visual(x, y, w, h)
  local mode = VIS[cfg.vis]
  if mode == "Wylaczony" or h < 2 then return end
  local lv = levels()
  local n = math.floor((w + 1) / 3)
  for i = 1, n do
    local q = (mode == "Lustro" and math.abs(i - (n + 1) / 2) * 2 / n or (i - 1) / math.max(1, n - 1)) * (BANDS - 1) + 1
    local a = math.floor(q)
    local v = 0
    if lv then
      v = lv[a] + ((lv[a + 1] or lv[a]) - lv[a]) * (q - a)
      v = v * (.72 + .28 * math.sin(i * 2.4 + now() * 7))
    end
    local old = bars[i] or 0
    bars[i] = v > old and old + (v - old) * .7 or old * .8
    local t = math.floor(bars[i] * h * 3 + .5)
    local bx = x + (i - 1) * 3
    if mode == "Fala" then
      local yy = y + h - 1 - clamp(math.floor(bars[i] * (h - 1) + .5), 0, h - 1)
      box(bx, yy, 3, 1, C.accent)
      if yy < y + h - 1 then box(bx, yy + 1, 3, 1, C.dark) end
    else
      t = math.max(1, t)
      for r = 0, h - 1 do
        local part, yy = clamp(t - r * 3, 0, 3), y + h - 1 - r
        local col = r < 1 and C.dark or C.accent
        if part == 3 then box(bx, yy, 2, 1, col)
        elseif part > 0 then put(bx, yy, (part == 1 and "\143" or "\131"):rep(2), C.bg, col) end
      end
    end
  end
end

local function addSaved(l, first) add("https://www.youtube.com/watch?v=" .. l.id, l.title, l.id, first) end
local function rowList(x, y, w, h, list, empty, onTap, onDel, mark)
  local page = math.max(1, math.floor(h / 2))
  S.scroll = clamp(S.scroll, 0, math.max(0, #list - page))
  if #list == 0 then
    for i, s in ipairs(empty) do put(x + 2, y + i, fit(s, w - 4), i == 1 and C.text or C.dim, C.card) end
    return
  end
  for i = 1, page do
    local n = i + S.scroll
    local t = list[n]
    if not t then break end
    local yy, a, b = y + (i - 1) * 2, names(t)
    put(x + 1, yy, ("%2d"):format(n), C.dim, C.card)
    put(x + 5, yy, fit(a, w - 12), C.text, C.card)
    local sub = b ~= "" and b or t.vid and "YouTube" or t.id and "YouTube" or t.status or "w kolejce"
    put(x + 5, yy + 1, fit(sub, w - 12), C.dim, C.card)
    hit(x, yy, w - 5, 2, function() onTap(n, t) end)
    put(x + w - 4, yy, mark or "x", C.dim, C.card)
    hit(x + w - 5, yy, 4, 2, function() onDel(n, t) end)
  end
  if #list > page then
    put(x + w - 1, y, "\30", S.scroll > 0 and C.text or C.card2, C.card)
    put(x + w - 1, y + h - 1, "\31", S.scroll < #list - page and C.text or C.card2, C.card)
    hit(x + w - 1, y, 1, math.floor(h / 2), function() S.scroll = S.scroll - page end)
    hit(x + w - 1, y + math.floor(h / 2), 1, math.ceil(h / 2), function() S.scroll = S.scroll + page end)
  end
end
local function lyrics(x, y, w, h)
  local l = S.cur and S.cur.lyrics
  if not l or #l == 0 then
    put(x + 2, y + 1, fit(not S.cur and "Nic nie gra" or l and "Nie znalazlem tekstu tej piosenki" or "Szukam tekstu...", w - 4), C.dim, C.card)
    return
  end
  local p, at = curPos() + .2, 0
  for i, e in ipairs(l) do if e[1] <= p then at = i end end
  local mid = math.floor(h / 2)
  for r = 0, h - 1, 2 do
    local i = at + (r - mid + mid % 2) / 2
    local e = l[i]
    if e then
      put(x + 2, y + r, fit(e[2] ~= "" and e[2] or "\14", w - 4), i == at and C.accent or i < at and C.dim or C.text, C.card)
      hit(x, y + r, w, 2, function() seek(e[1]) end)
    end
  end
end
local function options(x, y, w, h)
  local rows = {
    { "Kolor", THEMES[cfg.theme][1], function() cfg.theme = cfg.theme % #THEMES + 1 save() end },
    { "Wizualizator", VIS[cfg.vis], function() cfg.vis = cfg.vis % #VIS + 1 save() end },
    { "Wylacz muzyke za", S.sleepAt and clock(S.sleepAt - now()) or "nigdy", setSleep },
    { "Gdy kolejka pusta", cfg.autoplay and "graj polubione" or "cisza", function() cfg.autoplay = not cfg.autoplay save() end },
    { "Wyczysc kolejke", #S.queue .. " utw.", function() S.queue = {} end },
    { "Glosniki", S.speakers .. " kabel, " .. remotes() .. " bezprz.", function() findSpeakers() findModems() end },
    { "Serwer", S.net, function() end },
  }
  for i, r in ipairs(rows) do
    local yy = y + (i - 1) * 2
    if yy > y + h - 1 then break end
    put(x + 2, yy, fit(r[1], w - 4), C.text, C.card)
    local v = fit(r[2], w - #r[1] - 6)
    put(x + w - 2 - #v, yy, v, C.accent, C.card)
    hit(x, yy, w, 2, r[3])
  end
end

local TABS = { { "queue", "Kolejka" }, { "lyrics", "Tekst" }, { "liked", "Polubione" }, { "history", "Historia" }, { "options", "Opcje" } }
local function draw()
  hits = {}
  local t = S.cur
  local barY = H - 5
  box(1, 1, W, H, C.bg)
  -- gorny pas w kolorze okladki
  box(1, 1, W, 2, C.tint)
  put(3, 1, "\14 CRAFTIFY", C.text, C.tint)
  local info = S.toast and now() < S.toastT and S.toast or S.speakers + remotes() == 0 and "PODLACZ GLOSNIK!" or S.net
  info = fit(info, W - 18)
  put(W - #info - 1, 1, info, C.text, C.tint)
  win.setCursorPos(1, 2)
  win.blit(("\143"):rep(W), colors.toBlit(C.tint):rep(W), colors.toBlit(C.bg):rep(W))

  local title, artist = "Nic nie gra", "Wpisz tytul albo link w komputerze"
  if t then title, artist = names(t) end
  local sub = t and (t.status or S.buffering and "Buforowanie..." or not t.id and "Szukam..." or nil)
  local liked = t and t.vid and likedAt(t.vid)
  -- okladka
  local lx, rx = 3, 3
  if coverW > 0 then
    rx = coverW + 6
    local art = t and t.art
    if art and art.w == coverW then
      for i, r in ipairs(art.rows) do win.setCursorPos(lx, 3 + i) win.blit(r[1], r[2], r[3]) end
    else
      box(lx, 4, coverW, coverH, C.card)
      put(lx + math.floor(coverW / 2), 3 + math.floor(coverH / 2), "\14", C.dim, C.card)
    end
    local y = 5 + coverH
    if y + 2 < barY then
      put(lx, y, fit(title, coverW), C.text, C.bg)
      put(lx, y + 1, fit(artist, coverW), C.dim, C.bg)
      local extra = sub or t and t.views and ("%s wyswietlen"):format(t.views >= 1e9 and ("%.1f mld"):format(t.views / 1e9) or t.views >= 1e6 and ("%.1f mln"):format(t.views / 1e6) or t.views >= 1e3 and ("%.0f tys."):format(t.views / 1e3) or t.views) or ""
      put(lx, y + 2, fit(extra, coverW), sub and C.accent or C.dim, C.bg)
    end
  end
  -- prawa strona
  local rw = W - rx - 1
  local x = rx
  for _, tb in ipairs(TABS) do
    local on = S.tab == tb[1]
    local s = " " .. (rw < 52 and tb[2]:sub(1, 5) or tb[2]) .. " "
    if x + #s > W then break end
    put(x, 4, s, on and C.bg or C.text, on and C.accent or C.card2)
    hit(x, 3, #s, 3, function() S.tab, S.scroll = tb[1], 0 end)
    x = x + #s + 1
  end
  local space = barY - 7
  local vh = VIS[cfg.vis] ~= "Wylaczony" and space >= 14 and clamp(math.floor(space * .3), 4, 14) or 0
  local lh = space - vh - (vh > 0 and 1 or 0)
  box(rx, 6, rw, lh, C.card)
  local ly, lhh = 7, lh - 2
  if S.tab == "queue" then
    rowList(rx, ly, rw, lhh, S.queue, { "Kolejka jest pusta", "Wpisz tytul albo link w komputerze.", "Mozesz tez wkleic link do playlisty." },
      function(n, q) table.remove(S.queue, n) table.insert(S.queue, 1, q) nextTrack() end,
      function(n) table.remove(S.queue, n) wake() end)
  elseif S.tab == "liked" then
    rowList(rx, ly, rw, lhh, cfg.liked, { "Brak polubionych", "Kliknij serce przy utworze." },
      function(_, l) addSaved(l) end, function(n) table.remove(cfg.liked, n) save() end, "\3")
  elseif S.tab == "history" then
    rowList(rx, ly, rw, lhh, cfg.history, { "Historia jest pusta" },
      function(_, l) addSaved(l) end, function(n) table.remove(cfg.history, n) save() end)
  elseif S.tab == "lyrics" then lyrics(rx, ly, rw, lhh)
  else options(rx, ly, rw, lhh) end
  if vh > 0 then visual(rx, barY - vh, rw, vh) end

  -- dolny pasek
  box(1, barY, W, 6, C.card)
  local total = t and t.total and t.total * CHUNK_T
  local pos = t and curPos() or 0
  local a, b = clock(pos), total and clock(total) or "-:--"
  local sx, sw = 4 + #a, W - #a - #b - 8
  put(3, barY, a, C.dim, C.card)
  put(W - #b - 1, barY, b, C.dim, C.card)
  slider(sx, barY, sw, total and pos / total or 0, C.card)
  hit(sx, barY, sw, 1, function(tx) if total then seek((tx - sx + .5) / sw * total) end end)
  local y, mid = barY + 2, math.floor(W / 2)
  local wide = W >= 60
  sprite(mid - 2, y, (S.paused or not t) and I.play or I.pause, C.text, C.card)
  hit(mid - 2, y, 6, 3, togglePause)
  sprite(mid - 8, y, I.prev, C.text, C.card) hit(mid - 9, y, 6, 3, prevTrack)
  sprite(mid + 6, y, I.next, C.text, C.card) hit(mid + 5, y, 6, 3, function() nextTrack() end)
  sprite(mid - 15, y, I.shuffle, cfg.shuffle and C.accent or C.dim, C.card) hit(mid - 15, y, 5, 3, setShuffle)
  sprite(mid + 12, y, cfg.loop == "one" and I.one or I.loop, cfg.loop ~= "off" and C.accent or C.dim, C.card) hit(mid + 12, y, 5, 3, setLoop)
  if wide then
    local room = mid - 15 - 8
    put(3, y + 1, "\3", liked and C.accent or C.dim, C.card)
    hit(2, y, 3, 3, function() like(S.cur) end)
    put(6, y, fit(title, room), C.text, C.card)
    put(6, y + 1, fit(artist, room), C.dim, C.card)
    if sub then put(6, y + 2, fit(sub, room), C.accent, C.card) end
  end
  local vx = mid + 19
  sprite(vx, y, S.muted and I.mute or I.vol, S.muted and C.accent or C.dim, C.card) hit(vx, y, 5, 3, setMute)
  local vs, vw = vx + 6, W - vx - 6 - 5
  if vw >= 4 then
    slider(vs, y + 1, vw, S.muted and 0 or cfg.volume / 3, C.card)
    put(vs + vw + 1, y + 1, ("%3d%%"):format(cfg.volume / 3 * 100 + .5), C.dim, C.card)
    hit(vs, y, vw, 3, function(tx) setVolume((tx - vs) / math.max(1, vw - 1) * 3) end)
  end
end
-- na monitor idzie tylko to, co sie zmienilo
local function flush()
  palette()
  for y = 1, H do
    local a, b, c = win.getLine(y)
    local key = a .. b .. c
    if shown[y] ~= key then
      shown[y] = key
      mon.setCursorPos(1, y)
      mon.blit(a, b, c)
    end
  end
end

local function uiThread()
  findSpeakers()
  findModems()
  findMonitor()
  local tick = os.startTimer(0)
  while true do
    local ev, a, x, y, msg = os.pullEvent()
    if ev == "timer" and a == tick then
      tick = os.startTimer(.1)
      if S.sleepAt and now() > S.sleepAt then
        S.sleepAt, S.sleepI = nil, 1
        if S.cur and not S.paused then togglePause() end
      end
      if mon then
        local ok, err = pcall(function() draw() flush() end)
        if not ok then
          if tostring(err):find("Terminated") then error(err, 0) end
          S.drawErr = err
          if not pcall(findMonitor) then mon = nil end
        end
      end
    elseif ev == "monitor_touch" and mon and a == monName then
      for i = #hits, 1, -1 do
        local q = hits[i]
        if x >= q[1] and x <= q[3] and y >= q[2] and y <= q[4] then q[5](x, y) break end
      end
    elseif ev == "modem_message" and x == CHANNEL and type(msg) == "table" and msg.craftify and msg.kind == "hi" and msg.id then
      -- glosnik dolaczyl w trakcie albo zgubil rytm: wszyscy ruszaja razem od nowa, w tym samym ticku
      if msg.sync then wantSync = true end
      if not remote[msg.id] then wake() end
      remote[msg.id] = now()
    elseif ev == "monitor_resize" or ev == "peripheral" or ev == "peripheral_detach" then
      findSpeakers()
      findModems()
      if not pcall(findMonitor) then mon = nil end
      wake()
    end
  end
end

---------------------------------------------------------------- KONSOLA
local CMD = {}
CMD.help = function()
  print("Wpisz tytul albo link (takze playliste).")
  print("/pause /next /prev /vol 0-3 /mute /loop")
  print("/shuffle /like /clear /seek 1:30 /first TYTUL")
  print("/save NAZWA /load NAZWA /lists /sync /update /quit")
end
CMD.pause, CMD.play = togglePause, togglePause
CMD.next = function() nextTrack() end
CMD.skip = CMD.next
CMD.prev, CMD.mute, CMD.loop, CMD.shuffle = prevTrack, setMute, setLoop, setShuffle
CMD.vol = function(s) if tonumber(s) then setVolume(tonumber(s)) else print("Przyklad: /vol 1.5") end end
CMD.like = function() like(S.cur) end
CMD.clear = function() S.queue = {} end
CMD.first = function(s) if s ~= "" then add(utf(s), nil, nil, true) end end
CMD.seek = function(s)
  local m, q = s:match("^(%d+):(%d+)$")
  local v = m and m * 60 + q or tonumber(s)
  if v then seek(v) else print("Przyklad: /seek 1:30") end
end
CMD.save = function(s)
  if s == "" then return print("Podaj nazwe") end
  local l = {}
  local function one(t) if t then l[#l + 1] = { q = linkOf(t), title = utf(t.title), id = t.vid } end end
  one(S.cur)
  for _, t in ipairs(S.queue) do one(t) end
  cfg.lists[s] = l
  save()
  print("Zapisano " .. #l .. " utworow")
end
CMD.load = function(s)
  local l = cfg.lists[s]
  if not l then return print("Nie ma takiej listy") end
  for _, e in ipairs(l) do add(e.q, e.title, e.id) end
end
CMD.lists = function()
  local any = false
  for k, v in pairs(cfg.lists) do any = true print(k .. " (" .. #v .. ")") end
  if not any then print("Brak list") end
end
CMD.quit = function() S.running = false end
CMD.sync = function() if S.cur then lastSync = now() cut(curPos()) toast("Wyrownuje glosniki") end end
CMD.update = function() S.updateNow = true wake() print("Sprawdzam...") end

local hist = {}
local function consoleThread()
  term.clear()
  term.setCursorPos(1, 1)
  if term.isColour() then term.setTextColor(colors.lime) end
  print("CRAFTIFY")
  term.setTextColor(colors.white)
  CMD.help()
  while S.running do
    if term.isColour() then term.setTextColor(colors.lime) end
    write("> ")
    term.setTextColor(colors.white)
    local s = (read(nil, hist) or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if s ~= "" then
      if hist[#hist] ~= s then hist[#hist + 1] = s end
      local c, rest_ = s:match("^/(%S+)%s*(.*)$")
      if c then
        if CMD[c:lower()] then CMD[c:lower()](rest_) else print("Nie znam /" .. c .. ", zobacz /help") end
      else
        add(utf(s))
        print("Dodano: " .. s)
      end
    end
  end
end

---------------------------------------------------------------- START
-- blad w jednym watku nie wylacza reszty
local function guard(fn)
  return function()
    while S.running do
      local ok, err = pcall(fn)
      if not ok then
        if tostring(err):find("Terminated") then error(err, 0) end
        S.net = "Blad: " .. tostring(err)
        sleep(1)
      end
    end
  end
end

-- aktualizacja: pobiera nowa wersje ze strony HOME; true = plik na dysku sie zmienil
local function programPath()
  local me = "/" .. shell.getRunningProgram()
  return me:find("wget") and "/muzyka.lua" or me
end
local function selfUpdate()
  local ok, changed = pcall(function()
    local code = httpGet(HOME, true)
    if not code or #code < 20000 or code:sub(1, 11) ~= "-- CRAFTIFY" or not load(code) then return false end
    local me, old = programPath(), nil
    if fs.exists(me) then
      local f = fs.open(me, "rb")
      old = f.readAll()
      f.close()
    end
    if old == code then return false end
    local f = fs.open(me, "wb")
    f.write(code)
    f.close()
    return true
  end)
  return ok and changed
end
local function restart() return shell.run(programPath(), table.unpack(ARGS)) end

-- wlacza sie sam po restarcie serwera (nie rusza cudzego startup)
local function autostart()
  pcall(function()
    if fs.exists("startup.lua") or fs.exists("startup") then return end
    local f = fs.open("startup.lua", "w")
    f.write(("shell.run(%q%s)"):format(programPath(), ARGS[1] and ", 'glosnik'" or ""))
    f.close()
  end)
end

-- tryb glosnika: gra to, co nadaje glowny komputer
local function satellite()
  findSpeakers()
  findModems()
  if #speakers == 0 then return printError("Postaw Speaker przy tym komputerze") end
  if #modems == 0 then return printError("Zaloz Wireless albo Ender Modem na ten komputer") end
  autostart()
  term.clear()
  term.setCursorPos(1, 1)
  print("CRAFTIFY: bezprzewodowy glosnik, wersja " .. VERSION)
  print("Czekam na muzyke. Ctrl+T = koniec")
  local queue, gen, dec, last, base, endT, go = {}, nil, nil, nil, nil, 0, false
  local heard, ask_, updated, lastLen = 0, true, false, 0
  local function listen()
    while true do
      local _, _, ch, _, m = os.pullEvent("modem_message")
      if ch == CHANNEL and type(m) == "table" and m.craftify and m.kind ~= "hi" then
        heard = now()
        if m.v ~= VERSION then ask_ = true end
        if m.kind == "stop" then
          queue, gen, base, endT, go, lastLen = {}, nil, nil, 0, false, 0
          S.gen = S.gen + 1
          for _, s in ipairs(speakers) do pcall(s.stop) end
        elseif m.kind == "restart" then updated, S.running = true, false return
        elseif m.kind == "volume" then cfg.volume = clamp(tonumber(m.volume) or 1, 0, 3)
        elseif m.kind == "play" and type(m.data) == "string" and #m.data > 0 and tonumber(m.idx) then
          if gen ~= m.gen then gen, queue, dec, last, go, base = m.gen, {}, nil, nil, not m.wait, nil end
          if m.base then base = m.base end
          cfg.volume = clamp(tonumber(m.volume) or 1, 0, 3)
          queue[#queue + 1] = m
        elseif (m.kind == "go" or m.kind == "base") and m.gen == gen and tonumber(m.base) then base, go = m.base, true end
        wake()
      end
    end
  end
  local function play()
    while true do
      local m = base and table.remove(queue, 1)
      if not m then os.pullEvent("craftify_wake")
      else
        local mine = S.gen
        if not dec or last ~= m.idx then
          dec = dfpwm.make_decoder()
          if m.before then dec(m.before) end
        end
        last = m.idx + (tonumber(m.n) or 1)
        local buf = dec(m.data)
        local function due() return base + m.idx * CHUNK_T end
        local ask = false
        if endT > now() and go and math.abs(endT - due()) > .045 then
          sleep(.15)                                    -- moze poprawka od glownego jest juz w drodze
          local err = base and math.abs(endT - due()) or 0
          ask = err > .045
          if err > .3 and S.gen == mine then            -- bardzo daleko: cisza i wejscie od nowa w rytm
            for _, s in ipairs(speakers) do pcall(s.stop) end
            endT, lastLen = 0, 0
            sleep(.1)
          end
        end
        local ok = S.gen == mine and base
        if ok and endT <= now() then
          lastLen = 0
          while S.gen == mine and base and now() < due() do sleep(.05) end
          ok = S.gen == mine and base
          local late = ok and go and math.floor((now() - due()) * RATE) or 0
          if late > #buf - RATE / 2 then ok = false       -- za pozno na ten blok: wejdz od nastepnego
          elseif late > 0 then
            ask = ask or late > RATE * .003
            local b = {}
            for i = late + 1, #buf do b[#b + 1] = buf[i] end
            buf = b
          end
        end
        if ok and #buf > 0 and push(buf, mine) then
          local hole = lastLen > 0 and now() - (endT - lastLen) or 0      -- lag: poprzedni blok wyszedl za pozno
          if hole > .08 then endT = endT + hole end
          lastLen = #buf / RATE
          endT = math.max(now(), endT) + lastLen
        end
        if ask and S.gen == mine then send({ kind = "hi", id = os.getComputerID(), sync = true }) end   -- glowny wyrowna wszystkich
      end
    end
  end
  local function hello()
    while true do send({ kind = "hi", id = os.getComputerID() }) sleep(4) end
  end
  local function plug()
    while true do
      local ev = os.pullEvent()
      if ev == "peripheral" or ev == "peripheral_detach" then findSpeakers() findModems() wake() end
    end
  end
  local function updates()       -- co 10 minut i gdy glowny komputer ma inna wersje; nigdy w trakcie grania
    local lastTry = now()
    ask_ = false
    while true do
      sleep(5)
      local since = now() - lastTry
      if (since > 600 or ask_ and since > 60) and now() - heard > 8 then
        lastTry, ask_ = now(), false
        if selfUpdate() then updated, S.running = true, false return end
      end
    end
  end
  local _, e = pcall(parallel.waitForAny, guard(listen), guard(play), guard(hello), guard(plug), guard(updates))
  for _, s in ipairs(speakers) do pcall(s.stop) end
  if updated then return restart() end
  if not tostring(e):find("Terminated") then printError(e) end
end
if http then
  print("Sprawdzam aktualizacje...")
  if selfUpdate() then print("Nowa wersja pobrana") return restart() end
end
if ARGS[1] == "glosnik" then return satellite() end

if not http or not http.websocket then
  printError("HTTP/WebSocket jest wylaczone w ustawieniach CC: Tweaked")
  return
end
math.randomseed(os.epoch("utc") % 2147483647)
load_()
loadSession()
autostart()
-- co 10 minut; nowa wersja pobiera sie w tle, a wszyscy restartuja sie razem dopiero po piosence
local function updateThread()
  local lastTry = now()
  while true do
    sleep(2)
    if S.updateNow or now() - lastTry > 600 then
      local forced = S.updateNow
      lastTry, S.updateNow = now(), nil
      if selfUpdate() then
        S.updateReady = true
        toast("Nowa wersja: wlaczy sie po tej piosence")
      elseif forced and not S.updateReady then toast("Masz najnowsza wersje (" .. VERSION .. ")") end
    end
    if S.updateReady and (not S.cur or S.paused) then S.restart, S.running = true, false return end
  end
end
local ok, err = pcall(parallel.waitForAny, guard(updateThread), guard(lagThread), guard(sessionThread), guard(netThread), guard(playThread), guard(artThread), guard(uiThread), guard(consoleThread))
saveSession()
silence()
closeWs()
save()
if mon then
  pcall(function()
    for i = 0, 15 do mon.setPaletteColor(2 ^ i, term.nativePaletteColor(2 ^ i)) end
    mon.setBackgroundColor(colors.black)
    mon.clear()
  end)
end
term.setTextColor(colors.white)
if not ok and not tostring(err):find("Terminated") then printError(err) end
if S.restart then send({ kind = "restart" }) return restart() end
print("Do uslyszenia!")
