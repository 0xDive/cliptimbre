-- ClipTimbre source-frame editor. GNU AGPL version 3 only.
local M = {}
local function clamp(n, low, high) return math.max(low, math.min(n, high)) end
local function round(n) return math.floor(n + 0.5) end

-- Keep opposite edges in whole percentages so the outline and scan agree.
function M.full() return {0, 0, 100, 100} end
function M.encode(r)
    return table.concat({r[1], r[2], r[3] - r[1], r[4] - r[2]}, ",")
end

function M.decode(value, minimum)
    local x,y,w,h = tostring(value):match("^(%d+),(%d+),(%d+),(%d+)$")
    if not h then return end
    x,y,w,h = tonumber(x),tonumber(y),tonumber(w),tonumber(h)
    if w >= minimum and h >= minimum and x+w <= 100 and y+h <= 100 then return {x,y,x+w,y+h} end
end

function M.begin(r, x, y, w, h)
    if x < 0 or y < 0 or x > w or y > h then return end
    local left, top, right, bottom = r[1]*w/100, r[2]*h/100, r[3]*w/100, r[4]*h/100
    local dx, dy = math.min(9, (right-left)/3), math.min(9, (bottom-top)/3)
    local horizontal, vertical, move
    if x >= left-dx and x <= right+dx and y >= top-dy and y <= bottom+dy then
        if math.abs(x-left) <= dx then horizontal = 1 elseif math.abs(x-right) <= dx then horizontal = 3 end
        if math.abs(y-top) <= dy then vertical = 2 elseif math.abs(y-bottom) <= dy then vertical = 4 end
        move = not horizontal and not vertical and (right-left < w or bottom-top < h)
    end
    return {r = r, x = x, y = y, w = w, h = h, horizontal = horizontal, vertical = vertical, move = move}
end

local function span(a, b, minimum)
    if math.abs(a-b) < minimum then
        if b < a then b = math.max(0, a-minimum); a = b+minimum
        else b = math.min(100, a+minimum); a = b-minimum end
    end
    return math.min(a,b), math.max(a,b)
end

function M.drag(d, x, y)
    local minimum = d.minimum or 10
    local left, top, right, bottom = unpack(d.r)
    local u = clamp(round(x*100/d.w), 0, 100)
    local v = clamp(round(y*100/d.h), 0, 100)
    if d.move then
        local dx = clamp(round((x-d.x)*100/d.w), -left, 100-right)
        local dy = clamp(round((y-d.y)*100/d.h), -top, 100-bottom)
        return {left+dx, top+dy, right+dx, bottom+dy}
    elseif d.horizontal or d.vertical then
        if d.horizontal == 1 then left = math.min(u, right-minimum)
        elseif d.horizontal == 3 then right = math.max(u, left+minimum) end
        if d.vertical == 2 then top = math.min(v, bottom-minimum)
        elseif d.vertical == 4 then bottom = math.max(v, top+minimum) end
    else
        if math.abs(x-d.x) < 4 and math.abs(y-d.y) < 4 then return d.r end
        left, right = span(round(d.x*100/d.w), u, minimum)
        top, bottom = span(round(d.y*100/d.h), v, minimum)
    end
    return {left, top, right, bottom}
end

