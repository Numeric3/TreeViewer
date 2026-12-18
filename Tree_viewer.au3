#include <AutoItConstants.au3>
#include <GUIConstantsEx.au3>
#include <MsgBoxConstants.au3>
#include <StringConstants.au3>
#include <WindowsConstants.au3>
#include <AutoItObject.au3>
#include "Tree.au3"
#include "WebView2.au3"

; ======================================================================================================================
;  Tree Viewer - the data of Tree.au3 shown as a 3D tree, and edited from the page.
;
;  The model is the one of Tree.au3: AutoItObject nodes with .Data and .Children. Each node carries one extra
;  property, Id, added here, so the page can point at the node it wants changed.
;
;  The page never touches the model. It posts "op|arg|percent-encoded" strings; the handler below only queues
;  them, because calling the runtime back from inside a handler re-enters the delivery that is still running.
;  The main loop drains the queue, applies the CRUD on the Tree.au3 objects, and pushes the whole tree back as
;  one JSON payload.
;
;  Run it:            Tree_viewer.au3
;  Prove the model:   Tree_viewer.au3 --selftest   (no window, writes Tree_viewer_selftest.log)
;  Prove the chain:   Tree_viewer.au3 --probe      (window, page readbacks, writes Tree_viewer_probe.log)
;  Take the picture:  Tree_viewer.au3 --shot       (window, PNG written by the runtime, Tree_viewer_shot.log)
; ======================================================================================================================

Global Const $TV_SEP = "|"
Global Const $TV_CAP = 64
Global Const $TV_HOST = "treeviewer.local"

Global $g_hGui = 0, $g_iWV = 0
Global $g_sDir = @ScriptDir
Global $g_sData = @ScriptDir & "\tree_data.txt"
Global $g_root = 0
Global $g_iNextId = 0
Global $g_bSaved = False
Global $g_sNote = ""
Global $g_aPend[$TV_CAP], $g_iPend = 0
Global $g_bQuit = False
Global $g_bProbe = False, $g_bSelfTest = False, $g_bShot = False, $g_sLog = ""
Global $g_iProbePass = 0, $g_iProbeFail = 0

If $CmdLine[0] > 0 Then
    If $CmdLine[1] = "--probe" Then $g_bProbe = True
    If $CmdLine[1] = "--selftest" Then $g_bSelfTest = True
    If $CmdLine[1] = "--shot" Then $g_bShot = True
EndIf

If $g_bProbe Or $g_bSelfTest Or $g_bShot Then
    $g_sLog = $g_sDir & ($g_bProbe ? "\Tree_viewer_probe.log" : ($g_bShot ? "\Tree_viewer_shot.log" : "\Tree_viewer_selftest.log"))
    FileDelete($g_sLog)
EndIf

If $g_bSelfTest Then
    _TV_SelfTest()
    Exit
EndIf

_TV_Main()

; ----------------------------------------------------------------------------------------------------------------------
;  Startup: model first, then the window, then the view, then the page, then the loop.
; ----------------------------------------------------------------------------------------------------------------------
Func _TV_Main()
    _WV2_SetProcessDpiAware()
    _AutoItObject_StartUp()

    If $g_bProbe Then
        ; A proof run reads its own file name, so what it shows is always the tree the app ships with.
        $g_sData = $g_sDir & "\probe_tree_data.txt"
        FileDelete($g_sData)
    EndIf
    If $g_bShot Then
        ; The picture is of the tree the app ships with, and the line under the stats names the file a reader
        ; of the app would actually get, so the shot keeps the real name and simply starts from nothing.
        FileDelete($g_sData)
    EndIf

    If FileExists($g_sData) Then
        If _TV_Load($g_sData) Then
            $g_bSaved = True
            _TV_Note("Loaded " & _TV_BaseName($g_sData))
        Else
            _TV_Seed()
            _TV_Note("The saved file could not be read, so the demo tree was built instead")
        EndIf
    Else
        _TV_Seed()
        _TV_Note("No saved file yet, so the demo tree was built: the United States down to its cities")
    EndIf

    $g_hGui = GUICreate("Tree Viewer - Tree.au3 data in 3D", 1280, 840)
    ; The client size is only right once the window has been shown.
    GUISetState(@SW_SHOW, $g_hGui)
    GUIRegisterMsg($WM_SIZE, "_TV_OnSize")

    Local $aClient = WinGetClientSize($g_hGui)
    $g_iWV = _WV2_Create($g_hGui, 0, 0, $aClient[0], $aClient[1], "", 40000)
    If $g_iWV = 0 Then _TV_Die("Could not start WebView2: " & _WV2_GetLastErrorMessage())

    If _WV2_SetVirtualHostNameToFolderMapping($g_iWV, $TV_HOST, $g_sDir) = 0 Then
        _TV_Die("Could not map " & $TV_HOST & " to " & $g_sDir & ": " & _WV2_GetLastErrorMessage())
    EndIf

    _WV2_SetEventHandler($g_iWV, $WV2_EVENT_WEB_MESSAGE, "_TV_OnWebMessage")

    If _WV2_Navigate($g_iWV, "https://" & $TV_HOST & "/tree_viewer.html") = 0 Then
        _TV_Die("Could not open the page: " & _WV2_GetLastErrorMessage())
    EndIf
    If _WV2_WaitNavigation($g_iWV, 40000) = 0 Then
        _TV_Die("The page did not finish loading: " & _WV2_GetLastErrorMessage())
    EndIf

    _TV_Push()
    _WV2_SetVisible($g_iWV, True)

    If $g_bProbe Then
        _TV_Probe()
        _TV_Quit()
        Exit
    EndIf

    If $g_bShot Then
        _TV_Shot()
        _TV_Quit()
        Exit
    EndIf

    While Not $g_bQuit
        Local $m = GUIGetMsg()
        ; A handler is not entered when the runtime speaks, it is entered when the queue is next read.
        _WV2_DispatchEvents($g_iWV)
        If $g_iPend > 0 Then _TV_Drain()
        If $m = $GUI_EVENT_CLOSE Then $g_bQuit = True
    WEnd

    _TV_Quit()
