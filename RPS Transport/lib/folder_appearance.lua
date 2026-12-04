-- @noindex
local M = {}

local section, key = "StudioGraphiteConsole.FolderAnnex", "appearance"
M.sources = {
  {id = "theme", label = "Follow current theme"},
  {id = "graphite", label = "Graphite", color = 0x4b9fa6},
  {id = "amethyst", label = "Amethyst", color = 0xa78bfa},
  {id = "ember", label = "Ember", color = 0xe8914c},
  {id = "volt", label = "Volt", color = 0xa8ce47},
  {id = "rose-quartz", label = "Rose Quartz", color = 0xd982a9},
  {id = "cobalt", label = "Cobalt", color = 0x779bf2},
  {id = "custom", label = "Custom"},
}

local sourceIndex, themeAccents = {}, {}
for index, source in ipairs(M.sources) do
  sourceIndex[source.id] = index
  if source.color then themeAccents[source.label:lower()] = source.color end
end

local function themeAccent(path)
  local filename = ((path or ""):match("[^/\\]+$") or ""):lower()
  local edition = filename:match("^studio graphite console %- (.+)%.reaperthemezip$")
    or filename:match("^studio graphite console %- (.+)%.reapertheme$")
  return themeAccents[edition] or themeAccents.graphite
end

function M.read(r, path)
  local stored = r.GetExtState(section, key)
  local mode, source, custom = stored:match("^([01])|([%l%-]+)|(%x%x%x%x%x%x)$")
  return tonumber(mode) or 0, sourceIndex[source] or 1, custom and tonumber(custom, 16) or themeAccent(path)
end

function M.write(r, mode, source, custom)
  r.SetExtState(section, key, ("%d|%s|%06X"):format(mode, M.sources[source].id, custom), true)
end

function M.activeAccent(r, path)
  local mode, index, custom = M.read(r, path)
  if mode == 0 then return end
  local source = M.sources[index]
  if source.id == "custom" then return custom end
  return source.color or themeAccent(path)
end

return M
