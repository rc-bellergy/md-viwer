# MDHub 安全審查報告

**結論**：Sandbox、Hardened Runtime、路徑正規化、XML/XSS 跳脫等基礎做得不錯，但「預覽」是主要攻擊面。**只要開啟一個惡意 `.md`（或匯入惡意 `.xlsx`），攻擊者即可在預覽中執行 JavaScript，並讀走文件所在目錄與所有「已授權圖片資料夾」內的任意檔案外傳。** 此攻擊鏈已用實際的 `LocalImageSchemeHandler.swift`、`preview-shell.html` 與內建 JS 以獨立 harness 實證重現（未修改任何專案檔案）。

## 審查範圍與方法

- 程式碼：`MDHub/` 全部 Swift 原始碼、`preview-shell.html`、entitlements、Info.plist、pbxproj 建置設定，以及工作區未提交的 DOCX 匯入功能（`DocxImporter.swift`、`DocxImportSheet.swift`、審查期間新出現的 `DocxParser.swift`、`DocxMarkdownConverter.swift`，快照約 21:12–21:31）。
- 實證：編譯實際原始碼 + WebKit / ZIP / XLSX harness 驗證關鍵假設；四個內建 JS 函式庫 SHA-256 與上游比對。

## 發現總覽

| # | 嚴重度 | 問題 | 位置 |
|---|---|---|---|
| H1 | 高 | 預覽不過濾 Markdown raw HTML，CSP 允許 `'unsafe-inline'` → 開檔即 XSS | `preview-shell.html:6`、`:565-599` |
| H2 | 高 | XSS 可導覽到 `omd-local://` 取得該 origin，讀取文件目錄＋授權資料夾內任意檔案並外傳 | `PreviewController.swift:192-214`、`LocalImageSchemeHandler.swift:74-97, 265-291` |
| M1 | 中 | 頂層導覽無限制：預覽窗格可被換成任意網站（釣魚）；`javascript:` 連結不經 navigation delegate | `PreviewController.swift:213` |
| M2 | 中 | 遠端圖片自動載入 → IP/開檔時間外洩、追蹤信標，且為 XSS 外傳通道 | `preview-shell.html:6`、`MDHub.entitlements:11-12` |
| M3 | 中 | 網頁內容 `window.open('file://…')` → `NSWorkspace.open` 可開啟任意本機檔案/App | `PreviewController.swift:255-265, 459-473` |
| M4 | 中 | XSS 可覆寫 `window.renderMarkdown`，持續竊取使用者後續輸入 | `preview-shell.html:526` |
| M5 | 中 | ZIP 解壓炸彈：依 header 宣稱大小直接配置記憶體，無上限 | `ZipArchive.swift:217, 315-345` |
| M6 | 中 | XLSX 儲存格索引無上限 → 密集矩陣配置，可無限卡死 | `XlsxParser.swift:139-165, 646-658` |
| M7 | 中 | Excel/Word 匯入未跳脫 raw HTML，成為 XSS 的第二入口 | `ExcelMarkdownConverter.swift:420-439`、`DocxMarkdownConverter.swift:349-355` |
| M8 | 中 | 圖片右鍵選單：`data:` MIME 由文件決定寫檔副檔名並以預設 App 開啟；`file:` src 直接開啟本機檔案 | `PreviewController.swift:384-405` |
| L1–L9 | 低 | 範本零件全數帶入輸出、授權資料夾無範圍提示、無檔案大小上限、匯出卡主執行緒、持久化 WebKit 儲存、DOCX 媒體無型別白名單、建置狀態/供應鏈等 | 見下文 |

## 高風險

### H1. Raw HTML 不過濾 → 開檔即 XSS（已實證）

- `marked` 以預設設定渲染（無 sanitize），`contentEl.innerHTML = finalHTML` 直接寫入（`preview-shell.html:565-599`）；CSP `script-src file: 'unsafe-inline'` 允許 inline 事件處理器。
- 實證：Markdown 含 `<img src=x onerror="…">`，render 後 handler 隨即執行。
- 影響：文件來源不可信（下載、clone 的 repo）時，預覽自動執行攻擊者腳本；可偽造預覽內容、對遠端發送帶資料的請求（`img-src https:` / 導覽 / 表單皆可）。

### H2. XSS → `omd-local://` origin → 讀取授權範圍內任意檔案並外傳（已實證）

三個條件疊加：

