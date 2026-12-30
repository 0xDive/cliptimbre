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
    function copy:SetName(value) name=value; return true end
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

-- Auto edit is explicitly requested and needs no dialog or source marker writes.
fault = nil
env.io.popen = function() error("Unexpected dialog") end
sv.save_auto_preset({mode="clips",count=4})
assert(sv.load_auto_preset().mode=="clips" and sv.load_auto_preset().count=="4")
files["data/active_profile.txt"]="Test"
assert(not sv.load_auto_preset())
assert(not pcall(sv.start_checks,{auto={mode="clips",seconds=10,lead=10}}))
assert(not pcall(sv.start_checks,{auto={mode="full",leave_ms=1500}}))
fault="locked"
assert(not pcall(sv.start_checks,{auto={mode="full"}}))
fault=nil
job=sv.start_checks({auto={mode="full",db=-50},safety=true,voice=true,range=true})
local plan=files[job.run_dir.."/plan.json"]
assert(plan:find("--auto-edit",1,true) and not plan:find('"safety"') and not plan:find('"voice"'))
assert(sv.detach_checks(job))
job=assert(sv.restore_checks())
assert(job.options.auto.db==-50 and job.options.auto.mode=="full")
files[job.run_dir.."/moments.tsv"]="0\t2\tCut\t0\tQuiet audio\n"
files[job.exit_path]="0"
files["data/active_profile.txt"]="Another"
assert(sv.poll_checks(job).waiting)
files["data/active_profile.txt"]="Test"
status=sv.poll_checks(job)
assert(status.done and status.rows[1].start==1 and status.rows[1].finish==3)
path="other.mp4"
assert(not pcall(sv.build_auto_edit,job,status.rows))
path="media.mp4"
assert(sv.build_auto_edit(job,status.rows):find("Full video created"))
assert(project.active==copy and copy.span==240)
project.active=timeline
job=sv.start_checks({auto={mode="full",still=1},track=1,crop="0,0,100,100",exclusions={}})
plan=files[job.run_dir.."/plan.json"]
assert(plan:find("--samples%-in") and plan:find("--samples%-out") and not plan:find("--highlights"))
files[job.run_dir.."/moments.tsv"]="\n"
files[job.exit_path]="0"
status=sv.poll_checks(job)
assert(sv.build_auto_edit(job,status.rows):find("No copy created") and project.active==timeline)
job=sv.start_checks({auto={mode="clips",replays=1},track=1,crop="0,0,100,100",exclusions={}})
plan=files[job.run_dir.."/plan.json"]
assert(plan:find("--highlights") and plan:find("--replays") and plan:find("--samples%-in"))
files[job.exit_path]="0"
sv.cancel_checks(job)
assert(sv.poll_checks(job).cancelled and project.active==timeline)
print("Auto edit settings, In/Out, cancellation, stale input and quiet cuts passed")

-- Keep arbitrary parts of a single A/V clip and check the source offsets after ripple.
local copies={}
local duplicate=timeline.DuplicateTimeline
function timeline:GetItemListInTrack(kind,track)
    if track==2 then return self.temp end
    return self.pieces or {clip(0,300,0)}
