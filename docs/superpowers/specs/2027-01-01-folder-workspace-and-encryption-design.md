# MDHub 資料夾工作區與筆記加解密設計規格書

**日期：** 2027-01-01  
**目標平台：** macOS 14.0+（SwiftUI + AppKit + WebKit + CryptoKit + CommonCrypto）  
**專案路徑：** `/Users/bellergy/.gemini/antigravity/worktrees/mdhub/file_browser_encryption`

---

## 1. 背景與動機（Intent & Why）

使用者平時以多層子資料夾管理 Markdown 工作與個人筆記，並搭配 MDHub 進行日常 Markdown 編輯與 `.docx` / `.xlsx` / `.pdf` 格式轉換。過去使用者在 VS Code 開啟整份筆記資料夾，並透過 `RushFrisby.Encryptor 0.3.1`（`encryptfile`）擴充套件對機密筆記加解密；然而安全審計發現該套件存在兩類嚴重缺陷：

1. **密碼學過時且缺乏驗證**：使用無完整性保護的 `AES-256-CBC`、全域寫死固定 `'salt'`、僅 `10,000` 次 `PBKDF2`、允許空密碼、錯誤密碼有 `0.34%` 機率靜默輸出亂碼並在存檔後永久損毀密文，且 `iv:hex` 格式無版本標頭、遇 UTF-8 BOM 即損壞。
2. **明文在磁碟與編輯器各處留底**：僅替換編輯器 buffer 而非直接管理加密檔生命週期，導致明文殘留於編輯器 Local History、Undo 堆疊、Hot Exit 備份，以及先存明文再加密所產生的檔案系統／雲端／版本歷史紀錄。

本設計將「**開啟資料夾並瀏覽子資料夾與檔案**」與「**通過安檢等級的零明文留底筆記加解密**」整合進 MDHub，取代 VS Code + `encryptfile` 工作流，同時完整保留 MDHub 現有的單檔開啟與 Word / Excel / PDF 匯入匯出體驗。

---

## 2. 目標、非目標與反目標（Goals, Non-Goals & Anti-Goals）

### 目標（Goals）
- **單視窗筆記工作區與單檔模式並存**：
  - 支援 `Open Folder…`（`⌥⌘O`）開啟筆記根目錄，在同一個視窗左側邊欄提供「**檔案（Files）** / **大綱（Outline）**」分頁切換。
  - 點選檔案樹中的 Markdown / 純文字 / 加密筆記時，**直接在同一個視窗內切換當前編輯文件**（不無限開新視窗）。
  - 完整保留雙擊單一 `.md` / `.txt` / `.mdenc` 開檔、`⌘N` 新增筆記、`⌘O` 開啟單檔的原先習慣；單檔視窗亦可隨時開啟資料夾直接升級為工作區視窗。
  - 開啟資料夾後自動取得並保存該根目錄的 macOS Sandbox Security-Scoped Bookmark，資料夾內的相對路徑本地圖片立即可於編輯器與預覽載入，無須額外手動點擊授權橫幅。
- **檔案樹瀏覽與基本管理**：
  - 顯示多層子資料夾與非隱藏檔案，並即時反映外部 Finder / Git 的檔案增刪與改名。
  - 右鍵選單與工具按鈕支援：新增一般筆記、**直接新增加密筆記**、新增子資料夾、重新命名、移至垃圾桶、對既有筆記加密／永久解除加密／變更密碼、在 Finder 中顯示。
  - 點擊資料夾內的 `.docx` / `.xlsx` 可直接觸發 MDHub 既有匯入轉換面板；其他非文字二進位檔（如 `.pdf`、圖片）支援雙擊或右鍵以系統預設程式開啟。
- **通過安檢標準的筆記加解密（`.mdenc`）**：
  - 僅針對 MDHub 內讀寫的 Markdown／純文字筆記，確保 **100% 明文永不落入磁碟**。
  - 使用 `CryptoKit` **`AES-256-GCM`**（帶 128-bit 驗證標籤與檔頭 AAD 綁定）＋ `CommonCrypto` **`PBKDF2-HMAC-SHA256`（`600,000` 次迭代）** ＋ 每檔獨立 `32-byte` CSPRNG 隨機 Salt ＋ 每次存檔全新 `12-byte` CSPRNG 隨機 Nonce。
  - 強制非空密碼與二次輸入確認；密碼錯誤或密文遭竄改 1 bit 均 **100% 明確報錯攔截**，絕不覆寫原檔。
  - 支援直接新建 `.mdenc`（從建檔第一秒落入磁碟即為密文）。
  - 上鎖、切換檔案或關閉視窗時，徹底清空編輯器 `NSTextView` `UndoManager` 堆疊、編輯器字串與 `WKWebView` 預覽 DOM；支援手動上鎖、閒置逾時自動上鎖、以及系統休眠／螢幕鎖定自動上鎖。

