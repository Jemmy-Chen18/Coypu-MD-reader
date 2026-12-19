(function () {
  'use strict';

  const root = document.getElementById('reader-root');
  const selPopover = document.getElementById('selection-popover');
  const selNoteBtn = document.getElementById('sel-note-btn');
  const selCopyBtn = document.getElementById('sel-copy-btn');
  const selComposer = document.getElementById('sel-note-composer');
  const selNoteInput = document.getElementById('sel-note-input');
  const selNoteCancel = document.getElementById('sel-note-cancel');
  const selNoteSave = document.getElementById('sel-note-save');

  const annPopover = document.getElementById('annotation-popover');
  const annNoteInput = document.getElementById('ann-note-input');
  const annSaveBtn = document.getElementById('ann-save-btn');
  const annCloseBtn = document.getElementById('ann-close-btn');
  const annDeleteBtn = document.getElementById('ann-delete-btn');

  const lightbox = document.getElementById('image-lightbox');
  const lbImage = document.getElementById('lb-image');
  const lbPagePill = document.getElementById('lb-page-pill');
  const lbCaption = document.getElementById('lb-caption');
  const lbDimensions = document.getElementById('lb-dimensions');
  const lbZoomLabel = document.getElementById('lb-zoom-label');

  const spBar = document.getElementById('single-page-bar');
  const spPrevBtn = document.getElementById('sp-prev');
  const spNextBtn = document.getElementById('sp-next');
  const spIndicator = document.getElementById('sp-indicator');
  const spFitBtn = document.getElementById('sp-fit-toggle');

  let state = {
    markdown: '',
    documentName: '',
    assetToken: 0,
    settings: {},
    annotations: [],
    pendingSelection: null,
    selectedColor: 'yellow',
    activeAnnotationId: null,
    lightboxZoom: 1,
    lightboxRawSrc: '',
    currentSinglePage: 1,
    totalPages: 1
  };

  function postToSwift(payload) {
    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.coypu) {
      window.webkit.messageHandlers.coypu.postMessage(payload);
    }
  }

  // =========================================================================
  // 1. Markdown-it Setup with Exact Line Mapping
  // =========================================================================
  function createMarkdownEngine(lineOffset) {
    const md = window.markdownit({
      html: true,
      linkify: true,
      typographer: false,
      breaks: false,
      highlight: function (str, lang) {
        if (window.hljs && lang && window.hljs.getLanguage(lang)) {
          try {
            return window.hljs.highlight(str, { language: lang, ignoreIllegals: true }).value;
          } catch (_) {}
        }
        return md.utils.escapeHtml(str);
      }
    });

    const blockTypes = {
      paragraph_open: 'paragraph',
      heading_open: 'heading',
      blockquote_open: 'blockquote',
      bullet_list_open: 'list',
      ordered_list_open: 'list',
      table_open: 'table'
    };

    Object.keys(blockTypes).forEach(function (ruleName) {
      const orig = md.renderer.rules[ruleName] || function (tokens, idx, options, env, self) {
        return self.renderToken(tokens, idx, options);
      };
      md.renderer.rules[ruleName] = function (tokens, idx, options, env, self) {
        const token = tokens[idx];
        if (token.map && token.level === 0) {
          token.attrSet('data-line-start', String(token.map[0] + lineOffset));
          token.attrSet('data-line-end', String(token.map[1] + lineOffset));
          token.attrSet('data-block-type', blockTypes[ruleName]);
        }
        return orig(tokens, idx, options, env, self);
      };
    });

    const origFence = md.renderer.rules.fence;
    md.renderer.rules.fence = function (tokens, idx, options, env, self) {
      const token = tokens[idx];
      const html = origFence(tokens, idx, options, env, self);
      if (token.map) {
        const s = token.map[0] + lineOffset;
        const e = token.map[1] + lineOffset;
        return html.replace('<pre', `<pre data-line-start="${s}" data-line-end="${e}" data-block-type="code"`);
      }
      return html;
    };

    const origHtmlBlock = md.renderer.rules.html_block;
    md.renderer.rules.html_block = function (tokens, idx, options, env, self) {
      const token = tokens[idx];
      const raw = origHtmlBlock(tokens, idx, options, env, self);
      if (token.map) {
        const s = token.map[0] + lineOffset;
        const e = token.map[1] + lineOffset;
        if (/^\s*<table\b/i.test(raw)) {
          return `<div class="ocr-html-table-host" data-line-start="${s}" data-line-end="${e}" data-block-type="table">${raw}</div>`;
        }
        if (/<img\b/i.test(raw) && !/data-line-start=/.test(raw)) {
          return `<div class="ocr-html-img-host" data-line-start="${s}" data-line-end="${e}" data-block-type="figure">${raw}</div>`;
        }
      }
      return raw;
    };

    return md;
  }

  // =========================================================================
  // 2. OCR Page Splitter (MinerU / Marker / Mathpix / LaTeX / HTML Breaks)
  // =========================================================================
  function parsePageMarker(line) {
    const t = line.trim();
    if (!t) return null;

    // <!-- Page 3 -->, <!-- page: 3 -->, <!-- p.3 -->, <!-- 第3页 -->
    let m = t.match(/^<!--\s*(?:page|p\.?)\s*[:#\-]?\s*(\d+)\s*-->$/i);
    if (m) return { pageNum: parseInt(m[1], 10), label: `第 ${m[1]} 页` };

    m = t.match(/^<!--\s*第\s*(\d+)\s*页\s*-->$/i);
    if (m) return { pageNum: parseInt(m[1], 10), label: `第 ${m[1]} 页` };

    if (/^<!--\s*page\s*-->$/i.test(t)) return { pageNum: null, label: null };

    // Marker OCR pagination format: {3}------------------------------------------------
    m = t.match(/^\{(\d+)\}-{3,}$/);
    if (m) {
      const p = parseInt(m[1], 10) + 1;
      return { pageNum: p, label: `第 ${p} 页` };
    }

    // LaTeX / Pandoc breaks
    if (/^\\(pagebreak|newpage|clearpage)$/.test(t)) {
      return { pageNum: null, label: null };
    }

    // HTML page break divs / hrs
    if (/^<div[^>]*page-break[^>]*>.*<\/div>$/i.test(t) || /^<hr[^>]*page-break[^>]*\/?>$/i.test(t)) {
      return { pageNum: null, label: null };
    }

    // Explicit bracket marker: [Page 3]
    m = t.match(/^\[(?:page|第)\s*(\d+)\s*页?\]$/i);
    if (m) return { pageNum: parseInt(m[1], 10), label: `第 ${m[1]} 页` };

    return null;
  }

  function splitIntoPages(markdown) {
    const normalized = markdown.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
    const lines = normalized.split('\n');

    const pages = [];
    let currentLines = [];
    let currentStart = 0;
    let currentLabel = '第 1 页';
    let currentPageNum = 1;
    let inFence = false;
    let fenceChar = '';

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const fenceMatch = line.match(/^\s*(`{3,}|~{3,})/);
      if (fenceMatch) {
        const ch = fenceMatch[1][0];
        if (!inFence) {
          inFence = true;
          fenceChar = ch;
        } else if (ch === fenceChar) {
          inFence = false;
        }
      }

      if (!inFence) {
        const marker = parsePageMarker(line);
        if (marker) {
          const hasContent = currentLines.some(function (l) { return l.trim().length > 0; });
          if (hasContent) {
            pages.push({
              page: pages.length + 1,
              label: currentLabel,
              startLine: currentStart,
              endLine: i,
              text: currentLines.join('\n')
            });
            currentLines = [];
          }
          currentStart = i + 1;
          currentPageNum = marker.pageNum != null ? marker.pageNum : (pages.length + 1);
          currentLabel = marker.label || `第 ${currentPageNum} 页`;
          continue;
        }
      }

      currentLines.push(line);
    }

    if (currentLines.some(function (l) { return l.trim().length > 0; }) || pages.length === 0) {
      pages.push({
        page: pages.length + 1,
        label: currentLabel,
        startLine: currentStart,
        endLine: lines.length,
        text: currentLines.join('\n')
      });
    }

    return pages;
  }

  // =========================================================================
  // 3. Single-Pass Linear Math & OCR Image Preprocessor (Line-Preserving!)
  // =========================================================================
  const STANDALONE_MATH_ENVS = new Set([
    'equation', 'equation*',
    'align', 'align*', 'aligned',
    'alignat', 'alignat*', 'alignedat',
    'gather', 'gather*', 'gathered',
    'multline', 'multline*',
    'eqnarray', 'eqnarray*',
    'flalign', 'flalign*',
    'split', 'subequations',
    'cases', 'dcases', 'rcases', 'drcases',
    'matrix', 'pmatrix', 'bmatrix', 'Bmatrix', 'vmatrix', 'Vmatrix', 'smallmatrix',
    'array', 'CD'
  ]);

  function isEscaped(str, idx) {
    let slashes = 0;
    for (let k = idx - 1; k >= 0 && str.charCodeAt(k) === 92; k--) slashes++;
    return (slashes % 2) === 1;
  }

  function countNewlines(str) {
    let c = 0;
    for (let i = 0; i < str.length; i++) {
      if (str.charCodeAt(i) === 10) c++;
    }
    return c;
  }

  function looksLikePlainCurrency(expr) {
    const trimmed = expr.trim();
    if (!trimmed) return true;
    const hasLatexOrMath = /[\\^_={}<>+\-*/|()]/.test(trimmed);
    // Multi-line without any LaTeX/math syntax is likely an unclosed price sign
    if (trimmed.indexOf('\n') !== -1 && !hasLatexOrMath) return true;
    // Price followed by prose words without math operators: "$50 to $100", "$100 美元..."
    if (/^\d[\d,.]*\s+[A-Za-z\u4e00-\u9fa5]/.test(trimmed) && !hasLatexOrMath) return true;
    return false;
  }

  function matchEnvBlock(str, startIdx) {
    const head = str.slice(startIdx).match(/^\\begin\{([A-Za-z*]+)\}/);
    if (!head) return null;
    const envName = head[1];
    if (!STANDALONE_MATH_ENVS.has(envName)) return null;

    const openTag = `\\begin{${envName}}`;
    const closeTag = `\\end{${envName}}`;
    let depth = 1;
    let pos = startIdx + openTag.length;

    while (pos < str.length && depth > 0) {
      const nextOpen = str.indexOf(openTag, pos);
      const nextClose = str.indexOf(closeTag, pos);
      if (nextClose === -1) return null;
      if (nextOpen !== -1 && nextOpen < nextClose) {
        depth++;
        pos = nextOpen + openTag.length;
      } else {
        depth--;
        pos = nextClose + closeTag.length;
      }
    }
    return depth === 0 ? { end: pos, expr: str.slice(startIdx, pos) } : null;
  }

  function preprocessPageMarkdown(rawText, pageStartLine) {
    const mathStore = [];
    let out = '';
    let i = 0;
    let lineNum = pageStartLine;
    const len = rawText.length;

    function pushMath(expr, display, startLine, rawMatched, standalone) {
      const nlCount = countNewlines(rawMatched);
      const endLine = startLine + nlCount + 1;
      const id = mathStore.length;
      mathStore.push({
        expr: expr,
        display: display,
        standalone: Boolean(standalone),
        startLine: startLine,
        endLine: endLine
      });
      lineNum += nlCount;
      // Preserve blockquote prefix if display math sat inside a Markdown blockquote
      const bqMatch = display ? rawMatched.match(/\n([ \t]*>+[ \t]?)/) : null;
      const linePad = bqMatch ? `\n${bqMatch[1]}`.repeat(nlCount) : '\n'.repeat(nlCount);
      return `<span class="coypu-math-placeholder" data-math-id="${id}"></span>` + linePad;
    }

    while (i < len) {
      const ch = rawText[i];
      const atLineStart = (i === 0 || rawText.charCodeAt(i - 1) === 10);

      // 1. Fenced code block at line start (``` or ~~~) -> pass through untouched
      if (atLineStart) {
        const fenceMatch = rawText.slice(i).match(/^[ \t]{0,3}(`{3,}|~{3,})[^\n]*/);
        if (fenceMatch) {
          const fenceChars = fenceMatch[1];
          const fenceChar = fenceChars[0];
          const fenceLen = fenceChars.length;
          let endPos = rawText.indexOf('\n', i);
          if (endPos === -1) {
            out += rawText.slice(i);
            break;
          }
          let scan = endPos + 1;
          let closedPos = len;
          while (scan < len) {
            let nl = rawText.indexOf('\n', scan);
            if (nl === -1) nl = len;
            const lineText = rawText.slice(scan, nl);
            const closeRe = new RegExp(`^[ \\t]{0,3}${fenceChar}{${fenceLen},}[ \\t]*$`);
            if (closeRe.test(lineText)) {
              closedPos = nl < len ? nl + 1 : nl;
              break;
            }
            scan = nl + 1;
          }
          const chunk = rawText.slice(i, closedPos);
          out += chunk;
          lineNum += countNewlines(chunk);
          i = closedPos;
          continue;
        }
      }

      // 2. Inline code span (`...`) not escaped by \ -> pass through untouched
      if (ch === '`' && !isEscaped(rawText, i)) {
        let tickLen = 1;
        while (i + tickLen < len && rawText[i + tickLen] === '`') tickLen++;
        const closer = '`'.repeat(tickLen);
        let searchPos = i + tickLen;
        let found = -1;
        while (searchPos < len) {
          const idx = rawText.indexOf(closer, searchPos);
          if (idx === -1) break;
          // Ensure exact tickLen (not part of longer backtick run)
          const beforeOk = idx === 0 || rawText[idx - 1] !== '`';
          const afterOk = idx + tickLen >= len || rawText[idx + tickLen] !== '`';
          if (beforeOk && afterOk) {
            const inner = rawText.slice(i + tickLen, idx);
            if (inner.indexOf('\n\n') === -1) {
              found = idx + tickLen;
            }
            break;
          }
          searchPos = idx + 1;
        }
        if (found !== -1) {
          const chunk = rawText.slice(i, found);
          out += chunk;
          lineNum += countNewlines(chunk);
          i = found;
          continue;
        }
        out += rawText.slice(i, i + tickLen);
        i += tickLen;
        continue;
      }

      // 3. Display math: $$ ... $$ (with safe recovery for OCR-truncated unclosed $$ \begin{...})
      if (ch === '$' && i + 1 < len && rawText[i + 1] === '$' && !isEscaped(rawText, i)) {
        let scan = i + 2;
        let closeIdx = -1;
        while (scan < len - 1) {
          if (rawText[scan] === '$' && rawText[scan + 1] === '$' && !isEscaped(rawText, scan)) {
            closeIdx = scan;
            break;
          }
          scan++;
        }
        if (closeIdx !== -1) {
          const rawMatched = rawText.slice(i, closeIdx + 2);
          const expr = rawText.slice(i + 2, closeIdx);
          if (expr.trim().length > 0) {
            const lineBefore = rawText.slice(rawText.lastIndexOf('\n', i - 1) + 1, i).replace(/^[ \t>]+/, '').trim();
            const nextNl = rawText.indexOf('\n', closeIdx + 2);
            const lineAfter = rawText.slice(closeIdx + 2, nextNl === -1 ? len : nextNl).trim();
            const standalone = (lineBefore.length === 0 && lineAfter.length === 0);
            out += pushMath(expr, true, lineNum, rawMatched, standalone);
            i = closeIdx + 2;
            continue;
          }
        } else if (/^\s*\\begin\{[A-Za-z*]+\}/.test(rawText.slice(i + 2, i + 40))) {
          // Unclosed OCR-truncated `$$ \begin{aligned}...`: close cleanly at blank line or next opening delimiter
          const truncEnd = findTruncatedMathBlockEnd(rawText, i + 2);
          const rawMatched = rawText.slice(i, truncEnd);
          const expr = rawText.slice(i + 2, truncEnd);
          if (expr.trim().length > 0) {
            out += pushMath(expr, true, lineNum, rawMatched, true);
            i = truncEnd;
            continue;
          }
        }
      }

      // 4. Display math: \[ ... \], \\[ ... \\], inline \( ... \), \\( ... \\),
      //    PLUS OCR-truncated unclosed `\[\begin{aligned}...` or literal `[\begin{aligned}...`
      if (ch === '[' && rawText.slice(i + 1, i + 40).match(/^\s*\\begin\{([A-Za-z*]+)\}/)) {
        const truncEnd = findTruncatedMathBlockEnd(rawText, i + 1);
        const rawMatched = rawText.slice(i, truncEnd);
        const expr = rawText.slice(i + 1, truncEnd).replace(/\\?\]\s*$/, '');
        if (expr.trim().length > 0) {
          out += pushMath(expr, true, lineNum, rawMatched, true);
          i = truncEnd;
          continue;
        }
      }

      if (ch === '\\' && !isEscaped(rawText, i)) {
        let openLen = 0;
        let closeStr = '';
        let isDisp = false;

        if (rawText[i + 1] === '[') {
          openLen = 2; closeStr = '\\]'; isDisp = true;
        } else if (rawText[i + 1] === '\\' && rawText[i + 2] === '[') {
          openLen = 3; closeStr = '\\\\]'; isDisp = true;
        } else if (rawText[i + 1] === '(') {
          openLen = 2; closeStr = '\\)'; isDisp = false;
        } else if (rawText[i + 1] === '\\' && rawText[i + 2] === '(') {
          openLen = 3; closeStr = '\\\\)'; isDisp = false;
        }

        if (openLen > 0) {
          let scan = i + openLen;
          let closeIdx = -1;
          while (scan < len) {
            const idx = rawText.indexOf(closeStr, scan);
            if (idx === -1) break;
            // Guard: if a new display delimiter \[ starts before closeStr, the first \[ was OCR-truncated!
            if (isDisp) {
              const nextOpen = rawText.indexOf('\\[', scan);
              if (nextOpen !== -1 && nextOpen < idx) {
                break;
              }
            }
            if (!isEscaped(rawText, idx)) {
              closeIdx = idx;
              break;
            }
            scan = idx + 1;
          }
          if (closeIdx !== -1) {
            const rawMatched = rawText.slice(i, closeIdx + closeStr.length);
            const expr = rawText.slice(i + openLen, closeIdx);
            if (expr.trim().length > 0) {
              out += pushMath(expr, isDisp, lineNum, rawMatched, isDisp);
              i = closeIdx + closeStr.length;
              continue;
            }
          } else if (isDisp && /^\s*\\begin\{[A-Za-z*]+\}/.test(rawText.slice(i + openLen, i + openLen + 40))) {
            // Unclosed OCR-truncated `\[\begin{aligned}...` -> close cleanly at blank line or next \[
            const truncEnd = findTruncatedMathBlockEnd(rawText, i + openLen);
            const rawMatched = rawText.slice(i, truncEnd);
            const expr = rawText.slice(i + openLen, truncEnd);
            if (expr.trim().length > 0) {
              out += pushMath(expr, true, lineNum, rawMatched, true);
              i = truncEnd;
              continue;
            }
          }
        }

        // 5. Standalone top-level \begin{env}...\end{env} (or OCR-truncated unclosed \begin{aligned}...)
        if (rawText.startsWith('\\begin{', i)) {
          const envMatch = matchEnvBlock(rawText, i);
          if (envMatch) {
            out += pushMath(envMatch.expr, true, lineNum, envMatch.expr, true);
            i = envMatch.end;
            continue;
          }
          const head = rawText.slice(i).match(/^\\begin\{([A-Za-z*]+)\}/);
          if (head && STANDALONE_MATH_ENVS.has(head[1])) {
            const truncEnd = findTruncatedMathBlockEnd(rawText, i);
            const rawMatched = rawText.slice(i, truncEnd);
            if (rawMatched.trim().length > head[0].length) {
              out += pushMath(rawMatched, true, lineNum, rawMatched, true);
              i = truncEnd;
              continue;
            }
          }
        }
      }

      // 6. Inline math: $ ... $ (supports OCR spaces `$ 2^n $`, inline matrices, escaped `\$`, trailing digits)
      if (ch === '$' && (i + 1 < len && rawText[i + 1] !== '$') && !isEscaped(rawText, i)) {
        let scan = i + 1;
        let closeIdx = -1;
        let blankLines = 0;
        let braceDepth = 0;
        let envDepth = 0;

        while (scan < len) {
          const c = rawText[scan];
          if (c === '\n') {
            // Stop at blank line (paragraph boundary)
            if (scan + 1 < len && rawText[scan + 1] === '\n') {
              blankLines++;
              break;
            }
            // Limit multi-line inline math scan to avoid runaway on stray $
            if (envDepth === 0 && braceDepth === 0 && countNewlines(rawText.slice(i + 1, scan)) >= 4) {
              break;
            }
          } else if (c === '\\') {
            if (rawText.startsWith('\\begin{', scan)) envDepth++;
            else if (rawText.startsWith('\\end{', scan) && envDepth > 0) envDepth--;
            scan += 2;
            continue;
          } else if (c === '{') {
            braceDepth++;
          } else if (c === '}' && braceDepth > 0) {
            braceDepth--;
          } else if (c === '$' && braceDepth === 0 && envDepth === 0) {
            // If $$ begins a new line, treat it as a separate display block rather than closing a stray $
            if (scan + 1 < len && rawText[scan + 1] === '$' && (scan === 0 || rawText[scan - 1] === '\n')) {
              break;
            }
            closeIdx = scan;
            break;
          }
          scan++;
        }

        if (closeIdx !== -1 && blankLines === 0) {
          const expr = rawText.slice(i + 1, closeIdx);
          if (expr.trim().length > 0 && !looksLikePlainCurrency(expr)) {
            const rawMatched = rawText.slice(i, closeIdx + 1);
            out += pushMath(expr, false, lineNum, rawMatched, false);
            i = closeIdx + 1;
            continue;
          }
        }
      }

      if (ch === '\n') lineNum++;
      out += ch;
      i++;
    }

    // Step E: Normalize OCR & Obsidian image syntaxes outside code blocks
    let text = normalizeImageSyntaxesOutsideCode(out);
    // Step F: Catch undelimited bare OCR LaTeX (e.g. `10K_a\leq[\mathrm{H}^+]}`, `\lg K&#x27;_{LaIn}`, `140\sim250\,^{\circ}C`)
    // BEFORE markdown-it turns `_` into <em>!
    text = protectBareOcrLatex(text, mathStore);
    return { processed: text, mathStore };
  }

  // Unambiguous LaTeX commands that indicate OCR-emitted bare math when delimiters were omitted
  const BARE_LATEX_CMD_RE = /\\(?:leq|geq|le|ge|neq|ne|sim|simeq|approx|equiv|propto|times|cdot|pm|mp|div|circ|degree|celsius|lg|ln|log|sin|cos|tan|cot|sec|csc|mathrm|mathbf|mathit|mathcal|mathbb|mathbbm|text|textbf|textit|ce|frac|dfrac|tfrac|sqrt|sum|prod|int|iint|oint|infty|partial|nabla|alpha|beta|gamma|delta|epsilon|varepsilon|zeta|eta|theta|vartheta|iota|kappa|lambda|mu|nu|xi|pi|rho|sigma|tau|upsilon|phi|varphi|chi|psi|omega|Gamma|Delta|Theta|Lambda|Xi|Pi|Sigma|Phi|Psi|Omega|rightarrow|leftarrow|leftrightarrow|Rightarrow|Leftarrow|Leftrightarrow|rightleftharpoons|leftharpoons|overline|underline|hat|bar|vec|tilde|dot|ddot|prime|bm|boldsymbol|operatorname|limits|left|right)(?![A-Za-z])/;

  function protectBareOcrLatex(text, mathStore) {
    // Shield fenced code, inline code, HTML tags (<...>), Markdown links/images, and URLs
    const shields = [];
    function shield(str) {
      const id = shields.length;
      shields.push(str);
      return `\uE000SHIELD_${id}\uE001`;
    }

    let s = text.replace(/(^|\n)([ \t]{0,3}(?:`{3,}|~{3,})[^\n]*\n[\s\S]*?\n[ \t]{0,3}(?:`{3,}|~{3,})[ \t]*(?=\n|$))/g, function (m) {
      return shield(m);
    });
    s = s.replace(/(`+)([^`\n]+?)\1/g, function (m) { return shield(m); });
    // Shield Markdown image/link destinations ![alt](dest) and [text](dest)
    s = s.replace(/!?\[[^\]]*\]\([^)\n]+\)/g, function (m) { return shield(m); });
    // Shield HTML tags (so attributes aren't touched, while inner text like <td>\lg K&#x27;_{LaIn}</td> IS scanned!)
    s = s.replace(/<[^>]+>/g, function (m) { return shield(m); });
    // Shield bare http(s) URLs
    s = s.replace(/https?:\/\/[^\s<>)\]]+/g, function (m) { return shield(m); });

    // Match contiguous ASCII math runs (allowing single spaces between math chunks like `\lg K&#x27;_{LaIn}`,
    // HTML entities like `&#x27;`, LaTeX thin spaces `\,`, and stray OCR `}`)
    // Stops cleanly at Chinese chars, tabs, newlines, pipes `|`, shielded placeholders, and prose punctuation.
    const bareChunkRe = /(?:[A-Za-z0-9_^{}[\]().,:+\-*/=<>'~%\\]|&#x?[0-9A-Za-z]+;|&[A-Za-z]+;)+(?: (?:[A-Za-z0-9_^{}[\]().,:+\-*/=<>'~%\\]|&#x?[0-9A-Za-z]+;|&[A-Za-z]+;)+)*/g;

    s = s.replace(bareChunkRe, function (candidate) {
      if (!BARE_LATEX_CMD_RE.test(candidate)) return candidate;
      // Ignore Windows paths like C:\Users\...
      if (/^[A-Za-z]:\\/.test(candidate)) return candidate;

      // Trim trailing standalone English prose words after a space (e.g. "\alpha = 0.05 and" -> "\alpha = 0.05")
      let trimmed = candidate;
      let trailing = '';
      const proseStopRe = /( (?:and|or|is|are|was|were|the|of|in|to|for|with|by|at|on|from|where|when|if|then|that|this|which|as|be|has|have|not|no|can|may|will|but|so)\b.*)$/i;
      const proseMatch = trimmed.match(proseStopRe);
      if (proseMatch) {
        trailing = proseMatch[1];
        trimmed = trimmed.slice(0, trimmed.length - trailing.length);
      }

      // Trim leading standalone English prose words before the math starts (e.g. "where \alpha = 1")
      let leading = '';
      const leadProseRe = /^((?:[A-Za-z]{2,}\s+)+)(?=[0-9\\(\[])/;
      const leadMatch = trimmed.match(leadProseRe);
      if (leadMatch && !/^(?:lg|ln|log|sin|cos|tan|pH|pKa|pKb|pOH)\s+$/i.test(leadMatch[1])) {
        leading = leadMatch[1];
        trimmed = trimmed.slice(leading.length);
      }

      // Trim trailing sentence punctuation (period/comma/colon/semicolon) unless part of \, \; \:
      const punctMatch = trimmed.match(/([.,;:])$/);
      if (punctMatch && !/\\$/.test(trimmed.slice(0, -1))) {
        trailing = punctMatch[1] + trailing;
        trimmed = trimmed.slice(0, -1);
      }

      if (!BARE_LATEX_CMD_RE.test(trimmed)) return candidate;

      const id = mathStore.length;
      mathStore.push({
        expr: trimmed,
        display: false,
        bare: true,
        rawOriginal: trimmed
      });
      return `${leading}<span class="coypu-math-placeholder" data-math-id="${id}"></span>${trailing}`;
    });

    return s.replace(/\uE000SHIELD_(\d+)\uE001/g, function (_m, idStr) {
      return shields[parseInt(idStr, 10)] || '';
    });
  }

  function normalizeImageSyntaxesOutsideCode(text) {
    // Protect fenced & inline code blocks while rewriting Obsidian/OCR image paths
    const codeStore = [];
    let safe = text.replace(/(^|\n)([ \t]{0,3}(?:`{3,}|~{3,})[^\n]*\n[\s\S]*?\n[ \t]{0,3}(?:`{3,}|~{3,})[ \t]*(?=\n|$))/g, function (m) {
      const id = codeStore.length;
      codeStore.push(m);
      return `<!--FIMG_CODE_${id}-->`;
    });
    safe = safe.replace(/(`+)([^`\n]+?)\1/g, function (m) {
      const id = codeStore.length;
      codeStore.push(m);
      return `<!--FIMG_CODE_${id}-->`;
    });

    // Obsidian ![[images/fig 1.png|500]]
    safe = safe.replace(/!\[\[([^\]|]+)(?:\|([^\]]+))?\]\]/g, function (_m, rawPath, meta) {
      const cleanPath = rawPath.trim().replace(/\\/g, '/');
      let widthAttr = '';
      let alt = cleanPath.split('/').pop() || '';
      if (meta) {
        const t = meta.trim();
        if (/^\d+(?:px|%)?$/.test(t)) {
          widthAttr = ` width="${t.replace(/px$/, '')}"`;
        } else {
          alt = t;
        }
      }
      return `<img src="${escapeAttr(cleanPath)}" alt="${escapeAttr(alt)}"${widthAttr} />`;
    });

    // Standard Markdown image with backslashes, spaces, or Chinese characters
    safe = safe.replace(/!\[([^\]]*)\]\(([^)\n<>]+)\)/g, function (match, alt, target) {
      let trimmed = target.trim();
      const titleMatch = trimmed.match(/^(.+?)\s+(".*"|'.*')$/);
      if (titleMatch) {
        let p = titleMatch[1].trim();
        if (!/^https?:|^data:/i.test(p)) p = p.replace(/\\/g, '/');
        if (/\s/.test(p)) return `![${alt}](<${p}> ${titleMatch[2]})`;
        return `![${alt}](${p} ${titleMatch[2]})`;
      }
      if (!/^https?:|^data:/i.test(trimmed)) trimmed = trimmed.replace(/\\/g, '/');
      if (/\s/.test(trimmed)) return `![${alt}](<${trimmed}>)`;
      return `![${alt}](${trimmed})`;
    });

    return safe.replace(/<!--FIMG_CODE_(\d+)-->/g, function (_m, idStr) {
      return codeStore[parseInt(idStr, 10)] || '';
    });
  }

  function escapeAttr(str) {
    return String(str)
      .replace(/&/g, '&amp;')
      .replace(/"/g, '&quot;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;');
  }

  // =========================================================================
  // 4. Hydrate KaTeX (OCR LaTeX Compatibility + Auto-Healer), Tables & Figures
  // =========================================================================
  function createDocumentKatexMacros() {
    return {
      '\\bm': '\\boldsymbol{#1}',
      '\\mathbbm': '\\mathbb{#1}',
      '\\emph': '\\textit{#1}',
      '\\argmax': '\\operatorname*{arg\\,max}',
      '\\argmin': '\\operatorname*{arg\\,min}',
      '\\softmax': '\\operatorname{softmax}',
      '\\diag': '\\operatorname{diag}',
      '\\tr': '\\operatorname{tr}',
      '\\rank': '\\operatorname{rank}',
      '\\sign': '\\operatorname{sign}',
      '\\Var': '\\operatorname{Var}',
      '\\Cov': '\\operatorname{Cov}',
      '\\degree': '^{\\circ}',
      '\\textdegree': '^{\\circ}',
      '\\celsius': '^{\\circ}\\mathrm{C}',
      '\\coloneqq': '\\mathrel{\\vcenter{:}}=',
      '\\eqqcolon': '=\\mathrel{\\vcenter{:}}',
      '\\llbracket': '[\\![',
      '\\rrbracket': ']\\!]',
      '\\hdots': '\\dots',
      '\\dotsm': '\\cdots'
    };
  }

  function decodeHtmlEntitiesInMath(str) {
    let s = String(str || '');
    // Decode hex numeric entities: &#x27; -> ', &#x2212; -> −, etc.
    s = s.replace(/&#x([0-9a-fA-F]+);/g, function (_m, hex) {
      const cp = parseInt(hex, 16);
      return isNaN(cp) ? _m : String.fromCodePoint(cp);
    });
    // Decode decimal numeric entities: &#39; -> ', &#160; -> space, etc.
    s = s.replace(/&#(\d+);/g, function (_m, dec) {
      const cp = parseInt(dec, 10);
      return isNaN(cp) ? _m : String.fromCodePoint(cp);
    });
    // Decode common named HTML entities emitted by OCR / HTML tables
    const named = {
      '&apos;': "'",
      '&quot;': '"',
      '&nbsp;': ' ',
      '&amp;': '&',
      '&lt;': '<',
      '&gt;': '>',
      '&minus;': '-',
      '&times;': '\\times ',
      '&divide;': '\\div ',
      '&plusmn;': '\\pm ',
      '&le;': '\\le ',
      '&leq;': '\\le ',
      '&ge;': '\\ge ',
      '&geq;': '\\ge ',
      '&ne;': '\\ne ',
      '&approx;': '\\approx ',
      '&infty;': '\\infty ',
      '&middot;': '\\cdot ',
      '&cdot;': '\\cdot ',
      '&deg;': '^{\\circ}'
    };
    s = s.replace(/&(?:apos|quot|nbsp|amp|lt|gt|minus|times|divide|plusmn|le|leq|ge|geq|ne|approx|infty|middot|cdot|deg);/g, function (ent) {
      return named[ent] !== undefined ? named[ent] : ent;
    });
    return s;
  }

  function findTruncatedMathBlockEnd(str, startIdx) {
    // End an unclosed OCR math block cleanly at the first blank line, next \[ or [\\begin, or EOF
    let pos = startIdx;
    const len = str.length;
    while (pos < len) {
      if (str[pos] === '\n') {
        // Blank line ends truncated OCR formula block
        if (pos + 1 < len && (str[pos + 1] === '\n' || /^[ \t]*\n/.test(str.slice(pos + 1)))) {
          return pos;
        }
        // Next line starting with a new display delimiter or Markdown heading ends truncated block
        const nextLine = str.slice(pos + 1, pos + 32);
        if (/^[ \t]*(?:\\\[|\$\$|\[\s*\\begin\{|#{1,6}\s|<!--)/.test(nextLine)) {
          return pos;
        }
      }
      pos++;
    }
    return len;
  }

  function balanceLatexEnvironments(str) {
    const stack = [];
    const tokenRe = /\\(begin|end)\{([A-Za-z*]+)\}/g;
    let m;
    while ((m = tokenRe.exec(str)) !== null) {
      if (m[1] === 'begin') {
        stack.push(m[2]);
      } else if (m[1] === 'end') {
        const idx = stack.lastIndexOf(m[2]);
        if (idx !== -1) stack.splice(idx, 1);
      }
    }
    let out = str;
    while (stack.length > 0) {
      const env = stack.pop();
      out += ` \\end{${env}}`;
    }
    return out;
  }

  function balanceCurlyBraces(str) {
    const openStack = [];
    const removeIndices = new Set();

    for (let i = 0; i < str.length; i++) {
      const ch = str[i];
      if (ch === '\\') {
        i++; // skip escaped char such as \{ or \}
        continue;
      }
      if (ch === '{') {
        openStack.push(i);
      } else if (ch === '}') {
        if (openStack.length > 0) {
          openStack.pop();
        } else {
          // Stray unmatched closing brace (e.g. `10K_a\leq[\mathrm{H}^+]}`)
          removeIndices.add(i);
        }
      }
    }

    let out = '';
    for (let i = 0; i < str.length; i++) {
      if (!removeIndices.has(i)) out += str[i];
    }
    if (openStack.length > 0 && openStack.length <= 4) {
      out += '}'.repeat(openStack.length);
    }
    return out;
  }

  function prepareLatexForKatex(rawExpr, displayMode, eqState) {
    let expr = String(rawExpr || '');

    // 1. Strip blockquote '>' prefixes from multi-line math inside blockquotes
    if (expr.indexOf('\n') !== -1) {
      expr = expr.replace(/^[ \t]*>+[ \t]?/gm, '');
    }
    expr = expr.trim();

    // 2. Decode ALL HTML entities emitted by OCR / HTML table converters (&#x27;, &#39;, &apos;, &lt;, &amp;, etc.)
    expr = decodeHtmlEntitiesInMath(expr);

    // 2b. Fix KaTeX empty-base superscript/subscript after spacing commands (e.g. `140\sim250\,^{\circ}C` -> `140\sim250\,{}^{\circ}C`)
    expr = expr.replace(/(\\(?:[,;:!]|quad|qquad|enspace|thinspace))([ \t]*[\^_])/g, '$1{}$2');
    expr = expr.replace(/^([\^_])/, '{}$1');

    // 3. Remove KaTeX-unsupported metadata commands while preserving tags & structure
    expr = expr
      .replace(/\\label\{[^{}]*\}/g, '')
      .replace(/\\begin\{subequations\}/g, '')
      .replace(/\\end\{subequations\}/g, '')
      .replace(/\\textnormal\{/g, '\\text{')
      .replace(/\\ensuremath\{/g, '{')
      .replace(/\\hspace\*\{/g, '\\hspace{')
      .replace(/\\vspace\*?\{[^{}]*\}/g, '')
      .replace(/\\(allowbreak|protect|relax|hfill)\b/g, '');

    // 4. Normalize KaTeX-unsupported standard LaTeX display environments
    // eqnarray / eqnarray* -> align / aligned (converting &=& to &=)
    expr = expr.replace(/\\begin\{eqnarray(\*?)\}([\s\S]*?)\\end\{eqnarray\1\}/g, function (_m, star, inner) {
      const fixedInner = inner.replace(/&\s*(=|\\approx|\\le|\\ge|\\ne|\\equiv|\\sim|\\propto|<|>)\s*&/g, '&$1 ');
      return star === '*'
        ? `\\begin{aligned}${fixedInner}\\end{aligned}`
        : `\\begin{align}${fixedInner}\\end{align}`;
    });

    // multline / multline* -> gathered
    expr = expr.replace(/\\begin\{multline\*?\}([\s\S]*?)\\end\{multline\*?\}/g, '\\begin{gathered}$1\\end{gathered}');

    // flalign / flalign* -> align / align*
    expr = expr.replace(/\\begin\{flalign(\*?)\}([\s\S]*?)\\end\{flalign\1\}/g, '\\begin{align$1}$2\\end{align$1}');

    // Standalone split -> aligned
    if (/\\begin\{split\}/.test(expr) && !/\\begin\{(equation|align|gather)/.test(expr)) {
      expr = expr.replace(/\\begin\{split\}/g, '\\begin{aligned}').replace(/\\end\{split\}/g, '\\end{aligned}');
    }

    // Collapse double-escaped row breaks (\\\\ at line end) inside multi-line environments
    if (/\\begin\{(aligned|align\*?|gather\*?|gathered|cases|dcases|rcases|array|[pbBvV]?matrix|smallmatrix)\}/.test(expr)) {
      expr = expr.replace(/\\\\\\\\([ \t]*(?:\[[^\]]*\])?[ \t]*\n)/g, '\\\\$1');
    }

    // 5. Handle display-only environments safely:
    // - If \begin{equation*}...\end{equation*} is used, unwrap cleanly
    expr = expr.replace(/^\\begin\{equation\*\}([\s\S]*)\\end\{equation\*\}$/, '$1').trim();

    // - If \begin{align} / \begin{equation} appears in inline mode or mixed with outer content, convert to aligned
    if (!displayMode) {
      expr = expr
        .replace(/\\begin\{equation\*?\}/g, '')
        .replace(/\\end\{equation\*?\}/g, '')
        .replace(/\\begin\{align\*?\}/g, '\\begin{aligned}')
        .replace(/\\end\{align\*?\}/g, '\\end{aligned}')
        .replace(/\\begin\{gather\*?\}/g, '\\begin{gathered}')
        .replace(/\\end\{gather\*?\}/g, '\\end{gathered}');
    } else {
      // Sequential numbering for numbered \begin{equation} without explicit \tag/\notag/\nonumber
      const eqMatch = expr.match(/^\\begin\{equation\}([\s\S]*)\\end\{equation\}$/);
      if (eqMatch) {
        const inner = eqMatch[1].trim();
        if (/\\(notag|nonumber)\b/.test(inner)) {
          expr = inner.replace(/\\(notag|nonumber)\b/g, '').trim();
        } else if (/\\tag\*?\{/.test(inner)) {
          expr = inner;
        } else if (eqState) {
          eqState.count += 1;
          expr = `${inner} \\tag{${eqState.count}}`;
        }
      }
    }

    // Strip \nonumber / \notag inside unnumbered environments where KaTeX rejects them
    if (/\\begin\{(aligned|gathered|cases|array)/.test(expr) && !/\\begin\{(align|gather|equation)\}/.test(expr)) {
      expr = expr.replace(/\\(nonumber|notag)\b/g, '');
    }

    return expr;
  }

  function healOcrLatex(expr, displayMode) {
    let s = expr;
    // 1. Replace full-width Chinese punctuation & Unicode math symbols accidentally OCR'd inside formulas
    const charMap = {
      '，': ',', '；': ';', '：': ':', '（': '(', '）': ')',
      '［': '[', '］': ']', '＝': '=', '＋': '+', '－': '-',
      '×': '\\times ', '÷': '\\div ', '≤': '\\le ', '≥': '\\ge ',
      '≠': '\\ne ', '≈': '\\approx ', '∞': '\\infty ', '±': '\\pm '
    };
    s = s.replace(/[，；：（）［］＝＋－×÷≤≥≠≈∞±]/g, function (c) { return charMap[c] || c; });

    // 2. Old-style \rm{...}, \bf{...}, \it{...} -> \mathrm{...}, \mathbf{...}, \mathit{...}
    s = s
      .replace(/\\rm\{/g, '\\mathrm{')
      .replace(/\\bf\{/g, '\\mathbf{')
      .replace(/\\it\{/g, '\\mathit{');

    // 3. Unwrap nested top-level environments that fail inside display/inline wrappers
    s = s
      .replace(/\\begin\{equation\*?\}/g, '')
      .replace(/\\end\{equation\*?\}/g, '')
      .replace(/\\begin\{align\*?\}/g, '\\begin{aligned}')
      .replace(/\\end\{align\*?\}/g, '\\end{aligned}')
      .replace(/\\begin\{gather\*?\}/g, '\\begin{gathered}')
      .replace(/\\end\{gather\*?\}/g, '\\end{gathered}')
      .replace(/\\(nonumber|notag)\b/g, '');

    // 4. Balance mismatched \left / \right delimiters (very common OCR artifact)
    const leftCount = (s.match(/\\left(?![A-Za-z])/g) || []).length;
    const rightCount = (s.match(/\\right(?![A-Za-z])/g) || []).length;
    if (leftCount > rightCount) {
      s = s + ' \\right.'.repeat(leftCount - rightCount);
    } else if (rightCount > leftCount) {
      s = '\\left. '.repeat(rightCount - leftCount) + s;
    }

    // 5. Clean OCR-truncated trailing row stubs (`\\&\quad\quad...`, `\\&`, `\&` at end) and auto-close unclosed \begin{aligned}...
    s = s.replace(/(?:\\\\|\\)?\s*&?(?:\s*\\(?:quad|qquad|,|;|:|!))*\s*$/, function (tail) {
      // Only strip if it actually contained a trailing row break `\\`, `\&`, or repeated `\quad`
      return /(?:\\\\|\\&|\\quad|\\qquad)/.test(tail) ? '' : tail;
    });
    s = balanceLatexEnvironments(s);

    // 6. Real stack-based curly brace balancing (removes stray extra `}` like `10K_a\leq[\mathrm{H}^+]}` AND closes missing `{`)
    s = balanceCurlyBraces(s);

    return s.trim();
  }

  function renderLatexWithFallback(rawExpr, displayMode, docMacros, eqState) {
    const normalized = prepareLatexForKatex(rawExpr, displayMode, eqState);
    const opts = {
      displayMode: displayMode,
      throwOnError: true,
      strict: false,
      trust: true,
      globalGroup: true,
      macros: docMacros
    };

    try {
      return { html: window.katex.renderToString(normalized, opts), hadError: false };
    } catch (_firstErr) {
      // Safe surgical OCR fallback healing
      const healed = healOcrLatex(normalized, displayMode);
      try {
        return { html: window.katex.renderToString(healed, opts), hadError: false };
      } catch (_secondErr) {
        return {
          html: window.katex.renderToString(healed, Object.assign({}, opts, { throwOnError: false })),
          hadError: true
        };
      }
    }
  }

  function hydrateMath(container, mathStore, docMacros, eqState) {
    const nodes = container.querySelectorAll('.coypu-math-placeholder');
    nodes.forEach(function (node) {
      const id = parseInt(node.getAttribute('data-math-id'), 10);
      const item = mathStore[id];
      if (!item) return;

      const result = renderLatexWithFallback(item.expr, item.display, docMacros, eqState);
      const rendered = result.html;
      const hadError = result.hadError;

      // Safety net for bare (undelimited) OCR LaTeX candidates: never show an error box if KaTeX rejects it
      if (item.bare && hadError) {
        node.replaceWith(document.createTextNode(item.rawOriginal || item.expr));
        return;
      }

      if (item.display) {
        const wrapper = document.createElement('div');
        wrapper.className = 'coypu-math-block coypu-block';
        wrapper.setAttribute('data-block-type', 'math');
        wrapper.setAttribute('data-line-start', String(item.startLine));
        wrapper.setAttribute('data-line-end', String(item.endLine));
        wrapper.setAttribute('data-latex', item.expr);
        wrapper.innerHTML = rendered;

        if (hadError) {
          const chip = document.createElement('div');
          chip.className = 'math-error-chip';
          chip.textContent = 'OCR 公式语法异常 · 双击即可在线修复';
          wrapper.appendChild(chip);
        }

        const bar = document.createElement('div');
        bar.className = 'math-hover-bar';

        const copyBtn = document.createElement('button');
        copyBtn.className = 'mini-pill-btn';
        copyBtn.textContent = '复制 LaTeX';
        copyBtn.addEventListener('click', function (ev) {
          ev.stopPropagation();
          navigator.clipboard && navigator.clipboard.writeText(item.expr.trim());
          postToSwift({ type: 'toast', message: '已复制 LaTeX 公式源码' });
        });

        const editBtn = document.createElement('button');
        editBtn.className = 'mini-pill-btn';
        editBtn.textContent = '编辑公式';
        editBtn.addEventListener('click', function (ev) {
          ev.stopPropagation();
          postToSwift({
            type: 'editBlock',
            startLine: item.startLine,
            endLine: item.endLine,
            blockType: 'math'
          });
        });

        bar.appendChild(copyBtn);
        bar.appendChild(editBtn);
        wrapper.appendChild(bar);

        const parentP = node.parentElement;
        if (parentP && parentP.tagName === 'P' && parentP.textContent.trim() === '' && parentP.querySelectorAll('.coypu-math-placeholder').length === 1) {
          parentP.replaceWith(wrapper);
        } else if (parentP && parentP.tagName === 'P') {
          // Display math appeared inline inside a paragraph: split cleanly without invalid <div> inside <p>
          wrapper.classList.add('inline-display-math');
          node.replaceWith(wrapper);
        } else {
          node.replaceWith(wrapper);
        }
      } else {
        const span = document.createElement('span');
        span.className = 'coypu-math-inline';
        span.innerHTML = rendered;
        node.replaceWith(span);
      }
    });
  }

  function hydrateTables(container) {
    const tables = Array.from(container.querySelectorAll('table'));
    tables.forEach(function (table) {
      if (table.closest('.table-scroll-wrapper')) return;
      const wrapper = document.createElement('div');
      wrapper.className = 'table-scroll-wrapper coypu-block';

      const host = table.closest('.ocr-html-table-host');
      const startLine = table.getAttribute('data-line-start') || (host && host.getAttribute('data-line-start')) || '0';
      const endLine = table.getAttribute('data-line-end') || (host && host.getAttribute('data-line-end')) || String(parseInt(startLine, 10) + 1);

      wrapper.setAttribute('data-block-type', 'table');
      wrapper.setAttribute('data-line-start', startLine);
      wrapper.setAttribute('data-line-end', endLine);

      table.parentNode.insertBefore(wrapper, table);
      wrapper.appendChild(table);
    });
  }

  function isLikelyCaptionElement(el) {
    if (!el || el.tagName !== 'P') return false;
    if (el.querySelector('img')) return false;
    const text = (el.textContent || '').trim();
    if (!text || text.length > 260) return false;
    if (/^(图\s*\d|图[:：]|Figure\s*\d|Fig\.?\s*\d|表\s*\d|Table\s*\d)/i.test(text)) {
      return true;
    }
    // Single italic paragraph directly under an image: *Caption text*
    if (el.children.length === 1 && el.children[0].tagName === 'EM' && text.length < 180) {
      return true;
    }
    return false;
  }

  function rewriteImageURL(rawSrc) {
    const trimmed = (rawSrc || '').trim();
    if (!trimmed) return '';
    if (/^(https?:|data:|coypumd:)/i.test(trimmed)) return trimmed;
    return `coypumd://doc-asset?src=${encodeURIComponent(trimmed)}&v=${state.assetToken}`;
  }

  function hydrateFiguresOnPage(pageBody, pageNumber, figuresOut) {
    // Handle standalone image paragraphs & HTML figure blocks
    const imgs = Array.from(pageBody.querySelectorAll('img'));
    const processedContainers = new Set();

    imgs.forEach(function (img) {
      const rawSrc = img.getAttribute('data-raw-src') || img.getAttribute('src') || '';
      img.setAttribute('data-raw-src', rawSrc);
      img.setAttribute('src', rewriteImageURL(rawSrc));
      img.removeAttribute('align');
      if (img.style) {
        img.style.float = 'none';
        img.style.position = 'static';
      }

      // If image sits inside a table cell, just make it clickable for lightbox without wrapping as block figure
      if (img.closest('table')) {
        img.addEventListener('click', function () {
          openLightbox(img, pageNumber, img.alt || rawSrc);
        });
        return;
      }

      // Determine block container for this image
      const existingFigure = img.closest('figure');
      const blockHost = existingFigure || img.closest('.ocr-html-img-host') || img.closest('p');
      if (!blockHost || processedContainers.has(blockHost)) return;

      // Check if paragraph only contains images (and optional whitespace/br)
      const isPureImageContainer = existingFigure ||
        blockHost.classList.contains('ocr-html-img-host') ||
        (blockHost.tagName === 'P' && (blockHost.textContent || '').trim().length === 0);

      if (!isPureImageContainer) {
        // Inline icon/image inside running prose
        img.style.display = 'inline-block';
        img.style.maxHeight = '1.5em';
        img.style.verticalAlign = 'middle';
        return;
      }

      processedContainers.add(blockHost);

      const containerImgs = Array.from(blockHost.querySelectorAll('img'));
      let startLine = parseInt(blockHost.getAttribute('data-line-start') || '0', 10);
      let endLine = parseInt(blockHost.getAttribute('data-line-end') || String(startLine + 1), 10);

      // Extract or pair caption
      let captionText = '';
      let captionHTML = '';
      const existingCap = existingFigure ? existingFigure.querySelector('figcaption') : null;
      const inlineHostText = blockHost.classList.contains('ocr-html-img-host') ? (blockHost.textContent || '').trim() : '';
      if (existingCap) {
        captionText = existingCap.textContent.trim();
        captionHTML = existingCap.innerHTML;
      } else if (inlineHostText.length > 0 && inlineHostText.length < 240) {
        captionText = inlineHostText;
        captionHTML = escapeAttr(inlineHostText);
      } else {
        const nextEl = blockHost.nextElementSibling;
        if (isLikelyCaptionElement(nextEl)) {
          captionText = nextEl.textContent.trim();
          captionHTML = nextEl.innerHTML;
          const nextEnd = parseInt(nextEl.getAttribute('data-line-end') || String(endLine), 10);
          if (nextEnd > endLine) endLine = nextEnd;
          nextEl.remove();
        } else if (containerImgs.length === 1 && containerImgs[0].alt) {
          captionText = containerImgs[0].alt.trim();
          captionHTML = escapeAttr(captionText);
        }
      }

      const figIndex = figuresOut.length;
      const figId = `coypu-fig-${figIndex}`;

      const figure = document.createElement('figure');
      figure.className = 'ocr-figure coypu-block';
      figure.id = figId;
      figure.setAttribute('data-page', String(pageNumber));
      figure.setAttribute('data-block-type', 'figure');
      figure.setAttribute('data-line-start', String(startLine));
      figure.setAttribute('data-line-end', String(endLine));

      // Hover control bar for precise OCR page correction & inspection
      const hoverBar = document.createElement('div');
      hoverBar.className = 'figure-hover-bar';

      const pageTag = document.createElement('span');
      pageTag.className = 'fig-page-tag';
      pageTag.textContent = `第 ${pageNumber} 页`;
      hoverBar.appendChild(pageTag);

      const upBtn = document.createElement('button');
      upBtn.className = 'mini-pill-btn';
      upBtn.textContent = '↑ 上一页';
      upBtn.title = '将此 OCR 图片移至上一页';
      upBtn.addEventListener('click', function (ev) {
        ev.stopPropagation();
        postToSwift({ type: 'moveFigure', line: startLine, direction: -1 });
      });

      const downBtn = document.createElement('button');
      downBtn.className = 'mini-pill-btn';
      downBtn.textContent = '↓ 下一页';
      downBtn.title = '将此 OCR 图片移至下一页';
      downBtn.addEventListener('click', function (ev) {
        ev.stopPropagation();
        postToSwift({ type: 'moveFigure', line: startLine, direction: 1 });
      });

      const editBtn = document.createElement('button');
      editBtn.className = 'mini-pill-btn';
      editBtn.textContent = '编辑';
      editBtn.addEventListener('click', function (ev) {
        ev.stopPropagation();
        postToSwift({ type: 'editBlock', startLine: startLine, endLine: endLine, blockType: 'figure' });
      });

      hoverBar.appendChild(upBtn);
      hoverBar.appendChild(downBtn);
      hoverBar.appendChild(editBtn);
      figure.appendChild(hoverBar);

      const media = document.createElement('div');
      media.className = 'ocr-figure-media' + (containerImgs.length > 1 ? ' multi-grid' : '');

      containerImgs.forEach(function (cImg) {
        const cRaw = cImg.getAttribute('data-raw-src') || '';
        const newImg = document.createElement('img');
        newImg.src = rewriteImageURL(cRaw);
        newImg.alt = cImg.alt || captionText;
        newImg.setAttribute('data-raw-src', cRaw);
        newImg.loading = 'eager';

        // Respect explicit reasonable width attributes from OCR HTML
        const wAttr = cImg.getAttribute('width');
        if (wAttr && /^\d+%$/.test(wAttr.trim())) {
          newImg.style.width = wAttr.trim();
        } else if (wAttr && /^\d+(?:px)?$/.test(wAttr.trim())) {
          const px = parseInt(wAttr, 10);
          if (px >= 80 && px <= 900) newImg.style.maxWidth = `${px}px`;
        }

        newImg.addEventListener('click', function (ev) {
          ev.stopPropagation();
          openLightbox(newImg, pageNumber, captionText || cRaw);
        });

        newImg.addEventListener('error', function () {
          const card = document.createElement('div');
          card.className = 'missing-image-card';
          card.innerHTML = `
            <div class="missing-image-title">OCR 图片未找到（第 ${pageNumber} 页 · 第 ${startLine + 1} 行）</div>
            <div class="missing-image-path">${escapeAttr(cRaw)}</div>
          `;
          const relinkBtn = document.createElement('button');
          relinkBtn.className = 'missing-image-btn';
          relinkBtn.textContent = '选择本地图片重新关联...';
          relinkBtn.addEventListener('click', function (ev) {
            ev.stopPropagation();
            postToSwift({ type: 'relinkImage', src: cRaw, line: startLine });
          });
          card.appendChild(relinkBtn);
          newImg.replaceWith(card);
        });

        media.appendChild(newImg);
      });

      figure.appendChild(media);

      if (captionHTML) {
        const cap = document.createElement('figcaption');
        cap.innerHTML = captionHTML;
        figure.appendChild(cap);
      }

      blockHost.replaceWith(figure);

      const firstRaw = containerImgs[0] ? (containerImgs[0].getAttribute('data-raw-src') || '') : '';
      figuresOut.push({
        id: figId,
        index: figIndex,
        src: firstRaw,
        resolvedPath: null,
        caption: captionText,
        page: pageNumber,
        line: startLine,
        missing: false
      });
    });
  }

  function attachBlockEditors(pageBody) {
    const blocks = pageBody.querySelectorAll('[data-line-start][data-block-type]');
    blocks.forEach(function (el) {
      el.classList.add('coypu-block');
      // Avoid adding duplicate pencil buttons inside nested elements
      if (el.querySelector(':scope > .block-edit-btn')) return;

      const startLine = parseInt(el.getAttribute('data-line-start') || '0', 10);
      const endLine = parseInt(el.getAttribute('data-line-end') || String(startLine + 1), 10);
      const blockType = el.getAttribute('data-block-type') || 'paragraph';

      if (blockType !== 'figure' && blockType !== 'math') {
        const btn = document.createElement('button');
        btn.className = 'block-edit-btn';
        btn.innerHTML = '✎';
        btn.title = '编辑此块源码（或双击此块）';
        btn.addEventListener('click', function (ev) {
          ev.stopPropagation();
          postToSwift({ type: 'editBlock', startLine, endLine, blockType });
        });
        el.appendChild(btn);
      }

      el.addEventListener('dblclick', function (ev) {
        // Do not trigger block edit when clicking buttons, highlights, images, or links
        if (ev.target.closest('button, a, mark.coypu-highlight, img')) return;
        const sel = window.getSelection();
        if (sel) sel.removeAllRanges();
        hidePopovers();
        postToSwift({ type: 'editBlock', startLine, endLine, blockType });
      });
    });
  }

  // =========================================================================
  // 5. Render Complete Document
  // =========================================================================
  function renderDocument(payload, annotations) {
    const prevScrollY = window.scrollY;
    state.markdown = payload.markdown || '';
    state.documentName = payload.documentName || '';
    state.assetToken = payload.assetToken || 0;
    state.annotations = Array.isArray(annotations) ? annotations : [];

    if (payload.settings) {
      applySettings(payload.settings);
    }

    hidePopovers();

    const pageSlices = splitIntoPages(state.markdown);
    const totalPages = pageSlices.length;
    state.totalPages = totalPages;
    if (payload.resetScroll) {
      state.currentSinglePage = 1;
    } else {
      state.currentSinglePage = Math.max(1, Math.min(state.currentSinglePage || 1, totalPages));
    }
    const tocOut = [];
    const pagesOut = [];
    const figuresOut = [];
    const slugCounts = {};
    const docMacros = createDocumentKatexMacros();
    const eqState = { count: 0 };

    root.innerHTML = '';

    pageSlices.forEach(function (slice) {
      const section = document.createElement('section');
      section.className = 'ocr-page';
      section.id = `coypu-page-${slice.page}`;
      section.setAttribute('data-page', String(slice.page));

      const header = document.createElement('header');
      header.className = 'ocr-page-header';
      header.innerHTML = `
        <span class="ocr-page-badge">${escapeAttr(slice.label)}</span>
        <span>${escapeAttr(state.documentName)}</span>
      `;
      section.appendChild(header);

      const pageBody = document.createElement('div');
      pageBody.className = 'ocr-page-body';

      const { processed, mathStore } = preprocessPageMarkdown(slice.text, slice.startLine);
      const md = createMarkdownEngine(slice.startLine);
      pageBody.innerHTML = md.render(processed);

      hydrateMath(pageBody, mathStore, docMacros, eqState);
      hydrateTables(pageBody);

      const figCountBefore = figuresOut.length;
      hydrateFiguresOnPage(pageBody, slice.page, figuresOut);
      const figCountOnPage = figuresOut.length - figCountBefore;

      // Extract Headings for TOC with unique IDs
      const headings = pageBody.querySelectorAll('h1, h2, h3, h4, h5, h6');
      headings.forEach(function (h) {
        const text = (h.textContent || '').trim();
        if (!text) return;
        const level = parseInt(h.tagName.substring(1), 10);
        const baseSlug = text.toLowerCase().replace(/[^\w\u4e00-\u9fa5]+/g, '-').replace(/^-+|-+$/g, '') || 'heading';
        slugCounts[baseSlug] = (slugCounts[baseSlug] || 0) + 1;
        const id = slugCounts[baseSlug] > 1 ? `h-${baseSlug}-${slugCounts[baseSlug]}` : `h-${baseSlug}`;
        h.id = id;
        const line = parseInt(h.getAttribute('data-line-start') || String(slice.startLine), 10);
        tocOut.push({ id, level, text, line, page: slice.page });
      });

      attachBlockEditors(pageBody);
      section.appendChild(pageBody);

      const footer = document.createElement('footer');
      footer.className = 'ocr-page-footer';
      footer.innerHTML = `
        <span>${slice.label} / 共 ${totalPages} 页</span>
        <span>${figCountOnPage > 0 ? `本页含 ${figCountOnPage} 幅插图` : '双击任意段落或公式可即时修改'}</span>
      `;
      section.appendChild(footer);

      root.appendChild(section);

      // First readable text preview for page navigator
      const previewEl = pageBody.querySelector('h1, h2, h3, p');
      const preview = previewEl ? (previewEl.textContent || '').trim().slice(0, 60) : '';
      pagesOut.push({
        page: slice.page,
        label: slice.label,
        startLine: slice.startLine,
        endLine: slice.endLine,
        preview,
        figureCount: figCountOnPage
      });
    });

    applyAnnotationsToDOM();

    postToSwift({
      type: 'outline',
      toc: tocOut,
      pages: pagesOut,
      figures: figuresOut
    });

    if (state.settings.pageMode === 'singlePage') {
      updateSinglePageLayout();
    } else if (payload.resetScroll) {
      window.scrollTo({ top: 0, behavior: 'instant' });
    } else {
      window.scrollTo({ top: prevScrollY, behavior: 'instant' });
    }

    reportScrollState();
  }

  // =========================================================================
  // 6. Settings Application (Apple Themes, Fonts, SinglePage / Paged / Continuous)
  // =========================================================================
  function applySettings(settings) {
    state.settings = settings;
    const themeClass = `theme-${settings.theme || 'system'}`;
    const h = document.documentElement;
    const b = document.body;

    [h, b].forEach(function (el) {
      el.classList.remove('theme-system', 'theme-paper', 'theme-sepia', 'theme-night');
      el.classList.add(themeClass);
    });

    b.classList.remove('font-sans', 'font-serif', 'font-mono');
    b.classList.add(`font-${settings.fontFamily || 'sans'}`);

    b.classList.remove('mode-singlePage', 'mode-paged', 'mode-continuous');
    b.classList.add(`mode-${settings.pageMode || 'paged'}`);

    b.classList.toggle('full-width', Boolean(settings.fullWidth));
    b.classList.toggle('fit-single-page', settings.pageMode === 'singlePage' && settings.fitSinglePage !== false);
    b.classList.toggle('hide-footers', settings.showPageFooters === false);

    const r = h.style;
    if (settings.fontSize) r.setProperty('--reader-font-size', `${settings.fontSize}px`);
    if (settings.lineHeight) r.setProperty('--reader-line-height', String(settings.lineHeight));
    if (settings.contentWidth) r.setProperty('--reader-max-width', `${settings.contentWidth}px`);

    updateSinglePageLayout();
  }

  function updateSinglePageLayout() {
    const isSingle = state.settings.pageMode === 'singlePage';
    const pages = Array.from(root.querySelectorAll('.ocr-page'));
    const total = pages.length || 1;
    state.totalPages = total;
    state.currentSinglePage = Math.max(1, Math.min(state.currentSinglePage || 1, total));

    if (!isSingle) {
      spBar.classList.add('hidden');
      pages.forEach(function (p) {
        p.classList.remove('active-single-page');
        p.style.transform = '';
        p.style.marginBottom = '';
      });
      return;
    }

    spBar.classList.remove('hidden');
    spIndicator.textContent = `第 ${state.currentSinglePage} / ${total} 页`;
    spPrevBtn.disabled = state.currentSinglePage <= 1;
    spNextBtn.disabled = state.currentSinglePage >= total;
    const fitActive = state.settings.fitSinglePage !== false;
    spFitBtn.classList.toggle('active', fitActive);
    spFitBtn.textContent = fitActive ? '适应整页 ✓' : '原始比例';

    let activePageEl = null;
    pages.forEach(function (p) {
      const pNum = parseInt(p.getAttribute('data-page') || '1', 10);
      const isActive = pNum === state.currentSinglePage;
      p.classList.toggle('active-single-page', isActive);
      p.style.transform = '';
      p.style.marginBottom = '';
      if (isActive) activePageEl = p;
    });

    if (activePageEl && fitActive) {
      requestAnimationFrame(function () {
        scaleSinglePageToFit(activePageEl);
      });
    }
    reportScrollState();
  }

  function scaleSinglePageToFit(pageEl) {
    if (!pageEl || state.settings.pageMode !== 'singlePage' || state.settings.fitSinglePage === false) return;
    pageEl.style.transform = 'none';
    const rect = pageEl.getBoundingClientRect();
    const availW = Math.max(200, window.innerWidth - 48);
    const availH = Math.max(200, window.innerHeight - 92);
    if (rect.width <= 0 || rect.height <= 0) return;

    const scale = Math.min(1, availW / rect.width, availH / rect.height);
    if (scale < 0.995) {
      pageEl.style.transformOrigin = 'center center';
      pageEl.style.transform = `scale(${scale.toFixed(4)})`;
    } else {
      pageEl.style.transform = '';
    }
  }

  function showSinglePage(pageNum) {
    const clamped = Math.max(1, Math.min(pageNum, state.totalPages || 1));
    state.currentSinglePage = clamped;
    updateSinglePageLayout();
    if (state.settings.fitSinglePage === false) {
      window.scrollTo({ top: 0, behavior: 'instant' });
    }
  }

  spPrevBtn.addEventListener('click', function () {
    showSinglePage(state.currentSinglePage - 1);
  });

  spNextBtn.addEventListener('click', function () {
    showSinglePage(state.currentSinglePage + 1);
  });

  spFitBtn.addEventListener('click', function () {
    postToSwift({ type: 'toggleFitSinglePage' });
  });

  window.addEventListener('resize', function () {
    if (state.settings.pageMode === 'singlePage' && state.settings.fitSinglePage !== false) {
      const active = root.querySelector('.ocr-page.active-single-page');
      if (active) scaleSinglePageToFit(active);
    }
  });

  // =========================================================================
  // 7. Sidecar Annotation Rendering & Context-Aware Anchoring
  // =========================================================================
  function setAnnotations(list) {
    state.annotations = Array.isArray(list) ? list : [];
    clearAllHighlightMarks();
    applyAnnotationsToDOM();
  }

  function clearAllHighlightMarks() {
    const marks = Array.from(root.querySelectorAll('mark.coypu-highlight'));
    marks.forEach(function (mark) {
      const parent = mark.parentNode;
      while (mark.firstChild) {
        parent.insertBefore(mark.firstChild, mark);
      }
      parent.removeChild(mark);
      parent.normalize();
    });
  }

  function collectHighlightableTextNodes(container) {
    const walker = document.createTreeWalker(container, NodeFilter.SHOW_TEXT, {
      acceptNode: function (node) {
        if (!node.nodeValue || !node.nodeValue.length) return NodeFilter.FILTER_REJECT;
        const parent = node.parentElement;
        if (!parent) return NodeFilter.FILTER_REJECT;
        if (parent.closest('.katex, .coypu-math-inline, .coypu-math-block, .block-edit-btn, .figure-hover-bar, .math-hover-bar, .ocr-page-header, .ocr-page-footer, script, style')) {
          return NodeFilter.FILTER_REJECT;
        }
        return NodeFilter.FILTER_ACCEPT;
      }
    });

    const nodes = [];
    let fullText = '';
    let n;
    while ((n = walker.nextNode())) {
      const start = fullText.length;
      fullText += n.nodeValue;
      nodes.push({ node: n, start: start, end: fullText.length });
    }
    return { nodes, fullText };
  }

  function applyAnnotationsToDOM() {
    if (!state.annotations.length) return;

    state.annotations.forEach(function (ann) {
      if (!ann.quote) return;
      const pageEl = document.getElementById(`coypu-page-${ann.page}`) || root;
      const searchTargets = pageEl === root ? [root] : [pageEl, root];

      for (let t = 0; t < searchTargets.length; t++) {
        const container = searchTargets[t];
        const { nodes, fullText } = collectHighlightableTextNodes(container);
        const matchIndex = findBestQuoteIndex(fullText, ann.quote, ann.prefix || '', ann.suffix || '');
        if (matchIndex !== -1) {
          wrapRangeInNodes(nodes, matchIndex, matchIndex + ann.quote.length, ann);
          break;
        }
      }
    });
  }

  function findBestQuoteIndex(fullText, quote, prefix, suffix) {
    let idx = fullText.indexOf(quote);
    if (idx === -1) return -1;

    // If unique occurrence, return immediately
    if (fullText.indexOf(quote, idx + 1) === -1) return idx;

    // Score multiple occurrences against saved prefix/suffix context
    let bestIdx = idx;
    let bestScore = -1;
    let pos = 0;
    while ((idx = fullText.indexOf(quote, pos)) !== -1) {
      let score = 0;
      if (prefix) {
        const actualPre = fullText.slice(Math.max(0, idx - prefix.length), idx);
        if (actualPre === prefix) score += 10;
        else if (actualPre.endsWith(prefix.slice(-8))) score += 4;
      }
      if (suffix) {
        const after = idx + quote.length;
        const actualSuf = fullText.slice(after, after + suffix.length);
        if (actualSuf === suffix) score += 10;
        else if (actualSuf.startsWith(suffix.slice(0, 8))) score += 4;
      }
      if (score > bestScore) {
        bestScore = score;
        bestIdx = idx;
      }
      pos = idx + 1;
    }
    return bestIdx;
  }

  function wrapRangeInNodes(nodes, startOffset, endOffset, ann) {
    // Wrap overlapping text nodes from back to front so earlier offsets stay intact
    const overlapping = nodes.filter(function (entry) {
      return entry.end > startOffset && entry.start < endOffset;
    }).reverse();

    overlapping.forEach(function (entry) {
      const localStart = Math.max(0, startOffset - entry.start);
      const localEnd = Math.min(entry.node.nodeValue.length, endOffset - entry.start);
      if (localEnd <= localStart) return;

      const range = document.createRange();
      range.setStart(entry.node, localStart);
      range.setEnd(entry.node, localEnd);

      const mark = document.createElement('mark');
      mark.className = `coypu-highlight hl-${ann.color || 'yellow'}`;
      if (ann.note && ann.note.trim().length > 0) {
        mark.classList.add('has-note');
        mark.title = ann.note;
      }
      mark.setAttribute('data-annotation-id', ann.id);
      mark.addEventListener('click', function (ev) {
        ev.stopPropagation();
        openAnnotationPopover(ann.id, mark.getBoundingClientRect());
      });

      try {
        range.surroundContents(mark);
      } catch (_) {}
    });
  }

  // =========================================================================
  // 8. Selection Popover & Existing Highlight Popover
  // =========================================================================
  function hidePopovers() {
    selPopover.classList.add('hidden');
    selComposer.classList.add('hidden');
    annPopover.classList.add('hidden');
    state.pendingSelection = null;
    state.activeAnnotationId = null;
  }

  function positionPopover(popover, rect) {
    popover.classList.remove('hidden');
    const pw = popover.offsetWidth || 260;
    const ph = popover.offsetHeight || 44;
    let left = rect.left + rect.width / 2 - pw / 2;
    left = Math.max(12, Math.min(left, window.innerWidth - pw - 12));
    let top = rect.top - ph - 10;
    if (top < 12) {
      top = rect.bottom + 10;
    }
    popover.style.left = `${Math.round(left)}px`;
    popover.style.top = `${Math.round(top)}px`;
  }

  function captureSelectionContext(range) {
    const quote = range.toString();
    const startEl = range.startContainer.nodeType === 3 ? range.startContainer.parentElement : range.startContainer;
    const pageEl = startEl ? startEl.closest('.ocr-page') : null;
    const blockEl = startEl ? startEl.closest('[data-line-start]') : null;
    const page = pageEl ? parseInt(pageEl.getAttribute('data-page') || '1', 10) : 1;
    const blockLine = blockEl ? parseInt(blockEl.getAttribute('data-line-start') || '0', 10) : 0;

    let prefix = '';
    let suffix = '';
    if (pageEl) {
      const { fullText } = collectHighlightableTextNodes(pageEl);
      const idx = fullText.indexOf(quote);
      if (idx !== -1) {
        prefix = fullText.slice(Math.max(0, idx - 24), idx);
        suffix = fullText.slice(idx + quote.length, idx + quote.length + 24);
      }
    }

    return { quote, prefix, suffix, page, blockLine };
  }

  document.addEventListener('mouseup', function (ev) {
    if (ev.target.closest('.floating-popover, .lightbox')) return;

    setTimeout(function () {
      const sel = window.getSelection();
      if (!sel || sel.isCollapsed) return;
      const text = sel.toString().trim();
      if (text.length < 1) return;

      const range = sel.getRangeAt(0);
      if (!root.contains(range.commonAncestorContainer)) return;

      const rect = range.getBoundingClientRect();
      if (rect.width === 0 && rect.height === 0) return;

      annPopover.classList.add('hidden');
      state.pendingSelection = captureSelectionContext(range);
      state.selectedColor = 'yellow';
      selNoteInput.value = '';
      selComposer.classList.add('hidden');
      updateColorDotSelection('#sel-color-dots', state.selectedColor);
      positionPopover(selPopover, rect);
    }, 10);
  });

  // Touch & Apple Pencil selection support on iPadOS (selectionchange fires instead of mouseup)
  let touchSelectionTimer = null;
  document.addEventListener('selectionchange', function () {
    if (!('ontouchstart' in window || navigator.maxTouchPoints > 0)) return;
    if (touchSelectionTimer) clearTimeout(touchSelectionTimer);
    touchSelectionTimer = setTimeout(function () {
      const sel = window.getSelection();
      if (!sel || sel.isCollapsed) return;
      if (!selComposer.classList.contains('hidden')) return;
      const text = sel.toString().trim();
      if (text.length < 1) return;
      const range = sel.getRangeAt(0);
      if (!root.contains(range.commonAncestorContainer)) return;
      const rect = range.getBoundingClientRect();
      if (rect.width === 0 && rect.height === 0) return;

      annPopover.classList.add('hidden');
      state.pendingSelection = captureSelectionContext(range);
      state.selectedColor = 'yellow';
      selNoteInput.value = '';
      selComposer.classList.add('hidden');
      updateColorDotSelection('#sel-color-dots', state.selectedColor);
      positionPopover(selPopover, rect);
    }, 260);
  });

  // Swipe left / right to flip pages on iPad in Whole-Page (singlePage) mode
  let swipeStartX = 0;
  let swipeStartY = 0;
  document.addEventListener('touchstart', function (ev) {
    if (state.settings.pageMode !== 'singlePage' || ev.touches.length !== 1) return;
    swipeStartX = ev.touches[0].clientX;
    swipeStartY = ev.touches[0].clientY;
  }, { passive: true });

  document.addEventListener('touchend', function (ev) {
    if (state.settings.pageMode !== 'singlePage' || ev.changedTouches.length !== 1) return;
    if (!lightbox.classList.contains('hidden')) return;
    const dx = ev.changedTouches[0].clientX - swipeStartX;
    const dy = ev.changedTouches[0].clientY - swipeStartY;
    if (Math.abs(dx) > 65 && Math.abs(dx) > Math.abs(dy) * 1.6) {
      if (dx < 0) showSinglePage(state.currentSinglePage + 1);
      else showSinglePage(state.currentSinglePage - 1);
    }
  }, { passive: true });

  document.addEventListener('mousedown', function (ev) {
    if (!ev.target.closest('.floating-popover') && !ev.target.closest('mark.coypu-highlight')) {
      hidePopovers();
    }
  });

  function updateColorDotSelection(containerSelector, activeColor) {
    document.querySelectorAll(`${containerSelector} .color-dot`).forEach(function (btn) {
      btn.classList.toggle('active', btn.getAttribute('data-color') === activeColor);
    });
  }

  // Click color dot in selection popover -> instant highlight if composer hidden, else select color
  document.querySelectorAll('#sel-color-dots .color-dot').forEach(function (btn) {
    btn.addEventListener('click', function () {
      const color = btn.getAttribute('data-color');
      state.selectedColor = color;
      updateColorDotSelection('#sel-color-dots', color);
      if (selComposer.classList.contains('hidden') && state.pendingSelection) {
        commitPendingAnnotation('');
      }
    });
  });

  selNoteBtn.addEventListener('click', function () {
    selComposer.classList.remove('hidden');
    selNoteInput.focus();
  });

  selCopyBtn.addEventListener('click', function () {
    if (state.pendingSelection) {
      navigator.clipboard && navigator.clipboard.writeText(state.pendingSelection.quote);
      postToSwift({ type: 'toast', message: '已复制选中内容' });
    }
    window.getSelection().removeAllRanges();
    hidePopovers();
  });

  selNoteCancel.addEventListener('click', function () {
    hidePopovers();
  });

  selNoteSave.addEventListener('click', function () {
    commitPendingAnnotation(selNoteInput.value.trim());
  });

  selNoteInput.addEventListener('keydown', function (ev) {
    if ((ev.metaKey || ev.ctrlKey) && ev.key === 'Enter') {
      ev.preventDefault();
      commitPendingAnnotation(selNoteInput.value.trim());
    } else if (ev.key === 'Escape') {
      hidePopovers();
    }
  });

  function commitPendingAnnotation(note) {
    if (!state.pendingSelection) return;
    const p = state.pendingSelection;
    postToSwift({
      type: 'addAnnotation',
      quote: p.quote,
      prefix: p.prefix,
      suffix: p.suffix,
      page: p.page,
      blockLine: p.blockLine,
      color: state.selectedColor,
      note: note
    });
    window.getSelection().removeAllRanges();
    hidePopovers();
  }

  // Existing Annotation Popover
  function openAnnotationPopover(id, rect) {
    const ann = state.annotations.find(function (a) { return a.id === id; });
    if (!ann) return;
    selPopover.classList.add('hidden');
    state.activeAnnotationId = id;
    annNoteInput.value = ann.note || '';
    updateColorDotSelection('#ann-color-dots', ann.color || 'yellow');
    positionPopover(annPopover, rect);
    postToSwift({ type: 'selectAnnotation', id: id });
  }

  document.querySelectorAll('#ann-color-dots .color-dot').forEach(function (btn) {
    btn.addEventListener('click', function () {
      if (!state.activeAnnotationId) return;
      const color = btn.getAttribute('data-color');
      updateColorDotSelection('#ann-color-dots', color);
      postToSwift({ type: 'updateAnnotation', id: state.activeAnnotationId, color: color });
    });
  });

  annSaveBtn.addEventListener('click', function () {
    if (!state.activeAnnotationId) return;
    postToSwift({ type: 'updateAnnotation', id: state.activeAnnotationId, note: annNoteInput.value });
    hidePopovers();
  });

  annNoteInput.addEventListener('keydown', function (ev) {
    if ((ev.metaKey || ev.ctrlKey) && ev.key === 'Enter') {
      ev.preventDefault();
      if (!state.activeAnnotationId) return;
      postToSwift({ type: 'updateAnnotation', id: state.activeAnnotationId, note: annNoteInput.value });
      hidePopovers();
    } else if (ev.key === 'Escape') {
      hidePopovers();
    }
  });

  annCloseBtn.addEventListener('click', hidePopovers);

  annDeleteBtn.addEventListener('click', function () {
    if (!state.activeAnnotationId) return;
    postToSwift({ type: 'deleteAnnotation', id: state.activeAnnotationId });
    hidePopovers();
  });

  // =========================================================================
  // 9. Apple Preview-Style Image Lightbox
  // =========================================================================
  function openLightbox(imgEl, pageNumber, caption) {
    state.lightboxZoom = 1;
    state.lightboxRawSrc = imgEl.getAttribute('data-raw-src') || '';
    lbImage.src = imgEl.src;
    lbImage.style.transform = 'scale(1)';
    lbZoomLabel.textContent = '100%';
    lbPagePill.textContent = `第 ${pageNumber} 页`;
    lbCaption.textContent = caption || state.lightboxRawSrc;
    lbDimensions.textContent = imgEl.naturalWidth ? `${imgEl.naturalWidth} × ${imgEl.naturalHeight} px` : '';
    lightbox.classList.remove('hidden');
  }

  function updateLightboxZoom(nextZoom) {
    state.lightboxZoom = Math.max(0.4, Math.min(3.5, nextZoom));
    lbImage.style.transform = `scale(${state.lightboxZoom})`;
    lbZoomLabel.textContent = `${Math.round(state.lightboxZoom * 100)}%`;
  }

  document.getElementById('lb-zoom-in').addEventListener('click', function () { updateLightboxZoom(state.lightboxZoom + 0.25); });
  document.getElementById('lb-zoom-out').addEventListener('click', function () { updateLightboxZoom(state.lightboxZoom - 0.25); });
  document.getElementById('lb-zoom-reset').addEventListener('click', function () { updateLightboxZoom(1); });
  document.getElementById('lb-close').addEventListener('click', function () { lightbox.classList.add('hidden'); });
  document.getElementById('lb-reveal').addEventListener('click', function () {
    postToSwift({ type: 'revealImage', src: state.lightboxRawSrc });
  });
  document.getElementById('lb-stage').addEventListener('click', function (ev) {
    if (ev.target === ev.currentTarget) lightbox.classList.add('hidden');
  });

  document.addEventListener('keydown', function (ev) {
    if (ev.key === 'Escape') {
      if (!lightbox.classList.contains('hidden')) {
        lightbox.classList.add('hidden');
      } else {
        hidePopovers();
      }
      return;
    }

    // Keyboard page turning in Whole-Page / Single-Page mode
    if (state.settings.pageMode === 'singlePage' && lightbox.classList.contains('hidden')) {
      const activeTag = (document.activeElement && document.activeElement.tagName || '').toUpperCase();
      if (activeTag === 'TEXTAREA' || activeTag === 'INPUT') return;
      if (ev.key === 'ArrowLeft' || ev.key === 'PageUp') {
        ev.preventDefault();
        showSinglePage(state.currentSinglePage - 1);
      } else if (ev.key === 'ArrowRight' || ev.key === 'PageDown') {
        ev.preventDefault();
        showSinglePage(state.currentSinglePage + 1);
      }
    }
  });

  // =========================================================================
  // 10. Scroll-Spy (Active Heading & Current Page) + Navigation API
  // =========================================================================
  let scrollTimer = null;
  function reportScrollState() {
    if (state.settings.pageMode === 'singlePage') {
      const activePageEl = root.querySelector('.ocr-page.active-single-page');
      const firstHeading = activePageEl ? activePageEl.querySelector('h1[id], h2[id], h3[id], h4[id], h5[id], h6[id]') : null;
      postToSwift({
        type: 'scrollState',
        activeHeadingId: firstHeading ? firstHeading.id : '',
        currentPage: state.currentSinglePage
      });
      return;
    }

    const pages = Array.from(root.querySelectorAll('.ocr-page'));
    let currentPage = 1;
    const viewportMid = window.innerHeight * 0.32;
    for (let i = 0; i < pages.length; i++) {
      const rect = pages[i].getBoundingClientRect();
      if (rect.top <= viewportMid) {
        currentPage = parseInt(pages[i].getAttribute('data-page') || '1', 10);
      } else {
        break;
      }
    }
    state.currentSinglePage = currentPage;

    const headings = Array.from(root.querySelectorAll('h1[id], h2[id], h3[id], h4[id], h5[id], h6[id]'));
    let activeHeadingId = headings.length ? headings[0].id : '';
    for (let i = 0; i < headings.length; i++) {
      const rect = headings[i].getBoundingClientRect();
      if (rect.top <= 110) {
        activeHeadingId = headings[i].id;
      } else {
        break;
      }
    }

    postToSwift({ type: 'scrollState', activeHeadingId, currentPage });
  }

  window.addEventListener('scroll', function () {
    if (scrollTimer) clearTimeout(scrollTimer);
    scrollTimer = setTimeout(reportScrollState, 90);
  }, { passive: true });

  function ensurePageVisibleForElement(el) {
    if (!el || state.settings.pageMode !== 'singlePage') return;
    const pageEl = el.closest('.ocr-page');
    if (pageEl) {
      const pageNum = parseInt(pageEl.getAttribute('data-page') || '1', 10);
      if (pageNum !== state.currentSinglePage) {
        showSinglePage(pageNum);
      }
    }
  }

  window.CoypuReader = {
    renderDocument: renderDocument,
    applySettings: applySettings,
    setAnnotations: setAnnotations,
    scrollToHeading: function (id) {
      const el = document.getElementById(id);
      if (el) {
        ensurePageVisibleForElement(el);
        el.scrollIntoView({ behavior: 'smooth', block: 'start' });
      }
    },
    scrollToPage: function (pageNum) {
      if (state.settings.pageMode === 'singlePage') {
        showSinglePage(pageNum);
        return;
      }
      const el = document.getElementById(`coypu-page-${pageNum}`);
      if (el) el.scrollIntoView({ behavior: 'smooth', block: 'start' });
    },
    scrollToFigure: function (figId) {
      const el = document.getElementById(figId);
      if (el) {
        ensurePageVisibleForElement(el);
        el.scrollIntoView({ behavior: 'smooth', block: 'center' });
        el.classList.add('flash-focus');
        setTimeout(function () { el.classList.remove('flash-focus'); }, 1400);
      }
    },
    scrollToAnnotation: function (annId) {
      const el = root.querySelector(`mark.coypu-highlight[data-annotation-id="${annId}"]`);
      if (el) {
        ensurePageVisibleForElement(el);
        el.scrollIntoView({ behavior: 'smooth', block: 'center' });
        el.classList.add('flash-highlight');
        setTimeout(function () { el.classList.remove('flash-highlight'); }, 1400);
      }
    },
    findText: function (query, backwards) {
      if (!query) return;
      window.find(query, false, Boolean(backwards), true, false, false, false);
    }
  };

  // Notify Swift that WebAssets are loaded and ready
  postToSwift({ type: 'ready' });
})();
