-- Tests for mac-remote.lua against a fake `hl`. Never touches the live desktop.
-- Run from the repo root: lua test/mac-remote_test.lua
local SUBMAP = "mac-remote-passthrough"
local CHORD = "SUPER + CTRL + ALT + Escape"

-- Fake hl: records binds (with the submap they were defined in), dispatches and
-- execs. Like Hyprland, a submap dispatch emits keybinds.submap ("" for reset).
-- Like Hyprland, `hl.on` appends: `hooks[event]` lists every registered handler and
-- `handlers[event]` calls them all. `setup(state)` runs before the module loads, to
-- model state that survives a config reload (current submap, existing windows, ...).
-- Whatever the module execs or dispatches while loading is kept in load_execs/load_dispatched.
local handlers, hooks, binds, execs, dispatched, current, active
local windows, active_monitor, load_execs, load_dispatched
local defining
local function fresh(setup)
  handlers, hooks, binds, execs, dispatched, current, active, defining =
    {}, {}, {}, {}, {}, "", nil, nil
  windows, active_monitor = {}, nil
  if setup then setup() end
  hl = {
    on = function(event, fn)
      if not hooks[event] then
        hooks[event] = {}
        handlers[event] = function(...)
          for _, f in ipairs(hooks[event]) do f(...) end
        end
      end
      hooks[event][#hooks[event] + 1] = fn
    end,
    bind = function(keys, dsp, opts)
      binds[#binds + 1] = { keys = keys, dsp = dsp, opts = opts, submap = defining }
    end,
    get_windows = function() return windows end,
    get_active_monitor = function() return active_monitor end,
    define_submap = function(name, fn)
      defining = name
      fn()
      defining = nil
    end,
    get_current_submap = function() return current end,
    get_active_window = function() return active end,
    exec_cmd = function(cmd) execs[#execs + 1] = cmd end,
    dsp = {
      submap = function(name) return { submap = name } end,
      exec_cmd = function(cmd) return { exec = cmd } end,
      window = { fullscreen = function(opts) return { fullscreen = opts } end },
    },
    dispatch = function(d)
      dispatched[#dispatched + 1] = d
      if d.submap then
        current = d.submap == "reset" and "" or d.submap
        handlers["keybinds.submap"](current)
      end
    end,
  }
  mac_remote = nil
  dofile("hypr/mac-remote.lua")
  load_execs, load_dispatched = execs, dispatched
  execs, dispatched = {}, {}
end

local fails, total = 0, 0
local function check(name, cond)
  total = total + 1
  if not cond then
    fails = fails + 1
    print("FAIL: " .. name)
  end
end

local function count_in(list, substr)
  local n = 0
  for _, c in ipairs(list) do
    if c:find(substr, 1, true) then n = n + 1 end
  end
  return n
end
local function count(substr) return count_in(execs, substr) end
local function notifications() return count("omarchy-notification-send") end
local function locked() return current == SUBMAP end
local function clear() execs, dispatched = {}, {} end
local function submap_binds()
  local n = 0
  for _, b in ipairs(binds) do
    if b.submap == SUBMAP then n = n + 1 end
  end
  return n
end
local function bind_for(keys)
  for _, b in ipairs(binds) do
    if b.keys == keys then return b end
  end
end

local SESSION = "OpenSSC — Apple Screen Sharing"
local MANAGER = "OpenSSC — Connections"
local function win(address, fullscreen, title, is_active)
  return {
    address = address, fullscreen = fullscreen, initial_title = title or SESSION,
    active = is_active ~= false, monitor = { name = "DP-1" },
  }
end
local SUMMON_LOCKED = "omarchy-shell -q shell summon mac-remote.controls '{\"monitor\":\"DP-1\",\"locked\":true}'"
local SUMMON_UNLOCKED = "omarchy-shell -q shell summon mac-remote.controls '{\"monitor\":\"DP-1\",\"locked\":false}'"
local HIDE = "omarchy-shell -q shell hide mac-remote.controls"

-- Drive a session window into Locked: fullscreen mode 2 and focused.
local function enter_locked()
  local m = win("0xa", 2)
  active = m
  handlers["window.fullscreen"](m)
  return m
end

-- Setup -----------------------------------------------------------------------

fresh()
check("submap defined with exactly one bind", submap_binds() == 1 and bind_for(CHORD) ~= nil)
check("chord bind is inside the submap", bind_for(CHORD).submap == SUBMAP)
check("chord resets the submap", bind_for(CHORD).dsp.submap == "reset")
check("Super+Shift+R is outside the submap", bind_for("SUPER + SHIFT + R").submap == nil)
check("Super+Shift+R runs mac-connect pick", bind_for("SUPER + SHIFT + R").dsp.exec == "mac-connect pick")
check("no other binds", #binds == 2)
check("Super+Shift+R shows in the keybinding list",
  bind_for("SUPER + SHIFT + R").opts ~= nil and bind_for("SUPER + SHIFT + R").opts.description == "Connect to a Mac")
local one_handler = true
for event, list in pairs(hooks) do
  if #list ~= 1 then one_handler = false end
end
check("exactly one handler per event after load",
  one_handler and next(hooks) ~= nil and #hooks["keybinds.submap"] == 1 and #hooks["window.fullscreen"] == 1
    and #hooks["window.active"] == 1 and #hooks["window.destroy"] == 1)
check("fresh load with no session unlocks and hides the overlay",
  count_in(load_execs, HIDE) == 1 and #load_dispatched == 0)
check("starts unlocked", not locked())
check("exposes globals", type(mac_remote.toggle_lock) == "function" and type(mac_remote.toggle_fullscreen) == "function")

-- [*] -> Windowed: nothing happens until the session window goes fullscreen
fresh()
handlers["window.active"](win("0xa", 0))
check("windowed session window does not lock", not locked() and #execs == 0)

-- Windowed -> Locked (session window, fullscreen >= 2, focused)
fresh()
enter_locked()
check("fullscreen+focused locks", locked())
check("lock summons overlay with monitor and locked:true", count(SUMMON_LOCKED) == 1)
check("lock notifies Keys → Mac once", count("Keys → Mac") == 1 and notifications() == 1)

-- Locked: refocusing the same window never re-locks, and does not unlock
fresh()
local m = enter_locked()
handlers["window.active"](m)
check("refocusing the session window keeps the lock", locked())

-- Locked -> Unlocked: focus leaves
clear()
handlers["window.active"](win("0xb", 0, "kitty"))
check("focus leaving unlocks", not locked())
check("focus leaving notifies Keys → Omarchy once", count("Keys → Omarchy") == 1 and notifications() == 1)
check("focus leaving leaves the overlay up", count("hide mac-remote.controls") == 0)
handlers["window.active"](nil)
check("focus to nothing while unlocked is a no-op", not locked())
handlers["window.active"](m)
check("refocus does not re-lock", not locked())

-- Locked -> Unlocked: focus goes to nothing
fresh()
enter_locked()
clear()
handlers["window.active"](nil)
check("focus to nothing while locked unlocks", not locked())
check("focus to nothing notifies Keys → Omarchy once", count("Keys → Omarchy") == 1 and notifications() == 1)
fresh()
m = enter_locked()
clear()
handlers["window.active"](win("0xb", 0, "kitty"))
handlers["window.active"](m)
clear()
handlers["window.active"](win("0xb", 0, "kitty"))
check("unlocked focus change stays a no-op", not locked() and #execs == 0)
fresh()
m = enter_locked()
handlers["window.active"](win("0xb", 0, "kitty"))

-- Unlocked -> Locked: lock button with session window focused + fullscreen
-- (the three setup lines above lock the session window `m`, then focus kitty, so we start Unlocked)
clear()
active = m
mac_remote.toggle_lock()
check("lock button re-locks", locked())
check("lock button notifies once", count("Keys → Mac") == 1 and notifications() == 1)

-- Locked -> Unlocked: lock button
clear()
mac_remote.toggle_lock()
check("lock button unlocks", not locked())
check("unlock button notifies once", count("Keys → Omarchy") == 1 and notifications() == 1)

-- Unlocked: lock button elsewhere does nothing
clear()
active = win("0xb", 2, "kitty")
mac_remote.toggle_lock()
check("lock button with another window focused does nothing", not locked() and #dispatched == 0)
active = nil
mac_remote.toggle_lock()
check("lock button with no window focused does nothing", not locked() and #dispatched == 0)
active = win("0xa", 0)
mac_remote.toggle_lock()
check("lock button on windowed session window does nothing", not locked() and #dispatched == 0)
active = m

-- Locked -> Unlocked: backup chord (dispatching its bind goes through keybinds.submap)
mac_remote.toggle_lock()
check("locked again before the chord", locked())
clear()
hl.dispatch(bind_for(CHORD).dsp)
check("backup chord unlocks", not locked())
check("backup chord notifies once", count("Keys → Omarchy") == 1 and notifications() == 1)

-- Locked -> Windowed: exit fullscreen
fresh()
m = enter_locked()
clear()
m.fullscreen = 0
handlers["window.fullscreen"](m)
check("exit fullscreen from Locked unlocks", not locked())
check("exit fullscreen from Locked hides the overlay", count(HIDE) == 1)
check("exit fullscreen from Locked notifies once", count("Keys → Omarchy") == 1 and notifications() == 1)

-- Unlocked -> Windowed: exit fullscreen
fresh()
m = enter_locked()
handlers["window.active"](win("0xb", 0, "kitty"))
clear()
m.fullscreen = 0
handlers["window.fullscreen"](m)
check("exit fullscreen from Unlocked hides the overlay", count(HIDE) == 1)
check("exit fullscreen from Unlocked changes no lock", not locked() and notifications() == 0 and #dispatched == 0)

-- Windowed -> Closed
fresh()
m = win("0xa", 2, nil, false)
handlers["window.fullscreen"](m)
m.fullscreen = 0
handlers["window.fullscreen"](m)
clear()
handlers["window.destroy"](m)
check("destroy of a windowed session window does nothing", #execs == 0 and #dispatched == 0)

-- Locked -> Closed
fresh()
m = enter_locked()
clear()
handlers["window.destroy"](m)
check("destroy while locked unlocks", not locked())
check("destroy while locked hides the overlay", count(HIDE) == 1)
check("destroy while locked notifies once", count("Keys → Omarchy") == 1 and notifications() == 1)

-- Unlocked -> Closed
fresh()
m = enter_locked()
handlers["window.active"](win("0xb", 0, "kitty"))
clear()
handlers["window.destroy"](m)
check("destroy while unlocked hides the overlay", count(HIDE) == 1)
check("destroy while unlocked changes no lock", not locked() and notifications() == 0)

-- After Closed the address is forgotten
check("toggle_lock after close does nothing", (function()
  active = m
  mac_remote.toggle_lock()
  return not locked()
end)())
clear()
mac_remote.toggle_fullscreen()
check("toggle_fullscreen after close does nothing", #dispatched == 0)

-- Destroying an unrelated window while locked changes nothing
fresh()
m = enter_locked()
clear()
handlers["window.destroy"](win("0xb", 0, "kitty"))
check("destroying another window keeps the lock", locked() and #execs == 0)

-- Session window fullscreen but not focused: overlay shown, unlocked
fresh()
m = win("0xa", 2, nil, false)
handlers["window.fullscreen"](m)
check("unfocused fullscreen does not lock", not locked())
check("unfocused fullscreen summons overlay with locked:false", count(SUMMON_UNLOCKED) == 1)
check("unfocused fullscreen does not notify", notifications() == 0)

-- Maximized (mode 1) never locks, never summons
fresh()
m = win("0xa", 1)
active = m
handlers["window.fullscreen"](m)
check("maximized does not lock", not locked())
check("maximized does not summon", count("summon") == 0 and #execs == 0)
mac_remote.toggle_lock()
check("lock button on maximized does nothing", not locked() and #dispatched == 0)
-- maximized -> fullscreen mode 2 locks
m.fullscreen = 2
handlers["window.fullscreen"](m)
check("maximized then fullscreen locks", locked())
-- fullscreen -> maximized leaves fullscreen: unlock + hide
clear()
m.fullscreen = 1
handlers["window.fullscreen"](m)
check("fullscreen back to maximized unlocks", not locked())
check("fullscreen back to maximized hides the overlay", count(HIDE) == 1)

-- The manager window never locks, summons or hides
fresh()
local manager = win("0xc", 2, MANAGER)
active = manager
handlers["window.fullscreen"](manager)
check("manager window never locks", not locked())
check("manager window never summons", #execs == 0)
mac_remote.toggle_lock()
check("lock button on manager window does nothing", not locked() and #dispatched == 0)
manager.fullscreen = 0
handlers["window.fullscreen"](manager)
handlers["window.destroy"](manager)
check("manager window leaving or closing never hides", #execs == 0)

-- Manager window events do not disturb a live session
fresh()
m = enter_locked()
clear()
manager = win("0xc", 0, MANAGER)
handlers["window.fullscreen"](manager)
handlers["window.destroy"](manager)
check("manager events leave a locked session alone", locked() and #execs == 0)

-- toggle_fullscreen targets the recorded window
fresh()
m = enter_locked()
clear()
mac_remote.toggle_fullscreen()
local d = dispatched[1]
check("toggle_fullscreen dispatches once", #dispatched == 1 and d.fullscreen ~= nil)
check("toggle_fullscreen targets address:<recorded>", d.fullscreen.window == "address:0xa")
check("toggle_fullscreen uses mode fullscreen, toggle",
  d.fullscreen.mode == "fullscreen" and d.fullscreen.action == "toggle")

-- Initial state: toggle_fullscreen before any session does nothing
fresh()
mac_remote.toggle_fullscreen()
check("toggle_fullscreen before any session does nothing", #dispatched == 0)

-- A window without a monitor summons on the active monitor, or "" when there is none
fresh(function() active_monitor = { name = "HDMI-A-1" } end)
m = win("0xa", 2)
m.monitor = nil
active = m
handlers["window.fullscreen"](m)
check("window without monitor summons on the active monitor", count('"monitor":"HDMI-A-1"') == 1)
fresh()
m = win("0xa", 2)
m.monitor = nil
active = m
handlers["window.fullscreen"](m)
check("window without any monitor still summons with an empty name", count('"monitor":""') == 1)
fresh(function() active_monitor = { name = "HDMI-A-1" } end)
m = win("0xa", 2)
active = m
handlers["window.fullscreen"](m)
check("window with a monitor keeps its own monitor name", count('"monitor":"DP-1"') == 1)

-- A second session window going fullscreen unfocused leaves the first one alone
fresh()
m = enter_locked()
clear()
local other = win("0xd", 2, nil, false)
handlers["window.fullscreen"](other)
check("unfocused second session window keeps the lock", locked() and #execs == 0 and #dispatched == 0)
mac_remote.toggle_fullscreen()
check("unfocused second session window does not steal the address",
  dispatched[1].fullscreen.window == "address:0xa")
clear()
m.fullscreen = 0
handlers["window.fullscreen"](m)
check("first session window still tracked: leaving fullscreen hides", count(HIDE) == 1 and not locked())
-- ...but a focused second window does take over
fresh()
enter_locked()
local second = win("0xd", 2)
active = second
clear()
handlers["window.fullscreen"](second)
check("focused second session window takes over", locked())
mac_remote.toggle_fullscreen()
check("focused second session window becomes the target", dispatched[#dispatched].fullscreen.window == "address:0xd")

-- Config reload: the module reruns in a fresh Lua state, but the submap survives -------
fresh(function()
  current = SUBMAP
  windows = { win("0xb", 0, "kitty"), win("0xe", 2, MANAGER), win("0xa", 2) }
  active = windows[3]
end)
check("reload while locked keeps the lock without dispatching", locked() and #load_dispatched == 0)
check("reload while locked does not hide the overlay", count_in(load_execs, HIDE) == 0)
mac_remote.toggle_fullscreen()
check("reload: toggle_fullscreen targets the fullscreen session window",
  #dispatched == 1 and dispatched[1].fullscreen.window == "address:0xa")
clear()
m = windows[3]
m.fullscreen = 0
handlers["window.fullscreen"](m)
check("reload: leaving fullscreen unlocks and hides the pill", not locked() and count(HIDE) == 1)
check("reload: leaving fullscreen notifies Keys → Omarchy once", count("Keys → Omarchy") == 1 and notifications() == 1)
fresh(function()
  current = SUBMAP
  windows = { win("0xa", 2) }
  active = windows[1]
end)
mac_remote.toggle_lock()
check("reload: lock button can unlock", not locked() and count("Keys → Omarchy") == 1)
mac_remote.toggle_lock()
check("reload: lock button can re-lock", locked())

-- Config reload while locked but no session window is fullscreen: unlock and hide
fresh(function()
  current = SUBMAP
  windows = { win("0xa", 1), win("0xb", 2, "kitty") }
end)
check("reload locked without a fullscreen session window unlocks", not locked())
check("reload locked without a fullscreen session window dispatches a reset",
  #load_dispatched == 1 and load_dispatched[1].submap == "reset")
check("reload locked without a fullscreen session window hides the overlay", count_in(load_execs, HIDE) == 1)
check("reload unlock notifies Keys → Omarchy once", count_in(load_execs, "Keys → Omarchy") == 1)
mac_remote.toggle_fullscreen()
check("reload without a session window: toggle_fullscreen does nothing", #dispatched == 0)

-- Config reload with two fullscreen session windows: the focused one (listed second) is tracked
fresh(function()
  current = SUBMAP
  windows = { win("0xa", 2, nil, false), win("0xd", 2) }
  active = windows[2]
end)
check("reload with two fullscreen windows keeps the lock", locked() and #load_dispatched == 0)
mac_remote.toggle_fullscreen()
check("reload with two fullscreen windows tracks the focused one",
  #dispatched == 1 and dispatched[1].fullscreen.window == "address:0xd")

-- Config reload while locked, tracked window fullscreen but another window focused: unlock
fresh(function()
  current = SUBMAP
  windows = { win("0xa", 2, nil, false), win("0xb", 0, "kitty") }
  active = windows[2]
end)
check("reload locked with another window focused unlocks", not locked())
check("reload locked with another window focused dispatches one reset",
  #load_dispatched == 1 and load_dispatched[1].submap == "reset")
check("reload locked with another window focused notifies once",
  count_in(load_execs, "Keys → Omarchy") == 1 and count_in(load_execs, "omarchy-notification-send") == 1)
check("reload locked with another window focused keeps the overlay", count_in(load_execs, HIDE) == 0)
mac_remote.toggle_fullscreen()
check("reload locked with another window focused still tracks the session window",
  dispatched[1].fullscreen.window == "address:0xa")

-- Config reload while unlocked with a fullscreen session window: tracked, not locked
fresh(function() windows = { win("0xa", 2, nil, false) } end)
check("reload unlocked leaves the lock off, only re-summons the overlay unlocked",
  not locked() and #load_execs == 1 and count_in(load_execs, SUMMON_UNLOCKED) == 1 and #load_dispatched == 0)
mac_remote.toggle_fullscreen()
check("reload unlocked still tracks the session window", dispatched[1].fullscreen.window == "address:0xa")

-- Notifications come only from keybinds.submap: a bare event notifies, a no-op does not
fresh()
handlers["keybinds.submap"](SUBMAP)
check("keybinds.submap entering notifies Keys → Mac", count("Keys → Mac") == 1)
handlers["keybinds.submap"](SUBMAP)
check("repeated keybinds.submap does not re-notify", notifications() == 1)
handlers["keybinds.submap"]("")
check("keybinds.submap leaving notifies Keys → Omarchy", count("Keys → Omarchy") == 1 and notifications() == 2)
handlers["keybinds.submap"]("some-other-submap")
check("another submap is not a lock change", notifications() == 2)

-- Robustness ------------------------------------------------------------------

-- A window object without an `active` field locks nothing and dispatches nothing.
fresh()
local bare = win("0xa", 2)
bare.active = nil
handlers["window.fullscreen"](bare)
check("missing active field: no lock", not locked())
check("missing active field: no needless reset dispatch", #dispatched == 0)
check("missing active field: overlay summoned unlocked", count(SUMMON_UNLOCKED) == 1)

-- The monitor name is reduced to connector-name characters, so it can't break the
-- JSON or the single-quoted shell argument.
fresh()
local odd = win("0xa", 2)
odd.monitor = { name = "DP-1'\\\"x" }
active = odd
handlers["window.fullscreen"](odd)
check("odd monitor name is sanitized in the summon JSON", count(SUMMON_LOCKED:gsub("DP%-1", "DP-1x")) == 1)

-- Reload re-summons the overlay for the tracked window, with the lock state after the rebuild
fresh(function()
  current = SUBMAP
  windows = { win("0xa", 2) }
  active = windows[1]
end)
check("reload while locked re-summons the overlay locked", count_in(load_execs, SUMMON_LOCKED) == 1)
check("reload with a tracked window does not hide the overlay", count_in(load_execs, HIDE) == 0)
fresh(function()
  windows = { win("0xa", 2) }
  active = windows[1]
end)
check("reload while unlocked re-summons the overlay unlocked", count_in(load_execs, SUMMON_UNLOCKED) == 1)
fresh(function()
  current = SUBMAP
  windows = { win("0xa", 2), win("0xb", 0, "kitty") }
  active = windows[2]
end)
check("reload that unlocks (tracked window unfocused) summons unlocked, once",
  not locked() and count_in(load_execs, SUMMON_UNLOCKED) == 1 and count_in(load_execs, "summon") == 1)
fresh(function()
  active_monitor = { name = "HDMI-A-1" }
  windows = { win("0xa", 2) }
  windows[1].monitor = nil
  active = windows[1]
end)
check("reload summon falls back to the active monitor", count_in(load_execs, '"monitor":"HDMI-A-1"') == 1)
fresh()
check("reload with no session summons nothing", count_in(load_execs, "summon") == 0)

print(string.format("%d/%d passed", total - fails, total))
os.exit(fails == 0)
