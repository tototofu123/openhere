#Requires AutoHotkey v2.0
; Live checks for grouping: confirm stacks members into one cell, the
; bar follows a moved stack, a member dragged away alone leaves the
; group, keyboard cycling switches the speaker, group-hotkey on a
; member enters edit mode, and ungroup restores minimized members.
; Run with: AutoHotkey64.exe /ErrorStdOut tools\test-groups.ahk
#Include test-globals.ahk
#Include ..\src\lib\win32.ahk
#Include ..\src\lib\grid.ahk
#Include ..\src\lib\groups.ahk

; stubs for parts that live in other modules
Log(text) {
}
WinRestoreGuarded(hwnd) {
    try WinRestore(hwnd)
}
IsBrowserProc(proc) => false
IsSelfManagingProc(proc) => false
SnapActiveWindow(hkName := "") {
}
TidyNow(hkName := "") {
}
MenuToggleEnabled(*) {
}
RefreshActiveTaskbar(*) {
}
RaiseActiveWindow(*) {
}
LowerActiveWindow(*) {
}
ShowWindowSwitcher(*) {
}

out := ""
Say(v) {
    global out
    out .= v "`n"
}
fail := 0
Check(ok, label) {
    global fail
    if !ok
        fail++
    Say((ok ? "PASS " : "FAIL ") label)
}
Near(a, b, tol := 8) => (Abs(a - b) <= tol)
SameRect(h1, h2) {
    a := VisibleRect(h1), b := VisibleRect(h2)
    return Near(a.left, b.left) && Near(a.top, b.top) && Near(a.right, b.right) && Near(a.bottom, b.bottom)
}

guis := []
MakeWin(l, t, r, b) {
    global guis
    g := Gui()
    g.Add("Text",, "group probe")
    g.Show("x" l " y" t " w" (r - l) " h" (b - t) " NA")
    guis.Push(g)
    SetWindowPosRect(g.Hwnd, l, t, r - l, b - t)
    Sleep(250)
    return g.Hwnd
}

h1 := MakeWin(100, 100, 700, 600)
h2 := MakeWin(1500, 100, 2100, 600)
h3 := MakeWin(700, 250, 1400, 950)
Check(h1 && h2 && h3, "created three probe windows")

; --- confirm stacks every member into the speaker's cell -------------
gGroupStyle := "overlap"
gBarVisibility := "always"
gGroupMode := true
gGroupBanner := 0
gGroupEditGrp := 0
gGroupSel := [h1, h2, h3]
ConfirmGroup()
Check(gGroups.Length = 1, "confirming creates exactly one group")
grp := gGroups.Length ? gGroups[1] : 0
Check(grp && grp.members.Length = 3, "all three windows are members")
if grp {
    for m in grp.members {
        rcm := VisibleRect(m)
        Say("  member " m " rect " rcm.left "," rcm.top "->" rcm.right "," rcm.bottom)
    }
    Say("  group cell " grp.cell.l "," grp.cell.t "->" grp.cell.r "," grp.cell.b)
}
Check(grp && SameRect(h1, h2) && SameRect(h2, h3), "all members are stacked into one cell")
Check(grp && Near(VisibleRect(h1).left, grp.cell.l) && Near(VisibleRect(h1).right, grp.cell.r),
    "the stack rect is the group cell")

; --- bar follows when the whole stack moves ---------------------------
if grp {
    for m in grp.members
        SetWindowPosRect(m, 200, 150, 900, 800)
    Sleep(200)
    MaintainGroups()
    Check(gGroups.Length = 1 && grp.members.Length = 3, "moving the whole stack keeps the group")
    Say("  after move: cell " grp.cell.l "," grp.cell.t "->" grp.cell.r "," grp.cell.b
        " member rect " VisibleRect(grp.members[1]).left "," VisibleRect(grp.members[1]).top
        "->" VisibleRect(grp.members[1]).right "," VisibleRect(grp.members[1]).bottom)
    Check(Near(grp.cell.l, 200) && Near(grp.cell.r, 1100) && Near(grp.cell.t, 150) && Near(grp.cell.b, 950),
        "the bar follows the moved stack")
}

