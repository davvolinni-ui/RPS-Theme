-- @noindex
local r = reaper
local mode, toolbarCommand = ...
local tcp = mode == "tcp"
local title = tcp and "Studio Graphite Console - TCP Folder Annex" or "Studio Graphite Console - Mixer Folder Footer"
local parameterName = tcp and "tcpFolderAnnex" or "mcpFolderFooter"
local themeName = "studio graphite console"
local foot, recess = 4, 4
local mixerContentMin = 240 -- Leave the compact mixer's full native strip height available.
local folderLineGap = 3
local sharedCornerStretch = 2

if not ((tcp or r.BR_Win32_GetMixerHwnd) and r.JS_Composite and r.JS_LICE_CreateBitmap and r.JS_Window_InvalidateRect) then
  r.MB("This footer uses the SWS and js_ReaScriptAPI extensions.", title, 0)
  return
end

local scriptPath = debug.getinfo(1, "S").source:sub(2)
local scriptFolder = scriptPath:match("^(.*[/\\])") or ""
local loadAppearance = loadfile(scriptFolder .. "lib/folder_appearance.lua")
  or loadfile(scriptFolder .. "RPS Transport/lib/folder_appearance.lua")
local folderAppearance = loadAppearance and loadAppearance()

local function activeTheme(path)
  -- REAPER can report the inner theme filename when restoring a packaged theme.
  local filename = (path or ""):match("[^/\\]+$")
  if not filename then return false end
  local lower = filename:lower()
  local name = lower:match("^(.*)%.reaperthemezip$") or lower:match("^(.*)%.reapertheme$")
  return name == themeName or name == themeName .. " - amethyst" or name == themeName .. " - ember"
    or name == themeName .. " - volt" or name == themeName .. " - rose quartz" or name == themeName .. " - cobalt"
end

local parameterIndex
local function getParameter()
  if parameterIndex then
    local name, _, value = r.ThemeLayout_GetParameter(parameterIndex)
    if name == parameterName then return parameterIndex, value end
    parameterIndex = nil
  end
  local index = 0
  while true do
    local name, _, value = r.ThemeLayout_GetParameter(index)
    if not name or name == "" then return end
    if name == parameterName then
      parameterIndex = index
      return index, value
    end
    index = index + 1
  end
end

local handle, attachedMixer, frontFrame, spareFrame
local viewportWidth, viewportHeight, resizeUntil = nil, nil, 0
local updateInterval = 1 / 30
local clipChildrenStyle = 0x02000000 -- WS_CLIPCHILDREN
local childRows, clipsChildren, ownsClipStyle, childWindowsFailed = {}, false, false, false
local canUseChildWindows = r.GetOS():match("^Win") and r.JS_Window_Create and r.JS_Window_Destroy
  and r.JS_Window_GetLong and r.JS_Window_SetLong and r.JS_Window_SetPosition and r.JS_Window_Update

local function destroyChildRow(row)
  if r.JS_Window_IsWindow(row.window) then
    if row.bitmap then r.JS_Composite_Unlink(row.window, row.bitmap, false) end
    r.JS_Window_Destroy(row.window)
  end
  if row.bitmap then r.JS_LICE_DestroyBitmap(row.bitmap) end
  if row.spare then r.JS_LICE_DestroyBitmap(row.spare) end
end

local function clearChildRows()
  for _, row in pairs(childRows) do destroyChildRow(row) end
  childRows = {}
  if ownsClipStyle and handle and r.JS_Window_IsWindow(handle) then
    local style = r.JS_Window_GetLong(handle, "STYLE")
    r.JS_Window_SetLong(handle, "STYLE", style & ~clipChildrenStyle)
  end
  clipsChildren, ownsClipStyle = false, false
end