### 非目標（Non-Goals）
- **不對外部二進位檔案（`.docx`、`.xlsx`、`.pdf`、獨立圖片檔）加解密**：外部應用程式必須讀取磁碟明文才能開啟，會重新引入硬碟明文留底風險（使用者已明確排除；若筆記需附帶機密圖片，可透過 Base64 Data URI 內嵌於加密筆記內一併保護）。
- **不相容 `RushFrisby.Encryptor 0.3.1` 舊格式**：舊檔由使用者先於 VS Code 解密後，再於 MDHub 重新加密，徹底切斷弱密碼學格式。
- **不將密碼寫入 macOS Keychain、Touch ID 或 `UserDefaults`**：密碼僅於使用者輸入當下衍生金鑰，原始密碼字串隨即清零。
- **不做單一明文檔內的局部段落加密（Inline Snippet Encryption）**：以整份 `.mdenc` 筆記為加密單位。
- **單一視窗不同時掛載多個根資料夾**（多份筆記庫可開多個工作區視窗或 macOS 原生視窗分頁）。*(我方決定)*

### 反目標（Anti-Goals）
- **絕不將加密筆記的明文寫入磁碟任何角落**：包含暫存檔、`~/Library/Autosave Information`、`/.DocumentRevisions-V100`、`~/Library/Saved Application State`、`UserDefaults`、`@SceneStorage` 或日誌。
- **絕不在上鎖或切換離開加密筆記後保留 Undo 紀錄或預覽 HTML DOM**。
- **絕不在解密失敗時靜默替換編輯器內容或覆寫磁碟密文**。
- **絕不在將既有明文檔轉為 `.mdenc` 時把原明文檔丟進 `~/.Trash`**（否則垃圾桶內仍留有一份明文複本；必須在密文寫入並驗證成功後直接 `removeItem` 刪除原明文項目）。*(我方決定)*

---

## 3. 系統限制與環境約束（Constraints）

- **作業系統與沙盒**：macOS 14.0+，啟用 App Sandbox（`com.apple.security.app-sandbox`、`user-selected.read-write`、`bookmarks.app-scope`）與 Hardened Runtime。
- **零外部第三方套件依賴**：僅使用 Apple 原生框架（`SwiftUI`、`AppKit`、`WebKit`、`CryptoKit`、`CommonCrypto`、`Security`、`UniformTypeIdentifiers`）與專案內建離線 JS/CSS 資源。
- **建置工具**：維持標準 `MDHub.xcodeproj`（每次 Release build 成功後須依專案規範執行 `ditto DerivedData/Build/Products/Release/MDHub.app /Applications/MDHub.app`）。
- **既有安全防護相容性**：必須完整保留 `PreviewController`、`LocalImageSchemeHandler`、`DOMPurify` 等既有預覽安全隔離機制。

---

## 4. 評估過的架構方案（Approaches Considered）

1. **架構一：統一 `WorkspaceSession` 視窗架構（已選定）**
   - 以自建的 `@MainActor WorkspaceSession` 與 `WorkspaceWindowManager`（搭配 `NSApplicationDelegateAdaptor` 處理 Finder 開檔、選單指令與視窗生命週期）取代綁死單一檔案的 SwiftUI `DocumentGroup`。每個視窗皆為一個 `WorkspaceSession`，可處於「單檔模式」或「資料夾工作區模式」，並可原地無縫切換。
   - *優點*：完全脫離 `NSDocument` 背景自動快照（`Autosave Information`、`/.DocumentRevisions-V100`）與 `FileDocument` 值型別結構複本，從根源杜絕明文被系統偷偷落盤；單檔與資料夾共用單一讀寫與上鎖管線，且單檔視窗可直接原地展開資料夾樹。
   - *取捨*：需自行實作 `File` 選單（`New / Open / Open Folder / Open Recent / Save / Save As`）與未存檔關閉提示，並捨棄 `NSDocument` 原生標題列的「瀏覽歷史版本（Revert To…）」介面。

2. **架構二：雙場景並存（保留 `DocumentGroup` 管一般單檔 ＋ 新增 `WindowGroup` 管資料夾與加密檔）**
   - 一般未加密單檔維持走 `DocumentGroup`，開啟資料夾或 `.mdenc` 時另開 `Workspace` 視窗，共用抽離後的編輯／預覽視圖。
   - *取捨*：程式內需同時維護 `FileDocument` 與 `WorkspaceSession` 兩套生命週期與匯入銜接；在一般單檔視窗將檔案轉為加密檔或開啟所在資料夾時必須關窗重開，且加密前已被 `NSDocument` 寫入系統版本庫。

3. **架構三：在現有 `DocumentGroup` 內覆蓋 `fileURL` 狀態（已排除）**
   - *排除原因*：`DocumentGroup` 的 `file.fileURL` 為唯讀綁定單一 `NSDocument`，強行在視窗內切換其他檔案會導致標題列代理圖示與系統存檔目標錯亂，且 `FileDocument` 每次按鍵都會在 `NSDocument` Undo 堆疊複製明文結構，違反零留底要求。