end
function timeline:DuplicateTimeline(name)
    assert(self==timeline and project.active==timeline)
    local result=duplicate(self,name)
    copies[#copies+1]=result
    function result:DeleteClips(items,ripple)
        assert(project.active==self and ripple and items==self.temp)
        local a,b=items[1]:GetStart(),items[1]:GetEnd()
        local pieces={}
        for _,old in ipairs(self:GetItemListInTrack("video",1)) do
            local x,y,left=old:GetStart(),old:GetEnd(),old:GetLeftOffset()
            if x<a then pieces[#pieces+1]=clip(x,math.min(a,y),left) end
            if y>b then
                local first=math.max(b,x)
                pieces[#pieces+1]=clip(first-b+a,y-b+a,left+first-x)
            end
        end
        self.span,self.temp,self.pieces=self.span-(b-a),{},pieces
        return true
    end
    return result
end
function pool:AppendToTimeline(clips)
    local c=clips[1]
    local temp=clip(c.recordFrame,c.recordFrame+c.endFrame,0)
    function temp:GetMediaPoolItem() return media end
    copy.temp={temp}
    return copy.temp
end
for _,mode in ipairs({"clips","reel"}) do
    project.active=timeline
    job=sv.start_checks({auto={mode=mode,seconds=5,lead=1,count=2}})
    files[job.run_dir.."/moments.tsv"]="0\t4\tHighlight\t1\tA\n5\t9\tHighlight\t1\tB\n"
    files[job.exit_path]="0"
    status=sv.poll_checks(job)
    assert(status.done and #status.rows==2)
    sv.build_auto_edit(job,status.rows)
    if mode=="clips" then
        assert(#copies==2 and copies[1].span==120 and copies[2].span==120)
        assert(copies[1].pieces[1]:GetLeftOffset()==0 and copies[2].pieces[1]:GetLeftOffset()==150)
    else
        assert(#copies==3 and copy.span==240 and #copy.pieces==2 and copy.pieces[2]:GetLeftOffset()==150)
    end
end
project.active=timeline
files["data/backend/analyze.py"]="ok"
files["data/state.txt"]="timeline_id=Test\nfps=30\nreference_seconds=1\nreference_duration_seconds=2\n"
job=sv.start_checks({auto={mode="voice",before_ms=500,after_ms=1000},range=true})
assert(not files[job.run_dir.."/plan.json"]:find('"moments"'))
local open=env.io.open
function env.io.open(name,mode)
    if name==job.run_dir.."/result.tsv" then
        return {lines=function() return ("0.1\t0.5\t.8\t.75\t5\n1.4\t2.7\t.7\t.6\t3\n"):gmatch("[^\n]+") end,close=function() end}
    end
    return open(name,mode)
end
files[job.exit_path]="0"
status=sv.poll_checks(job)
assert(status.rows[1].start==1 and status.rows[2].finish==4)
sv.build_auto_edit(job,status.rows)
assert(copy.span==90 and #copy.pieces==1 and copy.pieces[1]:GetLeftOffset()==30)
assert(timeline:GetEndFrame()==300 and not files["data/latest_result.json"])
print("Separate clips from the original, chronological reel and padded voice copy passed")

env.io.open=open
project.active=timeline
fault="locked"
files["data/latest_ad_safety.json"]="prior report"
job=sv.start_checks({auto={mode="clips",exact=1},query="007",review=true,range=true})
plan=files[job.run_dir.."/plan.json"]
assert(plan:find("--transcript-only",1,true) and plan:find("--clip-transcript",1,true))
assert(not plan:find("--terms",1,true) and not plan:find("--voice-report",1,true))
assert(job.options.auto.context==1 and sv.detach_checks(job))
job=assert(sv.restore_checks())
assert(job.options.auto.query=="007" and job.options.auto.review==1 and job.options.auto.exact==1)
files[job.run_dir.."/moments.tsv"]="0.25\t2.75\tHighlight\t1\tPhrase · 007\n"
files[job.exit_path]="0"
status=sv.poll_checks(job)
assert(status.done and status.rows[1].start==37/30 and status.rows[1].finish==113/30)
assert(status.rows[1].detail=="Phrase · 007" and project.active==timeline)
assert(files["data/latest_ad_safety.json"]=="prior report" and not pcall(sv.build_auto_edit,job,status.rows))
fault=nil
job=sv.start_checks({auto={mode="clips",seconds=5,lead=2},review=true})
files[job.run_dir.."/moments.tsv"]="1.0167\t6.0167\tHighlight\t1\tStory\n"
files[job.exit_path]="0"
status=sv.poll_checks(job)
assert(status.rows[1].start==31/30 and status.rows[1].finish==181/30)
local _,removed=sv.edit_ranges(status.rows,30,300,true,true)
assert(removed==150)
for _,mode in ipairs({0,3,4}) do
    job=sv.start_checks({auto={mode="reel",context=mode},query='Слова "вслух"',review=true})
    plan=files[job.run_dir.."/plan.json"]
    assert((plan:find("--transcript-only",1,true)~=nil)==(mode~=0))
    assert((plan:find("Слова",1,true)~=nil)==(mode~=0))
    assert((plan:find("--reply-evidence",1,true)~=nil)==(mode==4))
    assert((plan:find("--voice-report",1,true)~=nil)==(mode==4))
    files[job.exit_path]="0"
    sv.cancel_checks(job)
    assert(sv.poll_checks(job).cancelled)
end
print("Context clips, transcript isolation, review on locked tracks and voice reply plans passed")

for _,strict in ipairs({0,1}) do
    job=sv.start_checks({auto={mode="reel",context=5,youtube_voice=strict,replays=1,exact=2},
        range=true,review=true,query="шоколад",track=1,crop="5,5,90,90",exclusions={"10,10,20,20"}})
    plan=files[job.run_dir.."/plan.json"]
    assert(plan:find('"--youtube"',1,true) and not plan:find('"--replays"',1,true))
    assert(plan:find('"--samples-in"',1,true) and plan:find('"--samples-out"',1,true))
    assert(plan:find('"--crop","5,5,90,90"',1,true) and plan:find('"--exclude","10,10,20,20"',1,true))
    assert((plan:find("--voice-report",1,true)~=nil)==(strict==1))
    assert(sv.detach_checks(job))
    job=assert(sv.restore_checks())
    assert(job.options.auto.exact==2 and job.options.auto.youtube_voice==strict)
    files[job.run_dir.."/moments.tsv"]="0.25\t2.75\tHighlight\t1\tPlayer pause · 1.500 · Food · Реплика\n"
    files[job.exit_path]="0"
    status=sv.poll_checks(job)
    assert(status.done and status.rows[1].trigger==2.5 and status.rows[1].detail=="Player pause · Food · Реплика")
    assert(project.active==timeline and files["data/latest_ad_safety.json"]=="prior report")
end
print("YouTube clip plans, crop, visual search, speaker filter and In/Out trigger passed")

-- Full watches need neither a transcript nor a render. A watch can occupy
-- the entire source, in which case we still return an editable copy.
assert(not pcall(sv.start_checks,{auto={mode="youtube",watch_min=0}}))
assert(not pcall(sv.start_checks,{auto={mode="youtube"},webcam="0,0,100,100"}))
job=sv.start_checks({auto={mode="youtube",watch_min=5},track=1,crop="0,0,100,100",
    webcam="0,55,20,45",review=true,exclusions={}})
plan=files[job.run_dir.."/plan.json"]
assert(plan:find('"--youtube"',1,true) and plan:find('"--webcam","0,55,20,45"',1,true))
assert(not plan:find('"safety"') and not plan:find('"--audio"') and not plan:find('"voice"'))
assert(sv.detach_checks(job))
job=assert(sv.restore_checks())
assert(job.options.auto.webcam=="0,55,20,45" and job.options.auto.mode=="youtube")
files[job.run_dir.."/moments.tsv"]="0\t10\tHighlight\t1\tFull watch · Food · Playback@0.000 → Smile@5.500 → Watch end@10.000\tОбзор · K/DA | Тест: 2?\n"
files[job.run_dir.."/holds.tsv"]="# scanned\t1\n# faces\t9\n"
files[job.exit_path]="0"
status=sv.poll_checks(job)
assert(status.done and job.face_frames==9 and #status.rows==1)
local watch=status.rows[1]
assert(watch.steps[2].kind=="Smile" and watch.steps[2].at==5.5 and watch.detail=="Full watch · Food")
assert(watch.scan_end==10 and watch.finish==10)
assert(watch.title=="Обзор · K／DA ｜ Тест： 2？")
assert(sv.timeline_name('  "Test" <x> \\ *  ')=='＂Test＂ ＜x＞ ＼ ＊')
assert(sv.timeline_name(string.rep("Я",119).."Aя")==string.rep("Я",119).."A")
function project:GetTimelineCount() return 2 end
function project:GetTimelineByIndex(i)
    if i==1 then return timeline end
    return {GetName=function() return watch.title end}
end
sv.build_auto_edit(job,status.rows)
assert(project.active~=timeline and project.active.span==300)
assert(project.active:GetName()==watch.title.." (2)")
project.active=timeline
watch.title=""
sv.build_auto_edit(job,status.rows)
assert(project.active:GetName():match("^ClipTimbre YouTube 01 "))
project.active=timeline
function timeline:GetCurrentTimecode() return "00:00:02:09" end
sv.adjust_watch(job,status.rows,1,false)
assert(watch.start==69/30)
sv.adjust_watch(job,status.rows,1,true)
assert(watch.finish==70/30)
job=sv.start_checks({auto={mode="youtube",youtube_voice=1},track=1,crop="0,0,100,100",exclusions={},review=true})
plan=files[job.run_dir.."/plan.json"]
assert(plan:find("--voice-report",1,true) and not plan:find("clip_words",1,true))
sv.cancel_checks(job)
files[job.exit_path]="2"
assert(sv.poll_checks(job).cancelled)
job=sv.start_checks({auto={mode="clips",context=2},track=1,crop="0,0,100,100",webcam="0,55,20,45",exclusions={},review=true})
plan=files[job.run_dir.."/plan.json"]
assert(plan:find('"--webcam"',1,true) and not plan:find('"--youtube"',1,true))
files[job.run_dir.."/moments.tsv"]="0\t4.012\tHighlight\t1\tSmile\n4.012\t8\tHighlight\t1\tSmile\n"
files[job.exit_path]="0"
status=sv.poll_checks(job)
assert(status.done and status.rows[1].finish==status.rows[2].start)
job=sv.start_checks({auto={mode="clips",context=5},range=true,review=true,track=1,crop="0,0,100,100",exclusions={}})
files[job.run_dir.."/moments.tsv"]="0\t3\tHighlight\t1\tPlayer pause · 1.500 · Food · Player pause@1.500 → Smile@2.000 · Это · тест\tКороткий · ролик\n"
files[job.exit_path]="0"
status=sv.poll_checks(job)
assert(status.done and status.rows[1].steps[2].at==3.0 and status.rows[1].detail=="Player pause · Food · Это · тест")
assert(status.rows[1].title=="Короткий · ролик")
print("Full YouTube watches, editable boundaries, webcam expressions and sequence offsets passed")

-- Mark pauses on a timeline that has already been trimmed. Neither general
-- search should depend on stale voice results or add/reposition video markers.
env.io.open=open
files["data/backend/pauses.py"]="ok"
files["data/analysis_state.txt"]="timeline_id=another\n"
files["data/latest_result.json"]="old"
project.active=timeline
local found={[100]={customData="cliptimbre_video_hold_v1",duration=30},
             [10]={name="[SV] STREAMER 0.9", duration=12}}
local names={dialogue="NO SPEECH",silence="SILENCE",speaker="VOICE GAP",short="PAUSE"}
function timeline:GetMarkers() return found end
function timeline:AddMarker(frame,color,name,note,length,custom)
    assert(not found[frame])
    found[frame]={name=name,note=note,color=color,duration=length,customData=custom}
    return true
end
function timeline:DeleteMarkerAtFrame(frame) found[frame]=nil;return true end
for _,mode in ipairs({"dialogue","silence","speaker","short"}) do
    job=sv.start_checks({pause_mode=mode,minimum_ms=3200,leave_ms=400,silence_db=-48})
    plan=files[job.run_dir.."/plan.json"]
    assert(plan:find('"--mode","'..mode..'"',1,true) and plan:find('"speech"',1,true))
    if mode=="short" or mode=="speaker" then
        assert(plan:find('"voice"') and plan:find("--result",1,true))
    else
        assert(not plan:find('"voice"') and not plan:find("--result",1,true))
        assert(plan:find('"--silence-db","-48"',1,true) and plan:find('"--min-pause","3.2"',1,true))
        job=assert(sv.restore_checks())
        assert(job.options.pause_mode==mode and job.options.silence_db==-48 and job.cfg.pause_trim_target_seconds==.4)
    end
    local file=job.run_dir.."/pauses.tsv"
    files[file]="# plan "..job.id.."\n4\t8\t4\t0.4\t4.2\t7.8\t3.6\tauto\t0\t\n"
    files[job.run_dir.."/pauses.json"]="{}"
    function env.io.open(name,access)
        if name==file and access=="r" then
            local nextline=files[name]:gmatch("[^\n]+")
            return {read=function() return nextline() end,lines=function() return nextline end,close=function() end}
        end
        return open(name,access)
    end
    files[job.exit_path]="0"
    status=sv.poll_checks(job)
    assert(status.done and not status.failed,tostring(status.error))
    assert(found[120].duration==120 and found[120].color=="Purple" and found[100].duration==30)
    assert(found[120].name:find(names[mode]) and found[120].note:find("search: "..mode))
    assert(found[10].duration==12)
    assert(files["data/latest_result.json"]=="old")
    env.io.open=open
end
print("Standalone pause modes, timeline marker positions and fresh speaker scans passed")
