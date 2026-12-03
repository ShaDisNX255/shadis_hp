-- Shared raid-style marquee rendering. No raid gameplay or event handlers.
local M = {}

-- Right-side marquee look (tweak as you like)
local UI = {
  scale        = 1.2,
  z            = 220,
  speed        = "slow",   -- slow | medium | quick
  width        = 220,
  height       = 38,
  padding_x    = 6,
  padding_y    = 4,
  margin_right = -100,          -- distance from the right edge
  y            = 6,          -- top Y of the box
  loops        = 2,          -- exactly two passes, as requested
  font         = "THICK",
  backdrop_scale = 1.0,
}

local function _screen_w() return 240 end

-- draw a right-side marquee for one player
function M.draw(D, pid, text, opts)
  if not (D and D.Text and D.Text.drawMarqueeText) then
    print("[Marquee] ERROR: Displayer.Text.drawMarqueeText unavailable after init; aborting draw")
    return false
  end

  opts = opts or {}
  local scale        = opts.scale or UI.scale
  local width        = opts.width or UI.width
  local height       = opts.height or UI.height
  local padding_x    = opts.padding_x or UI.padding_x
  local padding_y    = opts.padding_y or UI.padding_y
  local margin_right = opts.margin_right or UI.margin_right
  local y            = opts.y or UI.y
  local z            = opts.z or UI.z
  local speed        = opts.speed or UI.speed
  local loops        = (opts.loops ~= nil) and opts.loops or UI.loops
  local font         = opts.font or UI.font
  local backdrop_scale = opts.backdrop_scale or UI.backdrop_scale or 1.0

  -- NEW: allow each marquee to have its own text id so they don't clobber each other
  local id = opts.id or "__raid_announce"

  local line_h   = math.ceil(9 * scale)  -- THICK baseline ~9px
  local x        = _screen_w() - margin_right - width
  local baseline = y + padding_y + line_h - 2

  local drawn = D.Text.drawMarqueeText(
    pid,
    id,
    tostring(text or ""),
    baseline,
    font, scale,
    z,
    speed,
    {
      x = x, y = y, width = width, height = height,
      padding_x = padding_x, padding_y = padding_y,
      loops = loops, scale = backdrop_scale,
    }
  )
  return drawn ~= nil and drawn ~= false
end

-- Initialize the renderer before players join, in the caller's Lua environment.
function M.init()
  local D = require("scripts/net-games/displayer/displayer")
  if not (D.Text and D.Text.drawMarqueeText) then
    D:init()
  end
  if not (D.Text and D.Text.drawMarqueeText) then
    error("Displayer marquee API unavailable")
  end
  return D
end

return M