**選定架構一的理由**：最徹底滿足安檢「明文零留底」的核心訴求，同時提供如 VS Code 般流暢的單視窗切換體驗與單一可維護的程式碼路徑。

---

## 5. 詳細設計（Detailed Design）

### 5.1 模組結構總覽

```text
MDHub/
├── App/
│   ├── MDHubApp.swift                  # App 進入點、AppDelegate 轉接、Menu Commands、Settings Scene
│   ├── WorkspaceWindowManager.swift    # [新增] 管理 NSWindowController 視窗建立、分頁偏好、Finder 開檔路由、系統休眠/鎖屏廣播
│   ├── WorkspaceSession.swift          # [新增] 單一視窗的核心狀態（單檔/資料夾模式、當前檔案、Dirty 狀態、自動上鎖計時器）
│   ├── ContentView.swift               # 調整為綁定 WorkspaceSession，整合側邊欄切換、編輯器、預覽與上鎖畫面
│   ├── WorkspaceSidebarView.swift      # [新增] 左側邊欄容器：切換 [檔案 | 大綱] 分頁（無資料夾時顯示大綱與開啟資料夾入口）
│   ├── FolderTreeView.swift            # [新增] 階層式檔案樹 UI、右鍵選單、內聯或彈窗新增/改名互動
│   ├── EncryptedNoteSheets.swift       # [新增] 加密解鎖視圖（Lock Screen）與設密碼/改密碼/永久解密確認 Sheet
│   ├── SidebarTOCView.swift            # 既有 TOC 元件（移除固定頂部標題列以嵌入分頁容器）
│   ├── FocusedDocumentCommands.swift   # 擴充 File / View / Security 選單指令與快捷鍵
│   └── WindowTabbingConfigurator.swift # 既有視窗分頁設定器
├── Workspace/
│   └── FolderTreeController.swift      # [新增] 非同步/按需展開目錄樹、隱藏檔過濾、DispatchSource 目錄變更監聽
├── Document/
│   ├── UTType+Markdown.swift           # 擴充 .mdenc (com.mdhub.encrypted-markdown) 及可編輯文字副檔名判斷
│   ├── MarkdownDocument.swift          # 保留純靜態讀寫輔助 (NSFileCoordinator UTF-8 載入與原子寫入) 及預設範本
│   ├── EncryptedNoteCodec.swift        # [新增] MDHUBENC V1 加解密封裝格式、PBKDF2-HMAC-SHA256、AES-256-GCM AAD 驗證
│   ├── SecureKeyBuffer.swift           # [新增] 非 CoW 原始記憶體金鑰容器（支援 memset_s 主動清零）與 UnlockedKeyStore
│   └── TOCHeadingExtractor.swift       # 既有標題解析器
├── Editor/                             # 擴充 EditorActionBridge 支援 resetUndoAndClear() 與捲動位置重置
├── Preview/                            # 擴充 PreviewController 支援 clearConfidentialContent() 立即清空預覽 DOM；LocalImageSchemeHandler 納入當前工作區根目錄
├── Import/                             # 擴充 DocxImporter / ExcelImporter 支援直接傳入檔案 URL 並透過 WorkspaceWindowManager 開啟結果
├── Export/                             # 加密筆記匯出 PDF / DOCX 前加入未加密落地警示確認
└── Settings/                           # AppSettings 擴充最近開啟資料夾 Bookmark、自動上鎖時間與切換檔案立即上鎖選項
```

---

### 5.2 `.mdenc` 加密格式與密碼學規格（`EncryptedNoteCodec` & `SecureKeyBuffer`）

#### 1. 檔案類型與系統註冊
- 副檔名：**`.mdenc`**（使用者確認採用獨立副檔名）。
- `Info.plist` 新增 `UTExportedTypeDeclarations`：
  - `UTTypeIdentifier`：`com.mdhub.encrypted-markdown`
  - `UTTypeDescription`：`MDHub Encrypted Markdown Note`
  - `UTTypeConformsTo`：`["public.data"]` *(我方決定：刻意不繼承 `public.plain-text`，避免 macOS Spotlight 純文字索引器嘗試解析檔案)*
  - `public.filename-extension`：`["mdenc"]`
- `Info.plist` `CFBundleDocumentTypes` 新增 `MDHub Encrypted Note`（`CFBundleTypeRole = Editor`、`LSHandlerRank = Owner`），Finder 雙擊 `.mdenc` 直接以 MDHub 開啟。*(我方決定：不在 `CFBundleDocumentTypes` 註冊 `public.folder`，避免干擾 Finder 資料夾關聯，資料夾統一由選單／按鈕／Open Panel 開啟。)*

#### 2. 磁碟封裝格式（ASCII-Armored Envelope + Binary Authenticated Payload）*(我方決定)*
為同時兼顧「Git / 跨平台同步不受 UTF-8 BOM 與 CRLF 換行破壞」（解決審計報告第 4 點）與「嚴格二進位版本標頭」，磁碟檔案採用 ASCII 裝甲包裹二進位負載：