; --- a member dragged away alone leaves the group ---------------------
if grp && gGroups.Length = 1 {
    outIdx := (grp.active = 1) ? 2 : 1
    mOut := grp.members[outIdx]
    SetWindowPosRect(mOut, 1800, 1000, 2400, 1400)
    Sleep(200)
    MaintainGroups()
    still := false
    for m in grp.members
        if (m = mOut)
            still := true
    Check(!still && grp.members.Length = 2, "the dragged-out member leaves, the rest stay")
}

; --- persistence: groups survive a simulated restart ---------------------
if grp && gGroups.Length = 1 {
    expMembers := grp.members.Clone()
    try grp.gui.Destroy()
    gGroups := []
    RestoreGroups()
    Sleep(200)
    Check(gGroups.Length = 1, "saved group is restored after restart")
    if (gGroups.Length = 1) {
        grp := gGroups[1]
        sameSet := (grp.members.Length = expMembers.Length)
        for em in expMembers {
            foundM := false
            for m in grp.members
                if (m = em)
                    foundM := true
            if !foundM
                sameSet := false
        }
        Check(sameSet, "restored group holds the same windows")
    }
}

; --- tab reorder remaps members and the speaker ---------------------------
fake1 := {members: [11, 22, 33, 44], active: 1}
ReorderMember(fake1, 1, 3)
Check(fake1.members[1] = 22 && fake1.members[2] = 33 && fake1.members[3] = 11 && fake1.members[4] = 44 && fake1.active = 3,
    "reordering forward moves the tab to its new position")
fake2 := {members: [11, 22, 33, 44], active: 4}
ReorderMember(fake2, 4, 2)
Check(fake2.members[2] = 44 && fake2.active = 2, "reordering backward moves the tab and the speaker with it")
fake3 := {members: [11, 22, 33, 44], active: 3}
ReorderMember(fake3, 1, 4)
Check(fake3.members[4] = 11 && fake3.active = 2, "members between from and to shift toward the gap")

; --- keyboard cycling switches the speaker -----------------------------
if grp && gGroups.Length = 1 {
    WinActivate(grp.members[grp.active])
    Sleep(250)
    before := grp.active
    GroupNextMember()
    Sleep(150)
    Check(grp.active != before, "group-next switches the speaker")
    GroupPrevMember()
    Sleep(150)
    Check(grp.active = before, "group-prev switches back")
}

; --- group hotkey on a member enters edit mode --------------------------
if grp && gGroups.Length = 1 {
    WinActivate(grp.members[grp.active])
    Sleep(250)
    GroupHotkey()
    Check(gGroupMode && gGroupEditGrp = grp, "group hotkey on a member edits that group")
    GroupHotkey()
    Check(!gGroupMode && !gGroupEditGrp, "confirming the edit exits edit mode")
}

; --- minimize style: switching minimizes, ungroup restores --------------
if grp && gGroups.Length = 1 {
    gGroupStyle := "minimize"
    prevActive := grp.members[grp.active]
    other := (grp.active = 1) ? 2 : 1
    ActivateMember(grp, other)
    Sleep(250)
    Check(WinGetMinMax(prevActive) = -1, "the previous speaker minimizes")
    Ungroup(grp)
    Sleep(150)
    Check(WinGetMinMax(prevActive) != -1, "ungroup restores minimized members")
    Check(gGroups.Length = 0, "ungroup dissolves the group")
    Check(!FileExist(GroupsPath()), "dissolving the last group removes the persistence file")
}

for g in guis
    try g.Destroy()
Say("failures=" fail)
FileAppend(out, A_Temp "\oh-test-groups.txt")
ExitApp(fail ? 1 : 0)
