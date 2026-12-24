#Requires AutoHotkey v2.0
; ==============================================================================
; SnipHistory.ahk — remember snips across restarts, and find them again
; Optional add-on module for ScreenSnip.ahk.  Part of the ScreenSnip project.
; Version date: 12-24-2026
; ==============================================================================
;
; WHAT IT DOES
; Every snip is saved to disk as you work on it, markup included.  Close it,
; restart the PC, and it can be reopened as a LIVE snip: the arrows still move,
; the labels still edit, and the crop still pans into its margin.
;
;   Snip History…            a window of thumbnails (tray, snip menu, hotkey)
;   Reopen Last Closed Snip  the "oops" command; press again for the one before
;   Keep This Snip in History   per snip; unticking also deletes what was saved
;   Flatten in History          per snip; save the finished picture only
;
; WHAT IS NOT KEPT
; The undo stack.  Each snip comes back as it last looked, with a fresh undo
; history, so a Cut Out becomes permanent once the snip has been closed.
;
; PRIVACY — worth knowing before turning this on
; Blur and the Eraser are drawn OVER the frozen master and never change it.  An
; editable history entry therefore holds the original pixels under them, plus the
; CaptureAdjustMargin of screen around the selection.  FlattenMode (or the
; per-snip menu item) saves just the finished picture instead: no margin, nothing
; under a blur, and no editable objects either.
; Deleting an entry is an ordinary file delete, not a secure erase.
;
; FILES — Data\History\<id>\, where id is the capture time, yyyyMMdd_HHmmss_mmm
;   snip.json     crop, rotation, border, markup objects … everything but pixels
;   px*.png       the frozen master (or the finished picture, when flattened)
;   img<n>.png    pasted images, numbered by their slot in the markup image pool
;   thumb.png     what the browser shows
;   info.json     the few facts the browser needs, so opening it never has to
;                 read the big file
; ADD  Data\History\  TO .gitignore.
;
; WHEN IT SAVES
; There is no "changed" flag to maintain and so no edit that can forget to set
; it.  A timer turns each open snip's state into text every couple of seconds and
; writes only if that text differs from the last one written.  The master PNG is
; written once, and again only after a Cut Out (snip.MasterRev).  Closing a snip,
; Close All, and exiting ScreenSnip each do a final save.
;
; OPT-OUT CONTRACT (the same one every module in Resources\ follows)
; Delete this file and HistoryCfg never exists; every hook in ScreenSnip.ahk is
; behind IsSet(HistoryCfg) and a %name%() dynamic call.  Files already saved stay
; in Data\History\ until you delete them.
;
; SETTINGS — [History] in Data\snipSettings.ini
;   HistoryEnabled   0              Save every new snip
;   MaxSnips         100            Keep this many (0 = no limit)
;   MaxDays          30             Drop snips not used for this long (0 = never)
;   FlattenMode      none           none | redacted | all
;   SaveWindowTitle  1              Note the title of the window under the snip
;   ThumbWidth       180            Thumbnail width in the browser
;   BrowseKey        ^PrintScreen   Opens the browser      (blank = no hotkey)
;   ReopenKey        ^+PrintScreen  Reopens the last closed (blank = no hotkey)
; Pinned snips are exempt from both limits, and open snips are never pruned.
; ==============================================================================

#Include *i DpiKeepSize.ahk

; Presence sentinel + settings.  See SnipStickyNote.ahk for why class statics.
class HistoryCfg {
    static Enabled     := SnipCfg('History', 'HistoryEnabled', false)
    static MaxSnips    := SnipCfg('History', 'MaxSnips', 100)
    static MaxDays     := SnipCfg('History', 'MaxDays', 30)
    static FlattenMode := SnipCfg('History', 'FlattenMode', 'none')
    static SaveTitle   := SnipCfg('History', 'SaveWindowTitle', true)
    static ThumbWidth  := SnipCfg('History', 'ThumbWidth', 180)
    static BrowseKey   := SnipCfg('History', 'BrowseKey', '^PrintScreen')
    static ReopenKey   := SnipCfg('History', 'ReopenKey', '^+PrintScreen')
}

class HistState {
    static Index    := ''        ; id → info record; loaded on first use
    static SubMenu  := ''        ; the History submenu on a snip's menu
    static Warned   := false     ; a save failure is reported once per session
    static ThumbRev := Map()     ; id → count, so the browser knows a thumb changed
    ; Browser window
    static Gui  := ''
    static Ctl  := Map()
    static Il   := 0             ; image list, owned by the ListView
    static Tile := Map()         ; id → { Idx, Rev } in that image list
    static Undo := []            ; batches of deleted entries, until it closes
}

; ==============================================================================
; HOOKS CALLED FROM ScreenSnip.ahk
; ==============================================================================

; Worth showing on the tray menu: history is on, or old entries still exist.
HistIsOn() {
    if HistoryCfg.Enabled
        return true
    HistLoadIndex()
    return HistState.Index.Count > 0
}

; Once, at startup.
HistInit() {
    HistEmptyTrash()         ; leftovers from a browser that never got to close
    if !HistIsOn()
        return
    for pair in [[HistoryCfg.BrowseKey, SnipHistoryShow], [HistoryCfg.ReopenKey, HistReopenLast]] {
        if (pair[1] = '')
            continue
        try Hotkey(pair[1], pair[2])
        catch as e
            MsgBox('Could not register the snip history key "' pair[1] '".`n`n' e.Message
                 . '`n`nCheck BrowseKey and ReopenKey in the [History] settings.', 'ScreenSnip', 4096)
    }
    SetTimer(HistPrune, -4000)
}

; A new snip exists.  Area is the selection, in screen pixels.
HistOnCreated(snip, Area) {
    snip.HistSkip := !HistoryCfg.Enabled
    try HistNoteSource(snip, Area)
    if !snip.HistSkip
        HistArm()
}

; A snip is about to be torn down; its bitmaps and markup are still alive.
HistOnClosing(snip, hwnd) {
    HistSave(snip, hwnd, true)
    HistBrowserDirty()
}

; The History submenu for a snip's right-click menu.
HistBuildMenu() {
    m := Menu()
    m.Add('Keep This Snip in History', HistMenu_Handler)
    m.Add('Flatten in History',        HistMenu_Handler)
    m.Add()
    m.Add(HistMenuLabel('Reopen Last Closed Snip', 'ReopenKey'), HistMenu_Handler)
    m.Add(HistMenuLabel('Snip History…', 'BrowseKey'),           HistMenu_Handler)
    HistState.SubMenu := m
    return m
}

; Tick marks for the snip that was right-clicked.
HistSyncMenu(snip) {
    m := HistState.SubMenu
    if !m
        return
    keep := !(snip.HasProp('HistSkip') && snip.HistSkip)
    if keep
        m.Check('Keep This Snip in History'), m.Enable('Flatten in History')
    else
        m.Uncheck('Keep This Snip in History'), m.Disable('Flatten in History')
    if HistWantsFlat(snip)
        m.Check('Flatten in History')
    else
        m.Uncheck('Flatten in History')
}

; Label plus its hotkey, right-aligned the way the other menu items show theirs.
; The hint only appears when the hotkey was actually registered.
HistMenuLabel(label, keyProp) {
    key := HistKeyText(HistoryCfg.%keyProp%)
    return (key != '' && HistIsOn()) ? label '`t' key : label
}

HistKeyText(hk) {
    if (hk = '')
        return ''
    out := '', i := 1
    static mods := Map('^', 'Ctrl+', '+', 'Shift+', '!', 'Alt+', '#', 'Win+')
    while (i < StrLen(hk) && InStr('^+!#*~$', c := SubStr(hk, i, 1))) {
        if mods.Has(c)
            out .= mods[c]
        i++
    }
    return out StrReplace(SubStr(hk, i), 'PrintScreen', 'PrtScn')
}