```text
-----BEGIN MDHUB ENCRYPTED NOTE-----
<Base64 編碼資料，每 76 字元換行>
-----END MDHUB ENCRYPTED NOTE-----
```

解析前先剔除檔案開頭可能被外部工具插入的 UTF-8 BOM（`0xEF 0xBB 0xBF`）與首尾空白字元，驗證起訖標記後解碼 Base64，得到以下二進位結構（總長度至少 `76 bytes`）：

| 位元組範圍 | 長度 | 欄位名稱 | 內容規範 |
|---|---|---|---|
| `0..<8` | 8 B | `magic` | 固定 ASCII `"MDHUBENC"` (`4D 44 48 55 42 45 4E 43`) |
| `8..<9` | 1 B | `version` | `0x01`（若遇未知版本，明確提示需更新 MDHub） |
| `9..<10` | 1 B | `kdfAlgorithm` | `0x01` = `PBKDF2-HMAC-SHA256` |
| `10..<11` | 1 B | `cipherAlgorithm` | `0x01` = `AES-256-GCM` |
| `11..<12` | 1 B | `flags` | `0x00`（保留欄位，V1 必須為 `0`） |
| `12..<16` | 4 B | `kdfIterations` | Big-endian `UInt32`，V1 預設寫入 `600_000`（解析時拒絕 `< 600_000` 或 `> 10_000_000` 的異常值以防降級或 DoS） |
| `16..<48` | 32 B | `salt` | `SecRandomCopyBytes` 產生之 `32-byte` 密碼學隨機鹽值 |
| `48..<60` | 12 B | `nonce` | `SecRandomCopyBytes` 產生之 `12-byte` AES-GCM Nonce |
| `60..<(N-16)` | 變動 | `ciphertext` | UTF-8 明文經 AES-256-GCM 加密後之密文 |
| `(N-16)..<N` | 16 B | `tag` | AES-256-GCM `128-bit` 完整性驗證標籤 |

- **標頭完整性綁定（AAD）**：將前 `48 bytes`（`magic` + `version` + `kdfAlgorithm` + `cipherAlgorithm` + `flags` + `kdfIterations` + `salt`）作為 `AES.GCM.seal` / `AES.GCM.open` 的 `authenticating`（Associated Authenticated Data）。任何針對版本號、迭代次數或鹽值的竄改都會使 GCM 驗證直接失敗。
- **背景執行緒 KDF**：`600,000` 次 `CCKeyDerivationPBKDF` 在 Apple Silicon 約需 80–160 ms，解鎖與首次加密時於背景 Task 執行並顯示短暫載入狀態，不阻塞主執行緒 UI。

#### 3. 密碼規則與記憶體金鑰管理（`SecureKeyBuffer` & `UnlockedKeyStore`）*(我方決定)*
- **禁止空密碼**：設定密碼或變更密碼時，`password.isEmpty`（注意：保留使用者刻意輸入的空白字元 passphrase，但不允許長度為 0 的空字串）與兩次輸入不一致皆禁止送出。
- **不留存原始密碼**：使用者輸入密碼並完成 `CCKeyDerivationPBKDF` 衍生出 `32-byte` 金鑰後，立即將暫存密碼的 UTF-8 byte buffer 清零；記憶體中僅保存衍生後的 `SecureKeyBuffer`（封裝以 `UnsafeMutableRawPointer.allocate` 配置的 32 bytes，避免 Swift `Data` Copy-on-Write 散落複本，並於 `zeroize()` 與 `deinit` 呼叫 `memset_s` 強制清零）連同該檔的 `salt` 與 `iterations`。
- **存檔時的 Nonce 更新**：在已解鎖工作階段中每次執行存檔（`⌘S` 或切換檔案自動存檔），重用記憶體中的 `SecureKeyBuffer` 與該檔 `salt`，但**每次皆重新產生全新的 `12-byte` CSPRNG Nonce** 封裝寫出（耗時 `< 1 ms`，確保每次存檔無延遲且絕不重複使用 `(Key, Nonce)` 配對）；當執行「新增加密筆記」、「將明文檔加密」或「變更密碼」時，則同時產生全新的 `32-byte` Salt 與 `12-byte` Nonce。

---

### 5.3 零明文留底與自動上鎖生命週期

