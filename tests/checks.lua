-- Exercise the Resolve-side queue using in-memory files and no real timeline.
local files = {["media.mp4"]="video", ["data/backend/video_pauses.py"]="ok", ["data/.venv/bin/python"]="ok"}
local env = setmetatable({
    jit = {os="OSX"}, -- Exercise the macOS dialog even on Linux CI.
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
assert(copies==1 and plan:find("--samples%-in") and plan:find("--samples%-out") and sv.poll_checks(job).detail=="Starting")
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

function item:GetDuration() return 300 end
function item:GetSourceEndFrame() return 300 end
function timeline:GetMarkInOut() return {video={["in"]=30,out=119}} end
opts.range=true
job=sv.start_checks(opts)
local manifest=files[job.run_dir.."/video.json"]
assert(manifest:find('"timeline_start":0.000000000,"source_offset":1.000000000,"duration":3.000000000',1,true))
local restored=sv.restore_checks()
assert(restored.region.start==1 and restored.region.duration==3)
files[job.run_dir.."/holds.tsv"]="# scanned\t1\n0.25\t2.75\n"
files[job.run_dir.."/moments.tsv"]="0.5\t2\tReplay\t1\tEarlier\n"
files[job.exit_path]="0"
local result=sv.poll_checks(restored)
assert(result.done and #result.rows==2 and result.rows[1].start==1.5 and result.rows[2].finish==3.75)
local rows={{start=1,finish=3},{start=2,finish=5},{start=7,finish=8}}
local cuts,n=sv.edit_ranges(rows,30,300,false)
assert(#cuts==2 and n==150 and cuts[1].start_frame==210 and cuts[2].end_frame==150)
cuts,n=sv.edit_ranges(rows,30,300,true)
assert(#cuts==3 and n==150 and cuts[1].start_frame==240 and cuts[3].end_frame==30)
assert(not pcall(sv.edit_ranges,{},30,300,true))
assert(not pcall(sv.edit_ranges,{{start=0,finish=10}},30,300,false))
print("Range mapping, restored scans and reverse edit plans passed")

cuts,n=sv.edit_ranges({{start=1079.15,finish=1081.75}},60,725262,false)
assert(cuts[1].start_frame==64749 and n==156)
cuts,n=sv.edit_ranges({{start=1078,finish=1079.15}},60,725262,true)
assert(cuts[1].start_frame==64749 and n==725262-69)

-- Simulate three source clips on V1 and A1. Only the duplicate can be edited.
local confirm, fault, copy, deleted, busy = true, nil, nil, nil, true
env.io.popen=function(command)
    assert(command:find("display dialog",1,true) and not command:find("[Source]",1,true))
    return {read=function() return confirm and "Apply" or "Cancel" end, close=function() end}
end
function env.resolve:OpenPage(page) return page=="edit" end
function project:GetCurrentTimeline() return self.active or timeline end
function project:SetCurrentTimeline(t) self.active=t;return true end
local media={GetUniqueId=function() return "timeline-media" end}
local pool={}
function project:GetMediaPool() return pool end
function timeline:GetMediaPoolItem() return media end
function timeline:GetSelectedClips() error("Selections must not matter") end
function timeline:GetIsTrackLocked(kind) return fault=="locked" and kind=="audio" end
function timeline:GetTrackCount(k) return k=="video" and (self.temp and 2 or 1) or k=="audio" and 1 or 0 end
local function clip(a,b,left)
    return setmetatable({
        GetStart=function() return a end, GetEnd=function() return b end,
        GetDuration=function() return b-a end, GetLeftOffset=function() return left end,
        GetSourceStartFrame=function() return left end, GetSourceEndFrame=function() return left+b-a end,
        GetFusionCompCount=function() return 0 end, GetMediaPoolItem=function() return item end,
    },{__index=item})
end
function timeline:GetItemListInTrack(kind,track)
    if track==2 then assert(self.temp);return self.temp end
    if self.span==240 then return {clip(0,30,0),clip(30,240,90)} end
    if self.span==255 then
        local left = fault=="offset" and kind=="audio" and 91 or 90
        return {clip(0,30,0),clip(30,45,30),clip(45,255,left)}
    end
    return {clip(0,30,0),clip(30,90,30),clip(90,300,90)}
end
function timeline:DuplicateTimeline(name)
    copy = setmetatable({span=300,markers={
        [3]={name="before",duration=1},[50]={name="removed",duration=2},
        [40]={name="spanning",duration=60},[95]={name="after",duration=2}
    }},{__index=self})
    function copy:GetName() return name end
    function copy:GetEndFrame() return self.span end
    function copy:GetMarkers()
        local result={}
        for k,v in pairs(self.markers) do result[k]=v end
        return result
    end
    function copy:DeleteMarkerAtFrame(frame) self.markers[frame]=nil;return true end
    function copy:AddMarker(frame,color,label,note,length) self.markers[frame]={label,length};return true end
    function copy:AddTrack(kind) assert(kind=="video");self.temp={};return true end
    function copy:DeleteTrack(kind,index)
        assert(kind=="video" and index==2 and #self.temp==0)
        self.temp=nil
        return true
    end
    function copy:DeleteClips(items,ripple)
        assert(project.active==copy and ripple)
        if self.temp then
            assert(items==self.temp and #items==1)
            self.temp={}
            self.span=255
        else
            assert(#items==2 and items[1]:GetStart()==30)
            self.span=240
        end
        return true
    end
    return copy
end
function pool:AppendToTimeline(clips)
    local c=clips[1]
    assert(#clips==1 and project.active==copy and c.mediaPoolItem==media and c.mediaType==1)
    assert(c.trackIndex==2 and c.startFrame==0 and c.endFrame==45 and c.recordFrame==45)
    local temp=clip(45,90,0)
    function temp:GetMediaPoolItem() return media end
    if fault~="append" then copy.temp={temp} end
    return {temp}
end
function pool:DeleteTimelines(items)
    assert(project.active==timeline and #items==1 and items[1]==copy)
    if busy then busy=false;return false end
    deleted=copy
    return true
end
job=sv.start_checks(opts)
sv.cancel_checks(job)
files[job.exit_path]="2"
assert(sv.poll_checks(job).cancelled)
local selected={{start=1,finish=3,kind="Transcript",layout=job.layout,key=job.context_key}}
assert(not pcall(sv.edit_copy,{{start=1,finish=3,kind="Transcript",layout="old",key=job.context_key}},"Text"))
confirm=false
sv.edit_copy(selected,"Text")
assert(not copy)
confirm=true
local result=sv.edit_copy(selected,"Text")
assert(result==copy and result.span==240 and timeline:GetEndFrame()==300)
project.active=timeline
selected[1].start=1.5
result=sv.edit_copy(selected,"Text")
assert(result==copy and project.active==copy and copy.span==255 and not copy.temp)
assert(copy.markers[3][1]=="before" and copy.markers[40][2]==15 and copy.markers[50][1]=="after")
project.active=timeline
for mode,reason in pairs({offset="Unexpected edit on audio",locked="Unlock audio",append="temporary range clip"}) do
    fault=mode
    local ok,why=pcall(sv.edit_copy,selected,"Text")
    assert(not ok and tostring(why):find(reason),tostring(why))
    assert(project.active==timeline and deleted==copy)
end
print("Whole and partial ripple edits, editable tracks, markers, locks and rollback passed")
