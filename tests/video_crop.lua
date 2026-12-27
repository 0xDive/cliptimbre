local crop = dofile("resolve_lua/video_crop.lua")
local function drag(r, x, y, u, v)
    local gesture = assert(crop.begin(r, x, y, 1000, 500))
    return crop.drag(gesture, u, v)
end
local full = crop.full()
assert(not crop.begin(full, -1, 200, 1000, 500))
assert(crop.encode(drag(full, 200, 100, 200, 100)) == "0,0,100,100")
local area = drag(full, 800, 400, 200, 100)
assert(crop.encode(area) == "20,20,60,60")
assert(crop.encode(drag(area, 200, 100, 500, 300)) == "50,60,30,20")
assert(crop.encode(drag(area, 800, 200, 0, 0)) == "20,20,10,60")
assert(crop.encode(drag(area, 500, 200, 1200, -30)) == "40,0,60,60")
assert(crop.encode(drag(area, 10, 10, 950, 495)) == "1,2,94,97")
assert(crop.encode(drag(full, 980, 470, 995, 495)) == "90,90,10,10")
assert(crop.encode(area) == "20,20,60,60")
print("Crop drawing, moving, resizing and frame bounds passed")
local zone = assert(crop.decode("25,40,5,8", 2))
assert(crop.encode(zone) == "25,40,5,8")
assert(not crop.decode("25,40,5,8", 10))
assert(not crop.decode("95,75,10,5", 2))
local gesture = crop.begin(zone,300,240,1000,500)
gesture.minimum = 2
assert(crop.encode(crop.drag(gesture,251,200)) == "25,40,2,2")

-- Fusion sizes the row from its initial captions. Include the counter even
-- before the editor first opens, and keep it current while drawing.
local fields, events = {}, {}
local function widget(_, props)
    if type(props) ~= "table" then return {} end
    if props.ID then fields[props.ID], events[props.ID] = props, {} end
    props.SetParent, props.SetAttribute = function() end, function() end
    props.Geometry = {0,0,0,0}
    return props
end
local ui = {Button=widget, Label=widget, CheckBox=widget, HGroup=widget, VGroup=widget, HGap=widget}
local disp = {AddWindow=function(_, props)
    events[props.ID] = {}
    return {On=events, GetItems=function() return fields end, Show=function() end, ActivateWindow=function() end}
end}
local open = crop.editor(ui, disp, {quiet="quiet", accent="accent"}, function() end)
assert(fields.Exclude.Text:match("0$") and not fields.Exclude.MinimumSize and not fields.Include.MinimumSize)
local zones = {}
for i=1,7 do zones[i]={i*10,10,i*10+5,20} end
open({width=720,height=405,mapped=1,total=1,path="preview.png"},1,crop.full(),false,zones)
events.Exclude.Clicked()
local hint = fields.Hint.Text
assert(fields.Exclude.Text:match("7$"))
events.VideoArea.MousePress({Button="LeftButton",Pos={100,200}})
events.VideoArea.MouseRelease({Pos={160,280}})
assert(fields.Exclude.Text:match("8$") and fields.Hint.Text~=hint and fields.RemoveZone.Enabled)
events.RemoveZone.Clicked()
assert(fields.Exclude.Text:match("7$") and fields.Hint.Text==hint)
events.ClearZones.Clicked()
assert(fields.Exclude.Text:match("0$") and not fields.ClearZones.Enabled)
print("Scan area captions and exclusion limits passed")