local function clear()
  clearChildRows()
  childWindowsFailed = false
  local validHandle = handle and r.JS_Window_IsWindow(handle)
  if frontFrame then
    if validHandle then
      r.JS_Composite_Unlink(handle, frontFrame.bitmap, true)
    end
    r.JS_LICE_DestroyBitmap(frontFrame.bitmap)
    frontFrame = nil
  end
  if spareFrame then
    r.JS_LICE_DestroyBitmap(spareFrame.bitmap)
    spareFrame = nil
  end
end

local function resetViewport()
  viewportWidth, viewportHeight, resizeUntil = nil, nil, 0
end

local function findDisplay(mixer)
  local _, children = r.JS_Window_ListAllChild(mixer)
  for address in (children or ""):gmatch("[^,]+") do
    local child = r.JS_Window_HandleFromAddress(address)
    if r.JS_Window_GetClassName(child) == (tcp and "REAPERTCPDisplay" or "REAPERMCPDisplay")
        and (tcp or r.JS_Window_GetTitle(child) == "") then
      return child
    end
  end
end

local function setFooter(size)
  local index, old = getParameter()
  if not index then return false end
  if old ~= size then
    if not tcp and old > size and (frontFrame or next(childRows)) then clear() end
    r.ThemeLayout_SetParameter(index, size, false)
    r.ThemeLayout_RefreshAll()
    return false
  end
  return true
end

local function pixel(red, green, blue)
  return 0xFF000000 | (red << 16) | (green << 8) | blue
end

local annexBackground = pixel(25, 27, 28)
local folderFill = pixel(43, 44, 46)

local function linearChannel(channel)
  local srgb = channel / 255
  if srgb <= 0.04045 then return srgb / 12.92 end
  return ((srgb + 0.055) / 1.055) ^ 2.4
end

local function luminance(red, green, blue)
  return 0.2126 * linearChannel(red) + 0.7152 * linearChannel(green) + 0.0722 * linearChannel(blue)
end

-- The fill is lighter than the surrounding annex, so use it as the contrast reference.
local minimumLuminance = 2.5 * (luminance(43, 44, 46) + 0.05) - 0.05

