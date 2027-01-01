(function () {
    'use strict';

    const tocEl = document.getElementById('toc');
    const contentEl = document.getElementById('content');
    const themeStyleEl = document.getElementById('theme-css');
    const layoutStyleEl = document.getElementById('layout-css');

    let scrollSyncGeneration = 0;
    let currentMermaidTheme = 'default';
    let initializedMermaidTheme = null;
    let mermaidRenderCounter = 0;
    let domPurifyConfigured = false;
    let activeSanitizeAuthRev = 0;
    let activeAllowRemoteImages = false;

    const FORBIDDEN_TAGS = [
        'style', 'script', 'form', 'button', 'textarea', 'select', 'option', 'optgroup',
        'iframe', 'frame', 'frameset', 'object', 'embed', 'applet',
        'meta', 'link', 'base', 'noscript', 'template',
        'audio', 'video', 'source', 'track', 'canvas', 'dialog', 'portal'
    ];

    const ALLOWED_URI_PATTERN = /^(?:(?:https?|mailto|mdhub-local):|data:image\/|#|(?:[^a-z]|[a-z+.\-]+(?:[^a-z+.\-:]|$)))/i;
    const SAFE_LOCAL_OR_DATA_IMAGE_SRC_PATTERN = /^(?:mdhub-local:\/\/(?:doc|abs)\b|data:image\/(?:png|jpe?g|gif|webp|svg\+xml|bmp|tiff|x-icon|vnd\.microsoft\.icon|heic|heif|avif)[;,])/i;
    const DANGEROUS_HREF_SCHEME_PATTERN = /^(?:javascript|vbscript|data|file|mdhub-local|blob):/i;
    const DANGEROUS_STYLE_PATTERN = /(?:url\s*\(|expression\s*\(|@import|javascript\s*:|-moz-binding)/i;

    function classifyImageSrc(src, allowRemoteImages) {
        if (!src) return 'rejected';
        if (SAFE_LOCAL_OR_DATA_IMAGE_SRC_PATTERN.test(src)) {
            return 'allowed';
        }
        if (/^https:\/\//i.test(src)) {
            return allowRemoteImages ? 'allowed' : 'blocked-remote';
        }
        if (/^http:\/\//i.test(src)) {
            return 'blocked-remote';
        }
        return 'rejected';
    }

    function escapeHTML(str) {
        return String(str)
            .replace(/&/g, '&amp;')
            .replace(/</g, '&lt;')
            .replace(/>/g, '&gt;')
            .replace(/"/g, '&quot;')
            .replace(/'/g, '&#39;');
    }

    function countNewlines(str) {
        if (!str) return 0;
        let count = 0;
        for (let i = 0; i < str.length; i++) {
            if (str.charCodeAt(i) === 10) count++;
        }
        return count;
    }

    function isWordOrDigit(ch) {
        return /[A-Za-z0-9]/.test(ch);
    }

    function protectMathBlocks(markdown, latexConfig) {
        const cfg = latexConfig || {};
        const placeholders = [];
        let out = '';
        let i = 0;
        const len = markdown.length;

        function addPlaceholder(tex, isDisplay, rawMatch) {
            const id = placeholders.length;
            const token = 'MDHUBMATHTOKEN' + id + 'END';
            placeholders.push({
                token: token,
                tex: tex,
                isDisplay: isDisplay,
                extraNewlines: countNewlines(rawMatch)
            });
            return token;
        }

        while (i < len) {
            const lineStart = (i === 0 || markdown[i - 1] === '\n');

            // Skip fenced code blocks (``` or ~~~)
            if (lineStart) {
                let indent = 0;
                while (i + indent < len && indent < 3 && markdown[i + indent] === ' ') {
                    indent++;
                }
                const fencePos = i + indent;
                const fenceChar = markdown[fencePos];
                if (fenceChar === '`' || fenceChar === '~') {
                    let fenceLen = 0;
                    while (fencePos + fenceLen < len && markdown[fencePos + fenceLen] === fenceChar) {
                        fenceLen++;
                    }
                    if (fenceLen >= 3) {
                        const firstNewline = markdown.indexOf('\n', fencePos + fenceLen);
                        if (firstNewline === -1) {
                            out += markdown.slice(i);
                            break;
                        }
                        let searchPos = firstNewline + 1;
                        let closedAt = -1;
                        while (searchPos < len) {
                            const nextNewline = markdown.indexOf('\n', searchPos);
                            const lineEnd = nextNewline === -1 ? len : nextNewline;
                            const line = markdown.slice(searchPos, lineEnd);
                            const trimmed = line.replace(/^ {0,3}/, '');
                            let closeLen = 0;
                            while (closeLen < trimmed.length && trimmed[closeLen] === fenceChar) {
                                closeLen++;
                            }
                            if (closeLen >= fenceLen && trimmed.slice(closeLen).trim() === '') {
                                closedAt = nextNewline === -1 ? len : nextNewline + 1;
                                break;
                            }
                            if (nextNewline === -1) break;
                            searchPos = nextNewline + 1;
                        }
                        const endPos = closedAt === -1 ? len : closedAt;
                        out += markdown.slice(i, endPos);
                        i = endPos;
                        continue;
                    }
                }
            }

            // Skip inline code spans
            if (markdown[i] === '`') {
                let tickLen = 0;
                while (i + tickLen < len && markdown[i + tickLen] === '`') {
                    tickLen++;
                }
                const closer = '`'.repeat(tickLen);
                let closeIdx = markdown.indexOf(closer, i + tickLen);
                while (closeIdx !== -1) {
                    const afterClose = closeIdx + tickLen;
                    if (markdown[afterClose] !== '`') {
                        break;
                    }
                    while (closeIdx < len && markdown[closeIdx] === '`') {
                        closeIdx++;
                    }
                    closeIdx = markdown.indexOf(closer, closeIdx);
                }
                if (closeIdx !== -1) {
                    const endPos = closeIdx + tickLen;
                    out += markdown.slice(i, endPos);
                    i = endPos;
                    continue;
                }
            }

            // Preserve escaped characters
            if (markdown[i] === '\\' && i + 1 < len) {
                const next = markdown[i + 1];
                if (cfg.displayBracket && next === '[') {
                    const closeIdx = markdown.indexOf('\\]', i + 2);
                    if (closeIdx !== -1) {
                        const raw = markdown.slice(i, closeIdx + 2);
                        out += addPlaceholder(markdown.slice(i + 2, closeIdx), true, raw);
                        i = closeIdx + 2;
                        continue;
                    }
                }
                if (cfg.inlineParen && next === '(') {
                    const closeIdx = markdown.indexOf('\\)', i + 2);
                    if (closeIdx !== -1) {
                        const raw = markdown.slice(i, closeIdx + 2);
                        out += addPlaceholder(markdown.slice(i + 2, closeIdx), false, raw);
                        i = closeIdx + 2;
                        continue;
                    }
                }
                out += markdown.slice(i, i + 2);
                i += 2;
                continue;
            }

            // Display math $$ ... $$
            if (cfg.displayDoubleDollar && markdown[i] === '$' && markdown[i + 1] === '$') {
                let closeIdx = -1;
                let j = i + 2;
                while (j < len - 1) {
                    if (markdown[j] === '\\') {
                        j += 2;
                        continue;
                    }
                    if (markdown[j] === '$' && markdown[j + 1] === '$') {
                        closeIdx = j;
                        break;
                    }
                    j++;
                }
                if (closeIdx !== -1) {
                    const raw = markdown.slice(i, closeIdx + 2);
                    out += addPlaceholder(markdown.slice(i + 2, closeIdx), true, raw);
                    i = closeIdx + 2;
                    continue;
                }
            }

            // Inline math $ ... $
            if (cfg.inlineDollar && markdown[i] === '$' && markdown[i + 1] !== '$') {
                const prevChar = i > 0 ? markdown[i - 1] : '';
                const afterOpen = markdown[i + 1];
                if (!isWordOrDigit(prevChar) && afterOpen && afterOpen !== ' ' && afterOpen !== '\t' && afterOpen !== '\n') {
                    let closeIdx = -1;
                    let j = i + 1;
                    while (j < len) {
                        if (markdown[j] === '\n') break;
                        if (markdown[j] === '\\') {
                            j += 2;
                            continue;
                        }
                        if (markdown[j] === '$') {
                            if (markdown[j + 1] === '$') {
                                j += 2;
                                continue;
                            }
                            const beforeClose = markdown[j - 1];
                            const afterClose = markdown[j + 1] || '';
                            if (beforeClose !== ' ' && beforeClose !== '\t' && !/[0-9]/.test(afterClose)) {
                                closeIdx = j;
                                break;
                            }
                        }
                        j++;
                    }
                    if (closeIdx !== -1 && closeIdx > i + 1) {
                        const raw = markdown.slice(i, closeIdx + 1);
                        out += addPlaceholder(markdown.slice(i + 1, closeIdx), false, raw);
                        i = closeIdx + 1;
                        continue;
                    }
                }
            }

            out += markdown[i];
            i++;
        }

        return { text: out, placeholders: placeholders };
    }

    function buildMacroPreamble(customMacros) {
        if (!customMacros || !customMacros.trim()) return '';
        const trimmed = customMacros.trim();
        const defs = [];

        function pushMacro(name, value) {
            const cleanName = String(name).replace(/^\\+/, '').trim();
            if (!/^[A-Za-z@]+$/.test(cleanName)) return;
            if (Array.isArray(value)) {
                const body = String(value[0] || '');
                const argCount = Number(value[1] || 0);
                let params = '';
                for (let n = 1; n <= argCount; n++) {
                    params += '#' + n;
                }
                defs.push('\\def\\' + cleanName + params + '{' + body + '}');
            } else if (typeof value === 'string') {
                defs.push('\\def\\' + cleanName + '{' + value + '}');
            }
        }

        if (trimmed.startsWith('{')) {
            try {
                const parsed = JSON.parse(trimmed);
                if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
                    Object.keys(parsed).forEach(function (k) {
                        pushMacro(k, parsed[k]);
                    });
                    return defs.join(' ');
                }
            } catch (_) {
                // Fall through to line-based parsing
            }
        }

        trimmed.split(/\r?\n/).forEach(function (line) {
            const item = line.trim();
            if (!item || item.startsWith('#') || item.startsWith('//')) return;
            const eqIdx = item.indexOf('=');
            const colonIdx = item.indexOf(':');
            const splitIdx = eqIdx !== -1 && (colonIdx === -1 || eqIdx < colonIdx) ? eqIdx : colonIdx;
            if (splitIdx <= 0) return;
            const key = item.slice(0, splitIdx).trim();
            const val = item.slice(splitIdx + 1).trim();
            if (val) {
                pushMacro(key, val);
            }
        });

        return defs.join(' ');
    }

    function restoreMathBlocks(html, placeholders, customMacros) {
        if (!placeholders.length && !customMacros) return html;
        let restored = html;
        for (let idx = 0; idx < placeholders.length; idx++) {
            const entry = placeholders[idx];
            const safeTex = escapeHTML(entry.tex);
            const wrapped = entry.isDisplay
                ? '<span class="mdhub-math mdhub-math-display">\\[' + safeTex + '\\]</span>'
                : '<span class="mdhub-math mdhub-math-inline">\\(' + safeTex + '\\)</span>';
            restored = restored.split(entry.token).join(wrapped);
        }
        const preamble = buildMacroPreamble(customMacros);
        if (preamble) {
            restored = '<span class="mdhub-math" style="display:none">\\(' + escapeHTML(preamble) + '\\)</span>' + restored;
        }
        return restored;
    }

    function rewriteImageURL(href, authRev) {
        if (!href) return '';
        const trimmed = String(href).trim();
        const revSuffix = Number(authRev) > 0 ? '&rev=' + encodeURIComponent(String(authRev)) : '';
        if (/^(https?:|data:|mdhub-local:|mailto:|#)/i.test(trimmed)) {
            return trimmed;
        }
        if (/^file:\/\//i.test(trimmed)) {
            try {
                const parsed = new URL(trimmed);
                let pathname = parsed.pathname;
                try {
                    pathname = decodeURIComponent(pathname);
                } catch (_) {}
                return 'mdhub-local://abs?path=' + encodeURIComponent(pathname) + revSuffix;
            } catch (_) {
                return 'mdhub-local://abs?path=' + encodeURIComponent(trimmed.replace(/^file:\/\//i, '')) + revSuffix;
            }
        }
        if (trimmed.startsWith('/')) {
            return 'mdhub-local://abs?path=' + encodeURIComponent(trimmed) + revSuffix;
        }
        const normalizedRel = trimmed.replace(/^\.\//, '');
        return 'mdhub-local://doc?path=' + encodeURIComponent(normalizedRel) + revSuffix;
    }

    function ensureDOMPurifyConfigured() {
        if (!window.DOMPurify || typeof window.DOMPurify.sanitize !== 'function') {
            return false;
        }
        if (domPurifyConfigured) {
            return true;
        }

        window.DOMPurify.addHook('afterSanitizeAttributes', function (node) {
            if (!node || !node.tagName) return;
            const tag = node.tagName.toUpperCase();

            if (tag === 'INPUT') {
                const type = (node.getAttribute('type') || '').toLowerCase();
                if (type !== 'checkbox') {
                    if (node.parentNode) {
                        node.parentNode.removeChild(node);
                    }
                    return;
                }
                node.setAttribute('disabled', '');
                node.removeAttribute('name');
                node.removeAttribute('value');
            }

            if (tag === 'IMG') {
                node.removeAttribute('srcset');
                const rawSrc = node.getAttribute('src');
                if (rawSrc) {
                    const rewritten = rewriteImageURL(rawSrc, activeSanitizeAuthRev);
                    const status = classifyImageSrc(rewritten, activeAllowRemoteImages);
                    if (status === 'allowed') {
                        node.setAttribute('src', rewritten);
                        node.removeAttribute('data-remote-blocked');
                    } else if (status === 'blocked-remote') {
                        node.removeAttribute('src');
                        node.setAttribute('data-remote-blocked', 'true');
                    } else {
                        node.removeAttribute('src');
                        node.removeAttribute('data-remote-blocked');
                    }
                }
            }

            if (tag === 'A') {
                node.removeAttribute('ping');
                if (node.hasAttribute('href')) {
                    const rawHref = node.getAttribute('href') || '';
                    const compactHref = rawHref.replace(/[\u0000-\u0020]+/g, '');
                    if (DANGEROUS_HREF_SCHEME_PATTERN.test(compactHref)) {
                        node.removeAttribute('href');
                    }
                }
            }

            if (node.hasAttribute && node.hasAttribute('style')) {
                const styleVal = node.getAttribute('style') || '';
                if (styleVal.indexOf('\\') !== -1 || DANGEROUS_STYLE_PATTERN.test(styleVal)) {
                    node.removeAttribute('style');
                }
            }
        });

        domPurifyConfigured = true;
        return true;
    }

    function sanitizeRenderedHTML(rawHTML, authRev, allowRemoteImages) {
        if (!ensureDOMPurifyConfigured()) {
            return '<pre>' + escapeHTML(rawHTML) + '</pre>';
        }
        activeSanitizeAuthRev = Number(authRev) || 0;
        activeAllowRemoteImages = Boolean(allowRemoteImages);
        return window.DOMPurify.sanitize(rawHTML, {
            USE_PROFILES: { html: true },
            ALLOW_DATA_ATTR: true,
            FORBID_TAGS: FORBIDDEN_TAGS,
            FORBID_ATTR: ['srcdoc', 'formaction', 'xlink:href', 'ping'],
            ALLOWED_URI_REGEXP: ALLOWED_URI_PATTERN
        });
    }

    function slugifyHeading(text, usedIDs) {
        const plain = String(text || '')
            .replace(/<[^>]+>/g, '')
            .replace(/MDHUBMATHTOKEN\d+END/g, 'math')
            .toLowerCase()
            .trim()
            .replace(/[^\w\s-]/g, '')
            .replace(/\s+/g, '-') || 'section';
        let candidate = plain;
        let suffix = 2;
        while (usedIDs.has(candidate)) {
            candidate = plain + '-' + suffix;
            suffix++;
        }
        usedIDs.add(candidate);
        return candidate;
    }

    function injectSourceLine(blockHTML, lineNumber) {
        const trimmed = blockHTML.trimStart();
        if (trimmed.startsWith('<')) {
            return trimmed.replace(/^(<[a-zA-Z0-9-]+)(\s|>)/, '$1 data-source-line="' + lineNumber + '"$2');
        }
        return '<div data-source-line="' + lineNumber + '">' + blockHTML + '</div>\n';
    }

    function renderTOC(headings) {
        if (!headings.length) {
            tocEl.innerHTML = '';
            tocEl.hidden = true;
            return;
        }
        let html = '<strong>Table of Contents</strong><ul>';
        for (let i = 0; i < headings.length; i++) {
            const h = headings[i];
            const indent = Math.max(0, h.level - 1) * 14;
            html += '<li style="margin-left:' + indent + 'px; list-style:none;">' +
                '<a href="#' + escapeHTML(h.id) + '">' + escapeHTML(h.label) + '</a></li>';
        }
        html += '</ul>';
        tocEl.innerHTML = html;
        tocEl.hidden = false;
    }

    function countExtraNewlinesInRaw(raw, placeholderMap) {
        let extra = 0;
        const re = /MDHUBMATHTOKEN(\d+)END/g;
        let match;
        while ((match = re.exec(raw)) !== null) {
            const entry = placeholderMap[Number(match[1])];
            if (entry) {
                extra += entry.extraNewlines;
            }
        }
        return extra;
    }

    function detectMermaidTheme(themeCSS) {
        return /@appearance:\s*dark/i.test(themeCSS || '') ? 'dark' : 'default';
    }

    function ensureMermaidConfigured() {
        if (!window.mermaid) return false;
        if (initializedMermaidTheme !== currentMermaidTheme) {
            window.mermaid.initialize({
                startOnLoad: false,
                theme: currentMermaidTheme,
                securityLevel: 'strict'
            });
            initializedMermaidTheme = currentMermaidTheme;
        }
        return true;
    }

    async function renderMermaidElement(wrapper, source) {
        if (!ensureMermaidConfigured()) return;
        const renderId = 'mdhub-mermaid-' + (++mermaidRenderCounter);
        try {
            const result = await window.mermaid.render(renderId, source);
            if (!wrapper.isConnected) return;
            wrapper.className = 'mermaid-block';
            wrapper.innerHTML = result && result.svg ? result.svg : '';
            if (result && typeof result.bindFunctions === 'function') {
                result.bindFunctions(wrapper);
            }
        } catch (err) {
            const stray = document.getElementById(renderId);
            if (stray && stray.parentNode) stray.parentNode.removeChild(stray);
            const strayD = document.getElementById('d' + renderId);
            if (strayD && strayD.parentNode) strayD.parentNode.removeChild(strayD);
            if (!wrapper.isConnected) return;
            const message = err && err.message ? err.message : String(err || 'Mermaid syntax error');
            wrapper.className = 'mermaid-error';
            wrapper.innerHTML =
                '<div class="mermaid-error-banner">Mermaid render error: ' + escapeHTML(message) + '</div>' +
                '<pre><code>' + escapeHTML(source) + '</code></pre>';
            console.error('Mermaid render error:', err);
        }
    }

    async function renderMermaidBlocks(rootEl) {
        if (!window.mermaid) return;
        const codeEls = rootEl.querySelectorAll('pre > code.language-mermaid');
        const targets = [];
        for (let i = 0; i < codeEls.length; i++) {
            const codeEl = codeEls[i];
            const preEl = codeEl.parentElement;
            if (!preEl || !preEl.parentNode) continue;
            const source = codeEl.textContent || '';
            const wrapper = document.createElement('div');
            const sourceLine = preEl.getAttribute('data-source-line');
            if (sourceLine !== null) {
                wrapper.setAttribute('data-source-line', sourceLine);
            }
            wrapper.dataset.mermaidSource = source;
            wrapper.className = 'mermaid-block';
            preEl.replaceWith(wrapper);
            targets.push({ wrapper: wrapper, source: source });
        }
        for (let i = 0; i < targets.length; i++) {
            await renderMermaidElement(targets[i].wrapper, targets[i].source);
        }
    }

    async function rerenderExistingMermaidBlocks() {
        if (!window.mermaid) return;
        const blocks = contentEl.querySelectorAll('[data-mermaid-source]');
        for (let i = 0; i < blocks.length; i++) {
            const el = blocks[i];
            const source = el.dataset.mermaidSource || '';
            await renderMermaidElement(el, source);
        }
    }

    async function renderMarkdown(payload) {
        const prevScrollY = window.scrollY;
        const genAtStart = scrollSyncGeneration;
        const markdown = payload && typeof payload.markdown === 'string' ? payload.markdown : '';
        const enableTOC = Boolean(payload && payload.enableTOC);
        const enableLaTeX = Boolean(payload && payload.enableLaTeX);
        const breaks = Boolean(payload && payload.breaks);
        const latexConfig = (payload && payload.latexConfig) || {};
        const authRev = (payload && payload.authorizationRevision) || 0;
        const allowRemoteImages = Boolean(payload && payload.allowRemoteImages);

        const protectedResult = enableLaTeX
            ? protectMathBlocks(markdown, latexConfig)
            : { text: markdown, placeholders: [] };

        const usedIDs = new Set();
        const headings = [];
        const renderer = new window.marked.Renderer();

        renderer.image = function (href, title, text) {
            const rewritten = rewriteImageURL(href, authRev);
            if (!rewritten) return escapeHTML(text || '');
            const status = classifyImageSrc(rewritten, allowRemoteImages);
            if (status === 'rejected') {
                return escapeHTML(text || '');
            }
            let tag = '<img';
            if (status === 'allowed') {
                tag += ' src="' + escapeHTML(rewritten) + '"';
            } else {
                tag += ' data-remote-blocked="true"';
            }
            tag += ' alt="' + escapeHTML(text || '') + '"';
            if (title) {
                tag += ' title="' + escapeHTML(title) + '"';
            }
            tag += '>';
            return tag;
        };

        renderer.heading = function (text, level) {
            const id = slugifyHeading(text, usedIDs);
            const plainLabel = String(text || '')
                .replace(/<[^>]+>/g, '')
                .replace(/MDHUBMATHTOKEN\d+END/g, '')
                .trim() || ('Heading ' + level);
            headings.push({ level: level, id: id, label: plainLabel });
            return '<h' + level + ' id="' + escapeHTML(id) + '">' + text + '</h' + level + '>\n';
        };

        const markedInstance = new window.marked.Marked({
            gfm: true,
            breaks: breaks,
            renderer: renderer
        });

        const tokens = markedInstance.lexer(protectedResult.text);
        let currentLine = 1;
        let renderedBlocks = '';

        for (let i = 0; i < tokens.length; i++) {
            const token = tokens[i];
            const raw = token.raw || '';
            const lineSpan = countNewlines(raw) + countExtraNewlinesInRaw(raw, protectedResult.placeholders);

            if (token.type === 'space' || token.type === 'def') {
                currentLine += lineSpan;
                continue;
            }

            const chunk = [token];
            chunk.links = tokens.links;
            const blockHTML = markedInstance.parser(chunk);
            if (blockHTML && blockHTML.trim() !== '') {
                renderedBlocks += injectSourceLine(blockHTML, currentLine);
            }
            currentLine += lineSpan;
        }

        const withMathHTML = enableLaTeX
            ? restoreMathBlocks(renderedBlocks, protectedResult.placeholders, latexConfig.customMacros)
            : renderedBlocks;

        const sanitizedHTML = sanitizeRenderedHTML(withMathHTML, authRev, allowRemoteImages);

        contentEl.className = 'mdhub-no-math';
        contentEl.innerHTML = sanitizedHTML;

        if (enableTOC) {
            renderTOC(headings);
        } else {
            tocEl.innerHTML = '';
            tocEl.hidden = true;
        }

        await renderMermaidBlocks(contentEl);

        if (window.hljs) {
            const codeBlocks = contentEl.querySelectorAll('pre code');
            for (let i = 0; i < codeBlocks.length; i++) {
                window.hljs.highlightElement(codeBlocks[i]);
            }
        }

        if (enableLaTeX && window.MathJax) {
            try {
                if (window.MathJax.startup && window.MathJax.startup.promise) {
                    await window.MathJax.startup.promise;
                }
                if (typeof window.MathJax.texReset === 'function') {
                    window.MathJax.texReset();
                }
                if (typeof window.MathJax.typesetPromise === 'function') {
                    await window.MathJax.typesetPromise([contentEl]);
                }
            } catch (err) {
                console.error('MathJax typeset error:', err);
            }
        }

        if (scrollSyncGeneration === genAtStart && prevScrollY > 0) {
            const maxScrollY = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
            window.scrollTo(0, Math.min(prevScrollY, maxScrollY));
        }

        return true;
    }

    function updateThemeAndLayout(stylePayload) {
        const payload = stylePayload || {};
        const themeCSS = typeof payload.themeCSS === 'string' ? payload.themeCSS : '';
        themeStyleEl.textContent = themeCSS;

        const nextMermaidTheme = detectMermaidTheme(themeCSS);
        const mermaidThemeChanged = nextMermaidTheme !== currentMermaidTheme;
        currentMermaidTheme = nextMermaidTheme;
        if (mermaidThemeChanged && contentEl.querySelector('[data-mermaid-source]')) {
            rerenderExistingMermaidBlocks();
        }

        const rawFont = typeof payload.codeFontName === 'string' && payload.codeFontName.trim()
            ? payload.codeFontName.trim()
            : 'Menlo';
        const safeFont = rawFont.replace(/["\\;\n\r{}]/g, '');
        const fontSize = Number.isFinite(Number(payload.fontSize)) ? Number(payload.fontSize) : 16;
        const lineSpacing = Number.isFinite(Number(payload.lineSpacing)) ? Number(payload.lineSpacing) : 2;
        const lineHeight = (1.45 + lineSpacing * 0.06).toFixed(3);
        const textInsets = Number.isFinite(Number(payload.textInsets)) ? Number(payload.textInsets) : 20;
        const padding = textInsets + 16;
        const lineWidth = Number.isFinite(Number(payload.lineWidth)) ? Number(payload.lineWidth) : 760;

        layoutStyleEl.textContent =
            ':root { --code-font: "' + safeFont + '", "Menlo", "SF Mono", monospace; }\n' +
            'body { font-size: ' + fontSize + 'px; line-height: ' + lineHeight + '; }\n' +
            '.container { max-width: ' + lineWidth + 'px; padding: ' + padding + 'px; }\n';
    }

    function syncScrollToLine(line, progress) {
        scrollSyncGeneration++;
        const targetLine = Number.isFinite(Number(line)) ? Math.max(0, Number(line)) : 0;
        const targetProgress = Number.isFinite(Number(progress))
            ? Math.min(Math.max(Number(progress), 0), 1)
            : 0;
        const maxScrollY = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);

        const elements = contentEl.querySelectorAll('[data-source-line]');
        if (!elements.length) {
            window.scrollTo(0, 0);
            return;
        }

        let beforeEl = null;
        let beforeLine = 0;
        let afterEl = null;
        let afterLine = 0;

        for (let i = 0; i < elements.length; i++) {
            const el = elements[i];
            const elLine = Number(el.getAttribute('data-source-line'));
            if (!Number.isFinite(elLine)) continue;
            if (elLine <= targetLine) {
                beforeEl = el;
                beforeLine = elLine;
            } else {
                afterEl = el;
                afterLine = elLine;
                break;
            }
        }

        const docY = function (el) {
            return el.getBoundingClientRect().top + window.scrollY;
        };

        let targetY = 0;
        if (beforeEl && afterEl) {
            const y0 = docY(beforeEl);
            const y1 = docY(afterEl);
            const spanLines = Math.max(1, afterLine - beforeLine);
            const fraction = Math.min(Math.max((targetLine + targetProgress - beforeLine) / spanLines, 0), 1);
            targetY = y0 + (y1 - y0) * fraction;
        } else if (beforeEl) {
            const y0 = docY(beforeEl);
            const blockH = Math.max(beforeEl.offsetHeight || 0, 0);
            targetY = y0 + blockH * targetProgress;
        } else if (afterEl) {
            targetY = docY(afterEl) * targetProgress;
        }

        window.scrollTo(0, Math.min(Math.max(targetY, 0), maxScrollY));
    }

    Object.defineProperty(window, 'renderMarkdown', {
        value: renderMarkdown,
        writable: false,
        configurable: false,
        enumerable: true
    });
    Object.defineProperty(window, 'updateThemeAndLayout', {
        value: updateThemeAndLayout,
        writable: false,
        configurable: false,
        enumerable: true
    });
    Object.defineProperty(window, 'syncScrollToLine', {
        value: syncScrollToLine,
        writable: false,
        configurable: false,
        enumerable: true
    });
})();