EndFunc   ;==>_TV_Main

Func _TV_OnSize($hWnd, $iMsg, $iWParam, $iLParam)
    #forceref $hWnd, $iMsg, $iWParam, $iLParam
    If $g_iWV <> 0 Then _WV2_FitToParent($g_iWV)
    Return 0
EndFunc   ;==>_TV_OnSize

Func _TV_Quit()
    GUISetState(@SW_HIDE, $g_hGui)
    If $g_iWV <> 0 Then _WV2_Destroy($g_iWV)
    _AutoItObject_Shutdown()
EndFunc   ;==>_TV_Quit

Func _TV_Die($sMsg)
    If $g_bProbe Or $g_bShot Then
        _TV_Log("FATAL " & $sMsg)
        _TV_Quit()
        Exit
    EndIf
    MsgBox($MB_ICONERROR, "Tree Viewer", $sMsg)
    _TV_Quit()
    Exit
EndFunc   ;==>_TV_Die

; ----------------------------------------------------------------------------------------------------------------------
;  Messages from the page: op|arg1|percent(arg2). Queuing is all this does, on purpose.
; ----------------------------------------------------------------------------------------------------------------------
Func _TV_OnWebMessage($iHandle, $iEvent, $sData, $iValue)
    #forceref $iHandle, $iEvent, $iValue
    If $g_iPend < $TV_CAP Then
        $g_aPend[$g_iPend] = $sData
        $g_iPend += 1
    EndIf
EndFunc   ;==>_TV_OnWebMessage

Func _TV_Drain()
    Local $iN = $g_iPend, $i
    $g_iPend = 0
    For $i = 0 To $iN - 1
        _TV_Apply($g_aPend[$i])
        $g_aPend[$i] = ""
    Next
    _TV_Push()
EndFunc   ;==>_TV_Drain

Func _TV_Apply($sMsg)
    Local $a = StringSplit($sMsg, $TV_SEP, $STR_ENTIRESPLIT)
    If $a[0] < 2 Then Return

    Local $sOp = $a[1], $iId = Int($a[2])
    Local $sArg = ($a[0] >= 3 ? _TV_PctDec($a[3]) : "")
    Local $n = 0, $p = 0, $sOld = "", $iGone = 0

    Switch $sOp
        Case "add"
            $p = _TV_FindById($g_root, $iId)
            If Not IsObj($p) Then
                _TV_Note("Add refused: there is no node " & $iId)
                Return
            EndIf
            $n = _TV_NewNode($sArg)
            AddChild($p, $n)
            $g_bSaved = False
            _TV_Note('Added node "' & $sArg & '" (id ' & Int($n.Id) & ') under "' & String($p.Data) & '"')

        Case "set"
            $n = _TV_FindById($g_root, $iId)
            If Not IsObj($n) Then
                _TV_Note("Edit refused: there is no node " & $iId)
                Return
            EndIf
            $sOld = String($n.Data)
            $n.Data = $sArg
            $g_bSaved = False
            _TV_Note('Renamed "' & $sOld & '" to "' & $sArg & '" (id ' & $iId & ")")

        Case "del"
            $n = _TV_FindById($g_root, $iId)
            If Not IsObj($n) Then
                _TV_Note("Delete refused: there is no node " & $iId)
                Return
            EndIf
            If $iId = Int($g_root.Id) Then
                $g_root = _TV_NewNode("0")
                $g_bSaved = False
                _TV_Note("The root was deleted, so a new root was started")
                Return
            EndIf
            $p = _TV_FindParent($g_root, $iId)
            $iGone = _TV_CountTree($n)
            _TV_Detach($p, Int($n.Id))
            $g_bSaved = False
            _TV_Note('Deleted "' & String($n.Data) & '" and ' & ($iGone - 1) & " node(s) below it")

        Case "save"
            If _TV_Save($g_sData) Then
                $g_bSaved = True
                _TV_Note("Saved " & _TV_BaseName($g_sData))
            Else
                _TV_Note("Save failed: " & _TV_BaseName($g_sData) & " could not be written")
            EndIf

        Case "load"
            If Not FileExists($g_sData) Then
                _TV_Note("Nothing to reload yet - use Save first")
            ElseIf _TV_Load($g_sData) Then
                $g_bSaved = True
                _TV_Note("Reloaded " & _TV_BaseName($g_sData))
            Else
                _TV_Note("Reload refused: " & _TV_BaseName($g_sData) & " is not a valid tree file")
            EndIf

        Case "new"
            $g_root = _TV_NewNode("0")
            $g_bSaved = False
            _TV_Note("Started a new tree with one root")
    EndSwitch
EndFunc   ;==>_TV_Apply

Func _TV_Note($s)
    $g_sNote = $s
    If $g_bProbe Or $g_bSelfTest Then _TV_Log("note: " & $s)
EndFunc   ;==>_TV_Note

Func _TV_Log($s)
    ConsoleWrite($s & @CRLF)
    If $g_sLog <> "" Then FileWriteLine($g_sLog, $s)
EndFunc   ;==>_TV_Log

; ----------------------------------------------------------------------------------------------------------------------
;  The model: Tree.au3 nodes, plus an Id property so the page can name one of them.
; ----------------------------------------------------------------------------------------------------------------------
Func _TV_NewNode($sData)
    Return _TV_NodeWithId($sData, $g_iNextId + 1)
EndFunc   ;==>_TV_NewNode