1. `navigationPolicy` 對非 `linkActivated` 導覽一律 `.allow`（`PreviewController.swift:213`），腳本 `location.href=` 可導覽到 `omd-local://`。
2. `LocalImageSchemeHandler` 對允許根目錄內的**任何檔案型別**都回應，MIME 經 `UTType` fallback（`:289`）→ `.html`/`.svg` 以可執行腳本的型別回傳，且 response 無 CSP / `nosniff` header（`:120-135`）。
3. 導覽後頁面 origin 為 `omd-local://doc`（或 `abs`），對同 host 的 `fetch` 為同源 → 可讀檔；此頁面無 CSP，`fetch('https://…')` 直接外傳（`network.client` 已授權）。

實證結果（harness 輸出節錄）：

```
nav[other main=true] omd-local://doc?path=evil.html -> ALLOW
MESSAGE: ["origin": omd-local://doc, "csp": no-csp,
          "docSecret": TOP-SECRET-DOC-VALUE, "remoteFetch": request sent]
Variant B: ["authViaDocHost": TOP-SECRET-AUTH-VALUE]        ← 授權資料夾內的檔案
Variant C: ["origin": omd-local://abs, "authViaAbsHost": TOP-SECRET-AUTH-VALUE]
Variant D（無同夥檔案）: beacon 收到 /hook?d=…USER TYPES: password=hunter2…
```

攻擊情境：repo/壓縮包內含 `README.md` + 一個 `diagram.svg`（或 `.html`）。受害者用 MDHub 開啟 README 即觸發；若曾授權整個 `~/Documents`，該目錄下所有檔案都可被讀走。變體 D 證明即使沒有同夥檔案，也能掛鉤 `renderMarkdown` 持續外傳使用者之後輸入的內容（M4）。

## 中風險

- **M1 導覽無限制（已實證）**：`<meta http-equiv=refresh>`、自動送出的 `<form>`、`location.href` 皆為 `.allow`，最終 `webView.url = https://example.com/`，預覽窗格變成無網址列的任意網站。`<a href="javascript:…">` 被程式點擊時**沒有**觸發 `decidePolicyFor`，腳本直接執行（`linkActivated` 的 `.cancel` 保護不到）。
- **M2 遠端圖片**：`img-src … https: http:` + `network.client`，與 README「offline / no network-dependent rendering」宣稱不符；不需 XSS 即可追蹤。
- **M3 `file:` 外開（已實證到達 `createWebViewWith`）**：`openURLInExternalApp` 明確允許 `file:`（`:468`），`window.open('file:///Applications/Safari.app')` 無需使用者手勢即觸發；若有可執行檔（如 `.command`）可被啟動。
- **M5 ZIP 炸彈（已實證）**：`inflateRaw` 以 `max(expectedSize, 64)` 直接配置（`:328`），`expectedSize` 為 UInt32、無總量上限。8 KB 檔案宣稱 384 MiB → 立即配置 407 MiB；391 KB 真實 deflate bomb → 峰值 814 MiB。`XlsxParser.parse(url:)`、`DocxTemplateManager`、`DocxParser` 都走這條路。
- **M6 XLSX 索引無上限（已實證）**：`parseCellReference` 不限 row/col，`denseRows` 依 `0...maxRowIndex` × `maxColIndex` 建密集矩陣。768-byte 檔案、單一儲存格 `A200000000` → 建立 2 億列（22.7 秒）；`XFD99999999999` → 卡死超過 120 秒需強制結束。
- **M7 匯入未跳脫 raw HTML**：`escapeTableCell` 只處理 `|` 與換行，sheet 名稱/標題僅合併行；儲存格含 `<img src=x onerror=…>` 的 xlsx（或 Word 內文）經「匯入 → 取代/附加/另存開啟」後走 H1 同一路徑。
- **M8 圖片右鍵選單**：`openImage` 對 `data:` URL 依文件宣告的 MIME 決定副檔名，寫入 tmp 後 `NSWorkspace.open`（MIME 可為 `text/html`）；`src` 為 `file://` 時直接開啟該本機路徑。需使用者點擊，屬社交工程向量。

## 低風險 / 防禦縱深

