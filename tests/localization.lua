-- Simulate only the file and UI methods used by localization.lua.
local saved
local function read_language()
    local env = setmetatable({
        loadfile=function(path)
            assert(path=="data/resolve/ru.lua")
            return loadfile("resolve_lua/ru.lua")
        end,
        io={open=function(path,mode)
            assert(path=="data/ui_language.txt")
            if mode=="r" and not saved then return nil end
            return {
                read=function() return saved end,
                write=function(_, value) saved=value; return true end,
                close=function() return true end,
            }
        end},
    }, {__index=_G})
    return setfenv(assert(loadfile("resolve_lua/localization.lua")),env)("data")
end

local L=read_language()
assert(L.language=="en" and L.t("No speech")=="No speech")
local fields={}
local function widget(_,options)
    fields[options.ID]=options
    return options
end
local view=L.controls({Button=widget,Label=widget,LineEdit=widget})
local caption=view:Label{Text="Voice"}
local button=view:Button{ID="MarkPauses", Text="Mark pauses", ToolTip="No speech"}
local input=view:LineEdit{ID="YTSearch",Text="Voice",PlaceholderText="Filter risks…"}
local combo={CurrentIndex=1}
function combo:Clear() self.list={}; self.CurrentIndex=-1 end
function combo:AddItem(text) table.insert(self.list,text) end
local modes={"Beep","Smooth Mute","Timeline Mute"}
L.save("ru")
L.refresh(fields)
L.options(combo,modes)
assert(combo.CurrentIndex==1 and combo.list[2]=="Плавно" and modes[2]=="Smooth Mute")
assert(caption.Text=="Голос" and button.Text=="Отметить паузы" and button.ToolTip=="Без речи")
assert(input.Text=="Voice" and input.PlaceholderText=="Фильтр рисков…")
assert(read_language().language=="ru" and L.t("Unknown caption")=="Unknown caption")
assert(L.error_text("file.lua:45: Add a voice sample first")==L.t("Add a voice sample first"))
assert(not pcall(L.save,"invalid") and saved=="ru")
L.save("en")
L.refresh(fields)
L.options(combo,modes)
assert(button.Text=="Mark pauses" and caption.Text=="Voice" and input.Text=="Voice")
assert(combo.CurrentIndex==1 and combo.list[2]=="Smooth Mute")
saved="unknown"
assert(read_language().language=="en")
local function specifiers(text)
    local list={}
    for spec in text:gmatch("%%[%d%.]*[dfgs]") do list[#list+1]=spec end
    return table.concat(list,",")
end
local messages=dofile("resolve_lua/ru.lua")
for key,translation in pairs(messages) do
    assert(translation~="" and specifiers(key)==specifiers(translation),key)
end
local panel=assert(io.open("resolve_lua/panel.lua","r"))
local code=panel:read("*a")
panel:close()
for _,pattern in ipairs({'Text%s*=%s*"([^"]+)"','ToolTip%s*=%s*"([^"]+)"','%sfield%("([^"]+)"','auto_field%("[^"]+","([^"]+)"','auto_field%("[^"]+","[^"]+",[^"]+"([^"]+)"','tr%("([^"]+)"%)'}) do
    for label in code:gmatch(pattern) do
        if label:find("%a%a") and not label:find("ClipTimbre") and label~="Telegram @dev_dive" then
            assert(messages[label],"Missing Russian caption: "..label)
        end
    end
end
print("Interface language, persisted selection, field contents and Russian captions passed")