Func _TV_NodeWithId($sData, $iId)
    Local $o = Node($sData)
    _AutoItObject_AddProperty($o, "Id", $ELSCOPE_PUBLIC, $iId)
    If $iId > $g_iNextId Then $g_iNextId = $iId
    Return $o
EndFunc   ;==>_TV_NodeWithId

Func _TV_Seed()
    ; A tree anyone can read without a manual: the United States, its census regions, its states, its counties
    ; and one or two of their cities. Every level really does contain the next, so the scene shows a hierarchy
    ; rather than a drawing, and an added node is a city someone could name. Parents are always an earlier row,
    ; which is also what the file format insists on.
    Local $a[41][2] = [ _
            ["United States", -1], _
            ["West", 0], ["Midwest", 0], ["South", 0], ["Northeast", 0], _
            ["California", 1], ["Washington", 1], ["Arizona", 1], _
            ["Illinois", 2], ["Michigan", 2], _
            ["Texas", 3], ["Georgia", 3], _
            ["New York", 4], ["Massachusetts", 4], ["Pennsylvania", 4], _
            ["Los Angeles County", 5], ["Santa Clara County", 5], ["King County", 6], ["Maricopa County", 7], _
            ["Cook County", 8], ["Wayne County", 9], _
            ["Harris County", 10], ["Travis County", 10], ["Fulton County", 11], _
            ["New York County", 12], ["Erie County", 12], ["Suffolk County", 13], ["Philadelphia County", 14], _
            ["Los Angeles", 15], ["San Jose", 16], ["Seattle", 17], ["Phoenix", 18], _
            ["Chicago", 19], ["Detroit", 20], _
            ["Houston", 21], ["Austin", 22], ["Atlanta", 23], _
            ["Manhattan", 24], ["Buffalo", 25], ["Boston", 26], ["Philadelphia", 27]]

    Local $v[UBound($a)], $i
    $g_iNextId = 0
    For $i = 0 To UBound($a) - 1
        $v[$i] = _TV_NewNode($a[$i][0])
        If $a[$i][1] < 0 Then $g_root = $v[$i]
    Next
    For $i = 1 To UBound($a) - 1
        AddChild($v[$a[$i][1]], $v[$i])
    Next
    $g_bSaved = False
EndFunc   ;==>_TV_Seed

; The tree from the example shipped with Tree.au3: seven nodes numbered 0 to 6. The selftest needs a tree whose
; numbers it can state, so this one stays small and fixed.
Func _TV_SeedExample()
    $g_iNextId = 0
    $g_root = _TV_NewNode("0")
    Local $c1 = _TV_NewNode("1"), $c2 = _TV_NewNode("2"), $c3 = _TV_NewNode("3")
    Local $c4 = _TV_NewNode("4"), $c5 = _TV_NewNode("5"), $c6 = _TV_NewNode("6")
    AddChild($g_root, $c1)
    AddChild($g_root, $c2)
    AddChild($c1, $c3)
    AddChild($c2, $c4)
    AddChild($c2, $c5)
    AddChild($c2, $c6)
    $g_bSaved = False
EndFunc   ;==>_TV_SeedExample

Func _TV_FindById($oNode, $iId)
    If Not IsObj($oNode) Then Return 0
    If Int($oNode.Id) = $iId Then Return $oNode
    Local $f, $k
    For $k In $oNode.Children
        $f = _TV_FindById($k, $iId)
        If IsObj($f) Then Return $f
    Next
    Return 0
EndFunc   ;==>_TV_FindById

Func _TV_FindParent($oNode, $iId)
    If Not IsObj($oNode) Then Return 0
    Local $f, $k
    For $k In $oNode.Children
        If Int($k.Id) = $iId Then Return $oNode
        $f = _TV_FindParent($k, $iId)
        If IsObj($f) Then Return $f
    Next
    Return 0
EndFunc   ;==>_TV_FindParent

Func _TV_CountTree($oNode)
    If Not IsObj($oNode) Then Return 0
    Local $iSum = 1, $k
    For $k In $oNode.Children
        $iSum += _TV_CountTree($k)
    Next
    Return $iSum
EndFunc   ;==>_TV_CountTree

Func _TV_Detach($oParent, $iChildId)
    If Not IsObj($oParent) Then Return 0
    Local $kids = $oParent.Children, $i, $j = 0
    Local $n = UBound($kids)
    Local $fresh[$n]
    For $i = 0 To $n - 1
        If Int($kids[$i].Id) <> $iChildId Then
            $fresh[$j] = $kids[$i]
            $j += 1
        EndIf
    Next
    ReDim $fresh[$j]
    $oParent.Children = $fresh
    Return $j
EndFunc   ;==>_TV_Detach

; ----------------------------------------------------------------------------------------------------------------------
;  Rows in depth first order: id, parent id, data, depth. The page lays the tree out from these.
; ----------------------------------------------------------------------------------------------------------------------
Func _TV_CollectRows(ByRef $aRows, ByRef $iN)
    ReDim $aRows[16][4]
    $iN = 0
    _TV_Collect($g_root, -1, 0, $aRows, $iN)
EndFunc   ;==>_TV_CollectRows

Func _TV_Collect($oNode, $iParent, $iDepth, ByRef $aRows, ByRef $iN)
    If Not IsObj($oNode) Then Return
    Local $iId = Int($oNode.Id), $k
    _TV_RowAdd($aRows, $iN, $iId, $iParent, String($oNode.Data), $iDepth)
    For $k In $oNode.Children
        _TV_Collect($k, $iId, $iDepth + 1, $aRows, $iN)
    Next
EndFunc   ;==>_TV_Collect

