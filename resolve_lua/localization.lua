-- ClipTimbre UI language is shared across profiles and independent of Whisper.
-- GNU AGPL version 3 only. See LICENSE and LICENSE-RESOLVE-EXCEPTION.md.
local data_dir = ...
local path = data_dir .. "/ui_language.txt"
local ru = assert(loadfile(data_dir .. "/resolve/ru.lua"))()
local L = {language = "en"}
local file = io.open(path, "r")
if file then
    if (file:read("*l") or ""):match("^ru%s*$") then L.language = "ru" end
    file:close()
end

function L.t(source)
    if L.language == "ru" then return ru[source] or source end
    return source
end

function L.error_text(message)
    local detail = tostring(message):gsub("^.-:%d+: ", "")
    return L.t(detail)
end

function L.save(language)
    assert(language == "en" or language == "ru", "Unknown interface language")
    local output = assert(io.open(path, "w"))
    local ok, err = output:write(language, "\n")
    local closed, close_err = output:close()
    assert(ok, err)
    assert(closed, close_err)
    L.language = language
end

-- Keep the source captions for live switches. Never bind editable values,
-- timeline text, profile names or the IDs used by Fusion's event handlers.
local captions = {}
function L.controls(ui)
    local view = {}
    local function constructor(kind)
        return function(_, options)
            local fields = {}
            for _, key in ipairs({"Text", "ToolTip", "PlaceholderText"}) do
                local source = options[key]
                if source and source ~= "" and (key ~= "Text" or kind ~= "LineEdit") then
                    fields[key] = source
                    options[key] = L.t(source)
                end
            end
            if next(fields) then
                options.ID = options.ID or ("Caption" .. (#captions + 1))
                captions[#captions+1] = {id=options.ID, fields=fields}
            end
            return ui[kind](ui, options)
        end
    end
    for _, kind in ipairs({"Label", "Button", "CheckBox", "LineEdit", "SpinBox", "ComboBox", "Tree"}) do
        view[kind] = constructor(kind)
    end
    return view
end

function L.refresh(items)
    for _, entry in ipairs(captions) do
        for property, source in pairs(entry.fields) do
            items[entry.id][property] = L.t(source)
        end
    end
end

-- The engine consumes stable values, never localized combo-box captions.
function L.options(box, labels, selected)
    local index = selected or box.CurrentIndex
    box:Clear()
    for _, label in ipairs(labels) do box:AddItem(L.t(label)) end
    box.CurrentIndex = math.max(0, index)
end

return L