1. **四種建立與轉換路徑**：
   - **直接新增加密筆記（`New Encrypted Note…`，`⌥⌘N` 或檔案樹右鍵）**：
     - 先彈出 Sheet 讓使用者指定檔名（預設所在資料夾下 `Untitled.mdenc`，若在無資料夾單檔視窗則透過 `NSSavePanel` 選擇 `.mdenc` 路徑）並設定密碼（含二次確認）。
     - 立即在磁碟以原子寫入（`.atomic` + `NSFileCoordinator`）建立初始內容加密後的 `.mdenc` 檔，再載入編輯器進入已解鎖狀態。**從第 0 秒起磁碟上從未出現過任何明文檔**。
   - **將既有明文筆記轉為加密檔（`Encrypt Note…`）**：
     - 彈出設定密碼 Sheet，並顯示明確提示：「*此檔案將加密為 `<檔名>.mdenc` 並直接刪除原明文檔。若原檔曾同步至 Git、iCloud 或 Time Machine，外部備份中可能仍存有歷史明文紀錄。*」
     - 若同目錄已存在同名 `<檔名>.mdenc`，阻止操作並提示改名，絕不靜默覆寫。
     - 先將當前最新文字加密並原子寫入 `<檔名>.mdenc`，讀回驗證可成功解密後，呼叫 `FileManager.default.removeItem(at: oldPlaintextURL)` **直接移除原明文檔（不進垃圾桶）**，清空編輯器舊 Undo 堆疊，並將 `activeFileURL` 無縫切換至新 `.mdenc`。
   - **變更密碼（`Change Password…`）**：
     - 要求輸入「目前密碼」驗證通過後，加上「新密碼」與「確認新密碼」；產生全新 `32-byte` Salt 與 `12-byte` Nonce 重新封裝並原子覆寫原 `.mdenc` 檔，更新記憶體 `SecureKeyBuffer`。
   - **永久解除加密（`Remove Encryption…`）**：
     - 要求重新輸入該檔密碼確認身分，並顯示警告：「*解除加密後將把明文寫入硬碟 `<檔名>.md` 並刪除 `.mdenc` 加密檔。*」
     - 檢查 `<檔名>.md` 無命名衝突後，原子寫入明文檔、刪除 `.mdenc`、銷毀 `UnlockedKeyStore` 中該檔金鑰，並切換 `activeFileURL` 至 `<檔名>.md`。

2. **上鎖與編輯器／預覽清場（Lock & Sanitize）**：
   - 當執行「上鎖」或「切換離開當前加密檔」時，依序執行：
     1. 若當前已解鎖的 `.mdenc` 有未存修改（`isDirty == true`），先自動加密並原子寫回磁碟（若寫入失敗則中止切換／關閉並彈出錯誤警告，確保不丟資料）。
     2. 呼叫 `editorBridge.resetConfidentialState()`：將 `HighlightingTextView.string` 設為空字串、呼叫 `textView.undoManager?.removeAllActions()` **徹底清空 Undo/Redo 堆疊**（防止 `⌘Z` 還原明文）、關閉並重置 `NSTextFinder` 搜尋列狀態。
     3. 呼叫 `previewController.clearConfidentialContent()`：立即取消任何排程中的 debounce render task，並透過 JS 將 `#toc` 與 `#content` DOM 清空（不等下一次渲染）。
     4. 若為「上鎖」（而非同工作階段內暫時切換），立即呼叫 `UnlockedKeyStore` 對該檔（或全視窗所有檔案）的 `SecureKeyBuffer` 執行 `zeroize()` 並移除。

3. **自動上鎖觸發條件**：
   - **手動上鎖**：工具列鎖頭按鈕、選單 `File > Lock Encrypted Note`（`⌃⌘L`）、或檔案樹右鍵 `Lock Note`。
   - **視窗閒置逾時**：每個 `WorkspaceSession` 維護最後互動時間（打字、捲動、點擊、切換檔案皆重置計時）。預設閒置 **`10` 分鐘**自動將該視窗所有已解鎖金鑰清零並將當前開啟的 `.mdenc` 切回上鎖畫面（偏好設定 `Preferences > General` 可選：`1 分鐘`、`5 分鐘`、`10 分鐘`、`30 分鐘`）。*(我方決定具體檔位)*
   - **切換檔案時上鎖選項**：預設同視窗工作階段內切換筆記時暫留記憶體金鑰（方便兩篇筆記對照閱讀，硬碟仍為密文且編輯器 Undo 已清空）；`Preferences > General` 提供 `Lock encrypted notes immediately when switching files` 開關（預設關閉）。
   - **系統休眠／螢幕鎖定／程式結束**：`WorkspaceWindowManager` 監聽 `NSWorkspace.willSleepNotification`、`NSWorkspace.screensDidSleepNotification`、`DistributedNotificationCenter` `"com.apple.screenIsLocked"` 與 `NSApplication.willTerminateNotification`，觸發時**立即將所有視窗未存修改加密寫回並全數上鎖清零**。
   - **停用視窗狀態快照**：凡開啟過 `.mdenc` 或處於工作區管理下的 `NSWindow`，一律設定 `window.isRestorable = false`，防止 macOS 將視窗畫面或狀態快照寫入 `~/Library/Saved Application State/`。*(我方決定)*

4. **匯出防護** *(我方決定)*：
   - 當處於 `.mdenc` **未解鎖**狀態時，停用 `Export as PDF…`、`Export as Word (.docx)…`、`Import`（取代／附加至當前文件）、`Find` 與 `Document Info`。
   - 當處於 `.mdenc` **已解鎖**狀態時，點擊匯出 PDF 或 Word 前先跳出確認對話框提醒：「*匯出的 PDF / Word 檔案將不會加密，會以明文儲存於磁碟。確定要繼續匯出嗎？*」，確認後才進入匯出面板。