Func _TV_RowAdd(ByRef $a, ByRef $iN, $iId, $iParent, $sData, $iDepth)
    If $iN >= UBound($a) Then ReDim $a[UBound($a) * 2][4]
    $a[$iN][0] = $iId
    $a[$iN][1] = $iParent
    $a[$iN][2] = $sData
    $a[$iN][3] = $iDepth
    $iN += 1
EndFunc   ;==>_TV_RowAdd

Func _TV_RowOfId(ByRef $aRows, $iN, $iId)
    Local $i
    For $i = 0 To $iN - 1
        If Int($aRows[$i][0]) = $iId Then Return $i
    Next
    Return -1
EndFunc   ;==>_TV_RowOfId

; The tests name nodes the way a reader does, so no test has to remember which number a seed happened to give.
Func _TV_IdOfData(ByRef $aRows, $iN, $sData)
    Local $i
    For $i = 0 To $iN - 1
        If String($aRows[$i][2]) = $sData Then Return Int($aRows[$i][0])
    Next
    Return -1
EndFunc   ;==>_TV_IdOfData

Func _TV_MaxDepth(ByRef $aRows, $iN)
    Local $i, $iMax = 0
    For $i = 0 To $iN - 1
        If Int($aRows[$i][3]) > $iMax Then $iMax = Int($aRows[$i][3])
    Next
    Return $iMax
EndFunc   ;==>_TV_MaxDepth

; ----------------------------------------------------------------------------------------------------------------------
;  One JSON payload out, and the page redraws.
; ----------------------------------------------------------------------------------------------------------------------
Func _TV_Push()
    Local $aRows[16][4], $iN = 0, $sOut = ""
    _TV_CollectRows($aRows, $iN)
    Local $s = '{"nodes":' & _TV_JsonRows($aRows, $iN) & _
            ',"ver":"' & $WV2_VERSION & '"' & _
            ',"file":"' & _TV_JsonEsc(_TV_BaseName($g_sData)) & '"' & _
            ',"saved":' & ($g_bSaved ? "1" : "0") & _
            ',"note":"' & _TV_JsonEsc($g_sNote) & '"}'
    If _WV2_ExecuteScript($g_iWV, "TV.render(" & $s & ")", $sOut) = 0 Then
        _TV_Log("push refused: " & _WV2_GetLastErrorMessage())
    EndIf
EndFunc   ;==>_TV_Push

Func _TV_JsonRows(ByRef $aRows, $iN)
    Local $s = "[", $i
    For $i = 0 To $iN - 1
        $s &= ($i ? "," : "") & '{"i":' & $aRows[$i][0] & ',"p":' & $aRows[$i][1] & _
                ',"dep":' & $aRows[$i][3] & ',"d":"' & _TV_JsonEsc($aRows[$i][2]) & '"}'
    Next
    Return $s & "]"
EndFunc   ;==>_TV_JsonRows

Func _TV_JsonEsc($s)
    Local $o = "", $c, $a, $i
    For $i = 1 To StringLen($s)
        $c = StringMid($s, $i, 1)
        $a = Asc($c)
        If $c = '\' Then
            $o &= "\\"
        ElseIf $c = '"' Then
            $o &= '\"'
        ElseIf $a = 8 Then
            $o &= "\b"
        ElseIf $a = 9 Then
            $o &= "\t"
        ElseIf $a = 10 Then
            $o &= "\n"
        ElseIf $a = 12 Then
            $o &= "\f"
        ElseIf $a = 13 Then
            $o &= "\r"
        ElseIf $a < 32 Then
            $o &= "\u00" & StringUpper(StringRight("00" & Hex($a, 2), 2))
        Else
            $o &= $c
        EndIf
    Next
    Return $o
EndFunc   ;==>_TV_JsonEsc

Func _TV_BaseName($s)
    Local $a = StringRegExp($s, "[^\\/]+$", 1)
    Return IsArray($a) ? $a[0] : $s
EndFunc   ;==>_TV_BaseName

; ----------------------------------------------------------------------------------------------------------------------
;  The file is ASCII on purpose: id, parent id, separator, then the data percent-encoded as UTF-8. The root
;  comes first and every node comes after its own parent, so a parent is always a record already read.
;  Ids are kept as they were, which is what lets a reload leave the page pointing at the node it had selected.
; ----------------------------------------------------------------------------------------------------------------------
Func _TV_Save($sFile)
    Local $aRows[16][4], $iN = 0, $i
    _TV_CollectRows($aRows, $iN)
    Local $h = FileOpen($sFile, $FO_OVERWRITE + $FO_CREATEPATH)
    If $h = -1 Then Return 0
    For $i = 0 To $iN - 1
        FileWriteLine($h, $aRows[$i][0] & $TV_SEP & $aRows[$i][1] & $TV_SEP & _TV_PctEnc($aRows[$i][2]))
    Next
    FileClose($h)
    Return 1
EndFunc   ;==>_TV_Save