; The block for the F1 cheat sheet.
HistHelpText() {
    row := (keys, what) => '  ' Format('{:-29s}', keys) what '`n'
    b := HistKeyText(HistoryCfg.BrowseKey), r := HistKeyText(HistoryCfg.ReopenKey)
    t := '  HISTORY  (old snips, still editable — see SnipHistory.ahk)`n'
    if !HistoryCfg.Enabled
        t .= '  Off.  Turn it on in the settings, under [History].`n'
    if (HistIsOn() && b != '')
        t .= row(b, 'Browse the history')
    if (HistIsOn() && r != '')
        t .= row(r, 'Reopen the last closed snip')
    t .= row('Menu > History', 'The same, and per-snip choices')
    t .= row('In the browser', 'Enter reopen, Del delete, Ctrl+Z undo')
    return t '`n'
}

HistMenu_Handler(ItemName, ItemPos, *) {
    global SnipMenu, guiSnips
    base := StrSplit(ItemName, '`t')[1]
    if (base = 'Reopen Last Closed Snip')
        return HistReopenLast()
    if (base = 'Snip History…')
        return SnipHistoryShow()

    hwnd := SnipMenu._targetHwnd
    if !guiSnips.Has(hwnd)
        return
    snip := guiSnips[hwnd]
    if (base = 'Keep This Snip in History') {
        if (snip.HasProp('HistSkip') && snip.HistSkip) {
            snip.HistSkip := false
            snip.HistSig  := ''
            if HistSave(snip, hwnd)
                HistTip('This snip will be kept in history')
            HistArm()
        } else {
            snip.HistSkip := true
            if snip.HasProp('HistId')
                HistPurge(snip.HistId)
            HistTip('Removed from history')
        }
    } else if (base = 'Flatten in History') {
        if HistWantsFlat(snip) {
            if !(snip.HasProp('HistFlatten') && snip.HistFlatten) {
                ; Ticked because of the FlattenMode setting, not this menu.
                HistTip('The FlattenMode setting is flattening this snip')
                return
            }
            snip.HistFlatten := false
            HistTip(HistWantsFlat(snip) ? 'Still flattened, by the FlattenMode setting'
                                        : 'History will keep this snip editable')
        } else {
            snip.HistFlatten := true
            HistTip('History will keep only the finished picture')
        }
        HistSave(snip, hwnd)
    }
    HistBrowserDirty()
}

HistTip(txt) {
    ToolTip(txt)
    SetTimer(() => ToolTip(), -1600)
}

; ==============================================================================
; SAVING
; ==============================================================================

HistArm() {
    SetTimer(HistPoll, 2500)
}

; Look every open snip over and save the ones that have changed.  Stands aside
; while the user is mid-gesture: a drag loop or a render may be part-way through
; replacing a bitmap this would read.
HistPoll() {
    global guiSnips
    if !guiSnips.Count {
        SetTimer(HistPoll, 0)
        return
    }
    for hwnd, snip in guiSnips.Clone() {
        if HistUserBusy()
            return
        if guiSnips.Has(hwnd)
            HistSave(snip, hwnd)
    }
}

HistUserBusy() {
    return A_TimeIdlePhysical < 400
        || GetKeyState('LButton', 'P') || GetKeyState('RButton', 'P')
}

; Save one snip if anything about it is new.  Returns true if what is on disk is
; up to date afterwards.  Critical, so a Close hotkey can't interrupt and free
; the bitmaps while they are being written.
HistSave(snip, hwnd, closing := false) {
    if (snip.HasProp('HistSkip') && snip.HistSkip)
        return false
    if !(snip.HasProp('SrcBitmap') && snip.SrcBitmap)
        return false
    wasCritical := A_IsCritical
    Critical('On')
    ok := false
    try {
        HistSaveCore(snip, hwnd, closing)
        ok := true
    } catch as e {
        HistReport('save', e)
    } finally {
        Critical(wasCritical)
    }
    return ok
}

