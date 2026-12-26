-- Exercise the Resolve-side queue using in-memory files and no real timeline.
local files = {["media.mp4"]="video", ["data/backend/video_pauses.py"]="ok", ["data/.venv/bin/python"]="ok"}
local env = setmetatable({
    package = {config="/"}, -- Simulate the shell launcher on every host.
    os = setmetatable({execute=function() return 0 end, remove=function(path) files[path]=nil end}, {__index=os}),
    print = function() end,
    io = {open=function(path,mode)
        if mode=="rb" and not files[path] then return nil end
        return {
            read=function() return files[path] end,
            write=function(_,...) files[path]=table.concat({...}) end,
            close=function() end,
        }
    end},
}, {__index=_G})
local path="media.mp4"
local item = {}
function item:GetMediaPoolItem() return self end
function item:GetClipProperty(k) return k=="FPS" and "30" or path end
function item:GetName() return "clip" end
function item:GetStart() return 0 end
function item:GetEnd() return 300 end
function item:GetDuration() return 300 end
function item:GetSourceStartFrame() return 0 end
function item:GetSourceEndFrame() return 300 end
function item:GetLeftOffset() return 0 end
local timeline = {}
function timeline:GetName() return "Test" end
function timeline:GetSetting() return "30" end
function timeline:GetStartFrame() return 0 end
function timeline:GetEndFrame() return 300 end
function timeline:GetTrackCount(k) return k=="video" and 1 or 0 end
function timeline:GetItemListInTrack() return {item} end
local project = {}
function project:GetCurrentTimeline() return timeline end
function project:GetName() return "Mock" end
function project:IsRenderingInProgress() return self.rendering end
function project:GetRenderFormats() return {QuickTime="mov"} end
function project:GetRenderCodecs() return {H264="H.264"} end
function project:SetCurrentRenderFormatAndCodec() return true end
function project:SetRenderSettings(settings) return settings.ExportVideo==false end
function project:AddRenderJob() return "temporary" end
function project:StartRendering() self.rendering=true;return true end
function project:GetRenderJobStatus(id) assert(id=="temporary");return {JobStatus="Rendering"} end
function project:StopRendering() self.rendering=false end
function project:DeleteRenderJob(id) assert(id=="temporary");self.deleted=true end
env.resolve = {GetProjectManager=function() return {GetCurrentProject=function() return project end} end}
local sv=setfenv(assert(loadfile("resolve_lua/streamer_voice_common.lua")),env)("data")
local opts={video=true,replays=true,track=1,crop="0,0,100,100",corners=true,exclusions={"10,20,20,30"}}
local job=sv.start_checks(opts)
local plan=files[job.run_dir.."/plan.json"]
assert(plan:find('"video"',1,true) and plan:find('"moments"',1,true))
local _,copies=plan:gsub('"10,20,20,30"',"")
assert(copies==2 and sv.poll_checks(job).detail=="Starting")
assert(sv.detach_checks(job) and not files[job.run_dir.."/cancel"])
assert(not pcall(sv.start_checks,opts))
local restored=assert(sv.restore_checks())
assert(restored.context_key==job.context_key and restored.layout==job.layout)
assert(restored.id==job.id and restored.options.exclusions[1]=="10,20,20,30")
assert(restored.options.replays and restored.options.corners and not restored.options.safety)
sv.pause_checks(restored)
assert(files[job.run_dir.."/pause"])
files[job.exit_path]="3"
job=assert(sv.restore_checks())
assert(sv.poll_checks(job).paused)
sv.resume_checks(job)
assert(not files[job.run_dir.."/pause"] and not files[job.exit_path])
assert(not sv.poll_checks(job).paused)
path="gone.mp4"
files[job.exit_path]="0"
local status=sv.poll_checks(job)
assert(status.waiting and status.detail:find("changed") and sv.restore_checks())
sv.cancel_checks(job)
assert(sv.poll_checks(job).cancelled and not sv.restore_checks())
local issues=sv.check_sources(1)
assert(#issues==1 and issues[1].detail:find("offline"))
path="media.mp4"
job=sv.start_checks(opts)
sv.cancel_checks(job)
assert(files[job.run_dir.."/cancel"])
files[job.exit_path]="2"
assert(sv.poll_checks(job).cancelled)
job=sv.start_checks({reactions=true})
assert(not sv.detach_checks(job))
assert(project.rendering and not sv.poll_checks(job).done)
sv.cancel_checks(job)
assert(sv.poll_checks(job).cancelled and not project.rendering and project.deleted)
sv.save_preset("1111111|1|0|1:0,0,100,100:10,20,20,30")
assert(sv.load_preset(false)=="1111111|1|0|1:0,0,100,100:10,20,20,30")
files["data/active_profile.txt"]="Other"
assert(sv.load_preset(false)==nil)

-- A short clip can supply an editor frame even when it cannot contain a hold.
function item:GetDuration() return 30 end
function item:GetSourceEndFrame() return 30 end
function timeline:GetStartTimecode() return "00:00:00:00" end
timeline.GetCurrentTimecode = timeline.GetStartTimecode
assert(sv.check_sources(1)[1].detail:find("Too short"))
function env.os.execute(command)
    if command:find("--preview-at", 1, true) then
        local dir = assert(command:match("'([^']+)/preview.png'"))
        assert(files[dir.."/video.json"]:find("media.mp4", 1, true))
        files[dir.."/preview.png"] = "png"
        files[dir.."/preview.txt"] = "720 405 playhead"
    end
    return 0
end
local frame = sv.video_preview(1)
assert(frame.playhead and frame.width == 720 and frame.height == 405)
frame.cleanup()
print("Queue stages, profile presets, offline media, stale results and cancellation passed")