Func _TV_Load($sFile)
    Local $sTxt = FileRead($sFile)
    If @error Or $sTxt = "" Then Return 0

    Local $aL = StringSplit(StringStripCR($sTxt), @LF, $STR_ENTIRESPLIT)
    Local $aId[$aL[0] + 1], $aPar[$aL[0] + 1], $aDat[$aL[0] + 1]
    Local $n = 0, $iRoot = 0, $iMaxId = 0, $p = 0, $iId = 0, $iParent = 0, $i
    Local $sData = ""

    For $i = 1 To $aL[0]
        If $aL[$i] = "" Then ContinueLoop
        $p = StringSplit($aL[$i], $TV_SEP, $STR_ENTIRESPLIT)
        If $p[0] < 3 Then Return 0
        $iId = Int($p[1])
        $iParent = Int($p[2])
        $sData = _TV_PctDec($p[3])
        If $iId < 1 Then Return 0
        $n += 1
        $aId[$n] = $iId
        $aPar[$n] = $iParent
        $aDat[$n] = $sData
        If $iId > $iMaxId Then $iMaxId = $iId
        If $iParent = -1 Then
            If $iRoot <> 0 Then Return 0
            $iRoot = $n
        ElseIf $iParent = $iId Then
            Return 0
        EndIf
    Next

    If $n = 0 Or $iRoot <> 1 Then Return 0

    ; Nothing is built before the whole file has passed: a refused file leaves the tree that was on screen.
    Local $aById[$iMaxId + 1]
    For $i = 1 To $n
        If $aById[$aId[$i]] <> 0 Then Return 0 ; one id twice is not two nodes
        $aById[$aId[$i]] = $i
        If $aPar[$i] <> -1 Then
            If $aPar[$i] < 1 Or $aPar[$i] > $iMaxId Or $aById[$aPar[$i]] = 0 Then Return 0 ; parent after child
        EndIf
    Next

    Local $aObj[$n + 1]
    $g_root = _TV_NodeWithId($aDat[1], $aId[1])
    $aObj[1] = $g_root
    For $i = 2 To $n
        $aObj[$i] = _TV_NodeWithId($aDat[$i], $aId[$i])
        AddChild($aObj[$aById[$aPar[$i]]], $aObj[$i])
    Next
    Return 1
EndFunc   ;==>_TV_Load

Func _TV_PctEnc($s)
    Local $b = StringToBinary($s, $SB_UTF8)
    Local $n = BinaryLen($b), $by, $o = "", $i
    For $i = 1 To $n
        $by = Dec(StringTrimLeft(BinaryMid($b, $i, 1), 2))
        If ($by >= 65 And $by <= 90) Or ($by >= 97 And $by <= 122) Or ($by >= 48 And $by <= 57) Or _
                $by = 45 Or $by = 46 Or $by = 95 Or $by = 126 Then
            $o &= Chr($by)
        Else
            $o &= "%" & StringUpper(StringRight("00" & Hex($by, 2), 2))
        EndIf
    Next
    Return $o
EndFunc   ;==>_TV_PctEnc

Func _TV_PctDec($s)
    Local $hex = "", $i = 1, $n = StringLen($s), $c, $v
    While $i <= $n
        $c = StringMid($s, $i, 1)
        If $c = "%" And $i + 2 <= $n Then
            $v = StringMid($s, $i + 1, 2)
            If Not StringRegExp($v, "^[0-9A-Fa-f]{2}$") Then
                $hex &= StringRight("00" & Hex(Asc($c), 2), 2)
                $i += 1
            Else
                $hex &= $v
                $i += 3
            EndIf
        Else
            $hex &= StringRight("00" & Hex(Asc($c), 2), 2)
            $i += 1
        EndIf
    WEnd
    Return BinaryToString(Binary("0x" & $hex), $SB_UTF8)
EndFunc   ;==>_TV_PctDec