HistSaveCore(snip, hwnd, closing) {
    st    := HistStateOf(snip)
    flat  := HistWantsFlat(snip)
    sig   := HistJson.Encode(st) '|' flat
    HistNoteWindow(snip, hwnd)
    where := snip.HistX ',' snip.HistY

    isNew := !snip.HasProp('HistId')
    if isNew {
        id := HistNewId()
        DirCreate(HistDir(id))               ; throws → HistId stays unset, retried
        snip.HistId := id
        snip.HistMaster := '', snip.HistRev := -1
        snip.HistSig := '', snip.HistWhere := ''
        snip.HistThin := false
    } else if !DirExist(HistDir(snip.HistId)) {
        DirCreate(HistDir(snip.HistId))      ; folder removed from outside
        snip.HistMaster := '', snip.HistSig := ''
    }
    changed := (snip.HistSig != sig)
    if (!changed && snip.HistWhere = where && !closing)
        return

    dir := HistDir(snip.HistId)
    if (changed || snip.HistWhere != where) {
        thumbSrc := 0
        try {
            if changed {
                ; The finished picture: the thumbnail's source, and when
                ; flattening also the only pixels that get kept.
                ; A tilted snip's corners: clear in a thumbnail, but the colour key
                ; in a flattened picture, so they are see-through when reopened.
                thumbSrc := BuildSaveBitmap(snip, !flat)
                if !thumbSrc
                    throw Error('the picture could not be built')
                HistBitmapSize(thumbSrc, &fw, &fh)
            }
            oldMaster := snip.HistMaster
            if flat {
                if changed {
                    master := HistPngName()
                    HistSavePng(thumbSrc, dir '\' master)
                    snip.HistFlatFile  := master
                    snip.HistFlatState := HistFlatState(st, fw, fh)
                }
                master := snip.HistFlatFile, outSt := snip.HistFlatState
            } else {
                master := oldMaster
                rev    := st.MasterRev
                if (master = '' || snip.HistRev != rev || !FileExist(dir '\' master)) {
                    master := HistPngName()
                    HistSavePng(snip.SrcBitmap, dir '\' master)
                }
                outSt := st
            }

            keep := Map()
            keep.CaseSense := false
            keep[master] := 1, keep['thumb.png'] := 1
            if (!flat && snip.HasProp('Markup'))
                HistSaveImages(snip, dir, keep)
            else if (!flat && snip.HasProp('HistRawMarkup'))
                Loop Files dir '\img*.png'
                    keep[A_LoopFileName] := 1

            ; snip.json is what makes the new PNG count, so it goes after it; the
            ; old PNG goes only after that.  A crash anywhere here leaves either
            ; the old entry or the new one, never half of each.
            HistWriteText(dir '\snip.json', HistJson.Encode(
                { V: 1, Master: master, WinX: snip.HistX, WinY: snip.HistY
                , Flat: flat, Snip: outSt }))
            Loop Files dir '\*.png'
                if !keep.Has(A_LoopFileName)
                    try FileDelete(A_LoopFileFullPath)

            if changed {
                HistSaveThumb(thumbSrc, dir '\thumb.png')
                HistState.ThumbRev[snip.HistId] := HistThumbRev(snip.HistId) + 1
            }
        } finally {
            if thumbSrc
                GDIp.DisposeImage(thumbSrc)
        }
        ; A flat save doesn't hold the live master, so it is not remembered as
        ; one: un-flattening writes the master again.
        snip.HistMaster := flat ? '' : master
        snip.HistRev    := st.MasterRev
        snip.HistWhere  := where
    }

    info := HistInfo(snip.HistId)
    if changed {
        info.W := fw, info.H := fh
        info.HasMarkup := (!flat && st.HasProp('Markup'))
        info.Flat := flat || (snip.HasProp('HistThin') && snip.HistThin)
    }
    if snip.HasProp('HistTitle')
        info.Title := snip.HistTitle, info.App := snip.HistApp
    if (isNew || closing)
        info.Used := A_Now
    if closing
        info.Closed := HistStamp()
    HistWriteInfo(info)
    HistState.Index[info.Id] := info
    snip.HistSig := sig                      ; only once everything is on disk

    if isNew
        SetTimer(HistPrune, -1500)
    if (changed || closing)
        HistBrowserDirty()
}

; Everything about a snip except its pixels, as one plain record.  Also the
; "has anything changed" test, so nothing volatile belongs in here.
HistStateOf(snip) {
    c := snip.Crop
    st := { MasterW: snip.MasterW, MasterH: snip.MasterH
          , MasterRev: snip.HasProp('MasterRev') ? snip.MasterRev : 0
          , SrcX: snip.SrcX, SrcY: snip.SrcY
          , Crop: { X: c.X, Y: c.Y, W: c.W, H: c.H }
          , Angle: snip.Angle, FlipH: snip.FlipH, FlipV: snip.FlipV
          , Skew: snip.Skew, SkewPivotX: snip.SkewPivotX, SkewPivotY: snip.SkewPivotY
          , Alpha: snip.Alpha, TransColor: snip.TransColor
          , HasBorder: snip.HasBorder, BorderColor: SnipBorderColor(snip)
          , BorderW: SnipBorderW(snip), HasShadow: snip.HasShadow }
    if snip.HasProp('Markup') {
        mk := snip.Markup
        if mk.Objs.Length
            st.Markup := { NextNum: mk.NextNum, Objs: mk.Objs
                         , EraseColor: mk.HasProp('EraseColor') ? mk.EraseColor : 0xFFFFFF }
    } else if snip.HasProp('HistRawMarkup')
        st.Markup := snip.HistRawMarkup      ; saved by a ScreenSnip that had
    return st                                ; SnipMarkup.ahk; carried unchanged
}

; The state that goes with a flattened picture: the picture is the whole master,
; upright, with nothing left to apply to it.  Only the window dressing stays.
HistFlatState(st, w, h) {
    return { MasterW: w, MasterH: h, MasterRev: 0, SrcX: 0, SrcY: 0
           , Crop: { X: 0, Y: 0, W: w, H: h }
           , Angle: 0, FlipH: 0, FlipV: 0
           , Skew: 0, SkewPivotX: w / 2, SkewPivotY: h / 2
           , Alpha: st.Alpha, TransColor: st.TransColor
           , HasBorder: st.HasBorder, BorderColor: st.BorderColor
           , BorderW: st.BorderW, HasShadow: st.HasShadow }
}

; Should this snip be saved as a finished picture only?
HistWantsFlat(snip) {
    if (snip.HasProp('HistFlatten') && snip.HistFlatten)
        return true
    mode := HistoryCfg.FlattenMode
    if (mode = 'all')
        return true
    if (mode = 'redacted' && snip.HasProp('Markup'))
        for o in snip.Markup.Objs
            if (o.Type = 'blur' || o.Type = 'erase')
                return true
    return false
}

; Pasted images the current objects actually use.  Images never change once in
; the pool, so a file that exists is a file that's right.
HistSaveImages(snip, dir, keep) {
    pool := snip.Markup.Images
    for o in snip.Markup.Objs {
        if (o.Type != 'image' || !pool.Has(o.ImgIdx) || !pool[o.ImgIdx])
            continue
        name := 'img' o.ImgIdx '.png'
        if !keep.Has(name) && !FileExist(dir '\' name)
            HistSavePng(pool[o.ImgIdx], dir '\' name)
        keep[name] := 1
    }
}

; Where the window is, in physical pixels.  hwnd 0 = no window: keep what we had.
HistNoteWindow(snip, hwnd) {
    if !snip.HasProp('HistX')
        snip.HistX := snip.SrcX + snip.Crop.X, snip.HistY := snip.SrcY + snip.Crop.Y
    if (!hwnd || DllCall('IsIconic', 'Ptr', hwnd, 'Int'))     ; minimised = -32000
        return
    prev := SnipDpiEnter()
    try {
        rect := Buffer(16, 0)
        if DllCall('GetWindowRect', 'Ptr', hwnd, 'Ptr', rect)
            snip.HistX := NumGet(rect, 0, 'Int'), snip.HistY := NumGet(rect, 4, 'Int')
    } finally
        SnipDpiLeave(prev)
}

; Which program was under the middle of the selection, for the browser's labels
; and search.  Our own windows (this snip, a freeze backdrop) are looked through.
HistNoteSource(snip, Area) {
    snip.HistTitle := '', snip.HistApp := ''
    cx  := Area.X + Area.W // 2, cy := Area.Y + Area.H // 2
    own := DllCall('GetCurrentProcessId', 'UInt')
    rect := Buffer(16, 0)
    prev := SnipDpiEnter()
    try {
        for h in WinGetList() {              ; front to back
            if (!DllCall('IsWindowVisible', 'Ptr', h, 'Int') || DllCall('IsIconic', 'Ptr', h, 'Int'))
                continue
            DllCall('GetWindowThreadProcessId', 'Ptr', h, 'UInt*', &pid := 0)
            if (pid = own)
                continue
            if !DllCall('GetWindowRect', 'Ptr', h, 'Ptr', rect)
                continue
            if (cx < NumGet(rect, 0, 'Int') || cx >= NumGet(rect, 8, 'Int')
             || cy < NumGet(rect, 4, 'Int') || cy >= NumGet(rect, 12, 'Int'))
                continue
            cloaked := 0                     ; DWMWA_CLOAKED: other virtual desktops,
            try DllCall('dwmapi\DwmGetWindowAttribute', 'Ptr', h, 'UInt', 14   ; suspended apps
                      , 'UInt*', &cloaked, 'UInt', 4)
            if cloaked
                continue
            try {
                if (WinGetExStyle(h) & 0x20)     ; click-through overlay
                    continue
                cls := WinGetClass(h)
            } catch
                continue
            if (cls = 'Progman' || cls = 'WorkerW') {
                snip.HistApp := 'Desktop'
                return
            }
            try snip.HistApp := RegExReplace(WinGetProcessName(h), 'i)\.exe$')
            if HistoryCfg.SaveTitle
                try snip.HistTitle := WinGetTitle(h)
            return
        }
    } finally
        SnipDpiLeave(prev)
}

HistReport(what, e) {
    try FileAppend(FormatTime(A_Now, 'yyyy-MM-dd HH:mm:ss') '  history ' what ': ' e.Message
        ' (' e.File ':' e.Line ')`n', SnipDataPath('ScreenSnip_error.log'))
    if HistState.Warned
        return
    HistState.Warned := true
    ToolTip('ScreenSnip could not ' what ' its snip history:`n' e.Message)
    SetTimer(() => ToolTip(), -5000)
}

; ==============================================================================
; REOPENING
; ==============================================================================

; Rebuild a snip record from disk.  No window yet, so this also serves Copy and
; Flatten in the browser.  Throws with a readable message; frees what it made.
HistLoad(id) {
    dir  := HistDir(id)
    root := HistJson.Decode(FileRead(dir '\snip.json', 'UTF-8'))
    if !(root.HasProp('Snip') && root.HasProp('Master'))
        throw Error('snip.json is not a snip history file')
    if !RegExMatch(root.Master, '^\w+\.png$')
        throw Error('snip.json names an unexpected image file')
    s   := root.Snip
    get := (name, dflt) => (s.HasProp(name) && IsNumber(s.%name%)) ? s.%name% : dflt

    snip := { SrcBitmap: 0, pBitmap: 0 }
    try {
        snip.SrcBitmap := HistReadPng(dir '\' root.Master)
        HistBitmapSize(snip.SrcBitmap, &w, &h)
        ; The picture's real size wins over the noted one, and the crop is fitted
        ; inside it, so an edited or damaged file can't ask for pixels that
        ; aren't there.
        c  := s.HasProp('Crop') ? s.Crop : { X: 0, Y: 0, W: w, H: h }
        cx := Max(0, Min(Round(c.X), w - 1)), cy := Max(0, Min(Round(c.Y), h - 1))
        cw := Max(1, Min(Round(c.W), w - cx)), ch := Max(1, Min(Round(c.H), h - cy))

        snip.MasterW := w, snip.MasterH := h
        snip.MasterRev := get('MasterRev', 0)
        snip.SrcX := get('SrcX', 0), snip.SrcY := get('SrcY', 0)
        snip.Crop := { X: cx, Y: cy, W: cw, H: ch }
        snip.Area := { X: snip.SrcX + cx, Y: snip.SrcY + cy, W: cw, H: ch }
        snip.Angle := get('Angle', 0), snip.Skew := get('Skew', 0)
        snip.FlipH := !!get('FlipH', 0), snip.FlipV := !!get('FlipV', 0)
        snip.SkewPivotX := get('SkewPivotX', cx + cw / 2)
        snip.SkewPivotY := get('SkewPivotY', cy + ch / 2)
        snip.Alpha := Max(20, Min(255, Integer(get('Alpha', 255))))
        snip.TransColor := Integer(get('TransColor', 0xFF00FF))
        snip.HasBorder := !!get('HasBorder', 1), snip.HasShadow := !!get('HasShadow', 1)
        snip.BorderColor := Integer(get('BorderColor', 0xB58500))
        snip.BorderW := Max(1, Integer(get('BorderW', 2)))

        if (snip.Skew = 0)
            snip.pBitmap := GDIp.CloneBitmapArea(snip.SrcBitmap, cx, cy, cw, ch)
        else
            snip.pBitmap := GDIp.CropSkewed(snip.SrcBitmap, cx, cy, cw, ch
                          , snip.SkewPivotX, snip.SkewPivotY, snip.Skew, snip.TransColor)
        if !snip.pBitmap
            throw Error('the picture could not be cropped')
        dpi := A_ScreenDPI + 0.0
        DllCall('gdiplus\GdipBitmapSetResolution', 'UPtr', snip.pBitmap, 'Float', dpi, 'Float', dpi)

        if s.HasProp('Markup')
            HistLoadMarkup(snip, s.Markup, dir)
    } catch as e {
        HistFreeRecord(snip)
        throw e
    }

    info := HistInfo(id)
    snip.HistId     := id
    snip.HistSkip   := false
    snip.HistMaster := root.Master, snip.HistRev := snip.MasterRev
    snip.HistSig    := '', snip.HistWhere := ''
    snip.HistThin   := info.Flat              ; came back from a flattened save
    snip.HistTitle  := info.Title, snip.HistApp := info.App
    snip.HistX := (root.HasProp('WinX') && IsNumber(root.WinX)) ? root.WinX : snip.Area.X
    snip.HistY := (root.HasProp('WinY') && IsNumber(root.WinY)) ? root.WinY : snip.Area.Y
    return snip
}

; Markup objects.  Each starts as a fresh object of its type and the saved
; properties are laid over it, so an entry made before some property existed
; still comes back complete.
HistLoadMarkup(snip, raw, dir) {
    if !IsSet(MarkupCfg) {
        snip.HistRawMarkup := raw
        return
    }
    ensureFn := 'MarkupEnsure', newFn := 'MarkupNewObj'
    mk := %ensureFn%(snip)
    maxImg := 0
    for r in raw.Objs {
        o := %newFn%(r.Type)
        for k, v in r.OwnProps()
            o.%k% := v
        mk.Objs.Push(o)
        if (o.Type = 'image')
            maxImg := Max(maxImg, o.ImgIdx)
    }
    mk.NextNum := raw.HasProp('NextNum') ? raw.NextNum : 1
    if raw.HasProp('EraseColor')
        mk.EraseColor := raw.EraseColor
    ; Same slots as before, because the objects refer to them by number.  A slot
    ; with no file is one nothing uses (or a lost picture, which just won't draw).
    Loop maxImg {
        p := 0
        if FileExist(f := dir '\img' A_Index '.png')
            try p := HistReadPng(f)
        mk.Images.Push(p)
    }
}

; Free a record that never got a window.
HistFreeRecord(snip) {
    for name in ['pBitmap', 'SrcBitmap']
        if (snip.HasProp(name) && snip.%name%)
            GDIp.DisposeImage(snip.%name%), snip.%name% := 0
    if snip.HasProp('Markup')
        for p in snip.Markup.Images
            if p
                GDIp.DisposeImage(p)
}

; Put an entry back on screen, or bring it forward if it is already there.
HistReopen(id) {
    global guiSnips
    if (hwnd := HistOpenHwnd(id)) {
        HistReveal(guiSnips[hwnd], hwnd)
        return hwnd
    }
    try snip := HistLoad(id)
    catch as e {
        HistMsg('That snip could not be reopened.`n`n' e.Message)
        return 0
    }
    prev := SnipDpiEnter()
    try {
        HistFitOnScreen(snip, &x, &y)
        off  := snip.HasBorder ? snip.BorderW : 0
        hwnd := SnipOpenWindow(snip, x + off, y + off, &guiSnips)
        WinActivate('ahk_id ' hwnd)
    } finally
        SnipDpiLeave(prev)

    info := HistInfo(id)
    info.Used := A_Now
    try HistWriteInfo(info)
    HistArm()
    HistBrowserDirty()
    return hwnd
}

; An open snip may be minimised, or hidden with the rest by Shift+PrintScreen.
HistReveal(snip, hwnd) {
    global SnipVisible
    if !SnipVisible
        ToggleAllSnips()
    if DllCall('IsIconic', 'Ptr', hwnd, 'Int')
        WinRestore('ahk_id ' hwnd)
    WinActivate('ahk_id ' hwnd)
}

; The remembered position, unless that would leave the snip out of reach (a
; monitor since unplugged); then the middle of the monitor the mouse is on.
HistFitOnScreen(snip, &x, &y) {
    static GRAB := 60                        ; this much must be on some monitor
    x := Round(snip.HistX), y := Round(snip.HistY)
    w := snip.Crop.W, h := snip.Crop.H
    needW := Min(GRAB, w), needH := Min(GRAB, h)
    Loop MonitorGetCount() {
        MonitorGetWorkArea(A_Index, &L, &T, &R, &B)
        if (Min(x + w, R) - Max(x, L) >= needW && Min(y + h, B) - Max(y, T) >= needH)
            return
    }
    CoordMode('Mouse', 'Screen')
    MouseGetPos(&mx, &my)
    MonitorGetWorkArea(MonitorIndexAt(mx, my), &L, &T, &R, &B)
    x := Max(L, L + (R - L - w) // 2), y := Max(T, T + (B - T - h) // 2)
}

; The most recently closed snip that isn't open now.  Pressing it again therefore
; walks back through them one at a time.  A snip that never got a proper close
; (a crash, a power cut) counts from when it was last used.
HistReopenLast(*) {
    HistLoadIndex()
    best := '', bestAt := 0
    for id, info in HistState.Index {
        if HistOpenHwnd(id)
            continue
        at := (info.Closed != '') ? info.Closed : info.Used '000'
        if (IsInteger(at) && Integer(at) > bestAt)
            bestAt := Integer(at), best := id
    }
    if (best = '')
        HistTip('No closed snips in the history')
    else
        HistReopen(best)
}

HistOpenHwnd(id) {
    global guiSnips
    for hwnd, snip in guiSnips
        if (snip.HasProp('HistId') && snip.HistId = id)
            return hwnd
    return 0
}

; ==============================================================================
; THE INDEX, LIMITS AND DELETING
; ==============================================================================

HistRoot()   => SnipDataPath('History')
HistDir(id)  => HistRoot() '\' id
HistTrash()  => HistRoot() '\_deleted'
; Every delete goes through this test, so nothing but our own folders can match.
HistIsId(id) => RegExMatch(id, '^\d{8}_\d{6}_\d{3}(_\d+)?$')
HistStamp()  => FormatTime(A_Now, 'yyyyMMddHHmmss') Format('{:03}', A_MSec)
HistThumbRev(id) => HistState.ThumbRev.Has(id) ? HistState.ThumbRev[id] : 0

HistNewId() {
    base := FormatTime(A_Now, 'yyyyMMdd_HHmmss') '_' Format('{:03}', A_MSec)
    id := base, n := 1
    while DirExist(HistDir(id))
        id := base '_' (++n)
    return id
}

HistPngName() {
    static n := 0
    return 'px' HistStamp() '_' (++n) '.png'
}

HistLoadIndex() {
    if IsObject(HistState.Index)
        return
    m := Map()
    Loop Files HistRoot() '\*', 'D' {
        id := A_LoopFileName
        if (!HistIsId(id) || !FileExist(A_LoopFileFullPath '\snip.json'))
            continue
        info := HistBlankInfo(id)
        try {
            raw := HistJson.Decode(FileRead(A_LoopFileFullPath '\info.json', 'UTF-8'))
            for k, v in raw.OwnProps()
                if info.HasProp(k)
                    info.%k% := v
        }                                    ; unreadable → the blank one will do
        info.Id := id
        m[id] := info
    }
    HistState.Index := m
}

HistBlankInfo(id) {
    created := StrReplace(SubStr(id, 1, 15), '_')
    return { Id: id, Created: created, Used: created, Closed: '', Pinned: 0
           , Title: '', App: '', W: 0, H: 0, HasMarkup: 0, Flat: 0 }
}

HistInfo(id) {
    HistLoadIndex()
    return HistState.Index.Has(id) ? HistState.Index[id] : HistBlankInfo(id)
}

HistWriteInfo(info) {
    HistWriteText(HistDir(info.Id) '\info.json', HistJson.Encode(info))
}

; Apply MaxDays, then MaxSnips.  Pinned and open snips are never removed, but
; open ones do count towards the number.
HistPrune() {
    HistLoadIndex()
    list := ''
    for id, info in HistState.Index
        if !info.Pinned
            list .= info.Used '|' id '`n'
    if (list = '')
        return
    list   := Sort(RTrim(list, '`n'), 'R')   ; newest first; the stamps sort as text
    cutoff := (HistoryCfg.MaxDays > 0) ? FormatTime(DateAdd(A_Now, -HistoryCfg.MaxDays, 'Days'), 'yyyyMMddHHmmss') : ''
    n := 0, gone := 0
    Loop Parse, list, '`n' {
        part := StrSplit(A_LoopField, '|')
        n++
        tooOld  := (cutoff != '' && StrCompare(part[1], cutoff) < 0)
        tooMany := (HistoryCfg.MaxSnips > 0 && n > HistoryCfg.MaxSnips)
        if ((tooOld || tooMany) && !HistOpenHwnd(part[2]))
            HistPurge(part[2]), gone++
    }
    if gone
        HistBrowserDirty()
}

; Delete an entry for good.
HistPurge(id) {
    HistLoadIndex()
    if HistState.Index.Has(id)
        HistState.Index.Delete(id)
    if (HistIsId(id) && DirExist(HistDir(id)))
        try DirDelete(HistDir(id), true)
}

; The browser's Delete moves entries here so Ctrl+Z can bring them back; closing
; the browser empties it.
HistEmptyTrash() {
    if DirExist(HistTrash())
        try DirDelete(HistTrash(), true)
}

; ==============================================================================
; FILES AND BITMAPS
; ==============================================================================

; Write beside the target, then swap it in, so a crash can't leave half a file.
HistWriteText(path, text) {
    f := FileOpen(path '.tmp', 'w', 'UTF-8-RAW')
    if !f
        throw Error('could not write ' path)
    f.Write(text), f.Close()
    FileMove(path '.tmp', path, true)
}

HistSavePng(pBitmap, path) {
    status := GDIp.SaveImageToFile(pBitmap, path, 'image/png')
    if (status != 0) {
        try FileDelete(path)
        throw Error('could not write an image (code ' status ')')
    }
}

; A PNG as an in-memory bitmap.  GDI+ keeps a file open for as long as the bitmap
; made from it lives, which would block deleting the entry; hence the byte copy.
HistReadPng(path) {
    DllCall('gdiplus\GdipCreateBitmapFromFile', 'WStr', path, 'UPtr*', &pFile := 0)
    if !pFile
        throw Error('an image file is missing or damaged')
    HistBitmapSize(pFile, &w, &h)
    fmt  := SnipCutFormat(pFile)
    pMem := (w && h) ? SnipNewBitmap(w, h, fmt) : 0
    ok   := pMem && SnipCopyPixels(pFile, 0, 0, w, h, pMem, 0, 0, fmt)
    GDIp.DisposeImage(pFile)
    if !ok {
        if pMem
            GDIp.DisposeImage(pMem)
        throw Error('an image file could not be read')
    }
    return pMem
}

HistBitmapSize(p, &w, &h) {
    DllCall('gdiplus\GdipGetImageWidth',  'UPtr', p, 'UInt*', &w := 0)
    DllCall('gdiplus\GdipGetImageHeight', 'UPtr', p, 'UInt*', &h := 0)
}

; Draw src scaled to fit boxW×boxH and return the new bitmap.  Never enlarges.
; pad=true returns the full box, picture centred on a light tile with a hairline
; round it; pad=false returns just the scaled picture.
HistScaled(src, boxW, boxH, pad) {
    HistBitmapSize(src, &w, &h)
    if (!w || !h)
        return 0
    k  := Min(1, boxW / w, boxH / h)
    dw := Max(1, Round(w * k)), dh := Max(1, Round(h * k))
    bw := pad ? boxW : dw, bh := pad ? boxH : dh
    dx := (bw - dw) // 2, dy := (bh - dh) // 2
    DllCall('gdiplus\GdipCreateBitmapFromScan0', 'Int', bw, 'Int', bh, 'Int', 0
          , 'Int', 0x26200A, 'Ptr', 0, 'UPtr*', &out := 0)
    if !out
        return 0
    DllCall('gdiplus\GdipGetImageGraphicsContext', 'UPtr', out, 'UPtr*', &g := 0)
    DllCall('gdiplus\GdipSetInterpolationMode', 'UPtr', g, 'Int', 7)      ; HighQualityBicubic
    DllCall('gdiplus\GdipSetPixelOffsetMode',   'UPtr', g, 'Int', 2)      ; HighQuality
    if pad
        DllCall('gdiplus\GdipGraphicsClear', 'UPtr', g, 'UInt', 0xFFF0F0F0)
    ; TileFlipXY, for the same soft-edge reason as SnipMakeThumbIcon.
    DllCall('gdiplus\GdipCreateImageAttributes', 'UPtr*', &ia := 0)
    if ia
        DllCall('gdiplus\GdipSetImageAttributesWrapMode', 'UPtr', ia, 'Int', 3, 'UInt', 0, 'Int', 0)
    DllCall('gdiplus\GdipDrawImageRectRectI', 'UPtr', g, 'UPtr', src
          , 'Int', dx, 'Int', dy, 'Int', dw, 'Int', dh
          , 'Int', 0, 'Int', 0, 'Int', w, 'Int', h
          , 'Int', 2, 'UPtr', ia, 'Ptr', 0, 'Ptr', 0)                      ; UnitPixel
    if ia
        DllCall('gdiplus\GdipDisposeImageAttributes', 'UPtr', ia)
    if pad {
        DllCall('gdiplus\GdipCreatePen1', 'UInt', 0xFFB8B8B8, 'Float', 1.0, 'Int', 2, 'UPtr*', &pen := 0)
        if pen {
            DllCall('gdiplus\GdipDrawRectangleI', 'UPtr', g, 'UPtr', pen
                  , 'Int', dx, 'Int', dy, 'Int', dw - 1, 'Int', dh - 1)
            DllCall('gdiplus\GdipDeletePen', 'UPtr', pen)
        }
    }
    DllCall('gdiplus\GdipDeleteGraphics', 'UPtr', g)
    return out
}

; Stored a bit larger than the browser usually shows, so ThumbWidth can be raised
; later without every old thumbnail going soft.
HistSaveThumb(src, path) {
    t := HistScaled(src, 400, 300, false)
    if !t
        throw Error('the thumbnail could not be built')
    try
        HistSavePng(t, path)
    finally
        GDIp.DisposeImage(t)
}

; ==============================================================================
; JSON
; ==============================================================================
; Just enough for our own files: records, arrays, numbers and strings.  Records
; are plain objects.  Properties starting with "_" are scratch (markup keeps a raw
; bitmap pointer in one) and are never written.

class HistJson {
    static Encode(v) {
        if IsObject(v) {
            s := ''
            if (v is Array) {
                for x in v
                    s .= (A_Index > 1 ? ',' : '') this.Encode(x)
                return '[' s ']'
            }
            for k, x in v.OwnProps()
                if (SubStr(k, 1, 1) != '_')
                    s .= (s = '' ? '' : ',') '"' k '":' this.Encode(x)
            return '{' s '}'
        }
        if (v is Integer)
            return String(v)
        if (v is Float)
            return (v - v = 0) ? String(v) : '0'          ; inf and nan aren't JSON
        v := StrReplace(v, '\', '\\')
        v := StrReplace(v, '"', '\"')
        v := StrReplace(v, '`r', '\r')
        v := StrReplace(v, '`n', '\n')
        v := StrReplace(v, '`t', '\t')
        return '"' RegExReplace(v, '[\x00-\x1F]') '"'
    }

    static Decode(text) {
        p := 1
        return this._Val(&text, &p)
    }

    static _Ws(&t, &p) {
        if RegExMatch(t, '\G\s++', &m, p)
            p += m.Len
    }

    static _Val(&t, &p) {
        this._Ws(&t, &p)
        c := SubStr(t, p, 1)
        if (c = '{') {
            o := {}, p++
            Loop {
                this._Ws(&t, &p)
                c := SubStr(t, p, 1)
                if (c = '}') {
                    p++
                    return o
                }
                if (c = ',') {
                    p++
                    continue
                }
                k := this._Str(&t, &p)
                this._Ws(&t, &p)
                if (SubStr(t, p, 1) != ':')
                    throw Error('the history file is damaged (at ' p ')')
                p++
                v := this._Val(&t, &p)
                if RegExMatch(k, '^[A-Za-z]\w*$') && (k != 'base')
                    o.%k% := v
            }
        }
        if (c = '[') {
            a := []
            ; A flat run of numbers — every pen stroke is one — in one go.
            if RegExMatch(t, '\G\[([-+.\deE,]*+)\]', &m, p) {
                p += m.Len
                if (m[1] != '')
                    for x in StrSplit(m[1], ',')
                        a.Push(Number(x))
                return a
            }
            p++
            Loop {
                this._Ws(&t, &p)
                c := SubStr(t, p, 1)
                if (c = ']') {
                    p++
                    return a
                }
                if (c = ',') {
                    p++
                    continue
                }
                a.Push(this._Val(&t, &p))
            }
        }
        if (c = '"')
            return this._Str(&t, &p)
        if RegExMatch(t, '\G-?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?', &m, p) {
            p += m.Len
            return Number(m[0])
        }
        if RegExMatch(t, '\G(?:true|false|null)', &m, p) {
            p += m.Len
            return (m[0] = 'true') ? 1 : (m[0] = 'false') ? 0 : ''
        }
        throw Error('the history file is damaged (at ' p ')')
    }

    static _Str(&t, &p) {
        if !RegExMatch(t, 's)\G"([^"\\]*+(?:\\.[^"\\]*+)*+)"', &m, p)
            throw Error('the history file is damaged (at ' p ')')
        p += m.Len
        s := m[1]
        if !InStr(s, '\')
            return s
        ; Encode strips control characters, so Chr(1) is free to stand in for an
        ; escaped backslash while the other escapes are undone.
        s := StrReplace(s, '\\', Chr(1))
        s := StrReplace(s, '\"', '"')
        s := StrReplace(s, '\/', '/')
        s := StrReplace(s, '\n', '`n')
        s := StrReplace(s, '\r', '`r')
        s := StrReplace(s, '\t', '`t')
        while RegExMatch(s, '\\u([0-9A-Fa-f]{4})', &u)
            s := StrReplace(s, u[0], Chr(Integer('0x' u[1])))
        return StrReplace(s, Chr(1), '\')
    }
}

; ==============================================================================
; THE BROWSER
; ==============================================================================
; A stock ListView in icon view: multi-select, rubber-band selection, arrow keys
; and type-ahead all come with it.  Rows carry the entry's id in a second column,
; which icon view doesn't show.  Thumbnails are the small thumb.png files; the
; full-size pictures are only read when a snip is reopened, copied or flattened.

SnipHistoryShow(*) {
    if HistState.Gui {
        g := HistState.Gui
        if DllCall('IsIconic', 'Ptr', g.Hwnd, 'Int')
            WinRestore('ahk_id ' g.Hwnd)
        WinActivate('ahk_id ' g.Hwnd)
        return
    }
    prev := SnipDpiEnter()
    try
        HistBuildBrowser()
    finally
        SnipDpiLeave(prev)
}

HistBuildBrowser() {
    ; Topmost because snips are: an ordinary window would open underneath them.
    g := Gui('+Resize +AlwaysOnTop +MinSize620x340', 'Snip History')
    g.SetFont('s9', 'Segoe UI')
    g.MarginX := 10, g.MarginY := 10
    c := Map()

    g.Add('Text', 'x10 y14', 'Find')
    c['Find'] := g.Add('Edit', 'x42 y10 w240')
    c['PinOnly'] := g.Add('Checkbox', 'x298 y14', 'Pinned')
    c['MkOnly']  := g.Add('Checkbox', 'x376 y14', 'Has markup')
    ; +0x100 LVS_AUTOARRANGE closes the gap a deleted snip leaves.
    ; +0x8 LVS_SHOWSELALWAYS keeps the selection visible from the Find box.
    c['List'] := g.Add('ListView', 'x10 y42 w820 h470 Icon +0x108', ['Snip', 'Id'])
    c['Reopen'] := g.Add('Button', 'x10 y520 w90 h28 Default', 'Reopen')
    c['Copy']   := g.Add('Button', 'x106 y520 w80 h28', 'Copy')
    c['Pin']    := g.Add('Button', 'x192 y520 w90 h28', 'Pin / Unpin')
    c['Delete'] := g.Add('Button', 'x288 y520 w80 h28', 'Delete')
    c['Clear']  := g.Add('Button', 'x740 y520 w90 h28', 'Clear All…')
    c['Status'] := g.Add('StatusBar')

    c['Find'].OnEvent('Change',   (*) => SetTimer(HistFill, -200))
    c['PinOnly'].OnEvent('Click', (*) => HistFill())
    c['MkOnly'].OnEvent('Click',  (*) => HistFill())
    c['List'].OnEvent('DoubleClick', HistOnDoubleClick)
    c['List'].OnEvent('ContextMenu', HistOnContextMenu)
    ; Debounced: selecting a hundred rows raises a hundred of these.
    c['List'].OnEvent('ItemSelect', (*) => SetTimer(HistShowStatus, -60))
    c['Reopen'].OnEvent('Click', HistReopenSel)
    c['Copy'].OnEvent('Click',   HistCopySel)
    c['Pin'].OnEvent('Click',    HistPinSel)
    c['Delete'].OnEvent('Click', HistDeleteSel)
    c['Clear'].OnEvent('Click',  HistClearAll)
    g.OnEvent('Size',   HistOnSize)
    g.OnEvent('Close',  HistCloseBrowser)
    g.OnEvent('Escape', HistCloseBrowser)

    HistState.Gui := g, HistState.Ctl := c
    HistState.Tile := Map(), HistState.Undo := []

    HistTileSize(&tw, &th)
    HistState.Il := DllCall('comctl32\ImageList_Create', 'Int', tw, 'Int', th
                          , 'UInt', 0x20, 'Int', 32, 'Int', 32, 'Ptr')    ; ILC_COLOR32
    c['List'].SetImageList(HistState.Il, 0)
    ; Room for the tile plus two or three lines of label.
    k := A_ScreenDPI / 96
    SendMessage(0x1035, 0, (Round(tw + 22 * k) & 0xFFFF) | (Round(th + 62 * k) << 16), c['List'])  ; LVM_SETICONSPACING

    HistFill()
    g.Show('w840 h580')
    if IsSet(DpiKeepSize)
        DpiKeepSize.Watch(g)
    c['List'].Focus()
}

HistTileSize(&tw, &th) {
    w  := Max(80, Min(400, HistoryCfg.ThumbWidth))
    tw := Round(w * A_ScreenDPI / 96)
    th := tw * 3 // 4
}

HistOnSize(g, minMax, w, h) {
    if (minMax = -1 || !HistState.Gui)
        return
    c := HistState.Ctl
    btnY := h - 60
    c['List'].Move(, , w - 20, btnY - 50)
    for name in ['Reopen', 'Copy', 'Pin', 'Delete']
        c[name].Move(, btnY)
    c['Clear'].Move(w - 100, btnY)
    SendMessage(0x1016, 0, 0, c['List'])         ; LVM_ARRANGE
}

HistCloseBrowser(*) {
    g := HistState.Gui
    if !g
        return
    SetTimer(HistFill, 0), SetTimer(HistShowStatus, 0)
    HistState.Gui := '', HistState.Ctl := Map()
    HistState.Tile := Map(), HistState.Il := 0, HistState.Undo := []
    g.Destroy()                                  ; the ListView frees the image list
    HistEmptyTrash()                             ; deletes are final from here on
}

; Something changed behind the browser's back (a snip saved, closed, pruned).
HistBrowserDirty() {
    if HistState.Gui
        SetTimer(HistFill, -300)
}

; (Re)build the list, keeping the selection and scroll position.
HistFill(selectIds := '') {
    if !HistState.Gui
        return
    HistLoadIndex()
    c := HistState.Ctl, lv := c['List']
    sel := Map()
    for id in (IsObject(selectIds) ? selectIds : HistSelected())
        sel[id] := 1
    needle  := Trim(c['Find'].Value)
    pinOnly := c['PinOnly'].Value, mkOnly := c['MkOnly'].Value

    ; Newest capture first.  An id starts with its capture time, so it sorts as is.
    ids := ''
    for id, info in HistState.Index {
        if (pinOnly && !info.Pinned) || (mkOnly && !info.HasMarkup)
            continue
        if (needle != '' && !InStr(info.App ' ' info.Title ' ' HistWhen(info), needle))
            continue
        ids .= id '`n'
    }
    ids := Sort(RTrim(ids, '`n'), 'R')

    org := Buffer(8, 0)                          ; LVM_GETORIGIN → how far it's scrolled
    DllCall('SendMessageW', 'Ptr', lv.Hwnd, 'UInt', 0x1029, 'Ptr', 0, 'Ptr', org)
    scrollY := NumGet(org, 4, 'Int')

    lv.Opt('-Redraw')
    lv.Delete()
    if (ids != '')
        Loop Parse, ids, '`n' {
            info := HistState.Index[A_LoopField]
            lv.Add('Icon' HistTileIcon(info.Id) (sel.Has(info.Id) ? ' Select' : '')
                 , HistLabel(info), info.Id)
        }
    lv.Opt('+Redraw')
    SendMessage(0x1016, 0, 0, lv)                ; LVM_ARRANGE
    if (scrollY > 0)
        SendMessage(0x1014, 0, scrollY, lv)      ; LVM_SCROLL
    if (first := lv.GetNext(0))
        lv.Modify(first, 'Focus')
    HistShowStatus()
}

; The entry's number in the image list, drawing or redrawing its tile if needed.
HistTileIcon(id) {
    rev := HistThumbRev(id)
    if (HistState.Tile.Has(id) && HistState.Tile[id].Rev = rev)
        return HistState.Tile[id].Idx
    HistTileSize(&tw, &th)
    hbm := 0
    try {
        src  := HistReadPng(HistDir(id) '\thumb.png')
        tile := HistScaled(src, tw, th, true)
        GDIp.DisposeImage(src)
        if tile
            hbm := GDIp.CreateHBITMAPFromBitmap(tile), GDIp.DisposeImage(tile)
    }
    if !hbm
        return 9999                              ; no such icon: the label shows alone
    idx := DllCall('comctl32\ImageList_Add', 'Ptr', HistState.Il, 'Ptr', hbm, 'Ptr', 0, 'Int') + 1
    DllCall('DeleteObject', 'Ptr', hbm)
    HistState.Tile[id] := { Idx: idx, Rev: rev }
    return idx
}

HistWhen(info) {
    day := SubStr(info.Created, 1, 8)
    name := (day = FormatTime(A_Now, 'yyyyMMdd')) ? 'Today'
          : (day = FormatTime(DateAdd(A_Now, -1, 'Days'), 'yyyyMMdd')) ? 'Yesterday'
          : FormatTime(info.Created, 'MMM d')
    return name ' ' FormatTime(info.Created, 'Time')
}

HistLabel(info) {
    return (info.Pinned ? '★ ' : '') HistWhen(info) (info.HasMarkup ? ' ✎' : '')
         . (HistOpenHwnd(info.Id) ? ' (open)' : '')
         . (info.App != '' ? ' ' info.App : '')
}

HistSelected() {
    out := []
    if !HistState.Gui
        return out
    lv := HistState.Ctl['List'], row := 0
    while (row := lv.GetNext(row))
        out.Push(lv.GetText(row, 2))
    return out
}

; Status bar: what's selected, or a message until the selection next changes.
HistShowStatus(msg := '') {
    if !HistState.Gui
        return
    c := HistState.Ctl
    if (msg = '') {
        ids := HistSelected(), shown := c['List'].GetCount()
        if (ids.Length = 1) {
            info := HistInfo(ids[1])
            msg := info.W ' × ' info.H ' px'
                 . (info.Flat ? '   Flattened' : '')
                 . (info.Title != '' ? '   ' info.Title : '')
        } else if (ids.Length > 1)
            msg := ids.Length ' of ' shown ' selected'
        else if (shown = 0)
            msg := HistState.Index.Count ? 'Nothing matches'
                 : HistoryCfg.Enabled ? 'No snips yet' : 'History is off; see the [History] settings'
        else
            msg := shown ' snip' (shown = 1 ? '' : 's') '   ' HistDiskUse()
    }
    c['Status'].SetText('  ' msg)
}

HistDiskUse() {
    bytes := 0
    Loop Files HistRoot() '\*', 'FR'
        bytes += A_LoopFileSize
    return Format('{:.1f} MB', bytes / 1048576)
}

; ── What the buttons, keys and right-click menu do ────────────────────────────

HistOnDoubleClick(lv, row) {
    if row
        HistReopen(lv.GetText(row, 2))
}

HistReopenSel(*) {
    ids := HistSelected()
    if (ids.Length > 8 && HistMsg('Reopen all ' ids.Length ' snips?', 'YesNo Icon?') != 'Yes')
        return
    for id in ids
        HistReopen(id)
}

HistCopySel(*) {
    global guiSnips
    ids := HistSelected()
    if !ids.Length
        return
    id := ids[1]
    if (hwnd := HistOpenHwnd(id))
        SnipToClipboard(hwnd)
    else {
        rec := 0, bmp := 0
        try {
            rec := HistLoad(id)
            bmp := BuildSaveBitmap(rec, false)
            if !bmp
                throw Error('the picture could not be built')
            GDIp.SetBitmapToClipboard(bmp)
        } catch as e {
            HistMsg('That snip could not be copied.`n`n' e.Message)
            return
        } finally {
            if bmp
                GDIp.DisposeImage(bmp)
            if rec
                HistFreeRecord(rec)
        }
    }
    HistShowStatus('Copied' (ids.Length > 1 ? ' the first selected snip' : ''))
}

; Pin the lot if any is unpinned, otherwise unpin the lot.
HistPinSel(*) {
    ids := HistSelected()
    if !ids.Length
        return
    pin := 0
    for id in ids
        if !HistInfo(id).Pinned
            pin := 1
    for id in ids {
        info := HistInfo(id)
        info.Pinned := pin
        try HistWriteInfo(info)
        catch as e
            HistReport('update', e)
    }
    HistFill()
}

; No "are you sure": pruning is meant to be quick, and Ctrl+Z brings the last
; batch back for as long as the browser stays open.  The next snip along is
; selected afterwards, so Delete can simply be pressed again.
HistDeleteSel(*) {
    global guiSnips
    if !HistState.Gui
        return
    lv := HistState.Ctl['List']
    rows := [], row := 0
    while (row := lv.GetNext(row))
        rows.Push(row)
    if !rows.Length
        return
    batch := [], failed := 0
    try DirCreate(HistTrash())
    i := rows.Length
    while (i >= 1) {                             ; bottom up, so row numbers hold
        id := lv.GetText(rows[i], 2)
        info := HistInfo(id)
        try {
            if !HistIsId(id)
                throw Error('not a history entry')
            DirMove(HistDir(id), HistTrash() '\' id, 'R')
            HistState.Index.Delete(id)
            batch.Push(info)
            ; Still on screen?  Then it must stop being saved, or the timer would
            ; put the entry straight back.
            if (hwnd := HistOpenHwnd(id))
                guiSnips[hwnd].HistSkip := true
            lv.Delete(rows[i])
        } catch
            failed++
        i--
    }
    if batch.Length
        HistState.Undo.Push(batch)
    SendMessage(0x1016, 0, 0, lv)                ; LVM_ARRANGE
    if (n := lv.GetCount())
        lv.Modify(Min(rows[1], n), 'Select Focus Vis')
    SetTimer(HistShowStatus, 0)                  ; don't let ItemSelect replace this
    HistShowStatus(!batch.Length ? 'Could not delete that' : 'Deleted ' batch.Length '.  Ctrl+Z brings '
        . (batch.Length = 1 ? 'it' : 'them') ' back until this window closes.'
        . (failed ? '   ' failed ' could not be deleted.' : ''))
}

HistUndoDelete(*) {
    global guiSnips
    if !HistState.Undo.Length {
        HistShowStatus('Nothing to undo')
        return
    }
    back := []
    for info in HistState.Undo.Pop() {
        id := info.Id
        if DirExist(HistDir(id))                 ; kept again since, from its menu
            continue
        try DirMove(HistTrash() '\' id, HistDir(id), 'R')
        catch
            continue
        HistState.Index[id] := info
        if (hwnd := HistOpenHwnd(id))
            guiSnips[hwnd].HistSkip := false
        back.Push(id)
    }
    HistFill(back)
    HistShowStatus('Brought back ' back.Length)
}

HistClearAll(*) {
    global guiSnips
    ids := [], pinned := 0
    for id, info in HistState.Index
        if info.Pinned
            pinned++
        else
            ids.Push(id)
    if !ids.Length {
        HistShowStatus('Nothing to clear' (pinned ? '; pinned snips are kept' : ''))
        return
    }
    if (HistMsg('Delete ' ids.Length ' snip' (ids.Length = 1 ? '' : 's') ' from the history?`n`n'
            . 'This includes any hidden by the filters, and can`'t be undone.'
            . (pinned ? '`nThe ' pinned ' pinned will be kept.' : '')
            . '`nSnips on screen stay open.', 'YesNo Icon! Default2') != 'Yes')
        return
    for id in ids {
        if (hwnd := HistOpenHwnd(id))
            guiSnips[hwnd].HistSkip := true
        HistPurge(id)
    }
    HistState.Undo := []
    HistEmptyTrash()
    HistFill()
}

HistFlattenSel(*) {
    global guiSnips
    ids := HistSelected()
    if !ids.Length
        return
    if (HistMsg('Flatten ' ids.Length ' snip' (ids.Length = 1 ? '' : 's') '?`n`n'
            . 'Only the finished picture is kept. The markup stops being editable, and the hidden '
            . 'pixels and the margin are deleted. This can`'t be undone.', 'YesNo Icon! Default2') != 'Yes')
        return
    failed := 0
    for id in ids {
        if (hwnd := HistOpenHwnd(id)) {
            guiSnips[hwnd].HistFlatten := true
            if !HistSave(guiSnips[hwnd], hwnd)
                failed++
            continue
        }
        rec := 0
        try {
            rec := HistLoad(id)
            rec.HistFlatten := true
            if !HistSave(rec, 0)
                failed++
        } catch as e {
            failed++
            HistReport('flatten', e)
        } finally {
            if rec
                HistFreeRecord(rec)
        }
    }
    HistFill()
    if failed
        HistShowStatus(failed ' could not be flattened')
}

HistOnContextMenu(lv, item, isRightClick, x, y) {
    ids := HistSelected()
    if !ids.Length
        return
    m := Menu()
    m.Add('Reopen`tEnter',     HistReopenSel)
    m.Add('Copy Image`tCtrl+C', HistCopySel)
    m.Add('Pin / Unpin',       HistPinSel)
    m.Add('Flatten…',          HistFlattenSel)
    if (ids.Length = 1)
        m.Add('Open Its Folder', (*) => Run('explorer.exe "' HistDir(ids[1]) '"'))
    m.Add()
    m.Add('Delete`tDel',       HistDeleteSel)
    ; Shown in the menu owner's DPI context, for the same reason as the snip menu:
    ; see ShowSnipMenuFor in ScreenSnip.ahk.
    prev := 0
    try {
        ownerCtx := DllCall('GetWindowDpiAwarenessContext', 'Ptr', A_ScriptHwnd, 'Ptr')
        prev     := DllCall('SetThreadDpiAwarenessContext', 'Ptr', ownerCtx, 'Ptr')
    }
    try
        m.Show()
    finally
        SnipDpiLeave(prev)
}

; A message box that belongs to the browser when that's open, so it can't end up
; behind it.  4096 = system modal, for when it isn't.
HistMsg(txt, opts := '') {
    if HistState.Gui {
        HistState.Gui.Opt('+OwnDialogs')
        return MsgBox(txt, 'Snip History', opts)
    }
    return MsgBox(txt, 'Snip History', opts ' 4096')
}

; Keys for the thumbnails.  Only while the list itself has the focus, so Delete
; and Ctrl+C still do their usual jobs in the Find box.  (Enter needs nothing
; here: Reopen is the window's default button.)
HistListFocused() {
    if !HistState.Gui || !WinActive('ahk_id ' HistState.Gui.Hwnd)
        return false
    try return HistState.Gui.FocusedCtrl = HistState.Ctl['List']
    return false
}

#HotIf HistListFocused()
Delete::    HistDeleteSel() ; hide
^c::        HistCopySel() ; hide
^a::        HistState.Ctl['List'].Modify(0, 'Select') ; hide
^z::        HistUndoDelete() ; hide
#HotIf
