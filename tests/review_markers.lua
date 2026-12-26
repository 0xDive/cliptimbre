-- Test the panel's timeline data and playhead actions without running Resolve.
local markers = {
    [0] = {name = "Intro"},
    [30] = {name = "[SV] STREAMER 0.65", duration = 45, note = "cosine similarity: 0.654321"},
    ["120"] = {customData = "streamer_voice_match_v1", duration = 20, color = "Yellow"},
    [240] = {customData = "streamer_voice_pause_v1", duration = 30, note = "proposed cut: 0.750s"},
    [300] = {name = "[SV] LONG PAUSE", note = "review: Long pause\nplan: test"},
    [400] = {customData = "streamer_voice_reference_v1"},
    [500] = {customData = "streamer_voice_youtube_review_v1"},
}
local timeline = {start = "01:00:00:00", fps = "30", position = "01:00:00:00"}
function timeline:GetName() return "Edit" end
function timeline:GetUniqueId() return "edit-1" end
function timeline:GetSetting(key) assert(key == "timelineFrameRate"); return self.fps end
function timeline:GetStartFrame() return 108000 end
function timeline:GetEndFrame() return 111600 end
function timeline:GetStartTimecode() return self.start end
function timeline:GetCurrentTimecode() return self.position end
function timeline:SetCurrentTimecode(tc) self.position = tc; return true end
function timeline:GetMarkers() return markers end

local project = {timeline = timeline, name = "Test"}
function project:GetCurrentTimeline() return self.timeline end
function project:GetName() return self.name end
local manager = {}
function manager:GetCurrentProject() return project end
resolve = {}
function resolve:GetProjectManager() return manager end

-- Suppress notifications and file writes on expected errors.
local env = setmetatable({
    package = {config="/"}, -- Use the mocked shell instead of Win32.
    os = setmetatable({execute = function() end}, {__index = os}),
    io = {open = function() end, popen = function() end},
    print = function() end,
}, {__index = _G})
local sv = setfenv(assert(loadfile("resolve_lua/streamer_voice_common.lua")), env)("test-data")
local snap = sv.get_ui_snapshot()
local voice, pauses = snap.review.matches, snap.review.pauses
assert(#voice == 2 and #pauses == 2)
assert(voice[1].frame == 30 and voice[1].score == 0.654321 and voice[1].duration == 1.5)
assert(voice[1].timecode == "01:00:01:00" and voice[1].finish == "01:00:02:15")
assert(voice[2].frame == 120 and voice[2].score == nil and voice[2].color == "Yellow")
assert(pauses[1].automatic and pauses[1].cut == 0.75)
assert(not pauses[2].automatic and pauses[2].reason == "Long pause")
assert(sv.jump_to_review_marker(snap.context_key, "matches", 120) == "01:00:04:00")
assert(sv.next_streamer() == voice[1].timecode)
assert(sv.previous_streamer() == voice[2].timecode)
assert(sv.next_pause() == pauses[1].timecode)
assert(sv.previous_pause() == pauses[2].timecode)

local before = timeline.position
markers[30] = nil
assert(not pcall(sv.jump_to_review_marker, snap.context_key, "matches", 30))
assert(not pcall(sv.jump_to_review_marker, snap.context_key, "matches", 240))
project.name = "Other project"
assert(not pcall(sv.jump_to_review_marker, snap.context_key, "matches", 120))
assert(timeline.position == before)

timeline.start, timeline.fps = "00:00:00;00", "29.97 DF"
markers = {[1800] = {name = "[SV] STREAMER 0.72"}}
snap = sv.get_ui_snapshot()
assert(snap.review.matches[1].timecode == "00:01:00;02")
assert(snap.review.matches[1].score == 0.72)
assert(sv.jump_to_review_marker(snap.context_key, "matches", 1800) == "00:01:00;02")
project.timeline = nil
snap = sv.get_ui_snapshot()
assert(not snap.has_timeline and #snap.review.matches == 0 and #snap.review.pauses == 0)
print("Marker lists, timecodes, navigation and stale marker checks passed")