function M.editor(ui, disp, style, done)
    local tr = style.tr or function(text) return text end
    -- Fusion can lay out siblings using the text width even if MinimumSize
    -- makes the button wider. Size both modes from their full captions.
    local mode_padding = "QPushButton { padding:6px 12px; font-weight:normal; }"
    local inactive, active = style.quiet .. mode_padding, style.accent .. mode_padding
    local exclude_label = tr("Exclude zones  ·  ")
    local area_hint = tr("Drag to select, move or resize the box.")
    local dialog = disp:AddWindow({
        ID = "VideoArea", WindowTitle = tr("ClipTimbre  ·  Scan area"), Geometry = {140, 96, 760, 565},
        WindowFlags = {Window=true, WindowTitleHint=true, WindowCloseButtonHint=true},
        Events = {MousePress=true, MouseMove=true, MouseRelease=true}, StyleSheet = style.root,
    }, ui:VGroup {
        ID = "Body", Spacing = 10,
        ui:HGroup { Weight = 0,
            ui:Label { ID = "Source", StyleSheet = style.section, Weight = 0 },
            ui:HGap(0,1),
            ui:Label { ID = "Hint", Text = area_hint, StyleSheet = style.muted,
                Alignment = {AlignRight = true, AlignVCenter = true}, Weight = 0 },
        },
        ui:HGroup { ID = "Row", Spacing = 0, Weight = 1,
            ui:HGap(0,1), ui:Label { ID = "Frame", Text = "", Weight = 0 }, ui:HGap(0,1),
        },
        ui:HGroup { Weight = 0, Spacing = 8,
            ui:Button { ID = "Include", Text = tr("Scan area"), StyleSheet = active, Weight = 0 },
            ui:Button { ID = "Exclude", Text = exclude_label .. "0", StyleSheet = inactive, Weight = 0 },
            ui:Button { ID = "RemoveZone", Text = tr("Remove"), Weight = 0 },
            ui:Button { ID = "ClearZones", Text = tr("Clear zones"), Weight = 0 },
            ui:HGap(0,1),
            ui:CheckBox { ID = "Mask", Text = tr("Ignore corners"), Weight = 0, Events = {Toggled=true} },
        },
        ui:HGroup { Weight = 0, Spacing = 8,
            ui:Button { ID = "Full", Text = tr("Full frame"), Weight = 0 },
            ui:Button { ID = "Center", Text = tr("Center"), Weight = 0 },
            ui:HGap(0,1),
            ui:Button { ID = "Cancel", Text = tr("Cancel"), StyleSheet = style.quiet, Weight = 0 },
            ui:Button { ID = "Apply", Text = tr("Use area"), StyleSheet = style.accent, Weight = 0 },
        },
    })
    local items = dialog:GetItems()
    local frame = items.Frame
    local function overlay(css)
        local label = ui:Label { Text = "", StyleSheet = css }
        label:SetParent(frame)
        label:SetAttribute("WA_TransparentForMouseEvents", true)
        return label
    end
    local masks, handles = {}, {}
    for i=1,4 do masks[i] = overlay("border:0; background:rgba(0,0,0,165);") end
    local zones, shades, excluding, selected = {}, {}, false, nil
    for i=1,8 do shades[i] = overlay("border:1px dashed #ded1bc; background:rgba(12,12,12,190);") end
    local outline = overlay("border:1px solid white; background:transparent;")
    for i=1,4 do handles[i] = overlay("background:white; border:1px solid #222;") end
    local r, drag, w, h, background, preview, webcam
    local function masked() return items.Mask.Checked == true or tonumber(items.Mask.Checked) == 1 end
    local function paint()
        local x,y = round(r[1]*w/100), round(r[2]*h/100)
        local right,bottom = round(r[3]*w/100), round(r[4]*h/100)
        local width,height = right-x, bottom-y
        frame.StyleSheet = background .. string.format("border-width:%dpx %dpx %dpx %dpx;", y,w-right,h-bottom,x)
        for i, shade in ipairs(shades) do
            local z = zones[i]
            shade.Visible = z ~= nil
            if z then
                local a,b = round(z[1]*w/100), round(z[2]*h/100)
                shade.Geometry = {a,b,round(z[3]*w/100)-a,round(z[4]*h/100)-b}
            end
        end
        local focus = excluding and selected and zones[selected]
        local fx,fy,fr,fb = x,y,right,bottom
        if focus then
            fx,fy = round(focus[1]*w/100),round(focus[2]*h/100)
            fr,fb = round(focus[3]*w/100),round(focus[4]*h/100)
        end
        outline.Geometry = {fx,fy,fr-fx,fb-fy}
        outline.Visible = true
        local hide = masked()
        -- Match the 40 x 24 masks on the scanner's 160 x 90 grid.
        local mw,mh = round(width/4), round(height*24/90)
        for i=1,4 do
            local l,t = i%2 == 1, i <= 2
            masks[i].Visible = hide
            if hide then masks[i].Geometry = {l and x or right-mw, t and y or bottom-mh, mw, mh} end
            handles[i].Geometry = {clamp((l and fx or fr)-4,0,w-8), clamp((t and fy or fb)-4,0,h-8),8,8}
            handles[i].Visible = not excluding or not not focus
        end
    end
    local function update_zone_count(count)
        items.Exclude.Text = exclude_label .. count
        items.Hint.Text = excluding and (count == #shades and tr("Select a zone to edit or remove it.") or tr("Drag to exclude an area."))
            or (webcam and tr("Draw around your webcam only.") or area_hint)
    end
    local function mode(exclude, index)
        excluding, selected, drag = exclude, index, nil
        items.Include.StyleSheet = exclude and inactive or active
        items.Exclude.StyleSheet = exclude and active or inactive
        update_zone_count(#zones)
        items.RemoveZone.Enabled = index ~= nil
        items.ClearZones.Enabled = #zones > 0
        paint()
    end
    function dialog.On.Include.Clicked() mode(false) end
    function dialog.On.Exclude.Clicked() mode(true) end
    function dialog.On.RemoveZone.Clicked() if selected then table.remove(zones, selected); mode(true) end end
    function dialog.On.ClearZones.Clicked() zones = {}; mode(excluding) end
    local function finish(apply)
        if not preview then return end
        dialog:Hide()
        frame.StyleSheet = ""
        preview.cleanup()
        preview, drag = nil, nil
        done(apply and r or nil, masked(), zones)
    end
    function dialog.On.VideoArea.Close() finish(false) end
    function dialog.On.Cancel.Clicked() finish(false) end
    function dialog.On.Apply.Clicked()
        if webcam and M.encode(r) == M.encode(M.full()) then
            items.Hint.Text = tr("Select just the webcam area.")
            return
        end
        finish(true)
    end
    function dialog.On.Full.Clicked()
        r = M.full()
        if webcam then finish(true) else mode(false) end
    end
    function dialog.On.Center.Clicked() r = {15,15,85,85}; mode(false) end
    function dialog.On.Mask.Toggled() if preview then paint() end end
    -- Fusion sends these events to the window, in window-local coordinates.
    function dialog.On.VideoArea.MousePress(ev)
        if not preview or ev.Button ~= "LeftButton" then return end
        local body, row, image = items.Body.Geometry, items.Row.Geometry, frame.Geometry
        local ox, oy = body[1]+row[1]+image[1], body[2]+row[2]+image[2]
        local x,y = ev.Pos[1]-ox, ev.Pos[2]-oy
        if x < 0 or y < 0 or x > w or y > h then return end
        if excluding then
            local hit
            for i=#zones,1,-1 do
                local z = zones[i]
                if x >= z[1]*w/100-5 and x <= z[3]*w/100+5 and y >= z[2]*h/100-5 and y <= z[4]*h/100+5 then
                    hit = i; break
                end
            end
            mode(true, hit)
            if hit then
                drag = M.begin(zones[hit], x,y,w,h)
                if not drag.horizontal and not drag.vertical then drag.move = true end
            elseif #zones < #shades then
                drag = {r=M.full(), x=x, y=y, w=w, h=h, new=true}
            end
            if drag then drag.minimum = 2 end
        else
            drag = M.begin(r, x,y,w,h)
            if webcam and drag then drag.minimum = 5 end
        end
        if drag then drag.ox,drag.oy = ox,oy end
    end
    local function motion(ev)
        if not drag then return end
        local next_rect = M.drag(drag, ev.Pos[1]-drag.ox, ev.Pos[2]-drag.oy)
        if excluding then
            if drag.new then
                if next_rect == drag.r then return end
                selected = #zones + 1
                drag.new = false
                items.RemoveZone.Enabled, items.ClearZones.Enabled = true, true
                update_zone_count(selected)
            end
            if selected and next_rect ~= drag.r then zones[selected] = next_rect; paint() end
        elseif M.encode(next_rect) ~= M.encode(r) then r = next_rect; paint() end
    end
    function dialog.On.VideoArea.MouseMove(ev) motion(ev) end
    function dialog.On.VideoArea.MouseRelease(ev) motion(ev); drag = nil end

    return function(source, track, selection, corners, exclusions, camera)
        webcam = camera == true
        for _,id in ipairs({"Include","Exclude","RemoveZone","ClearZones","Mask","Center"}) do
            items[id].Visible = not webcam
        end
        items.Full.Text = webcam and tr("Disable webcam") or tr("Full frame")
        items.Apply.Text = webcam and tr("Use webcam") or tr("Use area")
        zones = {}
        for i, zone in ipairs(exclusions or {}) do zones[i] = zone end
        preview, r, w, h = source, selection, source.width, source.height
        items.Source.Text = "V" .. track .. (source.playhead and tr("  ·  At playhead") or tr("  ·  Sample frame"))
        if source.mapped < source.total then
            items.Source.Text = items.Source.Text .. string.format(tr("  ·  %d of %d clips supported"), source.mapped, source.total)
        end
        items.Mask.Checked = corners
        frame.FixedSize = {w,h}
        local path = source.path:gsub("\\","/"):gsub('"','\\"')
        background = 'background-image:url("' .. path .. '"); background-origin:margin; background-clip:margin;' ..
            'padding:0px; margin:0px; border:solid rgba(0,0,0,155);'
        mode(false)
        dialog:Show()
        dialog:ActivateWindow()
    end
end

return M
