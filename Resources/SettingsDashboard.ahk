#Requires AutoHotkey v2.0
#SingleInstance Force
#Include "DpiKeepSize.ahk"    ; keeps the window its size across monitors with different scales
; ============================================================================
; SettingsDashboard -- a friendlier companion to Resources\SettingsManager.ahk, for ScreenSnip.
; Lives in Resources\, beside SettingsManager.  Modeled on AutoCorrect2's Settings Dashboard
; (itself based on VitaKaninen's "SettingsManager-Mockup v2"), rebuilt for ScreenSnip by
; Steve + Claude.
;
; Reads  ..\Data\snipSettings.ini            your values
;        ..\Data\snipSettingsMetadata.json   the Settings Manager's labels, help and DEFAULTS
;                                            (the (i) buttons, the reset arrows, "Changed from
;                                            default", and the "More settings" page)
;        colorThemeSettings.ini              colors, if you have one (optional): the file named by
;                                            [SettingsTools] ColorThemeFile, else ..\Data\colorThemeSettings.ini
; Writes ..\Data\snipSettings.ini, on Apply / OK: only the keys you changed, one IniWrite each,
;        so comments, key order and everything else stay as they are.  Before the first save
;        of a session it copies the ini to ..\Data\Backups\.  Then, if ScreenSnip is running,
;        it offers to restart it (ScreenSnip reads its settings only at startup).
;
;   Run:   SettingsDashboard.exe  [/paged | /list] [/mine | /light | /dark] [/ini | /noini]
;          The layout, colors and ini-name choices are kept in [SettingsTools] (DashLayout,
;          DashColors, DashShowIniNames).  A parameter overrides its key for that run only;
;          changing the choice on the left of the window saves it to the key.
;   Test:  hold Ctrl while starting it (or add /test).  It builds the window without showing
;          it, checks every row's geometry, exercises each control type, and writes a report
;          with ini coverage to ..\Data\SettingsDashboard_test.txt, then opens that file.
;
; How the two tools split the work:
;   Settings Manager   = the "back end": every ini key, by [Section] and Key name, as stored.
;   Settings Dashboard = the "front end": the same keys grouped by task, in plain words, with
;                        every description visible and real controls.
;   Each row shows its [Section] Key (turn off with /noini or the checkbox), and the (i) at the
;   right of a row shows the Settings Manager's full help for that key.
;
; Keeping up with new ini keys:  any key in snipSettings.ini that DefineSettings() doesn't place
; shows up by itself under "More settings", typed and described from the metadata json.
; [MarkupCaps] and [MarkupDashes] are left out on purpose: they are the user's own arrowheads
; and dash patterns, made with the Markup Pallet's Line Styles editor.  (Their NAMES do show up
; here, in the Markup page's line-style lists.)
;
; Layout notes: every row lives in ONE scrolling child window (P).  A view (a section,
; Essentials, the whole list, Changed from default, a search) is only a filter: Reflow() hides
; the rows that don't match and moves the rest up.  BuildGui records each control's offset
; inside its row (r.pos) and Reflow() moves by those, so scrolling can't make them drift.  A
; control that moves later (the previews) must go through SetRel(), which keeps r.pos in step.
; Never name a local variable like a function here (Ctl, Add, ...).
; Column budget inside the panel:  controls CX..RX-44,  (i) at RX-42,  reset arrow at RX-20.
; ============================================================================

global VERSION := "1.4  (12-14-2026)"    ; bump with every change, so a screenshot shows which build it is
global TEST := false, MODE := "paged", SHOWINI := true
global ARGLAYOUT := "", ARGCOLORS := "", ARGINI := ""     ; command-line overrides, "" = use the ini

; Per-monitor aware, as in the AC2 dashboard: must run before any Gui is created.
try DllCall("SetThreadDpiAwarenessContext", "Ptr", -3, "Ptr")     ; -3 = PER_MONITOR_AWARE
for a in A_Args {
    if a = "/test"
        TEST := true
    else if a = "/list" || a = "/paged"
        ARGLAYOUT := SubStr(a, 2)
    else if a = "/mine" || a = "/light" || a = "/dark"
        ARGCOLORS := SubStr(a, 2)
    else if a = "/ini" || a = "/noini"
        ARGINI := a = "/ini"
}
if GetKeyState("Ctrl")                  ; Ctrl held while launching = self-test
    TEST := true

global SNIPDIR  := RegExReplace(A_ScriptDir, "\\[^\\]+$")           ; the ScreenSnip folder (parent of Resources)
global DataDir  := SNIPDIR "\Data"
global IniPath  := DataDir "\snipSettings.ini"
global MetaPath := DataDir "\snipSettingsMetadata.json"
global SMPath   := A_ScriptDir "\SettingsManager"                   ; .exe (portable pair) or .ahk
global TestFile := DataDir "\SettingsDashboard_test.txt"
if TEST
    OnError((e, *) => (TestOut("ERROR: " e.Message " (line " e.Line ")`n" e.Stack "`n"), ExitApp(1)))

; Sections that are written by another window and are not single settings: left out of
; "More settings" (the Settings Manager still shows them).
global SKIP := ["^MarkupCaps\.", "^MarkupDashes\."]
global INIORDER := []
global INI := LoadIni()
; The dashboard's own choices: a command-line parameter, else the ini, else the default.
MODE := ARGLAYOUT != "" ? ARGLAYOUT : OneOf(ReadIni("SettingsTools.DashLayout", "paged"), ["paged", "list"])
SHOWINI := ARGINI != "" ? ARGINI : !(ReadIni("SettingsTools.DashShowIniNames", 1) ~= "^\s*0\s*$")   ; anything but 0 = on
global THEME := LoadTheme()
global META := LoadMeta()
global DPI := A_ScreenDPI / 96
global ROWS := [], ALL := [], BYKEY := Map(), SECS := [], SECMAP := Map(), SLIDERS := Map(), MOREKEYS := []
global CURSEC := "", CURGRP := 0, CURGRPTITLE := ""
global G, P, NavLB, SearchEd, TitleTxt, DescTxt, StatusTxt, HintPrev := 0, TipPrev := 0
global VIEW := "", QUERY := "", SHOWN := 0, SCROLLY := 0, VIRTH := 0
global IniTime := FileExist(IniPath) ? FileGetTime(IniPath, "M") : "", BackedUp := false
global WINW := 960, WINH := 650                         ; the main window's client size
global PX := 245, PY := 76, PW := 705, PH := 522        ; the scrolling panel, in the main window (PW includes its scroll bar)
global X0 := 10, CX := 400, RX := 680                   ; columns inside the panel: labels, controls, right edge

DefineSettings()
AddLeftovers()
BuildGui()
if TEST {
    RunSelfTest()
    ExitApp(0)
}
if MODE = "list"
    NavLB.Choose(2)
GoNav()
G.Show("w" WINW " h" WINH)
DpiKeepSize.Watch(G)

; ============================================================================
; SETTINGS.  DefSec starts a section, DefGrp a titled group in it, Add a setting.
; Types:  toggle slider number ddl combo seg text mtext file color
;         cell (one box of the line-style grid: no row of its own)
; Extra props: min max step dec(imal places, sliders) unit fmt opts dep(parent key) w
;              ess (also shown under Essentials)  ms (number in milliseconds: shows seconds)
;              blank (color may be blank or a color name)  folder (file row picks a folder)
;              mod (the Resources\ add-on the key belongs to)
; The 'def' passed to Add is only a fallback: the real default is the json's "default".
; Keep the fallbacks in step with the SnipCfg() fallbacks in ScreenSnip.ahk and the modules.
; ============================================================================
DefineSettings() {
    ; ---------------------------------------------------------------- Capturing
    DefSec("capture", "Capturing", "Selecting a region, Freeze Capture, picking whole windows, and the labels you see while you drag.")
    DefGrp("Selecting a region", "Ctrl+right-drag anywhere, or right-drag on a frozen screen.")
    Add("color", "Capture.SelectionColor", "Selection tint color", "The see-through color over the area you drag out.  The snip border starts out the same color (Snip appearance page).", "b58500")
    Add("slider", "Capture.SelectionOverlayAlpha", "Tint strength", "0 = invisible, 255 = solid.  Raise it if the selection is hard to see on busy screens.", 80, {min: 0, max: 255, step: 5, fmt: "alpha"})

    DefGrp("Freeze Capture", "Freezes the screen first, so menus, tooltips and hover effects stay put while you select.  Also on the tray menu.")
    Add("combo", "FreezeCapture.FreezeCaptureKey", "Key that starts a Freeze Capture", "Pick one, or type any single key name AutoHotkey knows.  Blank = no key (the tray menu item still works).", "CapsLock"
        , {opts: ["CapsLock", "ScrollLock", "Pause", "PrintScreen", "Insert", "AppsKey", "F12"], ess: 1})
    Add("toggle", "FreezeCapture.FreezeDoublePress", "Press the key twice to start it", "Recommended for keys that do something on their own, like CapsLock.", 1, {ess: 1})
    Add("slider", "FreezeCapture.FreezeDoublePressTime", "The second press must come within", "Too short and the double-tap is hard to land; too long and two unrelated presses can set it off.", 400, {min: 100, max: 2000, step: 50, fmt: "sec", dep: "FreezeCapture.FreezeDoublePress"})
    Add("toggle", "FreezeCapture.FreezeNullifyCapsLock", "Stop a single CapsLock press from turning Caps Lock on", "Only when the key above is CapsLock.  Alt+CapsLock still toggles it.", 1)

    DefGrp("Picking a whole window", "While the screen is frozen, the window under the cursor is outlined; left-click it to grab the whole window." ModNote("SnipWinDetect.ahk"))
    Add("toggle", "SnipWinDetect.WinDetectEnabled", "Highlight windows under the cursor", "", 1, {ess: 1})
    Add("color", "SnipWinDetect.WinDetectColor", "Outline color", "A saturated color reads best against any screenshot.", "1E90FF", {dep: "SnipWinDetect.WinDetectEnabled"})
    Add("slider", "SnipWinDetect.WinDetectThickness", "Outline thickness", "Thinned automatically for very small windows.", 3, {min: 1, max: 20, step: 1, unit: "px", dep: "SnipWinDetect.WinDetectEnabled"})
    Add("toggle", "SnipWinDetect.WinDetectShowInfo", "Show the window's title, class and size beside the cursor", "Handy when several windows are stacked.", 1, {dep: "SnipWinDetect.WinDetectEnabled"})
    Add("toggle", "SnipWinDetect.WinDetectIncludeMonitors", "Also offer each whole monitor", "Monitors come after windows, so clicking empty desktop grabs the monitor.", 1, {dep: "SnipWinDetect.WinDetectEnabled"})
    Add("toggle", "SnipWinDetect.WinDetectIncludeDesktop", "Treat the desktop itself as a window", "Off = empty desktop isn't highlighted.", 0, {dep: "SnipWinDetect.WinDetectEnabled"})
    Add("number", "SnipWinDetect.WinDetectMinSize", "Ignore windows smaller than", "Filters out the tiny invisible windows many programs leave around.", 16, {min: 1, max: 200, unit: "px", dep: "SnipWinDetect.WinDetectEnabled"})
    Add("number", "SnipWinDetect.WinDetectPollMs", "Check the cursor every", "40 ms is about 25 times a second, which feels immediate.", 40, {min: 10, max: 500, unit: "ms", dep: "SnipWinDetect.WinDetectEnabled"})
    Add("number", "SnipWinDetect.WinDetectTipIndex", "Tooltip slot for the readout", "Only matters if another add-on uses the same slot (1 to 20).", 18, {min: 1, max: 20, unit: "", dep: "SnipWinDetect.WinDetectEnabled"})

    DefGrp("The hint on the frozen screen", "The hint is drawn above the frozen picture, so it never ends up in a snip.")
    Add("toggle", "FreezeHint.ShowFreezeHint", "Show the hint", "Only worth turning off once Freeze Capture is second nature: a frozen screen with no explanation is alarming.", 1)
    Add("mtext", "FreezeHint.FreezeHintText", "Hint text", "Each line in the box is a line of the hint.", 'ScreenSnip has frozen the screen.``nRight-click-drag to select a region.``n``nThe new snip will "float" above the screen.``n``nEsc cancels.', {dep: "FreezeHint.ShowFreezeHint"})
    Add("mtext", "FreezeHint.FreezeHintTextWinDetect", "Hint text when window highlighting is on", "Used instead of the one above while window detection is installed and on.", 'ScreenSnip has frozen the screen.``nLeft-click a highlighted window to grab it whole,``nor right-click-drag to select any region.``n``nThe new snip will "float" above the screen.``n``nEsc cancels.', {dep: "FreezeHint.ShowFreezeHint"})
    Add("combo", "FreezeHint.FreezeHintFontName", "Font", "", "Segoe UI", {opts: FontList(), dep: "FreezeHint.ShowFreezeHint"})
    Add("slider", "FreezeHint.FreezeHintFontSize", "Text size", "", 15, {min: 6, max: 72, step: 1, unit: "pt", dep: "FreezeHint.ShowFreezeHint"})
    Add("color", "FreezeHint.FreezeHintTextColor", "Text color", "", "FFFFFF", {dep: "FreezeHint.ShowFreezeHint"})
    Add("color", "FreezeHint.FreezeHintBackColor", "Background color", "", "1E1E1E", {dep: "FreezeHint.ShowFreezeHint"})
    Add("slider", "FreezeHint.FreezeHintAlpha", "Opacity", "Partly see-through, so what is underneath stays readable while you aim.", 215, {min: 0, max: 255, step: 5, fmt: "alpha", dep: "FreezeHint.ShowFreezeHint"})
    Add("slider", "FreezeHint.FreezeHintCornerRadius", "Corner rounding", "0 = square corners.", 16, {min: 0, max: 100, step: 1, unit: "px", dep: "FreezeHint.ShowFreezeHint"})
    PushRow({kind: "extra", x: "hint"})

    DefGrp("Size labels while you drag", "The W and H readouts shown while you select, and while you resize a snip by its edge.")
    Add("toggle", "DimensionLabels.ShowDimensionLabels", "Show the width and height", "", 1)
    Add("number", "DimensionLabels.InfoFontSize", "Label text size", "", 10, {min: 6, max: 72, unit: "pt", dep: "DimensionLabels.ShowDimensionLabels"})
    Add("number", "DimensionLabels.InfoWHOffsetRight", "Height label: distance in from the right edge", "", 38, {min: 0, max: 300, unit: "px", dep: "DimensionLabels.ShowDimensionLabels"})
    Add("number", "DimensionLabels.InfoWHOffsetBottom", "Width label: distance up from the bottom edge", "", 25, {min: 0, max: 300, unit: "px", dep: "DimensionLabels.ShowDimensionLabels"})
    Add("number", "DimensionLabels.InfoWMinWidth", "Show the width label once the selection is this wide", "So the label never overflows a tiny selection.", 75, {min: 0, max: 1000, unit: "px", dep: "DimensionLabels.ShowDimensionLabels"})
    Add("number", "DimensionLabels.InfoHMinHeight", "... and the height label once it is this tall", "", 55, {min: 0, max: 1000, unit: "px", dep: "DimensionLabels.ShowDimensionLabels"})

    ; ---------------------------------------------------------------- Snip appearance
    DefSec("look", "Snip appearance", "How a floating snip looks.  These are the starting values: each snip's right-click menu can still turn its own border and shadow on or off.")
    DefGrp("Border", "The Markup Pallet's 'Save as default' button saves the border color and width too.")
    Add("toggle", "SnipWindow.ShowSnipBorder", "Draw a border around each snip", "Off = image-only snips.  Never drawn on snips rotated to an odd angle.", 1, {ess: 1})
    Add("color", "SnipWindow.BorderColor", "Border color", "Ships matching the selection tint (Capturing page).", "b58500", {dep: "SnipWindow.ShowSnipBorder", ess: 1})
    Add("slider", "SnipWindow.BorderThickness", "Border thickness", "", 2, {min: 0, max: 20, step: 1, unit: "px", dep: "SnipWindow.ShowSnipBorder"})
    Add("toggle", "SnipWindow.Bevel3D", "3D bevel: lighter top and left, darker bottom and right", "Looks best on thin borders.", 1, {dep: "SnipWindow.ShowSnipBorder"})
    Add("slider", "SnipWindow.Bevel3DMaxThickness", "Drop the bevel on borders thicker than", "Past this a bevel just looks like a chunky slab.", 3, {min: 0, max: 20, step: 1, unit: "px", dep: "SnipWindow.Bevel3D"})
    Add("slider", "SnipWindow.Bevel3DStrength", "Bevel contrast on the active snip", "0 = flat, 1 = edges go all the way to white and black.", 0.55, {min: 0, max: 1, step: 0.05, dec: 2, dep: "SnipWindow.Bevel3D"})
    Add("slider", "SnipWindow.Bevel3DInactiveStrength", "Bevel contrast on inactive snips", "Ships equal to the active one, so only the darkness below differs.", 0.55, {min: 0, max: 1, step: 0.05, dec: 2, dep: "SnipWindow.Bevel3D"})
    Add("slider", "SnipWindow.Bevel3DInactiveDarknessFactor", "Darken both bevel edges on inactive snips by", "0.2 = 20 percent darker, so the focused snip stands out.", 0.2, {min: 0, max: 1, step: 0.1, dec: 1, dep: "SnipWindow.Bevel3D"})

    DefGrp("Drop shadow", "A soft shadow to the bottom-right, drawn in a separate click-through window.")
    Add("toggle", "SnipShadow.ShowSnipShadow", "Give new snips a drop shadow", "", 1, {ess: 1})
    Add("color", "SnipShadow.ShadowColor", "Shadow color", "", "000000", {dep: "SnipShadow.ShowSnipShadow"})
    Add("slider", "SnipShadow.ShadowOffset", "Shadow distance on the active snip", "Keep it at or above the softness below for a clean bottom-right drop.", 7, {min: 0, max: 40, step: 1, unit: "px", dep: "SnipShadow.ShowSnipShadow"})
    Add("slider", "SnipShadow.ShadowOffsetInactive", "Shadow distance on inactive snips", "Shorter, so the focused snip seems to lift forward.", 4, {min: 0, max: 40, step: 1, unit: "px", dep: "SnipShadow.ShowSnipShadow"})
    Add("slider", "SnipShadow.ShadowBlur", "Softness", "0 = crisp edge.  5 to 8 = a gentle feather.", 6, {min: 0, max: 50, step: 1, unit: "px", dep: "SnipShadow.ShowSnipShadow"})
    Add("slider", "SnipShadow.ShadowAlpha", "Darkness", "Around 90 to 120 reads as a shadow without becoming a smudge.", 105, {min: 0, max: 255, step: 5, fmt: "alpha", dep: "SnipShadow.ShowSnipShadow"})

    DefGrp("Taskbar", "Only visible as separate pictures when the taskbar is set to never combine buttons.")
    Add("toggle", "Taskbar.TaskbarThumbIcon", "Show a picture of the snip on its taskbar button", "And in Alt+Tab.  Off = the scissors icon.", 1)
    Add("seg", "Taskbar.TaskbarThumbFill", "The picture shows", "", 0, {opts: [[0, "The whole snip"], [1, "Its centre, cropped square"]], dep: "Taskbar.TaskbarThumbIcon"})

    DefGrp("Rotated snips")
    Add("color", "SnipWindow.TransColor", "See-through color for the corners of rotated snips", "Magenta, because it almost never appears in a screenshot.  Change it only if parts of your snips turn see-through.", "FF00FF")

    ; ---------------------------------------------------------------- Adjusting and saving
    DefSec("adjust", "Adjusting and saving", "Panning, resizing and straightening a snip after it is captured, and the Save Image As dialog.")
    DefGrp("Room to adjust", "Every snip keeps a frozen copy of the screen around it, so you can still pan it, grow it, or straighten it afterwards.")
    Add("number", "Capture.CaptureAdjustMargin", "Extra pixels captured around the selection", "How far a snip can be panned or grown in any direction later.  More uses more memory per snip.  0 = none.", 250, {min: 0, max: 99999, unit: "px"})
    DefGrp("Mouse gestures")
    Add("slider", "Gestures.PanDragDivisor", "Right-drag panning speed", "Pixels of mouse movement per pixel of pan.  Higher = finer and slower.", 3, {min: 1, max: 20, step: 1, unit: ": 1"})
    Add("slider", "Gestures.ResizeDragDivisor", "Alt+right-drag resizing speed", "Pixels of mouse movement per pixel of resize.  Higher = finer and slower.", 3, {min: 1, max: 20, step: 1, unit: ": 1"})
    Add("slider", "Gestures.PanClickSlop", "A right-drag shorter than this is a right-click", "And opens the snip's menu instead of panning.", 5, {min: 0, max: 50, step: 1, unit: "px"})
    Add("slider", "Gestures.EdgeGrabZone", "Grabbable edge for resizing", "How far in from each edge you can grab.  Never narrower than the border.", 6, {min: 1, max: 30, step: 1, unit: "px"})
    DefGrp("Straighten", "Turns the picture inside a fixed frame, e.g. to square up a skewed table before OCR.")
    Add("slider", "Straighten.StraightenStep", "Alt+comma / Alt+period turns by", "", 1, {min: 1, max: 15, step: 1, unit: "°"})
    Add("slider", "Straighten.StraightenFineStep", "... and with Shift held", "", 0.5, {min: 0, max: 5, step: 0.1, dec: 1, unit: "°"})
    Add("slider", "Straighten.StraightenMaxAngle", "Never straighten more than", "Either way.  In practice the margin above runs out first.", 15, {min: 1, max: 45, step: 1, unit: "°"})
    DefGrp("Save Image As")
    Add("file", "Saving.SaveDefaultFolder", "Start in this folder", "%USERPROFILE% works here.  After the first save, the folder you last used is remembered until ScreenSnip restarts.", "%USERPROFILE%\Pictures", {folder: 1, ess: 1})
    Add("seg", "Saving.SaveDefaultExt", "Default format", "PNG keeps the corners of rotated snips transparent.", "png", {opts: [["png", "PNG"], ["jpg", "JPG"], ["bmp", "BMP"]]})

    ; ---------------------------------------------------------------- History
    DefSec("history", "Snip history", "Remembers your snips, markup included, so you can reopen them later, even after a restart." ModNote("SnipHistory.ahk"))
    DefGrp("Keeping snips")
    Add("toggle", "History.HistoryEnabled", "Save every new snip", "In Data\History, as ordinary image files.  Off = only snips you tick on their own History menu.", 0, {ess: 1})
    Add("number", "History.MaxSnips", "Keep at most", "The ones unused for longest go first.  Pinned snips are always kept.  0 = no limit.", 100, {min: 0, max: 10000, unit: "snips"})
    Add("number", "History.MaxDays", "Delete snips not used for", "Pinned snips are always kept.  0 = never.", 30, {min: 0, max: 3650, unit: "days"})
    DefGrp("Privacy", "An editable snip keeps the original pixels under any Blur or Eraser, and the extra margin around the selection.")
    Add("ddl", "History.FlattenMode", "Save only the finished picture", "Nothing hidden is kept, but the markup can't be edited later.", "none", {opts: [["none", "Never: keep all pixels"], ["redacted", "If it has Blur or Eraser"], ["all", "Always"]]})
    Add("toggle", "History.SaveWindowTitle", "Remember the title of the window captured", "Shown and searchable in the browser.  Off = just the program's name.", 1)
    DefGrp("The history browser")
    Add("slider", "History.ThumbWidth", "Thumbnail width", "", 180, {min: 80, max: 400, step: 10, unit: "px"})
    Add("combo", "History.BrowseKey", "Hotkey to open it", "^ = Ctrl, + = Shift, ! = Alt, # = Win.  Blank = none.", "^PrintScreen", {opts: ["^PrintScreen", "^!h", "#!h"]})
    Add("combo", "History.ReopenKey", "Hotkey to reopen the last closed snip", "Press it again for the one before.  Blank = none.", "^+PrintScreen", {opts: ["^+PrintScreen", "^!r", "#!r"]})

    ; ---------------------------------------------------------------- Markup
    DefSec("markup", "Markup", "Annotating a snip.  These are the starting values for new objects; the Pallet changes each object as you draw, and its 'Save as default' button writes many of these same settings." ModNote("SnipMarkup.ahk"))
    DefGrp("Starting style")
    Add("color", "Markup.Color", "Line and outline color", "Arrows, lines, shape outlines, callout borders.", "E81123", {ess: 1})
    Add("color", "Markup.FillColor", "Fill color", "Filled shapes and callout bubbles.  Ctrl+click a Pallet swatch to set it.", "FFFFFF")
    Add("toggle", "Markup.FillShapes", "Start rectangles and ellipses filled", "Off = outline only, so you can see what you are pointing at.", 0)
    Add("slider", "Markup.Thickness", "Line thickness", "", 3, {min: 1, max: 16, step: 1, unit: "px"})
    Add("slider", "Markup.ArrowHeadScale", "Arrowhead size", "In multiples of the line thickness, so heads stay in proportion when it changes.", 3.5, {min: 0.5, max: 8, step: 0.1, dec: 1, unit: "x"})
    Add("color", "Markup.HighlightColor", "Highlighter color", "", "FFF200")
    Add("slider", "Markup.HighlightAlpha", "Highlighter strength", "Keep it low so the text underneath stays readable.", 90, {min: 10, max: 255, step: 5, fmt: "alpha"})
    Add("combo", "Markup.FontName", "Font for text, callouts and numbers", "", "Segoe UI", {opts: FontList()})
    Add("number", "Markup.FontSize", "Text size", "In image pixels, so a label keeps its size relative to the screenshot.", 18, {min: 6, max: 200, unit: "image pixels"})

    DefGrp("Keeping marks readable")
    Add("toggle", "Markup.Outline", "Draw a thin contrasting halo under each object", "Stops a red arrow vanishing into a red toolbar.", 1)
    Add("slider", "Markup.OutlineWidth", "Halo width", "", 2, {min: 1, max: 8, step: 1, unit: "px", dep: "Markup.Outline"})
    Add("toggle", "Markup.Shadow", "Give new objects a drop shadow", "", 0)
    Add("slider", "Markup.ShadowOffset", "Shadow distance", "", 2, {min: 1, max: 20, step: 1, unit: "px", dep: "Markup.Shadow"})
    Add("slider", "Markup.ShadowAlpha", "Shadow darkness", "", 110, {min: 0, max: 255, step: 5, fmt: "alpha", dep: "Markup.Shadow"})

    DefGrp("Line styles", "The dash pattern and end shapes each tool starts with.  Your own patterns and arrowheads, made with Line Styles... in the Pallet's menu, are in the lists too.")
    dashes := ["solid", "dash", "dot", "dashdot", "dashdotdot"], caps := ["none", "arrow", "stealth", "hollow", "chevron", "bar", "dot", "circle", "square", "diamond"]
    for n in IniNames("MarkupDashes")
        dashes.Push(n)
    for n in IniNames("MarkupCaps")
        caps.Push(n)
    members := []
    for t in [["Line", "Line", "none"], ["Arrow", "Arrow", "arrow"], ["Path", "Path Arrow", "arrow"], ["Pen", "Pen", "none"]] {
        members.Push(Add("cell", "Markup." t[1] "Dash", t[2], "dash", "solid", {opts: dashes}))
        members.Push(Add("cell", "Markup." t[1] "CapStart", t[2], "start", "none", {opts: caps}))
        members.Push(Add("cell", "Markup." t[1] "CapEnd", t[2], "end", t[3], {opts: caps}))
    }
    grid := PushRow({kind: "grid", members: members})
    for m in members
        m.gridRow := grid, grid.hay .= " " m.label " " m.key
    grid.hay .= " dash cap arrowhead end start line style"

    DefGrp("Corners and paths")
    Add("number", "Markup.RectCorner", "Rectangle and highlighter corner radius", "0 = square corners.", 0, {min: 0, max: 200, unit: "image pixels"})
    Add("number", "Markup.CalloutCorner", "Callout corner radius", "-1 = automatic, from the font size.", -1, {min: -1, max: 200, unit: "image pixels"})
    Add("slider", "Markup.PathCornerRadius", "Path Arrow elbow radius", "Changing it restyles existing paths too.", 7, {min: 0, max: 40, step: 1, unit: "px"})
    Add("slider", "Markup.PathTurnTolerance", "Path Arrow: sideways travel before a corner is made", "Raise it if a shaky hand makes unwanted corners.", 14, {min: 4, max: 60, step: 1, unit: "px"})
    Add("number", "Markup.PathMaxSegments", "Path Arrow: most segments in one path", "", 24, {min: 2, max: 100, unit: "segments"})

    DefGrp("Number badges", "The numbered 'step' badges.  Drag a badge's tip handle to aim its tail.")
    Add("slider", "Markup.NumberTail", "Teardrop tail length", "In disc widths.  0 = a plain disc.", 1.2, {min: 0, max: 3, step: 0.1, dec: 1, unit: "x"})
    Add("slider", "Markup.NumberAngle", "Tail direction", "0 = right, 90 = down, 180 = left, 270 = up.", 0, {min: 0, max: 355, step: 5, unit: "°"})
    Add("slider", "Markup.NumberCorner", "Rounding at the tip", "0 = a sharp point.", 0, {min: 0, max: 40, step: 1, unit: "px"})
    Add("slider", "Markup.NumberPad", "Space around the numeral", "As a fraction of the font size.  Lower = tighter.", 0.28, {min: 0, max: 1, step: 0.01, dec: 2})
    Add("number", "Markup.NumberDia", "Disc size", "0 = sized to fit the number.  The Pallet's Head box sets it per badge.", 0, {min: 0, max: 400, unit: "image pixels"})

    DefGrp("Blur and eraser")
    Add("seg", "Markup.Pixelate", "The Blur tool hides things by", "Pixelating makes it obvious that something was hidden on purpose.", 1, {opts: [[1, "Pixelating"], [0, "Blurring softly"]]})
    Add("slider", "Markup.BlurAmount", "Blur strength", "With pixelating, the block size.  8 to 12 hides ordinary text.", 10, {min: 2, max: 64, step: 1, unit: "px"})
    Add("number", "Markup.EraserWidth", "Eraser width", "", 16, {min: 1, max: 200, unit: "image pixels"})
    Add("color", "Markup.EraserColor", "Erased areas show this color", "On new snips.  Each snip keeps its own once you start erasing.", "FFFFFF")

    DefGrp("The Pallet and selecting")
    Add("toggle", "Markup.PalletAutoShow", "Show the tool Pallet when markup starts", "Off = F3 shows it.", 1, {ess: 1})
    Add("number", "Markup.PalletGap", "Gap between the snip and the Pallet", "", 12, {min: 0, max: 200, unit: "px"})
    Add("toggle", "Markup.CtrlClickSelect", "Ctrl+click an object to select it, whatever tool is in hand", "Also starts markup on a snip that isn't being marked up.", 1)
    Add("toggle", "Markup.StickyTool", "Then give the drawing tool back on the next click on bare image", "", 1, {dep: "Markup.CtrlClickSelect"})
    Add("slider", "Markup.HandleSize", "Selection handle size", "", 7, {min: 3, max: 20, step: 1, unit: "px"})
    Add("color", "Markup.HandleColor", "Selection handle color", "A color you would never draw in.", "00A2FF")
    Add("number", "Markup.UndoDepth", "Undo steps per snip", "", 60, {min: 1, max: 500, unit: "steps"})

    ; ---------------------------------------------------------------- OCR
    DefSec("ocr", "Text recognition (OCR)", "Copy Text (PaddleOCR) and Copy Table (PaddleOCR).  Copy Text (Windows) uses the reader built into Windows and has no settings here." ModNote("SnipOCR.ahk"))
    DefGrp("The PaddleOCR engine")
    Add("file", "SnipOCR.OcrPaddleExe", "PaddleOCR-json.exe", "Its 'models' folder must sit beside it.  A relative path starts from the ScreenSnip folder.", "Resources\PaddleOCR-json\PaddleOCR-json.exe")
    Add("ddl", "SnipOCR.OcrLangConfig", "Language", "The list is read from the engine's models folder.", "models\config_en.txt", {opts: OcrLanguages(), ess: 1})
    Add("slider", "SnipOCR.OcrUpscale", "Enlarge the snip before reading it", "Screen text is small; 2x to 3x reads much better.  1 = off.", 3, {min: 1, max: 6, step: 1, unit: "x"})
    Add("number", "SnipOCR.OcrLimitSideLen", "Engine's size limit", "0 = automatic (recommended).  A fixed number can shrink the enlarged image right back down.", 0, {min: 0, max: 16384, unit: "px"})
    Add("number", "SnipOCR.OcrMaxSideLen", "Automatic mode: largest size", "Past this the engine shrinks the image.  If you hit it, lower the enlargement instead.", 6144, {min: 512, max: 16384, unit: "px"})
    Add("color", "SnipOCR.OcrRotateFill", "Fill for the corners of a tilted snip", "White reads as blank page.", "FFFFFF")
    DefGrp("Building a table", "The engine returns loose blocks of text; these decide how they are sorted into rows and columns.  Distances are in multiples of the typical text height, so they work at any size.")
    Add("slider", "SnipOCR.OcrRowTol", "Same row if within", "In multiples of the text height.", 0.6, {min: 0, max: 3, step: 0.05, dec: 2, unit: "x"})
    Add("slider", "SnipOCR.OcrColTol", "Same column if left edges are within", "In multiples of the text height.", 1.2, {min: 0, max: 5, step: 0.05, dec: 2, unit: "x"})
    Add("toggle", "SnipOCR.OcrReflow", "Join cells whose text wraps onto several lines", "Otherwise a 5-row table can come out as 31 rows.", 1)
    Add("slider", "SnipOCR.OcrReflowRatio", "Only if row gaps are this much bigger than line gaps", "Lower = more eager.  Below about 1.6, separate rows may merge.", 1.8, {min: 0, max: 5, step: 0.1, dec: 1, unit: "x", dep: "SnipOCR.OcrReflow"})
    Add("slider", "SnipOCR.OcrReflowGapFactor", "A gap is a row border if it is bigger than", "In multiples of the typical gap.", 1.8, {min: 0, max: 5, step: 0.1, dec: 1, unit: "x", dep: "SnipOCR.OcrReflow"})
    Add("number", "SnipOCR.OcrReflowAnchorCol", "Key column", "The column with text on every real row.  Almost always 1.", 1, {min: 0, max: 10, unit: "", dep: "SnipOCR.OcrReflow"})
    Add("slider", "SnipOCR.OcrNotATableWarn", "Warn 'not a table' if this much of the text is in one column", "That is prose or a form, and Copy Text would do better.", 0.6, {min: 0, max: 1, step: 0.05, dec: 2})
    Add("slider", "SnipOCR.OcrMinScore", "Drop text the engine is less sure of than", "0 = keep everything (recommended).", 0, {min: 0, max: 1, step: 0.1, dec: 1})
    Add("slider", "SnipOCR.OcrMarkBelow", "Add a ? to cells less certain than", "0 = off.  Marked cells become text, not numbers, in Excel.", 0, {min: 0, max: 1, step: 0.1, dec: 1})
    DefGrp("Troubleshooting")
    Add("toggle", "SnipOCR.OcrDebug", "Save what the engine saw and returned, in the Data folder", "Three files per run.  Leave off.", 0)

    ; ---------------------------------------------------------------- AI
    DefSec("ai", "Ask AI", "Copy Text (AI), Copy Table (AI) and Ask AI About Snip send the snip to OpenAI.  Your API key is in Data\ApiKeys.ini, which this dashboard never reads or writes." ModNote("SnipAI.ahk"))
    DefGrp("The model")
    Add("text", "SnipAI.AiModel", "Model", "Any vision-capable OpenAI model your account can use.", "gpt-5.6", {w: 150})
    Add("seg", "SnipAI.AiDetail", "Image detail", "Low costs about a tenth as much but can't read fine print.", "high", {opts: [["high", "High"], ["low", "Low"]]})
    Add("number", "SnipAI.AiMaxSide", "Shrink the snip to at most", "On its longest side.  Larger only adds upload time.", 2048, {min: 256, max: 4096, unit: "px"})
    DefGrp("Tables and text")
    Add("toggle", "SnipAI.AiGroundWithOcr", "Run PaddleOCR first and give the model its text as a spelling check", "Skipped if PaddleOCR isn't installed.", 1)
    Add("toggle", "SnipAI.AiNormalizeTablePunct", "Plain dashes, quotes and spaces in table cells", "So tables paste cleanly into a spreadsheet.  Copy Text stays as written.", 1)
    Add("toggle", "SnipAI.AiDashCellToEmpty", "Blank out cells that hold only a dash", "Keeps number columns numeric in Excel.", 0)
    Add("toggle", "SnipAI.AiShowTokenUsage", "Show the token counts after each call", "", 0)
    DefGrp("Ask AI question history")
    Add("toggle", "SnipAI.AiKeepHistory", "Remember the questions I ask", "Turn off if your questions can contain private text.", 1)
    Add("number", "SnipAI.AiHistoryMax", "Remember up to", "", 15, {min: 0, max: 100, unit: "questions", dep: "SnipAI.AiKeepHistory"})
    DefGrp("Timeouts", "Vision calls are slow; a dense table can take a while.")
    Add("number", "SnipAI.AiResolveTimeout", "Finding the server", "", 10000, {min: 1000, max: 60000, unit: "ms", ms: 1})
    Add("number", "SnipAI.AiConnectTimeout", "Connecting", "", 10000, {min: 1000, max: 60000, unit: "ms", ms: 1})
    Add("number", "SnipAI.AiSendTimeout", "Sending the snip", "", 60000, {min: 5000, max: 300000, unit: "ms", ms: 1})
    Add("number", "SnipAI.AiReceiveTimeout", "Waiting for the answer", "", 180000, {min: 10000, max: 600000, unit: "ms", ms: 1})
    Add("number", "SnipAI.AiWaitSecs", "Give up on the whole call after", "Keep in step with the line above.", 180, {min: 10, max: 600, unit: "seconds"})
    DefGrp("Troubleshooting")
    Add("toggle", "SnipAI.AiDebug", "Save each request and answer in the Data folder", "Holds your snip and question, not your API key.", 0)

    ; ---------------------------------------------------------------- Imgur
    DefSec("imgur", "Imgur", "Uploading snips (and image files, from the tray menu) to Imgur." ModNote("SnipImgur.ahk"))
    Add("toggle", "SnipImgur.ImgurConfirmBeforeUpload", "Ask before the one-click upload", "An upload is public to anyone with the link, and can only be deleted while ScreenSnip is still running.", 1, {ess: 1})
    Add("ddl", "SnipImgur.ImgurDefaultFormat", "Link to copy", "Also the starting choice in the Uploader.", "BBCode [img]", {opts: MetaOpts("SnipImgur.ImgurDefaultFormat", ["Direct link", "BBCode [img]", "Markdown", "HTML img tag", "Page link"])})
    Add("number", "SnipImgur.ImgurProgressDelayMs", "Show the progress window after", "Quick uploads never flash it.", 500, {min: 0, max: 5000, unit: "ms", ms: 1})
    DefGrp("Timeouts", "Tighter than the AI ones: there is a Cancel button.")
    Add("number", "SnipImgur.ImgurResolveTimeout", "Finding the server", "", 8000, {min: 1000, max: 60000, unit: "ms", ms: 1})
    Add("number", "SnipImgur.ImgurConnectTimeout", "Connecting", "", 10000, {min: 1000, max: 60000, unit: "ms", ms: 1})
    Add("number", "SnipImgur.ImgurSendTimeout", "Uploading", "", 30000, {min: 5000, max: 300000, unit: "ms", ms: 1})
    Add("number", "SnipImgur.ImgurReceiveTimeout", "Waiting for the link", "", 60000, {min: 5000, max: 300000, unit: "ms", ms: 1})

    ; ---------------------------------------------------------------- Games
    DefSec("games", "Puzzles and games", "The Slide, Swap and Jigsaw puzzles on a snip's menu.")
    DefGrp("Slide and Swap puzzles", ModNote("SnipPuzzle.ahk", true))
    Add("number", "Puzzle.GridCols", "Columns", "For the Play item.  The submenu's fixed sizes ignore it.", 4, {min: 2, max: 12, unit: ""})
    Add("number", "Puzzle.GridRows", "Rows", "", 4, {min: 2, max: 12, unit: ""})
    Add("number", "Puzzle.MaxBoardSize", "Largest board", "On its longest side.  0 = no limit.", 0, {min: 0, max: 2000, unit: "px"})
    Add("number", "Puzzle.MinBoardSize", "Smallest board", "Tiny snips are scaled up so the tiles are big enough to click.", 300, {min: 100, max: 1200, unit: "px"})
    Add("slider", "Puzzle.TileGap", "Gap between tiles", "", 2, {min: 0, max: 12, step: 1, unit: "px"})
    Add("toggle", "Puzzle.ShowNumbers", "Number each tile", "Much easier.", 1)
    Add("toggle", "Puzzle.TileOutline", "Outline each tile", "", 1)
    Add("slider", "Puzzle.SlideAnimMs", "Tile movement time", "Below 10 = instant.", 90, {min: 0, max: 400, step: 10, unit: "ms"})
    Add("number", "Puzzle.ShuffleMoves", "Slides when shuffling", "0 = automatic (25 per tile).", 0, {min: 0, max: 2000, unit: "slides"})
    Add("color", "Puzzle.BoardColor", "Board color", "", "1E1E1E")
    Add("color", "Puzzle.SelectColor", "Swap puzzle: picked-up tile ring", "", "FFC24B")
    Add("toggle", "Puzzle.CloseSnipOnStart", "Close the snip when the puzzle starts", "Off = the snip stays as your reference picture.", 0)
    Add("toggle", "Puzzle.SoundOnSolve", "Play a fanfare when solved", "", 1)
    Add("toggle", "Puzzle.AlwaysOnTop", "Keep the puzzle above other windows", "", 1)
    DefGrp("Jigsaw", ModNote("SnipJigsaw.ahk", true))
    Add("number", "Jigsaw.PieceCount", "Pieces", "For the Play item.  A target: the grid follows the snip's shape.", 48, {min: 12, max: 300, unit: "pieces"})
    Add("number", "Jigsaw.MaxBoardSize", "Largest picture", "0 = no limit.", 0, {min: 0, max: 2000, unit: "px"})
    Add("number", "Jigsaw.MinBoardSize", "Smallest picture", "", 280, {min: 100, max: 1200, unit: "px"})
    Add("slider", "Jigsaw.CanvasScale", "Table size", "As a share of the picture.  More room to spread pieces out.", 180, {min: 110, max: 280, step: 5, unit: "%"})
    Add("number", "Jigsaw.SnapPixels", "Snap pieces together within", "0 = automatic.", 0, {min: 0, max: 80, unit: "px"})
    Add("slider", "Jigsaw.KnobDepth", "Tab size", "Around 22 is the classic jigsaw look.", 22, {min: 8, max: 40, step: 1, unit: "%"})
    Add("toggle", "Jigsaw.PieceOutline", "Outline each piece", "Also hides jagged cut edges.", 1)
    Add("toggle", "Jigsaw.ShowBoardOutline", "Show where the finished picture goes", "", 1)
    Add("color", "Jigsaw.FeltColor", "Table color", "The Felt slider on the puzzle's toolbar works from this.", "141A20")
    Add("toggle", "Jigsaw.SoundOnSnap", "Click when pieces join", "", 1)
    Add("toggle", "Jigsaw.SoundOnSolve", "Play a fanfare when solved", "", 1)
    Add("toggle", "Jigsaw.CloseSnipOnStart", "Close the snip when the jigsaw starts", "", 0)
    Add("toggle", "Jigsaw.AlwaysOnTop", "Keep the jigsaw above other windows", "", 1)

    ; ---------------------------------------------------------------- Tooltips and Sticky Notes
    DefSec("tips", "Tooltips and Sticky Notes", "How ScreenSnip's status messages look via Just Me's ToolTipOptions, and sending snips to Sticky Notes.")
    DefGrp("Tooltips", "The OCR, AI, Imgur and other status messages." ModNote("ToolTipOptions.ahk"))
    Add("toggle", "Tooltips.EnhanceToolTips", "Style the tooltips", "Off = plain Windows tooltips.", 1, {ess: 1})
    Add("combo", "Tooltips.TipFontName", "Font", "Blank = the Windows font.  A monospaced font lines up OCR'd columns.", "Segoe UI", {opts: FontList(), dep: "Tooltips.EnhanceToolTips"})
    Add("slider", "Tooltips.TipFontSize", "Text size", "", 12, {min: 6, max: 40, step: 1, unit: "pt", dep: "Tooltips.EnhanceToolTips", ess: 1})
    Add("text", "Tooltips.TipFontStyle", "Extra font styles", "Space-separated: bold italic underline strike, or wNNN for weight.", "", {w: 150, dep: "Tooltips.EnhanceToolTips"})
    Add("color", "Tooltips.TipTextColor", "Text color", "A color name like Black works too.  Blank both = Windows' own colors.", "FFFFFF", {blank: 1, dep: "Tooltips.EnhanceToolTips"})
    Add("color", "Tooltips.TipBackColor", "Background color", "", "1E1E1E", {blank: 1, dep: "Tooltips.EnhanceToolTips"})
    Add("slider", "Tooltips.TipMarginL", "Padding: left", "All four at 0 = Windows' own spacing.", 10, {min: 0, max: 50, step: 1, unit: "px", dep: "Tooltips.EnhanceToolTips"})
    Add("slider", "Tooltips.TipMarginT", "Padding: top", "", 8, {min: 0, max: 50, step: 1, unit: "px", dep: "Tooltips.EnhanceToolTips"})
    Add("slider", "Tooltips.TipMarginR", "Padding: right", "", 10, {min: 0, max: 50, step: 1, unit: "px", dep: "Tooltips.EnhanceToolTips"})
    Add("slider", "Tooltips.TipMarginB", "Padding: bottom", "", 8, {min: 0, max: 50, step: 1, unit: "px", dep: "Tooltips.EnhanceToolTips"})
    Add("text", "Tooltips.TipTitle", "Bold title line", "Blank = no title (recommended for short messages).", "", {w: 150, dep: "Tooltips.EnhanceToolTips"})
    Add("ddl", "Tooltips.TipTitleIcon", "Title icon", "Only with a title.", 4, {opts: [[0, "None"], [1, "Info"], [2, "Warning"], [3, "Error"], [4, "Info, large"], [5, "Warning, large"], [6, "Error, large"]], dep: "Tooltips.EnhanceToolTips"})
    PushRow({kind: "extra", x: "tip"})
    DefGrp("Sticky Notes", "Adds 'Send to Sticky Note' to a snip's menu: the snip goes into the note open in a running Sticky Notes." ModNote("SnipStickyNote.ahk"))
    Add("toggle", "StickyNote.Enabled", "Add 'Send to Sticky Note' to the snip menu", "", 1)
    Add("file", "StickyNote.ProcessName", "Sticky Notes program", "Its file name; only used to warn you when it isn't running.  Blank = no check.", "StickyNotes.exe", {nameonly: 1, dep: "StickyNote.Enabled"})
    Add("toggle", "StickyNote.ShowTip", "Confirm with a tooltip after sending", "", 1, {dep: "StickyNote.Enabled"})
    Add("number", "StickyNote.TipMs", "Show it for", "The 'not running' warning stays twice as long.", 1500, {min: 0, max: 5000, unit: "ms", ms: 1, dep: "StickyNote.ShowTip"})

    ; ---------------------------------------------------------------- Tray menu
    DefSec("tray", "Tray menu", "Which items the right-click menu on ScreenSnip's tray icon shows.  The name at the top and Exit at the bottom are always there.  An item whose add-on isn't installed stays hidden either way.")
    DefGrp("Snips")
    Add("toggle", "TrayMenu.ShowFreezeCapture", "Freeze Capture", "The same as the Freeze Capture key: handy when another program has taken that key.", 1, {ess: 1})
    Add("toggle", "TrayMenu.ShowHideAllSnips", "Hide All Snips", "Hides every snip without closing it; choose it again to bring them back.  Same as Shift+PrintScreen.", 1)
    Add("toggle", "TrayMenu.ShowCloseAllSnips", "Close All Snips", "Can't be undone unless snip history is on.", 1)
    DefGrp("History", "Hidden while history is off and empty." ModNote("SnipHistory.ahk"))
    Add("toggle", "TrayMenu.ShowSnipHistory", "Snip History...", "The window of thumbnails.", 1)
    Add("toggle", "TrayMenu.ShowReopenLast", "Reopen Last Closed Snip", "", 1)
    DefGrp("Files")
    Add("toggle", "TrayMenu.ShowImgurUploader", "Imgur Uploader...", "Upload an image file that is already on disc." ModNote("SnipImgur.ahk"), 1)
    Add("toggle", "TrayMenu.ShowSaveFolder", "Open Save Folder", "The folder Save Image As starts in (Adjusting and saving page).", 0)
    DefGrp("Settings", "A snip's right-click menu has both settings items too, so hiding them here doesn't lock you out.")
    Add("toggle", "TrayMenu.ShowSettingsDashboard", "Settings Dashboard...", "This window.", 1)
    Add("toggle", "TrayMenu.ShowSettingsManager", "Settings...", "The Settings Manager: every ini key, with full help.", 1)
    Add("toggle", "TrayMenu.ShowStartWithWindows", "Start with Windows", "Hiding the item doesn't remove a startup shortcut that is already there.", 1)
    DefGrp("Help")
    Add("toggle", "TrayMenu.ShowHelp", "ScreenSnip Help", "The hotkey cheat sheet.  F1 on a snip shows it too.", 1)
    Add("toggle", "TrayMenu.ShowManual", "User Manual", "Opens Documentation\ScreenSnip-Manual.md.", 1)
    Add("toggle", "TrayMenu.ShowOnlineManual", "Online User Manual", "The same manual on GitHub, in your browser: with pictures, and always the latest version.", 1)
    DefGrp("The program itself")
    Add("toggle", "TrayMenu.ShowScriptFolder", "Open ScreenSnip Folder", "", 0)
    Add("toggle", "TrayMenu.ShowEditScript", "Edit Script", "Opens ScreenSnip.ahk in your editor.  For people changing the code.", 0)
    Add("toggle", "TrayMenu.ShowSuspend", "Suspend Hotkeys", "Turns ScreenSnip's hotkeys off and on, for when they clash with another program.", 0)
    Add("toggle", "TrayMenu.ShowRestart", "Restart ScreenSnip", "Re-reads the settings.  Closes any open snips.", 1)

    ; ---------------------------------------------------------------- the settings tools themselves
    DefSec("settools", "Settings windows", "This dashboard and the Settings Manager.  ScreenSnip itself doesn't read these, so saving them needs no restart.")
    Add("file", "SettingsTools.ColorThemeFile", "Color theme file", "A colorThemeSettings.ini from the Color Theme Integrator; it can live in another project's Data folder.  Blank = Data\colorThemeSettings.ini if there is one, else the plain light theme.  'My color theme' on the left uses it."
        , "", {filter: "Color theme (*.ini)", norestart: 1, relaunch: 1})
    DefGrp("When the dashboard opens", "The same choices as on the left of the window, which saves them as soon as you change them.  A command-line parameter (/list, /dark, /noini...) overrides them for one run.")
    Add("seg", "SettingsTools.DashLayout", "Layout", "", "paged", {opts: [["paged", "One section at a time"], ["list", "One long list"]], norestart: 1})
    Add("ddl", "SettingsTools.DashColors", "Colors", "", "mine", {opts: [["mine", "My color theme (the file above)"], ["light", "Light"], ["dark", "Dark"]], norestart: 1, relaunch: 1})
    Add("toggle", "SettingsTools.DashShowIniNames", "Show the [Section] Key under each row", "", 1, {norestart: 1, relaunch: 1})
}

; " (Resources\X.ahk isn't installed...)" when an add-on is missing, so its settings explain
; why they do nothing.  'alone' drops the leading spaces for an otherwise empty description.
ModNote(file, alone := false) {
    if FileExist(A_ScriptDir "\" file)
        return ""
    return (alone ? "" : "  ") "(Resources\" file " isn't installed, so these settings have no effect right now.)"
}

FontList() => ["Segoe UI", "Arial", "Calibri", "Tahoma", "Verdana", "Consolas", "Cascadia Mono", "Courier New"]

; The PaddleOCR language configs actually installed: models\config_*.txt beside the engine.
OcrLanguages() {
    names := Map("en", "English", "chinese", "Chinese (simplified)", "chinese_cht", "Chinese (traditional)"
        , "japan", "Japanese", "korean", "Korean", "cyrillic", "Cyrillic (Russian and others)")
    exe := ResolvePath(ReadIni("SnipOCR.OcrPaddleExe", "Resources\PaddleOCR-json\PaddleOCR-json.exe"))
    SplitPath(exe, , &dir)
    out := []
    Loop Files, dir "\models\config_*.txt" {
        id := RegExReplace(A_LoopFileName, "i)^config_|\.txt$")
        out.Push(["models\" A_LoopFileName, (names.Has(id) ? names[id] : id) "     (" A_LoopFileName ")"])
    }
    if !out.Length                              ; engine not found: fall back to the json's list
        for v in MetaOpts("SnipOCR.OcrLangConfig", ["models\config_en.txt"])
            out.Push([v[1], v[1]])
    return out
}

; A list key's choices from the json's "validation" (a|b|c), as [value, label] pairs.
MetaOpts(key, fallback) {
    vals := META.Has(key) && META[key].valid != "" ? StrSplit(META[key].valid, "|") : fallback
    out := []
    for v in vals
        out.Push(IsObject(v) ? v : [v, v])
    return out
}

; The key names in one ini section (the user's own arrowheads and dash patterns).
IniNames(sec) {
    out := []
    for k in INIORDER
        if InStr(k, sec ".") = 1
            out.Push(SubStr(k, StrLen(sec) + 2))
    return out
}

; Any key in the user's snipSettings.ini that DefineSettings() didn't place gets a plain row in
; "More settings", typed and labelled from the metadata json.
AddLeftovers() {
    for key in INIORDER
        if !BYKEY.Has(key) && !IsSkipped(key)
            MOREKEYS.Push(key)
    if !MOREKEYS.Length
        return
    DefSec("more", "More settings", "Settings this dashboard has no page for yet -- usually ones added in a recent update.  They are listed here automatically, with the Settings Manager's descriptions.")
    for key in MOREKEYS {
        mt := META.Has(key) ? META[key] : {label: StrSplit(key, ".")[2], help: "", type: "text", min: "", max: "", dec: "", valid: ""}
        desc := FirstSentence(mt.help)
        lo := mt.min = "" ? 0 : mt.min, hi := mt.max = "" ? 99999 : mt.max
        switch mt.type {
        case "boolean": Add("toggle", key, mt.label, desc, 0)
        case "integer": Add("number", key, mt.label, desc, 0, {min: lo, max: hi, unit: ""})
        case "float":
            d := mt.dec = "" ? 2 : mt.dec
            Add("slider", key, mt.label, desc, 0, {min: lo, max: mt.max = "" ? 10 : hi, step: 10 ** -d, dec: d})
        case "color":   Add("color", key, mt.label, desc, "000000")
        case "file":    Add("file", key, mt.label, desc, "")
        case "list":    Add("ddl", key, mt.label, desc, "", {opts: MetaOpts(key, [""])})
        default:        Add("text", key, mt.label, desc, "", {w: 230})
        }
    }
}
IsSkipped(key) {
    for re in SKIP
        if key ~= re
            return true
    return false
}
FirstSentence(t) {
    t := Trim(RegExReplace(t, "\s+", " "))
    return RegExMatch(t, "^.{20,180}?[.!?](?=\s|$)", &m) ? m[0] : SubStr(t, 1, 180)
}

DefSec(id, title, desc) {
    global CURSEC, CURGRP, CURGRPTITLE
    o := {id: id, title: title, desc: desc}
    SECS.Push(o), SECMAP[id] := o
    CURSEC := id, CURGRP := 0, CURGRPTITLE := ""
    o.row := PushRow({kind: "sec", label: title})
}
DefGrp(title, desc := "") {
    global CURGRP, CURGRPTITLE
    CURGRPTITLE := title
    r := PushRow({kind: "grp", label: title, desc: Trim(desc)})
    CURGRP := ROWS.Length, r.grp := CURGRP
}

PushRow(r) {
    r.sec := CURSEC, r.grp := (r.kind = "sec") ? -1 : CURGRP
    r.ctrls := [], r.pos := [], r.h := 0, r.y := 0, r.vis := false, r.show := false
    r.hay := (CURSEC != "" ? SECMAP[CURSEC].title : "") " " CURGRPTITLE
    ROWS.Push(r)
    return r
}

Add(type, key, label, desc, def, extra := "") {
    s := {type: type, key: key, label: label, desc: desc, def: def, sec: CURSEC, dep: "", ctrls: [], ess: 0, unit: ""}
    if IsObject(extra)
        for k, v in extra.OwnProps()
            s.%k% := v
    s.def := DefaultFor(key, def)                 ; the json's default wins over the fallback
    s.value := ReadIni(key, s.def)
    ; A number with a blank or broken value in the ini: ScreenSnip uses its default then, so
    ; show that (unchanged, so it is not written back unless you change it).
    if (type = "slider" || type = "number") && !IsNumber(s.value)
        s.value := s.def
    s.orig := s.value
    ALL.Push(s), BYKEY[key] := s
    if type != "cell" {
        s.r := PushRow({kind: "set", s: s})
        s.r.hay .= " " label " " desc " " key (META.Has(key) ? " " META[key].label : "")   ; Settings Manager names find it too
    }
    return s
}

; ---------------------------------------------------------------- the ini
; Read the whole ini the way ScreenSnip's SnipCfgLoad() does: one IniRead per section, first
; '=' only, no quote stripping.  Keys are trimmed, and so are values (as SnipCfg() does).
LoadIni() {
    global INIORDER
    m := Map(), m.CaseSense := false, INIORDER := []
    if !FileExist(IniPath)
        return m
    for sec in StrSplit(IniRead(IniPath), "`n") {
        if (sec := Trim(sec)) = ""
            continue
        for line in StrSplit(IniRead(IniPath, sec), "`n") {
            if SubStr(LTrim(line), 1, 1) = ";" || !(p := InStr(line, "="))
                continue
            k := sec "." Trim(SubStr(line, 1, p - 1))
            if !m.Has(k)
                INIORDER.Push(k)
            m[k] := Trim(SubStr(line, p + 1))
        }
    }
    return m
}
ReadIni(key, def) => INI.Has(key) ? INI[key] : def
DefaultFor(key, fallback) => META.Has(key) && META[key].def != "" ? META[key].def : fallback

; A path from the ini, as ScreenSnip resolves it: %VARS% expanded, relative = from its folder.
ResolvePath(p) {
    while RegExMatch(p, "%(\w+)%", &m)
        p := StrReplace(p, m[0], EnvGet(m[1]))
    if p != "" && !(p ~= "^(\w:|\\\\)")
        p := SNIPDIR "\" p
    return p
}

OpenIni(*) {
    if FileExist(IniPath)
        Run('"' IniPath '"')
    else
        MsgBox("snipSettings.ini was not found:`n" IniPath "`n`nThe dashboard is showing default values.", "Settings Dashboard", "Icon!")
}
; Raise the Settings Manager if it is open (a second launch would replace it and lose its
; unsaved edits); otherwise start it from Resources\, the working directory its relative
; "restart" paths expect.
OpenSettingsManager(*) {
    if hwnd := WinExist("ScreenSnip Settings Manager ahk_class AutoHotkeyGUI") {
        WinActivate(hwnd)
        return
    }
    if FileExist(SMPath ".exe")
        return Run('"' SMPath '.exe"', A_ScriptDir)
    if FileExist(SMPath ".ahk")
        return Run('"' A_AhkPath '" "' SMPath '.ahk"', A_ScriptDir)
    MsgBox("The Settings Manager was not found in the Resources folder.", "Settings Dashboard", "Icon!")
}

; The Settings Manager's metadata.  This json is strict, but it is read with regexes like the
; AC2 one, so a stray comma can't stop the dashboard: only a few fields of each block are needed.
LoadMeta() {
    m := Map()
    if !FileExist(MetaPath)
        return m
    txt := FileRead(MetaPath, "UTF-8")
    pos := 1
    while pos := RegExMatch(txt, 's)"(\w+\.\w+)"\s*:\s*\{(.*?)\n\s*\}', &b, pos) {
        o := {label: JStr(b[2], "label"), help: JStr(b[2], "help"), type: JStr(b[2], "type"), valid: JStr(b[2], "validation")}
        o.def := JStr(b[2], "default")
        if o.def = ""                                 ; a few blocks spell it "Default"
            o.def := JStr(b[2], "Default")
        o.min := RegExMatch(b[2], '"min"\s*:\s*(-?[\d.]+)', &n) ? n[1] + 0 : ""
        o.max := RegExMatch(b[2], '"max"\s*:\s*(-?[\d.]+)', &n) ? n[1] + 0 : ""
        o.dec := RegExMatch(b[2], '"decimals"\s*:\s*(\d+)', &n) ? Integer(n[1]) : ""
        o.restart := JStr(b[2], "restart")
        m[b[1]] := o
        pos += b.Len
    }
    return m
}
JStr(block, field) {
    if !RegExMatch(block, '"' field '"\s*:\s*"((?:\\.|[^"\\])*)"', &v)
        return ""
    t := StrReplace(v[1], "\\", Chr(1))
    t := StrReplace(StrReplace(StrReplace(t, "\n", "`n"), '\"', '"'), "\t", "`t")
    return StrReplace(t, Chr(1), "\")
}

; "[Capture] SelectionColor" -- the row's home in the ini, shown under its description.
IniTag(s) {
    if !SHOWINI || !InStr(s.key, ".")
        return ""
    p := StrSplit(s.key, ".")
    return "[" p[1] "] " p[2]
}
DescText(s) => (tag := IniTag(s)) = "" ? s.desc : s.desc = "" ? tag : s.desc "   " Chr(0xB7) "   " tag

; Shows the Settings Manager's full help for a key.
ShowHelp(s) {
    mt := META[s.key]
    p := StrSplit(s.key, ".")
    MsgBox(mt.help "`n`n----------`nIn snipSettings.ini:  [" p[1] "]  " p[2] "=" s.value
        . "`nDefault:  " s.def "`nTakes effect after restarting ScreenSnip (which closes any open snips).", mt.label, "Iconi Owner" G.Hwnd)
}

LoadTheme() {
    t := {form: "F3F3F3", font: "1F1F1F", list: "FFFFFF"}
    f := ThemeFile()
    if f != ""                          ; optional; a missing file or a non-hex value keeps the default
        for k in ["form", "font", "list"]
            if RegExMatch(IniRead(f, "ColorSettings", k "Color", ""), "i)^(?:0x)?([0-9A-F]{6})$", &m)
                t.%k% := m[1]
    t.mode := ARGCOLORS != "" ? ARGCOLORS : OneOf(ReadIni("SettingsTools.DashColors", "mine"), ["mine", "light", "dark"])
    if t.mode = "light"
        t.form := "F3F3F3", t.font := "1F1F1F", t.list := "FFFFFF"
    else if t.mode = "dark"
        t.form := "2B2B2B", t.font := "E6E6E6", t.list := "1F1F1F"
    t.dim := Blend(t.font, t.form, 0.25)        ; hints and ini names: secondary, but still easy to read
    t.dark := IsDark(t.form)
    return t
}
; v if it is one of the allowed values (any case), else the first of them.
OneOf(v, allowed) {
    for a in allowed
        if a = Trim(v)
            return a
    return allowed[1]
}
; The Color Theme Integrator's file: wherever [SettingsTools] ColorThemeFile points (it usually
; lives in another project's Data folder), else Data\colorThemeSettings.ini.  "" if neither exists.
ThemeFile() {
    f := ResolvePath(ReadIni("SettingsTools.ColorThemeFile", ""))
    if f = ""
        f := DataDir "\colorThemeSettings.ini"
    return FileExist(f) ? f : ""
}
Blend(a, b, k) {
    out := ""
    loop 3 {
        i := (A_Index - 1) * 2 + 1
        ca := Integer("0x" SubStr(a, i, 2)), cb := Integer("0x" SubStr(b, i, 2))
        out .= Format("{:02X}", Round(ca + (cb - ca) * k))
    }
    return out
}
IsDark(col) {
    col := Integer("0x" col)
    return (0.299 * ((col >> 16) & 0xFF) + 0.587 * ((col >> 8) & 0xFF) + 0.114 * (col & 0xFF)) < 128
}

; ============================================================================
; GUI
; ============================================================================
BuildGui() {
    global G, P, NavLB, SearchEd, TitleTxt, DescTxt, StatusTxt
    G := Gui("+0x02000000", "ScreenSnip Settings Dashboard  v" VERSION)     ; WS_CLIPCHILDREN
    G.BackColor := THEME.form
    G.OnEvent("Close", (*) => CloseDashboard())
    G.SetFont("s10 norm c" THEME.font, "Segoe UI")

    SearchEd := G.Add("Edit", "x10 y12 w225 Background" THEME.list)
    DllCall("user32\SendMessageW", "Ptr", SearchEd.Hwnd, "UInt", 0x1501, "Ptr", 1, "Str", "Search every setting...")   ; EM_SETCUEBANNER
    SearchEd.OnEvent("Change", (*) => SetTimer(DoSearch, -200))
    names := ["Essentials"]
    for o in SECS
        names.Push(o.title)
    names.Push("Changed from default")
    G.SetFont("s11")
    NavLB := G.Add("ListBox", "x10 y46 w225 r" names.Length " Choose1 Background" THEME.list, names)
    NavLB.OnEvent("Change", OnNav)
    G.SetFont("s10 bold")
    G.Add("Text", "x10 y+16", "Layout")
    G.SetFont("norm")
    G.Add("Radio", "x10 y+6 Group" (MODE = "paged" ? " Checked" : ""), "One section at a time").OnEvent("Click", (*) => SetMode("paged"))
    G.Add("Radio", "x10 y+6" (MODE = "list" ? " Checked" : ""), "One long list").OnEvent("Click", (*) => SetMode("list"))
    G.SetFont("bold")
    G.Add("Text", "x10 y+16", "Dashboard colors")
    G.SetFont("norm")
    modes := ["mine", "light", "dark"]
    th := G.Add("DropDownList", "x10 y+6 w225", ["My color theme", "Light", "Dark"])
    for i, m in modes
        if THEME.mode = m
            th.Choose(i)
    th.OnEvent("Change", (ct, *) => (modes[ct.Value] != THEME.mode ? Relaunch(modes[ct.Value]) : 0))
    G.SetFont("bold")
    G.Add("Text", "x10 y+16", "For ini users")
    G.SetFont("norm")
    G.Add("CheckBox", "x10 y+6 w225" (SHOWINI ? " Checked" : ""), "Show ini names on each row").OnEvent("Click", (ct, *) => Relaunch(, ct.Value))

    G.SetFont("s15 bold c" THEME.font)
    TitleTxt := G.Add("Text", "x" (PX + X0) " y8 w680")
    G.SetFont("s9 norm c" THEME.dim)
    DescTxt := G.Add("Text", "x" (PX + X0) " y42 w680 h32")
    G.SetFont("s10 norm c" THEME.font)
    G.Add("Button", "x10 y610 w112 h30", "Settings Manager").OnEvent("Click", OpenSettingsManager)
    G.Add("Button", "x127 y610 w108 h30", "Open the .ini").OnEvent("Click", OpenIni)
    StatusTxt := G.Add("Text", "x" (PX + X0) " y617 w400")
    ; Cancel = the Windows convention: drop what wasn't applied, and close.  (One row at a
    ; time: its reset arrow.)
    G.Add("Button", "x675 y610 w80 h30", "Cancel").OnEvent("Click", (*) => ExitApp())
    G.Add("Button", "x765 y610 w80 h30", "Apply").OnEvent("Click", (*) => ApplyAll(false))
    G.Add("Button", "x855 y610 w80 h30", "OK").OnEvent("Click", (*) => ApplyAll(true))

    ; The scrolling panel: a child window (WS_CHILD, not WS_POPUP) with a vertical scroll bar.
    P := Gui("+Parent" G.Hwnd " -Caption +0x40000000 -0x80000000 +0x200000 +E0x10000")
    P.BackColor := THEME.form
    P.MarginX := 0, P.MarginY := 0
    FLabel()
    y := 0
    for r in ROWS {
        bottom := BuildRow(r, y)
        r.h := bottom - y
        for ct in r.ctrls {
            ct.GetPos(&cx, &cy)
            r.pos.Push([cx, cy - y])
        }
        y := bottom
    }
    P.Show("x" PX " y" PY " w" PW " h" PH " NoActivate")
    ; Show takes w as the client width and adds the scroll bar outside it.  Set the outer size,
    ; so the bar sits inside PW.
    DllCall("SetWindowPos", "Ptr", P.Hwnd, "Ptr", 0, "Int", Round(PX * DPI), "Int", Round(PY * DPI)
        , "Int", Round(PW * DPI), "Int", Round(PH * DPI), "UInt", 0x14)    ; SWP_NOZORDER | SWP_NOACTIVATE

    ; Dark style for push buttons only: checkboxes and radios share class "Button", and
    ; DarkMode_Explorer draws their text black.  ctrl.Type tells them apart.
    if THEME.dark {
        for win in [G, P]
            for hwnd, ctrl in win
                if ctrl.Type = "Button"
                    DllCall("uxtheme\SetWindowTheme", "Ptr", hwnd, "Str", "DarkMode_Explorer", "Ptr", 0)
        DllCall("uxtheme\SetWindowTheme", "Ptr", P.Hwnd, "Str", "DarkMode_Explorer", "Ptr", 0)     ; its scroll bar
    }
    OnMessage(0x0114, OnHScroll)    ; slider readout while dragging
    OnMessage(0x0115, OnVScroll)    ; the panel's scroll bar
    OnMessage(0x020A, OnWheel)      ; wheel scrolls the panel, even over a slider or list
    UpdateHintPreview(), UpdateTipPreview(), UpdateStatus()
}

FLabel() => P.SetFont("s10 norm c" THEME.font, "Segoe UI")
FDesc() => P.SetFont("s9 norm c" THEME.dim, "Segoe UI")
FHead() => P.SetFont("s10 bold c" THEME.font, "Segoe UI")

; Add a control to row r (and to setting s, so it greys out with it).
Ctl(r, s, type, opts, text := "") {
    ct := P.Add(type, opts " Hidden", text)
    r.ctrls.Push(ct)
    if IsObject(s)
        s.ctrls.Push(ct)
    return ct
}
TextBottom(ct) {
    ct.GetPos(, &ty, , &th)
    return ty + th
}

BuildRow(r, y) {
    switch r.kind {
    case "sec":
        Ctl(r, "", "Text", Format("x{} y{} w{} h1 Background{}", X0, y + 10, RX - X0, THEME.dim))
        P.SetFont("s13 bold c" THEME.font, "Segoe UI")
        b := TextBottom(Ctl(r, "", "Text", Format("x{} y{} w{}", X0, y + 18, RX - X0), r.label))
        FLabel()
        return b + 4
    case "grp":
        FHead()
        b := TextBottom(Ctl(r, "", "Text", Format("x{} y{} w{}", X0, y + 12, RX - X0), r.label))
        if r.desc != "" {
            FDesc()
            b := TextBottom(Ctl(r, "", "Text", Format("x{} y{} w{}", X0, b + 2, RX - X0), r.desc))
        }
        FLabel()
        return b + 10
    case "extra":
        return r.x = "hint" ? BuildHintPreview(r, y) : BuildTipPreview(r, y)
    case "grid":
        return BuildGrid(r, y)
    }
    return BuildSetting(r, r.s, y)
}

; Label + description on the left; returns the y below them.
LabelBlock(r, s, x, y, w := 0) {
    w := w ? w : CX - x - 12
    bottom := TextBottom(Ctl(r, s, "Text", "x" x " y" (y + 3) " w" w, s.label))
    if (d := DescText(s)) != "" {
        FDesc()
        bottom := TextBottom(Ctl(r, s, "Text", "x" x " y" (bottom + 1) " w" w, d))
        FLabel()
    }
    return bottom
}

BuildSetting(r, s, y) {
    ; Indented under its parent -- but only when the parent is in the same section.
    x := X0 + (s.dep != "" && BYKEY.Has(s.dep) && BYKEY[s.dep].sec = s.sec ? 24 : 0)
    switch s.type {
    case "toggle":
        cb := Ctl(r, s, "CheckBox", "x" x " y" y " w" (RX - x - 48) (s.value ? " Checked" : ""), s.label)
        cb.OnEvent("Click", (ct, *) => SetVal(s, ct.Value))
        s.main := cb
        bottom := y + 22
        if (d := DescText(s)) != "" {
            FDesc()
            bottom := TextBottom(Ctl(r, s, "Text", "x" (x + 20) " y" (y + 22) " w" (RX - x - 68), d))
            FLabel()
        }
        AddReset(r, s, y)
        return bottom + 12
    case "slider":
        bottom := LabelBlock(r, s, x, y)
        sc := SliderScale(s)
        sl := Ctl(r, s, "Slider", Format("x{} y{} w130 h28 NoTicks Range{}-{} Line{} Page{}"
            , CX, y, Round(s.min * sc), Round(s.max * sc), Round(s.step * sc), Round(s.step * sc * 5)), Round(s.value * sc))
        sl.OnEvent("Change", (*) => SliderMoved(s, true))
        s.main := sl, SLIDERS[sl.Hwnd] := s
        s.valTxt := Ctl(r, s, "Text", Format("x{} y{} w{}", CX + 136, y + 4, RX - 48 - CX - 136), FmtVal(s, s.value))
        AddReset(r, s, y)
        return Max(bottom, y + 30) + 12
    case "number":
        bottom := LabelBlock(r, s, x, y)
        ed := Ctl(r, s, "Edit", Format("x{} y{} w75 r1 Right Background{}{}", CX, y, THEME.list, s.min >= 0 ? " Number" : ""), s.value)
        Ctl(r, s, "UpDown", Format("Range{}-{} 0x80", s.min, s.max), s.value)
        ed.OnEvent("Change", (ct, *) => (IsInteger(ct.Value) ? SetVal(s, ct.Value) : 0))
        s.main := ed
        s.unitTxt := Ctl(r, s, "Text", Format("x{} y{} w{}", CX + 85, y + 3, RX - 48 - CX - 85), UnitText(s, s.value))
        AddReset(r, s, y)
        return Max(bottom, y + 26) + 12
    case "ddl":
        bottom := LabelBlock(r, s, x, y)
        labels := [], idx := 0
        for i, o in s.opts {
            labels.Push(o[2])
            if "" o[1] = "" s.value
                idx := i
        }
        if !idx && s.value != ""                    ; a value the list doesn't know: keep it, as is
            s.opts.Push([s.value, s.value]), labels.Push(s.value), idx := labels.Length
        dd := Ctl(r, s, "DropDownList", Format("x{} y{} w230 Choose{}", CX, y, idx ? idx : 1), labels)
        dd.OnEvent("Change", (ct, *) => SetVal(s, s.opts[ct.Value][1]))
        s.main := dd
        AddReset(r, s, y)
        return Max(bottom, y + 28) + 12
    case "combo":
        bottom := LabelBlock(r, s, x, y)
        cb := Ctl(r, s, "ComboBox", Format("x{} y{} w230", CX, y), s.opts)
        cb.Text := s.value
        cb.OnEvent("Change", ComboHandler(s))
        s.main := cb
        AddReset(r, s, y)
        return Max(bottom, y + 28) + 12
    case "seg":
        bottom := LabelBlock(r, s, x, y)
        s.radios := []
        for i, o in s.opts {
            rb := Ctl(r, s, "Radio", (i = 1 ? "Group x" CX " y" (y + 3) : "x+14 yp") ("" o[1] = "" s.value ? " Checked" : ""), o[2])
            rb.OnEvent("Click", SegHandler(s, o[1]))
            s.radios.Push(rb)
        }
        ; Too wide for one line before the (i) column?  Stack the choices instead.
        last := s.radios[s.radios.Length]
        last.GetPos(&lx, , &lw)
        rows := 1
        if lx + lw > RX - 44 {
            for i, rb in s.radios
                rb.Move(CX, y + 3 + (i - 1) * 24)
            rows := s.radios.Length
        }
        s.main := s.radios[1]
        AddReset(r, s, y)
        return Max(bottom, y + 2 + rows * 24) + 12
    case "text":
        bottom := LabelBlock(r, s, x, y)
        ed := Ctl(r, s, "Edit", Format("x{} y{} w{} r1 Background{}", CX, y, s.HasProp("w") ? s.w : 150, THEME.list), s.value)
        ed.OnEvent("Change", (ct, *) => SetVal(s, ct.Value))
        s.main := ed
        AddReset(r, s, y)
        return Max(bottom, y + 26) + 12
    case "mtext":
        ; The ini holds one line, with `n for each line break; the box shows real lines.
        bottom := LabelBlock(r, s, x, y, RX - x - 48)
        ed := Ctl(r, s, "Edit", Format("x{} y{} w{} r6 -Wrap +HScroll Background{}", x, bottom + 6, RX - x - 48, THEME.list), MLShow(s.value))
        ed.OnEvent("Change", (ct, *) => SetVal(s, MLStore(ct.Value)))
        s.main := ed
        AddReset(r, s, y)
        return TextBottom(ed) + 14
    case "file":
        bottom := LabelBlock(r, s, x, y)
        ed := Ctl(r, s, "Edit", Format("x{} y{} w158 r1 Background{}", CX, y, THEME.list), s.value)
        ed.OnEvent("Change", (ct, *) => SetVal(s, ct.Value))
        Ctl(r, s, "Button", "x+6 yp-1 w72 h26", "Browse...").OnEvent("Click", (*) => BrowseFile(s))
        s.main := ed
        AddReset(r, s, y)
        return Max(bottom, y + 28) + 10
    case "color":
        bottom := LabelBlock(r, s, x, y)
        blank := s.HasProp("blank")
        ed := Ctl(r, s, "Edit", Format("x{} y{} w80 r1 Limit{} Background{}", CX, y, blank ? 20 : 6, THEME.list), s.value)
        ed.OnEvent("Change", (ct, *) => (ColorOK(s, ct.Value) ? SetVal(s, ct.Value) : 0))
        s.sw := Ctl(r, s, "Text", Format("x+8 yp w28 h24 Border Center 0x200 Background{}", THEME.list), "")
        Ctl(r, s, "Button", "x+8 yp-1 w80 h26", "Pick...").OnEvent("Click", (*) => PickColor(s))
        Swatch(s)
        s.main := ed
        AddReset(r, s, y)
        return Max(bottom, y + 28) + 12
    }
    return y
}

SegHandler(s, v) => (*) => SetVal(s, v)
CellHandler(s) => (ct, *) => SetVal(s, ct.Text)
; While an item is being picked the edit part may not hold it yet, so take it from the list.
ComboHandler(s) => (ct, *) => SetVal(s, Trim(ct.Value ? s.opts[ct.Value] : ct.Text))
MLShow(v) => StrReplace(v, "``n", "`r`n")
MLStore(v) => StrReplace(StrReplace(v, "`r"), "`n", "``n")
SliderScale(s) => s.HasProp("dec") ? 10 ** s.dec : 1
ColorOK(s, v) => v ~= "^[0-9A-Fa-f]{6}$" || (s.HasProp("blank") && (v = "" || v ~= "^[A-Za-z]+$"))

; The swatch beside a color box.  A blank value (Windows' own color) shows a dash.
Swatch(s) {
    v := s.value
    try s.sw.Opt("Background" (v = "" ? THEME.list : v))
    catch
        s.sw.Opt("Background" THEME.list)
    s.sw.Text := v = "" ? "-" : ""
    s.sw.Redraw()
}

; Colors and row heights are fixed when controls are created, so a theme change or the
; [Section] Key switch restarts the window; unsaved changes are offered for saving first.
; (AHK names are case-insensitive: a parameter called showIni would BE the global SHOWINI
; inside this function, so its default would refer to itself.  Hence the "new" prefixes.)
; The choice being changed is saved to its [SettingsTools] key, and the new copy reads it from
; there.  Only the command-line overrides still in force are passed on, so a one-time /dark
; (say) lasts until you change that same choice.
Relaunch(newTheme := "", newShowIni := "") {
    if !AskToSave("The window restarts to apply this.")
        return
    if newTheme != ""
        SaveDashPref("SettingsTools.DashColors", newTheme)
    if newShowIni != ""
        SaveDashPref("SettingsTools.DashShowIniNames", newShowIni ? 1 : 0)
    args := (ARGCOLORS != "" ? " /" ARGCOLORS : "") (ARGLAYOUT != "" ? " /" ARGLAYOUT : "")
        . (ARGINI != "" ? (ARGINI ? " /ini" : " /noini") : "")
    Run('"' A_AhkPath '" "' A_ScriptFullPath '"' args)
    ExitApp()
}

AddReset(r, s, y) {
    if META.Has(s.key) && META[s.key].help != "" {
        P.SetFont("s11 norm c" THEME.dim, "Segoe UI Symbol")
        info := Ctl(r, "", "Text", Format("x{} y{} w18 Center", RX - 42, y + 1), Chr(0x24D8))     ; (i)
        info.OnEvent("Click", (*) => ShowHelp(s))
    }
    P.SetFont("s12 norm c" THEME.dim, "Segoe UI Symbol")
    arrow := Ctl(r, "", "Text", Format("x{} y{} w20 Center", RX - 20, y), Chr(0x21BA))
    FLabel()
    arrow.OnEvent("Click", (*) => ResetVal(s))
    s.reset := arrow
}

; ---------------------------------------------------------------- the line-style grid
; Four tools x (dash, start, end): twelve [Markup] keys in one compact table.  One reset
; arrow for the lot; the Changed view shows the grid if any of its boxes differ.
BuildGrid(r, y) {
    cols := [170, 325, 480], w := 145
    FDesc()
    for i, h in ["Dash pattern", "Start of the line", "End of the line"]
        Ctl(r, "", "Text", Format("x{} y{} w{}", cols[i], y + 2, w), h)
    FLabel()
    yy := y + 22
    loop r.members.Length // 3 {
        base := (A_Index - 1) * 3
        Ctl(r, "", "Text", Format("x{} y{} w{}", X0 + 24, yy + 3, cols[1] - X0 - 30), r.members[base + 1].label)
        loop 3 {
            m := r.members[base + A_Index]
            idx := 0
            for i, n in m.opts
                if n = m.value
                    idx := i
            if !idx                                   ; a name the lists don't know: keep it
                m.opts.Push(m.value), idx := m.opts.Length
            dd := Ctl(r, m, "DropDownList", Format("x{} y{} w{} Choose{}", cols[A_Index], yy, w, idx), m.opts)
            dd.OnEvent("Change", CellHandler(m))
            m.main := dd
        }
        yy += 30
    }
    if SHOWINI {
        FDesc()
        yy := TextBottom(Ctl(r, "", "Text", Format("x{} y{} w{}", X0 + 24, yy + 2, RX - X0 - 72)
            , "[Markup] LineDash, LineCapStart, LineCapEnd, and the same for Arrow, Path and Pen")) + 2
        FLabel()
    }
    P.SetFont("s12 norm c" THEME.dim, "Segoe UI Symbol")
    r.reset := Ctl(r, "", "Text", Format("x{} y{} w20 Center", RX - 20, y), Chr(0x21BA))
    FLabel()
    r.reset.OnEvent("Click", (*) => GridReset(r))
    return yy + 10
}
GridMod(r) {
    for m in r.members
        if IsMod(m)
            return true
    return false
}
GridReset(r) {
    for m in r.members
        ResetVal(m)
}

; ---------------------------------------------------------------- previews
; A preview "box" is five controls that never overlap: four background strips for the padding,
; and the text in the middle.  (Overlapping static controls repaint unreliably.)
BuildPreviewBox(r, y, caption, innerOpts := "") {
    FDesc()
    Ctl(r, "", "Text", Format("x{} y{} w{}", X0 + 24, y, RX - X0 - 72), caption)
    FLabel()
    pv := {r: r, x: X0 + 24, y: 20, maxW: RX - X0 - 78}
    for k in ["top", "left", "right", "bottom"]
        pv.%k% := Ctl(r, "", "Text", Format("x{} y{} w1 h1", pv.x, y + 20), "")
    pv.inner := Ctl(r, "", "Text", Format("x{} y{} w1 h1 +0x80 {}", pv.x, y + 20, innerOpts), "")     ; SS_NOPREFIX
    return pv
}
BuildHintPreview(r, y) {
    global HintPrev
    HintPrev := BuildPreviewBox(r, y, "The hint, roughly as it will look (on screen it is see-through, with rounded corners):", "Center")
    HintPrev.maxH := 190
    return y + 20 + HintPrev.maxH + 14
}
BuildTipPreview(r, y) {
    global TipPrev
    TipPrev := BuildPreviewBox(r, y, "A tooltip with these settings:")
    TipPrev.maxH := 100
    return y + 20 + TipPrev.maxH + 14
}
; Sizes and colors the box: text area w x h, padding L T R B.
LayoutBox(pv, w, h, L, T, R, B, back) {
    outW := L + w + R
    SetRel(pv.r, pv.top, pv.x, pv.y, outW, T)
    SetRel(pv.r, pv.left, pv.x, pv.y + T, L, h)
    SetRel(pv.r, pv.inner, pv.x + L, pv.y + T, w, h)
    SetRel(pv.r, pv.right, pv.x + L + w, pv.y + T, R, h)
    SetRel(pv.r, pv.bottom, pv.x, pv.y + T + h, outW, B)
    for ct in [pv.top, pv.left, pv.right, pv.bottom, pv.inner] {
        try ct.Opt("Background" back)
        catch
            ct.Opt("Background" THEME.list)
        ct.Redraw()
    }
}
; Move a control of row r to (relx, rely) inside the row, keeping r.pos in step so Reflow()
; puts it back in the same place.
SetRel(r, ct, relx, rely, w, h) {
    for i, c in r.ctrls
        if c = ct {
            if r.pos.Length >= i
                r.pos[i] := [relx, rely]
            break
        }
    if r.vis
        ct.Move(relx, r.y + rely - SCROLLY / DPI, w, h)
    else
        ct.Move(, , w, h)
}
; Width and height of text in a control's current font, in the Gui's (DPI-scaled) units.
MeasureText(ct, text) {
    hdc := DllCall("GetDC", "Ptr", ct.Hwnd, "Ptr")
    hf := DllCall("user32\SendMessageW", "Ptr", ct.Hwnd, "UInt", 0x31, "Ptr", 0, "Ptr", 0, "Ptr")   ; WM_GETFONT
    old := DllCall("SelectObject", "Ptr", hdc, "Ptr", hf, "Ptr")
    rc := Buffer(16, 0)
    NumPut("Int", 4000, rc, 8)
    DllCall("DrawTextW", "Ptr", hdc, "Str", text = "" ? " " : text, "Int", -1, "Ptr", rc, "UInt", 0xC00)  ; DT_CALCRECT | DT_NOPREFIX
    DllCall("SelectObject", "Ptr", hdc, "Ptr", old)
    DllCall("ReleaseDC", "Ptr", ct.Hwnd, "Ptr", hdc)
    return [Ceil(NumGet(rc, 8, "Int") / DPI) + 2, Ceil(NumGet(rc, 12, "Int") / DPI)]
}
UpdateHintPreview() {
    if !IsObject(HintPrev)
        return
    pv := HintPrev
    wd := FileExist(A_ScriptDir "\SnipWinDetect.ahk") && HV("SnipWinDetect.WinDetectEnabled")
    if HV("FreezeHint.ShowFreezeHint") {
        txt := StrReplace(HV(wd ? "FreezeHint.FreezeHintTextWinDetect" : "FreezeHint.FreezeHintText"), "``n", "`n")
        fc := HV("FreezeHint.FreezeHintTextColor"), back := HV("FreezeHint.FreezeHintBackColor")
        size := Max(6, Min(40, Round(HV("FreezeHint.FreezeHintFontSize") + 0)))
        try pv.inner.SetFont("norm s" size " c" fc, HV("FreezeHint.FreezeHintFontName"))
    } else {
        txt := "(The hint is turned off.)", back := THEME.list
        pv.inner.SetFont("norm s10 c" THEME.dim, "Segoe UI")
    }
    pv.inner.Text := txt
    sz := MeasureText(pv.inner, txt)
    w := Min(sz[1], pv.maxW - 40), h := Min(sz[2], pv.maxH - 24)
    LayoutBox(pv, w, h, 20, 12, 20, 12, back)
}
UpdateTipPreview() {
    if !IsObject(TipPrev)
        return
    pv := TipPrev
    txt := "Copied 4 lines of text to the clipboard."
    if HV("Tooltips.EnhanceToolTips") && FileExist(A_ScriptDir "\ToolTipOptions.ahk") {
        fc := HV("Tooltips.TipTextColor"), back := HV("Tooltips.TipBackColor")
        if fc = "" && back = ""
            fc := "000000", back := "FFFFFF"
        fc := fc = "" ? "000000" : fc, back := back = "" ? "FFFFFF" : back
        style := ""
        for word in StrSplit(HV("Tooltips.TipFontStyle"), " ")
            if word ~= "i)^(bold|italic|underline|strike|norm|w\d+|q\d)$"
                style .= " " word
        size := Max(6, Min(40, Round(HV("Tooltips.TipFontSize") + 0)))
        try pv.inner.SetFont("norm s" size " c" fc style, HV("Tooltips.TipFontName") = "" ? "Segoe UI" : HV("Tooltips.TipFontName"))
        m := []
        for k in ["L", "T", "R", "B"]
            m.Push(Max(0, Min(50, Round(HV("Tooltips.TipMargin" k) + 0))))
        if m[1] + m[2] + m[3] + m[4] = 0
            m := [4, 2, 4, 2]
        if (title := HV("Tooltips.TipTitle")) != ""
            txt := title "`n" txt
    } else {
        pv.inner.SetFont("norm s9 c000000", "Segoe UI")
        back := "FFFFFF", m := [4, 2, 4, 2]
    }
    pv.inner.Text := txt
    sz := MeasureText(pv.inner, txt)
    w := Min(sz[1], pv.maxW - m[1] - m[3]), h := Min(sz[2], pv.maxH - m[2] - m[4])
    LayoutBox(pv, w, h, m[1], m[2], m[3], m[4], back)
}

; ============================================================================
; Views: which rows show, and where
; ============================================================================
RowMatches(r) {
    switch VIEW {
    case "all": return true
    case "ess": return r.kind = "set" && r.s.ess
    case "search": return !!InStr(r.hay, QUERY)
    case "changed": return r.kind = "grid" ? GridMod(r) : IsMod(r.s)
    }
    return r.sec = VIEW
}

Reflow() {
    global VIRTH, SHOWN
    multi := !SECMAP.Has(VIEW)                       ; more than one section can show
    grpAny := Map(), secAny := Map(), SHOWN := 0
    for r in ROWS {
        r.show := (r.kind = "set" || r.kind = "grid") && RowMatches(r)
        if r.show
            grpAny[r.sec "|" r.grp] := 1, secAny[r.sec] := 1, SHOWN += (r.kind = "grid" ? r.members.Length : 1)
    }
    for r in ROWS
        switch r.kind {
        case "grp", "extra": r.show := VIEW != "ess" && grpAny.Has(r.sec "|" r.grp)
        case "sec": r.show := multi && secAny.Has(r.sec)
        }
    ScrollTo(0)
    DllCall("user32\SendMessageW", "Ptr", P.Hwnd, "UInt", 0x000B, "Ptr", 0, "Ptr", 0)   ; WM_SETREDRAW off while rows move
    y := 2
    for r in ROWS {
        if r.show {
            for i, ct in r.ctrls
                ct.Move(r.pos[i][1], y + r.pos[i][2])
            if !r.vis
                for ct in r.ctrls
                    ct.Visible := true
            r.vis := true, r.y := y, y += r.h
            if r.kind = "set" && r.s.HasProp("reset")
                r.s.reset.Visible := IsMod(r.s)
            else if r.kind = "grid"
                r.reset.Visible := GridMod(r)
        } else if r.vis {
            for ct in r.ctrls
                ct.Visible := false
            r.vis := false
        }
    }
    VIRTH := y + 14
    DllCall("user32\SendMessageW", "Ptr", P.Hwnd, "UInt", 0x000B, "Ptr", 1, "Ptr", 0)
    DllCall("RedrawWindow", "Ptr", P.Hwnd, "Ptr", 0, "Ptr", 0, "UInt", 0x485)   ; invalidate + erase + children + frame
    SetScroll()
    ApplyDeps()
}

ShowView(id, q := "") {
    global VIEW, QUERY
    VIEW := id, QUERY := q
    Reflow()
    n := SHOWN " setting" (SHOWN = 1 ? "" : "s")
    switch id {
    case "ess":
        TitleTxt.Text := "Essentials"
        DescTxt.Text := "The handful most people change.  Each one also sits in its own section; the list on the left and the search box reach everything else."
    case "all":
        TitleTxt.Text := "All settings"
        DescTxt.Text := "Every section in one list.  The names on the left jump to a section."
    case "changed":
        TitleTxt.Text := "Changed from default"
        DescTxt.Text := SHOWN ? n " differ" (SHOWN = 1 ? "s" : "") " from the shipped defaults (the Settings Manager's metadata).  The arrow at the right of a row puts the default back." : "Everything is at its default."
    case "search":
        TitleTxt.Text := "Search: " q
        DescTxt.Text := SHOWN ? n " matched, in names, descriptions and ini key names." : "Nothing matches."
    default:
        TitleTxt.Text := SECMAP[id].title, DescTxt.Text := SECMAP[id].desc
    }
}

OnNav(*) {
    SearchEd.Value := ""
    GoNav()
}
GoNav() {
    i := NavLB.Value ? NavLB.Value : 1
    if i = 1
        ShowView("ess")
    else if i = SECS.Length + 2
        ShowView("changed")
    else if MODE = "list" {
        if VIEW != "all"
            ShowView("all")
        ScrollTo(Round(SECS[i - 1].row.y * DPI))
    } else
        ShowView(SECS[i - 1].id)
}
SetMode(m) {
    global MODE := m
    SaveDashPref("SettingsTools.DashLayout", m)
    SearchEd.Value := ""
    GoNav()
}
; Once one of the dashboard's own keys is saved, a command-line override of it no longer applies.
DropOverride(key) {
    global ARGLAYOUT, ARGCOLORS, ARGINI
    switch key {
    case "SettingsTools.DashLayout": ARGLAYOUT := ""
    case "SettingsTools.DashColors": ARGCOLORS := ""
    case "SettingsTools.DashShowIniNames": ARGINI := ""
    }
}
; A choice made on the left of the window is saved at once (not on Apply), and its row on the
; "Settings windows" page is updated to match, so it never shows as an unsaved change.
SaveDashPref(key, v) {
    global IniTime
    if TEST
        return
    parts := StrSplit(key, ".")
    try IniWrite(v, IniPath, parts[1], parts[2])
    catch
        return
    IniTime := FileGetTime(IniPath, "M")          ; our own write is not "another program"
    INI[key] := v
    DropOverride(key)
    if BYKEY.Has(key) {
        s := BYKEY[key]
        unsaved := Changed(s)                     ; an edit still pending on that row is kept
        if !unsaved {
            s.value := s.orig := v
            RefreshCtl(s)
            if s.HasProp("reset") && s.r.vis
                s.reset.Visible := IsMod(s)
        } else
            s.orig := v
        UpdateStatus()
    }
}
DoSearch() {
    q := Trim(SearchEd.Value)
    if q = ""
        GoNav()
    else
        ShowView("search", q)
}

; ---------------------------------------------------------------- scrolling (pixels)
ClientH() {
    rc := Buffer(16, 0)
    DllCall("GetClientRect", "Ptr", P.Hwnd, "Ptr", rc)
    return NumGet(rc, 12, "Int")
}
SetScroll() {
    si := Buffer(28, 0)                               ; SCROLLINFO: range + page + pos
    NumPut("UInt", 28, "UInt", 0x7, "Int", 0, "Int", Max(Round(VIRTH * DPI) - 1, 0), "UInt", ClientH(), "Int", SCROLLY, si)
    DllCall("SetScrollInfo", "Ptr", P.Hwnd, "Int", 1, "Ptr", si, "Int", 1)
}
ScrollTo(y) {
    global SCROLLY
    y := Max(0, Min(y, Round(VIRTH * DPI) - ClientH()))
    if y != SCROLLY {
        DllCall("ScrollWindow", "Ptr", P.Hwnd, "Int", 0, "Int", SCROLLY - y, "Ptr", 0, "Ptr", 0)
        SCROLLY := y
    }
    SetScroll()
}
; In the long list, the section under the top edge is the one highlighted on the left.
SyncNav() {
    if VIEW != "all"
        return
    idx := 2
    for i, o in SECS
        if Round(o.row.y * DPI) <= SCROLLY + 60
            idx := i + 1
    if NavLB.Value != idx
        NavLB.Choose(idx)
}
OnVScroll(wParam, lParam, msg, hwnd) {
    if hwnd != P.Hwnd
        return
    page := ClientH()
    switch wParam & 0xFFFF {
    case 0: ScrollTo(SCROLLY - 40)
    case 1: ScrollTo(SCROLLY + 40)
    case 2: ScrollTo(SCROLLY - page + 40)
    case 3: ScrollTo(SCROLLY + page - 40)
    case 4, 5:
        si := Buffer(28, 0)
        NumPut("UInt", 28, "UInt", 0x10, si)          ; SIF_TRACKPOS
        DllCall("GetScrollInfo", "Ptr", P.Hwnd, "Int", 1, "Ptr", si)
        ScrollTo(NumGet(si, 24, "Int"))
    case 6: ScrollTo(0)
    case 7: ScrollTo(Round(VIRTH * DPI))
    }
    SyncNav()
    return 0
}
S16(v) => v > 0x7FFF ? v - 0x10000 : v
OnWheel(wParam, lParam, msg, hwnd) {
    mx := S16(lParam & 0xFFFF), my := S16((lParam >> 16) & 0xFFFF)
    rc := Buffer(16, 0)
    DllCall("GetWindowRect", "Ptr", P.Hwnd, "Ptr", rc)
    if mx < NumGet(rc, 0, "Int") || mx >= NumGet(rc, 8, "Int") || my < NumGet(rc, 4, "Int") || my >= NumGet(rc, 12, "Int")
        return
    try {
        if WinGetClass(hwnd) = "ComboBox" && SendMessage(0x0157, 0, 0, hwnd)     ; an open drop-down keeps the wheel
            return
    }
    ScrollTo(SCROLLY - Round(S16((wParam >> 16) & 0xFFFF) / 120 * 90))
    SyncNav()
    return 0
}

; ============================================================================
; Values
; ============================================================================
SetVal(s, v) {
    s.value := v
    switch s.type {
    case "color": Swatch(s)
    case "number": s.unitTxt.Text := UnitText(s, v)
    }
    if s.HasProp("reset") && s.r.vis
        s.reset.Visible := IsMod(s)
    if s.HasProp("gridRow") && s.gridRow.vis
        s.gridRow.reset.Visible := GridMod(s.gridRow)
    if InStr(s.key, "FreezeHint.") = 1 || s.key = "SnipWinDetect.WinDetectEnabled"
        UpdateHintPreview()
    if InStr(s.key, "Tooltips.") = 1
        UpdateTipPreview()
    ApplyDeps()
    UpdateStatus()
}

ResetVal(s) {
    s.value := s.def
    RefreshCtl(s)
    SetVal(s, s.def)
}

; Push s.value back into its controls (reset / cancel).
RefreshCtl(s) {
    switch s.type {
    case "toggle": s.main.Value := !!s.value
    case "slider": s.main.Value := Round(s.value * SliderScale(s)), s.valTxt.Text := FmtVal(s, s.value)
    case "number", "text", "file", "color": s.main.Value := s.value
    case "mtext": s.main.Value := MLShow(s.value)
    case "combo": s.main.Text := s.value
    case "ddl":
        for i, o in s.opts
            if "" o[1] = "" s.value
                s.main.Choose(i)
    case "cell":
        for i, n in s.opts
            if n = s.value
                s.main.Choose(i)
    case "seg":
        for i, o in s.opts
            s.radios[i].Value := ("" o[1] = "" s.value)
    }
}

; Different from the default / from what was read.  Numbers compare as numbers ("0.60" = "0.6"),
; colors and list names without regard to case ("b58500" = "B58500").
IsMod(s) => Differs(s, s.def)
Changed(s) => Differs(s, s.orig)
Differs(s, ref) {
    a := Trim("" s.value), b := Trim("" ref)
    if a == b
        return false
    if IsNumber(a) && IsNumber(b)
        return a + 0 != b + 0
    if s.type = "color" || s.type = "cell" || s.type = "ddl" || s.type = "seg"
        return a != b
    return true
}

FmtVal(s, v) {
    if s.HasProp("fmt") && s.fmt = "sec"
        return Format("{:.2f} seconds", v / 1000)
    if s.HasProp("fmt") && s.fmt = "alpha"
        return v "   (" Round(v / 2.55) "%)"
    t := s.HasProp("dec") ? Format("{:." s.dec "f}", v) : v
    if s.unit = ""
        return t
    sep := SubStr(s.unit, 1, 1) = ":" || !(s.unit ~= "^[°%x]") ? " " : ""      ; "3.5x", "15°", "180%", but "3 : 1", "12 px"
    return t . sep . s.unit
}
UnitText(s, v) => s.unit . ((s.HasProp("ms") && IsNumber(v) && v >= 1000) ? "   (" Round(v / 1000, 1) " seconds)" : "")

SliderMoved(s, final := false) {
    sc := SliderScale(s), lo := Round(s.min * sc), st := Max(1, Round(s.step * sc))
    vi := lo + Round((s.main.Value - lo) / st) * st
    vi := Max(lo, Min(Round(s.max * sc), vi))
    if final
        s.main.Value := vi
    v := sc = 1 ? vi : Format("{:." s.dec "f}", vi / sc)
    s.valTxt.Text := FmtVal(s, v)
    if Differs({type: "slider", value: v}, s.value)
        SetVal(s, v)
}
OnHScroll(wParam, lParam, msg, hwnd) {
    if SLIDERS.Has(lParam)
        SliderMoved(SLIDERS[lParam])
}

ApplyDeps() {
    for s in ALL
        if s.dep != "" {
            on := !!BYKEY[s.dep].value
            if on && BYKEY[s.dep].dep != ""          ; a grandparent that is off greys it too
                on := !!BYKEY[BYKEY[s.dep].dep].value
            for ct in s.ctrls
                ct.Enabled := on
        }
}

HV(key) => BYKEY[key].value

BrowseFile(s) {
    cur := ResolvePath(s.value)
    if s.HasProp("folder") {
        f := DirSelect("*" (DirExist(cur) ? cur : SNIPDIR), 3, "Choose a folder for: " s.label)
    } else {
        SplitPath(cur, , &dir)
        f := FileSelect(3, DirExist(dir) ? dir "\" : SNIPDIR "\", "Choose a file for: " s.label, s.HasProp("filter") ? s.filter : "Programs (*.exe)")
    }
    if f = ""
        return
    if s.HasProp("nameonly")
        SplitPath(f, &f)
    else if InStr(f, SNIPDIR "\") = 1                     ; inside the ScreenSnip folder: store it relative,
        f := SubStr(f, StrLen(SNIPDIR) + 2)          ; so the folder can still be moved
    s.main.Value := f
    SetVal(s, f)
}
PickColor(s) {
    static cust := Buffer(64, 0)
    cc := Buffer(A_PtrSize * 9, 0)
    NumPut("UInt", cc.Size, cc, 0)
    NumPut("Ptr", G.Hwnd, cc, A_PtrSize)
    rgb := s.value ~= "^[0-9A-Fa-f]{6}$" ? Integer("0x" s.value) : 0
    NumPut("UInt", ((rgb & 0xFF) << 16) | (rgb & 0xFF00) | ((rgb >> 16) & 0xFF), cc, 3 * A_PtrSize)
    NumPut("Ptr", cust.Ptr, cc, 4 * A_PtrSize)
    NumPut("UInt", 0x3, cc, 5 * A_PtrSize)                    ; CC_RGBINIT | CC_FULLOPEN
    if !DllCall("comdlg32\ChooseColorW", "Ptr", cc)
        return
    bgr := NumGet(cc, 3 * A_PtrSize, "UInt")
    v := Format("{:02X}{:02X}{:02X}", bgr & 0xFF, (bgr >> 8) & 0xFF, (bgr >> 16) & 0xFF)
    s.main.Value := v
    SetVal(s, v)
}

; ============================================================================
; Footer
; ============================================================================
ChangedList() {
    out := []
    for s in ALL
        if Changed(s)
            out.Push(s)
    return out
}
UpdateStatus() {
    n := ChangedList().Length
    StatusTxt.Text := n ? n " unsaved change" (n = 1 ? "" : "s") : "No unsaved changes"
}
ApplyAll(close) {
    global IniTime, BackedUp
    ch := ChangedList()
    if TEST || !ch.Length {
        if !ch.Length && !close
            MsgBox("No changes to save.", "Settings Dashboard", "Iconi Owner" G.Hwnd)
        if close
            ExitApp()
        return true
    }
    ; Something else (the Settings Manager, the Markup Pallet's 'Save as default', an editor)
    ; saved the ini since we read it.  Only the keys changed here get written, so its other
    ; edits survive -- but say so.
    if FileExist(IniPath) && IniTime != "" && FileGetTime(IniPath, "M") != IniTime
        && MsgBox("snipSettings.ini was changed by another program after the Settings Dashboard opened."
            . "`n`nSave anyway?  Only the settings you changed here are written; everything else in the file stays as it is now."
            , "Settings Dashboard", "YesNo Icon! Owner" G.Hwnd) != "Yes"
        return false
    if !BackedUp && FileExist(IniPath) {
        try {
            DirCreate(DataDir "\Backups")
            FileCopy(IniPath, DataDir "\Backups\snipSettings_" FormatTime(, "yyyyMMdd_HHmmss") ".ini", 1)
            BackedUp := true
        }
    }
    failed := "", needRestart := false, needRelaunch := false
    for s in ch {
        parts := StrSplit(s.key, ".")
        try {
            IniWrite(s.value, IniPath, parts[1], parts[2])     ; written as is: ScreenSnip reads values raw
            s.orig := s.value
            needRestart := needRestart || !s.HasProp("norestart")
            needRelaunch := needRelaunch || s.HasProp("relaunch")
            DropOverride(s.key)
        } catch as e
            failed .= "`n[" parts[1] "] " parts[2] ":  " e.Message
    }
    IniTime := FileExist(IniPath) ? FileGetTime(IniPath, "M") : ""
    UpdateStatus()
    if failed != ""
        MsgBox("These settings could not be saved:" failed, "Settings Dashboard", "Iconx Owner" G.Hwnd)
    if needRestart
        OfferRestart()
    else
        StatusTxt.Text := "Saved."
    ; The theme is applied when the window is built: reopen it to show the new colors.
    if needRelaunch && failed = "" && !close
        && MsgBox("Reopen the Settings Dashboard now, to show the new color theme?", "Settings Dashboard", "YesNo Iconi Owner" G.Hwnd) = "Yes"
        Relaunch()
    if close && failed = ""
        ExitApp()
    return failed = ""
}

; ScreenSnip reads its settings once, at startup, so offer a restart -- only when it is running
; (otherwise it reads them next time).  A restart closes every open snip, so say how many.
OfferRestart() {
    paths := SnipPaths()
    prev := DetectHiddenWindows(true)
    running := AppWindows(paths)
    snips := 0
    if running.Length {
        try {
            pid := WinGetPID(running[1])
            for hwnd in WinGetList("ahk_class AutoHotkeyGUI ahk_pid " pid)
                snips += WinGetTitle(hwnd) == "Snip"
        }
    }
    DetectHiddenWindows(prev)
    if !running.Length {
        StatusTxt.Text := "Saved.  ScreenSnip will use them when it next starts."
        return
    }
    msg := "Saved.  ScreenSnip reads its settings only when it starts.`n`nRestart ScreenSnip now?"
    if snips
        msg .= "`n`nThe " snips " open snip" (snips = 1 ? "" : "s") " (and any markup on " (snips = 1 ? "it" : "them") ") will be closed."
    if MsgBox(msg, "Settings Dashboard", "YesNo Iconi Owner" G.Hwnd) != "Yes"
        return
    switch RestartScreenSnip(paths) {
    case "stuck":
        MsgBox("ScreenSnip didn't close, so it wasn't restarted.  If it runs as administrator, this dashboard can't close it:"
            . " use Reload Script in its tray menu instead.", "Settings Dashboard", "Icon! Owner" G.Hwnd)
    case "restarted":
        StatusTxt.Text := "Saved, and ScreenSnip restarted."
    }
}

; The full paths a running ScreenSnip can show in its main window's title: ScreenSnip.ahk (run
; by ScreenSnip.exe or by AutoHotkey) and the .exe itself.
SnipPaths() {
    out := []
    buf := Buffer(2 * 32768)
    for p in [SNIPDIR "\ScreenSnip.ahk", SNIPDIR "\ScreenSnip.exe"] {
        if DllCall("GetLongPathName", "Str", p, "Ptr", buf, "UInt", 32768, "UInt")
            p := StrGet(buf)
        out.Push(p)
    }
    return out
}
; From the Settings Manager's RestartApp(): close every copy of ScreenSnip by path first, whatever
; AutoHotkey version runs it (#SingleInstance Force only replaces a copy started by the same
; version), and never start one while a copy is still running.
RestartScreenSnip(paths) {
    prev := DetectHiddenWindows(true)
    running := AppWindows(paths)
    for hwnd in running
        try WinClose(hwnd)            ; WM_CLOSE on the main window = ExitApp
    for hwnd in running
        try WinWaitClose(hwnd, , 3)
    stuck := AppWindows(paths).Length
    DetectHiddenWindows(prev)
    if stuck
        return "stuck"
    if FileExist(SNIPDIR "\ScreenSnip.exe")
        Run('"' SNIPDIR '\ScreenSnip.exe"', SNIPDIR)
    else
        Run('"' A_AhkPath '" "' SNIPDIR '\ScreenSnip.ahk"', SNIPDIR)
    return "restarted"
}
; Main windows of running copies: titled "<script path> - AutoHotkey vX.Y.Z".
AppWindows(paths) {
    found := []
    for hwnd in WinGetList("ahk_class AutoHotkey") {
        try title := WinGetTitle(hwnd)
        catch
            continue
        for p in paths
            if InStr(title, p) = 1 && (title = p || InStr(title, p " - AutoHotkey") = 1) {
                found.Push(hwnd)
                break
            }
    }
    return found
}

; Unsaved changes: Yes saves, No drops them, Cancel stays.  Returns false for Cancel.
AskToSave(why := "") {
    if TEST || !(n := ChangedList().Length)
        return true
    r := MsgBox((why != "" ? why "`n`n" : "") "Save your " n " unsaved change" (n = 1 ? "" : "s") " first?"
        , "Settings Dashboard", "YesNoCancel Icon? Owner" G.Hwnd)
    if r = "Cancel"
        return false
    return r = "No" || ApplyAll(false)
}
CloseDashboard() {
    if AskToSave()
        ExitApp()
    return true                                     ; true = keep the window open
}

CancelAll() {
    for s in ChangedList() {
        s.value := s.orig
        RefreshCtl(s)
        SetVal(s, s.orig)
    }
}

; ============================================================================
; /test -- build-only self check (the window is never shown)
; ============================================================================
RunSelfTest() {
    global MODE
    out := Format("{} rows, {} settings ({} in the line-style grid)`n", ROWS.Length, ALL.Length, ALL.Length - CountKind("set"))
    views := ["ess"]
    for o in SECS
        views.Push(o.id)
    views.Push("all"), views.Push("changed")
    for v in views {
        ShowView(v)
        out .= Format("{:-8} {:3} settings   height {:5}`n", v, SHOWN, VIRTH)
    }
    ; geometry: nothing past the right edge, no two controls of a row on top of each other,
    ; no checkbox narrower than its caption
    ShowView("all")
    problems := 0
    for r in ROWS {
        name := r.kind = "set" ? r.s.key : r.kind " " (r.HasProp("label") ? SubStr(r.label, 1, 30) : r.HasProp("x") ? r.x : "")
        rects := []
        for ct in r.ctrls {
            ct.GetPos(&bx, &by, &bw, &bh)
            by += SCROLLY / DPI
            if bx + bw > PW - 17
                out .= "WIDE     " name "  " ct.Type " ends at " (bx + bw) "`n", problems += 1
            if by + bh > r.y + r.h + 1
                out .= "TALL     " name "  " ct.Type " ends " Round(by + bh - r.y - r.h) " below its row`n", problems += 1
            if ct.Type != "UpDown" && bw > 0 && bh > 0
                rects.Push([bx, by, bw, bh, ct.Type])
            if ct.Type = "CheckBox" && ct.Text != "" {
                probe := P.Add("Text", "Hidden", ct.Text)
                probe.GetPos(, , &tw)
                if tw + 22 > bw
                    out .= "CLIPPED  " name "  '" ct.Text "' needs " (tw + 22) ", has " bw "`n", problems += 1
            }
        }
        for i, a in rects
            for j, b in rects
                if j > i && a[1] < b[1] + b[3] && b[1] < a[1] + a[3] && a[2] < b[2] + b[4] && b[2] < a[2] + a[4]
                    out .= "OVERLAP  " name "  " a[5] " / " b[5] "`n", problems += 1
    }
    rc := Buffer(16)
    DllCall("GetWindowRect", "Ptr", P.Hwnd, "Ptr", rc)
    DllCall("MapWindowPoints", "Ptr", 0, "Ptr", G.Hwnd, "Ptr", rc, "UInt", 2)
    pr := NumGet(rc, 8, "Int"), pb := NumGet(rc, 12, "Int")
    out .= Format("panel outer edge: right {} of {}, bottom {} of {}`n", pr, Round(WINW * DPI), pb, Round(WINH * DPI))
    if pr > Round(WINW * DPI) || pb > Round(WINH * DPI)
        out .= "OUTSIDE  the scrolling panel hangs past the main window`n", problems += 1
    out .= "geometry problems: " problems "`n"
    NavLB.GetPos(, &ny, , &nh)
    out .= "nav list bottom: " (ny + nh) "`n"

    ; exercise each control type's change path
    SetVal(BYKEY["FreezeCapture.FreezeDoublePress"], 0)
    out .= "dep greys child: " (!BYKEY["FreezeCapture.FreezeDoublePressTime"].main.Enabled ? "ok" : "FAIL") "`n"
    SetVal(BYKEY["SnipWindow.ShowSnipBorder"], 0)
    out .= "grandparent greys: " (!BYKEY["SnipWindow.Bevel3DStrength"].main.Enabled ? "ok" : "FAIL") "`n"
    s := BYKEY["SnipWindow.Bevel3DStrength"], s.main.Value := 73, SliderMoved(s, true)
    out .= "float slider: " s.value "  shows '" s.valTxt.Text "'`n"
    ResetVal(s)
    out .= "float reset: " s.value "  modified: " IsMod(s) "`n"
    s := BYKEY["Capture.SelectionColor"]
    out .= "color case-insensitive vs default (" s.value " / " s.def "): modified " IsMod(s) "`n"
    s := BYKEY["Tooltips.TipBackColor"], s.main.Value := "", SetVal(s, "")
    out .= "blank color: '" s.value "'  swatch '" s.sw.Text "'`n"
    s := BYKEY["FreezeHint.FreezeHintText"], s.main.Value := "Line one`r`nLine two", SetVal(s, MLStore(s.main.Value))
    out .= "multi-line stored as: " s.value "`n"
    s := BYKEY["SnipAI.AiSendTimeout"], s.main.Value := 90000, SetVal(s, "90000")
    out .= "ms readout: " s.unitTxt.Text "`n"
    m := BYKEY["Markup.ArrowCapEnd"], m.main.Choose(3), SetVal(m, m.main.Text)
    out .= "grid cell: ArrowCapEnd = " m.value "   grid modified: " GridMod(m.gridRow) "`n"
    HintPrev.inner.GetPos(, , &hw, &hh), TipPrev.inner.GetPos(, , &tw2, &th2)
    out .= Format("hint preview text area {}x{}, tooltip {}x{}`n", hw, hh, tw2, th2)
    ShowView("search", "sound"), out .= "search 'sound': " SHOWN "`n"
    ShowView("search", "Bevel3DInactiveDarknessFactor"), out .= "search 'Bevel3DInactiveDarknessFactor': " SHOWN "`n"
    ShowView("search", "arrowhead"), out .= "search 'arrowhead': " SHOWN "`n"
    ShowView("changed"), out .= "changed view: " SHOWN "`n"
    MODE := "list", NavLB.Choose(5), GoNav()
    out .= Format("list mode, jump to section 4: view {}  scroll {}  (section at {})`n", VIEW, SCROLLY, Round(SECS[4].row.y * DPI))
    ScrollTo(999999), SyncNav()
    out .= "scrolled to the end: nav shows item " NavLB.Value " of " (SECS.Length + 2) "`n"
    out .= "status: " StatusTxt.Text "`n"
    CancelAll()
    out .= "after cancel: " StatusTxt.Text "`n"
    out .= CoverageReport()
    TestOut(out)
}
; Which ini keys the dashboard places, which fell through to "More settings", which keys it
; places that the json doesn't describe, and which placed keys the ini doesn't have yet.
CoverageReport() {
    out := "`n---- ini coverage ----`n", skipped := 0
    for k in INIORDER
        skipped += IsSkipped(k)
    placed := 0, absent := "", nojson := "", nodef := ""
    for s in ALL {
        placed += 1
        if !INI.Has(s.key)
            absent .= "   " s.key "  (default " s.def ")`n"
        if !META.Has(s.key)
            nojson .= "   " s.key "`n"
        else if META[s.key].def = ""
            nodef .= "   " s.key "  (using " s.def ")`n"
    }
    out .= Format("ini keys {}  |  placed by the dashboard {} (incl. {} in More settings)  |  user arrowheads/dashes, not shown {}`n", INIORDER.Length, placed, MOREKEYS.Length, skipped)
    for k in MOREKEYS
        out .= "MORE     " k "`n"
    if absent != ""
        out .= "Placed here but not in snipSettings.ini (written only if you change them):`n" absent
    if nojson != ""
        out .= "Not described in snipSettingsMetadata.json (no (i) button):`n" nojson
    if nodef != ""
        out .= "No default in the json (the dashboard's fallback is used):`n" nodef
    return out
}
; A renamed AutoHotkey.exe has no console, so the report goes to a file, which is then opened.
TestOut(text) {
    try FileDelete(TestFile)
    FileAppend("ScreenSnip SettingsDashboard self-test  v" VERSION "  " FormatTime(, "yyyy-MM-dd HH:mm") "`n`n" text, TestFile, "UTF-8")
    Run('notepad.exe "' TestFile '"')
}
CountKind(kind) {
    n := 0
    for r in ROWS
        n += r.kind = kind
    return n
}
