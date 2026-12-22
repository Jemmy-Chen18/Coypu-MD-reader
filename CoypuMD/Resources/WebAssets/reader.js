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
  const spPageInput = document.getElementById('sp-page-input');
  const spTotalSpan = document.getElementById('sp-total');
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
    totalPages: 1,
    pageSlices: [],
    hydratedPages: new Set(),
    docMacros: null,
    eqState: { count: 0 },
    slugMapByPage: {},
    figStartIndexByPage: {},
    renderGeneration: 0,
    intersectionObserver: null,
    bgHydrateTimer: null,
    singlePageFitBox: null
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
  // 2. Smart O(N) OCR Page Splitter + Automatic A4 Pagination
  //    Never leaves huge unpaginated textbooks stuck at "P.1"!
  // =========================================================================
  function parsePageMarker(line) {
    const t = line.trim();
    if (!t || t.length > 100) return null;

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

    if (/^\\(pagebreak|newpage|clearpage)$/.test(t)) {
      return { pageNum: null, label: null };
    }

    if (/^<div[^>]*page-break[^>]*>.*<\/div>$/i.test(t) || /^<hr[^>]*page-break[^>]*\/?>$/i.test(t)) {
      return { pageNum: null, label: null };
    }

    m = t.match(/^\[(?:page|第)\s*(\d+)\s*页?\]$/i);
    if (m) return { pageNum: parseInt(m[1], 10), label: `第 ${m[1]} 页` };

    m = t.match(/^={3,}\s*(?:page|第)\s*(\d+)\s*页?\s*={3,}$/i);
    if (m) return { pageNum: parseInt(m[1], 10), label: `第 ${m[1]} 页` };

    // Printed textbook OCR page footer line (e.g. "- 12 -" or "— 12 —" or "第 12 页")
    m = t.match(/^[-—·]\s*(\d{1,4})\s*[-—·]$/);
    if (m) return { pageNum: parseInt(m[1], 10), label: `第 ${m[1]} 页` };

    return null;
  }

  function findClosingFenceLine(lines, openIdx, fenceChar, fenceLen) {
    const limit = Math.min(lines.length, openIdx + 260);
    const closeRe = new RegExp(`^[ \\t]{0,3}${fenceChar}{${fenceLen},}[ \\t]*$`);
    for (let k = openIdx + 1; k < limit; k++) {
      if (closeRe.test(lines[k])) return k;
    }
    return -1;
  }

  function isLikelyCaptionRawLine(t) {
    if (!t || t.length > 240) return false;
    const stripped = t.replace(/^[*_\s]+|[*_\s]+$/g, '');
    if (/^(图\s*\d|图[:：]|Figure\s*\d|Fig\.?\s*\d|表\s*\d|Table\s*\d)/i.test(stripped)) return true;
    if (t.startsWith('*') && t.endsWith('*') && !t.startsWith('**')) return true;
    return false;
  }

  /**
   * Groups lines of a raw slice into indivisible atomic visual blocks (display math,
   * tables, fenced code, figure+caption pairs, headings, paragraphs) with estimated A4 height.
   */
  function groupAtomicBlocks(lines, baseLineOffset) {
    const blocks = [];
    let i = 0;
    const n = lines.length;

    while (i < n) {
      const line = lines[i];
      const t = line.trim();

      if (!t) {
        i++;
        continue;
      }

      const start = i;

      // 1. Bounded Fenced Code Block
      const fenceMatch = line.match(/^[ \t]{0,3}(`{3,}|~{3,})/);
      if (fenceMatch) {
        const closeLine = findClosingFenceLine(lines, i, fenceMatch[1][0], fenceMatch[1].length);
        if (closeLine !== -1) {
          const end = closeLine + 1;
          blocks.push({ start, end, weight: 46 + (end - start) * 21, isMajorHeading: false, isHeading: false });
          i = end;
          continue;
        }
      }

      // 2. HTML <table>...</table> block
      if (/^<table\b/i.test(t)) {
        let j = i;
        while (j < n && !/<\/table>/i.test(lines[j]) && j - i < 160) j++;
        const end = Math.min(n, j + 1);
        const rows = Math.max(2, end - start);
        blocks.push({ start, end, weight: Math.min(680, 48 + rows * 26), isMajorHeading: false, isHeading: false });
        i = end;
        continue;
      }

      // 3. GFM Markdown table block
      if (t.indexOf('|') !== -1 && i + 1 < n && /^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)+\|?\s*$/.test(lines[i + 1])) {
        let j = i + 2;
        while (j < n && lines[j].trim().indexOf('|') !== -1) j++;
        const rows = j - start;
        blocks.push({ start, end: j, weight: Math.min(680, 48 + rows * 34), isMajorHeading: false, isHeading: false });
        i = j;
        continue;
      }

      // 4. Multi-line Display Math $$ ... $$ or \[ ... \] or \begin{...}
      if (/^(?:\$\$|\\\[|\\begin\{(?:equation|align|aligned|gather|multline|eqnarray|flalign|cases|subequations))/.test(t)) {
        const singleLineClosed =
          (t.startsWith('$$') && t.length > 4 && t.endsWith('$$')) ||
          (t.startsWith('\\[') && t.endsWith('\\]'));
        if (singleLineClosed) {
          blocks.push({ start, end: i + 1, weight: 82, isMajorHeading: false, isHeading: false });
          i++;
          continue;
        }
        let j = i + 1;
        while (j < n && j - i < 65) {
          const jt = lines[j].trim();
          if (!jt && j + 1 < n && !lines[j + 1].trim()) break; // 2 consecutive blank lines safety stop
          if (/^#{1,6}\s/.test(jt)) break; // never swallow next heading
          if (jt.endsWith('$$') || jt.endsWith('\\]') || /^\\end\{(?:equation|align|aligned|gather|multline|eqnarray|flalign|cases|subequations)\*?\}$/.test(jt)) {
            j++;
            break;
          }
          j++;
        }
        blocks.push({ start, end: j, weight: 64 + (j - start) * 26, isMajorHeading: false, isHeading: false });
        i = j;
        continue;
      }

      // 5. Standalone Image + optional immediate caption (kept atomic!)
      if (/^!\[[^\]]*\]\([^)]+\)\s*$/.test(t) || /^!\[\[[^\]]+\]\]\s*$/.test(t) || /^<(?:p|div|figure)[^>]*>[\s\S]*?<img\b/i.test(t) || /^<img\b/i.test(t)) {
        let j = i + 1;
        if (/^<figure\b/i.test(t)) {
          while (j < n && !/<\/figure>/i.test(lines[j - 1]) && j - i < 15) j++;
        } else {
          // Attach immediate caption line (with at most 1 blank line between image & caption)
          if (j < n && isLikelyCaptionRawLine(lines[j].trim())) {
            j++;
          } else if (j + 1 < n && !lines[j].trim() && isLikelyCaptionRawLine(lines[j + 1].trim())) {
            j += 2;
          }
        }
        blocks.push({ start, end: j, weight: 310, isMajorHeading: false, isHeading: false });
        i = j;
        continue;
      }

      // 6. Heading (# ~ ######)
      const hMatch = t.match(/^(#{1,6})\s+/);
      if (hMatch) {
        const lvl = hMatch[1].length;
        blocks.push({
          start,
          end: i + 1,
          weight: lvl === 1 ? 82 : (lvl === 2 ? 64 : 52),
          isMajorHeading: lvl === 1,
          isHeading: true
        });
        i++;
        continue;
      }

      // 7. Blockquote
      if (t.startsWith('>')) {
        let j = i + 1;
        while (j < n && lines[j].trim().startsWith('>')) j++;
        let chars = 0;
        for (let k = start; k < j; k++) chars += lines[k].length;
        blocks.push({ start, end: j, weight: 34 + Math.max(j - start, Math.ceil(chars / 42)) * 26, isMajorHeading: false, isHeading: false });
        i = j;
        continue;
      }

      // 8. Normal paragraph / list lines (until blank line or new block starter)
      let j = i + 1;
      let totalChars = t.length;
      while (j < n) {
        const jt = lines[j].trim();
        if (!jt) break;
        if (/^(#{1,6}\s|`{3,}|~{3,}|\$\$|\\\[|<table\b|<figure\b|!\[)/i.test(jt)) break;
        totalChars += jt.length;
        j++;
        if (j - start >= 18) break; // prevent huge unbroken OCR wall-of-text from exceeding 1 page
      }
      const estVisualLines = Math.max(j - start, Math.ceil(totalChars / 44));
      blocks.push({ start, end: j, weight: 16 + estVisualLines * 27, isMajorHeading: false, isHeading: false });
      i = j;
    }

    return blocks;
  }

  function autoPaginateLines(lines, baseStartLine, targetBudget) {
    const blocks = groupAtomicBlocks(lines, baseStartLine);
    if (!blocks.length) {
      return [{
        startLine: baseStartLine,
        endLine: baseStartLine + lines.length,
        text: lines.join('\n')
      }];
    }

    const totalWeight = blocks.reduce(function (acc, b) { return acc + b.weight; }, 0);
    if (totalWeight <= targetBudget * 1.18) {
      return [{
        startLine: baseStartLine,
        endLine: baseStartLine + lines.length,
        text: lines.join('\n')
      }];
    }

    const chunks = [];
    let chunkStartLine = 0;
    let chunkEndLine = 0;
    let currentWeight = 0;
    let countInChunk = 0;

    for (let idx = 0; idx < blocks.length; idx++) {
      const b = blocks[idx];
      const nextBlock = idx + 1 < blocks.length ? blocks[idx + 1] : null;

      // Start fresh page before a major chapter (# H1) if current page is > 35% full
      const shouldBreakForChapter = b.isMajorHeading && countInChunk > 0 && currentWeight >= targetBudget * 0.35;

      // Avoid leaving a heading orphaned at the very bottom of a page
      const wouldOrphanHeading = b.isHeading && nextBlock && countInChunk > 0 && (currentWeight + b.weight + Math.min(nextBlock.weight, 140) > targetBudget);

      const wouldOverflow = countInChunk > 0 && (currentWeight + b.weight > targetBudget);

      if (shouldBreakForChapter || wouldOrphanHeading || wouldOverflow) {
        chunks.push({
          startLine: baseStartLine + chunkStartLine,
          endLine: baseStartLine + chunkEndLine,
          text: lines.slice(chunkStartLine, chunkEndLine).join('\n')
        });
        chunkStartLine = b.start;
        chunkEndLine = b.end;
        currentWeight = b.weight;
        countInChunk = 1;
      } else {
        if (countInChunk === 0) chunkStartLine = b.start;
        chunkEndLine = b.end;
        currentWeight += b.weight;
        countInChunk++;
      }
    }

    if (countInChunk > 0) {
      chunks.push({
        startLine: baseStartLine + chunkStartLine,
        endLine: baseStartLine + lines.length,
        text: lines.slice(chunkStartLine).join('\n')
      });
    }

    return chunks;
  }

  function splitIntoPages(markdown) {
    const normalized = markdown.replace(/^\uFEFF/, '').replace(/\r\n/g, '\n').replace(/\r/g, '\n');
    const lines = normalized.split('\n');

    const explicitPages = [];
    let currentLines = [];
    let currentStart = 0;
    let currentLabel = '第 1 页';
    let hasExplicitMarkers = false;

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];

      // Bounded fenced-code skip so a single stray OCR ``` never disables pagination!
      const fenceMatch = line.match(/^[ \t]{0,3}(`{3,}|~{3,})/);
      if (fenceMatch) {
        const closeIdx = findClosingFenceLine(lines, i, fenceMatch[1][0], fenceMatch[1].length);
        if (closeIdx !== -1) {
          for (let k = i; k <= closeIdx; k++) currentLines.push(lines[k]);
          i = closeIdx;
          continue;
        }
      }

      const marker = parsePageMarker(line);
      if (marker) {
        hasExplicitMarkers = true;
        const hasContent = currentLines.some(function (l) { return l.trim().length > 0; });
        if (hasContent) {
          explicitPages.push({
            label: currentLabel,
            startLine: currentStart,
            endLine: i,
            lines: currentLines
          });
          currentLines = [];
        }
        currentStart = i + 1;
        const nextNum = marker.pageNum != null ? marker.pageNum : (explicitPages.length + 1);
        currentLabel = marker.label || `第 ${nextNum} 页`;
        continue;
      }

      currentLines.push(line);
    }

    if (currentLines.some(function (l) { return l.trim().length > 0; }) || explicitPages.length === 0) {
      explicitPages.push({
        label: currentLabel,
        startLine: currentStart,
        endLine: lines.length,
        lines: currentLines
      });
    }

    // Tier 2: Auto-paginate unpaginated books (like 《高数第八版上册》) OR sub-split runaway oversized pages
    const finalPages = [];
    const A4_BUDGET = 940;
    const EXPLICIT_OVERFLOW_BUDGET = 2200;

    explicitPages.forEach(function (ep) {
      const needAutoSplit = !hasExplicitMarkers || ep.lines.length > 220;
      if (!needAutoSplit) {
        finalPages.push({
          page: finalPages.length + 1,
          label: ep.label,
          startLine: ep.startLine,
          endLine: ep.endLine,
          text: ep.lines.join('\n'),
          autoPaginated: false
        });
      } else {
        const budget = hasExplicitMarkers ? EXPLICIT_OVERFLOW_BUDGET : A4_BUDGET;
        const subChunks = autoPaginateLines(ep.lines, ep.startLine, budget);
        subChunks.forEach(function (sub, sIdx) {
          const pNum = finalPages.length + 1;
          const lbl = (!hasExplicitMarkers || subChunks.length > 1)
            ? `第 ${pNum} 页`
            : ep.label;
          finalPages.push({
            page: pNum,
            label: lbl,
            startLine: sub.startLine,
            endLine: sub.endLine,
            text: sub.text,
            autoPaginated: !hasExplicitMarkers || (sIdx > 0)
          });
        });
      }
    });

    return finalPages;
  }

  // =========================================================================
  // 3. Generic OCR Image Alt Filter (Removes Ugly "image" Labels Below Figures!)
  // =========================================================================
  function isGenericImageAlt(altText, rawSrc) {
    const a = String(altText || '').trim();
    if (!a) return true;
    const lower = a.toLowerCase();

    const genericExact = new Set([
      'image', 'img', 'picture', 'pic', 'photo', 'figure', 'fig',
      'diagram', 'chart', 'graph', 'screenshot', 'untitled',
      'alt', 'alt text', 'none', 'null', 'placeholder',
      '图片', '插图', '图像', '图', '示意图', '截图', '无'
    ]);
    if (genericExact.has(lower)) return true;

    // Generic numbered / extension placeholders like "image.png", "image 1", "img_02", "page_3_img_1.png"
    if (/^(?:image|img|picture|pic|photo|figure|fig|screenshot)[\s._\-]*\d*(?:\.[a-z0-9]{2,5})?$/i.test(lower)) {
      return true;
    }
    if (/^page[\s._\-]*\d+[\s._\-]*(?:img|image|fig|figure)[\s._\-]*\d*(?:\.[a-z0-9]{2,5})?$/i.test(lower)) {
      return true;
    }
    // Raw filename or extension (e.g. "a1b2c3d4.jpg")
    if (/\.(?:png|jpe?g|webp|gif|svg|bmp|tiff?|heic)$/i.test(lower)) {
      return true;
    }
    // Raw hex / hash / UUID generated by MinerU / PaddleOCR / Mathpix
    if (/^[a-f0-9_\-]{12,}$/i.test(lower)) {
      return true;
    }

    // Matches the basename or stem of rawSrc (e.g. ![fig1_arch](images/fig1_arch.png))
    if (rawSrc) {
      let decodedSrc = rawSrc;
      try { decodedSrc = decodeURIComponent(rawSrc); } catch (_) {}
      const base = decodedSrc.replace(/\\/g, '/').split('/').pop() || '';
      const stem = base.replace(/\.[^.]+$/, '');
      if (base && (lower === base.toLowerCase() || (stem && lower === stem.toLowerCase() && /^[a-z0-9_\-.\s]+$/i.test(stem) && stem.length < 48))) {
        return true;
      }
    }

    return false;
  }

  // =========================================================================
  // 4. Instant O(N) Pre-Scan for Full-Book TOC, Pages & Figures
  // =========================================================================
  function preScanOutline(pageSlices) {
    const tocOut = [];
    const pagesOut = [];
    const figuresOut = [];
    const slugCounts = {};
    const slugMapByPage = {};
    const figStartIndexByPage = {};

    pageSlices.forEach(function (slice) {
      const lines = slice.text.split('\n');
      const pageSlugs = [];
      let preview = '';
      let figCount = 0;
      figStartIndexByPage[slice.page] = figuresOut.length;

      for (let i = 0; i < lines.length; i++) {
        const line = lines[i];
        const t = line.trim();
        if (!t) continue;

        // Skip bounded fenced code blocks
        const fm = line.match(/^[ \t]{0,3}(`{3,}|~{3,})/);
        if (fm) {
          const closeIdx = findClosingFenceLine(lines, i, fm[1][0], fm[1].length);
          if (closeIdx !== -1) { i = closeIdx; continue; }
        }

        // Heading extraction
        const hm = t.match(/^(#{1,6})\s+(.+?)\s*#*$/);
        if (hm) {
          const level = hm[1].length;
          const cleanText = hm[2]
            .replace(/`([^`]+)`/g, '$1')
            .replace(/\*\*([^*]+)\*\*/g, '$1')
            .replace(/\*([^*]+)\*/g, '$1')
            .replace(/\$+/g, '')
            .trim();
          if (cleanText) {
            const baseSlug = cleanText.toLowerCase().replace(/[^\w\u4e00-\u9fa5]+/g, '-').replace(/^-+|-+$/g, '') || 'heading';
            slugCounts[baseSlug] = (slugCounts[baseSlug] || 0) + 1;
            const id = slugCounts[baseSlug] > 1 ? `h-${baseSlug}-${slugCounts[baseSlug]}` : `h-${baseSlug}`;
            pageSlugs.push(id);
            tocOut.push({ id, level, text: cleanText, line: slice.startLine + i, page: slice.page });
            if (!preview) preview = cleanText.slice(0, 60);
          }
          continue;
        }

        // Image extraction (Markdown ![alt](src), Obsidian ![[src]], HTML <img src="...">)
        let imgSrc = null;
        let imgAlt = '';
        const mdImg = t.match(/!\[([^\]]*)\]\((?:<([^>\n]+)>|([^)\n]+?)(?:\s+["'][^"']*["'])?)\)/);
        if (mdImg) {
          imgAlt = mdImg[1] || '';
          imgSrc = (mdImg[2] || mdImg[3] || '').trim();
        } else {
          const obsImg = t.match(/!\[\[([^\]|]+)(?:\|([^\]]+))?\]\]/);
          if (obsImg) {
            imgSrc = obsImg[1].trim();
            imgAlt = (obsImg[2] && !/^\d+(?:px|%)?$/.test(obsImg[2].trim())) ? obsImg[2].trim() : '';
          } else {
            const htmlImg = t.match(/<img\b[^>]*\bsrc=["']([^"']+)["'][^>]*>/i);
            if (htmlImg) {
              imgSrc = htmlImg[1].trim();
              const altM = t.match(/\balt=["']([^"']*)["']/i);
              imgAlt = altM ? altM[1] : '';
            }
          }
        }

        if (imgSrc) {
          const figIndex = figuresOut.length;
          let caption = isGenericImageAlt(imgAlt, imgSrc) ? '' : imgAlt.trim();
          // Peek next line for explicit caption
          if (!caption) {
            let nextLine = (i + 1 < lines.length) ? lines[i + 1].trim() : '';
            if (!nextLine && i + 2 < lines.length) nextLine = lines[i + 2].trim();
            if (isLikelyCaptionRawLine(nextLine)) {
              caption = nextLine.replace(/^[*_\s]+|[*_\s]+$/g, '');
            }
          }
          figuresOut.push({
            id: `coypu-fig-${figIndex}`,
            index: figIndex,
            src: imgSrc,
            resolvedPath: null,
            caption: caption,
            page: slice.page,
            line: slice.startLine + i,
            missing: false
          });
          figCount++;
          continue;
        }

        if (!preview && !/^(?:\$\$|\\\[|\\begin\{|<|---|\|)/.test(t)) {
          preview = t.replace(/[*_`>#]/g, '').trim().slice(0, 60);
        }
      }

      slugMapByPage[slice.page] = pageSlugs;
      pagesOut.push({
        page: slice.page,
        label: slice.label,
        startLine: slice.startLine,
        endLine: slice.endLine,
        preview: preview,
        figureCount: figCount
      });
    });

    return { tocOut, pagesOut, figuresOut, slugMapByPage, figStartIndexByPage };
  }

  // =========================================================================
  // 5. Fast O(N) Single-Pass Linear Math & OCR Image Preprocessor
  //    Zero O(N^2) rawText.slice(i) allocations & unclosed-delimiter safety!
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
    if (trimmed.indexOf('\n') !== -1 && !hasLatexOrMath) return true;
    if (/^\d[\d,.]*\s+[A-Za-z\u4e00-\u9fa5]/.test(trimmed) && !hasLatexOrMath) return true;
    return false;
  }

  function matchEnvBlock(str, startIdx) {
    const head = str.slice(startIdx, startIdx + 48).match(/^\\begin\{([A-Za-z*]+)\}/);
    if (!head) return null;
    const envName = head[1];
    if (!STANDALONE_MATH_ENVS.has(envName)) return null;

    const openTag = `\\begin{${envName}}`;
    const closeTag = `\\end{${envName}}`;
    let depth = 1;
    let pos = startIdx + openTag.length;
    const maxPos = Math.min(str.length, startIdx + 12000);

    while (pos < maxPos && depth > 0) {
      const nextOpen = str.indexOf(openTag, pos);
      const nextClose = str.indexOf(closeTag, pos);
      if (nextClose === -1 || nextClose > maxPos) return null;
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

  function findTruncatedMathBlockEnd(str, startIdx) {
    let pos = startIdx;
    const len = str.length;
    let linesSeen = 0;
    while (pos < len) {
      if (str.charCodeAt(pos) === 10) {
        linesSeen++;
        if (linesSeen > 45) return pos;
        const nextLine = str.slice(pos + 1, pos + 40);
        if (/^[ \t]*(?:\n|$)/.test(nextLine)) {
          return pos;
        }
        if (/^[ \t]*(?:\\\[|\$\$|\[\s*\\begin\{|#{1,6}\s|<!--)/.test(nextLine)) {
          return pos;
        }
      }
      pos++;
    }
    return len;
  }

  function preprocessPageMarkdown(rawText, pageStartLine) {
    const mathStore = [];
    const out = [];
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
      const bqMatch = display ? rawMatched.match(/\n([ \t]*>+[ \t]?)/) : null;
      const linePad = bqMatch ? `\n${bqMatch[1]}`.repeat(nlCount) : '\n'.repeat(nlCount);
      out.push(`<span class="coypu-math-placeholder" data-math-id="${id}"></span>`, linePad);
    }

    while (i < len) {
      const ch = rawText[i];
      const atLineStart = (i === 0 || rawText.charCodeAt(i - 1) === 10);

      // 1. Bounded fenced code block at line start (O(1) line slice, never swallows book on unclosed ```)
      if (atLineStart && (ch === '`' || ch === '~' || ch === ' ' || ch === '\t')) {
        let lineEnd = rawText.indexOf('\n', i);
        if (lineEnd === -1) lineEnd = len;
        const curLine = rawText.slice(i, lineEnd);
        const fenceMatch = curLine.match(/^[ \t]{0,3}(`{3,}|~{3,})/);
        if (fenceMatch) {
          const fenceChar = fenceMatch[1][0];
          const fenceLen = fenceMatch[1].length;
          const closeRe = new RegExp(`^[ \\t]{0,3}${fenceChar}{${fenceLen},}[ \\t]*$`);
          let scan = lineEnd + 1;
          let closedPos = -1;
          let fenceLines = 0;
          while (scan < len && fenceLines < 260) {
            let nl = rawText.indexOf('\n', scan);
            if (nl === -1) nl = len;
            if (closeRe.test(rawText.slice(scan, nl))) {
              closedPos = nl < len ? nl + 1 : nl;
              break;
            }
            scan = nl + 1;
            fenceLines++;
          }
          if (closedPos !== -1) {
            const chunk = rawText.slice(i, closedPos);
            out.push(chunk);
            lineNum += countNewlines(chunk);
            i = closedPos;
            continue;
          }
        }
      }

      // 2. Inline code span (`...`) not escaped by \
      if (ch === '`' && !isEscaped(rawText, i)) {
        let tickLen = 1;
        while (i + tickLen < len && rawText[i + tickLen] === '`') tickLen++;
        const closer = '`'.repeat(tickLen);
        let searchPos = i + tickLen;
        let found = -1;
        const maxSearch = Math.min(len, i + 4000);
        while (searchPos < maxSearch) {
          const idx = rawText.indexOf(closer, searchPos);
          if (idx === -1 || idx >= maxSearch) break;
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
          out.push(chunk);
          lineNum += countNewlines(chunk);
          i = found;
          continue;
        }
        out.push(rawText.slice(i, i + tickLen));
        i += tickLen;
        continue;
      }

      // 3. Display math: $$ ... $$ with unclosed-delimiter safety guards (never swallows chapters!)
      if (ch === '$' && i + 1 < len && rawText[i + 1] === '$' && !isEscaped(rawText, i)) {
        let scan = i + 2;
        let closeIdx = -1;
        let spanLines = 0;
        let consecutiveBlanks = 0;
        const maxScan = Math.min(len - 1, i + 12000);

        while (scan < maxScan) {
          const sc = rawText[scan];
          if (sc === '\n') {
            spanLines++;
            if (spanLines > 80) break;
            const nextSlice = rawText.slice(scan + 1, scan + 24);
            if (/^[ \t]*#{1,6}\s/.test(nextSlice)) break; // never cross Markdown heading
            if (/^[ \t]*(?:\n|$)/.test(nextSlice)) {
              consecutiveBlanks++;
              if (consecutiveBlanks >= 2) break;
            } else {
              consecutiveBlanks = 0;
            }
          } else if (sc === '$' && rawText[scan + 1] === '$' && !isEscaped(rawText, scan)) {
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
            pushMath(expr, true, lineNum, rawMatched, standalone);
            i = closeIdx + 2;
            continue;
          }
        } else if (/^\s*\\begin\{[A-Za-z*]+\}/.test(rawText.slice(i + 2, i + 42))) {
          const truncEnd = findTruncatedMathBlockEnd(rawText, i + 2);
          const rawMatched = rawText.slice(i, truncEnd);
          const expr = rawText.slice(i + 2, truncEnd);
          if (expr.trim().length > 0) {
            pushMath(expr, true, lineNum, rawMatched, true);
            i = truncEnd;
            continue;
          }
        }
      }

      // 4. OCR-truncated literal `[\begin{aligned}...`
      if (ch === '[' && rawText.slice(i + 1, i + 40).match(/^\s*\\begin\{([A-Za-z*]+)\}/)) {
        const truncEnd = findTruncatedMathBlockEnd(rawText, i + 1);
        const rawMatched = rawText.slice(i, truncEnd);
        const expr = rawText.slice(i + 1, truncEnd).replace(/\\?\]\s*$/, '');
        if (expr.trim().length > 0) {
          pushMath(expr, true, lineNum, rawMatched, true);
          i = truncEnd;
          continue;
        }
      }

      // 5. Display \[ ... \] / \\[ ... \\], inline \( ... \) / \\( ... \\), standalone \begin{...}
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
          const maxScan = Math.min(len, i + (isDisp ? 12000 : 3000));
          while (scan < maxScan) {
            const idx = rawText.indexOf(closeStr, scan);
            if (idx === -1 || idx >= maxScan) break;
            if (isDisp) {
              const nextOpen = rawText.indexOf('\\[', scan);
              if (nextOpen !== -1 && nextOpen < idx) break;
              const sliceBetween = rawText.slice(scan, idx);
              if (/\n[ \t]*#{1,6}\s/.test(sliceBetween)) break;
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
              pushMath(expr, isDisp, lineNum, rawMatched, isDisp);
              i = closeIdx + closeStr.length;
              continue;
            }
          } else if (isDisp && /^\s*\\begin\{[A-Za-z*]+\}/.test(rawText.slice(i + openLen, i + openLen + 40))) {
            const truncEnd = findTruncatedMathBlockEnd(rawText, i + openLen);
            const rawMatched = rawText.slice(i, truncEnd);
            const expr = rawText.slice(i + openLen, truncEnd);
            if (expr.trim().length > 0) {
              pushMath(expr, true, lineNum, rawMatched, true);
              i = truncEnd;
              continue;
            }
          }
        }

        if (rawText.startsWith('\\begin{', i)) {
          const envMatch = matchEnvBlock(rawText, i);
          if (envMatch) {
            pushMath(envMatch.expr, true, lineNum, envMatch.expr, true);
            i = envMatch.end;
            continue;
          }
          const head = rawText.slice(i, i + 48).match(/^\\begin\{([A-Za-z*]+)\}/);
          if (head && STANDALONE_MATH_ENVS.has(head[1])) {
            const truncEnd = findTruncatedMathBlockEnd(rawText, i);
            const rawMatched = rawText.slice(i, truncEnd);
            if (rawMatched.trim().length > head[0].length) {
              pushMath(rawMatched, true, lineNum, rawMatched, true);
              i = truncEnd;
              continue;
            }
          }
        }
      }

      // 6. Inline math: $ ... $
      if (ch === '$' && (i + 1 < len && rawText[i + 1] !== '$') && !isEscaped(rawText, i)) {
        let scan = i + 1;
        let closeIdx = -1;
        let blankLines = 0;
        let braceDepth = 0;
        let envDepth = 0;
        let nlSeen = 0;
        const maxScan = Math.min(len, i + 2500);

        while (scan < maxScan) {
          const c = rawText[scan];
          if (c === '\n') {
            nlSeen++;
            if (scan + 1 < len && rawText[scan + 1] === '\n') {
              blankLines++;
              break;
            }
            if (envDepth === 0 && braceDepth === 0 && nlSeen >= 4) {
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
            pushMath(expr, false, lineNum, rawMatched, false);
            i = closeIdx + 1;
            continue;
          }
        }
      }

      if (ch === '\n') lineNum++;
      out.push(ch);
      i++;
    }

    let text = normalizeImageSyntaxesOutsideCode(out.join(''));
    text = protectBareOcrLatex(text, mathStore);
    return { processed: text, mathStore };
  }

  function normalizeImageSyntaxesOutsideCode(text) {
    const codeStore = [];
    let safe = text.replace(/(^|\n)([ \t]{0,3}(?:`{3,}|~{3,})[^\n]*\n[\s\S]*?\n[ \t]{0,3}(?:`{3,}|~{3,})[ \t]*(?=\n|$))/g, function (m) {
      const id = codeStore.length;
      codeStore.push(m);
      return `\uE002IC_${id}\uE003`;
    });
    safe = safe.replace(/(`+)([^`\n]+?)\1/g, function (m) {
      const id = codeStore.length;
      codeStore.push(m);
      return `\uE002IC_${id}\uE003`;
    });

    safe = safe.replace(/!\[\[([^\]|]+)(?:\|([^\]]+))?\]\]/g, function (_m, rawPath, meta) {
      const cleanPath = rawPath.trim().replace(/\\/g, '/');
      let widthAttr = '';
      let alt = '';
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

    return safe.replace(/\uE002IC_(\d+)\uE003/g, function (_m, idStr) {
      return codeStore[parseInt(idStr, 10)] || '';
    });
  }

  const BARE_LATEX_CMD_RE = /\\(?:uwave|uline|uuline|dashuline|dotuline|sout|xout|leq|geq|le|ge|neq|ne|sim|simeq|approx|equiv|propto|times|cdot|pm|mp|div|circ|degree|celsius|lg|ln|log|sin|cos|tan|cot|sec|csc|arccot|arcsec|arccsc|sh|ch|th|cth|tg|ctg|arctg|arcctg|grad|rot|curl|mathrm|mathbf|mathit|mathcal|mathbb|mathbbm|text|textbf|textit|ce|frac|dfrac|tfrac|sqrt|sum|prod|int|iint|oint|infty|partial|nabla|alpha|beta|gamma|delta|epsilon|varepsilon|zeta|eta|theta|vartheta|iota|kappa|lambda|mu|nu|xi|pi|rho|sigma|tau|upsilon|phi|varphi|chi|psi|omega|Gamma|Delta|Theta|Lambda|Xi|Pi|Sigma|Phi|Psi|Omega|rightarrow|leftarrow|leftrightarrow|Rightarrow|Leftarrow|Leftrightarrow|rightleftharpoons|leftharpoons|overline|underline|hat|bar|vec|tilde|dot|ddot|prime|bm|boldsymbol|operatorname|limits|left|right)(?![A-Za-z])/;

  function protectBareOcrLatex(text, mathStore) {
    // Fast-path exit if there is no backslash at all in this page!
    if (text.indexOf('\\') === -1) return text;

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
    s = s.replace(/!?\[[^\]]*\]\([^)\n]+\)/g, function (m) { return shield(m); });
    s = s.replace(/<[^>]+>/g, function (m) { return shield(m); });
    s = s.replace(/https?:\/\/[^\s<>)\]]+/g, function (m) { return shield(m); });

    // Bare \uwave{...} / \uline{...} / \uuline{...} / \sout{...} — supports Chinese prose & math!
    s = s.replace(/\\(uwave|uline|uuline|dashuline|dotuline|sout|xout)\{([^}\n]+)\}/g, function (full, cmd, inner) {
      if (/[\\^_=<>]/.test(inner)) {
        const id = mathStore.length;
        mathStore.push({ expr: full, display: false, bare: true, rawOriginal: full });
        return shield(`<span class="coypu-math-placeholder" data-math-id="${id}"></span>`);
      }
      const clsMap = {
        uwave: 'coypu-uwave',
        uline: 'coypu-uline',
        uuline: 'coypu-uwave',
        dashuline: 'coypu-dashuline',
        dotuline: 'coypu-dotuline',
        sout: 'coypu-sout',
        xout: 'coypu-sout'
      };
      const cls = clsMap[cmd] || 'coypu-uwave';
      const style = cmd === 'uline' ? ' style="text-decoration: underline; text-underline-offset: 3px;"' : '';
      return shield(`<span class="${cls}"${style}>${escapeAttr(inner)}</span>`);
    });

    const bareChunkRe = /(?:[A-Za-z0-9_^{}[\]().,:+\-*/=<>'~%\\]|&#x?[0-9A-Za-z]+;|&[A-Za-z]+;)+(?: (?:[A-Za-z0-9_^{}[\]().,:+\-*/=<>'~%\\]|&#x?[0-9A-Za-z]+;|&[A-Za-z]+;)+)*/g;

    s = s.replace(bareChunkRe, function (candidate) {
      if (!BARE_LATEX_CMD_RE.test(candidate)) return candidate;
      if (/^[A-Za-z]:\\/.test(candidate)) return candidate;

      let trimmed = candidate;
      let trailing = '';
      const proseStopRe = /( (?:and|or|is|are|was|were|the|of|in|to|for|with|by|at|on|from|where|when|if|then|that|this|which|as|be|has|have|not|no|can|may|will|but|so)\b.*)$/i;
      const proseMatch = trimmed.match(proseStopRe);
      if (proseMatch) {
        trailing = proseMatch[1];
        trimmed = trimmed.slice(0, trimmed.length - trailing.length);
      }

      let leading = '';
      const leadProseRe = /^((?:[A-Za-z]{2,}\s+)+)(?=[0-9\\(\[])/;
      const leadMatch = trimmed.match(leadProseRe);
      if (leadMatch && !/^(?:lg|ln|log|sin|cos|tan|pH|pKa|pKb|pOH)\s+$/i.test(leadMatch[1])) {
        leading = leadMatch[1];
        trimmed = trimmed.slice(leading.length);
      }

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

  function escapeAttr(str) {
    return String(str)
      .replace(/&/g, '&amp;')
      .replace(/"/g, '&quot;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;');
  }

  // =========================================================================
  // 6. KaTeX Macros (incl. \uwave / ulem / 同济高数) & OCR Healing
  // =========================================================================
  function createDocumentKatexMacros() {
    return {
      // ulem underline & emphasis commands (wavy, single, double, dashed, dotted, strike)
      '\\uwave': '\\htmlClass{coypu-uwave}{#1}',
      '\\uline': '\\underline{#1}',
      '\\uuline': '\\underline{\\underline{#1}}',
      '\\dashuline': '\\htmlClass{coypu-dashuline}{#1}',
      '\\dotuline': '\\htmlClass{coypu-dotuline}{#1}',
      '\\sout': '\\htmlClass{coypu-sout}{#1}',
      '\\xout': '\\htmlClass{coypu-sout}{#1}',

      // Standard ML / Math / Physics macros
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
      '\\dotsm': '\\cdots',

      // Chinese Higher Math (同济高等数学) operators
      '\\arccot': '\\operatorname{arccot}',
      '\\arcsec': '\\operatorname{arcsec}',
      '\\arccsc': '\\operatorname{arccsc}',
      '\\sh': '\\operatorname{sh}',
      '\\ch': '\\operatorname{ch}',
      '\\th': '\\operatorname{th}',
      '\\cth': '\\operatorname{cth}',
      '\\arsh': '\\operatorname{arsh}',
      '\\arch': '\\operatorname{arch}',
      '\\arth': '\\operatorname{arth}',
      '\\tg': '\\operatorname{tg}',
      '\\ctg': '\\operatorname{ctg}',
      '\\arctg': '\\operatorname{arctg}',
      '\\arcctg': '\\operatorname{arcctg}',
      '\\cosec': '\\operatorname{cosec}',
      '\\grad': '\\operatorname{grad}',
      '\\rot': '\\operatorname{rot}',
      '\\curl': '\\operatorname{curl}',
      '\\dint': '\\displaystyle\\int'
    };
  }

  function decodeHtmlEntitiesInMath(str) {
    let s = String(str || '');
    s = s.replace(/&#x([0-9a-fA-F]+);/g, function (_m, hex) {
      const cp = parseInt(hex, 16);
      return isNaN(cp) ? _m : String.fromCodePoint(cp);
    });
    s = s.replace(/&#(\d+);/g, function (_m, dec) {
      const cp = parseInt(dec, 10);
      return isNaN(cp) ? _m : String.fromCodePoint(cp);
    });
    const named = {
      '&apos;': "'", '&quot;': '"', '&nbsp;': ' ',
      '&amp;': '&', '&lt;': '<', '&gt;': '>',
      '&minus;': '-', '&times;': '\\times ', '&divide;': '\\div ',
      '&plusmn;': '\\pm ', '&le;': '\\le ', '&leq;': '\\le ',
      '&ge;': '\\ge ', '&geq;': '\\ge ', '&ne;': '\\ne ',
      '&approx;': '\\approx ', '&infty;': '\\infty ',
      '&middot;': '\\cdot ', '&cdot;': '\\cdot ', '&deg;': '^{\\circ}'
    };
    s = s.replace(/&(?:apos|quot|nbsp|amp|lt|gt|minus|times|divide|plusmn|le|leq|ge|geq|ne|approx|infty|middot|cdot|deg);/g, function (ent) {
      return named[ent] !== undefined ? named[ent] : ent;
    });
    return s;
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
      out += ` \\end{${stack.pop()}}`;
    }
    return out;
  }

  function balanceCurlyBraces(str) {
    const openStack = [];
    const removeIndices = new Set();
    for (let i = 0; i < str.length; i++) {
      const ch = str[i];
      if (ch === '\\') { i++; continue; }
      if (ch === '{') {
        openStack.push(i);
      } else if (ch === '}') {
        if (openStack.length > 0) openStack.pop();
        else removeIndices.add(i);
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
    if (expr.indexOf('\n') !== -1) {
      expr = expr.replace(/^[ \t]*>+[ \t]?/gm, '');
    }
    expr = expr.trim();

    expr = decodeHtmlEntitiesInMath(expr);

    // Fix empty-base superscript/subscript after spacing commands (`140\sim250\,^{\circ}C` -> `140\sim250\,{}^{\circ}C`)
    expr = expr.replace(/(\\(?:[,;:!]|quad|qquad|enspace|thinspace))([ \t]*[\^_])/g, '$1{}$2');
    expr = expr.replace(/^([\^_])/, '{}$1');

    expr = expr
      .replace(/\\label\{[^{}]*\}/g, '')
      .replace(/\\begin\{subequations\}/g, '')
      .replace(/\\end\{subequations\}/g, '')
      .replace(/\\textnormal\{/g, '\\text{')
      .replace(/\\ensuremath\{/g, '{')
      .replace(/\\hspace\*\{/g, '\\hspace{')
      .replace(/\\vspace\*?\{[^{}]*\}/g, '')
      .replace(/\\(allowbreak|protect|relax|hfill)\b/g, '');

    expr = expr.replace(/\\begin\{eqnarray(\*?)\}([\s\S]*?)\\end\{eqnarray\1\}/g, function (_m, star, inner) {
      const fixedInner = inner.replace(/&\s*(=|\\approx|\\le|\\ge|\\ne|\\equiv|\\sim|\\propto|<|>)\s*&/g, '&$1 ');
      return star === '*'
        ? `\\begin{aligned}${fixedInner}\\end{aligned}`
        : `\\begin{align}${fixedInner}\\end{align}`;
    });

    expr = expr.replace(/\\begin\{multline\*?\}([\s\S]*?)\\end\{multline\*?\}/g, '\\begin{gathered}$1\\end{gathered}');
    expr = expr.replace(/\\begin\{flalign(\*?)\}([\s\S]*?)\\end\{flalign\1\}/g, '\\begin{align$1}$2\\end{align$1}');

    if (/\\begin\{split\}/.test(expr) && !/\\begin\{(equation|align|gather)/.test(expr)) {
      expr = expr.replace(/\\begin\{split\}/g, '\\begin{aligned}').replace(/\\end\{split\}/g, '\\end{aligned}');
    }

    if (/\\begin\{(aligned|align\*?|gather\*?|gathered|cases|dcases|rcases|array|[pbBvV]?matrix|smallmatrix)\}/.test(expr)) {
      expr = expr.replace(/\\\\\\\\([ \t]*(?:\[[^\]]*\])?[ \t]*\n)/g, '\\\\$1');
    }

    expr = expr.replace(/^\\begin\{equation\*\}([\s\S]*)\\end\{equation\*\}$/, '$1').trim();

    if (!displayMode) {
      expr = expr
        .replace(/\\begin\{equation\*?\}/g, '')
        .replace(/\\end\{equation\*?\}/g, '')
        .replace(/\\begin\{align\*?\}/g, '\\begin{aligned}')
        .replace(/\\end\{align\*?\}/g, '\\end{aligned}')
        .replace(/\\begin\{gather\*?\}/g, '\\begin{gathered}')
        .replace(/\\end\{gather\*?\}/g, '\\end{gathered}');
    } else {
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

    if (/\\begin\{(aligned|gathered|cases|array)/.test(expr) && !/\\begin\{(align|gather|equation)\}/.test(expr)) {
      expr = expr.replace(/\\(nonumber|notag)\b/g, '');
    }

    return expr;
  }

  function healOcrLatex(expr) {
    let s = expr;
    const charMap = {
      '，': ',', '；': ';', '：': ':', '（': '(', '）': ')',
      '［': '[', '］': ']', '＝': '=', '＋': '+', '－': '-',
      '×': '\\times ', '÷': '\\div ', '≤': '\\le ', '≥': '\\ge ',
      '≠': '\\ne ', '≈': '\\approx ', '∞': '\\infty ', '±': '\\pm '
    };
    s = s.replace(/[，；：（）［］＝＋－×÷≤≥≠≈∞±]/g, function (c) { return charMap[c] || c; });

    s = s
      .replace(/\\rm\{/g, '\\mathrm{')
      .replace(/\\bf\{/g, '\\mathbf{')
      .replace(/\\it\{/g, '\\mathit{');

    s = s
      .replace(/\\begin\{equation\*?\}/g, '')
      .replace(/\\end\{equation\*?\}/g, '')
      .replace(/\\begin\{align\*?\}/g, '\\begin{aligned}')
      .replace(/\\end\{align\*?\}/g, '\\end{aligned}')
      .replace(/\\begin\{gather\*?\}/g, '\\begin{gathered}')
      .replace(/\\end\{gather\*?\}/g, '\\end{gathered}')
      .replace(/\\(nonumber|notag)\b/g, '');

    const leftCount = (s.match(/\\left(?![A-Za-z])/g) || []).length;
    const rightCount = (s.match(/\\right(?![A-Za-z])/g) || []).length;
    if (leftCount > rightCount) {
      s = s + ' \\right.'.repeat(leftCount - rightCount);
    } else if (rightCount > leftCount) {
      s = '\\left. '.repeat(rightCount - leftCount) + s;
    }

    s = s.replace(/(?:\\\\|\\)?\s*&?(?:\s*\\(?:quad|qquad|,|;|:|!))*\s*$/, function (tail) {
      return /(?:\\\\|\\&|\\quad|\\qquad)/.test(tail) ? '' : tail;
    });
    s = balanceLatexEnvironments(s);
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
      const healed = healOcrLatex(normalized);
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
      if (item.bare && result.hadError) {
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
        wrapper.innerHTML = result.html;

        if (result.hadError) {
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
          postToSwift({ type: 'editBlock', startLine: item.startLine, endLine: item.endLine, blockType: 'math' });
        });

        bar.appendChild(copyBtn);
        bar.appendChild(editBtn);
        wrapper.appendChild(bar);

        const parentP = node.parentElement;
        if (parentP && parentP.tagName === 'P' && parentP.textContent.trim() === '' && parentP.querySelectorAll('.coypu-math-placeholder').length === 1) {
          parentP.replaceWith(wrapper);
        } else if (parentP && parentP.tagName === 'P') {
          wrapper.classList.add('inline-display-math');
          node.replaceWith(wrapper);
        } else {
          node.replaceWith(wrapper);
        }
      } else {
        const span = document.createElement('span');
        span.className = 'coypu-math-inline';
        span.innerHTML = result.html;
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

  function hydrateFiguresOnPage(pageBody, pageNumber, figStartIndex, isLargeBook) {
    const imgs = Array.from(pageBody.querySelectorAll('img'));
    const processedContainers = new Set();
    let localFigOffset = 0;

    imgs.forEach(function (img) {
      const rawSrc = img.getAttribute('data-raw-src') || img.getAttribute('src') || '';
      img.setAttribute('data-raw-src', rawSrc);
      img.setAttribute('src', rewriteImageURL(rawSrc));
      img.removeAttribute('align');
      if (img.style) {
        img.style.float = 'none';
        img.style.position = 'static';
      }

      if (img.closest('table')) {
        img.addEventListener('click', function () {
          openLightbox(img, pageNumber, isGenericImageAlt(img.alt, rawSrc) ? '' : img.alt);
        });
        return;
      }

      const existingFigure = img.closest('figure');
      const blockHost = existingFigure || img.closest('.ocr-html-img-host') || img.closest('p');
      if (!blockHost || processedContainers.has(blockHost)) return;

      const isPureImageContainer = existingFigure ||
        blockHost.classList.contains('ocr-html-img-host') ||
        (blockHost.tagName === 'P' && (blockHost.textContent || '').trim().length === 0);

      if (!isPureImageContainer) {
        img.style.display = 'inline-block';
        img.style.maxHeight = '1.5em';
        img.style.verticalAlign = 'middle';
        return;
      }

      processedContainers.add(blockHost);

      const containerImgs = Array.from(blockHost.querySelectorAll('img'));
      let startLine = parseInt(blockHost.getAttribute('data-line-start') || '0', 10);
      let endLine = parseInt(blockHost.getAttribute('data-line-end') || String(startLine + 1), 10);
      const firstRaw = containerImgs[0] ? (containerImgs[0].getAttribute('data-raw-src') || '') : '';

      // Caption extraction — STRICTLY filters out generic "image" / "img" / filename placeholders!
      let captionText = '';
      let captionHTML = '';
      const existingCap = existingFigure ? existingFigure.querySelector('figcaption') : null;
      const inlineHostText = blockHost.classList.contains('ocr-html-img-host') ? (blockHost.textContent || '').trim() : '';

      if (existingCap && !isGenericImageAlt(existingCap.textContent, firstRaw)) {
        captionText = existingCap.textContent.trim();
        captionHTML = existingCap.innerHTML;
      } else if (inlineHostText.length > 0 && inlineHostText.length < 240 && !isGenericImageAlt(inlineHostText, firstRaw)) {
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
        } else if (containerImgs.length === 1 && !isGenericImageAlt(containerImgs[0].alt, firstRaw)) {
          captionText = containerImgs[0].alt.trim();
          captionHTML = escapeAttr(captionText);
        }
      }

      const figId = `coypu-fig-${figStartIndex + localFigOffset}`;
      localFigOffset++;

      const figure = document.createElement('figure');
      figure.className = 'ocr-figure coypu-block';
      figure.id = figId;
      figure.setAttribute('data-page', String(pageNumber));
      figure.setAttribute('data-block-type', 'figure');
      figure.setAttribute('data-line-start', String(startLine));
      figure.setAttribute('data-line-end', String(endLine));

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
        newImg.alt = captionText || '';
        newImg.setAttribute('data-raw-src', cRaw);
        newImg.loading = (isLargeBook && pageNumber > 3) ? 'lazy' : 'eager';
        newImg.decoding = 'async';

        const wAttr = cImg.getAttribute('width');
        if (wAttr && /^\d+%$/.test(wAttr.trim())) {
          newImg.style.width = wAttr.trim();
        } else if (wAttr && /^\d+(?:px)?$/.test(wAttr.trim())) {
          const px = parseInt(wAttr, 10);
          if (px >= 80 && px <= 900) newImg.style.maxWidth = `${px}px`;
        }

        // Re-measure Whole-Page fit scale once image finishes decoding!
        newImg.addEventListener('load', function () {
          if (state.settings.pageMode === 'singlePage' && state.settings.fitSinglePage !== false && pageNumber === state.currentSinglePage) {
            const active = root.querySelector('.ocr-page.active-single-page');
            if (active) scaleSinglePageToFit(active);
          }
        });

        newImg.addEventListener('click', function (ev) {
          ev.stopPropagation();
          openLightbox(newImg, pageNumber, captionText || '');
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
    });
  }

  function attachBlockEditors(pageBody) {
    const blocks = pageBody.querySelectorAll('[data-line-start][data-block-type]');
    blocks.forEach(function (el) {
      el.classList.add('coypu-block');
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
        if (ev.target.closest('button, a, mark.coypu-highlight, img')) return;
        const sel = window.getSelection();
        if (sel) sel.removeAllRanges();
        hidePopovers();
        postToSwift({ type: 'editBlock', startLine, endLine, blockType });
      });
    });
  }

  // =========================================================================
  // 7. Progressive Page Hydration & Full Document Rendering
  // =========================================================================
  function cancelBackgroundHydration() {
    if (state.intersectionObserver) {
      state.intersectionObserver.disconnect();
      state.intersectionObserver = null;
    }
    if (state.bgHydrateTimer) {
      clearTimeout(state.bgHydrateTimer);
      state.bgHydrateTimer = null;
    }
  }

  function hydratePage(pageNum) {
    if (state.hydratedPages.has(pageNum)) return;
    const slice = state.pageSlices[pageNum - 1];
    const section = document.getElementById(`coypu-page-${pageNum}`);
    if (!slice || !section) return;

    state.hydratedPages.add(pageNum);
    section.classList.remove('page-pending');
    section.setAttribute('data-hydrated', 'true');

    const pageBody = section.querySelector('.ocr-page-body');
    if (!pageBody) return;

    const isLargeBook = state.totalPages > 14 || state.markdown.length > 180000;
    const { processed, mathStore } = preprocessPageMarkdown(slice.text, slice.startLine);
    const md = createMarkdownEngine(slice.startLine);
    pageBody.innerHTML = md.render(processed);

    hydrateMath(pageBody, mathStore, state.docMacros, state.eqState);
    hydrateTables(pageBody);
    hydrateFiguresOnPage(pageBody, slice.page, state.figStartIndexByPage[slice.page] || 0, isLargeBook);

    // Assign exact deterministic heading IDs matching preScanOutline
    const expectedSlugs = state.slugMapByPage[slice.page] || [];
    const headings = pageBody.querySelectorAll('h1, h2, h3, h4, h5, h6');
    let slugIdx = 0;
    headings.forEach(function (h) {
      const text = (h.textContent || '').trim();
      if (!text) return;
      if (slugIdx < expectedSlugs.length) {
        h.id = expectedSlugs[slugIdx++];
      } else {
        const fallback = text.toLowerCase().replace(/[^\w\u4e00-\u9fa5]+/g, '-').replace(/^-+|-+$/g, '') || 'heading';
        h.id = `h-${fallback}-p${slice.page}-${slugIdx++}`;
      }
    });

    attachBlockEditors(pageBody);
    applyAnnotationsOnContainer(section, pageNum);
  }

  function hydrateAllSync() {
    for (let p = 1; p <= state.totalPages; p++) {
      hydratePage(p);
    }
  }

  function scheduleBackgroundHydration(generation) {
    if (generation !== state.renderGeneration) return;
    let hydratedThisTick = 0;
    for (let p = 1; p <= state.totalPages && hydratedThisTick < 2; p++) {
      if (!state.hydratedPages.has(p)) {
        hydratePage(p);
        hydratedThisTick++;
      }
    }
    if (state.hydratedPages.size < state.totalPages) {
      state.bgHydrateTimer = setTimeout(function () {
        scheduleBackgroundHydration(generation);
      }, 24);
    } else {
      state.bgHydrateTimer = null;
    }
  }

  function loadFromBridge(seq) {
    fetch(`coypumd://doc-data?rev=${seq}`)
      .then(function (resp) { return resp.json(); })
      .then(function (envelope) {
        renderDocument(envelope, envelope.annotations || []);
      })
      .catch(function (err) {
        postToSwift({ type: 'toast', message: '文档加载失败：' + String(err) });
      });
  }

  function renderDocument(payload, annotations) {
    cancelBackgroundHydration();
    state.renderGeneration += 1;
    const gen = state.renderGeneration;

    const prevScrollY = window.scrollY;
    state.markdown = payload.markdown || '';
    state.documentName = payload.documentName || '';
    state.assetToken = payload.assetToken || 0;
    state.annotations = Array.isArray(annotations) ? annotations : [];
    state.hydratedPages = new Set();
    state.docMacros = createDocumentKatexMacros();
    state.eqState = { count: 0 };

    if (payload.settings) {
      applySettings(payload.settings, true);
    }

    hidePopovers();

    const pageSlices = splitIntoPages(state.markdown);
    state.pageSlices = pageSlices;
    state.totalPages = pageSlices.length;

    if (payload.resetScroll) {
      state.currentSinglePage = 1;
    } else {
      state.currentSinglePage = Math.max(1, Math.min(state.currentSinglePage || 1, state.totalPages));
    }

    // Instant O(N) outline scan across ENTIRE textbook (< 15ms even for 500-page calculus book!)
    const outline = preScanOutline(pageSlices);
    state.slugMapByPage = outline.slugMapByPage;
    state.figStartIndexByPage = outline.figStartIndexByPage;

    // Build lightweight page shells
    root.innerHTML = '';
    state.singlePageFitBox = null;

    const frag = document.createDocumentFragment();
    pageSlices.forEach(function (slice, idx) {
      const pInfo = outline.pagesOut[idx];
      const section = document.createElement('section');
      section.className = 'ocr-page page-pending';
      section.id = `coypu-page-${slice.page}`;
      section.setAttribute('data-page', String(slice.page));
      section.setAttribute('data-hydrated', 'false');

      const header = document.createElement('header');
      header.className = 'ocr-page-header';
      header.innerHTML = `
        <span class="ocr-page-badge">${escapeAttr(slice.label)}</span>
        <span>${escapeAttr(state.documentName)}</span>
      `;
      section.appendChild(header);

      const pageBody = document.createElement('div');
      pageBody.className = 'ocr-page-body';
      pageBody.innerHTML = `<div class="page-pending-hint">正在排版 ${escapeAttr(slice.label)}…</div>`;
      section.appendChild(pageBody);

      const footer = document.createElement('footer');
      footer.className = 'ocr-page-footer';
      const figCnt = pInfo ? pInfo.figureCount : 0;
      footer.innerHTML = `
        <span>${escapeAttr(slice.label)} / 共 ${state.totalPages} 页</span>
        <span>${figCnt > 0 ? `本页含 ${figCnt} 幅插图` : '双击任意段落或公式可即时修改'}</span>
      `;
      section.appendChild(footer);

      frag.appendChild(section);
    });
    root.appendChild(frag);

    // Send full-book TOC, Pages, Figures immediately so Sidebar populates instantaneously!
    postToSwift({
      type: 'outline',
      toc: outline.tocOut,
      pages: outline.pagesOut,
      figures: outline.figuresOut
    });

    const isLargeBook = state.totalPages > 14 || state.markdown.length > 180000;

    if (!isLargeBook) {
      hydrateAllSync();
    } else {
      // Immediately hydrate active pages for instant first paint
      if (state.settings.pageMode === 'singlePage') {
        const cur = state.currentSinglePage;
        hydratePage(cur);
        if (cur + 1 <= state.totalPages) hydratePage(cur + 1);
        if (cur - 1 >= 1) hydratePage(cur - 1);
      } else {
        for (let p = 1; p <= Math.min(5, state.totalPages); p++) {
          hydratePage(p);
        }
      }

      // Viewport-driven hydration via IntersectionObserver
      if (typeof IntersectionObserver !== 'undefined') {
        state.intersectionObserver = new IntersectionObserver(function (entries) {
          entries.forEach(function (entry) {
            if (entry.isIntersecting) {
              const pNum = parseInt(entry.target.getAttribute('data-page') || '0', 10);
              if (pNum >= 1) hydratePage(pNum);
            }
          });
        }, { rootMargin: '2200px 0px' });

        root.querySelectorAll('.ocr-page').forEach(function (sec) {
          state.intersectionObserver.observe(sec);
        });
      }

      // Gentle background hydration until 100% of book is rendered
      state.bgHydrateTimer = setTimeout(function () {
        scheduleBackgroundHydration(gen);
      }, 60);
    }

    if (state.settings.pageMode === 'singlePage') {
      updateSinglePageLayout();
    } else if (payload.resetScroll) {
      window.scrollTo({ top: 0, behavior: 'instant' });
    } else {
      window.scrollTo({ top: prevScrollY, behavior: 'instant' });
    }

    reportScrollState();
  }

  // Ensure printing always hydrates 100% of pages
  window.addEventListener('beforeprint', function () {
    hydrateAllSync();
  });

  // =========================================================================
  // 8. Settings & True Apple Preview Whole-Page Scaling (SinglePage / Paged / Continuous)
  // =========================================================================
  function applySettings(settings, skipLayoutNow) {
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

    if (!skipLayoutNow) {
      updateSinglePageLayout();
    }
  }

  function unwrapSinglePageFitBox() {
    if (state.singlePageResizeObserver) {
      state.singlePageResizeObserver.disconnect();
      state.singlePageResizeObserver = null;
    }
    if (state.singlePageFitBox && state.singlePageFitBox.parentNode) {
      const box = state.singlePageFitBox;
      const child = box.firstElementChild;
      if (child) {
        child.style.transform = '';
        child.style.width = '';
        box.parentNode.insertBefore(child, box);
      }
      box.remove();
    }
    state.singlePageFitBox = null;
  }

  function updateSinglePageLayout() {
    unwrapSinglePageFitBox();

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
      });
      return;
    }

    // Ensure active page + immediate neighbors are hydrated
    hydratePage(state.currentSinglePage);
    if (state.currentSinglePage + 1 <= total) hydratePage(state.currentSinglePage + 1);

    spBar.classList.remove('hidden');
    if (spIndicator) spIndicator.textContent = `第 ${state.currentSinglePage} / ${total} 页`;
    if (spPageInput) {
      spPageInput.max = String(total);
      spPageInput.value = String(state.currentSinglePage);
    }
    if (spTotalSpan) spTotalSpan.textContent = String(total);
    spPrevBtn.disabled = state.currentSinglePage <= 1;
    spNextBtn.disabled = state.currentSinglePage >= total;
    const fitActive = state.settings.fitSinglePage !== false;
    spFitBtn.classList.toggle('active', fitActive);
    spFitBtn.textContent = fitActive ? '适应整页 ✓' : '100% 原比例';

    let activePageEl = null;
    pages.forEach(function (p) {
      const pNum = parseInt(p.getAttribute('data-page') || '1', 10);
      const isActive = pNum === state.currentSinglePage;
      p.classList.toggle('active-single-page', isActive);
      p.style.transform = '';
      if (isActive) activePageEl = p;
    });

    if (activePageEl && fitActive) {
      const box = document.createElement('div');
      box.className = 'single-page-fit-box';
      activePageEl.parentNode.insertBefore(box, activePageEl);
      box.appendChild(activePageEl);
      state.singlePageFitBox = box;

      // Measure & scale synchronously right now, then re-verify after paint/fonts/images
      scaleSinglePageToFit(activePageEl);
      requestAnimationFrame(function () {
        scaleSinglePageToFit(activePageEl);
      });
      setTimeout(function () {
        if (state.singlePageFitBox === box) scaleSinglePageToFit(activePageEl);
      }, 60);

      if (typeof ResizeObserver !== 'undefined') {
        if (state.singlePageResizeObserver) state.singlePageResizeObserver.disconnect();
        state.singlePageResizeObserver = new ResizeObserver(function () {
          if (state.singlePageFitBox === box) scaleSinglePageToFit(activePageEl);
        });
        state.singlePageResizeObserver.observe(activePageEl);
      }
    }
    reportScrollState();
  }

  function scaleSinglePageToFit(pageEl) {
    if (!pageEl || state.settings.pageMode !== 'singlePage' || state.settings.fitSinglePage === false) return;
    const box = state.singlePageFitBox;
    if (!box) return;

    pageEl.style.transform = 'none';
    const naturalW = pageEl.offsetWidth;
    const naturalH = pageEl.offsetHeight;
    const availW = Math.max(240, window.innerWidth - 48);
    const availH = Math.max(240, window.innerHeight - 92);
    if (naturalW <= 0 || naturalH <= 0) return;

    const scale = Math.min(availW / naturalW, availH / naturalH, 1.08);
    const scaledW = Math.round(naturalW * scale);
    const scaledH = Math.round(naturalH * scale);

    box.style.width = `${scaledW}px`;
    box.style.height = `${scaledH}px`;
    pageEl.style.transformOrigin = 'top left';
    pageEl.style.transform = `scale(${scale.toFixed(4)})`;

    const pct = Math.round(scale * 100);
    spFitBtn.textContent = `适应整页 · ${pct}%`;
  }

  function showSinglePage(pageNum) {
    const clamped = Math.max(1, Math.min(pageNum, state.totalPages || 1));
    state.currentSinglePage = clamped;
    updateSinglePageLayout();
    if (state.settings.fitSinglePage === false) {
      window.scrollTo({ top: 0, behavior: 'instant' });
    }
  }

  spPrevBtn.addEventListener('click', function () { showSinglePage(state.currentSinglePage - 1); });
  spNextBtn.addEventListener('click', function () { showSinglePage(state.currentSinglePage + 1); });
  spFitBtn.addEventListener('click', function () { postToSwift({ type: 'toggleFitSinglePage' }); });

  if (spPageInput) {
    spPageInput.addEventListener('keydown', function (ev) {
      if (ev.key === 'Enter') {
        ev.preventDefault();
        const val = parseInt(spPageInput.value, 10);
        if (!isNaN(val)) showSinglePage(val);
        spPageInput.blur();
      }
    });
    spPageInput.addEventListener('change', function () {
      const val = parseInt(spPageInput.value, 10);
      if (!isNaN(val)) showSinglePage(val);
    });
  }

  window.addEventListener('resize', function () {
    if (state.settings.pageMode === 'singlePage' && state.settings.fitSinglePage !== false) {
      const active = root.querySelector('.ocr-page.active-single-page');
      if (active) scaleSinglePageToFit(active);
    }
  });

  // =========================================================================
  // 9. Sidecar Annotation Rendering & Context-Aware Anchoring
  // =========================================================================
  function setAnnotations(list) {
    state.annotations = Array.isArray(list) ? list : [];
    clearAllHighlightMarks();
    state.hydratedPages.forEach(function (pageNum) {
      const sec = document.getElementById(`coypu-page-${pageNum}`);
      if (sec) applyAnnotationsOnContainer(sec, pageNum);
    });
  }

  function clearAllHighlightMarks() {
    const marks = Array.from(root.querySelectorAll('mark.coypu-highlight'));
    marks.forEach(function (mark) {
      const parent = mark.parentNode;
      while (mark.firstChild) parent.insertBefore(mark.firstChild, mark);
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

  function applyAnnotationsOnContainer(section, pageNum) {
    if (!state.annotations.length) return;
    const pageAnns = state.annotations.filter(function (a) { return a.quote && (a.page === pageNum || !a.page); });
    if (!pageAnns.length) return;

    pageAnns.forEach(function (ann) {
      if (section.querySelector(`mark.coypu-highlight[data-annotation-id="${ann.id}"]`)) return;
      const { nodes, fullText } = collectHighlightableTextNodes(section);
      const matchIndex = findBestQuoteIndex(fullText, ann.quote, ann.prefix || '', ann.suffix || '');
      if (matchIndex !== -1) {
        wrapRangeInNodes(nodes, matchIndex, matchIndex + ann.quote.length, ann);
      }
    });
  }

  function findBestQuoteIndex(fullText, quote, prefix, suffix) {
    let idx = fullText.indexOf(quote);
    if (idx === -1) return -1;
    if (fullText.indexOf(quote, idx + 1) === -1) return idx;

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

      try { range.surroundContents(mark); } catch (_) {}
    });
  }

  // =========================================================================
  // 10. Selection Popover, Touch/Apple Pencil Selection & Lightbox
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
    if (top < 12) top = rect.bottom + 10;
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
    if (ev.target.closest('.floating-popover, .lightbox, .single-page-bar')) return;
    setTimeout(function () {
      const sel = window.getSelection();
      if (!sel || sel.isCollapsed) return;
      if (sel.toString().trim().length < 1) return;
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

  let touchSelectionTimer = null;
  document.addEventListener('selectionchange', function () {
    if (!('ontouchstart' in window || navigator.maxTouchPoints > 0)) return;
    if (touchSelectionTimer) clearTimeout(touchSelectionTimer);
    touchSelectionTimer = setTimeout(function () {
      const sel = window.getSelection();
      if (!sel || sel.isCollapsed) return;
      if (!selComposer.classList.contains('hidden')) return;
      if (sel.toString().trim().length < 1) return;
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

  selNoteCancel.addEventListener('click', hidePopovers);
  selNoteSave.addEventListener('click', function () { commitPendingAnnotation(selNoteInput.value.trim()); });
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
      quote: p.quote, prefix: p.prefix, suffix: p.suffix,
      page: p.page, blockLine: p.blockLine, color: state.selectedColor, note: note
    });
    window.getSelection().removeAllRanges();
    hidePopovers();
  }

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

  function openLightbox(imgEl, pageNumber, caption) {
    state.lightboxZoom = 1;
    state.lightboxRawSrc = imgEl.getAttribute('data-raw-src') || '';
    lbImage.src = imgEl.src;
    lbImage.style.transform = 'scale(1)';
    lbZoomLabel.textContent = '100%';
    lbPagePill.textContent = `第 ${pageNumber} 页`;
    lbCaption.textContent = caption || '';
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
      if (!lightbox.classList.contains('hidden')) lightbox.classList.add('hidden');
      else hidePopovers();
      return;
    }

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
  // 11. Scroll-Spy & Public Navigation API (Hydrates Target Pages On Demand!)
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

  function findPageForHeadingId(headingId) {
    const pages = Object.keys(state.slugMapByPage);
    for (let i = 0; i < pages.length; i++) {
      if ((state.slugMapByPage[pages[i]] || []).indexOf(headingId) !== -1) {
        return parseInt(pages[i], 10);
      }
    }
    return null;
  }

  function findPageForFigureId(figId) {
    const m = String(figId || '').match(/coypu-fig-(\d+)/);
    if (!m) return null;
    const targetIdx = parseInt(m[1], 10);
    for (let p = state.totalPages; p >= 1; p--) {
      if ((state.figStartIndexByPage[p] || 0) <= targetIdx) return p;
    }
    return 1;
  }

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
    loadFromBridge: loadFromBridge,
    renderDocument: renderDocument,
    applySettings: applySettings,
    setAnnotations: setAnnotations,
    hydrateAllSync: hydrateAllSync,
    scrollToHeading: function (id) {
      const targetPage = findPageForHeadingId(id);
      if (targetPage) hydratePage(targetPage);
      const el = document.getElementById(id);
      if (el) {
        ensurePageVisibleForElement(el);
        if (state.settings.pageMode !== 'singlePage' || state.settings.fitSinglePage === false) {
          el.scrollIntoView({ behavior: 'smooth', block: 'start' });
        }
      }
    },
    scrollToPage: function (pageNum) {
      hydratePage(pageNum);
      if (state.settings.pageMode === 'singlePage') {
        showSinglePage(pageNum);
        return;
      }
      const el = document.getElementById(`coypu-page-${pageNum}`);
      if (el) el.scrollIntoView({ behavior: 'smooth', block: 'start' });
    },
    scrollToFigure: function (figId) {
      const targetPage = findPageForFigureId(figId);
      if (targetPage) hydratePage(targetPage);
      const el = document.getElementById(figId);
      if (el) {
        ensurePageVisibleForElement(el);
        if (state.settings.pageMode !== 'singlePage' || state.settings.fitSinglePage === false) {
          el.scrollIntoView({ behavior: 'smooth', block: 'center' });
        }
        el.classList.add('flash-focus');
        setTimeout(function () { el.classList.remove('flash-focus'); }, 1400);
      }
    },
    scrollToAnnotation: function (annId) {
      const ann = state.annotations.find(function (a) { return a.id === annId; });
      if (ann && ann.page) hydratePage(ann.page);
      const el = root.querySelector(`mark.coypu-highlight[data-annotation-id="${annId}"]`);
      if (el) {
        ensurePageVisibleForElement(el);
        if (state.settings.pageMode !== 'singlePage' || state.settings.fitSinglePage === false) {
          el.scrollIntoView({ behavior: 'smooth', block: 'center' });
        }
        el.classList.add('flash-highlight');
        setTimeout(function () { el.classList.remove('flash-highlight'); }, 1400);
      }
    },
    findText: function (query, backwards) {
      if (!query) return;
      hydrateAllSync();
      window.find(query, false, Boolean(backwards), true, false, false, false);
    }
  };

  postToSwift({ type: 'ready' });
})();
