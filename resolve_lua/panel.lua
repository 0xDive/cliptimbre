-- ClipTimbre panel for DaVinci Resolve.
-- GNU AGPL version 3 only. See LICENSE and LICENSE-RESOLVE-EXCEPTION.md.

local data_dir = ...
local common_path = data_dir .. "/resolve/streamer_voice_common.lua"
local L = assert(loadfile(data_dir .. "/resolve/localization.lua"))(data_dir)
local tr = L.t
local version_file = io.open(data_dir .. "/VERSION", "rb")
local installed_version
if version_file then
    installed_version = (version_file:read("*l") or ""):match("^%s*(%d+%.%d+%.%d+)%s*$")
    version_file:close()
end
local version_label = installed_version and ("v" .. installed_version) or tr("Version unavailable")

local function file_exists(path)
    local f = io.open(path, "rb")
    if f then f:close(); return true end
    return false
end

if not file_exists(common_path) then
    error("ClipTimbre backend is not installed: " .. common_path)
end

local sv = assert(loadfile(common_path))(data_dir, tr)
local crop = assert(loadfile(data_dir .. "/resolve/video_crop.lua"))()
local app = rawget(_G, "resolve")
if not app and bmd and bmd.scriptapp then app = bmd.scriptapp("Resolve") end
if not app then error("DaVinci Resolve scripting object is unavailable") end

local fu = rawget(_G, "fusion") or rawget(_G, "fu")
if not fu then pcall(function() fu = app:Fusion() end) end
if not fu and bmd and bmd.scriptapp then pcall(function() fu = bmd.scriptapp("Fusion") end) end
if not fu or not fu.UIManager then error("Fusion UIManager is unavailable") end

local ui = fu.UIManager
local view = L.controls(ui)
local existing = ui:FindWindow("ClipTimbreWindow")
if existing then
    existing:Show()
    existing:Raise()
    return
end
local disp = bmd.UIDispatcher(ui)

