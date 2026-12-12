-- ClipTimbre launcher for DaVinci Resolve.
-- GNU AGPL version 3 only. See LICENSE and LICENSE-RESOLVE-EXCEPTION.md.

local PATH_SEP = package.config:sub(1, 1)
local IS_WINDOWS = PATH_SEP == "\\"
local home = IS_WINDOWS and (os.getenv("USERPROFILE") or os.getenv("HOME") or "") or (os.getenv("HOME") or os.getenv("USERPROFILE") or "")
local data_dir = os.getenv("STREAMER_VOICE_DATA_DIR") or home .. "/.streamer_voice"
local function open_panel()
    local panel = assert(loadfile(data_dir .. "/resolve/panel.lua"))
    panel(data_dir)
end

local ok, problem = xpcall(open_panel, debug.traceback)
if not ok then error(problem, 0) end
