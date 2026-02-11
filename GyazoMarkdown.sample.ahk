#Requires AutoHotkey v2.0
; ==============================================================================
; Gyazo URL Converter / OCR
; ==============================================================================

PS_SCRIPT := "C:\Path\To\Your\Scripts\gyazo_gemini_ocr.ps1"
IS_RUNNING := false

OnClipboardChange(ProcessGyazoUrl)

ProcessGyazoUrl(DataType) {
    global IS_RUNNING
    static lastProcessed := ""

    if (DataType != 1 || IS_RUNNING)
        return

    clip := A_Clipboard
    if (clip = lastProcessed)
        return

    ; Gyazo URL の判定 (32文字のハッシュ)
    if RegExMatch(clip, "i)^https?://gyazo\.com/([0-9a-f]{32})(?:[/?#].*)?$", &match) {
        
        ; --- 条件分岐 ---
        
        ; 1. VS Code が起動している場合 (最優先)
        if WinExist("ahk_exe Code.exe") {
            IS_RUNNING := true
            
            ; URLを直接書き換え (i.gyazo.com + .png 形式)
            directImg := RegExReplace(clip, "i)gyazo\.com", "i.gyazo.com")
            if !RegExMatch(directImg, "\.png$")
                directImg .= ".png"
                
            newClip := "[![Image from Gyazo](" directImg ")](" directImg ")"
            
            A_Clipboard := newClip
            lastProcessed := newClip
            
            TrayTip "VS Code Mode", "Markdown画像リンクに変換しました", 1
            IS_RUNNING := false
        }
        
        ; 2. Obsidian のみが起動している場合 (Gemini OCR を実行)
        else if WinExist("ahk_exe Obsidian.exe") {
            IS_RUNNING := true
            ToolTip "Obsidian 用に OCR 実行中..."
            
            cmd := 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' PS_SCRIPT '"'

            try {
                RunWait(cmd, , "Hide")
                lastProcessed := A_Clipboard
                TrayTip "Obsidian Mode", "Obsidianに追記しました", 1
            } catch Error as e {
                TrayTip "Error", "PowerShell実行失敗: " e.Message, 3
            }

            IS_RUNNING := false
            ToolTip()
        }
    }
}