---

### 5.4 統一視窗與工作區架構（`WorkspaceWindowManager` & `WorkspaceSession`）

#### 1. 視窗建立與 Finder 路由（`WorkspaceWindowManager`）*(我方決定)*
- 使用 `@NSApplicationDelegateAdaptor(MDHubAppDelegate.self)` 搭配單例 `@MainActor WorkspaceWindowManager` 管理所有文件／工作區 `NSWindowController`：
  - **冷啟動無外部開檔請求時**：在 `applicationDidFinishLaunching` 若尚未因 `application(_:open:)` 建立任何視窗，預設開啟一個全新的未命名單檔視窗（填入 `MarkdownDocument.defaultTemplate`，維持與現有版本一致的啟動體驗）。
  - **Finder 雙擊或拖入檔案／資料夾（`application(_:open: [URL])`）**：
    - 若目標 `URL` 為資料夾：若已有開啟同一根目錄的工作區視窗，直接喚醒該視窗；否則開啟新的資料夾工作區視窗（若當下唯一視窗為剛啟動且未修改過的空白預設視窗，則直接重用該視窗載入資料夾，避免多出無用空白視窗）。
    - 若目標 `URL` 為檔案（`.md` / `.txt` / `.mdenc`）：若該檔已在某個視窗開啟（或位於某個已開啟的資料夾工作區內），喚醒該視窗並選取該檔；否則重用乾淨未修改的初始視窗或依 `settings.windowTabbingPreference` 建立新視窗／原生分頁開啟。
  - **NSWindow 屬性同步**：`WorkspaceSession` 狀態變更時同步更新 `window.title`、`window.representedURL`（未解鎖或未命名的檔案設為當前檔案 URL 或 `nil`）與 `window.isDocumentEdited`（小圓點髒標記），並套用 `WindowTabbingConfigurator`。

#### 2. 兩種視窗模式與無縫轉換
- **單檔模式（`rootFolderURL == nil`）**：
  - 行為如同傳統單一文件編輯器。左側邊欄預設收合；展開邊欄（`⌃⌘S`）時顯示當前文件的 `Table of Contents` 大綱，並在邊欄頂部提供精簡的 `Open Folder…`（若當前檔案已存檔，亦提供 `Open Containing Folder` 一鍵展開所在目錄）按鈕。*(我方決定)*
- **資料夾工作區模式（`rootFolderURL != nil`）**：
  - 開啟資料夾時自動將該資料夾透過 Security-Scoped Bookmark 寫入 `AppSettings`（新增最近工作區清單 `recentWorkspaceFolders`，上限 10 筆，供 `File > Open Recent Folder` 快速重開），並啟動 `startAccessingSecurityScopedResource()` 直至視窗關閉或切換根目錄。
  - `LocalImageSchemeHandler` 與 `InlineImageController` 的允許根目錄自動包含當前視窗的 `rootFolderURL`，因此資料夾樹內所有本地圖片皆可直接渲染，不再跳出授權提示橫幅。
  - 開啟資料夾時自動展開左側邊欄並切換至「**檔案（Files）**」分頁；若開啟資料夾當下視窗內已有屬於該資料夾底下的開啟中檔案，則保持該檔開啟並在檔案樹中自動展開定位至該檔；否則若該資料夾尚未選取檔案，右側顯示乾淨的工作區空狀態畫面（提供「新增筆記」、「新增加密筆記」快捷按鈕，或由左側點選檔案）。

#### 3. 存檔與關閉規則 *(我方決定)*
- **`⌘S`（Save）**：
  - 已綁定磁碟路徑的檔案：立即以 `NSFileCoordinator` + `.atomic` 寫回（`.md`/`.txt` 寫 UTF-8，`.mdenc` 以全新隨機 Nonce 加密寫回），清除 `isDirty`。
  - 尚未存檔的未命名一般筆記（`activeFileURL == nil`）：彈出 `NSSavePanel`（預設 `.md`）存檔並綁定路徑。
- **`⇧⌘S`（Save As…）**：
  - 一般筆記另存為新 `.md` / `.txt` 路徑；已解鎖的 `.mdenc` 另存為新 `.mdenc` 路徑（沿用當前會話的 `SecureKeyBuffer` 與對應 `salt` / `iterations`，並重新產生全新 `12-byte` CSPRNG Nonce 封裝寫出，確保不需在記憶體留存原始密碼也能以原密碼正常解開新檔）。
- **在檔案樹點擊切換至其他檔案時**：
  - 若當前為已綁定磁碟路徑且 `isDirty == true` 的檔案（含一般檔與已解鎖的 `.mdenc`）：**自動存檔**後再切換（若存檔失敗則攔截切換並顯示錯誤）。
  - 若當前為尚未存檔且已被使用者修改過的未命名筆記（`activeFileURL == nil && isDirty`）：彈出標準 `Save / Don't Save / Cancel` 確認面板，選 `Cancel` 則留在原筆記。