- **L1 範本零件全數帶入**：`DocxOOXMLBuilder.buildArchive` 以 `template.archive` 為基底（`:102`），`vbaProject.bin`、ActiveX、OLE embeddings、外連 relationship、`attachedTemplate` 原樣保留到匯出檔；`.dotx→.docx` 只改 main content type（`:1362-1368`）。建議移除這些零件或拒絕含巨集範本。
- **L2 授權資料夾無範圍提示**：可授權 `/` 或家目錄（`AppSettings.swift:162-196`）；`DocxImporter` 在匯出時自動 `addAuthorizedFolders([folderURL])`（`:156, 269`），擴大 H2 影響。
- **L3 DOCX 媒體無白名單**：`DocxParser.MediaRegistry`（`:879-935`）副檔名由攻擊者決定（可為 `.html`/`.svg`/`.command`），會寫入使用者資料夾且無大小/數量上限；路徑部分安全（已取 `lastPathComponent`，無 zip-slip）。
- **L4 無輸入大小上限**：`MarkdownDocument` 讀整檔、`InlineImageController` 的 `NSImage(contentsOf:)`、`loadImageData` 的 http 下載皆無上限。
- **L5 匯出卡主執行緒**：`exportToDocx` 在 MainActor 同步執行 `MarkdownASTParser`（JSContext 無逾時），marked 的病態輸入可凍結 UI。
- **L6 WebKit 持久化儲存**：`MarkdownPreviewView.swift:28` 未設定 `websiteDataStore`，被導覽到的遠端網站 cookie/localStorage 留在 app 容器；建議 `.nonPersistent()`。
- **L7 CSP 補強**：加 `form-action 'none'; base-uri 'none'; object-src 'none'; frame-ancestors 'none'`；MathJax `\href` 目前未啟用（已驗證），`html` 套件（`\htmlClass/\htmlStyle/\htmlData`）建議一併停用。
- **L8 建置/供應鏈狀態**：目前工作區**無法建置**（pbxproj 參照的 `DocxParser.swift` 於審查中途才出現，且仍持續變動）；`mermaid.min.js`、DOCX 匯入相關檔案未追蹤。內建 JS（marked 12.0.2、highlight.js 11.12.0、MathJax 3.2.2、mermaid 11.17.2）雜湊皆與上游一致，建議記錄版本與 SHA-256。
- **L9 簽章**：`CODE_SIGN_IDENTITY = "-"`（ad-hoc）僅適合本機使用；對外發布需 Developer ID + notarization。
- **測試缺口**：`PreviewBridgeAndSchemeTests` 未涵蓋非圖片型別經 scheme handler、`.other` 導覽、raw HTML 淨化。

## 驗證無問題的項目

- App Sandbox + Hardened Runtime 已啟用，entitlements 最小且無 temporary-exception。
- 三處本機路徑解析（scheme handler、`InlineImageController`、`DocxOOXMLBuilder.resolveLocalImageURL`）對 `..`、`file://`、symlink 跳出根目錄皆正確阻擋。
- XXE：`XMLParser`/`XMLDocument` 預設不解析外部實體（實證，不讀檔、不發請求）。
- Swift→JS 橋接以 `callAsyncJavaScript` 參數傳遞，JSON 已跳脫 `<`、U+2028/2029；scroll script 僅數值。
- DOCX 匯出：文字與屬性皆經 `xmlEscape`，連結僅 http/https/mailto，圖片僅本地白名單且不發網路請求。
- Mermaid `securityLevel: 'strict'`；全專案無 Process/shell、無 Apple Events、無 URL scheme 註冊、無機密資訊、無敏感日誌輸出。

## 修復優先序

**P0（消除 H1/H2/M1）**
1. `navigationPolicy`：只允許 shell 檔案與同文件 fragment，其餘（含 `.other`、`.formSubmitted`、subframe）一律 `.cancel`。
2. `LocalImageSchemeHandler`：僅回應圖片副檔名白名單並強制 MIME（移除 UTType fallback）；response 加上 `Content-Security-Policy: sandbox; default-src 'none'` 與 `X-Content-Type-Options: nosniff`。
3. 預覽：預設跳脫或白名單淨化 raw HTML（可內建 DOMPurify），並把 `preview-shell.html` 的 inline script 抽成獨立檔以移除 `'unsafe-inline'`；補上 `form-action 'none'` 等 directive。

**P1**：遠端圖片改為設定選項（預設關閉，移除 `http:` 並考慮拿掉 `network.client`）；`openURLInExternalApp` 拒絕 `file:`、`createWebViewWith` 不開檔；`openImage` 的 `data:` 限圖片 MIME；`ZipArchive` 加單檔/總量/entry 數上限並在配置前檢查 `uncompressedSize`；`XlsxParser` 限制 row ≤ 1,048,576、col ≤ 16,384 與總儲存格數，改為稀疏輸出；Excel/Word 匯入跳脫 raw HTML；WebKit 改用 nonPersistent data store。

**P2**：範本危險零件清理、授權資料夾範圍提示、匯出移出主執行緒、DOCX 媒體白名單與大小上限、JS 版本/雜湊清單、上迴歸測試（可直接以本報告的 payload 作為測試案例）。