; ----------------------------------------------------------------------------------------------------------------------
;  --selftest: the model, the wire format and the file, with no window and no browser.
;  Accents are built from code points here, so nothing in this file depends on how the source was saved.
; ----------------------------------------------------------------------------------------------------------------------
Func _TV_SelfTest()
    _AutoItObject_StartUp()
    $g_sData = $g_sDir & "\selftest_tree_data.txt"
    FileDelete($g_sData)
    Local $iPass = 0, $iFail = 0
    Local $aRows[16][4], $iN = 0, $iRow = 0, $n = 0, $p = 0
    Local $sAccent = ChrW(0xE9) & ChrW(0xE8) & ChrW(0xE0) & ChrW(0xE7) & ' <>"\|x'

    ; The data the shipped app starts with, checked before anything else touches the model.
    _TV_Seed()
    _TV_CollectRows($aRows, $iN)
    _TV_Check($iPass, $iFail, "the demo tree is the United States in five levels", _
            $iN = 41 And _TV_CountTree($g_root) = 41 And _TV_MaxDepth($aRows, $iN) = 4 And _
            String($aRows[0][2]) = "United States")
    $n = _TV_FindById($g_root, _TV_IdOfData($aRows, $iN, "Texas"))
    _TV_Check($iPass, $iFail, "Texas really holds its two counties and their two cities", _
            IsObj($n) And String($n.Data) = "Texas" And _TV_CountTree($n) = 5)

    _TV_SeedExample()
    _TV_Check($iPass, $iFail, "the example tree has 7 nodes", _TV_CountTree($g_root) = 7)

    _TV_CollectRows($aRows, $iN)
    _TV_Check($iPass, $iFail, "rows are depth first: root, then a child at depth 1, then a grandchild, then back up", _
            $iN = 7 And Int($aRows[0][1]) = -1 And Int($aRows[1][3]) = 1 And Int($aRows[2][3]) = 2 And _
            Int($aRows[3][3]) = 1 And Int($aRows[2][1]) = 2)

    ; Create
    _TV_Apply("add|2|" & _TV_PctEnc("gamma"))
    _TV_Check($iPass, $iFail, "add hung a child under the node the page named", _TV_CountTree($g_root) = 8)
    _TV_CollectRows($aRows, $iN)
    $iRow = _TV_RowOfId($aRows, $iN, 8)
    _TV_Check($iPass, $iFail, "the new node is gamma, at depth 2, under id 2", $iRow >= 0 And _
            String($aRows[$iRow][2]) = "gamma" And Int($aRows[$iRow][3]) = 2 And Int($aRows[$iRow][1]) = 2)

    ; Read
    $p = _TV_FindParent($g_root, 8)
    $n = _TV_FindById($g_root, 2)
    _TV_Check($iPass, $iFail, "a read back by id finds the node the page named and its data", _
            IsObj($p) And IsObj($n) And Int($p.Id) = 2 And String($n.Data) = "1")

    ; Update
    _TV_Apply("set|8|" & _TV_PctEnc("gammacode"))
    $n = _TV_FindById($g_root, 8)
    _TV_Check($iPass, $iFail, "edit rewrote the data in place", IsObj($n) And String($n.Data) = "gammacode")

    ; Delete, subtree included
    _TV_Apply("del|3|" & _TV_PctEnc(""))
    _TV_Check($iPass, $iFail, "delete took the three children below it as well", _TV_CountTree($g_root) = 4)
    _TV_Check($iPass, $iFail, "the deleted id is gone", Not IsObj(_TV_FindById($g_root, 3)))

    ; Refusals
    _TV_Apply("add|999|" & _TV_PctEnc("x"))
    _TV_Apply("set|999|" & _TV_PctEnc("x"))
    _TV_Apply("del|999|" & _TV_PctEnc(""))
    _TV_Check($iPass, $iFail, "an unknown id is refused and changes nothing", _TV_CountTree($g_root) = 4)

    ; An empty name is a name the user chose
    _TV_Apply("add|1|" & _TV_PctEnc(""))
    _TV_Check($iPass, $iFail, "an empty name is still a node", _TV_CountTree($g_root) = 5)

    ; Round trip through the file
    _TV_Apply("save|0|" & _TV_PctEnc(""))
    _TV_Check($iPass, $iFail, "save marks the tree as saved", $g_bSaved)
    _TV_Apply("new|0|" & _TV_PctEnc(""))
    _TV_Check($iPass, $iFail, "new leaves one root", _TV_CountTree($g_root) = 1)
    _TV_Apply("load|0|" & _TV_PctEnc(""))
    _TV_Check($iPass, $iFail, "reload brought the same node count back", _TV_CountTree($g_root) = 5)
    _TV_CollectRows($aRows, $iN)
    _TV_Check($iPass, $iFail, "the reloaded tree keeps its shape", $iN = 5 And Int($aRows[0][1]) = -1)

    ; Data that is not ASCII, and data that contains the separator itself
    _TV_Apply("set|1|" & _TV_PctEnc($sAccent))
    _TV_Apply("save|0|" & _TV_PctEnc(""))
    _TV_Apply("load|0|" & _TV_PctEnc(""))
    $n = _TV_FindById($g_root, 1)
    _TV_Check($iPass, $iFail, "accents, quotes, a backslash and the separator survive the file", IsObj($n) And _
            String($n.Data) = $sAccent)

    ; A file whose data column is percent-encoded is read back the same way as a message
    _TV_Check($iPass, $iFail, "percent encoding round trips", _TV_PctDec(_TV_PctEnc($sAccent)) = $sAccent)
    _TV_Check($iPass, $iFail, "JSON escaping quotes the dangerous characters", _
            _TV_JsonEsc('a"b\c' & @LF) = 'a\"b\\c\n')

    ; A refused file is told apart from a harness that could not write it
    _TV_Check($iPass, $iFail, "a file with two roots is refused", _TV_LoadText("1|-1|a" & @LF & "2|-1|b") = 0)
    _TV_Check($iPass, $iFail, "a file whose parent is a later record is refused", _TV_LoadText("1|-1|a" & @LF & "2|3|b") = 0)
    _TV_Check($iPass, $iFail, "a file that gives one id twice is refused", _TV_LoadText("1|-1|a" & @LF & "1|1|b") = 0)
    _TV_Check($iPass, $iFail, "a file whose parent id is unknown is refused", _TV_LoadText("1|-1|a" & @LF & "2|9|b") = 0)
    _TV_Check($iPass, $iFail, "a line without the separators is refused", _TV_LoadText("1a") = 0)
    _TV_Check($iPass, $iFail, "a file that does not exist is refused", _TV_Load($g_sDir & "\_no_such_tree.txt") = 0)
    _TV_Check($iPass, $iFail, "a file whose root is not its first record is refused", _TV_LoadText("2|1|b" & @LF & "1|-1|a") = 0)
    _TV_Check($iPass, $iFail, "a saved tree with gaps in its ids comes back identical", _TV_SaveRoundTrip())

    FileDelete($g_sData)
    _TV_Log("passed=" & $iPass & " failed=" & $iFail)
    _AutoItObject_Shutdown()
    If $iFail Then
        Exit 1
    Else
        Exit 0
    EndIf
EndFunc   ;==>_TV_SelfTest

Func _TV_SaveRoundTrip()
    _TV_SeedExample()
    _TV_Apply("del|3|" & _TV_PctEnc(""))
    _TV_Apply("add|2|" & _TV_PctEnc("eight"))
    _TV_Apply("save|0|" & _TV_PctEnc(""))

    Local $aRows[16][4], $iN = 0, $i
    Local $sIds = "", $sIds2 = ""
    _TV_CollectRows($aRows, $iN)
    Local $iBefore = $iN
    For $i = 0 To $iN - 1
        $sIds &= ($i ? "," : "") & $aRows[$i][0]
    Next

    _TV_Apply("load|0|" & _TV_PctEnc(""))
    _TV_CollectRows($aRows, $iN)
    For $i = 0 To $iN - 1
        $sIds2 &= ($i ? "," : "") & $aRows[$i][0]
    Next

    Local $n = _TV_FindById($g_root, 8)
    If $sIds <> "1,2,4,8" Then Return 0
    Return $iN = $iBefore And $sIds = $sIds2 And IsObj($n) And String($n.Data) = "eight"
EndFunc   ;==>_TV_SaveRoundTrip