- **關閉視窗（`⌘W`）或結束程式（`⌘Q`）時**：
  - 在**資料夾工作區模式**下，已綁定磁碟路徑且 `isDirty == true` 的筆記自動存檔後直接關窗（若為已解鎖 `.mdenc` 存檔後同步清零金鑰）；僅未命名且已修改的緩衝區會跳出 `Save / Don't Save / Cancel`。
  - 在**單檔模式**下，若 `isDirty == true`，依 macOS 單檔編輯器慣例彈出 `Save / Don't Save / Cancel` Sheet，讓使用者保有放棄單檔修改的機會。

---

### 5.5 資料夾檔案樹與側邊欄 UI（`FolderTreeController` & `WorkspaceSidebarView`）

#### 1. 側邊欄佈局
- 處於資料夾工作區時，側邊欄頂部顯示分段切換器 `[ 檔案 | 大綱 ]`：
  - **「檔案」分頁**：次標題列顯示當前根資料夾名稱、重新整理按鈕、以及 `+` 快速新增選單（`New Note`、`New Encrypted Note…`、`New Folder`、`Change Folder…`）。下方為可捲動階層檔案樹。
  - **「大綱」分頁**：複用現有 `SidebarTOCView`（若當前檔案為未解鎖的 `.mdenc` 或尚未選取檔案，顯示對應空狀態提示，絕不洩漏標題）。

#### 2. 目錄讀取與即時監聽（`FolderTreeController`）*(我方決定)*
- **按需展開（Lazy Expansion）**：僅讀取根目錄與使用者目前已展開之子資料夾內容，避免大型專案或含深層目錄的資料夾造成啟動卡頓。
- **過濾與排序**：預設隱藏以 `.` 開頭的隱藏檔與系統目錄（如 `.DS_Store`、`.git`、`.obsidian`、`.Trash`）以及 macOS Package（如 `.xcodeproj` 視作單一非文字項目不往內展開）；同層級先排資料夾、再排檔案，皆依檔名做 `localizedStandardCompare` 自然排序。
- **檔案系統變更監聽**：對根目錄及目前已展開的子資料夾建立 `DispatchSource.makeFileSystemObjectSource(fileDescriptor: eventMask: [.write, .rename, .delete, .attrib])`（以 `O_EVTONLY` 開啟，收合子資料夾時自動關閉對應 descriptor），變更事件經 `150 ms` debounce 後重整受影響目錄節點並保留展開狀態。

#### 3. 各類檔案點擊與右鍵選單行為
- **檔案圖示識別**：
  - 資料夾：`folder` / `folder.fill`
  - Markdown / 純文字（`.md`, `.markdown`, `.mdown`, `.mkd`, `.txt`）：`doc.text`
  - 加密筆記（`.mdenc`）：未解鎖顯示 `lock.fill`，當前視窗已解鎖顯示 `lock.open.fill`（搭配醒目色調區分）
  - Word / Excel（`.docx`, `.xlsx`）：`doc.richtext` / `tablecells`
  - 其他檔案（`.pdf`, `.png`, `.jpg` 等）：`doc` 或 `photo`（文字顏色稍淡以示非直接編輯格式）
- **點擊行為**：
  - 點擊**資料夾列**：切換展開／收合。
  - 單擊 **`.md` / `.markdown` / `.mdown` / `.mkd` / `.txt`**：切換至該檔案編輯與預覽。
  - 單擊 **`.mdenc`**：切換至該檔案；若 `UnlockedKeyStore` 已有該檔金鑰則直接在記憶體解密載入編輯器與預覽；否則右側工作區顯示置中的 **`EncryptedNoteLockView`**（顯示檔名、鎖頭圖示、密碼輸入框、`Unlock` 按鈕與錯誤提示，支援按 `Return` 直接解鎖）。
  - 單擊 **`.docx` / `.xlsx`** *(使用者已確認的工作區提案)*：直接解析該檔案並彈出 MDHub 既有的 `DocxImportSheet` / `ExcelImportSheet`（擴充 `DocxImporter` / `ExcelImporter` 新增接收指定 `fileURL` 與預設輸出目錄 `defaultSaveDirectory` 的入口，省去再跳一次選檔視窗；若選 `Save as New & Open` 並存於當前工作區資料夾內，直接在當前視窗切換開啟該新生成的 `.md`）。
  - 單擊**其他檔案（如 `.pdf`、獨立圖片等）**：僅在樹中標示選取，不覆蓋當前編輯器內容；**雙擊**或右鍵點選 `Open in Default Application` 則呼叫 `NSWorkspace.shared.open(url)` 開啟。*(我方決定：避免滑鼠誤點或鍵盤上下瀏覽時意外彈出外部應用程式。)*