local function readableColor(red, green, blue)
  if luminance(red, green, blue) >= minimumLuminance then return pixel(red, green, blue) end

  local low, high = 0, 256
  while high - low > 1 do
    local lift = (low + high) // 2
    local liftedRed = red + ((255 - red) * lift + 128) // 256
    local liftedGreen = green + ((255 - green) * lift + 128) // 256
    local liftedBlue = blue + ((255 - blue) * lift + 128) // 256
    if luminance(liftedRed, liftedGreen, liftedBlue) >= minimumLuminance then
      high = lift
    else
      low = lift
    end
  end
  return pixel(red + ((255 - red) * high + 128) // 256,
    green + ((255 - green) * high + 128) // 256,
    blue + ((255 - blue) * high + 128) // 256)
end

local function trackColor(track)
  local nativeColor = r.GetTrackColor(track)
  if nativeColor == 0 then return pixel(101, 110, 114) end
  return readableColor(r.ColorFromNative(nativeColor))
end

local function accentFolderColors(accent, levels, maxDepth)
  local red, green, blue = (accent >> 16) & 255, (accent >> 8) & 255, accent & 255
  -- Reach ReaSpect's 40% endpoint across at least two steps from the selected color.
  local intervals = math.max(2, maxDepth - 1)
  local shades, colors = {}, {}
  for depth = 1, maxDepth do
    local tint = 0.40 * (depth - 1) / intervals
    shades[depth] = pixel(
      math.floor(red + (255 - red) * tint + 0.5),
      math.floor(green + (255 - green) * tint + 0.5),
      math.floor(blue + (255 - blue) * tint + 0.5))
  end
  for track, depth in pairs(levels) do colors[track] = shades[depth] end
  return colors
end

local function tcpTrackY(track, screenTop, flippedY)
  if flippedY then return r.GetMediaTrackInfo_Value(track, "I_TCPY") end
  return r.GetMediaTrackInfo_Value(track, "I_TCPSCREENY") - screenTop
end

local function collectRows(screenLeft, screenTop, flippedY, accent)
  local rows, depth, hasVisibleTracks = {}, 0, false
  local shortestStrip = math.huge
  local levels = accent and {}
  local projectDepth, maxDepth = 0, 0
  for index = 0, r.CountTracks(0) - 1 do
    local track = r.GetTrack(0, index)
    local folderChange
    if levels then
      -- Walk the project order so hidden tracks count equally in both annexes.
      folderChange = r.GetMediaTrackInfo_Value(track, "I_FOLDERDEPTH")
      projectDepth = math.max(0, projectDepth + folderChange)
      if folderChange > 0 then
        levels[track] = projectDepth
        maxDepth = math.max(maxDepth, projectDepth)
      end
    end
    if r.IsTrackVisible(track, not tcp) then
      hasVisibleTracks = true
      local height = r.GetMediaTrackInfo_Value(track, tcp and "I_TCPH" or "I_MCPH")
      local width = tcp and 1 or r.GetMediaTrackInfo_Value(track, "I_MCPW")
      if width > 0 and height > 0 then
        local x, bottom
        if tcp then
          x = tcpTrackY(track, screenTop, flippedY)
          width = math.max(height, r.GetMediaTrackInfo_Value(track, "I_WNDH"))
          bottom = 0
        else
          local screenX = r.GetMediaTrackInfo_Value(track, "I_MCPSCREENX")
          x = screenX - screenLeft
          bottom = r.GetMediaTrackInfo_Value(track, "I_MCPY") + height
          shortestStrip = math.min(shortestStrip, height)
        end
        local ancestors = {}
        if (folderChange or r.GetMediaTrackInfo_Value(track, "I_FOLDERDEPTH")) > 0 then ancestors[1] = track end
        local parent = r.GetParentTrack(track)
        while parent do
          -- REAPER can still show compressed child rows under a fully collapsed TCP folder.
          if tcp and r.GetMediaTrackInfo_Value(parent, "I_FOLDERCOMPACT") == 2 then ancestors = {} end
          table.insert(ancestors, 1, parent)
          parent = r.GetParentTrack(parent)
        end
        depth = math.max(depth, #ancestors)
        local row = rows[bottom]
        if not row then
          row = {}
          rows[bottom] = row
        end
        row[#row + 1] = { left = x, right = x + width, ancestors = ancestors }
      end
    end
  end
  return rows, depth, hasVisibleTracks, shortestStrip, levels and accentFolderColors(accent, levels, maxDepth)
end

local function cornerInset(radius, offset, stretch)
  return math.floor((radius - math.sqrt(radius * radius - (offset + 0.5) ^ 2)) * (stretch or 1) + 0.5)
end

local function fillShape(fill, left, top, right, height, radius, color, rightRadius)
  local width = right - left
  if width < 1 or height < 1 then return end
  radius = math.min(radius, height, math.floor(width / 2))
  local rightStretch = rightRadius and sharedCornerStretch or 1
  rightRadius = math.min(radius, rightRadius or radius)
  if height > radius then
    fill(left, top, width, height - radius, color)
  end
  for offset = 0, radius - 1 do
    local leftInset = cornerInset(radius, offset)
    local rightOffset = offset - radius + rightRadius
    local rightInset = rightRadius == radius and rightStretch == 1 and leftInset
      or rightOffset >= 0 and math.min(width - leftInset - 1, cornerInset(rightRadius, rightOffset, rightStretch)) or 0
    fill(left + leftInset, top + height - radius + offset, width - leftInset - rightInset, 1, color)
  end
end

local function makePlan(rows, viewportWidth, viewportHeight, height, depth, fixedSurfaces, folderColors)
  local plan = {}
  for bottom, tracks in pairs(rows) do
    -- TCP tracks share a synthetic row at key zero. Their viewport culling
    -- happens along the span axis below, before the row is rotated for painting.
    local top = tcp and 0 or bottom - height
    if tcp or (top < viewportHeight and bottom > 0) then
      table.sort(tracks, function(a,b) return a.left < b.left end)
      local spans = {}
      local parentEnds = {}
      for tier = 1, depth do
        local tierSpans = {}
        local previous
        for _, strip in ipairs(tracks) do
          local owner = strip.ancestors[tier]
          if owner and previous and previous.owner == owner and (tcp or strip.left <= previous.right + 1) then
            previous.right = math.max(previous.right, strip.right)
          elseif owner then
            previous = {owner = owner, left = strip.left, right = strip.right, tier = tier}
            tierSpans[#tierSpans + 1] = previous
          else
            previous = nil
          end
        end
        local tierEnds = {}
        for _, span in ipairs(tierSpans) do
          span.joinsParentEnd = parentEnds[span.right]
          tierEnds[span.right] = true
          spans[#spans + 1] = span
        end
        parentEnds = tierEnds
      end
      local visible, left, right = {}, viewportWidth, 0
      for _, span in ipairs(spans) do
        if span.right > 0 and span.left < viewportWidth then
          span.color = folderColors and folderColors[span.owner] or trackColor(span.owner)
          visible[#visible + 1] = span
          left = math.min(left, span.left)
          right = math.max(right, span.right)
        end
      end
      if fixedSurfaces then
        -- The native row owns a stationary surface, even when its spans scroll offscreen.
        plan[#plan + 1] = {left = 0, top = top, width = viewportWidth, height = height, spans = visible}
      elseif #visible > 0 then
        left, right = math.max(0, left), math.min(viewportWidth, right)
        plan[#plan + 1] = {left = left, top = top, width = right - left, height = height, spans = visible}
      end
    end
  end
  table.sort(plan, function(a,b) return a.top < b.top end)
  return plan
end

local function tierWeight(tier, scale)
  return math.floor(math.max(2, foot - (tier - 1) * 4 / 3) * scale + 0.5)
end

local function tierOffset(tier, scale)
  local steps = tier - 1
  -- Keep the background gap constant even when the strokes have different weights.
  local thin = tierWeight(3, scale)
  local offset = steps * (thin + math.floor(folderLineGap * scale))
  if steps > 0 then offset = offset + tierWeight(1, scale) - thin end
  if steps > 1 then offset = offset + tierWeight(2, scale) - thin end
  return offset
end

local function paintRow(frame, row, scale)
  local gap = math.max(1, math.floor(scale + 0.5))
  local top = tcp and 0 or row.top - frame.top
  local function fill(x, y, w, h, color)
    if tcp then x, y, w, h = row.width - y - h, x, h, w end
    r.JS_LICE_FillRect(frame.bitmap, x, y, w, h, color, 1, "COPY")
  end
  for _, span in ipairs(row.spans) do
    local offset = tcp and frame.top or frame.left
    local x1 = span.left - offset + gap
    local x2 = span.right - offset - gap
    local depthOffset = tierOffset(span.tier, scale)
    local h = (tcp and row.width or row.height) - depthOffset
    local weight = tierWeight(span.tier, scale)
    local innerRight = x2 - gap
    -- The parent's closing stroke supplies the return wherever both folders end together.
    local joined = span.joinsParentEnd
    fillShape(fill, x1, top, joined and innerRight or x2, h, math.floor(6 * scale + 0.5),
      span.color, joined and weight or nil)
    fillShape(fill, x1 + gap, top, innerRight, h - weight, math.floor(5 * scale + 0.5),
      folderFill, joined and 0 or nil)
    if joined then
      -- Curl into the common return without filling the gap to the next line.
      local nextOffset = tierOffset(span.tier + 1, scale)
      local radius = math.min(weight, nextOffset - depthOffset - weight, h - weight, innerRight - x1)
      for offset = 0, radius - 1 do
        local inset = math.min(innerRight - x1, cornerInset(radius, offset, sharedCornerStretch))
        if inset > 0 then fill(innerRight - inset, top + h - weight - radius + offset, inset, 1, span.color) end
      end
    end
  end
end

local function buildFrame(plan, scale)
  if #plan == 0 then return end
  local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
  local parts = {scale}
  for _, row in ipairs(plan) do
    left = math.min(left, row.left)
    top = math.min(top, row.top)
    right = math.max(right, row.left + row.width)
    bottom = math.max(bottom, row.top + row.height)
    parts[#parts + 1] = table.concat({row.left, row.top, row.width, row.height}, ":")
    for _, span in ipairs(row.spans) do
      parts[#parts + 1] = table.concat({span.left, span.right, span.tier, span.color, span.joinsParentEnd and 1 or 0}, ":")
    end
  end
  return {left = left, top = top, width = right - left, height = bottom - top,
    signature = table.concat(parts, ";")}
end

local function repaintComposite(plan, scale)
  local frame, previous = buildFrame(plan, scale), frontFrame
  if not frame and not previous then return end
  if frame and previous and frame.signature == previous.signature then return end

  if frame then
    if spareFrame and (spareFrame.bitmapWidth < frame.width or spareFrame.bitmapHeight < frame.height) then
      r.JS_LICE_DestroyBitmap(spareFrame.bitmap)
      spareFrame = nil
    end
    -- Leave room in the backing bitmap for small size changes during a drag.
    frame.bitmapWidth = spareFrame and spareFrame.bitmapWidth or math.ceil(frame.width / 64) * 64
    frame.bitmapHeight = spareFrame and spareFrame.bitmapHeight or math.ceil(frame.height / 32) * 32
    frame.bitmap = spareFrame and spareFrame.bitmap
      or r.JS_LICE_CreateBitmap(true, frame.bitmapWidth, frame.bitmapHeight)
    if not frame.bitmap then return end
    spareFrame = nil
    r.JS_LICE_Clear(frame.bitmap, tcp and annexBackground or 0)
    for _, row in ipairs(plan) do paintRow(frame, row, scale) end
    local linked = r.JS_Composite(handle, frame.left, frame.top, frame.width, frame.height,
      frame.bitmap, 0, 0, frame.width, frame.height, false)
    if linked < 1 then
      spareFrame = frame
      return
    end
  end

  if previous then
    r.JS_Composite_Unlink(handle, previous.bitmap, false)
    if spareFrame then r.JS_LICE_DestroyBitmap(spareFrame.bitmap) end
    spareFrame = previous
  end
  frontFrame = frame

  local first, second = frame or previous, previous or frame
  r.JS_Window_InvalidateRect(handle,
    math.min(first.left, second.left), math.min(first.top, second.top),
    math.max(first.left + first.width, second.left + second.width),
    math.max(first.top + first.height, second.top + second.height), false)
end

local function enableChildClipping()
  if clipsChildren then return true end
  local style = r.JS_Window_GetLong(handle, "STYLE")
  if style & clipChildrenStyle ~= 0 then
    clipsChildren = true
  else
    r.JS_Window_SetLong(handle, "STYLE", style | clipChildrenStyle)
    local currentStyle = r.JS_Window_GetLong(handle, "STYLE")
    clipsChildren = currentStyle & clipChildrenStyle ~= 0
    ownsClipStyle = clipsChildren
  end
  return clipsChildren
end

local function repaintChildRow(surface, row, scale, clientHeight)
  local top = math.max(row.top, 0)
  local height = math.min(row.top + row.height, clientHeight) - top
  local parts = {scale, row.width, height, row.top - top, row.height}
  for _, span in ipairs(row.spans) do
    parts[#parts + 1] = table.concat({span.left - row.left, span.right - row.left, span.tier, span.color,
      span.joinsParentEnd and 1 or 0}, ":")
  end
  local signature = table.concat(parts, ";")
  local needsPaint = signature ~= surface.signature

  if needsPaint then
    local bitmap, width, capacity = surface.spare, surface.spareWidth, surface.spareHeight
    if bitmap and (width < row.width or capacity < height) then
      r.JS_LICE_DestroyBitmap(bitmap)
      bitmap = nil
      surface.spare = nil
    end
    if not bitmap then
      width, capacity = math.ceil(row.width / 64) * 64, math.ceil(height / 32) * 32
      bitmap = r.JS_LICE_CreateBitmap(true, width, capacity)
      if not bitmap then return false end
    end
    surface.spare = nil

    -- The dedicated child covers only the footer space reserved by the theme.
    r.JS_LICE_Clear(bitmap, annexBackground)
    paintRow({bitmap = bitmap, left = row.left, top = top}, row, scale)
    local linked = r.JS_Composite(surface.window, 0, 0, row.width, height,
      bitmap, 0, 0, row.width, height, false)
    if linked < 1 then
      r.JS_LICE_DestroyBitmap(bitmap)
      return false
    end
    if surface.bitmap then r.JS_Composite_Unlink(surface.window, surface.bitmap, false) end
    surface.spare, surface.spareWidth, surface.spareHeight = surface.bitmap, surface.bitmapWidth, surface.bitmapHeight
    surface.bitmap, surface.bitmapWidth, surface.bitmapHeight = bitmap, width, capacity
  end

  if surface.left ~= row.left or surface.top ~= top or surface.width ~= row.width or surface.height ~= height then
    if not r.JS_Window_SetPosition(surface.window, row.left, top, row.width, height) then return false end
    surface.left, surface.top, surface.width, surface.height = row.left, top, row.width, height
  end
  if needsPaint then
    r.JS_Window_InvalidateRect(surface.window, 0, 0, row.width, height, false)
    r.JS_Window_Update(surface.window)
    surface.signature = signature
  end
  return true
end

local function repaintChildRows(plan, scale, clientHeight)
  if #plan > 0 and not enableChildClipping() then return false end
  for index, row in ipairs(plan) do
    local surface = childRows[index]
    if not surface or not r.JS_Window_IsWindow(surface.window) then
      if surface then
        destroyChildRow(surface)
        childRows[index] = nil
      end
      -- Create outside the client area so the first visible position has content.
      local window = r.JS_Window_Create("", "StudioGraphiteMixerFooterRow", -1, -1, 1, 1,
        "CHILD,DISABLED", handle)
      if not window then return false end
      surface = {window = window}
      childRows[index] = surface
    end
    if not repaintChildRow(surface, row, scale, clientHeight) then return false end
  end
  for index = #childRows, #plan + 1, -1 do
    destroyChildRow(childRows[index])
    childRows[index] = nil
  end
  return true
end

local function readViewport(window)
  local ok, left, top, right, bottom = r.JS_Window_GetClientRect(window)
  if not ok or right <= left or bottom == top then return end
  -- SWELL reports screen Y from the bottom on macOS. Drawing uses client coordinates.
  return left, top, right - left, math.abs(bottom - top), bottom < top
end

local function draw(now)
  local themePath = r.GetLastColorThemeFile()
  if not activeTheme(themePath) then clear(); resetViewport(); return end
  local mixer = tcp and r.GetMainHwnd() or r.BR_Win32_GetMixerHwnd()
  if not mixer or not r.JS_Window_IsVisible(mixer) then
    clear()
    resetViewport()
    setFooter(0)
    return
  end
  if mixer ~= attachedMixer or not handle or not r.JS_Window_IsWindow(handle) then
    clear()
    resetViewport()
    attachedMixer, handle = mixer, findDisplay(mixer)
  end
  if not handle or not r.JS_Window_IsVisible(handle) then clear(); resetViewport(); setFooter(0); return end
  if not tcp and childWindowsFailed then return end
  local left, top, width, clientHeight, flippedY = readViewport(handle)
  if not width then return end
  local shrinking = viewportHeight and clientHeight < viewportHeight
  if viewportWidth and (width ~= viewportWidth or clientHeight ~= viewportHeight) then
    resizeUntil = now + 0.18
  end
  viewportWidth, viewportHeight = width, clientHeight

  local accent = folderAppearance and folderAppearance.activeAccent(r, themePath)
  local rows, depth, hasVisibleTracks, shortestStrip, folderColors = collectRows(left, top, flippedY, accent)
  if now < resizeUntil and hasVisibleTracks and not next(rows) and (tcp or not shrinking) then return end
  local _, dpi = r.ThemeLayout_GetLayout(tcp and "tcp" or "mcp", -3)
  local dpiScale = (tonumber(dpi) or 256) / 256
  local scale = dpiScale > 1.74 and 2 or dpiScale > 1.34 and 1.5 or 1
  -- Reserve only complete tiers, with enough room left for the track controls.
  local available = tcp and width - 24 * scale
    or math.min(128 * scale, math.min(clientHeight, shortestStrip) - mixerContentMin * scale)
  local firstTier = math.floor((foot + recess) * scale + 0.5)
  local fitted = 0
  while fitted < depth do
    local tier = (fitted + depth + 1) // 2
    if firstTier + tierOffset(tier, scale) <= available then
      fitted = tier
    else
      depth = tier - 1
    end
  end
  local height = depth > 0 and firstTier + tierOffset(depth, scale) or 0
  if not setFooter(height) then return end

  local plan = {}
  if height > 0 then
    if tcp then
      local gutterTop = 0
      if r.GetMasterTrackVisibility() & 1 == 1 then
        local master = r.GetMasterTrack(0)
        gutterTop = math.max(0, tcpTrackY(master, top, flippedY)
          + r.GetMediaTrackInfo_Value(master, "I_WNDH"))
      end
      if gutterTop < clientHeight then
        local vertical = makePlan(rows, clientHeight, 1, height, depth, false, folderColors)[1]
        plan[1] = {left = 0, top = gutterTop, width = height, height = clientHeight - gutterTop,
          spans = vertical and vertical.spans or {}}
      end
    else
      plan = makePlan(rows, width, viewportHeight, height, depth,
        canUseChildWindows and not childWindowsFailed, folderColors)
    end
  end
  if canUseChildWindows and not childWindowsFailed then
    if repaintChildRows(plan, scale, clientHeight) then return end
    clearChildRows()
    childWindowsFailed = true
    if not tcp then setFooter(0); return end
  end
  repaintComposite(plan, scale)
end

if not activeTheme(r.GetLastColorThemeFile()) then
  r.MB("Select Studio Graphite Console in Options > Themes before starting this annex.", title, 0)
  return
elseif not getParameter() then
  r.MB("The active Studio Graphite Console theme is missing the annex setting. Reinstall the updated theme package.", title, 0)
  return
end

if tcp then r.DeleteExtState("StudioGraphiteConsole.Transport", "stateMonitorOwner", false) end
if r.set_action_options then r.set_action_options(1 | 4) end
local _, _, actionSection, actionCommand = r.get_action_context()
local function publishToggle(state)
  if actionCommand and actionCommand > 0 then
    r.SetToggleCommandState(actionSection, actionCommand, state)
    r.RefreshToolbar2(actionSection, actionCommand)
  end
  if toolbarCommand and toolbarCommand > 0 and toolbarCommand ~= actionCommand then
    r.SetToggleCommandState(0, toolbarCommand, state)
    r.RefreshToolbar2(0, toolbarCommand)
  end
end
publishToggle(1)
r.atexit(function()
  publishToggle(0)
  clear()
  if activeTheme(r.GetLastColorThemeFile()) then setFooter(0) end
end)
local nextUpdate = 0
local function run()
  local now = r.time_precise()
  if now >= nextUpdate then
    draw(now)
    nextUpdate = now + updateInterval
  end
  r.defer(run)
end
run()