Func _TV_LoadText($sText)
    Local $sTmp = $g_sDir & "\_selftest_tree.txt"
    Local $h = FileOpen($sTmp, $FO_OVERWRITE + $FO_CREATEPATH)
    If $h = -1 Then
        _TV_Log("harness: " & $sTmp & " could not be written")
        Return 1
    EndIf
    FileWrite($h, $sText)
    FileClose($h)
    Local $b = _TV_Load($sTmp)
    FileDelete($sTmp)
    Return $b
EndFunc   ;==>_TV_LoadText

Func _TV_Check(ByRef $iPass, ByRef $iFail, $sName, $bOk)
    If $bOk Then
        $iPass += 1
    Else
        $iFail += 1
    EndIf
    _TV_Log(($bOk ? "PASS " : "FAIL ") & $sName)
EndFunc   ;==>_TV_Check

; ----------------------------------------------------------------------------------------------------------------------
;  --probe: the page is real, so every number below is read back from the rendered scene, and every operation
;  goes the way a click sends it: postMessage, handler, queue, model, push. The checks compare the page with the
;  model instead of repeating fixed numbers, so changing the demo data cannot quietly break the proof.
; ----------------------------------------------------------------------------------------------------------------------
Func _TV_Probe()
    Local $sOut = "", $aRows[64][4], $iN = 0, $n = 0
    Local $iCount = _TV_CountTree($g_root)
    _TV_CollectRows($aRows, $iN)
    Local $iDepth = _TV_MaxDepth($aRows, $iN) + 1
    Local $iTexas = _TV_IdOfData($aRows, $iN, "Texas")

    _WV2_ExecuteScript($g_iWV, "TV.stats()", $sOut)
    _TV_Log("first render: " & $sOut)
    _TV_Check($g_iProbePass, $g_iProbeFail, "the page drew the demo tree the model holds", _
            _TV_ProbeNum($sOut, '"nodes":') = $iCount And _TV_ProbeNum($sOut, '"depth":') = $iDepth And _
            _TV_ProbeNum($sOut, '"edges":') = $iCount - 1)

    ; Create, the way the panel sends it.
    _TV_ProbeCall("TV.send('add'," & $iTexas & ",'Waco')", "create", '"nodes":', $iCount + 1)
    _TV_CollectRows($aRows, $iN)
    Local $iWaco = _TV_IdOfData($aRows, $iN, "Waco")
    _TV_Check($g_iProbePass, $g_iProbeFail, "the new node is a city of Texas at the city level", $iWaco > 0 And _
            Int($aRows[_TV_RowOfId($aRows, $iN, $iWaco)][1]) = $iTexas And _
            Int($aRows[_TV_RowOfId($aRows, $iN, $iWaco)][3]) = 3)
    _WV2_ExecuteScript($g_iWV, "TV.dataOf(" & $iWaco & ")", $sOut)
    _TV_Log("scene text for the new node: " & $sOut)
    _TV_Check($g_iProbePass, $g_iProbeFail, "the scene shows the new city", StringInStr($sOut, "Waco") > 0)

    ; Update.
    _TV_ProbeCall("TV.send('set'," & $iWaco & ",'Killeen')", "update", '"nodes":', $iCount + 1)
    _WV2_ExecuteScript($g_iWV, "TV.dataOf(" & $iWaco & ")", $sOut)
    _TV_Log("scene text after the rename: " & $sOut)
    _TV_Check($g_iProbePass, $g_iProbeFail, "the scene carries the edited text", _
            StringInStr($sOut, "Killeen") > 0 And StringInStr($sOut, "Waco") = 0)

    ; Delete, subtree included: the state, its two counties, their cities and the one just added.
    $n = _TV_FindById($g_root, $iTexas)
    Local $iSub = IsObj($n) ? _TV_CountTree($n) : 0
    _TV_ProbeCall("TV.send('del'," & $iTexas & ",'')", "delete", '"nodes":', $iCount + 1 - $iSub)
    _TV_CollectRows($aRows, $iN)
    _TV_Check($g_iProbePass, $g_iProbeFail, "Texas and everything under it left both the model and the scene", _
            _TV_IdOfData($aRows, $iN, "Texas") < 0 And _TV_IdOfData($aRows, $iN, "Killeen") < 0 And _
            _TV_IdOfData($aRows, $iN, "Houston") < 0 And _TV_IdOfData($aRows, $iN, "Boston") > 0)

    ; Save.
    _TV_ProbeCall("TV.save()", "save", '"saved":', 1)
    _TV_Check($g_iProbePass, $g_iProbeFail, "the saved file is on disk", FileGetSize($g_sData) > 0)

    ; Accents and the separator itself, sent the way the panel sends them, and checked in the model.
    _TV_ProbeWire()

    ; A click in the scene moves the selection, which is what the panel then points at.
    Local $iClicked = -1, $iSelected = -1
    _WV2_ExecuteScript($g_iWV, "TV.probeClick()", $sOut)
    _TV_Log("scene click: " & $sOut)
    $iClicked = _TV_ProbeNum($sOut, '"clicked":')
    _TV_Pump()
    _TV_Drain()
    _WV2_ExecuteScript($g_iWV, "TV.stats()", $sOut)
    _TV_Log("after a scene click: " & $sOut)
    $iSelected = _TV_ProbeNum($sOut, '"selected":')
    _TV_Check($g_iProbePass, $g_iProbeFail, "a click in the scene selected the node that was clicked", _
            $iClicked > -1 And $iSelected = $iClicked)
    $n = _TV_FindById($g_root, $iClicked)
    _WV2_ExecuteScript($g_iWV, "TV.dataOf(" & $iClicked & ")", $sOut)
    _TV_Log("clicked id " & $iClicked & ", model [" & (IsObj($n) ? String($n.Data) : "") & "], scene " & $sOut)
    _TV_Check($g_iProbePass, $g_iProbeFail, "the scene and the model name the same node as selected", _
            IsObj($n) And StringInStr($sOut, '"' & String($n.Data) & '"') > 0)

    ; Parenthesised: a script that begins with a brace is read as a block, and the block value comes back null.
    _WV2_ExecuteScript($g_iWV, _
            "({errors:TV.errors(),svg:document.getElementById('stage')!==null," & _
            "orbit:TV.orbitOn(),labels:TV.labelsOn(),inited:!!(window.chrome&&window.chrome.webview)})", $sOut)
    _TV_Log("page: " & $sOut)
    _TV_Check($g_iProbePass, $g_iProbeFail, "the page reported no error and runs inside the host", _
            _TV_ProbeNum($sOut, '"errors":') = 0 And StringInStr($sOut, '"inited":true') > 0)

    FileDelete($g_sData)
    _TV_Log("passed=" & $g_iProbePass & " failed=" & $g_iProbeFail)