- **右鍵選單（Context Menu）**：
  - **在資料夾或空白處**：`New Note…`、`New Encrypted Note…`、`New Folder…`、分隔線、`Rename…`（根目錄除外）、`Move to Trash`（根目錄除外）、`Reveal in Finder`。
  - **在 `.md` / `.txt` 檔案上**：`Encrypt Note…`、分隔線、`Rename…`、`Move to Trash`、`Reveal in Finder`。
  - **在 `.mdenc` 檔案上**：`Lock Note`（僅已解鎖時顯示）、`Change Password…`、`Remove Encryption…`、分隔線、`Rename…`、`Move to Trash`、`Reveal in Finder`。
  - **在 `.docx` / `.xlsx` 檔案上**：`Import as Markdown…`、`Open in Default Application`、分隔線、`Rename…`、`Move to Trash`、`Reveal in Finder`。
  - **在其他檔案上**：`Open in Default Application`、分隔線、`Rename…`、`Move to Trash`、`Reveal in Finder`。
- **正在開啟中的檔案被改名或刪除時** *(我方決定)*：
  - 透過 MDHub 右鍵改名當前開啟的檔案（或包含當前檔案的父資料夾）時：自動更新 `activeFileURL` 並遷移 `UnlockedKeyStore` 對應的 URL key，不中斷編輯狀態。
  - 透過 MDHub 右鍵將當前開啟的檔案（或其父資料夾）移至垃圾桶，或外部 Finder 刪除該檔時：若由 MDHub 主動移至垃圾桶，立即執行清場（清空編輯器 Undo、預覽 DOM 與該檔記憶體金鑰）並回到「未選取檔案」空狀態；若為外部 Finder 刪除且當前編輯器仍有未存修改，則保留記憶體文字、將 `isDirty` 標為需另存並提示使用者檔案已於外部移除，避免正在打字的內容憑空消失。

---

### 5.6 工具列、選單指令與偏好設定擴充

1. **工具列（`ContentView` Toolbar）**：
   - 左側導覽區（`.navigation`）：
     - `Toggle Sidebar`（`sidebar.left`，`⌃⌘S`）
     - `Open Folder…`（`folder.badge.plus`，若已開啟資料夾則為下拉選單或點擊切換資料夾：`Open Folder…` / `Recent Folders` / `Close Folder`）*(我方決定)*
   - 右側主動作區（`.primaryAction`）：
     - **加密狀態按鈕**：
       - 當前為一般明文筆記時：顯示 `Encrypt`（`lock` 圖示）按鈕／選單（`Encrypt Note…`）。
       - 當前為已解鎖 `.mdenc` 時：顯示醒目的 `Lock`（`lock.open.fill` 圖示）按鈕與選單（`Lock Now (⌃⌘L)`、`Change Password…`、`Remove Encryption…`）。
       - 當前為未解鎖 `.mdenc` 或無開啟檔案時：按鈕停用或隱藏。
     - 保留既有 `View Mode`、`Render Settings`、`Find`、`Document Info`、`Reload`、`Import`、`Export` 工具按鈕。

2. **選單列（`FocusedDocumentCommands`）**：
   - `File` 選單：
     - `New Note`（`⌘N`）
     - `New Encrypted Note…`（`⌥⌘N`）
     - `Open…`（`⌘O`，允許選取 `.md`, `.markdown`, `.mdown`, `.mkd`, `.txt`, `.mdenc`）
     - `Open Folder…`（`⌥⌘O`）
     - `Open Recent Folder` 子選單（含 `Clear Menu`）
     - 分隔線
     - `Save`（`⌘S`）、`Save As…`（`⇧⌘S`）、`Reload from Disk`（`⌘R`）
     - 分隔線
     - `Encrypt Note…`、`Lock Note`（`⌃⌘L`）、`Change Password…`、`Remove Encryption…`
     - 既有匯入／匯出與關閉視窗（`⌘W`）項目。

3. **偏好設定（`PreferencesView > General`）**：
   - 新增 `Security` 區塊：
     - `Auto-Lock Encrypted Notes` 下拉選單：`After 1 Minute`、`After 5 Minutes`、`After 10 Minutes`（預設）、`After 30 Minutes`。
     - `Lock immediately when switching to another file` 勾選框（預設關閉）。

---

## 6. 留給實作者決定的細節（What's Left to the Builder）

- 檔案樹新增檔案／新增資料夾／重新命名時，採用輕量 Modal Sheet 或樹節點內聯 `TextField` 編輯的具體 SwiftUI 互動寫法（以鍵盤焦點最穩定、不易在 macOS `ScrollView` / `LazyVStack` 失焦者為準）。
- `EncryptedNoteLockView` 與工作區「尚未選取檔案」空狀態頁面的具體視覺間距、圖示大小與微動畫細節（須符合 MDHub 現有原生 macOS 視覺風格與深淺色外觀）。
- 測試架構的具體切分方式（須涵蓋：`EncryptedNoteCodec` 加解密往返、空密碼拒絕、錯密碼／1-bit 密文竄改／48-byte AAD 標頭竄改 100% 失敗、UTF-8 BOM 容錯、`SecureKeyBuffer` 清零、`FolderTreeController` 排序與隱藏檔過濾、`WorkspaceSession` 切換檔案時的自動存檔與 Undo/DOM 清場行為）。