local ROOT_STYLE = [[
QWidget { background-color:#202022; color:#dfdfe1; font-size:12px; }
QLabel, QGroupBox { background-color:transparent; }
QPushButton { background-color:#303032; border:1px solid #444447; border-radius:4px; padding:6px 11px; color:#dedee0; }
QPushButton:hover { background-color:#3a3a3d; border-color:#616165; }
QPushButton:pressed { background-color:#262628; }
QPushButton:disabled { color:#89898e; background-color:#262628; border-color:#353538; }
QLineEdit, QComboBox, QSpinBox, QTextEdit { background-color:#19191b; border:1px solid #414144; border-radius:4px; padding:5px 8px; selection-background-color:#49494f; }
/* The editor inside a spin box also matches QLineEdit. Keep all vertical space for the digits. */
QSpinBox { min-height:29px; padding:0 7px; }
QSpinBox QLineEdit { padding:0; margin:0; border:0; background-color:transparent; }
QSpinBox:disabled, QSpinBox QLineEdit:disabled { color:#89898e; }
QSpinBox::up-button, QSpinBox::down-button { width:20px; margin-right:1px; }
QComboBox QAbstractItemView { background-color:#29292b; selection-background-color:#49494f; }
QTreeWidget { background-color:#1b1b1d; alternate-background-color:#222224; border:1px solid #38383b; border-radius:4px; }
QTreeWidget::item { padding:5px 6px; }
QTreeWidget::item:hover { background-color:#303033; }
QTreeWidget::item:selected { background-color:#414146; color:#efeff1; }
QHeaderView::section { background-color:#2c2c2e; color:#bdbdc2; font-size:11px; border:0; padding:6px; }
QCheckBox { spacing:6px; }
QPushButton:focus, QLineEdit:focus, QComboBox:focus, QSpinBox:focus, QTreeWidget:focus, QTextEdit:focus { border-color:#99999f; }
]]
local STYLE_TITLE = "font-size:16px; font-weight:bold; color:#e7e7e9;"
local STYLE_SECTION = "font-size:13px; font-weight:bold; color:#dfdfe2;"
local STYLE_MUTED = "font-size:12px; color:#b1b1b6;"
local STYLE_MICRO = "font-size:11px; color:#a8a8ad;"
local STYLE_ACCENT_BUTTON = [[
QPushButton { background-color:#505055; border-color:#656569; color:#f4f4f5; font-weight:bold; padding:6px 17px; }
QPushButton:hover { background-color:#606066; border-color:#606066; }
QPushButton:pressed { background-color:#424246; }
QPushButton:focus { border-color:#aeafb4; }
QPushButton:disabled { background-color:#303033; border-color:#3b3b40; color:#95959a; }
]]
local STYLE_DANGER_BUTTON = [[
QPushButton { background-color:transparent; border-color:#514446; color:#d4afaf; }
QPushButton:hover { background-color:#3e3133; border-color:#896566; }
QPushButton:disabled { border-color:#353538; color:#89898e; }
]]
local STYLE_QUIET = [[
QPushButton { background-color:transparent; border-color:transparent; color:#bdbdc1; padding:5px 8px; }
QPushButton:hover, QPushButton:focus { background-color:#323235; color:#ececef; }
QPushButton:disabled { color:#89898e; }
]]
local STYLE_QUIET_ACTIVE = STYLE_QUIET .. "QPushButton { background-color:#38383b; color:#e2e2e5; }"
local STYLE_TAB = [[
QPushButton { background-color:transparent; color:#aaaab0; border:0; border-bottom:2px solid #38383b; border-radius:0; padding:7px 10px; font-size:13px; }
QPushButton:hover, QPushButton:focus { background-color:#2a2a2d; color:#ececef; }
]]
local STYLE_TAB_ACTIVE = STYLE_TAB .. [[
QPushButton { background-color:transparent; color:#e7e7e9; border-bottom-color:#b4b4b8; font-weight:bold; }
]]
local REVIEW_COLOR = {R=0.80, G=0.72, B=0.59, A=1}
local STYLE_SUCCESS = "color:#adb5ae;"
local STYLE_WARN = "color:#ccb797;"
local STYLE_ERROR = "color:#d9a5a5;"
local STYLE_PROGRESS = "font-weight:bold; color:#c1c1c6;"

local function separator(id)
    return view:Label {
        ID = id, Text = "", Weight = 0,
        MinimumSize = {1, 1}, MaximumSize = {16777215, 1},
        StyleSheet = "background-color:#38383b;",
    }
end

local function waveform()
    local bars = {Spacing = 2, Weight = 0}
    for _, height in ipairs({5, 11, 17, 8, 13, 5}) do
        table.insert(bars, ui:VGroup { Spacing = 0, Weight = 0, ui:VGap(0, 1), view:Label {
            Text = "", MinimumSize = {2, height}, MaximumSize = {2, height},
            StyleSheet = "background-color:#aeafb4; border-radius:1px;", Weight = 0,
        }, ui:VGap(0, 1) })
    end
    return ui:HGroup(bars)
end

local function field(label, input)
    return ui:VGroup {
        Weight = 1, Spacing = 4,
        view:Label { Text = label, StyleSheet = STYLE_MICRO, Weight = 0 },
        input,
    }
end

local function number_input(options)
    -- The macOS style leaves native arrow images blank with a custom background.
    options.ButtonSymbols = "PlusMinus"
    return view:SpinBox(options)
end

local function auto_field(key, label, low, high, step, hint)
    return field(label, number_input { ID="Auto_" .. key, Minimum=low, Maximum=high,
        SingleStep=step, Value=sv.auto_defaults[key], ToolTip=hint, Weight=0, Events={ValueChanged=true} })
end

local function review_list(id)
    return ui:VGroup {
        Weight = 1, Spacing = 8,
        view:Label { ID = id .. "Map", Text = "", Weight = 0,
            MinimumSize = {1, 8}, MaximumSize = {16777215, 8},
            ToolTip = "Marker positions across the timeline, from start to finish." },
        ui:Stack {
            ID = id .. "Content", CurrentIndex = 0, Weight = 1,
            ui:VGroup { ID = id .. "Results",
                view:Tree { ID = id .. "List", Weight = 1, RootIsDecorated = false,
                    SortingEnabled = false, AlternatingRowColors = true, Events = { ItemDoubleClicked = true },
                    ToolTip = "Double-click a row to move the playhead to its marker." },
            },
            ui:VGroup { ID = id .. "Placeholder", Spacing = 8,
                ui:VGap(0, 1),
                view:Label { ID = id .. "EmptyTitle", Text = "", Weight = 0, StyleSheet = STYLE_SECTION,
                    Alignment = {AlignHCenter = true, AlignVCenter = true} },
                view:Label { ID = id .. "Empty", Text = "", Weight = 0, WordWrap = true, StyleSheet = STYLE_MUTED,
                    Alignment = {AlignHCenter = true, AlignVCenter = true} },
                ui:VGap(0, 1),
            },
        },
    }
end

local win = disp:AddWindow({
    ID = "ClipTimbreWindow",
    WindowTitle = "ClipTimbre",
    Geometry = {120, 72, 760, 612},
    MinimumSize = {720, 606},
    Spacing = 0,
    StyleSheet = ROOT_STYLE,
}, ui:VGroup {
    ID = "DialogContent", Spacing = 10,
    ui:HGroup {
        ID = "Header", Weight = 0, Spacing = 8,
        waveform(),
        view:Label { ID = "HeaderTitle", Text = "ClipTimbre", StyleSheet = STYLE_TITLE, Weight = 0 },
        ui:HGap(6, 0),
        view:Label { ID = "HeaderContext", Text = "", StyleSheet = STYLE_MUTED, WordWrap = true, Weight = 1 },
        view:Label { ID = "UpdateNotice", Text = "Update available", StyleSheet = STYLE_WARN, Visible = false, Weight = 0 },
        view:Button { ID = "NavSettings", Text = "Settings", StyleSheet = STYLE_QUIET, Weight = 0 },
        view:Button { ID = "NavAbout", Text = "About && updates", StyleSheet = STYLE_QUIET, Weight = 0 },
    },
    ui:HGroup {
        Weight = 0, Spacing = 0,
        view:Button { ID = "NavAuto", Text = "Auto edit", StyleSheet = STYLE_TAB, Weight = 1 },
        view:Button { ID = "NavScan", Text = "Analyze", StyleSheet = STYLE_TAB, Weight = 1 },
        view:Button { ID = "NavVoice", Text = "Voice", StyleSheet = STYLE_TAB, Weight = 1 },
        view:Button { ID = "NavPauses", Text = "Pauses", StyleSheet = STYLE_TAB, Weight = 1 },
        view:Button { ID = "NavMoments", Text = "Moments", StyleSheet = STYLE_TAB, Weight = 1 },
        view:Button { ID = "NavYouTube", Text = "YouTube Safety", StyleSheet = STYLE_TAB, Weight = 1 },
    },

    ui:Stack {
        ID = "PageStack", CurrentIndex = 0, Weight = 1,

        ui:VGroup {
            ID = "VoicePage", Spacing = 9,
            ui:HGroup {
                Weight = 0, Spacing = 10,
                view:Label { Text = "Voice profile", StyleSheet = STYLE_SECTION, Weight = 0 },
                view:Label { ID = "VoiceProfileSummary", Text = "", StyleSheet = STYLE_MUTED, Weight = 1 },
                view:Button { ID = "ManageProfiles", Text = "Manage profiles", StyleSheet = STYLE_QUIET, Weight = 0 },
            },
            ui:HGroup {
                Weight = 0, Spacing = 8,
                view:ComboBox { ID = "ProfileChoice", Events = { Activated = true },
                    -- Keep the full names in the popup without sizing the whole row to the longest one.
                    StyleSheet = "QComboBox { qproperty-sizeAdjustPolicy: AdjustToMinimumContentsLengthWithIcon; }",
                    ToolTip = "Choose a saved voice profile", Weight = 1 },
                view:Button { ID = "AddSample", Text = "Add sample",
                    ToolTip = "Save clean speech at the playhead to this profile.", Weight = 0 },
                view:Button { ID = "SetReference", Text = "Set temporary reference",
                    ToolTip = "Use speech at the playhead as a fallback on this timeline.", Weight = 0 },
                view:Button { ID = "FindStreamer", Text = "Find voice", StyleSheet = STYLE_ACCENT_BUTTON, Weight = 0 },
            },
            ui:VGap(3, 0),
            separator("VoiceResultsSeparator"),
            ui:HGroup {
                Weight = 0, Spacing = 10,
                view:Label { Text = "Voice matches", StyleSheet = STYLE_SECTION, Weight = 0 },
                view:Label { ID = "VoiceCount", Text = "", StyleSheet = STYLE_MUTED, Weight = 1 },
                view:Button { ID = "ClearStreamer", Text = "Clear markers", StyleSheet = STYLE_QUIET, Weight = 0 },
            },
            review_list("Voice"),
            ui:HGroup {
                Weight = 0, Spacing = 7,
                view:Button { ID = "PrevStreamer", Text = "‹   Previous", Weight = 0 },
                view:Button { ID = "NextStreamer", Text = "Next   ›", Weight = 0 },
                ui:HGap(0, 1),
                view:Label { Text = "At playhead", StyleSheet = STYLE_MICRO, Weight = 0 },
                view:Button { ID = "Correct", Text = "Correct match", Weight = 0 },
                view:Button { ID = "Wrong", Text = "Wrong match", Weight = 0 },
            },
        },

        ui:VGroup {
            ID = "PausesPage", Spacing = 9,
            ui:HGroup {
                Weight = 0, Spacing = 10,
                view:Label { Text = "Pauses and silence", StyleSheet = STYLE_SECTION, Weight = 0 },
                view:Label { ID = "PauseCount", Text = "", StyleSheet = STYLE_MUTED, Weight = 1 },
                view:Button { ID = "ClearPauses", Text = "Clear markers", StyleSheet = STYLE_QUIET, Weight = 0 },
                view:Button { ID = "MarkPauses", Text = "Mark pauses", StyleSheet = STYLE_ACCENT_BUTTON, Weight = 0 },
            },
            ui:HGroup { ID = "PauseSearch", Weight = 0, Spacing = 10,
                field("Find", view:ComboBox { ID="PauseMode", Weight=0, Events={Activated=true} }),
                field("Minimum (ms)", number_input { ID="PauseMinimum", Minimum=500, Maximum=60000, SingleStep=100,
                    Value=2000, Weight=0, Events={ValueChanged=true} }),
                field("Leave (ms)", number_input { ID="PauseLeave", Minimum=0, Maximum=1900, SingleStep=50, Value=300, Weight=0 }),
                field("Silence (dBFS)", number_input { ID="PauseDb", Minimum=-70, Maximum=-20, Value=-42, Weight=0 }),
            },
            view:Label { ID="PauseHint", Text="", WordWrap=true, StyleSheet=STYLE_MUTED, Weight=0 },
            review_list("Pause"),
            ui:HGroup {
                Weight = 0, Spacing = 7,
                view:Button { ID = "PrevPause", Text = "‹   Previous", Weight = 0 },
                view:Button { ID = "NextPause", Text = "Next   ›", Weight = 0 },
                ui:HGap(0, 1),
                view:Button { ID = "PlayPause", Text = "Preview", Weight = 0 },
                view:Button { ID = "TightenPauses", Text = "Tighten on copy",
                    ToolTip = "Shorten automatic pauses on a copy. Review-only pauses stay intact.", Weight = 0 },
            },
            separator("PauseSeparator"),
            ui:HGroup {
                Weight = 0, Spacing = 10,
                view:Label { Text = "Still picture  ·  green markers", StyleSheet = STYLE_SECTION, Weight = 0 },
                ui:HGap(0,1),
                view:Button { ID = "ReviewHolds", Text = "Review stills", StyleSheet = STYLE_QUIET, Weight = 0 },
                view:Button { ID = "ClearVideoPauses", Text = "Clear video markers", StyleSheet = STYLE_QUIET, Weight = 0 },
            },
            ui:HGroup {
                Weight = 0, Spacing = 8,
                view:Label { Text = "Track", StyleSheet = STYLE_MUTED, Weight = 0 },
                number_input { ID = "VideoPauseTrack", Minimum = 1, Maximum = 128, Value = 1, Weight = 0, Events = {ValueChanged=true} },
                view:Button { ID = "SelectArea", Text = "Select area…", Weight = 0,
                    ToolTip = "Drag a box on a source frame to choose where to look for motion." },
                view:Label { ID = "AreaSummary", Text = "Full frame", StyleSheet = STYLE_MUTED, Weight = 1 },
                view:Button { ID = "ResetArea", Text = "Reset", StyleSheet = STYLE_QUIET, Weight = 0, Visible = false },
                view:CheckBox { ID = "IgnoreCorners", Text = "Ignore corners", Checked = false,
                    ToolTip = "Exclude the four corners of the cropped picture to ignore a webcam or overlay.", Weight = 0 },
                view:Button { ID = "MarkVideoPauses", Text = "Mark still frames", Weight = 0,
                    ToolTip = "Green markers show still video. Use Mark pauses above for breaks in speech or silence." },
            },
        },

        ui:VGroup {
            ID = "YouTubePage", Spacing = 8,
            ui:HGroup {
                Weight = 0,
                Spacing = 8,
                view:Button { ID = "ScanYouTube", Text = "Scan timeline", StyleSheet = STYLE_ACCENT_BUTTON, Weight = 0 },
                view:Button { ID = "RebuildYouTubeMarkers", Text = "Rebuild markers", Enabled = false,
                    ToolTip = "Place timeline markers from the saved scan.", Weight = 0 },
                view:Label { ID = "YTCounts", Text = "", StyleSheet = STYLE_MICRO, Weight = 1,
                    Alignment = {AlignRight = true, AlignVCenter = true},
                    ToolTip = "Timeline markers: HIGH (pink), REVIEW (cyan), PERSONAL (sand), MUTED (fuchsia)" },
            },

            ui:HGroup {
                Weight = 0,
                Spacing = 8,
                view:Label { ID = "YTScanRuntime", Text = "Runtime: —", StyleSheet = STYLE_MUTED, WordWrap = true, Weight = 4 },
                view:Label { ID = "YTProgressBar", Text = "0%", StyleSheet = STYLE_PROGRESS, Weight = 1 },
                view:Label { ID = "YTProgressText", Text = "Idle", StyleSheet = STYLE_MUTED, WordWrap = true, Weight = 8 },
            },

            ui:HGroup {
                Weight = 0,
                Spacing = 6,
                view:LineEdit { ID = "YTSearch", PlaceholderText = "Filter risks…", Weight = 1 },
                view:ComboBox { ID = "YTSeverityFilter", Weight = 0 },
                view:Button { ID = "PrevYouTube", Text = "Previous", Weight = 0 },
                view:Button { ID = "NextYouTube", Text = "Next", Weight = 0 },
                view:Button { ID = "ClearYouTube", Text = "Clear markers", StyleSheet = STYLE_QUIET, Weight = 0 },
            },

            view:Tree {
                ID = "YTRisks", RootIsDecorated = false,
                SortingEnabled = false,
                AlternatingRowColors = true,
                Events = { ItemClicked = true, ItemDoubleClicked = true },
                Weight = 1,
            },

            ui:TextEdit {
                ID = "YTSelectionDetails",
                ReadOnly = true,
                MinimumSize = {0, 66}, MaximumSize = {16777215, 66},
                StyleSheet = STYLE_MUTED,
                Weight = 0,
            },

            separator("YTSeparator"),
            ui:HGroup {
                Weight = 0,
                Spacing = 8,
                view:Label { Text = "Auto Censor", StyleSheet = STYLE_SECTION, Weight = 0 },
                view:ComboBox { ID = "CensorMode", ToolTip = "Timeline Mute keeps source clips/tracks and leaves visible gaps; Smooth Mute/Beep create a processed mix.", Weight = 0 },
                view:CheckBox { ID = "CensorHigh", Text = "HIGH", Checked = true, Weight = 0 },
                view:CheckBox { ID = "CensorReview", Text = "REVIEW", Checked = true, Weight = 0 },
                ui:HGap(0, 1),
                view:Button { ID = "AutoCensor", Text = "Create censored copy", Weight = 0 },
            },
            ui:HGroup {
                Weight = 0,
                Spacing = 10,
                view:Label { Text = "Categories", MinimumSize = {68, 0}, StyleSheet = STYLE_MICRO, Weight = 0 },
                view:CheckBox { ID = "CensorPersonal", Text = "Personal insults", Checked = true,
                    ToolTip = "Person-directed insults such as 'ты еблан' (HIGH) or ambiguous insults requiring review.", Weight = 1 },
                view:CheckBox { ID = "CensorProfanity", Text = "Profanity", Checked = true,
                    ToolTip = "All remaining profanities, including interjections (e.g. 'блять').", Weight = 1 },
                view:CheckBox { ID = "CensorHate", Text = "Slurs / Hate", Checked = true, Weight = 1 },
            },
            ui:HGroup {
                Weight = 0,
                Spacing = 10,
                view:Label { Text = "", MinimumSize = {68, 0}, Weight = 0 },
                view:CheckBox { ID = "CensorSexualDrugs", Text = "Sexual / Drugs", Checked = false, Weight = 1 },
                view:CheckBox { ID = "CensorViolence", Text = "Violence / Self-harm", Checked = false, Weight = 1 },
                view:CheckBox { ID = "CensorOther", Text = "Fraud / Terrorism", Checked = false, Weight = 1 },
            },
        },

        ui:VGroup {
            ID = "ProfilesPage", Spacing = 9,
            ui:HGroup {
                Weight = 0,
                view:Label { Text = "Manage voice profiles", StyleSheet = STYLE_TITLE, Weight = 1 },
                view:Button { ID = "BackToVoice", Text = "‹   Back to Voice", Weight = 0 },
            },
            view:Label { ID = "ProfileManagementContext", Text = "", StyleSheet = STYLE_MUTED, Weight = 0 },
            ui:HGroup {
                Weight = 0, Spacing = 7,
                view:LineEdit { ID = "NewProfileName", PlaceholderText = "New profile name", Weight = 1 },
                view:Button { ID = "CreateProfile", Text = "Create profile", StyleSheet = STYLE_ACCENT_BUTTON, Enabled = false, Weight = 0 },
            },
            ui:HGroup {
                Weight = 0, Spacing = 7,
                view:Button { ID = "ProfileStatus", Text = "Profile status", Weight = 0 },
                view:Button { ID = "ClearSamples", Text = "Clear samples", StyleSheet = STYLE_DANGER_BUTTON, Weight = 0 },
                ui:HGap(0, 1),
            },
            ui:VGap(0, 1),
        },

        -- SETTINGS -------------------------------------------------------
        ui:VGroup {
            ID = "SettingsPage", Spacing = 8,
            ui:HGroup { Weight = 0, Spacing = 8,
                view:Label { Text = "Transcription", StyleSheet = STYLE_SECTION, Weight = 1 },
                view:Label { Text = "Interface language / Язык", StyleSheet = STYLE_MUTED, Weight = 0 },
                view:ComboBox { ID = "InterfaceLanguage", Weight = 0, Events = {Activated=true},
                    ToolTip = "Change the panel language immediately. Speech recognition settings stay the same." },
            },
            ui:HGroup {
                Weight = 0, Spacing = 8,
                field("Model", view:ComboBox { ID = "SettingModel", ToolTip = "Whisper model. Small balances speed and accuracy.", Weight = 0 }),
                field("Language", view:ComboBox { ID = "SettingLanguage", ToolTip = "Force a language or let Whisper detect it automatically.", Weight = 0 }),
                field("Engine", view:ComboBox { ID = "SettingEngine", ToolTip = "Auto selects MLX on Apple Silicon and compatible engines elsewhere.", Weight = 0 }),
                field("Chunk length (sec)", view:LineEdit { ID = "SettingChunk", ToolTip = "Audio processed per Whisper chunk.", Weight = 0 }),
            },
            view:Label { ID = "SettingEngineRuntime", Text = "Current runtime: —", StyleSheet = STYLE_MICRO, Weight = 0 },

            separator("SettingsVoiceSeparator"),
            view:Label { Text = "Voice recognition", StyleSheet = STYLE_SECTION, Weight = 0 },
            ui:HGroup {
                Weight = 0, Spacing = 10,
                field("Voice threshold", view:LineEdit { ID = "SettingThreshold", ToolTip = "Higher values are stricter when deciding whether speech matches the profile.", Weight = 0 }),
                view:Label { Text = "Higher thresholds require a closer voice match.", StyleSheet = STYLE_MUTED, WordWrap = true, Weight = 2 },
            },

            separator("SettingsCensorSeparator"),
            view:Label { Text = "Auto Censor", StyleSheet = STYLE_SECTION, Weight = 0 },
            ui:HGroup {
                Weight = 0, Spacing = 8,
                field("Pad before (sec)", view:LineEdit { ID = "SettingPadBefore", ToolTip = "Extra censor time before a matched word.", Weight = 0 }),
                field("Pad after (sec)", view:LineEdit { ID = "SettingPadAfter", ToolTip = "Extra censor time after a matched word.", Weight = 0 }),
                field("Censor fade (ms)", view:LineEdit { ID = "SettingCensorFade", ToolTip = "Fade down and up around a mute or beep.", Weight = 0 }),
            },
            ui:HGroup {
                Weight = 0, Spacing = 8,
                field("Beep frequency (Hz)", view:LineEdit { ID = "SettingBeepHz", ToolTip = "Frequency of the censor tone in Beep mode.", Weight = 0 }),
                field("Beep level (dB)", view:LineEdit { ID = "SettingBeepDb", ToolTip = "Level of the censor tone.", Weight = 0 }),
                field("Source under beep (dB)", view:LineEdit { ID = "SettingBeepDuck", ToolTip = "How far the original audio is ducked under the beep.", Weight = 0 }),
            },
            view:Label { Text = "Timeline Mute keeps separate tracks. Beep and Smooth Mute use one mix.", StyleSheet = STYLE_MICRO, WordWrap = true, Weight = 0 },
            ui:HGroup {
                Weight = 0, Spacing = 7,
                view:Button { ID = "SaveSettings", Text = "Save settings", StyleSheet = STYLE_ACCENT_BUTTON, Weight = 0 },
                view:Button { ID = "EditTerms", Text = "Edit risk rules", Weight = 0 },
                ui:HGap(0, 1),
                view:Button { ID = "NavDiagnostics", Text = "Diagnostics", Weight = 0 },
            },
            view:Label { ID = "SettingsStatus", Text = "", WordWrap = true, StyleSheet = STYLE_MUTED, Weight = 0 },
            ui:VGap(0, 1),
        },

        -- DIAGNOSTICS ----------------------------------------------------
        ui:VGroup {
            ID = "DiagnosticsPage", Spacing = 8,
            ui:HGroup {
                Weight = 0,
                view:Label { Text = "Diagnostics", StyleSheet = STYLE_TITLE, Weight = 1 },
                view:Button { ID = "BackToSettings", Text = "‹   Back to Settings", Weight = 0 },
            },
            view:Label { ID = "HeaderRuntime", Text = version_label, StyleSheet = STYLE_MUTED, Weight = 0 },
            view:Label { ID = "DiagnosticsSummary", Text = "", StyleSheet = STYLE_MUTED, WordWrap = true, Weight = 0 },
            ui:HGroup {
                Weight = 0,
                Spacing = 6,
                view:Button { ID = "Diagnostics", Text = "Run diagnostics", StyleSheet = STYLE_ACCENT_BUTTON, Weight = 0 },
                view:Button { ID = "RefreshLog", Text = "Refresh log", Weight = 0 },
                view:Button { ID = "OpenLog", Text = "Open log", Weight = 0 },
                view:Button { ID = "OpenData", Text = "Open data folder", Weight = 0 },
                ui:HGap(0, 1),
            },
            ui:HGroup { Weight = 0, Spacing = 6,
                view:Label { ID = "CacheSize", Text = "Analysis cache", StyleSheet = STYLE_MUTED, WordWrap = true, Weight = 1 },
                view:Button { ID = "CacheRefresh", Text = "Measure", Weight = 0 },
                view:ComboBox { ID = "CacheGroup", Weight = 0 },
                view:Button { ID = "ClearCache", Text = "Clear selected", StyleSheet = STYLE_DANGER_BUTTON, Weight = 0 },
            },
            ui:TextEdit {
                ID = "LogView",
                ReadOnly = true,
                Weight = 1,
                StyleSheet = "background-color:#19191b; color:#c9c9cd; font-family:monospace; font-size:11px; border:1px solid #3c3c40;",
            },
        },

        -- ABOUT & UPDATES ------------------------------------------------
        ui:VGroup {
            ID = "AboutPage",
            Spacing = 8,
            view:Label { Text = "About ClipTimbre", StyleSheet = STYLE_TITLE, Weight = 0 },

            view:Label { ID = "UpdateVersion", Text = "", StyleSheet = STYLE_MUTED, WordWrap = true, Weight = 0 },
            view:Label { ID = "UpdateStatus", Text = "", StyleSheet = STYLE_MUTED, Weight = 0 },
            ui:HGroup {
                ID = "UpdateActions", Weight = 0, Spacing = 6,
                view:Button { ID = "CheckUpdates", Text = "Check for updates", StyleSheet = STYLE_ACCENT_BUTTON, Weight = 0 },
                view:Button { ID = "OpenRelease", Text = "Open release", Enabled = false, Weight = 0 },
                ui:HGap(0, 1),
            },
            separator("AboutSeparator"),
            view:Label { Text = "Project links", StyleSheet = STYLE_SECTION, Weight = 0 },
            ui:HGroup {
                ID = "ProjectLinks", Weight = 0, Spacing = 6,
                view:Button { ID = "OpenGitHub", Text = "GitHub repository", Weight = 0 },
                view:Button { ID = "OpenTelegram", Text = "Telegram @dev_dive", Weight = 0 },
                ui:HGap(0, 1),
            },
            ui:VGap(0, 1),
        },
        ui:VGroup {
            ID = "ScanPage", Spacing = 10,
            ui:HGroup { Weight = 0, Spacing = 6,
                view:Label { ID = "ScanProfile", Text = "Scan preset", StyleSheet = STYLE_SECTION, Weight = 1 },
                view:Button { ID = "LoadPreset", Text = "Load preset", StyleSheet = STYLE_QUIET, Weight = 0 },
                view:Button { ID = "SavePreset", Text = "Save preset", Weight = 0,
                    ToolTip = "Save these checks, video areas and analysis settings for the active voice profile." },
            },
            separator("ChecksSeparator"),
            ui:HGroup { Weight = 0,
                view:CheckBox { ID = "CheckVoice", Text = "Voice", Checked = true, Weight = 1 },
                view:CheckBox { ID = "CheckSpeech", Text = "Short voice pauses", Checked = true, Weight = 1,
                    ToolTip = "Uses Voice results. For long gaps or silence, open Pauses." },
                view:CheckBox { ID = "CheckSafety", Text = "Transcript && safety", Checked = true, Weight = 1 },
            },
            ui:HGroup { Weight = 0,
                view:CheckBox { ID = "CheckVideo", Text = "Still picture", Checked = true, Weight = 1 },
                view:CheckBox { ID = "CheckReplays", Text = "Replays", Checked = true, Weight = 1 },
                view:CheckBox { ID = "CheckReactions", Text = "Reactions", Checked = true, Weight = 1 },
            },
            ui:HGroup { Weight = 0,
                view:CheckBox { ID = "CheckHighlights", Text = "Highlights", Checked = true, Weight = 1 },
                view:CheckBox { ID = "CheckSmart", Text = "Smart Cut", ToolTip = "Find quiet stretches inside still video. Review in Moments.", Weight = 1 },
                view:CheckBox { ID = "CheckFaults", Text = "Technical checks", Weight = 1 },
            },
            ui:HGroup { Weight = 0,
                view:CheckBox { ID = "CheckSpeakers", Text = "All voice profiles", ToolTip = "Includes Voice. Compare saved speakers using the same audio windows.", Weight = 1 },
                view:CheckBox { ID = "CheckRange", Text = "In/Out only", Weight = 1 },
                view:Label { Text = "Range results in Moments", StyleSheet = STYLE_MUTED, Weight = 1 },
            },
            ui:HGroup { Weight = 0,
                view:Label { ID = "ScanArea", Text = "", StyleSheet = STYLE_MUTED, Weight = 1 },
                view:Button { ID = "ScanAreaEdit", Text = "Track && area…", StyleSheet = STYLE_QUIET, Weight = 0 },
                view:Button { ID = "CheckSources", Text = "Check sources", Weight = 0 },
            },
            view:Label { ID = "SourceSummary", Text = "Check for missing files and unsupported clips before scanning.", StyleSheet = STYLE_MUTED, Weight = 0 },
            view:Tree { ID = "SourceIssues", RootIsDecorated = false, AlternatingRowColors = true,
                Events = { ItemDoubleClicked = true }, Weight = 1 },
            view:Label { ID = "TranscriptFill", Text = "", Visible = false, Weight = 0,
                MinimumSize = {1, 5}, MaximumSize = {16777215, 5}, ToolTip = "Saved transcript progress" },
            view:Label { ID = "BackgroundHint", Text = "", StyleSheet = STYLE_MUTED, Visible = false, Weight = 0, WordWrap = true },
            ui:HGroup { Weight = 0,
                view:Label { ID = "ScanSummary", Text = "Checks add review markers and suggestions. No cuts are made.", WordWrap = true, StyleSheet = STYLE_MUTED, Weight = 1 },
                view:Button { ID = "RunChecks", Text = "Run selected", StyleSheet = STYLE_ACCENT_BUTTON, Weight = 0 },
            },
        },
        ui:VGroup {
            ID = "MomentsPage", Spacing = 9,
            ui:HGroup { Weight = 0,
                view:LineEdit { ID = "Phrase", PlaceholderText = "Find a word or phrase in the latest transcript", Weight = 1 },
                view:Button { ID = "FindPhrase", Text = "Search", Weight = 0 },
                view:Button { ID = "Transcript", Text = "Transcript", Weight = 0 },
                view:Button { ID = "ExportSubs", Text = "Export SRT + VTT", Weight = 0 },
            },
            ui:HGroup { Weight = 0,
                view:ComboBox { ID = "MomentFilter", Events = {Activated=true}, Weight = 0 },
                view:Label { ID = "MomentSummary", Text = "", StyleSheet = STYLE_MUTED, Weight = 1 },
                view:Button { ID = "ShowHolds", Text = "Still picture", StyleSheet = STYLE_QUIET, Weight = 0 },
            },
            view:Tree { ID = "MomentList", RootIsDecorated = false, AlternatingRowColors = true,
                Events = {ItemClicked=true, ItemDoubleClicked=true}, Weight = 1 },
            ui:HGroup { Weight = 0, Spacing = 6,
                view:Button { ID = "MarkText", Text = "Toggle cut", Weight = 0 },
                view:Button { ID = "EditText", Text = "Cut marked", Enabled = false, Weight = 0 },
                view:Button { ID = "EditSmart", Text = "Apply Smart Cut", ToolTip = "Remove all Smart Cut candidates on a copy", Weight = 0 },
                view:Button { ID = "EditHighlights", Text = "Build highlights", Weight = 0 },
                view:Label { Text = "Tracks stay editable on the copy", StyleSheet = STYLE_MUTED, WordWrap = true, Weight = 1 },
            },
            view:Label { ID = "MomentHint", Text = "", WordWrap = true, StyleSheet = STYLE_MUTED, Weight = 0 },
            ui:HGroup { Weight = 0, Spacing = 7,
                view:Button { ID = "PlayMoment", Text = "Preview", Weight = 0 },
                view:Button { ID = "JumpMoment", Text = "Go to", Weight = 0 },
                ui:HGap(0,1),
                view:Label { Text = "Future highlights", StyleSheet = STYLE_MICRO, Weight = 0 },
                view:Button { ID = "KeepMoment", Text = "More like this", Weight = 0 },
                view:Button { ID = "SkipMoment", Text = "Less like this", Weight = 0 },
            },
        },
        ui:VGroup {
            ID = "AutoPage", Spacing = 12,
            ui:VGroup {
                ID = "AutoOptions", Weight = 0, Spacing = 12,
                ui:HGroup { Weight = 0,
                    view:Label { Text = "What do you want to make?", StyleSheet = STYLE_SECTION, Weight = 1 },
                    view:Button { ID = "LastClips", Text = "Results", Visible = false, Weight = 0 },
                    view:Button { ID = "SaveAuto", Text = "Save defaults", StyleSheet = STYLE_QUIET, Weight = 0,
                        ToolTip = "Remember the mode and its settings for this voice profile." },
                },
                ui:HGroup { Weight = 0, Spacing = 6,
                    view:Button { ID = "Auto_full", Text = "Full video", Weight = 1 },
                    view:Button { ID = "Auto_clips", Text = "Short clips", Weight = 1 },
                    view:Button { ID = "Auto_reel", Text = "Highlights reel", Weight = 1.15 },
                    view:Button { ID = "Auto_youtube", Text = "YouTube", Weight = .78,
                        ToolTip = "One full watch per timeline, including commentary." },
                    view:Button { ID = "Auto_voice", Text = "Selected voice", Weight = 1 },
                },
                view:Label { ID = "AutoDescription", Text = "", WordWrap = true, StyleSheet = STYLE_MUTED, Weight = 0 },
                separator("AutoSettingsSeparator"),
                ui:Stack { ID = "AutoSettings", Weight = 0, CurrentIndex = 0,
                    ui:VGroup { ID = "AutoFull", Weight = 0, Spacing = 10,
                        ui:HGroup { Weight = 0, Spacing = 12,
                            auto_field("minimum_ms","Pause from (ms)",500,60000,100,"1500 ms = 1.5 seconds of continuous quiet."),
                            auto_field("leave_ms","Leave per pause (ms)",0,5000,50,"Split this time evenly across the two sides of the cut."),
                            auto_field("db","Silence level (dBFS)",-70,-20,1,"A lower level protects quieter sounds. Raise it for background noise."),
                        },
                        view:CheckBox { ID = "AutoSpeechGaps", Events = {Clicked=true}, Weight = 0,
                            Text = "Detect gaps in speech, even over music or game audio",
                            ToolTip = "Uses local speech detection instead of the silence level. Can remove action without dialogue." },
                        view:CheckBox { ID = "AutoStill", Events = {Clicked=true}, Text = "Only shorten pauses when the picture is still", Weight = 0 },
                    },
                    ui:VGroup { ID = "AutoClips", Weight = 0, Spacing = 10,
                        ui:HGroup { Weight = 0, Spacing = 12,
                            auto_field("count","Maximum clips",1,30,1,"Fewer clips are created if there are fewer distinct moments."),
                            auto_field("seconds","Clip length (s)",5,180,5,"Maximum length with context. Fast mode can shift a cut to a quiet point."),
                            auto_field("lead","Lead-in (s)",0,179,1,"Include preceding dialogue when it fits."),
                        },
                        ui:HGroup { Weight = 0, Spacing = 8,
                            view:ComboBox { ID = "ClipContext", Events = {Activated=true}, Weight = 0,
                                ToolTip = "Choose what to look for. Fast mode skips transcription." },
                            view:ComboBox { ID = "ClipSearch", Events = {Activated=true}, Weight = 0,
                                ToolTip = "Search speech by topic or exact words. On screen searches the picture at a YouTube reaction." },
                            view:LineEdit { ID = "ClipQuery", PlaceholderText = "Optional topic or phrase…", Weight = 1,
                                ToolTip = "Leave empty for automatic selection. The query is not saved in defaults." },
                        },
                    },
                    ui:VGroup { ID = "AutoVoice", Weight = 0, Spacing = 10,
                        ui:HGroup { Weight = 0, Spacing = 12,
                            auto_field("before_ms","Before speech (ms)",0,10000,100,"Extra context before each match."),
                            auto_field("after_ms","After speech (ms)",0,10000,100,"Extra context after each match."),
                            field("Voice profile", view:Button { ID = "AutoProfile", Text = "Choose voice…", Weight = 0 }),
                        },
                        view:Label { ID = "AutoSpeaker", Text = "", StyleSheet = STYLE_MUTED, WordWrap = true, Weight = 0 },
                    },
                    ui:VGroup { ID = "AutoYouTube", Weight = 0, Spacing = 10,
                        ui:HGroup { Weight = 0, Spacing = 12,
                            auto_field("watch_count","Maximum videos",1,30,1,"Keep up to this many watches in stream order."),
                            auto_field("watch_min","Minimum watch (s)",5,3600,5,"Skip shorter watches. There is no maximum video length."),
                            auto_field("watch_before","Before playback (s)",0,120,1,"Include your introduction when possible."),
                            auto_field("watch_after","After playback (s)",0,300,1,"Leave time for your final comments."),
                        },
                        view:Label { Text = "Keep the player controls inside the scan area. For short reactions, use Short clips.",
                            StyleSheet = STYLE_MUTED, WordWrap = true, Weight = 0 },
                    },
                },
                separator("AutoSourceSeparator"),
                ui:HGroup { Weight = 0,
                    view:CheckBox { ID = "AutoRange", Text = "In/Out only", Weight = 1,
                        ToolTip = "Full video keeps the rest unchanged. Other modes keep only matches within In/Out." },
                    view:CheckBox { ID = "AutoReplays", Events = {Clicked=true}, Text = "Video replays", Weight = 0 },
                    view:CheckBox { ID = "YouTubeVoice", Events = {Clicked=true}, Text = "Only my voice", Weight = 0,
                        ToolTip = "Require a voice sample from Voice. Also look for replies to scene changes during playback." },
                    view:Button { ID = "WebcamArea", Text = "Webcam…", Weight = 0,
                        ToolTip = "Draw a box around your face in the recording. Optional." },
                    view:Label { ID = "AutoArea", Text = "", StyleSheet = STYLE_MUTED, Weight = 1 },
                    view:Button { ID = "AutoAreaEdit", Text = "Track && area…", StyleSheet = STYLE_QUIET, Weight = 0,
                        ToolTip = "Video area used for still picture and replay detection." },
                },
            },
            ui:VGap(0, 1),
            separator("AutoSummarySeparator"),
            ui:VGroup { ID = "AutoSummary", Weight = 0, Spacing = 7,
                view:Label { Text = "Edit summary", StyleSheet = STYLE_SECTION, Weight = 0 },
                view:Label { ID = "AutoPlan", Text = "", WordWrap = true, Weight = 0 },
                view:Label { Text = "The original timeline stays intact. Unlock all tracks and enable Auto Track Selector.",
                    StyleSheet = STYLE_MUTED, WordWrap = true, Weight = 0 },
            },
            ui:HGroup { Weight = 0, Spacing = 10,
                view:Label { ID = "AutoStatus", Text = "", WordWrap = true, StyleSheet = STYLE_MUTED, Weight = 1 },
                view:Button { ID = "ReviewAuto", Text = "Find clips", Visible = false, Weight = 0,
                    ToolTip = "Review suggestions without making any edits." },
                view:Button { ID = "RunAuto", Text = "Create timelines", MinimumSize = {156,31}, StyleSheet = STYLE_ACCENT_BUTTON, Weight = 0 },
            },
        },
        ui:VGroup { ID = "ClipReviewPage", Spacing = 10,
            ui:HGroup { Weight = 0,
                view:Button { ID = "BackToAuto", Text = "Back", Weight = 0 },
                view:Label { ID = "ClipSummary", Text = "", StyleSheet = STYLE_SECTION, Weight = 1 },
                view:Button { ID = "SetWatchStart", Text = "Set start", Weight = 0, ToolTip = "Use the playhead as the first frame." },
                view:Button { ID = "SetWatchEnd", Text = "Set end", Weight = 0, ToolTip = "Use the playhead as the last frame." },
            },
            view:Tree { ID = "ClipList", RootIsDecorated = false, AlternatingRowColors = true,
                Events = {ItemClicked=true, ItemDoubleClicked=true}, Weight = 1 },
            ui:HGroup { ID = "ClipNameRow", Weight = 0, Visible = false,
                view:Label { Text = "Timeline name", Weight = 0 },
                view:LineEdit { ID = "ClipName", PlaceholderText = "Leave empty for a numbered name", Weight = 1 },
            },
            ui:TextEdit { ID = "ClipText", ReadOnly = true, MinimumSize = {0, 94},
                MaximumSize = {16777215, 94}, Weight = 0 },
            ui:HGroup { Weight = 0, Spacing = 8,
                view:Button { ID = "JumpClip", Text = "Go to", Weight = 0 },
                view:Button { ID = "PlayClip", Text = "Preview", Weight = 0 },
                view:Button { ID = "NextEvent", Text = "Next event", Weight = 0 },
                view:Button { ID = "ToggleClip", Text = "Exclude", Weight = 0 },
                ui:HGap(0, 1),
                view:Button { ID = "BuildClips", Text = "Create timelines", StyleSheet = STYLE_ACCENT_BUTTON, Weight = 0 },
            },
        },
    },

    separator("FooterSeparator"),
    ui:HGroup {
        ID = "FooterBar", Weight = 0, Spacing = 8,
        view:Label { ID = "FooterDot", Text = "●", StyleSheet = STYLE_SUCCESS, Weight = 0 },
        view:Label { ID = "FooterStatus", Text = "Ready", StyleSheet = STYLE_MUTED, WordWrap = true, Weight = 1 },
        -- Reserve room for the longer caption when a scan is suspended.
        view:Button { ID = "PauseChecks", Text = "Resume", Visible = false, Weight = 0 },
        view:Button { ID = "StopChecks", Text = "Cancel scan", Visible = false, Weight = 0,
            ToolTip = "Stop and discard this scan, including its saved progress." },
        view:Button { ID = "Refresh", Text = "Refresh", StyleSheet = STYLE_QUIET, Weight = 0 },
        view:Button { ID = "Close", Text = "Close", Weight = 0 },
    },
})
local itm = win:GetItems()
local scan_timer = ui:Timer { ID = "ScanTimer", Interval = 1000, SingleShot = true }
local context_timer = ui:Timer { ID = "ContextTimer", Interval = 1200, SingleShot = false }
local active_scan = nil
local update_job
local latest_release
local busy = false
local PAGE_VOICE, PAGE_PAUSES, PAGE_YOUTUBE, PAGE_PROFILES, PAGE_SETTINGS, PAGE_DIAGNOSTICS, PAGE_ABOUT = 0, 1, 2, 3, 4, 5, 6
local PAGE_SCAN, PAGE_MOMENTS, PAGE_AUTO, PAGE_REVIEW = 7, 8, 9, 10
local clip_review
local selected_page = PAGE_VOICE
local youtube_summary = "Not scanned"
local youtube_tooltip = ""
local risk_item_events = {}
local cached_events = {}
local risk_empty_message = "Open a timeline to scan its audio."
local profile_choices = {}
local selected_profile = ""
local timeline_controls = {
    "SetReference", "AddSample", "FindStreamer", "MarkPauses", "SelectArea", "MarkVideoPauses", "ClearVideoPauses",
    "PrevYouTube", "NextYouTube", "ClearYouTube", "AutoCensor", "Diagnostics",
}
local timeline_available = false
local last_context_key = nil
local areas, exclusions, webcams = {}, {}, {}
local moment_rows, phrase_rows, hold_rows, source_rows, shown_rows = {}, {}, {}, {}, {}
local source_summary
local preview_job, selected_row, moment_profile
local refresh_moments, restore_preset
local speech_languages = {"auto", "ru", "en"}
local engines = {"auto", "mlx", "torch-whisper", "faster-whisper"}
local cache_groups = {"Voice", "Whisper", "Video", "All"}
local checks = {"Voice","Speech","Safety","Video","Replays","Reactions","Highlights","Smart","Faults","Speakers","Range"}
local marked_text = {}
local function refresh_area()
    local area = areas[itm.VideoPauseTrack.Value]
    local n = #(exclusions[itm.VideoPauseTrack.Value] or {})
    local label = area and tr("Custom area") or tr("Full frame")
    if n > 0 then label = (area and tr("Custom") or tr("Full")) .. "  ·  " .. n .. tr(" excluded") end
    itm.AreaSummary.Text = label
    itm.ScanArea.Text = "V" .. itm.VideoPauseTrack.Value .. "  ·  " .. label ..
        ((itm.IgnoreCorners.Checked == true or tonumber(itm.IgnoreCorners.Checked) == 1) and tr("  ·  Ignore corners") or "")
    itm.WebcamArea.Text = webcams[itm.VideoPauseTrack.Value] and tr("Webcam ✓") or tr("Webcam…")
    itm.AutoArea.ToolTip = itm.ScanArea.Text
    itm.AutoArea.Text = "V" .. itm.VideoPauseTrack.Value .. "  ·  " .. (area and tr("Custom") or tr("Full"))
    itm.SelectArea.Text = (area or n>0) and tr("Edit area…") or tr("Select area…")
    itm.ResetArea.Visible = area ~= nil or n>0
end

local PAGE_IDS = {"VoicePage", "PausesPage", "YouTubePage", "ProfilesPage", "SettingsPage", "DiagnosticsPage", "AboutPage", "ScanPage", "MomentsPage", "AutoPage", "ClipReviewPage"}

local function set_risk_counts(high, review, personal)
    itm.YTCounts.Text = string.format(tr("HIGH %d    REVIEW %d    PERSONAL %d    MUTED"), high, review, personal)
end

local function update_scan_tab()
    itm.NavYouTube.Text = tr("YouTube Safety")
    itm.NavYouTube.ToolTip = youtube_summary .. (youtube_tooltip ~= "" and ("\n" .. youtube_tooltip) or "")
end

local function set_page(index)
    selected_page = index
    itm.PageStack.CurrentIndex = index
    for position, id in ipairs(PAGE_IDS) do
        -- Some Resolve builds leave inactive stack pages visible.
        itm[id].Visible = position - 1 == index
    end
    itm.NavScan.StyleSheet = index == PAGE_SCAN and STYLE_TAB_ACTIVE or STYLE_TAB
    itm.NavAuto.StyleSheet = (index == PAGE_AUTO or index == PAGE_REVIEW) and STYLE_TAB_ACTIVE or STYLE_TAB
    itm.NavMoments.StyleSheet = index == PAGE_MOMENTS and STYLE_TAB_ACTIVE or STYLE_TAB
    itm.NavVoice.StyleSheet = (index == PAGE_VOICE or index == PAGE_PROFILES) and STYLE_TAB_ACTIVE or STYLE_TAB
    itm.NavPauses.StyleSheet = index == PAGE_PAUSES and STYLE_TAB_ACTIVE or STYLE_TAB
    itm.NavYouTube.StyleSheet = index == PAGE_YOUTUBE and STYLE_TAB_ACTIVE or STYLE_TAB
    itm.NavSettings.StyleSheet = (index == PAGE_SETTINGS or index == PAGE_DIAGNOSTICS) and STYLE_QUIET_ACTIVE or STYLE_QUIET
    itm.NavAbout.StyleSheet = index == PAGE_ABOUT and STYLE_QUIET_ACTIVE or STYLE_QUIET
    pcall(function() itm.PageStack:Update() end)

    if index == PAGE_DIAGNOSTICS then
        pcall(function() itm.LogView.PlainText = sv.get_log_tail(220) end)
    end
end

local function is_checked(item)
    local v = item and item.Checked
    return v == true or tonumber(v) == 1
end

local auto_mode = "full"
local function query_hint()
    itm.ClipQuery.PlaceholderText = itm.ClipSearch.CurrentIndex == 2 and
        tr("Describe what appears in the video…") or tr("Optional topic or phrase…")
end
local function clip_search_options(index)
    local labels = {"Topic", "Exact phrase"}
    if itm.ClipContext.CurrentIndex == 5 then labels[3] = "On screen" end
    index = index or itm.ClipSearch.CurrentIndex
    L.options(itm.ClipSearch, labels, labels[index+1] and index or 0)
    query_hint()
end
local auto_descriptions = {
    full="Shorten long pauses in the mix. Keep the rest of the video in order.",
    clips="Each selected moment becomes a separate editable timeline.",
    reel="Combine selected moments into one timeline in source order.",
    youtube="One full watch per timeline, including commentary.",
    voice="Keep the selected speaker and a little context on both sides. Overlapping matches stay together.",
}
local function refresh_auto_plan()
    local video = false
    local clips = auto_mode == "clips" or auto_mode == "reel"
    local context = itm.ClipContext.CurrentIndex
    itm.AutoReplays.Visible = clips and context <= 2
    local watches = auto_mode == "youtube"
    local youtube = watches or (clips and context == 5)
    itm.YouTubeVoice.Visible, itm.WebcamArea.Visible = youtube, youtube or (clips and context == 2)
    itm.YouTubeVoice.ToolTip = watches and tr("Keep watches with at least one match for your voice.")
        or tr("Require a voice sample from Voice. Also look for replies to scene changes during playback.")
    itm.ReviewAuto.Text = watches and tr("Find watches") or tr("Find clips")
    itm.ReviewAuto.Visible = (clips or watches) and not active_scan
    itm.ClipSearch.Enabled, itm.ClipQuery.Enabled = context > 0, context > 0
    if auto_mode == "full" then
        video = is_checked(itm.AutoStill)
        local speech = is_checked(itm.AutoSpeechGaps)
        itm.Auto_db.Enabled = not speech
        itm.AutoPlan.Text = string.format(tr("Shorten pauses of %.2f s or more to %.2f s. %s"),
            itm.Auto_minimum_ms.Value/1000, itm.Auto_leave_ms.Value/1000,
            video and tr("Only detected video pauses can be cut.") or speech and tr("Action without speech can be cut.")
                or tr("Quiet sections with moving video can be cut."))
    elseif watches then
        video = true
        itm.AutoPlan.Text = tr("Keep each watch intact, including pauses. Check the boundaries before creating timelines.")
    elseif auto_mode == "voice" then
        itm.AutoPlan.Text = string.format(tr("Keep %.2f s before and %.2f s after each voice match."),
            itm.Auto_before_ms.Value/1000, itm.Auto_after_ms.Value/1000)
    else
        video = context == 5 or (context <= 2 and is_checked(itm.AutoReplays))
        local limit = itm.Auto_count.Value * itm.Auto_seconds.Value
        local plans = {
            [0]="Fast mode looks for audio peaks without transcribing speech. Search is off.",
            "Mix stories, conversations and reactions. Keep the setup and reply when possible.",
            "Find loud reactions and laughter. Select a webcam area to include facial expressions.",
            "Look for stories, questions and replies, including quiet conversations.",
            "Look for another voice followed by yours. Choose a sample on Voice. The source may be a guest or video.",
            is_checked(itm.YouTubeVoice) and "Look for your reply after a player pause or scene change. Select a sample on Voice."
                or "Look for speech or laughter when a YouTube video pauses. Include the player controls in the area.",
        }
        if context == 5 and webcams[itm.VideoPauseTrack.Value] then
            plans[5] = is_checked(itm.YouTubeVoice) and "Look for your reply after a player pause or scene change. Select a sample on Voice."
                or "Use playback, facial expressions and speech to find reactions, including silent ones."
        end
        itm.AutoPlan.Text = string.format(tr("Up to %d:%02d total. %s"), math.floor(limit/60), limit%60,
            tr(plans[context] or plans[1]))
    end
    itm.AutoArea.Visible, itm.AutoAreaEdit.Visible = video, video or (clips and context == 2)
    itm.AutoAreaEdit.ToolTip = youtube and tr("Include the player controls. Exclude chat overlays if needed.")
        or tr("Video area used for still picture and replay detection.")
end
local function choose_auto_mode(mode)
    auto_mode = auto_descriptions[mode] and mode or "full"
    for key in pairs(auto_descriptions) do
        itm["Auto_" .. key].StyleSheet = key == auto_mode and STYLE_ACCENT_BUTTON or STYLE_QUIET
    end
    itm.AutoDescription.Text = tr(auto_descriptions[auto_mode])
    local watches = auto_mode == "youtube"
    itm.AutoSettings.CurrentIndex = auto_mode == "full" and 0 or auto_mode == "voice" and 2 or watches and 3 or 1
    itm.AutoYouTube.Visible = watches
    itm.AutoFull.Visible, itm.AutoVoice.Visible = auto_mode == "full", auto_mode == "voice"
    itm.AutoClips.Visible = auto_mode == "clips" or auto_mode == "reel"
    refresh_auto_plan()
    itm.RunAuto.Text = (auto_mode == "clips" or watches) and tr("Create timelines") or tr("Create timeline")
    itm.AutoStatus.Text = tr((auto_mode == "clips" or auto_mode == "reel" or watches) and
        "Review first or create immediately." or "Analyze and build in one step.")
end
for key in pairs(auto_descriptions) do
    local mode = key
    win.On["Auto_" .. key].Clicked = function() choose_auto_mode(mode) end
end
local function update_auto_limits()
    itm.Auto_lead.Maximum = itm.Auto_seconds.Value - 1
    itm.Auto_leave_ms.Maximum = math.min(5000, itm.Auto_minimum_ms.Value - 100)
    refresh_auto_plan()
end
win.On.AutoStill.Clicked = refresh_auto_plan
win.On.AutoSpeechGaps.Clicked = refresh_auto_plan
win.On.AutoReplays.Clicked = refresh_auto_plan
win.On.YouTubeVoice.Clicked = refresh_auto_plan
function win.On.ClipContext.Activated()
    clip_search_options()
    refresh_auto_plan()
end
win.On.ClipSearch.Activated = query_hint
for _,key in ipairs({"count","leave_ms","before_ms","after_ms"}) do
    win.On["Auto_" .. key].ValueChanged = refresh_auto_plan
end
win.On.Auto_seconds.ValueChanged = update_auto_limits
win.On.Auto_minimum_ms.ValueChanged = update_auto_limits
local function read_auto_settings()
    local settings = {mode=auto_mode, context=itm.ClipContext.CurrentIndex, exact=itm.ClipSearch.CurrentIndex,
        youtube_voice=is_checked(itm.YouTubeVoice) and 1 or 0,
        still=is_checked(itm.AutoStill) and 1 or 0,
        speech_gaps=is_checked(itm.AutoSpeechGaps) and 1 or 0, replays=is_checked(itm.AutoReplays) and 1 or 0}
    for key in pairs(sv.auto_defaults) do
        if settings[key] == nil then settings[key] = itm["Auto_" .. key].Value end
    end
    return settings
end
local function show_auto_settings(settings)
    settings = settings or {}
    itm.ClipContext.CurrentIndex = settings.mode == "youtube" and 5 or tonumber(settings.context) or sv.auto_defaults.context
    clip_search_options(tonumber(settings.exact) or sv.auto_defaults.exact)
    itm.Auto_seconds.Value = tonumber(settings.seconds) or sv.auto_defaults.seconds
    itm.Auto_minimum_ms.Value = tonumber(settings.minimum_ms) or sv.auto_defaults.minimum_ms
    update_auto_limits()
    for key,default in pairs(sv.auto_defaults) do
        if key ~= "mode" and key ~= "still" and key ~= "replays" and key ~= "speech_gaps"
                and key ~= "context" and key ~= "exact" and key ~= "youtube_voice" then
            itm["Auto_" .. key].Value = tonumber(settings[key]) or default
        end
    end
    itm.AutoStill.Checked, itm.AutoReplays.Checked = tonumber(settings.still)==1, tonumber(settings.replays)==1
    itm.AutoSpeechGaps.Checked = tonumber(settings.speech_gaps)==1
    itm.YouTubeVoice.Checked = tonumber(settings.youtube_voice)==1
    choose_auto_mode(settings.mode)
end

local function format_clock(seconds)
    seconds = math.max(0, tonumber(seconds) or 0)
    local h = math.floor(seconds / 3600)
    local m = math.floor((seconds % 3600) / 60)
    local s = math.floor(seconds % 60)
    if h > 0 then return string.format("%02d:%02d:%02d", h, m, s) end
    return string.format("%02d:%02d", m, s)
end

local CATEGORY_NAMES = {
    strong_profanity = "Strong profanity",
    moderate_profanity = "Profanity",
    directed_insult = "Personal insult",
    hate_or_slur = "Slur / hate",
    sexual_content = "Sexual content",
    sexual_violence_or_child_abuse = "Sexual violence / child abuse",
    drugs = "Drugs",
    graphic_violence = "Graphic violence",
    violence = "Violence",
    self_harm = "Self-harm",
    weapons = "Weapons",
    dishonest_behavior = "Fraud / hacking",
    terrorism = "Terrorism",
    frequent_profanity = "Frequent profanity",
}

local function pretty_category(name)
    return tr(CATEGORY_NAMES[tostring(name or "")] or tostring(name or "risk"):gsub("_", " "))
end

local function compact_context(value, max_chars)
    local text = tostring(value or ""):gsub("[\r\n]+", " "):gsub("%s+", " ")
    max_chars = max_chars or 190
    local chars = 0
    for offset in text:gmatch("()[%z\1-\127\194-\244]") do
        chars = chars + 1
        if chars > max_chars then return text:sub(1, offset - 1) .. "…" end
    end
    return text
end

local function refresh_risk_tree()
    local query = tostring(itm.YTSearch.Text or ""):lower()
    local severity_filter = ({[1]="high", [2]="review"})[itm.YTSeverityFilter.CurrentIndex]
    itm.YTRisks:Clear()
    risk_item_events = {}
    local shown = 0
    for _, e in ipairs(cached_events or {}) do
        local sev = tostring(e.severity or "review")
        local blob = (tostring(e.phrase or "") .. " " .. tostring(e.context or "") .. " " .. tostring(e.category or "")):lower()
        local sev_ok = not severity_filter or severity_filter == sev
        local q_ok = query == "" or blob:find(query, 1, true) ~= nil
        if sev_ok and q_ok then
            local row = itm.YTRisks:NewItem()
            row.Text[0] = format_clock(e.start)
            row.Text[1] = tr(sev:upper())
            row.Text[2] = pretty_category(e.category)
            row.Text[3] = tostring(e.phrase or "")
            row.ToolTip[3] = row.Text[3]
            row.WhatsThis[0] = tostring(shown + 1)
            itm.YTRisks:AddTopLevelItem(row)
            shown = shown + 1
            risk_item_events[shown] = e
        end
    end
    itm.YTSelectionDetails.PlainText = shown > 0 and tr("Select a risk to read its context. Double-click to jump to the timeline.")
        or (#cached_events > 0 and tr("No risks match the current filter.") or risk_empty_message)
end

local function show_active_profile(name)
    selected_profile = name
    local index = -1
    for i, candidate in ipairs(profile_choices) do
        if candidate == name then index = i - 1; break end
    end
    itm.ProfileChoice.CurrentIndex = index
    itm.ProfileChoice.ToolTip = index >= 0 and name or tr("Choose a saved voice profile")
end

local function refresh_profiles()
    local names, active = sv.list_profiles()
    profile_choices = names
    itm.ProfileChoice:Clear()
    for _, name in ipairs(names) do itm.ProfileChoice:AddItem(name) end
    itm.ProfileChoice.Enabled = #names > 0 and not active_scan
    show_active_profile(active)
end

local function load_settings()
    local cfg = sv.get_config()
    local model_index = { tiny = 0, base = 1, small = 2, medium = 3 }
    local language_index = { auto = 0, ru = 1, en = 2 }
    local engine_index = { auto = 0, mlx = 1, ["torch-whisper"] = 2, ["faster-whisper"] = 3 }
    itm.SettingModel.CurrentIndex = model_index[tostring(cfg.ad_safety_model or "small")] or 2
    itm.SettingLanguage.CurrentIndex = language_index[tostring(cfg.ad_safety_language or "auto")] or 0
    itm.SettingEngine.CurrentIndex = engine_index[tostring(cfg.ad_safety_engine or "auto")] or 0
    itm.SettingChunk.Text = tostring(cfg.ad_safety_chunk_seconds or 600)
    itm.SettingThreshold.Text = tostring(cfg.threshold or 0.35)
    itm.SettingPadBefore.Text = tostring(cfg.youtube_censor_pad_before_seconds or 0.08)
    itm.SettingPadAfter.Text = tostring(cfg.youtube_censor_pad_after_seconds or 0.12)
    itm.SettingBeepHz.Text = tostring(cfg.youtube_censor_beep_hz or 1000)
    itm.SettingBeepDb.Text = tostring(cfg.youtube_censor_beep_db or -12.0)
    itm.SettingCensorFade.Text = tostring(cfg.youtube_censor_fade_ms or 70.0)
    itm.SettingBeepDuck.Text = tostring(cfg.youtube_censor_beep_duck_db or -36.0)
end

local function setup_tree(tree, labels, widths)
    local header = tree:NewItem()
    for i, label in ipairs(labels) do header.Text[i - 1] = tr(label) end
    tree:SetHeaderItem(header)
    tree.ColumnCount = #labels
    for i, width in ipairs(widths) do tree.ColumnWidth[i - 1] = width end
end

local function translate_headers()
    setup_tree(itm.ClipList, {"Use", "Start", "Length", "Type", "Context"}, {54, 95, 78, 123, 332})
    setup_tree(itm.SourceIssues, {"Track", "Time", "Source issue"}, {72, 92, 495})
    setup_tree(itm.MomentList, {"Start", "Length", "Type", "Context"}, {95, 78, 123, 380})
    setup_tree(itm.VoiceList, {"Match", "Start", "End", "Duration", "Similarity"}, {80, 155, 155, 115, 140})
    setup_tree(itm.PauseList, {"Pause", "Start", "Duration", "Proposed cut", "Action"}, {78, 136, 102, 110, 220})
    setup_tree(itm.YTRisks, {"Time", "Risk", "Category", "Match"}, {90, 85, 166, 220})
end
translate_headers()

-- Quantize to a fixed number of bins so even long timelines have a bounded
-- stylesheet. Manual reviews take priority when several pauses share a bin.
local function marker_map(rows, frames)
    local bins, count = {}, 240
    local scale = count / math.max(1, frames)
    for _, row in ipairs(rows) do
        local first = math.max(1, math.floor(row.frame * scale) + 1)
        local last = math.min(count, math.ceil((row.frame + row.length) * scale))
        for i = first, last do
            if row.automatic == false then bins[i] = "#b7a283"
            elseif not bins[i] then bins[i] = "#888b91" end
        end
    end
    local current = bins[1] or "#39393d"
    local stops = {"stop:0 " .. current}
    for i = 2, count do
        local color = bins[i] or "#39393d"
        if color ~= current then
            local x = (i - 1) / count
            stops[#stops + 1] = string.format("stop:%.5f %s,stop:%.5f %s", x - 0.0001, current, x, color)
            current = color
        end
    end
    return "border-radius:3px; background:qlineargradient(x1:0,y1:0,x2:1,y2:0," ..
        table.concat(stops, ",") .. ",stop:1 " .. current .. ");"
end

local review_items = {}
local function select_marker(id, frame)
    local tree, rows = itm[id .. "List"], review_items[id]
    if not rows or not rows[frame] then return end
    for _, item in ipairs(tree:SelectedItems() or {}) do item.Selected = false end
    rows[frame].Selected = true
    tree:ScrollToItem(rows[frame])
end

local function show_rows(id, rows, frames, empty)
    local tree = itm[id .. "List"]
    -- Preserve the editor's position after giving feedback on a match.
    local previous = review_items[id] and review_items[id].context == last_context_key and (tree:SelectedItems() or {})[1]
    local selected_frame = previous and tonumber(previous.WhatsThis[0])
    tree:Clear()
    review_items[id] = {context = last_context_key}
    itm[id .. "Content"].CurrentIndex = #rows > 0 and 0 or 1
    itm[id .. "Results"].Visible = #rows > 0
    itm[id .. "Map"].Visible = #rows > 0
    itm[id .. "Placeholder"].Visible = #rows == 0
    if #rows == 0 then
        itm[id .. "Empty"].Text = empty
        return
    end
    itm[id .. "Map"].StyleSheet = marker_map(rows, frames)
    for i, row in ipairs(rows) do
        local item = tree:NewItem()
        item.WhatsThis[0] = tostring(row.frame)
        item.Text[0] = string.format("%02d", i)
        item.Text[1] = row.timecode
        local duration = string.format(tr("%.2f s"), row.duration)
        if id == "Voice" then
            item.Text[2] = row.finish
            item.Text[3] = duration
            item.Text[4] = row.score and string.format("%.3f", row.score) or "—"
            item.ToolTip[4] = tr("Cosine similarity to the voice reference")
            if row.color == "Yellow" then item.TextColor[4] = REVIEW_COLOR end
        else
            item.Text[2] = duration
            item.Text[3] = row.automatic and row.cut and string.format(tr("%.2f s"), row.cut) or "—"
            item.Text[4] = row.automatic and tr("Tighten") or (tr("Review") .. (row.reason and ("  ·  " .. tr(row.reason)) or ""))
            item.ToolTip[4] = item.Text[4]
            if not row.automatic then item.TextColor[4] = REVIEW_COLOR end
        end
        tree:AddTopLevelItem(item)
        review_items[id][row.frame] = item
    end
    if selected_frame then select_marker(id, selected_frame) end
end

local pause_modes = {
    {"dialogue","No speech","Find gaps between voices, even over music or game audio. No voice sample needed."},
    {"silence","Silence","Find quiet audio across the mix. Lower the dBFS threshold to protect quiet sounds."},
    {"speaker","Selected voice gaps","Find breaks between matches for the selected voice. Gaps containing other speech stay for review."},
    {"short","Short voice pauses","Find short pauses within the selected voice using the original pause settings."},
}
local pause_labels = {}
for i,mode in ipairs(pause_modes) do pause_labels[i] = mode[2] end
L.options(itm.PauseMode, pause_labels, 0)
-- Fusion can apply Value before Minimum/Maximum and clamp it to Qt's default range.
itm.PauseMinimum.Value, itm.PauseLeave.Value, itm.PauseDb.Value = 2000, 300, -42
local function refresh_pause_mode()
    local mode = pause_modes[itm.PauseMode.CurrentIndex+1] or pause_modes[1]
    itm.PauseHint.Text = tr(mode[3])
    itm.PauseMinimum.Enabled, itm.PauseLeave.Enabled = mode[1]~="short", mode[1]~="short"
    itm.PauseDb.Enabled = mode[1]=="silence"
    itm.PauseLeave.Maximum = math.min(5000, itm.PauseMinimum.Value-100)
    return mode[1]
end
win.On.PauseMode.Activated = refresh_pause_mode
win.On.PauseMinimum.ValueChanged = refresh_pause_mode
refresh_pause_mode()

local function refresh_review(snap)
    local review = snap and snap.review or {matches = {}, pauses = {}}
    local frames = snap and snap.duration_seconds * snap.fps or 0
    local voice, pauses = review.matches, review.pauses
    local manual = 0
    for _, row in ipairs(pauses) do if not row.automatic then manual = manual + 1 end end
    for _, id in ipairs({"PrevStreamer", "NextStreamer", "ClearStreamer", "Correct", "Wrong"}) do
        itm[id].Enabled = #voice > 0
    end
    for _, id in ipairs({"PrevPause", "NextPause", "ClearPauses"}) do itm[id].Enabled = #pauses > 0 end
    itm.TightenPauses.Enabled = #pauses > manual
    itm.VoiceCount.Text = #voice > 0 and tostring(#voice) or ""
    local description = ""
    if pauses[1] then
        for _,mode in ipairs(pause_modes) do
            if mode[1] == pauses[1].search then description = tr(mode[2]) .. "  ·  " end
        end
    end
    itm.PauseCount.Text = #pauses > 0 and description .. string.format(tr("%d total  ·  %d to review"), #pauses, manual) or ""
    if selected_page ~= PAGE_VOICE and selected_page ~= PAGE_PAUSES then return end
    local is_voice = selected_page == PAGE_VOICE
    local id = is_voice and "Voice" or "Pause"
    local title, hint
    if not snap then
        title, hint = tr("Timeline unavailable"), tr("Check the current project in Resolve, then click Refresh.")
    elseif not timeline_available then
        title, hint = tr("No timeline open"), tr("Open a timeline in Resolve to see its markers here.")
    elseif is_voice and snap.reference_count == 0 and not snap.has_reference then
        title, hint = tr("Choose a voice to find"), tr("Move the playhead to clear speech, then add a sample or set a temporary reference.")
    elseif is_voice then
        title, hint = tr("No voice markers"), tr("Click Find voice to list matching sections of this timeline.")
    else
        title, hint = tr("No pause markers"), tr("Click Mark pauses. Purple markers can be shortened. Red markers are for review.")
    end
    itm[id .. "EmptyTitle"].Text = title
    show_rows(id, is_voice and voice or pauses, frames, hint)
end

local function samples(count)
    return string.format(tr(count == 1 and "%d sample" or "%d samples"), count)
end

local function update_snapshot(message)
    local ok, snap = pcall(sv.get_ui_snapshot)
    if not ok then
        last_context_key = nil
        timeline_available = false
        itm.RunAuto.Enabled, itm.ReviewAuto.Enabled = false, false
        for _, id in ipairs(timeline_controls) do itm[id].Enabled = false end
        itm.ScanYouTube.Enabled = false
        itm.RebuildYouTubeMarkers.Enabled = false
        refresh_review(nil)
        cached_events = {}
        risk_empty_message = tr("Could not read the current timeline.")
        if selected_page == PAGE_YOUTUBE then refresh_risk_tree() end
        set_risk_counts(0, 0, 0)
        youtube_summary = tr("Timeline unavailable")
        youtube_tooltip = ""
        update_scan_tab()
        itm.VoiceProfileSummary.Text = ""
        itm.HeaderContext.Text = tr("Timeline unavailable")
        itm.HeaderContext.ToolTip = ""
        itm.HeaderRuntime.Text = version_label
        itm.YTScanRuntime.Text = tr("Runtime: unavailable")
        itm.SettingEngineRuntime.Text = tr("Current runtime: unavailable")
        itm.FooterDot.StyleSheet = STYLE_ERROR
        itm.FooterStatus.Text = tr("Context error: ") .. tostring(snap)
        return
    end
    local changed = snap.context_key ~= last_context_key
    timeline_available = snap.has_timeline
    last_context_key = snap.context_key
    for _, id in ipairs(timeline_controls) do
        itm[id].Enabled = timeline_available
    end
    itm.ScanYouTube.Enabled = timeline_available and not active_scan
    itm.RebuildYouTubeMarkers.Enabled = timeline_available and snap.youtube_valid and not active_scan
    itm.AutoCensor.Enabled = timeline_available and snap.youtube_valid and snap.youtube_events > 0 and not active_scan
    itm.RunAuto.Enabled = timeline_available and not active_scan
    itm.ReviewAuto.Enabled = timeline_available and not active_scan
    itm.MarkPauses.Enabled = timeline_available and not active_scan
    itm.AutoSpeaker.Text = compact_context(snap.profile,40) .. (snap.reference_count > 0 and
        ("  ·  " .. samples(snap.reference_count)) or snap.has_reference and tr("  ·  Temporary reference") or tr("  ·  Add a voice sample first."))
    if not active_scan then
        if moment_profile ~= snap.profile then
            local loaded,settings = pcall(sv.load_auto_preset)
            show_auto_settings(loaded and settings)
            if not loaded then itm.AutoStatus.Text = tr("Could not read the auto edit defaults for this profile.") end
        end
        if changed then itm.AutoRange.Checked = false end
    end
    if changed or moment_profile ~= snap.profile then
        clip_review, itm.LastClips.Visible = nil, false
        itm.ClipList:Clear()
        itm.ClipText.PlainText = ""
        if selected_page == PAGE_REVIEW then set_page(PAGE_AUTO) end
        if not active_scan then itm.ClipQuery.Text = "" end
        marked_text = {}
        moment_profile = snap.profile
        areas, exclusions, webcams = {}, {}, {}
        moment_rows, phrase_rows, hold_rows, source_rows, shown_rows = {}, {}, {}, {}, {}
        source_summary = nil
        itm.MomentList:Clear()
        itm.SourceIssues:Clear()
        selected_row = nil
        itm.SourceSummary.Text = tr("Check for missing files and unsupported clips before scanning.")
        itm.ScanSummary.Text = tr("Checks add review markers and suggestions. No cuts are made.")
        local loaded, stored = pcall(restore_preset, false)
        if not loaded then itm.ScanSummary.Text = tr("Could not read the scan preset. Save a new preset.") end
        if not stored and snap.reference_count == 0 and not snap.has_reference then
            itm.CheckVoice.Checked, itm.CheckSpeech.Checked = false, false
        end
        if selected_page == PAGE_MOMENTS then refresh_moments() end
    end
    itm.ScanProfile.ToolTip = snap.profile
    itm.ScanProfile.Text = tr("Scan preset  ·  ") .. compact_context(snap.profile, 30)
    itm.CheckSources.Enabled = timeline_available
    itm.RunChecks.Enabled = timeline_available and not active_scan
    if changed then
        refresh_area()
        itm.YTProgressBar.Text = "0%"
        itm.YTProgressText.Text = tr("Idle")
    end
    refresh_review(snap)
    local timeline_context = snap.project .. " / " .. snap.timeline
    itm.HeaderContext.Text = timeline_available and string.format(tr("%s  ·  %s  ·  %.3g fps"),
        compact_context(timeline_context, 38), snap.duration_text, snap.fps) or compact_context(snap.project, 48)
    itm.HeaderContext.ToolTip = timeline_available and timeline_context or ""
    local rt = tr(tostring(snap.runtime_engine or "not scanned"))
    if tostring(snap.runtime_device or "") ~= "" then rt = rt .. " / " .. tostring(snap.runtime_device) end
    itm.HeaderRuntime.Text = tr("Runtime: ") .. rt .. "  •  " .. version_label
    local voice_summary = compact_context(snap.profile, 36)
    local sample_count = samples(snap.reference_count)
    itm.VoiceProfileSummary.Text = sample_count .. (snap.has_reference and tr("  ·  Temporary reference set") or "")
    itm.FindStreamer.Enabled = timeline_available and (snap.reference_count > 0 or snap.has_reference == true)
    itm.ProfileManagementContext.ToolTip = snap.profile
    itm.ProfileManagementContext.Text = voice_summary .. "  ·  " .. sample_count
    if snap.profile ~= selected_profile then show_active_profile(snap.profile) end

    cached_events = snap.youtube_rows
    risk_empty_message = not timeline_available and tr("Open a timeline to scan its audio.")
        or (snap.youtube_valid and tr("No risks found in this scan.") or tr("Scan this timeline to see its results."))
    if selected_page == PAGE_YOUTUBE then refresh_risk_tree() end

    if snap.youtube_valid then
        youtube_summary = string.format(tr("%d high / %d review"), snap.youtube_high, snap.youtube_review)
        youtube_tooltip = tr("Last scan: ") .. tostring(snap.youtube_scanned_text)
    else
        youtube_summary = timeline_available and tr("Not scanned") or tr("No timeline open")
        youtube_tooltip = snap.youtube_problem == "YouTube scan state is missing" and "" or tr(snap.youtube_problem)
    end
    itm.YTScanRuntime.ToolTip = youtube_tooltip
    update_scan_tab()
    local personal_count = 0
    if snap.youtube_valid then
        for _, event in ipairs(cached_events or {}) do
            if tostring(event.category or "") == "directed_insult" then personal_count = personal_count + 1 end
        end
    end
    set_risk_counts(snap.youtube_high, snap.youtube_review, personal_count)
    itm.YTScanRuntime.Text = tr("Runtime: ") .. rt
    itm.SettingEngineRuntime.Text = tr("Current runtime: ") .. rt
    local timeline_name = timeline_available and snap.timeline or tr("No timeline open")
    local counts = string.format(tr(" (%d samples) · %d high / %d review"), snap.reference_count, snap.youtube_high, snap.youtube_review)
    itm.DiagnosticsSummary.Text = compact_context(timeline_name, 20) .. " · " .. compact_context(snap.profile, 20) .. counts
    itm.DiagnosticsSummary.ToolTip = timeline_name .. " · " .. snap.profile .. counts
    if message then itm.FooterStatus.Text = timeline_available and tr(message) or tr("No timeline open") end
    itm.FooterDot.StyleSheet = timeline_available and STYLE_SUCCESS or STYLE_MUTED
end

local function run_action(label, fn, after)
    label = tr(label)
    if busy or active_scan then return end
    busy = true
    itm.FooterDot.StyleSheet = STYLE_WARN
    itm.FooterStatus.Text = label .. "…"
    local ok, err = pcall(fn)
    busy = false
    if ok then
        update_snapshot(label .. tr(" — done"))
        if after then pcall(after) end
    else
        itm.FooterDot.StyleSheet = STYLE_ERROR
        itm.FooterStatus.Text = compact_context(label .. " — " .. L.error_text(err), 100)
        print("ClipTimbre UI error: " .. tostring(err))
    end
end

local function run_timeline_ui_action(label, fn)
    label = tr(label)
    if busy or active_scan then return end
    busy = true
    itm.FooterDot.StyleSheet = STYLE_WARN
    itm.FooterStatus.Text = label .. "…"
    win:Hide()
    local ok, result = pcall(fn)
    win:Show()
    set_page(selected_page)
    busy = false
    if ok and type(result) == "string" then update_snapshot(result)
    elseif ok then update_snapshot(result and (tr("Created ") .. result:GetName()) or (label .. tr(" — cancelled")))
    else
        itm.FooterDot.StyleSheet = STYLE_ERROR
        itm.FooterStatus.Text = compact_context(label .. " — " .. L.error_text(result), 100)
        print("ClipTimbre UI error: " .. tostring(result))
    end
end

local function youtube_censor_options()
    local mode = ({"beep","mute","timeline_mute"})[itm.CensorMode.CurrentIndex+1] or "beep"
    return {
        mode = mode,
        category_label = pretty_category,
        include_high = is_checked(itm.CensorHigh),
        include_review = is_checked(itm.CensorReview),
        profanity = is_checked(itm.CensorProfanity),
        personal = is_checked(itm.CensorPersonal),
        hate = is_checked(itm.CensorHate),
        sexual_drugs = is_checked(itm.CensorSexualDrugs),
        violence = is_checked(itm.CensorViolence),
        other_sensitive = is_checked(itm.CensorOther),
    }
end

local function jump(id, fn)
    if busy then return end
    local ok, tc, frame = pcall(fn)
    if not ok then
        itm.FooterStatus.Text = L.error_text(tc)
        itm.FooterDot.StyleSheet = STYLE_ERROR
        return
    end
    if id and frame then select_marker(id, frame) end
    itm.FooterStatus.Text = tr("Playhead  ·  ") .. tc
    itm.FooterDot.StyleSheet = STYLE_SUCCESS
end

-- Analyze and Moments -------------------------------------------------------
local function options_from_panel(opt)
    local track = itm.VideoPauseTrack.Value
    local options = opt or {}
    if not opt then
        for _, name in ipairs(checks) do options[name:lower()] = is_checked(itm["Check"..name]) end
    end
    options.track, options.crop, options.corners = track, crop.encode(areas[track] or crop.full()), is_checked(itm.IgnoreCorners)
    options.webcam = webcams[track] and crop.encode(webcams[track]) or nil
    options.exclusions = {}
    for _, box in ipairs(exclusions[track] or {}) do table.insert(options.exclusions, crop.encode(box)) end
    return options
end

function win.On.SavePreset.Clicked()
    run_action("Save profile preset", function()
        local options, flags = options_from_panel(), {}
        for _,name in ipairs(checks) do flags[#flags+1] = options[name:lower()] and "1" or "0" end
        local lines = {table.concat(flags), options.track, options.corners and "1" or "0"}
        for n=1,128 do
            if areas[n] or (exclusions[n] and #exclusions[n]>0) then
                local boxes = {n, crop.encode(areas[n] or crop.full())}
                for _,box in ipairs(exclusions[n] or {}) do boxes[#boxes+1] = crop.encode(box) end
                lines[#lines+1] = table.concat(boxes, ":")
            end
        end
        sv.save_preset(table.concat(lines,"|"))
        itm.LoadPreset.Enabled = true
    end)
end

restore_preset = function(apply)
    local raw = sv.load_preset(apply)
    itm.LoadPreset.Enabled = raw ~= nil
    if not raw then
        if apply then error("Save a preset for this profile first") end
        for i, name in ipairs(checks) do itm["Check"..name].Checked = i<=7 end
        itm.VideoPauseTrack.Value, itm.IgnoreCorners.Checked = 1, false
        refresh_area()
        return
    end
    local flags, track, corners, rest = raw:match("^([01]+)|(%d+)|([01])(.*)$")
    if not flags or (#flags ~= #checks and #flags ~= 7) then error("Invalid scan preset") end
    areas, exclusions = {}, {}
    for group in rest:gmatch("|([^|]+)") do
        local id, box, zones = group:match("^(%d+):([%d,]+)(.*)$")
        local n = tonumber(id)
        if n and n>=1 and n<=128 then
            areas[n] = box ~= "0,0,100,100" and crop.decode(box,10) or nil
            exclusions[n] = {}
            for value in zones:gmatch(":([%d,]+)") do
                local rect = crop.decode(value,2)
                if rect and #exclusions[n]<8 then table.insert(exclusions[n],rect) end
            end
        end
    end
    for i,name in ipairs(checks) do itm["Check"..name].Checked = flags:sub(i,i)=="1" end
    itm.VideoPauseTrack.Value, itm.IgnoreCorners.Checked = tonumber(track), corners=="1"
    refresh_area()
    if apply then load_settings() end
    return true
end
function win.On.LoadPreset.Clicked()
    run_action("Load profile preset",function() restore_preset(true) end)
end

local function show_error(message)
    itm.FooterStatus.Text = compact_context(L.error_text(message), 155)
    itm.FooterDot.StyleSheet = STYLE_ERROR
end
local function attach_checks(job)
    active_scan = job
    itm.PauseSearch.Enabled, itm.MarkPauses.Enabled = false, false
    if job.options.pause_mode then
        for i,mode in ipairs(pause_modes) do
            if mode[1] == job.options.pause_mode then itm.PauseMode.CurrentIndex = i-1 end
        end
        if job.options.pause_mode ~= "short" then
            itm.PauseMinimum.Value = math.floor(job.cfg.pause_trim_min_seconds*1000+.5)
            itm.PauseDb.Value = job.options.silence_db or -42
        end
        refresh_pause_mode()
        if job.options.pause_mode ~= "short" then itm.PauseLeave.Value = math.floor(job.cfg.pause_trim_target_seconds*1000+.5) end
        set_page(PAGE_PAUSES)
    end
    itm.AutoOptions.Enabled, itm.RunAuto.Visible, itm.ReviewAuto.Visible = false, false, false
    if job.options.auto then
        if job.options.auto.webcam then
            webcams[job.options.track] = crop.decode(job.options.auto.webcam,5)
            refresh_area()
        end
        show_auto_settings(job.options.auto)
        itm.ClipQuery.Text = job.options.auto.query or ""
        itm.AutoRange.Checked = job.region ~= nil
        set_page(PAGE_AUTO)
    end
    itm.AutoStatus.Text = job.options.auto and job.options.auto.review ~= 1 and tr("Preparing an editable copy…") or tr("Analysis in progress.")
    itm.RunChecks.Visible, itm.ProfileChoice.Enabled, itm.ScanYouTube.Enabled = false, false, false
    itm.PauseChecks.Visible, itm.StopChecks.Visible, itm.BackgroundHint.Visible = true, true, true
    itm.PauseChecks.Text = tr("Pause")
    itm.PauseChecks.Enabled, itm.StopChecks.Enabled = false, true
    itm.FooterDot.StyleSheet = STYLE_WARN
    itm.ScanSummary.Text, itm.FooterStatus.Text = tr("Starting checks…"), tr("Starting checks…")
    itm.BackgroundHint.Text = tr("Preparing sources…")
    for _,name in ipairs(checks) do
        local item = itm["Check"..name]
        if not job.options.auto and not job.options.pause_mode then item.Checked = job.options[name:lower()] == true end
        item.Enabled = false
    end
    itm.ScanAreaEdit.Enabled = false
    scan_timer:Start()
end

local function run_checks(opt)
    if busy or active_scan then return end
    if sv.get_ui_context_key() ~= last_context_key then update_snapshot("Timeline changed. Check scan options."); return end
    busy = true
    local ok, job = pcall(sv.start_checks, options_from_panel(opt))
    busy = false
    if not ok then
        show_error(job)
        if opt and opt.auto then itm.AutoStatus.Text = itm.FooterStatus.Text end
        return
    end
    attach_checks(job)
end
function win.On.RunChecks.Clicked() run_checks() end
function win.On.NavAuto.Clicked() set_page(PAGE_AUTO); update_snapshot(); refresh_area() end
function win.On.AutoAreaEdit.Clicked() set_page(PAGE_PAUSES); update_snapshot() end
function win.On.AutoProfile.Clicked() set_page(PAGE_VOICE); update_snapshot() end
function win.On.SaveAuto.Clicked()
    run_action("Save auto edit defaults",function() sv.save_auto_preset(read_auto_settings()) end,
        function() itm.AutoStatus.Text = tr("Defaults saved for ") .. compact_context(moment_profile,32) end)
end
function win.On.RunAuto.Clicked()
    run_checks({auto=read_auto_settings(), range=is_checked(itm.AutoRange), query=itm.ClipQuery.Text})
end
function win.On.ReviewAuto.Clicked()
    run_checks({auto=read_auto_settings(), range=is_checked(itm.AutoRange), query=itm.ClipQuery.Text, review=true})
end
function win.On.PauseChecks.Clicked()
    if not active_scan or active_scan.cancel_requested then return end
    local ok, reason = pcall(active_scan.paused and sv.resume_checks or sv.pause_checks, active_scan)
    if not ok then show_error(reason); return end
    itm.PauseChecks.Enabled = false
end
function win.On.StopChecks.Clicked()
    if active_scan and not active_scan.cancel_requested then sv.cancel_checks(active_scan) end
end
function win.On.NavScan.Clicked() set_page(PAGE_SCAN); update_snapshot(); refresh_area() end
function win.On.ScanAreaEdit.Clicked() set_page(PAGE_PAUSES); update_snapshot() end

local function add_row(tree,index,fields)
    local item = tree:NewItem()
    item.WhatsThis[0] = tostring(index)
    for i,text in ipairs(fields) do item.Text[i-1] = text; item.ToolTip[i-1] = text end
    tree:AddTopLevelItem(item)
    return item
end
local function show_sources()
    itm.SourceIssues:Clear()
    itm.SourceSummary.Text = source_summary and string.format(tr(source_summary.format), unpack(source_summary.values))
        or tr("Check for missing files and unsupported clips before scanning.")
    itm.SourceSummary.StyleSheet = #source_rows > 0 and STYLE_WARN or STYLE_MUTED
    for i,issue in ipairs(source_rows) do
        local reason, name = issue.detail:match("^(.-)(  ·  .+)$")
        add_row(itm.SourceIssues,i,{issue.kind,format_clock(issue.start), tr(reason or issue.detail) .. (name or "")})
    end
    if source_summary and #source_rows == 0 then add_row(itm.SourceIssues,0,{"","", tr("No source issues detected.")}) end
end
function win.On.CheckSources.Clicked()
    if not timeline_available then return end
    local ok, issues, _, data = pcall(sv.check_sources, itm.VideoPauseTrack.Value)
    if not ok then show_error(issues); return end
    source_rows, source_summary = issues, data
    show_sources()
end
function win.On.SourceIssues.ItemDoubleClicked(ev)
    local issue = ev.item and source_rows[tonumber(ev.item.WhatsThis[0])]
    if issue then jump(nil,function() return sv.jump_seconds(last_context_key,issue.start) end) end
end

local function preview(row, review)
    if preview_job then return end
    if not row then show_error("Select a result first"); return end
    if review and review.options.auto.mode == "youtube" then
        jump(nil, function() return sv.jump_seconds(review.context_key,row.start,review) end)
        return
    end
    local ok, job = pcall(sv.start_preview, last_context_key, row.track or itm.VideoPauseTrack.Value, row.start, row.finish, review)
    if not ok then show_error(job); return end
    preview_job = job
    itm.FooterStatus.Text = tr("Preparing source preview…")
end
function win.On.PlayPause.Clicked()
    local item = (itm.PauseList:SelectedItems() or {})[1]
    local frame = item and tonumber(item.WhatsThis[0])
    if not frame then show_error("Select a speech pause first"); return end
    local snap = sv.get_ui_snapshot()
    if snap.context_key == last_context_key then
        for _,r in ipairs(snap.review.pauses) do
            if r.frame == frame then preview({start=frame/snap.fps,finish=(frame+r.length)/snap.fps}); return end
        end
    end
    show_error("Pause changed. Refresh the list.")
end

local filters = {"All moments", "Highlights", "Reactions", "Replays", "Still picture", "Search / transcript", "Smart Cut", "Technical checks", "Speakers"}
L.options(itm.MomentFilter, filters, 0)
local function moment_text(row)
    local text = row.detail or ""
    -- Never translate transcript text, user profile names or the source data used for ratings.
    if row.kind=="Phrase" or row.kind=="Transcript" or row.kind=="Speaker" or row.kind=="Risk" then return text end
    local prefix, rest = text:match("^(%S+) · (.+)$")
    if row.kind ~= "Highlight" then prefix = nil end
    local value = prefix and rest or text
    local seconds = value:match("^Earlier at ([%d.]+) s$")
    value = seconds and string.format(tr("Earlier at %s s"),seconds) or tr(value)
    return prefix and (tr(prefix) .. " · " .. value) or value
end

local selected_item
local function select_row(row, item)
    selected_row, selected_item = row, item
    itm.PlayMoment.Enabled, itm.JumpMoment.Enabled = row ~= nil, row ~= nil
    itm.MarkText.Enabled = row and (row.kind=="Phrase" or row.kind=="Transcript") or false
    local rate = row and not row.rated and (row.kind=="Highlight" or row.kind=="Replay" or row.kind=="Shout?" or row.kind=="Laughter?")
    itm.KeepMoment.Enabled, itm.SkipMoment.Enabled = not not rate, not not rate
    itm.MomentHint.ToolTip = row and moment_text(row) or ""
    itm.MomentHint.Text = row and compact_context(moment_text(row), 80) or tr("Double-click to jump. Reactions are estimates based on sound patterns.")
end

-- Fusion sizes buttons from their initial captions. Keep changing numbers in the flexible summary.
local smart_duration = 0
local function update_moment_summary()
    local count = 0
    for _ in pairs(marked_text) do count = count + 1 end
    itm.EditText.Enabled = count > 0
    itm.MomentSummary.Text = string.format(tr(#shown_rows == 1 and "%d result" or "%d results"), #shown_rows)
        .. (count > 0 and string.format(tr("  ·  %d marked"), count) or "")
        .. (smart_duration > 0 and (tr("  ·  Smart Cut ") .. format_clock(smart_duration)) or "")
end

refresh_moments = function()
    local filter = itm.MomentFilter.CurrentIndex
    local source = filter==5 and phrase_rows or filter==4 and hold_rows or moment_rows
    shown_rows = {}
    itm.MomentList:Clear()
    select_row(nil)
    for _,r in ipairs(source) do
        if filter==0 or filter==4 or filter==5 or (filter==6 and r.kind=="Smart Cut") or
            (filter==7 and ({Silence=true,Peak=true,["Level jump"]=true,["Long freeze"]=true,["Black frame"]=true})[r.kind]) or
            (filter==8 and r.kind=="Speaker") or (filter==1 and r.kind=="Highlight") or
            (filter==2 and (r.kind=="Laughter?" or r.kind=="Shout?")) or (filter==3 and r.kind=="Replay") then
            shown_rows[#shown_rows+1] = r
            add_row(itm.MomentList,#shown_rows,{format_clock(r.start),string.format(tr("%.1f s"),r.finish-r.start),tr(marked_text[r] and "Cut" or r.kind),moment_text(r)})
        end
    end
    local smart, highlights = 0, 0
    for _,row in ipairs(moment_rows) do
        if row.kind=="Smart Cut" then smart=smart+row.finish-row.start end
        if row.kind=="Highlight" then highlights=highlights+1 end
    end
    itm.EditSmart.Enabled, itm.EditHighlights.Enabled = smart>0, highlights>0
    smart_duration = smart
    update_moment_summary()
    if #shown_rows==0 then
        itm.MomentHint.Text = filter==5 and tr("No matches. Try a shorter phrase.") or
            filter==4 and tr("Mark still frames on the Pauses tab first.") or tr("Run the selected checks on Analyze to see suggestions.")
    end
end
local function review_holds()
    local ok, rows = pcall(sv.video_rows)
    if not ok then show_error(rows); return end
    hold_rows = rows
    set_page(PAGE_MOMENTS)
    itm.MomentFilter.CurrentIndex = 4
    refresh_moments()
end
function win.On.ReviewHolds.Clicked() review_holds() end
function win.On.ShowHolds.Clicked() review_holds() end
function win.On.NavMoments.Clicked()
    set_page(PAGE_MOMENTS)
    update_snapshot()
    if itm.MomentFilter.CurrentIndex==4 then review_holds() else refresh_moments() end
end
function win.On.MomentFilter.Activated()
    if itm.MomentFilter.CurrentIndex==4 then review_holds() else refresh_moments() end
end
local function lookup(transcript)
    local query
    if not transcript then query=tostring(itm.Phrase.Text or "") end
    marked_text = {}
    local ok, rows = pcall(sv.lookup,query)
    if not ok then
        phrase_rows = {}
        itm.MomentFilter.CurrentIndex = 5
        refresh_moments()
        show_error(rows)
        itm.MomentHint.Text = tr("Run Transcript & safety on Analyze before searching.")
        return
    end
    phrase_rows = rows
    itm.MomentFilter.CurrentIndex = 5
    refresh_moments()
    itm.FooterStatus.Text = tr("Transcript searched")
    itm.FooterDot.StyleSheet = STYLE_SUCCESS
end
function win.On.Transcript.Clicked() lookup(true) end
function win.On.ExportSubs.Clicked()
    run_action("Export subtitles",function() sv.lookup(nil,true) end)
end
function win.On.MarkText.Clicked()
    local row=selected_row
    if not row or (row.kind~="Phrase" and row.kind~="Transcript") then return end
    marked_text[row]=not marked_text[row] or nil
    update_moment_summary()
    if selected_item then selected_item.Text[2]=tr(marked_text[row] and "Cut" or row.kind) end
end
function win.On.EditText.Clicked()
    local rows={}
    for row in pairs(marked_text) do rows[#rows+1]=row end
    run_timeline_ui_action("Text edit",function() return sv.edit_copy(rows,"Text") end)
end
function win.On.EditSmart.Clicked()
    run_timeline_ui_action("Smart Cut",function() return sv.edit_copy(moment_rows,"Smart Cut") end)
end
function win.On.EditHighlights.Clicked()
    run_timeline_ui_action("Highlights",function() return sv.edit_copy(moment_rows,"Highlight") end)
end
function win.On.FindPhrase.Clicked() lookup() end
function win.On.Phrase.ReturnPressed() lookup() end
function win.On.MomentList.ItemClicked(ev)
    if ev.item then select_row(shown_rows[tonumber(ev.item.WhatsThis[0])], ev.item) end
end
local function jump_moment()
    if selected_row then jump(nil, function() return sv.jump_seconds(last_context_key, selected_row.start) end) end
end
function win.On.MomentList.ItemDoubleClicked(ev)
    if ev.item then select_row(shown_rows[tonumber(ev.item.WhatsThis[0])], ev.item); jump_moment() end
end
function win.On.JumpMoment.Clicked() jump_moment() end
function win.On.PlayMoment.Clicked() preview(selected_row) end
local function rate(vote)
    local row = selected_row
    if not row or row.rated then return end
    local kind = row.kind=="Highlight" and row.detail:match("^(%S+)") or row.kind
    local ok, err = pcall(sv.rate_moment, kind, vote)
    if not ok then show_error(err); return end
    row.rated = vote
    itm.MomentHint.ToolTip = ""
    itm.MomentHint.Text = tr("Saved for future highlights  ·  ") .. tr(kind) .. (vote=="keep" and "  ↑" or "  ↓")
    itm.KeepMoment.Enabled, itm.SkipMoment.Enabled = false, false
end
function win.On.KeepMoment.Clicked() rate("keep") end
function win.On.SkipMoment.Clicked() rate("skip") end

local function save_clip_name()
    local row = clip_review and clip_review.editing
    if row then
        row.title = sv.timeline_name(itm.ClipName.Text)
        row.item.Text[4] = row.title ~= "" and row.title or row.excerpt
    end
end

local function update_clip_selection(index)
    local review = clip_review
    if not review or not review.rows[index] then return end
    save_clip_name()
    review.index = index
    local row = review.rows[index]
    if sv.youtube_names(review.job.options.auto) then
        itm.ClipName.Text = row.title or ""
        itm.ClipName.CursorPosition = 0
        review.editing = row
    end
    local steps, pauses, first = {}, 0, 1
    row.events = {}
    local watches = review.job.options.auto.mode == "youtube"
    for _,step in ipairs(row.steps or {}) do
        if row.start <= step.at and step.at <= row.finish then
            if step.kind == "Player pause" then pauses = pauses+1 end
            if step.kind ~= "Playback" and step.kind ~= "Watch end" and step.at < row.finish then
                row.events[#row.events+1] = step
            end
            if row.selected_step == step then first = math.max(1,#steps) end
            local mark = row.selected_step == step and "▶ " or ""
            steps[#steps+1] = mark .. format_clock(step.at) .. " " .. tr(step.kind)
        end
    end
    itm.NextEvent.Visible = #row.events > 0 and (watches or #row.events > 1)
    local text = {}
    if watches then
        text[#text+1] = format_clock(row.start) .. " – " .. format_clock(row.finish) ..
            "  ·  " .. string.format(tr("Player pauses: %d"),pauses)
    elseif row.trigger and #steps == 0 then
        text[#text+1] = string.format(tr("Reaction at %s  ·  Estimated scene"),format_clock(row.trigger))
    end
    if watches and row.scan_end and row.finish >= row.scan_end-1/review.job.fps then
        text[#text+1] = tr("End of scan reached. The video may continue.")
    end
    if #steps > 0 then
        local last = math.min(#steps,first+3)
        text[#text+1] = (first>1 and "… " or "") .. table.concat(steps,"  →  ",first,last) .. (last<#steps and " …" or "")
    end
    if review.job.face_frames == 0 then text[#text+1] = tr("No clear face in the webcam area.") end
    text[#text+1] = row.excerpt ~= "" and row.excerpt or tr("No transcript for this clip.")
    itm.ClipText.PlainText = table.concat(text,"\n")
    itm.ToggleClip.Text = row.skip and tr("Include") or tr("Exclude")
    local count, total = 0, 0
    for _,candidate in ipairs(review.rows) do
        if not candidate.skip then
            count, total = count+1, total+candidate.finish-candidate.start
        end
    end
    itm.ClipSummary.Text = string.format(tr("Selected %d of %d  ·  %s"),count,#review.rows,format_clock(total+.5))
    itm.BuildClips.Enabled = count > 0
end

local function show_clips()
    local review = clip_review
    if not review then return end
    save_clip_name()
    review.editing = nil
    itm.ClipNameRow.Visible = sv.youtube_names(review.job.options.auto)
    local watches = review.job.options.auto.mode == "youtube"
    itm.SetWatchStart.Visible, itm.SetWatchEnd.Visible = watches, watches
    itm.ClipList:Clear()
    for i,row in ipairs(review.rows) do
        local reason, excerpt = row.detail:match("^(.-) · (.*)$")
        if (watches or review.job.options.auto.context == 5) and excerpt then
            local scene, speech = excerpt:match("^(.-) · (.*)$")
            excerpt = tr(scene or excerpt) .. (speech and (" · " .. speech) or "")
        end
        row.excerpt, row.track = excerpt or "", review.job.options.track
        row.item = add_row(itm.ClipList, i, {row.skip and "–" or "✓",format_clock(row.start),
            format_clock(row.finish-row.start+.5),tr(reason or row.detail),
            row.title and row.title ~= "" and row.title or row.excerpt})
    end
    review.rows[review.index].item.Selected = true
    update_clip_selection(review.index)
    itm.JumpClip.Text = watches and tr("To end") or review.job.options.auto.context == 5 and tr("Go to reaction") or tr("Go to")
    itm.PlayClip.Text = watches and tr("To start") or tr("Preview")
    itm.BuildClips.Text = (watches or review.job.options.auto.mode == "clips") and tr("Create timelines") or tr("Create timeline")
    set_page(PAGE_REVIEW)
end
local function adjust_watch(ending)
    local review = clip_review
    if not review then return end
    local ok, err = pcall(sv.adjust_watch,review.job,review.rows,review.index,ending)
    if not ok then show_error(err); return end
    show_clips()
    itm.FooterStatus.Text = tr("Watch boundaries updated")
end
function win.On.SetWatchStart.Clicked() adjust_watch(false) end
function win.On.SetWatchEnd.Clicked() adjust_watch(true) end
function win.On.BackToAuto.Clicked() set_page(PAGE_AUTO) end
function win.On.LastClips.Clicked() show_clips() end
function win.On.ClipList.ItemClicked(ev)
    if ev.item then update_clip_selection(tonumber(ev.item.WhatsThis[0])) end
end
function win.On.NextEvent.Clicked()
    if not clip_review then return end
    local job, row = clip_review.job, clip_review.rows[clip_review.index]
    if #row.events == 0 then return end
    local index = 1
    for i,step in ipairs(row.events) do
        if row.selected_step == step then index = i % #row.events + 1; break end
    end
    row.selected_step = row.events[index]
    update_clip_selection(clip_review.index)
    jump(nil, function() return sv.jump_seconds(job.context_key,row.selected_step.at,job) end)
end
function win.On.JumpClip.Clicked()
    if not clip_review then return end
    local job, row = clip_review.job, clip_review.rows[clip_review.index]
    local at = job.options.auto.mode == "youtube" and row.finish-1/job.fps or row.trigger or row.start
    jump(nil, function() return sv.jump_seconds(job.context_key, at, job) end)
end
function win.On.PlayClip.Clicked()
    if clip_review then preview(clip_review.rows[clip_review.index],clip_review.job) end
end
function win.On.ClipList.ItemDoubleClicked(ev)
    if not ev.item or not clip_review then return end
    update_clip_selection(tonumber(ev.item.WhatsThis[0]))
    preview(clip_review.rows[clip_review.index],clip_review.job)
end
function win.On.ToggleClip.Clicked()
    if not clip_review then return end
    local row = clip_review.rows[clip_review.index]
    row.skip = not row.skip
    row.item.Text[0] = row.skip and "–" or "✓"
    update_clip_selection(clip_review.index)
end
function win.On.BuildClips.Clicked()
    if not clip_review then return end
    save_clip_name()
    local job, rows = clip_review.job, {}
    for _,row in ipairs(clip_review.rows) do
        if not row.skip then rows[#rows+1] = row end
    end
    if #rows == 0 then return end
    run_timeline_ui_action("Auto edit", function() return sv.build_auto_edit(job, rows) end)
    itm.AutoStatus.Text = itm.FooterStatus.Text
end

local function poll_checks_ui()
    local job = active_scan
    local ok, status = pcall(sv.poll_checks, job)
    if not ok then status={done=true, failed=true, error=status} end
    if not status.done then
        local exporting = job.source and job.source.poll ~= nil
        if job.detach_when_ready and not exporting then sv.detach_checks(job); disp:ExitLoop(); return end
        local detail = job.cancel_requested and tr("Cancelling…") or status.detail
        itm.ScanSummary.Text = detail
        itm.FooterStatus.Text = detail .. "   ·   " .. format_clock(status.elapsed_seconds)
        itm.PauseChecks.Text = status.paused and tr("Resume") or tr("Pause")
        itm.StopChecks.Text = (status.paused or status.waiting) and tr("Discard") or tr("Cancel scan")
        itm.PauseChecks.Enabled = not exporting and not status.waiting and not job.cancel_requested
            and (not job.pause_requested or status.paused == true)
        itm.StopChecks.Enabled = not job.cancel_requested
        itm.BackgroundHint.Text = exporting and tr("Exporting audio in Resolve. The panel can close once the export finishes.")
            or status.waiting and tr("Saved results will be applied when you return.")
            or status.paused and tr("Progress saved. Resume retries the unfinished stage.")
            or tr("You can close this panel. Reopen ClipTimbre to check progress or apply results.")
        itm.AutoStatus.Text = detail .. "  ·  " .. (job.options.auto and job.options.auto.review ~= 1 and not exporting and not status.paused
            and tr("The edit will run when this panel is open on the original timeline.") or itm.BackgroundHint.Text)
        itm.TranscriptFill.Visible = status.percent ~= nil
        if status.percent then
            local f = math.max(0, math.min(.999, status.percent/100))
            if status.saved and status.saved > 0 then
                itm.ScanSummary.Text = detail .. "    ·    " .. format_clock(status.saved) .. " / " .. format_clock(status.duration)
            end
            itm.TranscriptFill.StyleSheet = string.format("border-radius:2px; background:qlineargradient(x1:0,y1:0,x2:1,y2:0,stop:0 #bcc5cc,stop:%.4f #bcc5cc,stop:%.4f #38383c,stop:1 #38383c);",f,f+.001)
            itm.YTProgressBar.Text = string.format("%.1f%%",status.percent)
            itm.YTProgressText.Text = itm.ScanSummary.Text
        end
        scan_timer:Start()
        return
    end
    active_scan = nil
    itm.PauseSearch.Enabled = true
    itm.AutoOptions.Enabled, itm.RunAuto.Visible = true, true
    choose_auto_mode(auto_mode)
    itm.StopChecks.Visible, itm.PauseChecks.Visible, itm.BackgroundHint.Visible, itm.TranscriptFill.Visible = false,false,false,false
    itm.RunChecks.Visible, itm.ScanAreaEdit.Enabled = true, true
    for _,name in ipairs(checks) do itm["Check"..name].Enabled = true end
    if job.options.safety then itm.YTProgressBar.Text, itm.YTProgressText.Text = "0%", tr("Idle") end
    itm.ProfileChoice.Enabled = #profile_choices>0
    update_snapshot(tr("Ready"))
    if status.failed then
        show_error(status.error)
        itm.ScanSummary.Text = itm.FooterStatus.Text
        if job.options.auto then itm.AutoStatus.Text = itm.FooterStatus.Text end
        return
    end
    if status.cancelled then
        itm.ScanSummary.Text, itm.FooterStatus.Text = tr("Scan cancelled"), tr("Scan cancelled")
        if job.options.auto then itm.AutoStatus.Text = tr("Auto edit cancelled.") end
        return
    end
    if job.options.auto then
        set_page(PAGE_AUTO)
        if job.options.auto.review == 1 then
            clip_review, itm.LastClips.Visible = nil, #status.rows > 0
            if #status.rows > 0 then
                clip_review = {job=job,rows=status.rows,index=1}
                show_clips()
                return
            end
        end
        run_timeline_ui_action("Auto edit", function() return sv.build_auto_edit(job, status.rows) end)
        itm.AutoStatus.Text = itm.FooterStatus.Text
        return
    end
    if job.options.safety then
        phrase_rows, marked_text = {}, {}
        itm.YTProgressBar.Text = "100%"
        itm.YTProgressText.Text = tr("Transcript ready. Search on Moments.")
    end
    if job.options.video and not job.region then hold_rows = sv.video_rows() end
    if job.options.reactions or job.options.replays or job.options.highlights or job.options.smart or job.options.faults or job.options.speakers or job.region then
        moment_rows = status.rows
        for _,row in ipairs(moment_rows) do
            row.track, row.layout, row.key = job.options.track, job.layout, job.context_key
        end
        itm.MomentFilter.CurrentIndex = 0
    end
    if selected_page == PAGE_MOMENTS then refresh_moments() end
    itm.ScanSummary.Text = status.summary
    itm.FooterStatus.Text = tr("Complete  ·  ") .. status.summary
end

-- Populate controls -----------------------------------------------------------
local function translated_options(first)
    L.options(itm.ClipContext, {"Fast", "Mixed", "Reactions", "Stories and dialogue", "Video + my reply", "YouTube reactions"}, first and 1 or nil)
    clip_search_options(first and 0 or nil)
    L.options(itm.CensorMode, {"Beep", "Smooth Mute", "Timeline Mute"}, first and 2 or nil)
    L.options(itm.YTSeverityFilter, {"All", "High", "Review"}, first and 0 or nil)
    L.options(itm.SettingLanguage, speech_languages)
    L.options(itm.SettingEngine, engines)
    L.options(itm.CacheGroup, cache_groups, first and 0 or nil)
end
itm.InterfaceLanguage:AddItem("English")
itm.InterfaceLanguage:AddItem("Русский")
itm.InterfaceLanguage.CurrentIndex = L.language == "ru" and 1 or 0
for _, v in ipairs({"tiny", "base", "small", "medium"}) do itm.SettingModel:AddItem(v) end
translated_options(true)

-- Navigation ----------------------------------------------------------------
function win.On.NavVoice.Clicked(ev)
    set_page(PAGE_VOICE)
    local ok, err = pcall(refresh_profiles)
    if not ok then itm.FooterStatus.Text = L.error_text(err) end
    update_snapshot()
end
function win.On.BackToVoice.Clicked(ev) set_page(PAGE_VOICE); update_snapshot() end
function win.On.NavPauses.Clicked(ev) set_page(PAGE_PAUSES); update_snapshot() end
function win.On.NavYouTube.Clicked(ev) set_page(PAGE_YOUTUBE); update_snapshot() end
function win.On.NavSettings.Clicked(ev)
    if selected_page ~= PAGE_SETTINGS and selected_page ~= PAGE_DIAGNOSTICS then
        load_settings()
        itm.SettingsStatus.Text = ""
        itm.SettingsStatus.ToolTip = ""
    end
    set_page(PAGE_SETTINGS)
end
function win.On.BackToSettings.Clicked(ev) set_page(PAGE_SETTINGS) end
function win.On.NavDiagnostics.Clicked(ev) set_page(PAGE_DIAGNOSTICS) end
function win.On.NavAbout.Clicked(ev) set_page(PAGE_ABOUT) end

-- Window / status ------------------------------------------------------------
local function close_panel()
    if active_scan and not sv.detach_checks(active_scan) then
        active_scan.detach_when_ready = true
        itm.FooterStatus.Text = tr("Closing after audio export…")
        return
    end
    disp:ExitLoop()
end
function win.On.ClipTimbreWindow.Close() close_panel() end
function win.On.Close.Clicked() close_panel() end
function win.On.Refresh.Clicked(ev)
    if selected_page == PAGE_VOICE or selected_page == PAGE_PROFILES then pcall(refresh_profiles) end
    update_snapshot(tr("Status refreshed"))
end

function win.On.VoiceList.ItemDoubleClicked(ev)
    if not ev.item then return end
    local frame = tonumber(ev.item.WhatsThis[0])
    jump("Voice", function() return sv.jump_to_review_marker(last_context_key, "matches", frame) end)
end
function win.On.PauseList.ItemDoubleClicked(ev)
    if not ev.item then return end
    local frame = tonumber(ev.item.WhatsThis[0])
    jump("Pause", function() return sv.jump_to_review_marker(last_context_key, "pauses", frame) end)
end

-- Voice ---------------------------------------------------------------------
function win.On.ManageProfiles.Clicked(ev) set_page(PAGE_PROFILES) end
function win.On.SetReference.Clicked(ev) run_action("Set reference", sv.set_reference) end
function win.On.FindStreamer.Clicked(ev) run_checks({voice=true}) end
function win.On.PrevStreamer.Clicked(ev) jump("Voice", sv.previous_streamer) end
function win.On.NextStreamer.Clicked(ev) jump("Voice", sv.next_streamer) end
function win.On.ClearStreamer.Clicked(ev) run_action("Clear voice markers", sv.clear_markers) end
function win.On.ProfileChoice.Activated(ev)
    local name = profile_choices[itm.ProfileChoice.CurrentIndex + 1]
    if not name or name == selected_profile then return end
    run_action("Switch voice profile", function() sv.select_profile(name) end)
    show_active_profile(selected_profile)
end

local function create_voice_profile()
    local name = tostring(itm.NewProfileName.Text or "")
    if not name:match("%S") then return end
    run_action("Create voice profile", function()
        sv.create_profile(name)
        itm.NewProfileName.Text = ""
        refresh_profiles()
    end)
end
function win.On.NewProfileName.TextChanged(ev)
    itm.CreateProfile.Enabled = tostring(itm.NewProfileName.Text or ""):match("%S") ~= nil
end
function win.On.NewProfileName.ReturnPressed(ev) create_voice_profile() end
function win.On.CreateProfile.Clicked(ev) create_voice_profile() end
function win.On.AddSample.Clicked(ev) run_action("Add voice sample", sv.add_profile_reference) end
function win.On.ProfileStatus.Clicked(ev) run_action("Profile status", sv.profile_status) end
function win.On.Correct.Clicked(ev) run_action("Confirm match", sv.feedback_correct) end
function win.On.Wrong.Clicked(ev) run_action("Mark wrong match", sv.feedback_wrong) end
function win.On.ClearSamples.Clicked(ev) run_action("Clear voice samples", sv.clear_profile_references) end

-- Pauses --------------------------------------------------------------------
local open_editor, selecting_webcam
local function finish_area(selection, corners, zones)
    busy = false
    win:Show()
    local webcam = selecting_webcam
    selecting_webcam = false
    set_page(webcam and PAGE_AUTO or PAGE_PAUSES)
    local ok, key = pcall(sv.get_ui_context_key)
    if not ok or key ~= last_context_key then
        update_snapshot(tr("Timeline changed. Select the scan area again."))
        return
    end
    if selection then
        local track = itm.VideoPauseTrack.Value
        if webcam then
            webcams[track] = crop.encode(selection) ~= crop.encode(crop.full()) and selection or nil
            refresh_area()
            refresh_auto_plan()
            itm.FooterStatus.Text = webcams[track] and tr("Webcam area updated") or tr("Webcam analysis off")
            return
        end
        exclusions[track] = zones
        areas[track] = nil
        if crop.encode(selection) ~= crop.encode(crop.full()) then areas[track] = selection end
        itm.IgnoreCorners.Checked = corners
    end
    refresh_area()
    itm.FooterStatus.Text = selection and tr("Scan area updated") or tr("Ready")
    itm.FooterDot.StyleSheet = STYLE_SUCCESS
end
function win.On.VideoPauseTrack.ValueChanged()
    refresh_area()
    itm.SourceIssues:Clear()
    source_rows, source_summary = {}, nil
    itm.SourceSummary.Text = tr("Track changed. Check sources again.")
end
function win.On.ResetArea.Clicked()
    exclusions[itm.VideoPauseTrack.Value] = nil
    areas[itm.VideoPauseTrack.Value] = nil
    refresh_area()
end
local function edit_area(webcam)
    if busy or active_scan then return end
    selecting_webcam = webcam
    busy = true
    itm.FooterStatus.Text = tr("Loading source frame…")
    local source
    local ok, err = pcall(function()
        if sv.get_ui_context_key() ~= last_context_key then update_snapshot() end
        local track = itm.VideoPauseTrack.Value
        source = sv.video_preview(track)
        open_editor = open_editor or crop.editor(ui, disp, {
            tr = tr, root = ROOT_STYLE, section = STYLE_SECTION, muted = STYLE_MUTED,
            quiet = STYLE_QUIET, accent = STYLE_ACCENT_BUTTON,
        }, finish_area)
        if webcam then
            open_editor(source,track,webcams[track] or crop.full(),false,{},true)
        else
            open_editor(source,track,areas[track] or crop.full(),is_checked(itm.IgnoreCorners),exclusions[track])
        end
    end)
    if ok then win:Hide(); return end
    busy = false
    if source then source.cleanup() end
    itm.FooterStatus.Text = compact_context(L.error_text(err), 110)
    itm.FooterDot.StyleSheet = STYLE_ERROR
end
function win.On.SelectArea.Clicked() edit_area(false) end
function win.On.WebcamArea.Clicked() edit_area(true) end
function win.On.MarkPauses.Clicked(ev)
    run_checks({pause_mode=refresh_pause_mode(), minimum_ms=itm.PauseMinimum.Value,
        leave_ms=itm.PauseLeave.Value, silence_db=itm.PauseDb.Value})
end
function win.On.TightenPauses.Clicked(ev) run_timeline_ui_action("Tighten pauses", sv.tighten_streamer_pauses) end
function win.On.PrevPause.Clicked(ev) jump("Pause", sv.previous_pause) end
function win.On.NextPause.Clicked(ev) jump("Pause", sv.next_pause) end
function win.On.ClearPauses.Clicked(ev) run_action("Clear pause markers", sv.clear_pause_markers) end
function win.On.MarkVideoPauses.Clicked(ev) run_checks({video=true}) end
function win.On.ClearVideoPauses.Clicked(ev) run_action("Clear video markers", sv.clear_video_pauses) end

-- YouTube -------------------------------------------------------------------
function win.On.ScanYouTube.Clicked() run_checks({safety=true}) end
function win.On.RebuildYouTubeMarkers.Clicked(ev)
    local placed, total
    run_action("Rebuild YouTube markers", function()
        placed, total = sv.rebuild_youtube_markers()
    end, function()
        itm.FooterStatus.Text = string.format(tr("%d of %d YouTube markers placed"), placed, total)
        if placed < total then itm.FooterDot.StyleSheet = STYLE_WARN end
    end)
end
function win.On.PrevYouTube.Clicked(ev) run_action("Previous YouTube risk", sv.previous_youtube_risk) end
function win.On.NextYouTube.Clicked(ev) run_action("Next YouTube risk", sv.next_youtube_risk) end
function win.On.ClearYouTube.Clicked(ev)
    run_action("Clear YouTube markers", sv.clear_youtube_markers)
end
local function risk_context_is_current()
    local ok, key = pcall(sv.get_ui_context_key)
    if ok and key == last_context_key then return true end
    update_snapshot()
    return false
end
function win.On.YTSearch.TextChanged(ev)
    if risk_context_is_current() then refresh_risk_tree() end
end
function win.On.YTSeverityFilter.CurrentIndexChanged(ev)
    if risk_context_is_current() then refresh_risk_tree() end
end
function win.On.YTRisks.ItemClicked(ev)
    if not ev.item or not risk_context_is_current() then return end
    local event = risk_item_events[tonumber(ev.item.WhatsThis[0])]
    if not event then return end
    local review_only = event.auto_censor == false or event.category == "frequent_profanity"
    local badge = review_only and tr("  •  Manual review only") or ""
    itm.YTSelectionDetails.PlainText = string.format("%s  •  %s  •  %s%s\n%s\n%s", format_clock(event.start),
        tr(event.severity:upper()), pretty_category(event.category), badge, event.phrase, event.context)
    itm.FooterStatus.Text = tr("Selected risk at ") .. format_clock(event.start)
end
function win.On.YTRisks.ItemDoubleClicked(ev)
    if not ev.item or not risk_context_is_current() then return end
    local event = risk_item_events[tonumber(ev.item.WhatsThis[0])]
    if event then
        local ok, tc = pcall(function() return sv.jump_to_youtube_seconds(event.start) end)
        if ok then itm.FooterStatus.Text = tr("Jumped to ") .. tostring(tc) else itm.FooterStatus.Text = tr("Jump failed: ") .. tostring(tc) end
    end
end
function win.On.AutoCensor.Clicked(ev)
    run_action("Auto censor YouTube risks", function() sv.auto_censor_youtube(youtube_censor_options()) end)
end

-- Settings ------------------------------------------------------------------
function win.On.SaveSettings.Clicked(ev)
    local patch = {
        ad_safety_model = tostring(itm.SettingModel.CurrentText or "small"),
        ad_safety_language = speech_languages[itm.SettingLanguage.CurrentIndex+1] or "auto",
        ad_safety_engine = engines[itm.SettingEngine.CurrentIndex+1] or "auto",
        ad_safety_chunk_seconds = itm.SettingChunk.Text,
        threshold = itm.SettingThreshold.Text,
        youtube_censor_pad_before_seconds = itm.SettingPadBefore.Text,
        youtube_censor_pad_after_seconds = itm.SettingPadAfter.Text,
        youtube_censor_beep_hz = itm.SettingBeepHz.Text,
        youtube_censor_beep_db = itm.SettingBeepDb.Text,
        youtube_censor_fade_ms = itm.SettingCensorFade.Text,
        youtube_censor_beep_duck_db = itm.SettingBeepDuck.Text,
    }
    local ok, err = pcall(function() sv.save_config(patch) end)
    if ok then
        itm.SettingsStatus.Text = tr("Saved")
        itm.SettingsStatus.ToolTip = ""
        itm.SettingsStatus.StyleSheet = STYLE_SUCCESS
        update_snapshot(tr("Settings saved"))
    else
        itm.SettingsStatus.Text = compact_context(tr("Error: ") .. L.error_text(err), 80)
        itm.SettingsStatus.ToolTip = L.error_text(err)
        itm.SettingsStatus.StyleSheet = STYLE_ERROR
    end
end
function win.On.EditTerms.Clicked(ev) run_action("Open risk rules", sv.open_ad_safety_terms) end

-- Diagnostics ---------------------------------------------------------------
function win.On.Diagnostics.Clicked(ev)
    run_action("Diagnostics", sv.diagnostics, function() itm.LogView.PlainText = sv.get_log_tail(220) end)
end
function win.On.RefreshLog.Clicked(ev) pcall(function() itm.LogView.PlainText = sv.get_log_tail(220) end); itm.FooterStatus.Text = tr("Log refreshed") end
function win.On.OpenLog.Clicked(ev) pcall(sv.open_log) end
function win.On.OpenData.Clicked(ev) pcall(sv.open_app_folder) end
function win.On.CacheRefresh.Clicked()
    run_action("Measure cache",function() itm.CacheSize.Text=sv.cache_info() end)
end
function win.On.ClearCache.Clicked()
    run_action("Clear cache",function() itm.CacheSize.Text=sv.cache_info(cache_groups[itm.CacheGroup.CurrentIndex+1]) end)
end

-- About & updates -----------------------------------------------------------
local function show_update_info()
    local info = sv.get_update_info(installed_version)
    latest_release = info and info.latest
    local label = installed_version and (tr("Installed v") .. installed_version) or version_label
    if info then
        label = label .. tr("  •  Latest release v") .. info.latest ..
            tr("  •  Last checked ") .. os.date("%Y-%m-%d %H:%M", info.checked_at)
    end
    itm.UpdateVersion.Text = label
    itm.UpdateNotice.Visible = info ~= nil and info.relation == -1
    itm.OpenRelease.Enabled = info ~= nil
    if not info then
        itm.UpdateStatus.Text = tr("No update check yet.")
        itm.UpdateStatus.StyleSheet = STYLE_MUTED
    elseif info.relation == -1 then
        itm.UpdateStatus.Text = tr("Update available.")
        itm.UpdateStatus.StyleSheet = STYLE_WARN
    elseif info.relation == 0 then
        itm.UpdateStatus.Text = tr("ClipTimbre is up to date.")
        itm.UpdateStatus.StyleSheet = STYLE_SUCCESS
    elseif info.relation == 1 then
        itm.UpdateStatus.Text = tr("Installed version is newer than the latest release.")
        itm.UpdateStatus.StyleSheet = STYLE_MUTED
    else
        itm.UpdateStatus.Text = tr("Installed version could not be verified.")
        itm.UpdateStatus.StyleSheet = STYLE_WARN
    end
end

function win.On.InterfaceLanguage.Activated()
    local language = itm.InterfaceLanguage.CurrentIndex == 1 and "ru" or "en"
    if L.language == language then return end
    local ok, err = pcall(L.save, language)
    if not ok then
        itm.InterfaceLanguage.CurrentIndex = L.language == "ru" and 1 or 0
        show_error(tr("Cannot save interface language") .. " — " .. tostring(err))
        return
    end
    L.refresh(itm)
    translate_headers()
    translated_options(false)
    L.options(itm.PauseMode, pause_labels)
    L.options(itm.MomentFilter, filters)
    refresh_pause_mode()
    refresh_area()
    choose_auto_mode(auto_mode)
    open_editor = nil
    show_update_info()
    if not active_scan then
        itm.ScanSummary.Text = tr("Checks add review markers and suggestions. No cuts are made.")
        show_sources()
    end
    itm.SettingsStatus.StyleSheet = STYLE_SUCCESS
    itm.SettingsStatus.Text = tr("Language saved")
    itm.SettingsStatus.ToolTip = ""
    update_snapshot(tr("Language saved"))
    -- Fusion keeps the original button widths after a Text change.
    -- Recompute both visible and stacked pages using the new captions.
    win:RecalcLayout()
end

function win.On.CheckUpdates.Clicked(ev)
    if update_job then return end
    local ok, job, message = pcall(sv.start_update_check)
    if not ok or not job then
        itm.UpdateStatus.Text = message or tr("Could not start the update check.")
        itm.UpdateStatus.StyleSheet = STYLE_ERROR
        return
    end
    update_job = job
    itm.CheckUpdates.Enabled = false
    itm.UpdateStatus.Text = tr("Checking GitHub for updates…")
    itm.UpdateStatus.StyleSheet = STYLE_MUTED
end
function win.On.OpenRelease.Clicked(ev) sv.open_release(latest_release) end
function win.On.OpenGitHub.Clicked(ev) sv.open_github() end
function win.On.OpenTelegram.Clicked(ev) sv.open_telegram() end

function disp.On.Timeout(ev)
    if ev.who == context_timer.ID then
        if preview_job then
            local ready = sv.poll_preview(preview_job)
            if ready ~= nil then
                preview_job = nil
                itm.FooterStatus.Text = ready and tr("Preview opened") or tr("Preview unavailable at this position. Check sources.")
            end
        end
        if update_job then
            local checked = sv.poll_update_check(update_job)
            if checked ~= nil then
                update_job = nil
                itm.CheckUpdates.Enabled = true
                show_update_info()
                if not checked then
                    itm.UpdateStatus.Text = tr("Could not check GitHub for updates. Try again.")
                    itm.UpdateStatus.StyleSheet = STYLE_ERROR
                end
            end
        end
        if not busy then
            local ok, key = pcall(sv.get_ui_context_key)
            if not ok or key ~= last_context_key then
                update_snapshot("Ready")
            end
        end
        return
    end
    if ev.who ~= scan_timer.ID or not active_scan then return end
    poll_checks_ui()
end

load_settings()
pcall(refresh_profiles)
show_update_info()
update_snapshot("Ready")
win:Show()
set_page(PAGE_AUTO)
local restored, pending = pcall(sv.restore_checks)
if restored and pending then
    if not pending.options.auto then set_page(PAGE_SCAN) end
    local opt = pending.options
    itm.VideoPauseTrack.Value, itm.IgnoreCorners.Checked = opt.track, opt.corners
    areas[opt.track] = opt.crop and opt.crop ~= "0,0,100,100" and crop.decode(opt.crop,10) or nil
    exclusions[opt.track] = {}
    for _,value in ipairs(opt.exclusions) do table.insert(exclusions[opt.track],crop.decode(value,2)) end
    refresh_area()
    attach_checks(pending)
elseif not restored then show_error(pending) end
context_timer:Start()
disp:RunLoop()
context_timer:Stop()
win:Hide()