EndFunc   ;==>_TV_Probe

Func _TV_ProbeCall($sJs, $sLabel, $sKey, $iExpect)
    Local $sOut = ""
    _WV2_ExecuteScript($g_iWV, $sJs, $sOut)
    If Not _TV_Pump() Then
        _TV_Log($sLabel & ": the page message never reached the handler")
        $g_iProbeFail += 1
        Return
    EndIf
    _TV_Drain()
    _WV2_ExecuteScript($g_iWV, "TV.stats()", $sOut)
    _TV_Log($sLabel & ": " & $sOut)
    _TV_Check($g_iProbePass, $g_iProbeFail, $sLabel & " reached the page", _TV_ProbeNum($sOut, $sKey) = $iExpect)
EndFunc   ;==>_TV_ProbeCall

; The page answers as an object, so a field is read by name out of the JSON text instead of by position.
Func _TV_ProbeNum($sJson, $sKey)
    Local $i = StringInStr($sJson, $sKey)
    If $i = 0 Then Return -1
    Local $a = StringRegExp(StringMid($sJson, $i + StringLen($sKey)), '^(-?[0-9]+)', 2)
    If Not IsArray($a) Then Return -1
    Return Int($a[0])
EndFunc   ;==>_TV_ProbeNum

; The two characters a naive wire format loses: a non-ASCII letter and the separator. They are made from code
; points, so this does not depend on how this source file was saved.
Func _TV_ProbeWire()
    Local $sOut = ""
    _WV2_ExecuteScript($g_iWV, "TV.send('add',1,String.fromCharCode(233,232,224,231)+'|ok')", $sOut)
    If Not _TV_Pump() Then
        _TV_Log("wire: the page message never reached the handler")
        $g_iProbeFail += 1
        Return
    EndIf
    _TV_Drain()

    Local $aRows[16][4], $iN = 0, $i
    _TV_CollectRows($aRows, $iN)
    Local $sData = ""
    For $i = 0 To $iN - 1
        If Int($aRows[$i][0]) = $g_iNextId Then $sData = String($aRows[$i][2])
    Next
    _TV_Log("wire: the model now holds [" & $sData & "]")
    _TV_Check($g_iProbePass, $g_iProbeFail, "accents and the separator come back intact", _
            $sData = ChrW(0xE9) & ChrW(0xE8) & ChrW(0xE0) & ChrW(0xE7) & "|ok")
EndFunc   ;==>_TV_ProbeWire

; ----------------------------------------------------------------------------------------------------------------------
;  --shot: the runtime itself writes the PNG of the webview, so the picture is what the control really drew,
;  not a screen grab of whatever happened to be on top of the window.
; ----------------------------------------------------------------------------------------------------------------------
Func _TV_Shot()
    Local $sOut = "", $sFile = $g_sDir & "\tree_viewer.png"
    FileDelete($sFile)

    ; The pop-in and the camera easing are animations, so a picture taken too early shows a tree half built.
    ; Looked at from above, each level is its own ring; from the side, the levels stack and the labels collide.
    _WV2_ExecuteScript($g_iWV, "TV.pose(0.45,0.80,1)", $sOut)
    _TV_Log("pose: " & $sOut)
    _WV2_ExecuteScript($g_iWV, "TV.fit()", $sOut)
    _TV_Log("fit: " & $sOut)

    ; The line under the stats is what a reader of the picture sees first, so it says what the tree is.
    _TV_Note("Demo tree: the United States, its regions, states, counties and cities. Drag to orbit, click a node.")
    _TV_Push()
    _TV_Wait(3500)

    _WV2_ExecuteScript($g_iWV, "TV.stats()", $sOut)
    _TV_Log("scene at capture: " & $sOut)
    If _WV2_CapturePreview($g_iWV, $sFile) Then
        _TV_Log("wrote " & $sFile & ", " & FileGetSize($sFile) & " bytes")
        $g_iProbePass += 1
    Else
        _TV_Log("FAIL the runtime could not capture the page: " & _WV2_GetLastErrorMessage())
        $g_iProbeFail += 1
    EndIf

    _TV_Log("passed=" & $g_iProbePass & " failed=" & $g_iProbeFail)
EndFunc   ;==>_TV_Shot

; Waiting with the loop still turning, because Sleep alone does not pump the queue.
Func _TV_Wait($iMs)
    Local $t = TimerInit()
    While TimerDiff($t) < $iMs
        GUIGetMsg(1)
        _WV2_DispatchEvents($g_iWV)
        Sleep(10)
    WEnd
EndFunc   ;==>_TV_Wait

; The pump the real loop uses, bounded, so a page that stays silent is a logged line and not a hung test.
Func _TV_Pump()
    Local $i
    For $i = 1 To 200
        GUIGetMsg(1)
        _WV2_DispatchEvents($g_iWV)
        If $g_iPend > 0 Then Return True
        Sleep(10)
    Next
    Return False
EndFunc   ;==>_TV_Pump
