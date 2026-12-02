-- mac-remote: keys go to the Mac while its openssc window is fullscreen and focused.
-- The pass-through submap is the lock: locked exactly while it is the current submap.
local SUBMAP = "mac-remote-passthrough"
local TITLE = "OpenSSC — Apple Screen Sharing"
local mac -- address of the fullscreen openssc session window the overlay is shown for

local function is_session(w) return w ~= nil and w.initial_title == TITLE end
local function is_fullscreen(w) return (w.fullscreen or 0) >= 2 end -- 1 is maximized
local function locked() return hl.get_current_submap() == SUBMAP end
local function set_lock(on)
  on = on == true
  if on ~= locked() then hl.dispatch(hl.dsp.submap(on and SUBMAP or "reset")) end
end
-- -q: stay quiet and succeed when the shell isn't running (it may not be, at load time).
local function shell(args) hl.exec_cmd("omarchy-shell -q shell " .. args) end
-- Monitor names are connector names (DP-1, eDP-1, HDMI-A-1); keep only those characters
-- so the name can't break the JSON or the single-quoted shell argument.
local function summon(monitor, lock)
  local name = (monitor or ""):gsub("[^%w%-_.]", "")
  shell(string.format("summon mac-remote.controls '{\"monitor\":\"%s\",\"locked\":%s}'", name, tostring(lock)))
end
-- Summon the overlay for a session window, on its own monitor or else the active one.
local function summon_for(w)
  local monitor = w.monitor or hl.get_active_monitor()
  summon(monitor and monitor.name, locked())
end
local function forget()
  mac = nil
  set_lock(false)
  shell("hide mac-remote.controls")
end

hl.define_submap(SUBMAP, function()
  hl.bind("SUPER + CTRL + ALT + Escape", hl.dsp.submap("reset"))
end)
hl.bind("SUPER + SHIFT + R", hl.dsp.exec_cmd("mac-connect pick"), { description = "Connect to a Mac" })

-- The only place that notifies, so every lock change notifies exactly once.
local was_locked = locked() -- a config reload keeps the submap while this module restarts
hl.on("keybinds.submap", function(name)
  local now = name == SUBMAP
  if now ~= was_locked then
    hl.exec_cmd("omarchy-notification-send --transient '" .. (now and "Keys → Mac" or "Keys → Omarchy") .. "'")
  end
  was_locked = now
end)

hl.on("window.fullscreen", function(w)
  if not is_session(w) then return end
  if is_fullscreen(w) then
    -- An unfocused second session window must not unlock or steal the first one.
    if w.active ~= true and mac ~= nil and mac ~= w.address then return end
    mac = w.address
    set_lock(w.active == true)
    summon_for(w)
  elseif w.address == mac then
    forget()
  end
end)

hl.on("window.active", function(w)
  if locked() and (w == nil or w.address ~= mac) then set_lock(false) end
end)

hl.on("window.destroy", function(w)
  if w ~= nil and mac ~= nil and w.address == mac then forget() end
end)

-- A config reload re-runs this module in a fresh Lua state but keeps the submap, so
-- rebuild from what Hyprland still knows: the fullscreen session window, if any.
-- The focused one wins when there are several; otherwise the first one found.
-- (was_locked is already set above; handlers are registered, so an unlock here notifies.)
local focused = hl.get_active_window()
local tracked
if is_session(focused) and is_fullscreen(focused) then
  tracked = focused
else
  for _, w in ipairs(hl.get_windows() or {}) do
    if is_session(w) and is_fullscreen(w) then
      tracked = w
      break
    end
  end
end
if tracked == nil then
  forget()
else
  mac = tracked.address
  if locked() and (focused == nil or focused.address ~= mac) then
    set_lock(false) -- the keys must not stay captured while the tracked window isn't focused
  end
  summon_for(tracked) -- the reload dropped the shell's overlay state, so show it again
end

mac_remote = {
  toggle_lock = function()
    local w = hl.get_active_window()
    set_lock(not locked() and mac ~= nil and is_session(w) and w.address == mac and is_fullscreen(w))
  end,
  toggle_fullscreen = function()
    if mac then
      hl.dispatch(hl.dsp.window.fullscreen({ mode = "fullscreen", action = "toggle", window = "address:" .. mac }))
    end
  end,
}
